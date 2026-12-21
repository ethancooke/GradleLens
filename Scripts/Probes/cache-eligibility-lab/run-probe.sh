#!/usr/bin/env bash
# Offline real-Gradle probe for cache eligibility (roadmap 2.2).
# Runs scenarios using the shipped Groovy bootstrap + compiled collector JAR,
# prints per-scenario public API observations, snapshots each run directory, and
# runs the env-gated Swift integration test against the real reports.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$ROOT"

GRADLE_BIN="${GRADLE_BIN:-$(command -v gradle || true)}"
if [[ -z "${JAVA_HOME:-}" && -x "/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin/java" ]]; then
  export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
fi
if [[ -z "$GRADLE_BIN" || ! -x "$GRADLE_BIN" ]]; then
  echo "error: Gradle not found. Set GRADLE_BIN to an installed Gradle distribution." >&2
  exit 2
fi

mkdir -p "$ROOT/.build"
LAB="$(mktemp -d "$ROOT/.build/lab.cache-eligibility.XXXXXX")"
export GRADLE_USER_HOME="$LAB/home"

cleanup() {
  "$GRADLE_BIN" --offline --stop >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "Cache eligibility lab: $LAB"

mkdir -p "$LAB/proj" "$LAB/cache" "$LAB/scenarios" "$LAB/home/init.d" "$LAB/home/gradlelens"
PROJ_REAL="$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$LAB/proj")"

cp "$ROOT/Sources/GradleLensCore/Resources/gradlelens.init.gradle" "$LAB/home/init.d/gradlelens.init.gradle"
cp "$ROOT/Sources/GradleLensCore/Resources/gradlelens-collector.jar" "$LAB/home/gradlelens/gradlelens-collector.jar"
printf "# GradleLens included projects v1\n%s\n" "$PROJ_REAL" > "$LAB/home/gradlelens/projects-v1.txt"

cat > "$LAB/proj/settings.gradle" <<EOF
rootProject.name = 'CacheEligibilityLab'
buildCache {
    local {
        directory = file('$LAB/cache')
    }
}
EOF

cat > "$LAB/proj/build.gradle" <<'EOF'
import org.gradle.api.DefaultTask
import org.gradle.api.file.RegularFileProperty
import org.gradle.api.provider.Property
import org.gradle.api.tasks.CacheableTask
import org.gradle.api.tasks.Input
import org.gradle.api.tasks.OutputFile
import org.gradle.api.tasks.TaskAction

@CacheableTask
abstract class CacheableGen extends DefaultTask {
    @Input
    abstract Property<String> getMessage()

    @OutputFile
    abstract RegularFileProperty getOutputFile()

    @TaskAction
    void run() {
        outputFile.get().asFile.parentFile.mkdirs()
        outputFile.get().asFile.text = message.get()
    }
}

abstract class NonCacheableGen extends DefaultTask {
    @Input
    abstract Property<String> getMessage()

    @OutputFile
    abstract RegularFileProperty getOutputFile()

    @TaskAction
    void run() {
        outputFile.get().asFile.parentFile.mkdirs()
        outputFile.get().asFile.text = message.get()
    }
}

tasks.register('cacheableTask', CacheableGen) {
    message = 'hello'
    outputFile = layout.buildDirectory.file('cacheable.txt')
}

tasks.register('nonCacheableTask', NonCacheableGen) {
    message = 'hello'
    outputFile = layout.buildDirectory.file('non-cacheable.txt')
}

tasks.register('cacheIfFalseTask', CacheableGen) {
    message = 'hello'
    outputFile = layout.buildDirectory.file('cache-if-false.txt')
    outputs.cacheIf { false }
}

tasks.register('noOutputsTask') {
    doLast {
        logger.lifecycle('no outputs task executed')
    }
}

tasks.register('cleanOutputs', Delete) {
    delete layout.buildDirectory
}
EOF

run_scenario() {
  local name="$1"
  shift
  local runs_dir="$LAB/proj/.gradle/gradlelens/runs"
  rm -rf "$runs_dir"
  "$GRADLE_BIN" -p "$LAB/proj" --offline --console=plain --warning-mode fail "$@" > "$LAB/$name.log" 2>&1
  local dest="$LAB/scenarios/$name/.gradle/gradlelens/runs"
  mkdir -p "$dest"
  cp "$runs_dir"/scan-*.json "$dest/"
  python3 - "$name" "$dest" "$LAB/$name.log" <<'PY'
import json, pathlib, sys
name, dest, log_path = sys.argv[1], pathlib.Path(sys.argv[2]), pathlib.Path(sys.argv[3])
files = sorted(dest.glob("scan-*.json"))
assert len(files) == 1, f"{name}: expected 1 report, got {len(files)}"
data = json.loads(files[0].read_text())
assert data["schemaVersion"] == 2
assert data["collectorVersion"] == "0.4.0"
cc_line = ""
for line in log_path.read_text().splitlines():
    if "Configuration cache entry" in line or "Reusing configuration cache" in line:
        cc_line = line
        break
print(f"=== {name} ({cc_line or 'no-cc'}) ===")
for t in sorted(data["tasks"], key=lambda r: r["path"]):
    print(f"  {t['path']}: result={t['result']} eligibility={t.get('cacheEligibility')} reason={t.get('cacheEligibilityReason')!r} reasons={t.get('reasons')}")
PY
}

BASE_TASKS=(cacheableTask nonCacheableTask cacheIfFalseTask noOutputsTask)

run_scenario "01-first-build-cache"      --build-cache "${BASE_TASKS[@]}"
run_scenario "02-repeat-up-to-date"      --build-cache "${BASE_TASKS[@]}"
run_scenario "03-clean"                  --build-cache cleanOutputs
run_scenario "04-after-clean-from-cache" --build-cache "${BASE_TASKS[@]}"
run_scenario "05-no-build-cache"         --no-build-cache "${BASE_TASKS[@]}"
run_scenario "06-clean-before-cc"        --build-cache cleanOutputs
run_scenario "07-cc-store"               --build-cache --configuration-cache "${BASE_TASKS[@]}"
run_scenario "08-cc-prime-up-to-date"    --build-cache --configuration-cache "${BASE_TASKS[@]}"
run_scenario "09-cc-reuse-up-to-date"    --build-cache --configuration-cache "${BASE_TASKS[@]}"
run_scenario "10-cc-clean"               --build-cache cleanOutputs
run_scenario "11-cc-reuse-from-cache"    --build-cache --configuration-cache "${BASE_TASKS[@]}"
run_scenario "12-cc-with-no-build-cache" --no-build-cache --configuration-cache "${BASE_TASKS[@]}"

GRADLELENS_CACHE_ELIGIBILITY_LAB="$LAB" swift test --filter CacheEligibilityTests/realGradleCacheEligibilityLab
