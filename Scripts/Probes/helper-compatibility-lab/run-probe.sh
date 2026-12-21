#!/usr/bin/env bash
# Offline real-Gradle helper compatibility probe (roadmap 7.1).
# Compares clean, excluded, and included homes across JDK 17 and JDK 21 with
# working, missing, and damaged collector JARs for both `help` and `failNow`.
# Never touches ~/.gradle; writes only under $ROOT/.build/lab.helper-compat.*.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$ROOT"

SKIP_SWIFT=0
if [[ "${1:-}" == "--skip-swift" || "${GRADLELENS_SKIP_SWIFT:-0}" == "1" ]]; then
  SKIP_SWIFT=1
fi

GRADLE_BIN="${GRADLE_BIN:-$(command -v gradle || true)}"
if [[ -z "$GRADLE_BIN" || ! -x "$GRADLE_BIN" ]]; then
  echo "error: Gradle not found. Set GRADLE_BIN to an installed Gradle distribution." >&2
  exit 2
fi

java_major() {
  local home="$1"
  if [[ -z "$home" || ! -x "$home/bin/java" ]]; then
    return 1
  fi
  local line
  line="$("$home/bin/java" -version 2>&1 | head -n 1 || true)"
  python3 - "$line" <<'PY'
import re, sys
m = re.search(r'"(\d+)(?:\.(\d+))?', sys.argv[1])
if not m:
    sys.exit(1)
major = int(m.group(1))
if major == 1 and m.group(2):
    major = int(m.group(2))
print(major)
PY
}

detect_java21() {
  local major candidate
  if [[ -n "${JAVA21_HOME:-}" ]]; then
    if major="$(java_major "$JAVA21_HOME" 2>/dev/null)" && (( major >= 21 )); then
      echo "$JAVA21_HOME"
      return 0
    fi
    echo "error: JAVA21_HOME does not point to a JDK 21+ installation: $JAVA21_HOME" >&2
    return 1
  fi
  for candidate in "${JAVA_HOME:-}" "/Applications/Android Studio.app/Contents/jbr/Contents/Home"; do
    [[ -n "$candidate" ]] || continue
    if major="$(java_major "$candidate" 2>/dev/null)" && (( major >= 21 )); then
      echo "$candidate"
      return 0
    fi
  done
  return 1
}

