---
name: gradlelens-build
description: "Implement a GradleLens feature or roadmap item end to end in Swift 6 and SwiftUI, including requests like build the next one. Use for code changes, integration and migration work."
---

# Deliver one GradleLens change

Read [AGENTS.md](../../../AGENTS.md) and the assigned section of [roadmap.md](../../../roadmap.md). Look at `git status --short --branch` and relevant diffs, including untracked fixtures. Preserve work in progress.

## Resolve scope

- Follow the user's explicit task or your assigned work order. For “next”, use the active conversation, then the first ready unchecked leaf in roadmap order. Check the parent's prerequisites, current source and existing tests. A completed probe can leave production work pending.
- State a short acceptance example and one case that should stay unchanged. If already implemented, verify the gap before duplicating it. Work on the whole requested scope. A worker with a bounded assignment stays inside its write set and flags shared changes for the owner.
- For a report contract, name the producer, importer, storage, readers, units, identity, privacy, missing-data policy and compatibility tests before changing a writer. For pure UI work use existing evidence.

## Follow the actual path

Use [development recipes](../../../docs/DEVELOPMENT.md) and [architecture](../../../docs/ARCHITECTURE.md). Paths below are relative to `Sources/`.

| Concern | Trace here |
| --- | --- |
| Automatic and launcher evidence | `GradleLensCore/Resources` → `Services/EventParser.swift` → `Models/RunContext.swift` and `BuildRecord.swift` |
| Import and snapshots | `GradleLensCore/Services/BuildIndexer.swift` → `BuildHistoryStore.swift` → persisted detail |
| Comparisons and trends | `GradleLensCore/Services/BuildComparator.swift`, `BuildInsights.swift`, `TrendAnalyzer.swift`, `Models/TrendMetrics.swift` |
| Discovery and setup | `ProjectDiscoveryService.swift`, `ProjectMonitoring.swift`, `CaptureScriptInstaller.swift` in Core services |
| App | `GradleLens/ViewModels/AppViewModel.swift` → existing views in `GradleLens/Views` |

Add a focused failing test or reproducible before case. Implement the smallest working path through the necessary layers. Keep calculations and parsing in UI-independent Core, durable state in actors, presentation in native views. Inject dependencies, guard selection after awaited work, and exercise refresh or cancellation. Keep local builds untouched unless the feature explicitly concerns capture.

## Prove the connection

Before adding a new type, find the existing producer and every production call site. Search outside tests, fixtures and previews. Follow a real run ID from the initiating action to the visible answer. Check that the app supplies actual histories, selections and permissions where default arguments could silently substitute empty data. For a bounded component handoff, name the caller still needed and the person who owns it.

Use the [acceptance record](../../../docs/AGENT_WORKFLOWS.md#acceptance-record). Separate Implemented, Integrated and Verified. Leave the checkbox to the combined verifier. On a solo task perform that verification yourself.

## Close the loop

Run the [verification workflow](../gradlelens-verify/SKILL.md) relevant to the changed path. Check the negative example and explain what changed for an actual developer. Update user guidance, privacy disclosures and the matching roadmap evidence when applicable and owned. Report files, checks, any assumptions and remaining limitations. If only a prototype passed, mark only that prototype. Commit or publish only within the user's request.
