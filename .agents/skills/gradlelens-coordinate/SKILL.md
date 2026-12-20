---
name: gradlelens-coordinate
description: "Plan, assign or integrate parallel GradleLens roadmap work across agents or contributors. Use for swarms, ownership conflicts, staged delivery or handoffs. Planning alone does not start agents."
---

# Coordinate work without losing the evidence

Read [AGENTS.md](../../../AGENTS.md), [roadmap.md](../../../roadmap.md) and the requested scope. Plan only when asked for a plan. Delegate only when the user and runtime authorize it. The same process works for one model executing assignments serially.

## Choose a batch

1. Check current source, branch, dirty and untracked files, current roadmap status and the acceptance scenario. New worktrees start at a commit. Ensure workers can actually see the intended baseline, including new skills and fixtures. Do not silently commit, stash, copy private evidence, reset or overwrite local work.
2. Break a milestone into observable deliverables. Choose a single owner for contracts and an integrator for shared files. Agree on field names, identity, units, evidence availability, sample input, expected output and failure behavior before consumers implement against a proposed contract. Prototype or investigate independently while it settles.
3. Assign disjoint write paths including tests, resources, project manifests, docs, CI and the roadmap. Several readers may share a file. Serialize overlapping edits under one owner. Use isolated worktrees when appropriate, preserving the agreed base. A branch alone does not isolate a shared checkout. Schedule heavyweight Gradle runs and benchmarks separately.
4. Use only as many agents as there are independent tasks. See [capacity for 20 contributors](references/team.md) for a worked allocation and handoff. Every worker needs the task, scope, dependencies, applicable skills, evidence, acceptance and explicit exclusions. A read-only worker returns a finding or design without edits. No worker recursively recruits a team.

## Check an assignment

Run these from the repo root. The [read-only planner](scripts/brief.py) uses Python 3.9+ and does not launch workers, grant permission, change files or verify that prior work passed.

```sh
p=.agents/skills/gradlelens-coordinate
python3 "$p/scripts/brief.py"
python3 "$p/scripts/brief.py" --plan "$p/references/example.json"
python3 "$p/scripts/brief.py" --plan "$p/references/example.json" --worker reader
```

The first command suggests the next open leaf. Check readiness yourself. The second checks an example plan for 1.3. Adapt it to the actual item in a scratch file. Each worker lists exact repo-relative files or exclusively owned directories, short skill names, prerequisites, a goal and proof. Empty ownership means read-only. Check the generated brief before sharing. The plan describes intended ownership, not an enforced sandbox. New shared needs go to the integrator.

## Integrate

Inspect each diff against its write set and evidence. Reject speculative schema changes, fixture-only capabilities described as shipped, unverified UI claims and overlapping edits. If a contract changes, identify and recheck all consumers. Integrate prerequisites first. Use one final owner for [combined verification](../gradlelens-verify/SKILL.md), docs, checklist and roadmap status. Separate completed work, experiments, blockers and untested environments. Never mark the parent complete on partial worker reports.
