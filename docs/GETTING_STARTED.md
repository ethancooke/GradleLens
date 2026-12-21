# Getting started

GradleLens is a local developer tool for Apple Silicon Macs on macOS 14 or later. The app reads files. You choose which builds to run, in your own terminal or IDE. Use trusted projects. The terminal launcher invokes the Gradle executable you supply, with your normal permissions, environment and network behavior.

## Try the review project

With Xcode 26+, JDK 21 and an installed Gradle 9.7.0, 9.7.1 or 9.8.2, run `Scripts/test-capture.sh` from this checkout. It uses a fresh working copy and Gradle home. Follow the printed launch command and [review checklist](REVIEW_CHECKLIST.md). The script prints launch commands for BuildLab, Diagnosis, Isolate and RuleChange. Three failures in BuildLab and two in Diagnosis are intentional. The demo works without installing a helper in your home.

## Check a project at a glance

Open **Overview** to review recent outcomes, compare a command with earlier successes and follow a finding to the task history. The [insights guide](TRENDS.md#how-insights-work) explains the baseline and alert thresholds.

Choose **Capture health** to review the helper path, project inclusion, latest report, measurement source, Gradle and JDK, import problems and total local index size. **Check again** refreshes the evidence without running Gradle. A configured helper can still miss builds using a different Gradle home. A task-only report can come from a manually supplied init script. The configuration cache option alone cannot prove a cache hit.

## Trace a change

1. Select **Capture a run** and check **Trace project properties and build scripts**. Copy the command and use it in the project root. From a checkout, the equivalent invocation is `/bin/zsh -f /path/to/GradleLens/Sources/GradleLensCore/Resources/gradlelens-run.zsh --explain ./gradlew build`.
2. Capture both runs with the option enabled. Use a trusted checkout, keep the tasks and options fixed and vary one input at a time. Return to **Overview** or select the later run and **Compare with previous match**.
3. Look under **Inputs and build scripts** for added or omitted command-line property names, changes in script fingerprints and literal rule references. **View source** reads the local file on demand and checks its fingerprint first. Source previews can contain private text.
4. In **Run evidence**, confirm which property names and how many script fingerprints were collected. Ordinary builds with the updated helper can also report named task inputs. Project option and script tracing requires the optional launcher switch. If you already installed an older helper, choose **Update helper** in Settings.

Gradle's changed-input reason describes its execution history for that task. An input named `edition` and a project option named `edition` may be related. Check the build logic to confirm. Command-line presence cannot establish the effective value or show a change between two values. External plugins, indirect references, comments, custom module directories and files beyond the scan limits can make script matches incomplete or misleading. See [privacy and retention](../PRIVACY.md).

## Set up automatic discovery

1. Choose **Manage projects** in the sidebar. Turn on **Find Android Studio and IntelliJ recents**, choose **Watch folder** or use both. The list previews matching projects. Folder discovery searches four levels and stops at the first Gradle root on each branch. Use **Add project** for nested builds or projects elsewhere.
2. Check projects individually, or filter by path and choose **Check shown**. **Automatically include new projects** includes current suggestions and future discoveries, respecting unchecked paths. Without it, new suggestions appear as a count in the sidebar.
3. To record ordinary IDE and terminal builds, optionally enable **Capture ordinary Gradle and IDE builds for checked projects** and choose **Apply and install helper**. This loads an init script in every build in that Gradle home. Review compatibility below. Leave it off to watch existing profiles and launcher reports only.
4. Choose **Apply** to save your list. The app checks included report folders about every three seconds while running, including projects in the background. Discovery checks run about once a minute. Select a project marked **New runs** to investigate. A new run leaves your current comparison in place.
5. Uncheck a project to pause imports and automatic report creation without losing history. Stopping a folder watch only stops discovery there. **Forget project** also deletes indexed history and excludes the path from automatic inclusion. Explicitly opening a project includes it again.

If the app is closed, an installed helper continues saving reports for the last included list. A newly created project must be discovered and included before automatic capture can begin. The terminal launcher is an explicit request to capture that invocation even for a paused project.

## Inspect your own project

1. Start the app via `swift run GradleLens` or open the installed application. Select **Open project** (⌘O) and choose the root containing your settings file. **Scan folder** (⇧⌘O) opens the discovery preview.
2. Choose **Capture a run**. Copy the command and run it from the project root. Replace `build` with the tasks you normally run. The first run may compile the helper and invalidate an existing configuration cache entry. Repeat the same command to see warm behavior.
3. Return to GradleLens or press ⌘R. New records appear first. Your existing selection stays in place while you investigate.
4. Select the newest run. Inspect the failing task or compare with the previous matching success. Click a task for its recorded reason and recent history. The **Run evidence** section identifies the source and observed options.
5. For manual comparison, right-click a run, **Pin as baseline A**, then select another as B. The change is B minus A. Use **Swap A/B**, **Inspect A**, **Inspect B** or **Done**. **Trends** groups by command. A point opens that run, with **Back to Trends** available.
6. Use **Workspace now** for present-day Git state, static project structure and the machine's local cache inventory. These can differ from the state at build time.

If using the repository helper directly, replace the first path below with the absolute path to this checkout.

```sh
/bin/zsh -f /path/to/GradleLens/Sources/GradleLensCore/Resources/gradlelens-run.zsh ./gradlew build
```

## Choose how much to collect

| Method | Available evidence | Limits |
| --- | --- | --- |
| Terminal launcher | Client elapsed, final exit, Gradle work result, tasks and recorded options | Start in the project root. Use one invocation per command. A failure before the helper loads can leave no record. |
| Init script via Gradle `-I` or Settings | Task spans, work result and reasons | No final client exit or end-to-end time. No task span if no tasks finish. |
| `./gradlew --profile build` | HTML total, reported phases and task durations | English HTML layouts only. A blank result is unknown. No automatic performance baseline. |
| **Inspect log or JUnit XML** | In-memory line references, classifications, test results, durations and explicit retries | Choose one UTF-8 file up to 4 MiB. The app cannot authenticate its association to the run. |

## Inspect a dependency failure

In **Runs**, choose **Inspect log or JUnit XML** and select the plain console log of one failed build. For recognized Gradle resolution errors, the inspector points to the configuration in the original log. When Gradle also identifies a missing module and lists the locations it searched, check the indicated line for the library name and version, then verify the repository list. The inspector omits dependency coordinates and repository locations from these messages.

## Inspect test results

In a captured run, **Repeated without retry confirmation** means Gradle reported the same task, suite, class and test name more than once. Independent cases can share those labels even when retries are enabled. GradleLens keeps any observed failure visible. For evidence that a later pass was a retry, inspect the merged JUnit XML for that invocation.

In **Runs**, choose **Inspect log or JUnit XML**. Select a single XML report, usually under the module's `build/test-results/test/` directory. Search for a class or test name, or filter for failures, passes on retry and skips.

GradleLens counts the test case rows in the file. A merged report can show **Passed on retry** or a failure with multiple attempts. Separate rows with the same name stay separate because they could be distinct tests. The time shown is the XML row's duration. A dash means no usable duration was recorded.

An up-to-date task or a build cache hit can leave a report on disk without executing any tests. Opening a report never adds executions to the selected run or to history.

**Before using automatic capture**, test one terminal invocation first. Settings installs a script into the Gradle home shown in that window. Every build using that home can load it. Use a dedicated home for compatible builds. IDE and terminal homes can differ. A previously installed helper can affect every build even while GradleLens is closed. Settings offers **Update helper** for a recognized older copy, **Reinstall helper** for the current version and **Move helper to Trash** for either. Each change requires confirmation. Review other modified copies manually. Relaunch normally to manage this setting if you started with `--review`.

## Check configuration cache reuse

Open **Runs** and select **Inspect log or JUnit XML**. Choose the plain console log of one completed build. GradleLens looks for English Gradle messages in the selected file. The summary belongs to that file alone and leaves the selected run and trends unchanged.

- **Reused** means Gradle reported loading an existing configuration. Tasks can still execute when their own inputs change.
- **Stored** means Gradle reported saving an entry. Check the reason below it. A new task selection may have no entry yet, or a changed file or property may have prevented reuse. Even a failed build can report a stored entry.
- **Unconfirmed** means the file contains no recognized final cache message or the messages disagree. A recorded activation flag alone cannot confirm reuse.

Use the line numbers to find details in your original log. The summary omits property names and file paths from cache explanations. The app cannot derive a configuration duration from a cache result.

## When a run is missing

Check the selected project root, then look for `.gradle/gradlelens/runs/scan-*.json` or `build/reports/profile/profile-*.html`. Review any import issues above the detail view. Output paths customized by a project may be outside these directories. GradleLens does not mine daemon logs or infer previous builds from cache files. Multiple artifacts from a single invocation can appear separately because time alone cannot prove a match.

Opening normal history upgrades the local index. Old inferred successes become unknown unless supported by reimported evidence. Old summaries without source files can lack task detail. **Forget project** removes its index including stored snapshots after confirmation. Original reports remain and will be indexed if reopened. See [privacy and retention](../PRIVACY.md).
