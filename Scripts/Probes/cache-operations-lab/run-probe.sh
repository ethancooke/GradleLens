#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/../../.." && pwd)"
lab_dir="$(cd "$(dirname "$0")" && pwd)"

if [[ -z "${JAVA_HOME:-}" || ! -x "${JAVA_HOME}/bin/java" ]]; then
    fallback_jbr="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
    if [[ -x "${fallback_jbr}/bin/java" ]]; then
        export JAVA_HOME="${fallback_jbr}"
    fi
fi

gradle="${GRADLE_BIN:-$(command -v gradle || true)}"
if [[ -z "$gradle" || ! -x "$gradle" ]]; then
    echo "Gradle executable not found. Set GRADLE_BIN or install gradle." >&2
    exit 1
fi

mkdir -p "$root/.build"
lab="$(mktemp -d "$root/.build/lab.cache-ops.XXXXXX")"
echo "Cache operations probe lab: $lab"

project="$lab/project"
cache_dir="$project/local-build-cache"
export GRADLE_USER_HOME="$lab/gradle-home"
mkdir -p "$project" "$cache_dir" "$GRADLE_USER_HOME"

cat > "$project/settings.gradle" <<'EOF'
rootProject.name = 'cache-ops-lab'
buildCache {
    local {
        directory = new File(settingsDir, 'local-build-cache')
        enabled = true
    }
}
EOF

cat > "$project/build.gradle" <<'EOF'
import org.gradle.api.DefaultTask
import org.gradle.api.file.RegularFileProperty
import org.gradle.api.provider.Property
import org.gradle.api.tasks.CacheableTask
import org.gradle.api.tasks.Input
import org.gradle.api.tasks.OutputFile
import org.gradle.api.tasks.TaskAction

@CacheableTask
abstract class GenerateArtifact extends DefaultTask {
    @Input
    abstract Property<String> getEdition()

    @OutputFile
    abstract RegularFileProperty getOutputFile()

    @TaskAction
    void generate() {
        def out = outputFile.get().asFile
        out.parentFile.mkdirs()
        out.text = "edition=${edition.get()}\n"
    }
}

tasks.register('generateArtifact', GenerateArtifact) {
    edition.set(providers.gradleProperty('edition').orElse('alpha'))
    outputFile.set(layout.buildDirectory.file('generated/artifact.txt'))
}
EOF

list_cache_entries() {
    python3 - "$cache_dir" <<'PY'
import json, os, sys
cache_dir = sys.argv[1]
entries = {}
if os.path.isdir(cache_dir):
    for name in sorted(os.listdir(cache_dir)):
        if name in ("gc.properties",) or name.endswith(".lock") or name.startswith("."):
            continue
        full = os.path.join(cache_dir, name)
        if os.path.isfile(full):
            entries[name] = os.path.getsize(full)
print(json.dumps(entries, sort_keys=True))
PY
}

cleanup() {
    (cd "$project" && "$gradle" --offline --stop >/dev/null 2>&1) || true
}
trap cleanup EXIT

run_scenario() {
    local name="$1"
    local edition="$2"
    local clean_output="$3"
    local log="$lab/${name}.log"
    local before_file="$lab/${name}.before.json"
    local after_file="$lab/${name}.after.json"

    if [[ "$clean_output" == "yes" ]]; then
        rm -rf "$project/build/generated"
    fi

    list_cache_entries > "$before_file"

    local code=0
    (
        cd "$project"
        "$gradle" --offline --build-cache --no-configuration-cache \
            --warning-mode=fail --console=plain \
            -I "$lab_dir/cache-ops.init.gradle" \
            generateArtifact \
            -Pedition="$edition" \
            -PprobeScenario="$name" \
            > "$log" 2>&1
    ) || code=$?

    list_cache_entries > "$after_file"

    if [[ "$code" -ne 0 ]]; then
        echo "Scenario $name failed with exit $code" >&2
        cat "$log" >&2
        exit 1
    fi

    local out_text
    out_text="$(cat "$project/build/generated/artifact.txt")"
    if [[ "$out_text" != "edition=${edition}" ]]; then
        echo "Scenario $name produced unexpected output: $out_text" >&2
        exit 1
    fi

    echo "=== $name (edition=$edition, exit=$code) ==="
    grep -E '^> Task |^CACHE_PROBE_TASK |^CACHE_PROBE_CONFIG ' "$log" || true
}

# Capture toolchain versions once (offline).
(cd "$project" && "$gradle" --version > "$lab/version.txt" 2>&1)

