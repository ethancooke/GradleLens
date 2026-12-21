"""Print a GradleLens roadmap brief or check an assignment plan. Run at the repo root."""
import argparse
from graphlib import TopologicalSorter
import json
from pathlib import Path
import re
import unicodedata


def roadmap(text):
    items = {}
    for line in text.splitlines():
        match = re.match(r"^\s*- \[([ xX])\] \*\*(\d+\.\d+[a-z]?)(?= |\*)", line)
        if not match:
            continue
        status, key = match.groups()
        if key in items:
            raise ValueError(f"duplicate roadmap ID {key}")
        items[key] = (status == " ", line.split("] ", 1)[1])
    for key, (_, description) in items.items():
        for dep in requirements(description):
            if dep not in items:
                raise ValueError(f"{key} requires unknown roadmap item {dep}")
    TopologicalSorter({key: blockers(items, key) for key in items}).prepare()
    return items


def requirements(description):
    match = re.search(r"\bRequires (\d+\.\d+[a-z]?(?:, \d+\.\d+[a-z]?)*)(?=\.(?: |$))", description)
    if not match and re.search(r"\bRequires \d", description):
        raise ValueError(f"malformed roadmap prerequisites in {description}")
    return match.group(1).split(", ") if match else []


def blockers(items, key):
    dependencies = requirements(items[key][1])
    children = [child for child in items if child[:-1] == key and child[-1].isalpha()]
    return [dep for dep in dependencies + children if items[dep][0]]


def next_item(items):
    for key, (opened, _) in items.items():
        if opened and not blockers(items, key):
            return key
    raise ValueError("no unblocked open roadmap item found")


def validate(plan, root, skills):
    if not isinstance(plan, dict) or not isinstance(plan.get("item"), str):
        raise ValueError("plan needs a roadmap item string")
    workers = plan.get("workers")
    if not isinstance(workers, list) or not workers:
        raise ValueError("plan needs a nonempty workers list")
    by_id = {}
    claims = {}
    for worker in workers:
        if not isinstance(worker, dict) or set(worker) != {"id", "goal", "skills", "owns", "after", "proof"}:
            raise ValueError("each worker needs id, goal, skills, owns, after and proof")
        for field in ("id", "goal", "proof"):
            if not isinstance(worker[field], str) or not worker[field].strip():
                raise ValueError(f"invalid {field}")
        key = worker["id"]
        if key in by_id:
            raise ValueError(f"duplicate worker {key}")
        by_id[key] = worker
        for field in ("skills", "owns", "after"):
            values = worker[field]
            if not isinstance(values, list) or not all(isinstance(v, str) and v.strip() for v in values):
                raise ValueError(f"{key} needs a list of strings for {field}")
        if not worker["skills"] or set(worker["skills"]) - skills:
            raise ValueError(f"{key} needs known skill names")
        for raw in worker["owns"]:
            path = Path(raw)
            if (path.is_absolute() or ".." in path.parts or not path.parts
                    or any(c in raw for c in "*?[]{}")):
                raise ValueError(f"{key} must name an exact relative path: {raw}")
            path = (root / path).resolve()
            if root not in path.parents or path.relative_to(root).parts[0].casefold() in (".git", ".build"):
                raise ValueError(f"invalid source path: {raw}")
            # Default Mac volumes can alias two different capitalizations of one path.
            claim = Path(unicodedata.normalize("NFC", str(path.relative_to(root))).casefold())
            for other, owner in claims.items():
                if other == claim or claim in other.parents or other in claim.parents:
                    raise ValueError(f"overlap: {owner} owns {other}, {key} claims {raw}")
            claims[claim] = key

    for key, worker in by_id.items():
        missing = set(worker["after"]) - by_id.keys()
        if missing:
            raise ValueError(f"{key} depends on unknown workers {sorted(missing)}")
    waves = []
    pending = set(by_id)
    while pending:
        ready = sorted(key for key in pending if not pending.intersection(by_id[key]["after"]))
        if not ready:
            raise ValueError(f"cyclic dependency among {sorted(pending)}")
        waves.append(ready)
        pending.difference_update(ready)
    if any(worker["owns"] for worker in workers):
        owner = plan.get("integrator")
        if not isinstance(owner, str) or owner not in by_id or "verify" not in by_id[owner]["skills"]:
            raise ValueError("a writing plan needs one named integrator with the verify skill")
        # In an acyclic plan a single terminal worker depends on every other worker.
        prerequisites = {dep for worker in workers for dep in worker["after"]}
        if set(by_id) - prerequisites != {owner}:
            raise ValueError("the integrator must depend on every contributor, directly or indirectly")
        if claims.get(Path("roadmap.md"), owner) != owner:
            raise ValueError("only the integrator may own roadmap.md")
        acceptance = plan.get("acceptance")
        for field in ("entry", "expected", "control", "missing"):
            value = acceptance.get(field) if isinstance(acceptance, dict) else None
            if not isinstance(value, str) or not value.strip():
                raise ValueError(f"provide acceptance.{field} for the combined workflow")
    return by_id, waves


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--plan", type=Path)
    parser.add_argument("--worker", help="print a brief from a checked plan")
    args = parser.parse_args()
    root = Path.cwd()
    try:
        items = roadmap((root / "roadmap.md").read_text(encoding="utf-8"))
        if args.plan is None:
            if args.worker:
                raise ValueError("--worker requires --plan")
            key = next_item(items)
            print("First open item with declared prerequisites checked (confirm readiness):", items[key][1])
            return
        plan = json.loads(args.plan.read_text(encoding="utf-8"))
        skills = {p.parent.name[len("gradlelens-"):] for p in
                  Path(__file__).resolve().parents[2].glob("gradlelens-*/SKILL.md")}
        workers, waves = validate(plan, root, skills)
        key = plan["item"]
        if key not in items:
            raise ValueError(f"unknown roadmap item {key}")
        if args.worker and args.worker not in workers:
            raise ValueError(f"unknown worker {args.worker}")
        writing = any(worker["owns"] for worker in workers.values())
        if writing and not items[key][0]:
            raise ValueError("already checked off, reopen the item or choose a read-only review")
        blocked = blockers(items, key)
        if blocked:
            print("Waiting for:", ", ".join(blocked))
            if args.worker and workers[args.worker]["owns"]:
                raise ValueError("writing assignment blocked by open prerequisites")
        print(items[key][1])
        if writing:
            print("Final verification owner:", plan["integrator"])
            for field in ("entry", "expected", "control", "missing"):
                print(field.capitalize() + ":", plan["acceptance"][field])
        if not args.worker:
            for n, wave in enumerate(waves, 1):
                print(f"Wave {n}: {', '.join(wave)}")
            return
        worker = workers[args.worker]
        print("Assignment:", worker["id"], "—", worker["goal"])
        print("Read AGENTS.md, the relevant roadmap section and:")
        for name in worker["skills"]:
            print(f"  .agents/skills/gradlelens-{name}/SKILL.md")
        print("Requires accepted results from:", ", ".join(worker["after"]) or "none")
        for prerequisite in worker["after"]:
            previous = workers[prerequisite]
            print(f"  {prerequisite}: {previous['proof']}")
        print("Write scope:", ", ".join(worker["owns"]) or "read only")
        print("Proof:", worker["proof"])
        if writing and args.worker == plan["integrator"]:
            print("Replay the combined route, control and missing case. Keep unproven items open.")
        else:
            print("Stay in scope. Leave roadmap status to the integrator.")
        print("Return revision, files, callers, checks actually run, outcomes, gaps and next owner.")
    except (OSError, RuntimeError, ValueError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
