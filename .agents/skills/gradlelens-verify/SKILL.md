---
name: gradlelens-verify
description: "Test, evaluate or review a GradleLens change. Choose Swift and offline Gradle checks, compare controls, verify regressions and review evidence before integration."
---

# Verify the claim a developer will rely on

Start with [AGENTS.md](../../../AGENTS.md), the actual diff and the relevant acceptance example. Identify one way a plausible implementation could be wrong. Test that case as well as a positive example. Respect a read-only review. Keep changes in the assigned scope.

## Choose the smallest useful checks first

Run from the repo root. Use `swift test --filter SuiteName` for focused feedback. Check the Swift Testing count and suite names. A successful process with disabled or zero relevant tests is insufficient. Run `Scripts/verify.sh` for final implementation checks (debug, release and Swift tests). `--quick` omits release. Swift tests alone can skip fixture suites.

| Change or claim | Additional check | What to inspect |
| --- | --- | --- |
| Capture or history | `Scripts/test-capture.sh` | Real BuildLab, failures, SQLite replay, identity, core and app tests |
| Slowdowns or baselines | BuildLab's printed Diagnosis, Isolate and RuleChange review commands | Same baseline for all three slow runs, no false attribution, signed elapsed change |
| Configuration timing or cache state | `Scripts/test-capture.sh --probe` | Changed input vs invalidation, stored despite failure, missing callbacks |
| Test events or JUnit XML | `Scripts/test-capture.sh --tests` | Per-attempt events, merged and separate XML, no new events on restoration |
| Dependency graphs | `Scripts/test-capture.sh --dependencies` | Same selected artifacts as control, untouched unused configuration, empty vs unobserved graph |
| Capture overhead | `Scripts/test-capture.sh --benchmark` | Fresh home, warm and reuse separately, off vs included and excluded, matched outcomes |
| UI and discovery | App tests and [manual scenarios](../../../docs/REVIEW_CHECKLIST.md) | Keyboard path, stale selection, missing data and recovery |

Read [fixture prerequisites and measured limits](../../../docs/CAPTURE_BASELINE.md) for the selected mode. Use installed Gradle and JDK 21. Set `GRADLE_BIN` to the installed distribution executable. Take versions from [CI](../../../.github/workflows/build.yml). Prefer isolated homes, never run an arbitrary user's build as a fixture. Reuse printed lab paths only when the provenance fits the change. Capture scripts require local daemon sockets even offline. Distinguish an environment failure from a product failure.

## Check the artifact that ships

- For collector changes run the [live test lab](../../../Scripts/Probes/test-capture-lab/run-probe.sh) or [live graph lab](../../../Scripts/Probes/dependency-capture-lab/run-probe.sh) as applicable using Bash. The `--tests` and `--dependencies` modes exercise separate experimental scripts. Check the emitted collector version, fixture paths, expected report counts and actual assertions. Some Swift tests return immediately without their environment variables.
- For helper safety compare the same successful and deliberately failing commands in clean and instrumented homes. Include an excluded sibling and an incompatible runtime such as JDK 17 with Java 21 bytecode. Check exit, outputs and number of reports. Repeat the [overhead protocol](../../../docs/CAPTURE_BASELINE.md#proposed-budget) separately from competing builds.
- For sharing, inject dummy private values into nested labels as well as top-level fields. Inspect preview, serialized bytes, decoded strings and reimport. Check scope after revocation and during in-flight reads. Never send test data externally.

## Decide what passed

Use the [acceptance record](../../../docs/AGENT_WORKFLOWS.md#acceptance-record). Replay from the actual entry point on the combined revision. Compare the result with an independent source such as Gradle exit and JUnit XML. A preview, mock or directly constructed screen cannot prove the shipping route. Report the strongest state the evidence supports, including any reason to reopen a checked item.

## Review like an investigator

- Trace one real observation to its displayed value. Check units, identity, exclusions, reference selection, corrupt input and a missing source after restart. Verify one control that should stay unchanged. For privacy changes inject dummy sensitive values and inspect stored artifacts.
- Compare task outcomes and exit codes with the fixture expectations. Intentional Gradle failures are part of a passing harness. Real builds with controlled sleeps exercise capture. Sample trends test display only. Avoid benchmarking concurrently with other builds.
- In review, lead with reproducible findings by severity, file and line, consequences and the test that would catch each. Report residual risk even when no defect is found. Never claim an unrun matrix, UI inspection or install.
- In a worker handoff give the scenario, exact commands, versions, observed results, gaps and remaining owner. The integrator verifies the combined tree before marking an item complete.