# Control run without init script in a separate cache directory to confirm zero side effects.
control_project="$lab/control-project"
mkdir -p "$control_project/local-build-cache"
cp "$project/settings.gradle" "$project/build.gradle" "$control_project/"
(
    cd "$control_project"
    "$gradle" --offline --build-cache --no-configuration-cache \
        --warning-mode=fail --console=plain generateArtifact -Pedition=alpha > "$lab/control-store.log" 2>&1
    rm -rf "$control_project/build/generated"
    "$gradle" --offline --build-cache --no-configuration-cache \
        --warning-mode=fail --console=plain generateArtifact -Pedition=alpha > "$lab/control-hit.log" 2>&1
)
grep -q '^> Task :generateArtifact FROM-CACHE' "$lab/control-hit.log"

# 4 observed scenarios
run_scenario "store" "alpha" "yes"
run_scenario "hit" "alpha" "yes"
run_scenario "key-change" "beta" "no"
run_scenario "reuse-hit" "alpha" "yes"

python3 - "$lab" <<'PY'
import json, os, re, sys

lab = sys.argv[1]
version_text = open(os.path.join(lab, "version.txt")).read()
gradle_m = re.search(r"Gradle\s+([0-9.]+)", version_text)
jvm_m = re.search(r"Launcher JVM:\s+([^\n]+)", version_text)

def parse_kv(line):
    prefix, rest = line.split(" ", 1)
    out = {"_tag": prefix}
    for part in rest.strip().split("|"):
        if "=" in part:
            k, v = part.split("=", 1)
            out[k] = v
    return out

scenarios = []
api_methods = []
registry_methods = []
internal_listener = {}
op_types = []

for name in ("store", "hit", "key-change", "reuse-hit"):
    log = open(os.path.join(lab, f"{name}.log")).read().splitlines()
    before = json.load(open(os.path.join(lab, f"{name}.before.json")))
    after = json.load(open(os.path.join(lab, f"{name}.after.json")))
    new_entries = {k: v for k, v in after.items() if k not in before}
    task_info = {}
    config_info = {}
    for line in log:
        if line.startswith("CACHE_PROBE_TASK "):
            kv = parse_kv(line)
            if kv.get("task") == ":generateArtifact":
                task_info = kv
        elif line.startswith("CACHE_PROBE_CONFIG "):
            config_info = parse_kv(line)
        elif line.startswith("CACHE_PROBE_API ") and not api_methods:
            kv = parse_kv(line)
            api_methods = [m for m in kv.get("methods", "").split(",") if m]
        elif line.startswith("CACHE_PROBE_REGISTRY ") and not registry_methods:
            kv = parse_kv(line)
            registry_methods = [m for m in kv.get("methods", "").split(",") if m]
        elif line.startswith("CACHE_PROBE_INTERNAL ") and not internal_listener:
            kv = parse_kv(line)
            internal_listener = {
                "exists": kv.get("buildOperationListenerExists") == "true",
                "package": kv.get("package", "unknown"),
            }
        elif line.startswith("CACHE_PROBE_OP_TYPE ") and len(op_types) < 4:
            kv = parse_kv(line)
            entry = {
                "name": kv.get("name"),
                "exists": kv.get("exists") == "true",
                "package": kv.get("package"),
                "isInternal": kv.get("isInternal") == "true",
            }
            if entry not in op_types:
                op_types.append(entry)

    scenarios.append({
        "name": name,
        "taskPath": task_info.get("task", ":generateArtifact"),
        "fromCache": task_info.get("fromCache") == "true",
        "upToDate": task_info.get("upToDate") == "true",
        "incremental": task_info.get("incremental") == "true",
        "durationMs": int(task_info.get("durationMs", "0")),
        "executionReasons": [r for r in task_info.get("reasons", "").split(";") if r],
        "localEnabled": config_info.get("localEnabled") == "true",
        "remotePresent": config_info.get("remotePresent") == "true",
        "entriesBefore": sorted(before.keys()),
        "entriesAfter": sorted(after.keys()),
        "newEntries": new_entries,
    })

summary = {
    "gradleVersion": gradle_m.group(1) if gradle_m else "unknown",
    "launcherJvm": jvm_m.group(1).strip() if jvm_m else "unknown",
    "registryMethods": registry_methods,
    "cacheRelatedPublicTaskMethods": api_methods,
    "internalBuildOperationListener": internal_listener,
    "internalCacheOperationTypes": op_types,
    "scenarios": scenarios,
}

out_path = os.path.join(lab, "probe-summary.json")
with open(out_path, "w") as f:
    json.dump(summary, f, indent=2, sort_keys=True)
print(f"Wrote {out_path}")
PY

cleanup
trap - EXIT

echo "Running env-gated CacheOperationsTests against $lab"
if [[ -f "$root/Tests/GradleLensCoreTests/CacheOperationsTests.swift" ]]; then
    (cd "$root" && GRADLELENS_CACHE_OPS_LAB="$lab" swift test --filter CacheOperationsTests)
else
    echo "Skipping swift test (CacheOperationsTests.swift not yet created)"
fi
