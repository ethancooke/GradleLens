#!/usr/bin/env bash
# Offline real-Gradle 9 probe for configuration cost attribution (roadmap 3.3).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
LAB_DIR="$(cd "$(dirname "$0")" && pwd)"

if [[ -z "${JAVA_HOME:-}" || ! -x "${JAVA_HOME}/bin/java" ]]; then
    FALLBACK_JBR="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
    if [[ -x "${FALLBACK_JBR}/bin/java" ]]; then
        export JAVA_HOME="${FALLBACK_JBR}"
    fi
fi

GRADLE_BIN="${GRADLE_BIN:-$(command -v gradle || true)}"
if [[ -z "$GRADLE_BIN" || ! -x "$GRADLE_BIN" ]]; then
    echo "Gradle executable not found. Set GRADLE_BIN or install gradle." >&2
    exit 1
fi

mkdir -p "$ROOT/.build"
LAB="$(mktemp -d "$ROOT/.build/lab.config-attr.XXXXXX")"
echo "Config attribution probe lab: $LAB"

PROJECT="$LAB/project"
export GRADLE_USER_HOME="$LAB/gradle-home"
mkdir -p "$PROJECT/buildSrc/src/main/groovy/com/example" \
    "$PROJECT/fast-lib" \
    "$PROJECT/slow-app" \
    "$PROJECT/plain-util" \
    "$GRADLE_USER_HOME"

cat > "$PROJECT/settings.gradle" <<'EOF'
rootProject.name = 'config-attr-lab'
include 'fast-lib', 'slow-app', 'plain-util'
EOF

cat > "$PROJECT/build.gradle" <<'EOF'
tasks.register('rootMarker') {
    doLast {
        logger.lifecycle('rootMarker ok')
    }
}
EOF

# Local buildSrc convention plugin applied ONLY to :slow-app.
# Sleeps ~350ms inside Plugin.apply(...) and registers an ~150ms afterEvaluate callback.
cat > "$PROJECT/buildSrc/build.gradle" <<'EOF'
plugins {
    id 'groovy'
}
EOF

cat > "$PROJECT/buildSrc/src/main/groovy/com/example/SlowConventionPlugin.groovy" <<'EOF'
package com.example

import org.gradle.api.Plugin
import org.gradle.api.Project

class SlowConventionPlugin implements Plugin<Project> {
    @Override
    void apply(Project project) {
        long applyStart = System.nanoTime()
        Thread.sleep(350L)
        long applyMs = Math.round((System.nanoTime() - applyStart) / 1_000_000.0d)
        println "GROUND_TRUTH plugin=com.example.SlowConventionPlugin|project=${project.path}|phase=apply|durationMs=${applyMs}"

        project.afterEvaluate {
            long cbStart = System.nanoTime()
            Thread.sleep(150L)
            long cbMs = Math.round((System.nanoTime() - cbStart) / 1_000_000.0d)
            println "GROUND_TRUTH plugin=com.example.SlowConventionPlugin|project=${project.path}|phase=afterEvaluate|durationMs=${cbMs}"
        }

        def projectPath = project.path
        project.tasks.register('slowMarker') {
            doLast {
                logger.lifecycle("slowMarker ok for ${projectPath}")
            }
        }
    }
}
EOF

cat > "$PROJECT/fast-lib/build.gradle" <<'EOF'
tasks.register('fastMarker') {
    doLast {
        logger.lifecycle('fastMarker ok')
    }
}
EOF

cat > "$PROJECT/plain-util/build.gradle" <<'EOF'
tasks.register('utilMarker') {
    doLast {
        logger.lifecycle('utilMarker ok')
    }
}
EOF

cat > "$PROJECT/slow-app/build.gradle" <<'EOF'
apply plugin: com.example.SlowConventionPlugin
EOF

cleanup() {
    (cd "$PROJECT" && "$GRADLE_BIN" --offline --stop >/dev/null 2>&1) || true
}
trap cleanup EXIT

(cd "$PROJECT" && "$GRADLE_BIN" --version > "$LAB/version.txt" 2>&1)

# 1. Control run (no init script, no configuration cache) to verify clean baseline & warning-free fixture.
echo "=== Control run (no init script) ==="
(
    cd "$PROJECT"
    "$GRADLE_BIN" --offline --no-configuration-cache --warning-mode=fail --console=plain \
        :rootMarker :fast-lib:fastMarker :slow-app:slowMarker :plain-util:utilMarker \
        > "$LAB/control.log" 2>&1
)
grep -E '^GROUND_TRUTH |^BUILD ' "$LAB/control.log" || true

# 2. Observed run without configuration cache (warm daemon + buildSrc already compiled).
echo "=== Observed run (no configuration cache) ==="
(
    cd "$PROJECT"
    "$GRADLE_BIN" --offline --no-configuration-cache --warning-mode=fail --console=plain \
        -I "$LAB_DIR/config-attribution.init.gradle" \
        -PprobeScenario=no-cc \
        -PprobeOutput="$LAB/report-no-cc.json" \
        :rootMarker :fast-lib:fastMarker :slow-app:slowMarker :plain-util:utilMarker \
        > "$LAB/observed-no-cc.log" 2>&1
)
grep -E '^GROUND_TRUTH |^CONFIG_ATTR_|^BUILD ' "$LAB/observed-no-cc.log" || true

