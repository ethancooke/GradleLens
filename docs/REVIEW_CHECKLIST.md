# GradleLens review checklist

**Decision to make** — Can a developer open a project after a failure, identify what failed and explain a change from a previous success without guessing what a number means?

## Use a real project

Run `Scripts/test-capture.sh` from the repository root on an Apple Silicon Mac with Xcode 26+, JDK 21 and an installed Gradle. Set `GRADLE_BIN` to the absolute path of a Gradle executable if it is not on PATH. The script uses `JAVA_HOME` if set, then tries Android Studio's JBR. The local matrix covers Gradle 9.7.0, 9.7.1 and 9.8.2.

The script copies [BuildLab](../Examples/BuildLab/build.gradle) to a fresh `.build/lab.XXXXXX/BuildLab`, runs Gradle offline, checks each exit and replays the evidence through Swift. Three red Gradle outcomes are deliberate. Wait for all four BuildLab tests to pass. Use the **launch command printed at the end**. It includes `--review` for an in-memory history and disables helper changes. You can reuse that same folder across launches. No global installation is needed.

## First five minutes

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
