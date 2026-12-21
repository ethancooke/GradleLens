---
name: gradlelens-discover
description: "Find and prioritize GradleLens feature opportunities, compare Develocity capabilities, or answer what to build next. Use for product judgement and scoping before implementation."
---

# Discover a problem worth solving

Work from the GradleLens checkout. Read [AGENTS.md](../../../AGENTS.md), the relevant part of [roadmap.md](../../../roadmap.md) and [principles](../../../docs/PRINCIPLES.md). For an implementation request like “build the next one”, hand the selected item to the build workflow and do the work.

## Start with a developer decision

Identify who is looking at which build and what decision they cannot make. Reconstruct the shortest current path in the README, SwiftUI views and Core. Check for functionality hidden below the fold, available only through a launcher, or present only in [experiments](../../../docs/CAPTURE_BASELINE.md). Treat the historical review as background. Never count a lab script as a shipped feature.

Use the user's observation as the starting evidence. For example, “the last three runs are slow” could involve changed task work, lost overlap, an incomparable baseline or time outside tasks. Before proposing more collection, see if the existing data already answers the question and the UI buried it.

## Compare opportunities on the same terms

- What action can a developer take sooner? How often does the problem recur, and what is the cost of a wrong diagnosis? Identify assumptions where usage evidence is missing. The product has no telemetry.
- Which observations exist today? Give each missing signal a feasible source, a control and a way to disprove the proposed explanation. Check API support in the target Gradle versions. An unavailable signal can justify a bounded experiment.
- What will it cost in build overhead, disk, compatibility, consent and attention? Prefer a solution that works on one Mac without changing the Gradle project. Assess team deployments with the same privacy constraints.
- For competitor research, verify current official sources when available, cite them, separate per-build features from hosted services, and compare against the local checkout. Feature names do not establish API availability. Do not upload build data.

## Check for unfinished workflows

Read the current [release blockers](../../../roadmap.md#7-release-blockers-and-integration) before recommending expansion. Check the shipping entry point and the last consumer of the data. Classify a missing caller as integration work under its original ID. Reopen a disproven outcome with the smallest counterexample. Propose a new ID only for a distinct developer decision. Keep explicitly requested feature work in scope even during a release hold.

## Deliver a decision

Recommend one small next increment. Give the entry point, expected explanation, smallest reproducible example, negative case, proof of success, dependencies and the reason to defer the closest alternative. Map it to an existing item or propose a new checkbox with a testable outcome. Advice alone does not change the roadmap. If asked for multiple options, rank them and state what evidence would change the order.
