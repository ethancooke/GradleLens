"""Exercise planner decisions without Gradle, a working tree or external dependencies."""
from pathlib import Path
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

    def check(self, **changes):
        return validate(dict(item="2.1", workers=[self.a, dict(self.b, **changes)]), self.root, {"build"})

    def test_waves_and_read_only(self):
        self.assertEqual(self.check()[1], [["a"], ["b"]])
        self.assertEqual(self.check(owns=[], after=[])[1], [["a", "b"]])
        self.assertEqual(self.check(owns=["Sources/CoreExtra"])[1], [["a"], ["b"]])

    def test_twenty_assignments(self):
        workers = [dict(self.a, id=str(i), owns=[f"Tests/Scope{i}.swift"], after=[str(i // 2)] if i else [])
                   for i in range(20)]
        _, waves = validate(dict(item="2.1", workers=workers), self.root, {"build"})
        order = {key: n for n, wave in enumerate(waves) for key in wave}
        self.assertEqual(len(order), 20)
        self.assertTrue(all(order[str(i // 2)] < order[str(i)] for i in range(1, 20)))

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
