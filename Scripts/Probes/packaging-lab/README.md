# Packaging lab prototype (Roadmap 1.4)

Self-contained, offline lab prototype comparing the current Kotlin DSL init script (`Sources/GradleLensCore/Resources/gradlelens.init.gradle.kts`) against a minimal Groovy init-script bootstrap loading a locally compiled collector JAR (`com.gradlelens.collector.GradleLensPlugin`).

Nothing under `Sources/`, `Tests/`, `docs/`, `roadmap.md`, or `Scripts/test-capture.sh` is modified by this lab.

## Layout

- `build-collector.sh` — compiles `src/**/*.java` offline with JDK 21 (`javac --release 21 -Xlint:all`) against the installed Gradle distribution's `lib/*.jar` (resolving Homebrew symlinks to `libexec/lib` when needed) and packages `gradlelens-collector.jar` (defaults to `.build/packaging-lab/gradlelens-collector.jar`).
- `src/com/gradlelens/collector/` — pure Java 21 port of `GradleLensPlugin`, `GradleLensFinish`, `GradleLensCollector`, and a zero-dependency RFC 8259 `JsonWriter`. Preserves `schemaVersion: 2`, `collectorVersion: "0.2.0"`, execution-time UUID identity, `FlowAction` `BuildWorkResult` handling, outcome/reason categorization, `changedInputs`, script tracing/SHA-256 fingerprints, git HEAD/commit reading, and execution-time `projects-v1.txt` inclusion checking.
- `gradlelens-bootstrap.init.gradle` — minimal Groovy DSL bootstrap (avoids Kotlin DSL init-script compilation on fresh Gradle homes) that loads `gradlelens/gradlelens-collector.jar` from `gradle.gradleUserHomeDir` via `initscript { dependencies { classpath files(...) } }`.
- `gradlelens-bootstrap.init.gradle.kts` — optional minimal Kotlin DSL bootstrap for isolating Groovy vs Kotlin bootstrap overhead.
- `benchmark-packaging.py` — offline harness modeled on `Scripts/benchmark-capture.py`. Compares `off`, `kts-included`, `kts-excluded`, `jar-bootstrap-included`, and `jar-bootstrap-excluded` (plus optional `--include-kts-bootstrap`), rotates execution order per step and fresh home, validates report parity (schema, keys, tasks, reasons, `changedInputs`, git metadata, session trace, config-cache reuse, exit codes, toggle-off on cached config, zero reports when excluded), and emits JSON + Markdown summary tables.

## Design note: excluded projects and configuration-cache reuse

Just like `gradlelens.init.gradle.kts`, this prototype evaluates `gradlelens/projects-v1.txt` inside `GradleLensCollector.close()` rather than skipping `apply` during configuration. That preserves identical toggle behavior on cached configurations: excluding a project after its configuration cache entry was stored immediately suppresses reports, and re-including it resumes capture without invalidating the configuration cache.

## Commands

Build only the JAR offline:

```sh
Scripts/Probes/packaging-lab/build-collector.sh
```

Quick parity smoke check (1 fresh home, 1 repetition):

```sh
python3 Scripts/Probes/packaging-lab/benchmark-packaging.py --quick
```

Full quiet multi-fresh-home benchmark (run on an idle machine):

```sh
python3 Scripts/Probes/packaging-lab/benchmark-packaging.py --fresh-homes 3 --repetitions 9
```

Include minimal Kotlin DSL bootstrap comparison:

```sh
python3 Scripts/Probes/packaging-lab/benchmark-packaging.py --fresh-homes 3 --repetitions 9 --include-kts-bootstrap
```