detect_java17() {
  local major candidate
  if [[ -n "${JAVA17_HOME:-}" ]]; then
    if major="$(java_major "$JAVA17_HOME" 2>/dev/null)" && (( major == 17 )); then
      echo "$JAVA17_HOME"
      return 0
    fi
    echo "error: JAVA17_HOME does not point to a JDK 17 installation: $JAVA17_HOME" >&2
    return 1
  fi
  local candidates=("$HOME/.gradle/jdks/eclipse_adoptium-17-aarch64-os_x.2/Contents/Home")
  for candidate in "$HOME/.gradle/jdks/eclipse_adoptium-17-aarch64-os_x.2"/*/Contents/Home; do
    [[ -d "$candidate" ]] && candidates+=("$candidate")
  done
  for candidate in "${candidates[@]}"; do
    [[ -n "$candidate" ]] || continue
    if major="$(java_major "$candidate" 2>/dev/null)" && (( major == 17 )); then
      echo "$candidate"
      return 0
    fi
  done
  return 1
}

JAVA21_DETECTED="$(detect_java21 || true)"
JAVA17_DETECTED="$(detect_java17 || true)"

if [[ -z "$JAVA21_DETECTED" ]]; then
  echo "error: JDK 21+ not found. Set JAVA21_HOME." >&2
  exit 2
fi
if [[ -z "$JAVA17_DETECTED" ]]; then
  echo "error: JDK 17 not found. Set JAVA17_HOME." >&2
  exit 2
fi

INIT_SCRIPT="$ROOT/Sources/GradleLensCore/Resources/gradlelens.init.gradle"
COLLECTOR_JAR="$ROOT/Sources/GradleLensCore/Resources/gradlelens-collector.jar"
if [[ ! -f "$INIT_SCRIPT" || ! -f "$COLLECTOR_JAR" ]]; then
  echo "error: Bundled gradlelens.init.gradle or gradlelens-collector.jar missing." >&2
  exit 2
fi

mkdir -p "$ROOT/.build"
LAB="$ROOT/.build/lab.helper-compat-$(date +%Y%m%d%H%M%S)-$$"
mkdir -p "$LAB/homes" "$LAB/projects" "$LAB/logs" "$LAB/captured"
echo "Helper compatibility lab: $LAB"
echo "GRADLE_BIN: $GRADLE_BIN"
echo "JDK 17: $JAVA17_DETECTED"
echo "JDK 21: $JAVA21_DETECTED"

STOP_TARGETS=()
cleanup() {
  local entry home jdk_home
  for entry in "${STOP_TARGETS[@]:-}"; do
    [[ -n "$entry" ]] || continue
    jdk_home="${entry%%|*}"
    home="${entry#*|}"
    GRADLE_USER_HOME="$home" JAVA_HOME="$jdk_home" "$GRADLE_BIN" --offline --stop >/dev/null 2>&1 || true
  done
}
trap cleanup EXIT

RESULTS_TSV="$LAB/results.tsv"
printf "jdk\tmode\ttask\texit_code\texpected_exit\treport_count\texpected_reports\tmarker_present\terror_markers\tlog_path\n" > "$RESULTS_TSV"

MODES=(
  "clean"
  "excluded-working"
  "included-working"
  "included-missing-jar"
  "included-damaged-jar"
  "excluded-damaged-jar"
  "excluded-missing-listener"
  "included-missing-writer"
)

setup_cell() {
  local jdk_label="$1" jdk_home="$2" mode="$3"
  local cell_home="$LAB/homes/${jdk_label}-${mode}"
  local cell_proj="$LAB/projects/${jdk_label}-${mode}"
  mkdir -p "$cell_home" "$cell_proj"

  cat > "$cell_proj/settings.gradle" <<'EOF'
rootProject.name = 'helper-compat-lab'
EOF

  cat > "$cell_proj/build.gradle" <<'EOF'
tasks.register('failNow') {
    doLast {
        println('FAIL_MARKER')
        throw new GradleException('INTENTIONAL_FAILURE')
    }
}
EOF

  local proj_real
  proj_real="$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$cell_proj")"

  case "$mode" in
    clean)
      ;;
    excluded-working)
      mkdir -p "$cell_home/init.d" "$cell_home/gradlelens"
      cp "$INIT_SCRIPT" "$cell_home/init.d/gradlelens.init.gradle"
      cp "$COLLECTOR_JAR" "$cell_home/gradlelens/gradlelens-collector.jar"
      printf "# GradleLens included projects v1\n" > "$cell_home/gradlelens/projects-v1.txt"
      ;;
    included-working)
      mkdir -p "$cell_home/init.d" "$cell_home/gradlelens"
      cp "$INIT_SCRIPT" "$cell_home/init.d/gradlelens.init.gradle"
      cp "$COLLECTOR_JAR" "$cell_home/gradlelens/gradlelens-collector.jar"
      printf "# GradleLens included projects v1\n%s\n" "$proj_real" > "$cell_home/gradlelens/projects-v1.txt"
      ;;
    included-missing-jar)
      mkdir -p "$cell_home/init.d" "$cell_home/gradlelens"
      cp "$INIT_SCRIPT" "$cell_home/init.d/gradlelens.init.gradle"
      printf "# GradleLens included projects v1\n%s\n" "$proj_real" > "$cell_home/gradlelens/projects-v1.txt"
      ;;
    excluded-missing-listener|included-missing-writer)
      mkdir -p "$cell_home/init.d" "$cell_home/gradlelens"
      cp "$INIT_SCRIPT" "$cell_home/init.d/gradlelens.init.gradle"
      printf "# GradleLens included projects v1\n" > "$cell_home/gradlelens/projects-v1.txt"
      if [[ "$mode" == "included-missing-writer" ]]; then
        printf "%s\n" "$proj_real" >> "$cell_home/gradlelens/projects-v1.txt"
      else
        printf "apply plugin: 'java'\ntasks.named('test').get()\n" >> "$cell_proj/build.gradle"
      fi
      python3 - "$COLLECTOR_JAR" "$cell_home/gradlelens/gradlelens-collector.jar" "$mode" <<'PYZIP'
import sys, zipfile
source, target, mode = sys.argv[1:]
missing = "GradleLensTestListener" if mode.startswith("excluded") else "JsonWriter"
entry = f"com/gradlelens/collector/{missing}.class"
with zipfile.ZipFile(source) as src, zipfile.ZipFile(target, "w") as dst:
    assert entry in src.namelist()
    for item in src.infolist():
        if item.filename != entry:
            dst.writestr(item, src.read(item))
PYZIP
      ;;
    included-damaged-jar)
      mkdir -p "$cell_home/init.d" "$cell_home/gradlelens"
      cp "$INIT_SCRIPT" "$cell_home/init.d/gradlelens.init.gradle"
      printf "not-a-valid-zip-jar\n" > "$cell_home/gradlelens/gradlelens-collector.jar"
      printf "# GradleLens included projects v1\n%s\n" "$proj_real" > "$cell_home/gradlelens/projects-v1.txt"
      ;;
    excluded-damaged-jar)
      mkdir -p "$cell_home/init.d" "$cell_home/gradlelens"
      cp "$INIT_SCRIPT" "$cell_home/init.d/gradlelens.init.gradle"
      printf "not-a-valid-zip-jar\n" > "$cell_home/gradlelens/gradlelens-collector.jar"
      printf "# GradleLens included projects v1\n" > "$cell_home/gradlelens/projects-v1.txt"
      ;;
    *)
      echo "error: unknown mode $mode" >&2
      exit 2
      ;;
  esac
}

run_task() {
  local jdk_label="$1" jdk_home="$2" mode="$3" task="$4" expected_exit="$5" expected_reports="$6"
  local cell_home="$LAB/homes/${jdk_label}-${mode}"
  local cell_proj="$LAB/projects/${jdk_label}-${mode}"
  local runs_dir="$cell_proj/.gradle/gradlelens/runs"
  local log_path="$LAB/logs/${jdk_label}-${mode}-${task}.log"
  local exit_code=0

  rm -rf "$runs_dir"
  GRADLE_USER_HOME="$cell_home" JAVA_HOME="$jdk_home" \
    "$GRADLE_BIN" -p "$cell_proj" --offline --console=plain "$task" > "$log_path" 2>&1 || exit_code=$?

  local report_count=0
  if [[ -d "$runs_dir" ]]; then
    report_count="$(find "$runs_dir" -maxdepth 1 -name 'scan-*.json' -type f | wc -l | tr -d ' ')"
  fi

  if [[ "$jdk_label" == "jdk21" && "$mode" == "included-working" && "$report_count" -gt 0 ]]; then
    local cap_root="$LAB/captured/${jdk_label}-${mode}-${task}"
    mkdir -p "$cap_root/.gradle/gradlelens/runs"
    cp "$cell_proj/settings.gradle" "$cap_root/settings.gradle"
    cp "$runs_dir"/scan-*.json "$cap_root/.gradle/gradlelens/runs/"
  fi

  local marker_present="false"
  if grep -q "FAIL_MARKER" "$log_path" && grep -q "INTENTIONAL_FAILURE" "$log_path"; then
    marker_present="true"
  fi

  local error_markers
  error_markers="$(python3 - "$log_path" <<'PY'
import pathlib, sys
text = pathlib.Path(sys.argv[1]).read_text(errors="replace")
needles = [
    "UnsupportedClassVersionError",
    "ZipException",
    "ClassNotFoundException",
    "NoClassDefFoundError",
]
found = [n for n in needles if n in text]
print(",".join(found))
PY
)"

  printf "%s\t%s\t%s\t%d\t%s\t%d\t%d\t%s\t%s\t%s\n" \
    "$jdk_label" "$mode" "$task" "$exit_code" "$expected_exit" "$report_count" \
    "$expected_reports" "$marker_present" "$error_markers" "$log_path" >> "$RESULTS_TSV"

  LAST_EXIT_CODE="$exit_code"
}

for jdk_spec in "jdk17|$JAVA17_DETECTED" "jdk21|$JAVA21_DETECTED"; do
  jdk_label="${jdk_spec%%|*}"
  jdk_home="${jdk_spec#*|}"
  clean_fail_exit=""

  for mode in "${MODES[@]}"; do
    setup_cell "$jdk_label" "$jdk_home" "$mode"
    cell_home="$LAB/homes/${jdk_label}-${mode}"
    STOP_TARGETS+=("${jdk_home}|${cell_home}")

    expected_reports=0
    if [[ "$jdk_label" == "jdk21" && "$mode" == "included-working" ]]; then
      expected_reports=1
    fi

    run_task "$jdk_label" "$jdk_home" "$mode" "help" "0" "$expected_reports"
    if [[ "$mode" == "excluded-missing-listener" || "$mode" == "included-missing-writer" ]]; then
      cc_task=help
      if [[ "$mode" == "excluded-missing-listener" ]]; then cc_task=test; fi
      for pass in store reuse; do
        log="$LAB/logs/$jdk_label-$mode-$pass.log"
        GRADLE_USER_HOME="$cell_home" JAVA_HOME="$jdk_home" "$GRADLE_BIN" -p "$LAB/projects/$jdk_label-$mode" \
          --offline --console=plain --configuration-cache "$cc_task" > "$log" 2>&1
        [[ ! -d "$LAB/projects/$jdk_label-$mode/.gradle/gradlelens/runs" ]]
      done
      grep -q "Reusing configuration cache" "$log"
    fi
    if [[ "$mode" == "clean" ]]; then
      run_task "$jdk_label" "$jdk_home" "$mode" "failNow" "nonzero" "$expected_reports"
      clean_fail_exit="$LAST_EXIT_CODE"
      if (( clean_fail_exit == 0 )); then
        echo "error: clean control failNow exited 0 on $jdk_label" >&2
        exit 1
      fi
    else
      run_task "$jdk_label" "$jdk_home" "$mode" "failNow" "$clean_fail_exit" "$expected_reports"
    fi

    GRADLE_USER_HOME="$cell_home" JAVA_HOME="$jdk_home" "$GRADLE_BIN" --offline --stop >/dev/null 2>&1 || true
  done
done

python3 - "$RESULTS_TSV" "$LAB/summary.json" <<'PY'
import csv, json, pathlib, sys

tsv_path = pathlib.Path(sys.argv[1])
summary_path = pathlib.Path(sys.argv[2])

rows = []
failures = []
clean_fail_exits = {}

with tsv_path.open() as f:
    reader = csv.DictReader(f, delimiter="\t")
    raw_rows = list(reader)

for r in raw_rows:
    if r["mode"] == "clean" and r["task"] == "failNow":
        clean_fail_exits[r["jdk"]] = int(r["exit_code"])

print(f"{'JDK':<6} {'Mode':<22} {'Task':<8} {'Exit':<6} {'Exp':<6} {'Reports':<8} {'ExpR':<5} {'Marker':<7} Errors")
for r in raw_rows:
    jdk = r["jdk"]
    mode = r["mode"]
    task = r["task"]
    exit_code = int(r["exit_code"])
    expected_exit = clean_fail_exits[jdk] if r["expected_exit"] == "nonzero" else int(r["expected_exit"])
    report_count = int(r["report_count"])
    expected_reports = int(r["expected_reports"])
    marker_present = r["marker_present"] == "true"
    error_markers = [e for e in r["error_markers"].split(",") if e]

    print(f"{jdk:<6} {mode:<22} {task:<8} {exit_code:<6} {expected_exit:<6} {report_count:<8} {expected_reports:<5} {str(marker_present):<7} {','.join(error_markers) or 'none'}")

    if exit_code != expected_exit:
        failures.append(f"{jdk}/{mode}/{task}: exit {exit_code} != {expected_exit}")
    if report_count != expected_reports:
        failures.append(f"{jdk}/{mode}/{task}: reports {report_count} != {expected_reports}")
    if task == "failNow" and (exit_code == 0 or not marker_present):
        failures.append(f"{jdk}/{mode}/{task}: failNow exit={exit_code} marker={marker_present}")
    if error_markers:
        failures.append(f"{jdk}/{mode}/{task}: error markers {error_markers}")

    rows.append({
        "jdk": jdk,
        "mode": mode,
        "task": task,
        "exitCode": exit_code,
        "expectedExitCode": expected_exit,
        "reportCount": report_count,
        "expectedReportCount": expected_reports,
        "markerPresent": marker_present,
        "errorMarkersFound": error_markers,
        "logPath": r["log_path"],
    })

summary_path.write_text(json.dumps({"results": rows, "failures": failures}, indent=2) + "\n")

if failures:
    print("\nFAILURES:", file=sys.stderr)
    for item in failures:
        print(f"  - {item}", file=sys.stderr)
    sys.exit(1)

print(f"\nAll {len(rows)} compatibility checks passed.")
PY

if (( SKIP_SWIFT == 0 )); then
  if [[ ! -f "$LAB/summary.json" ]]; then
    echo "error: missing compatibility summary at $LAB/summary.json" >&2
    exit 1
  fi
  for task in help failNow; do
    cap_runs="$LAB/captured/jdk21-included-working-$task/.gradle/gradlelens/runs"
    if [[ ! -d "$cap_runs" ]]; then
      echo "error: missing captured runs directory: $cap_runs" >&2
      exit 1
    fi
    report_count="$(find "$cap_runs" -maxdepth 1 -name 'scan-*.json' -type f | wc -l | tr -d ' ')"
    if [[ "$report_count" -ne 1 ]]; then
      echo "error: jdk21-included-working-$task expected 1 scan-*.json report, found $report_count" >&2
      exit 1
    fi
  done

  SWIFT_LOG="$LAB/swift-test.log"
  set +e
  GRADLELENS_REQUIRE_LAB=1 GRADLELENS_HELPER_COMPAT_LAB="$LAB" \
    swift test --filter HelperCompatibilityTests/realGradleCompatibilityLab 2>&1 | tee "$SWIFT_LOG"
  SWIFT_EXIT=${PIPESTATUS[0]}
  set -e
  if [[ "$SWIFT_EXIT" -ne 0 ]]; then
    echo "error: swift test failed with exit code $SWIFT_EXIT" >&2
    exit "$SWIFT_EXIT"
  fi
  python3 "$ROOT/Scripts/Probes/check-swift-lab.py" "$SWIFT_LOG" "Real Gradle compatibility lab preserves exit codes, outputs, and report counts across JDK 17 and 21"
fi
