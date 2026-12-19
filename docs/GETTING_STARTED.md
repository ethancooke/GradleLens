# Getting started

GradleLens is a local developer tool for Apple Silicon Macs on macOS 14 or later. The app reads files. You choose which builds to run, in your own terminal or IDE. Use trusted projects. The terminal launcher invokes the Gradle executable you supply, with your normal permissions, environment and network behavior.

## Try the review project

With Xcode 26+, JDK 21 and an installed Gradle 9.7.0, 9.7.1 or 9.8.2, run `Scripts/test-capture.sh` from this checkout. It uses a fresh working copy and Gradle home. Follow the printed launch command and [review checklist](REVIEW_CHECKLIST.md). Three failures are intentional. The demo works without installing a helper in your home.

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
| **Inspect log or JUnit XML** | In-memory line references, classifications or failing test names | Choose one UTF-8 file up to 4 MiB. The app cannot authenticate its association to the run. |

**Before using automatic capture**, test one terminal invocation first. Settings installs a script into the Gradle home shown in that window. Every build using that home can load it. Use a dedicated home for compatible builds. IDE and terminal homes can differ. A previously installed helper can affect every build even while GradleLens is closed. Settings offers **Update helper** for a recognized older copy, **Reinstall helper** for the current version and **Move helper to Trash** for either. Each change requires confirmation. Review other modified copies manually. Relaunch normally to manage this setting if you started with `--review`.

## When a run is missing

Check the selected project root, then look for `.gradle/gradlelens/runs/scan-*.json` or `build/reports/profile/profile-*.html`. Review any import issues above the detail view. Output paths customized by a project may be outside these directories. GradleLens does not mine daemon logs or infer previous builds from cache files. Multiple artifacts from a single invocation can appear separately because time alone cannot prove a match.

Opening normal history upgrades the local index. Old inferred successes become unknown unless supported by reimported evidence. Old summaries without source files can lack task detail. **Forget project** removes its index including stored snapshots after confirmation. Original reports remain and will be indexed if reopened. See [privacy and retention](../PRIVACY.md).
