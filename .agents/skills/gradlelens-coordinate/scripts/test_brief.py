"""Exercise planner decisions without Gradle, a working tree or external dependencies."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from brief import next_item, roadmap, validate


class PlanTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name).resolve()
        self.a = dict(id="a", skills=["build"], owns=["Sources/Core"], after=[], goal="A", proof="check")
        self.b = dict(self.a, id="b", owns=["Tests/B.swift"], after=["a"])

        self.plan = dict(item="2.1", integrator="final",
                         acceptance=dict(entry="Runs", expected="One run", control="No duplicate", missing="Unknown"))
        self.final = dict(self.a, id="final", owns=["roadmap.md"], skills=["verify"], after=["a", "b"])

    def check(self, **changes):
        workers = [self.a, dict(self.b, **changes), self.final]
        return validate(dict(self.plan, workers=workers), self.root, {"build", "verify"})

    def test_waves_and_read_only(self):
        self.assertEqual(self.check()[1], [["a"], ["b"], ["final"]])
        self.assertEqual(self.check(owns=[], after=[])[1], [["a", "b"], ["final"]])
        self.assertEqual(self.check(owns=["Sources/CoreExtra"])[1], [["a"], ["b"], ["final"]])

    def test_twenty_assignments(self):
        workers = [dict(self.a, id=str(i), owns=[f"Tests/Scope{i}.swift"], after=[str(i // 2)] if i else [])
                   for i in range(19)]
        workers.append(dict(self.final, after=[str(i) for i in range(10, 19)]))
        _, waves = validate(dict(self.plan, workers=workers), self.root, {"build", "verify"})
        order = {key: n for n, wave in enumerate(waves) for key in wave}
        self.assertEqual(len(order), 20)
        self.assertTrue(all(order[str(i // 2)] < order[str(i)] for i in range(1, 19)))

    def test_integration_owner(self):
        self.final["after"] = ["b"]
        self.check()
        with self.assertRaisesRegex(ValueError, "every contributor"):
            self.check(after=[])
        self.final["owns"] = []
        with self.assertRaisesRegex(ValueError, "roadmap.md"):
            self.check(owns=["Roadmap.md"])
        self.plan.pop("integrator")
        with self.assertRaisesRegex(ValueError, "integrator"):
            self.check()

    def test_read_only_review(self):
        worker = dict(self.a, owns=[])
        validate(dict(item="2.1", workers=[worker]), self.root, {"build"})

    def test_incomplete_proof(self):
        for key in self.plan["acceptance"]:
            with self.subTest(field=key), self.assertRaisesRegex(ValueError, key):
                self.plan["acceptance"][key] = " "
                try:
                    self.check()
                finally:
                    self.plan["acceptance"][key] = "Supplied"

    def test_prerequisites(self):
        items = roadmap("- [ ] **2.1 Next.** Requires 1.1, 1.2.\n- [x] **1.1 Done.**\n- [ ] **1.2 First.**")
        self.assertEqual(next_item(items), "1.2")
        with self.assertRaisesRegex(ValueError, "unknown roadmap"):
            roadmap("- [ ] **2.1 Next.** Requires 1.1.")

    def test_cyclic_roadmap(self):
        with self.assertRaisesRegex(ValueError, "cycle"):
            roadmap("- [ ] **1.1 A.** Requires 1.2.\n- [ ] **1.2 B.** Requires 1.1.")

    def test_assignment_cli(self):
        plan = dict(self.plan, workers=[self.a, self.b, self.final])
        (self.root / "plan.json").write_text(json.dumps(plan))
        command = [sys.executable, str(Path(__file__).with_name("brief.py").resolve()),
                   "--plan", "plan.json", "--worker", "b"]
        for state, expected in [(" ", 2), ("x", 0)]:
            (self.root / "roadmap.md").write_text(f"- [ ] **2.1 Test.** Requires 1.1.\n- [{state}] **1.1 Base.**")
            result = subprocess.run(command, cwd=self.root, capture_output=True, text=True)
            self.assertEqual(result.returncode, expected, result.stderr)
            if expected == 0:
                for value in self.plan["acceptance"].values():
                    self.assertIn(value, result.stdout)

    def test_unicode_alias(self):
        self.a["owns"] = ["Sources/Café.swift"]
        with self.assertRaises(ValueError):
            self.check(owns=["Sources/Cafe\u0301.swift"])

    def test_conflicts_and_escapes(self):
        (self.root / "alias").symlink_to(self.root / "Sources")
        for claim in ["sources/core", "Sources", "Sources/Core/Test.swift", "alias/Core", ".git/config",
                      "../outside", ".", "/tmp/foo", "Tests/*.swift"]:
            with self.subTest(claim=claim), self.assertRaises(ValueError):
                self.check(owns=[claim])

    def test_invalid_assignments(self):
        for change in [dict(after=["c"]), dict(id="a"), dict(skills=["missing"]), dict(owns="x")]:
            with self.subTest(change=change), self.assertRaises(ValueError):
                self.check(**change)
        self.a["after"] = ["b"]
        with self.assertRaises(ValueError):
            self.check()

    def test_next_open_leaf(self):
        items = roadmap("- [x] **1.1 Done.**\n- [ ] **1.2 Parent.**\n  - [ ] **1.2a** Probe\n- [ ] **1.3 Next.**")
        self.assertEqual(next_item(items), "1.2a")
        with self.assertRaises(ValueError):
            next_item(roadmap("- [x] **1.1 Done.**"))


if __name__ == "__main__":
    unittest.main()
