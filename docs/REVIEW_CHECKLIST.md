# GradleLens review checklist

**Decision to make** — Can a developer open a project after a failure, identify what failed and explain a change from a previous success without guessing what a number means?

## Use a real project

Run `Scripts/test-capture.sh` from the repository root on an Apple Silicon Mac with Xcode 26+, JDK 21 and an installed Gradle. Set `GRADLE_BIN` to the absolute path of a Gradle executable if it is not on PATH. The script uses `JAVA_HOME` if set, then tries Android Studio's JBR. The local matrix covers Gradle 9.7.0, 9.7.1 and 9.8.2.

The script copies [BuildLab](../Examples/BuildLab/build.gradle) to a fresh `.build/lab.XXXXXX/BuildLab`, runs Gradle offline, checks each exit and replays the evidence through Swift. The three failures in BuildLab and two in the sibling Diagnosis project are deliberate. Wait for the BuildLab tests to pass. The script prints a launch command for each project. Each includes `--review` for an in-memory history and disables helper changes. You can reuse that same folder across launches. No global installation is needed.

## Diagnose a slowdown in 30 seconds

Use the printed **Investigate slow builds** command to open Diagnosis. This is a real, controlled Gradle workload with artificial delays. Timings vary by machine.

- [ ] Start a timer when Overview appears. Identify the slower task and the evidence for the slowdown before opening the source. Expect 12 reports for `checkStore`, two failures and ten successful timings.
- [ ] The latest three matching successes should be slow. Open `:checkout:validateSection` to compare its roughly 2.2 seconds with earlier executions around 650ms. The fixture also serializes work that previously overlapped.
- [ ] Check **Where the extra time went**. Look for slower checkout validation, two render tasks with changed inputs and validation tasks that stopped overlapping. Add the three signed changes and the smaller changes. They should match the net delta within rounding. Expand the remaining findings to inspect reuse. Reuse should fall from a median of 40% to 0%.
- [ ] **Review baseline** should list seven earlier successful builds. **Compare with typical run** opens the real run closest to the median against the latest success. The immediately preceding success was already slow.
- [ ] Return to **Overview**. Find **Recurring task failures** and inspect the latest failed `:checkStore`. The two failures should be absent from the timing baseline.
- [ ] Open **Capture health**. Confirm review mode, the last client timing, Gradle and JDK versions and no import issues. Review mode leaves the installed helper alone.

### Verify the cause against the source

After reviewing the app, compare the [fixture invocation](../Scripts/test-capture.sh) and [task definitions](../Examples/BuildLab/build.gradle). The three slow runs use `-Pserialized`, which increases checkout validation from 650ms to 2,200ms and makes checkout rendering wait for catalog validation. Each run changes `-Pedition`, an input to both render tasks. The **Inputs and build scripts** panel should show `-Pserialized` on three of three slow runs and zero of seven baseline runs. Use **View source** to see the guard, ordering call and checkout delay. The changed task input should name `edition` for both render tasks. The actual values remain in the test harness.

- [ ] Open **Isolate**. Compare the third chronological run with the second. Only `-Pserialized` was added. Both render tasks should still reuse outputs. Compare the fifth with the fourth. Both renders should report a changed `edition` while checkout validation stays near 650ms.
- [ ] Open **RuleChange**. Compare the two runs. Look for an added `mustRunAfter` reference and verify the line. Swap A/B to see it as removed. A preview for the original version must be withheld if the file no longer matches.


## First five minutes with BuildLab

Use the first printed launch command for the original BuildLab project and choose **Runs**.

Runs are listed newest first. Keep the default unfiltered order when counting rows. Exact times vary by machine.

- [ ] **Start with the top row.** See 12 records and a failed `verifyShop`. Find `:verifyShop`, the failure class, client exit 1 and the original source. Can you identify the failed task in under ten seconds?
- [ ] **Compare with last success.** A should be the preceding successful `verifyShop`. B failed. The app should warn about early termination and withhold a speed verdict. Swap A/B and press ⌘R. Both choices should survive. Choose Done.
- [ ] **Check the original output.** Choose **Inspect log or JUnit XML** on the failure. Use ⇧⌘G in the picker to open the parent of BuildLab and select `failure.log`. Expect a failed task and line references. Open that file separately to verify the full message “Order verification failed”. Dismiss the summary. The verdict stays the same.
- [ ] **Filter to Failed.** Find a failed task, a build script failure and a missing task. The last two have no failing task events. Clear the filter. Try an unmatched search and clear it.
- [ ] **Find the changed input.** Select the third oldest run (tenth from the top). Both render tasks changed from UP-TO-DATE to Executed. Find **Input changed** and compare with the previous match. The app should explain the observed change without guessing which property changed. The fixture changed `edition` from blue to green.
- [ ] **Read the timeline.** On that same run select either render task. The render tasks overlap. Summed work exceeds busy time. Inspect the task's recent results and look for FROM-CACHE on the restoration run.
- [ ] **Inspect Trends.** Select plain `verifyShop` and **All**. Expect eight records, two failures, a 25% failure rate, six samples for timing, P50, P90, P99 and a small-sample warning. Select a point and return using Back to Trends. Forced execution, excluded tasks, clean and missingTask have separate command entries.

