# Privacy and local storage

GradleLens has no accounts, telemetry, analytics, crash upload or server. The native app reads local evidence. It does not launch Gradle. The app is distributed outside the App Store without App Sandbox. The local-only behavior is an application design choice, not an OS network restriction.

## Files and commands

- Opening a project reads Gradle scripts, wrapper properties and local reports. Manage projects previews the folders or Android Studio / IntelliJ recents you choose. Applying these sources enables periodic discovery while the app runs. You can stop each source and separately uncheck existing projects to pause them.
- **Workspace now** reads metadata from the local Gradle build cache and invokes local Git for branch, commit, working-tree status and recent commit details. No fetch or push is requested.
- **Inspect log or JUnit XML** reads the single file you choose into memory. The summary may show task, suite, class and test names, durations, outcomes and retries. JUnit assertion messages, stack traces and test output are omitted. Configuration cache and dependency failure explanations show categories and line numbers, omitting property names, values, paths, dependency coordinates and repository locations from those messages. The app discards this view when dismissed. It does not save the selected file or use it to change outcomes.
- **Copy command** puts a command with the helper path on the system clipboard. **Reveal** opens Finder.

## Capture is optional

The separate terminal launcher runs your chosen executable and arguments. Your wrapper and build may download dependencies, contact services or run arbitrary code as usual. GradleLens adds no upload. Its helper runs inside Gradle. Installing through Manage projects or Settings affects the Gradle home shown there, normally `~/.gradle/init.d/gradlelens.init.gradle` and `~/.gradle/gradlelens/gradlelens-collector.jar` (upgrading any recognized older `gradlelens.init.gradle.kts`). Removing a recognized copy requires confirmation and moves it to Trash while preserving unrelated init scripts and project selections. The launcher usually supplies the bundled helper for one invocation only.

The installed helper checks JVM compatibility (Java 21+) and collector JAR integrity before loading any collector classes. On incompatible daemon JVMs (such as JDK 17) or when the JAR is missing or damaged, the bootstrap skips capture without altering the build outcome or writing a report. On supported JVMs, it reads the included project paths from `$GRADLE_USER_HOME/gradlelens/projects-v1.txt` at run completion and only writes automatic reports for those exact roots. Other processes with access to that file can read the paths. Removing the helper in Settings clears the list. The terminal launcher explicitly requests a report for that invocation regardless of inclusion.

New records live in `<project>/.gradle/gradlelens/runs/`. They include run IDs, schema and collector versions, times, task names and paths, outcomes, categorized reasons, cache eligibility categories, exclusions, selected options, working directory relative to the root, Gradle and JVM versions, failure class, live JVM test metadata (task, suite, class, method name, attempt number, duration, outcome and failure count — without assertion text, stack traces or test output), and available Git branch and revision. The launcher adds client timestamps, exit code, session identity and selected explicit flags. It does not save raw terminal streams, arbitrary property values, stack traces or exception messages by default. Task, test, branch and project names can themselves be sensitive. Old JSON and HTML may contain more information. Keep generated folders out of version control and review files before sharing them.

## Optional private diagnostics

Raw console output, test assertions, stack traces and searchable line links are off by default (`PrivateDiagnosticsPolicy.defaultOff`) and require separate per-category opt-in. Before any opted-in diagnostic text is stored locally or exported, `DiagnosticRedactor` strips credentials, Bearer/Basic headers, URL credentials and sensitive query strings, PEM private keys, cloud/API tokens, JWTs and user home paths, enforces per-entry and total byte caps, applies retention expiry and supports explicit removal or full purge.

## Sharing, deep links and local MCP access

- **Portable scans** preview the selected data before export. Defaults omit local file locations, Git metadata, script traces, dependency graphs and private diagnostics. When an absolute path is detected in a label, GradleLens removes everything from that path to the end of the field because a space or parenthesis may belong to a filename. Credential filters cover known patterns. Review the preview before sharing. Project names, test labels and unrecognized secrets can still be sensitive. Import checks the schema and size (up to 16 MiB), rejects symlinks and malformed content, repeats sanitization and isolates shared scans from local baselines. It never executes scan contents or follows embedded file references.
- **Local deep links (`gradlelens://`):** Reopen specific runs, comparisons, tasks, tests or permitted redacted console ranges read-only. Forgotten projects, expired evidence and unpermitted console links return safe unavailable messages without launching Gradle or opening arbitrary filesystem paths.
- **Read-only local MCP access:** Disabled by default (`MCPAccessPolicy.defaultOff`) and scoped strictly to an explicit per-project allowlist. Connected local clients can only invoke read-only `list_runs`, `compare_builds` and `query_test_outcomes` for approved projects, never receive private diagnostics or unselected project data, and lose access immediately upon revocation.

## Input and script tracing

The helper extracts up to 16 filtered task input names from recognized English Gradle change reasons. It discards raw reason text, property values and input file paths. Input and task names can be sensitive. Name filters reduce exposure and cannot guarantee redaction of every sensitive identifier.

The optional **Trace project properties and build scripts** checkbox adds `--explain` to one launcher command. It stages filtered `-P` and `--project-prop` names in the private session directory, then removes the staging file after Gradle exits. Interrupted invocations may leave staging files. The report and SQLite snapshot retain these names, relative script paths, file fingerprints, and filtered literal property and task rule references with line numbers. There are no individual value fingerprints. Whole-file fingerprints can reveal that two files have identical contents. Normal Gradle console output, logs and Gradle's own caches are outside this policy.

**View source** shows nearby lines from a matching local script in memory only. No script text is copied to the report or index. Close the preview before screen sharing.

## Retention

- The normal index at `~/Library/Application Support/GradleLens/history.sqlite` stores discovery choices, watched folders, excluded paths, project and source paths, run summaries and normalized task and phase details. SQLite may create adjacent WAL and shared memory files. This is ordinary local storage with no application-level encryption or automatic expiry. OS backups and sync rules can apply.
- **Forget project** removes that project’s indexed history and keeps an exclusion for its path to prevent automatic reimport. It does not erase source files, backups, Trash or free pages securely. To retire capture, disable the helper, forget the project and manage generated evidence in the project separately. Remaining source files can be reimported.
- The last project path and onboarding preference use local defaults. `--review` uses an in-memory history, suppresses updates to those preferences and disables helper changes.
- The developer test script deliberately keeps disposable projects, Gradle homes, logs and database copies under ignored `.build/lab.*` directories for local investigation. Remove those generated folders after review when no longer needed.

There are no third-party runtime SDKs. See [NOTICE](NOTICE).
