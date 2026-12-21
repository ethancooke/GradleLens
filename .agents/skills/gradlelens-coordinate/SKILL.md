---
name: gradlelens-coordinate
description: "Plan, assign or integrate parallel GradleLens roadmap work across agents or contributors. Use for swarms, ownership conflicts, staged delivery or handoffs. Planning alone does not start agents."
---

# Coordinate work without losing the evidence

Read [AGENTS.md](../../../AGENTS.md), [roadmap.md](../../../roadmap.md) and the requested scope. Plan only when asked for a plan. Delegate only when the user and runtime authorize it. The same process works for one model executing assignments serially.

## Define the result first

Write one [acceptance record](../../../docs/AGENT_WORKFLOWS.md#acceptance-record) per workflow. Give every worker the same starting action, expected observation, unchanged control and missing-data case. Assign the real producer, import and history, caller and presentation, and combined verification to named owners as relevant. Trace shared dependencies such as the packaged JAR, index stamp, routing and release docs before splitting work. Keep one owner for rebuilding the binary after all Java edits.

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
python3 "$p/scripts/brief.py" --plan "$p/references/example.json" --worker bootstrap
```

The [example](references/example.json) targets 7.1. Adapt a copy for the current item. The planner follows unchecked leaf items in document order and reads explicit prerequisites written as `Requires 7.1, 7.2.` on the item line. Confirm readiness from actual results. It can display a blocked plan, but withholds a blocked writing brief.

- Each worker has an ID, goal, short skill names, exact owned paths, `after` dependencies and proof. Empty ownership means read-only. Declared paths do not enforce a sandbox.
- A writing plan also needs `acceptance` with `entry`, `expected`, `control` and `missing`. Name an `integrator` with the verify skill who depends on every other contributor directly or indirectly. Only that owner may claim roadmap.md. Reserve any final wiring paths explicitly.
- Release a dependent assignment only after inspecting actual prerequisite results. A printed wave is a proposed order. If a shared interface changes, notify consumers and repeat the affected checks on the merged revision.

## Integrate

Inspect each diff against ownership and evidence. Start at a real app entry point with a fresh fixture. Follow one identity to the result and back. Try to falsify the finding independently of worker summaries. A screen rendered by itself can prove layout while navigation remains open. Run [combined verification](../gradlelens-verify/SKILL.md), reconcile the docs and record the highest supported state for each item. A solo implementer also owns this step.

Return gaps to a named owner with the failing example. Leave the item open when a control fails, a shipping caller is missing or a required check was skipped. Only the integrator records Verified after replaying the combined workflow. Report remaining release risks separately.