For longer histories, try [the simulated percentile dashboard](TRENDS.md).

## Further checks

- [ ] Right-click the forced run (fourth oldest) and pin it as A. Select the changed-input run as B. Expect a build options difference and evidence-only comparison. Repeat with the excluded run (fifth oldest) and check which task was only observed on one side.
- [ ] Select the seventh oldest run, directly after clean in chronological order. Both render tasks should be FROM-CACHE. Refresh twice and relaunch using the same printed command. Expect the same count. The fixture already cleaned the output directories with the app closed.
- [ ] Open the sibling `Direct` project in the project menu. Expect two task spans and one client elapsed measurement. The included build contributes `:tools:compileTools`. The client used one worker and explicitly disabled the build cache and parallel execution. A manual comparison across measurement types should withhold a speed verdict.
- [ ] Open **Workspace now**. Distinguish current repository and cache information from recorded run data. The lab is nested inside the GradleLens checkout, so current Git may describe the enclosing repository.
- [ ] Resize the window. Try keyboard selection, light and dark appearances, VoiceOver, long task names and the inspector. Check that durations and outcomes remain legible and that the comparison can be exited without losing your place.
- [ ] Check **Settings** in review mode. Installing and removing a helper should be disabled. Quit. In normal mode review any legacy helper warning before trying a trusted project.

## Check configuration cache explanations

Run `Scripts/test-capture.sh --probe` and use the log directory it prints. In any run detail choose **Inspect log or JUnit XML**. Check each selected file independently.

- [ ] Compare `edited.log` with `edited-reuse.log`. Expect **Stored** with a file change, then **Reused**. Check the original lines for the file name. The inspector should omit it.
- [ ] Open `property.log`, then `input.log`. A configuration property change prevents reuse. A task input change allows reuse even though both render tasks execute.
- [ ] Open `failed.log`. Verify the build failure and the stored cache entry appear together. Open `disabled.log` and expect **Unconfirmed** because ordinary console messages give no final cache verdict.
- [ ] Dismiss the sheet. The original run's outcome and duration should stay unchanged.

## Inspect test outcomes

Run [the test probe](CAPTURE_BASELINE.md#test-executions-and-retries). Open **Runs → Inspect log or JUnit XML** and choose files from the printed test evidence folder.

- [ ] Open `merged.xml`. Expect three rows. Filter **Passed on retry** for `verifiesOrder`, then **Failed** for `alwaysFails`. Each shows one retry. Assertion messages and standard output should be absent.
- [ ] Open `separate.xml`. Expect five rows and three failures. Search for `verifiesOrder` and confirm the failed and successful rows remain separate.
- [ ] Open `restored.xml`. Check that `pending` is skipped and `verifiesOrder` has a duration. The file came from the build cache. Inspecting it should leave the selected run and history unchanged.

## Inspect dependency resolution

Run [the offline dependency probe](CAPTURE_BASELINE.md#dependency-resolution). In the printed directory, open `control/missing.log` and `observed/missing.log` separately using **Runs → Inspect log or JUnit XML**.

- [ ] Each file should identify a dependency resolution failure. Check the indicated line against its own log. No repository locations or dependency coordinates should appear in the summary.
- [ ] Compare `observed/empty.log` and `observed/reuse.log` in a text editor. Only the first has an explicit empty graph. Confirm no log contains a resolution start for `unusedRuntime`.

## Project discovery

- [ ] Open **Manage projects**, choose a folder containing multiple projects and enable IDE recents. Check that the same root appears only once. Filter, select a subset, apply, then reopen the picker to verify the selections.
- [ ] Turn on automatic inclusion and uncheck one project. Create another root under a watched folder. After the next discovery pass, only the new one should be added. Unchecking the selected project should switch to another included project without deleting history.
- [ ] Use a dedicated compatible Gradle home if testing automatic capture. Run two checked projects and one unchecked project with normal Gradle commands. Check the background project badge and confirm that the unchecked project has no new automatic JSON. Turn off capture from Settings afterward.

## Automated checks and rollout

Recheck an existing fixture from the repository root by replacing the generated folder name below.

```sh
GRADLELENS_LAB="$PWD/.build/lab.XXXXXX/BuildLab" Scripts/verify.sh
```

The [integration tests](../Tests/GradleLensCoreTests/BuildLabTests.swift) compare external invocation time bounds, console outcomes, identities and task evidence against SQLite after restart. The [app tests](../Tests/GradleLensTests/BuildLabAppTests.swift) exercise navigation, filters and baseline state. Look beside BuildLab for the control log, named scenario logs, timestamp markers, concurrent clients, blocked output and composite build. The harness runs with strict warnings. These tests validate evidence and behavior. They do not benchmark performance.

Before a managed rollout, validate the signed package on supported macOS versions, real Android Studio builds and sync, the organization's wrapper/JDK combinations, large repositories, interruption and upgrade paths, cold and warm overhead, accessibility and an agreed retention policy. The collector uses incubating Gradle dataflow APIs. Treat other versions as unverified. Keep automatic installation opt-in. A controlled pilot should stop if capture changes an exit code, loses records, exposes disallowed data or reports a performance result for incompatible builds.
