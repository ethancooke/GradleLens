#!/usr/bin/env bash
# Offline real-Gradle probe for elapsed time accounting (roadmap 3.1).
# Runs two controlled launcher builds (--offline --no-configuration-cache --warning-mode fail):
#   1. control: normal fast configuration + 1 fast task (~50ms)
#   2. delayed: injects Thread.sleep(600) during project evaluation (-PconfigDelayMs=600)
# Records lifecycle boundaries (beforeSettings..settingsEvaluated, projectsLoaded..projectsEvaluated)
# alongside launcher schema v3 reports, then runs the env-gated Swift integration test.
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

LAUNCHER="$ROOT/Sources/GradleLensCore/Resources/gradlelens-run.zsh"
mkdir -p "$ROOT/.build"
LAB="$(mktemp -d "$ROOT/.build/lab.elapsed-accounting.XXXXXX")"
export GRADLE_USER_HOME="$LAB/home"

cleanup() {
  "$GRADLE_BIN" --offline --stop >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "Elapsed accounting lab: $LAB"

mkdir -p "$LAB/proj" "$LAB/scenarios" "$LAB/home"

cat > "$LAB/lifecycle.init.gradle" <<'EOF'
long settingsStart = -1L
long projectsStart = -1L
gradle.beforeSettings {
    settingsStart = System.nanoTime()
}
gradle.settingsEvaluated {
    if (settingsStart >= 0L) {
        println("ELAPSED_PROBE settingsNs=${System.nanoTime() - settingsStart}")
    }
}
gradle.projectsLoaded {
    projectsStart = System.nanoTime()
}
gradle.projectsEvaluated {
    if (projectsStart >= 0L) {
        println("ELAPSED_PROBE projectsNs=${System.nanoTime() - projectsStart}")
    }
}
EOF

cat > "$LAB/proj/settings.gradle" <<'EOF'
rootProject.name = 'ElapsedAccountingLab'
EOF

cat > "$LAB/proj/build.gradle" <<'EOF'
def delayMs = providers.gradleProperty('configDelayMs').map { it as long }.getOrElse(0L)
if (delayMs > 0L) {
    Thread.sleep(delayMs)
}

tasks.register('workTask') {
    doLast {
        Thread.sleep(50L)
        logger.lifecycle('workTask finished')
    }
}
EOF

# Warm the isolated daemon and init scripts so control and delayed measure steady-state configuration.
(
  cd "$LAB/proj"
  /bin/zsh -f "$LAUNCHER" "$GRADLE_BIN" --offline --no-configuration-cache --console=plain --warning-mode fail \
    -I "$LAB/lifecycle.init.gradle" workTask
) >/dev/null 2>&1
rm -rf "$LAB/proj/.gradle/gradlelens/runs"

run_scenario() {
  local name="$1"
  shift
  local runs_dir="$LAB/proj/.gradle/gradlelens/runs"
  rm -rf "$runs_dir"
  (
    cd "$LAB/proj"
    /bin/zsh -f "$LAUNCHER" "$GRADLE_BIN" --offline --no-configuration-cache --console=plain --warning-mode fail \
      -I "$LAB/lifecycle.init.gradle" workTask "$@"
  ) > "$LAB/$name.log" 2>&1

  local dest="$LAB/scenarios/$name/.gradle/gradlelens/runs"
  mkdir -p "$dest"
  cp "$runs_dir"/scan-*.json "$dest/"

  python3 - "$name" "$dest" "$LAB/$name.log" "$LAB/scenarios/$name/boundaries.json" <<'PY'
import json, pathlib, re, sys

name, dest, log_path, out_path = sys.argv[1], pathlib.Path(sys.argv[2]), pathlib.Path(sys.argv[3]), pathlib.Path(sys.argv[4])
files = sorted(dest.glob("scan-*.json"))
assert len(files) == 1, f"{name}: expected 1 report, got {len(files)}"
data = json.loads(files[0].read_text())
assert data["schemaVersion"] == 3, f"{name}: expected schemaVersion 3, got {data.get('schemaVersion')}"

text = log_path.read_text()
settings_match = re.search(r"ELAPSED_PROBE settingsNs=(\d+)", text)
projects_match = re.search(r"ELAPSED_PROBE projectsNs=(\d+)", text)
assert settings_match, f"{name}: missing settingsNs in log"
assert projects_match, f"{name}: missing projectsNs in log"

settings_s = int(settings_match.group(1)) / 1_000_000_000.0
projects_s = int(projects_match.group(1)) / 1_000_000_000.0

boundaries = {
    "settingsDuration": settings_s,
    "projectEvaluationDuration": projects_s,
    "coverage": "Observed",
}
out_path.write_text(json.dumps(boundaries, indent=2) + "\n")

client_ms = data["endMs"] - data["startMs"]
tasks = data["events"]["tasks"]
first_start = min(t["startMs"] for t in tasks)
last_end = max(t["endMs"] for t in tasks)
before_ms = first_start - data["startMs"]
span_ms = last_end - first_start
work_ms = sum(t["endMs"] - t["startMs"] for t in tasks)
print(
    f"=== {name}: client={client_ms}ms before={before_ms}ms "
    f"settings={settings_s*1000:.1f}ms projects={projects_s*1000:.1f}ms "
    f"span={span_ms}ms work={work_ms}ms after={data['endMs'] - last_end}ms ==="
)
PY
}

run_scenario "control"
run_scenario "delayed" -PconfigDelayMs=600

GRADLELENS_ELAPSED_LAB="$LAB" swift test --filter ElapsedAccountingTests/realGradleElapsedAccountingLab
