---
name: gradlelens-dx
description: "Improve GradleLens developer experience, project discovery, local setup, helper installation and upgrades, error recovery, contributor tooling and documentation."
---

# Make local adoption reversible

Read [AGENTS.md](../../../AGENTS.md), [getting started](../../../docs/GETTING_STARTED.md), [privacy](../../../PRIVACY.md) and the relevant source. Separate an employee using the app from a contributor building the repo. The employee should not need a development toolchain to use a packaged feature.

## Walk the ordinary path

Use a fresh project and an existing installation as separate scenarios. Follow the path from discovery to the first useful result, the second comparable run and a failure. Count required steps, prompts, commands and project changes. Prefer an existing Manage projects or Capture health action to another manual step.

- Project discovery previews before Apply. Deduplicate canonical roots. Preserve manual choices, exclusions and history when paused. Forgetting a project and deleting its files have different consequences. A background import must not steal the user's current selection.
- Show the chosen Gradle home and helper scope. An init script can load for other projects even when their reports are excluded. An IDE and Terminal may use different homes. Distinguish automatic task observations from explicit launcher timing. The app itself never invokes Gradle.
- Test setup with an injected temporary home and isolated defaults. Cover absent, matching, older recognized, modified, linked and unwritable helpers, interrupted replacement, rollback and confirmed removal. Preserve unrelated init scripts. Check paths with spaces and a second install. Never overwrite an unrecognized file to fix onboarding.
- A recovery message should identify what was observed, what the developer can do and how to confirm it worked. For a missing report, check home, exact included root, matching helper, import issues and source coverage before recommending reinstallation.

## Check the shared Gradle home

Include one fixture root and exclude a sibling in the same disposable home. Check both a supported and an incompatible daemon JVM. Compare against an untouched home for successful and failing tasks, with the app open and closed. Capture health should explain known limitations without guessing the IDE runtime from the terminal. Test the packaged app's upgrade and recovery route separately from a SwiftPM debug launch.

## Keep contributor instructions executable

Trace the command through the actual script, check tool prerequisites, paths, version coverage, expected failures and exit behavior. Use installed Gradle offline with a disposable fixture. Avoid assuming a global JDK path or a pre-existing lab. Separate versioned app releases from local checkout behavior.

Update the relevant [developer guide](../../../docs/DEVELOPMENT.md), README, privacy disclosure or review checklist when behavior changes. For packaging consult [release guidance](../../../docs/RELEASING.md). Distinguish an ad-hoc local build from a signed, notarized release. Finish with the shortest user action needed, what stays local and how to undo the change.