# 3. Configuration cache store run (callbacks execute).
# Use identical -P properties for store and reuse so changing CLI properties does not
# invalidate the configuration cache entry itself.
echo "=== Configuration cache store run ==="
(
    cd "$PROJECT"
    "$GRADLE_BIN" --offline --configuration-cache --warning-mode=fail --console=plain \
        -I "$LAB_DIR/config-attribution.init.gradle" \
        -PprobeScenario=cc \
        -PprobeOutput="$LAB/report-cc-active.json" \
        :rootMarker :fast-lib:fastMarker :slow-app:slowMarker :plain-util:utilMarker \
        > "$LAB/observed-cc-store.log" 2>&1
)
mv "$LAB/report-cc-active.json" "$LAB/report-cc-store.json"
grep -E '^GROUND_TRUTH |^CONFIG_ATTR_|^Configuration cache|^BUILD ' "$LAB/observed-cc-store.log" || true

# 4. Configuration cache reuse run (callbacks MUST be skipped -> no report file written -> Missing coverage!).
echo "=== Configuration cache reuse run ==="
(
    cd "$PROJECT"
    "$GRADLE_BIN" --offline --configuration-cache --warning-mode=fail --console=plain \
        -I "$LAB_DIR/config-attribution.init.gradle" \
        -PprobeScenario=cc \
        -PprobeOutput="$LAB/report-cc-active.json" \
        :rootMarker :fast-lib:fastMarker :slow-app:slowMarker :plain-util:utilMarker \
        > "$LAB/observed-cc-reuse.log" 2>&1
)
grep -E '^GROUND_TRUTH |^CONFIG_ATTR_|^Configuration cache|^BUILD ' "$LAB/observed-cc-reuse.log" || true
grep -q 'Reusing configuration cache.' "$LAB/observed-cc-reuse.log"

if [[ -f "$LAB/report-cc-active.json" ]]; then
    echo "ERROR: report-cc-active.json was unexpectedly written on CC reuse!" >&2
    exit 1
else
    echo "Confirmed: configuration cache reused and no configuration report written."
fi

# 5. Write probe-summary.json for env-gated Swift tests.
python3 - "$LAB" <<'PY'
import json, os, re, sys

lab = sys.argv[1]
version_text = open(os.path.join(lab, "version.txt")).read()
gradle_m = re.search(r"Gradle\s+([0-9.]+)", version_text)
jvm_m = re.search(r"Launcher JVM:\s+([^\n]+)", version_text)

def parse_kv(line):
    prefix, rest = line.split(" ", 1)
    out = {}
    for part in rest.strip().split("|"):
        if "=" in part:
            k, v = part.split("=", 1)
            out[k] = v
    return prefix, out

def parse_log(name):
    path = os.path.join(lab, f"{name}.log")
    lines = open(path).read().splitlines()
    ground_truth = []
    projects = []
    plugins = []
    summary = {}
    cc_line = ""
    api_line = {}
    for line in lines:
        if line.startswith("GROUND_TRUTH "):
            _, kv = parse_kv(line)
            ground_truth.append(kv)
        elif line.startswith("CONFIG_ATTR_PROJECT "):
            _, kv = parse_kv(line)
            projects.append(kv)
        elif line.startswith("CONFIG_ATTR_PLUGIN "):
            _, kv = parse_kv(line)
            plugins.append(kv)
        elif line.startswith("CONFIG_ATTR_SUMMARY "):
            _, kv = parse_kv(line)
            summary = kv
        elif line.startswith("CONFIG_ATTR_API "):
            _, kv = parse_kv(line)
            api_line = kv
        elif line.startswith("Configuration cache entry"):
            cc_line = line
    return {
        "groundTruth": ground_truth,
        "projects": projects,
        "plugins": plugins,
        "summary": summary,
        "configurationCacheMessage": cc_line,
        "api": api_line,
    }

no_cc = parse_log("observed-no-cc")
cc_store = parse_log("observed-cc-store")
cc_reuse = parse_log("observed-cc-reuse")

out = {
    "gradleVersion": gradle_m.group(1) if gradle_m else "unknown",
    "launcherJvm": jvm_m.group(1).strip() if jvm_m else "unknown",
    "apiSurface": no_cc["api"],
    "noCcReportPath": os.path.join(lab, "report-no-cc.json"),
    "ccStoreReportPath": os.path.join(lab, "report-cc-store.json"),
    "ccReuseReportExists": os.path.exists(os.path.join(lab, "report-cc-active.json")),
    "noCc": no_cc,
    "ccStore": cc_store,
    "ccReuse": cc_reuse,
}

out_path = os.path.join(lab, "probe-summary.json")
with open(out_path, "w") as f:
    json.dump(out, f, indent=2, sort_keys=True)
print(f"Wrote {out_path}")
PY

cleanup
trap - EXIT

echo "Running env-gated ConfigurationAttributionTests against $LAB"
if [[ -f "$ROOT/Tests/GradleLensCoreTests/ConfigurationAttributionTests.swift" ]]; then
    (cd "$ROOT" && GRADLELENS_CONFIG_ATTR_LAB="$LAB" swift test --filter ConfigurationAttributionTests)
else
    echo "Skipping swift test (ConfigurationAttributionTests.swift not yet created)"
fi
