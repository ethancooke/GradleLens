# Configuration attribution probe (Gradle 9)

Offline lab verifying what Gradle's public lifecycle APIs measure for settings, projects, scripts, plugins, and `afterEvaluate` callbacks — without internal APIs or tracked project edits — and confirming honest `.missing` coverage on configuration-cache reuse.

## Environment tested

- **Gradle:** 9.8.2
- **Launcher / Daemon JVM:** 21.0.10 (JetBrains s.r.o. `21.0.10+-117844308-b1163.108`)
- **Platform:** Apple Silicon macOS
- **Flags:** `--offline --warning-mode=fail --console=plain` (plus `--no-configuration-cache` and `--configuration-cache`)

## Reproduce

```sh
Scripts/Probes/config-attribution-lab/run-probe.sh
```

The script builds a disposable multi-module project under `.build/lab.config-attr.*` with root + three subprojects (`:fast-lib`, `:slow-app`, `:plain-util`) and a local `buildSrc` plugin `com.example.SlowConventionPlugin` applied **only** to `:slow-app`. The plugin sleeps ~350 ms inside `Plugin.apply(Project)` and registers an `afterEvaluate` callback sleeping ~150 ms. The script runs a clean control (no init script), an observed run without configuration cache (`no-cc`), a configuration-cache store run (`cc-store`), and a configuration-cache reuse run (`cc-reuse` with identical `-P` properties so CLI changes do not invalidate the cache entry), then executes `GRADLELENS_CONFIG_ATTR_LAB="$lab" swift test --filter ConfigurationAttributionTests`.

## Observed timings (Gradle 9.8.2)

### `no-cc` (`--no-configuration-cache`, warm daemon)

- Settings (`beforeSettings`..`settingsEvaluated`): `2 ms`
- Project evaluation envelope (`projectsLoaded`..`projectsEvaluated`): `586 ms`
- Ground truth emitted by `SlowConventionPlugin`:
  - `apply`: `354 ms`
  - `afterEvaluate`: `155 ms`

| Project | `beforeProject`..`afterProject` | `afterEvaluate` window | Inclusive total | `afterEvaluate` ran after `gradle.afterProject` |
| --- | ---: | ---: | ---: | --- |
| `:slow-app` | `357 ms` | `158 ms` | `516 ms` | yes |
| `:` | `19 ms` | `1 ms` | `23 ms` | yes |
| `:fast-lib` | `2 ms` | `0 ms` | `3 ms` | yes |
| `:plain-util` | `2 ms` | `0 ms` | `2 ms` | yes |

Plugin hook observation on `:slow-app`:
- `PluginContainer.whenPluginAdded` saw `com.example.SlowConventionPlugin` at offset `357 ms` from `beforeProject` (`deltaSincePrevMs = 356 ms`).

### `cc-store` (`--configuration-cache`, entry stored)

- Settings: `1 ms`
- Project evaluation envelope: `576 ms`
- Ground truth: `apply = 355 ms`, `afterEvaluate = 155 ms`
- `:slow-app`: `beforeToAfterProjectMs = 360 ms`, `afterEvalWindowMs = 157 ms`, `inclusiveMs = 518 ms`
- `:`: `4 ms`, `:fast-lib`: `2 ms`, `:plain-util`: `2 ms`
- Console: `Configuration cache entry stored.`

### `cc-reuse` (`--configuration-cache`, entry reused)

- Console: `Configuration cache entry reused.`
- Configuration callbacks executed: `0`
- Ground truth lines emitted: `0`
- `report-cc-active.json` written: `false`
- Resulting coverage: `.missing` (never reported as `0 ms`)

## Honest public-API findings

Read-only reflection metadata check confirmed:
- `BuildEventsListenerRegistry` exposes only `onTaskCompletion`.
- `PluginContainer` exposes `whenPluginAdded`, `withId`, `withType`, `all`, etc. — **no** `beforePluginApply` hook.
- `PluginManager` exposes `apply`, `findPlugin`, `hasPlugin`, `withPlugin` — **no** `beforePlugin` hook.
- `org.gradle.internal.operations.BuildOperationListener` exists only in internal Gradle packages and is **not** used by this probe or collector.

| Granularity | Public Gradle 9 API status | Honest caveat |
| --- | --- | --- |
| Settings | **Measured directly** (`beforeSettings` → `settingsEvaluated`) | Covers settings evaluation for the root build; `buildSrc` executes as a separate nested Gradle build (`gradle.parent != null`). |
| Project evaluation envelope | **Measured directly** (`projectsLoaded` → `projectsEvaluated`) | Wall-clock envelope across all projects in the root build. |
| Per-project script + synchronous plugin apply | **Measured directly** (`beforeProject` → `gradle.afterProject`) | On Gradle 9.8.2, `gradle.afterProject` fired **before** `project.afterEvaluate` callbacks on every project (`:` `19 ms` vs `23 ms`, `:slow-app` `357 ms` vs `358 ms`, followed by the `155 ms` plugin callback). |
| Per-project `afterEvaluate` callbacks | **Bounded window** (early `project.afterEvaluate` → next project's `beforeProject` or `projectsEvaluated`) | Public API has no `afterAllAfterEvaluate` callback per project. Upper-bounding by the next project works sequentially, but cannot separate overlapping callbacks under parallel/isolated evaluation. |
| Individual `Plugin.apply(...)` duration | **Unavailable directly** | `PluginContainer.whenPluginAdded` fires **after** `Plugin.apply` returns. Elapsed delta since the previous plugin event includes any intervening build-script execution and must not be added on top of script time. |
| Individual build script file vs applied plugins | **Unavailable directly** | Script execution and synchronous `Plugin.apply` calls sit together inside `beforeProject`..`gradle.afterProject`. |
| Configuration-cache reuse | **Skipped entirely** (`.missing`) | All configuration callbacks are skipped on reuse. Missing timings must stay `.missing` (`nil`), never `0 ms`. |

## No double-counting rule

In `GradleLensCore` (`ConfigurationAttribution.swift`):
- `:slow-app`'s inclusive total (`~516 ms`) encompasses both its script/plugin bracket (`~357 ms`) and its `afterEvaluate` callback window (`~158 ms`).
- Nested child nodes (`plugin`, `script`, `callback`) compute `nestedDuration = min(inclusiveDuration, rawChildrenDuration)` and `selfDuration = max(0, inclusiveDuration - nestedDuration)`.
- `ConfigurationAttributionReport.summedProjectDuration` sums **only** top-level project inclusive durations, so nested plugin/callback/script contributors never inflate totals.
- If overlapping child durations exceed their parent's wall-clock duration by more than `1 ms`, `hasOverlapOverflow` flags the node and clamps `selfDuration` at `0 ms`.
