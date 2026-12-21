#!/usr/bin/env bash
# Offline real-Gradle probe for optional dependency graph capture (roadmap 5.1).
# Runs Examples/DependencyLab using the shipped Groovy bootstrap + compiled collector JAR
# across 6 scenarios and validates all real reports through BuildIndexer and BuildHistoryStore.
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
JAR_BIN="${JAVA_HOME:+$JAVA_HOME/bin/}jar"
if ! command -v "$JAR_BIN" >/dev/null 2>&1; then
  echo "error: jar not found at $JAR_BIN (set JAVA_HOME)." >&2
  exit 2
fi
if [[ ! -d "$ROOT/Examples/DependencyLab" ]]; then
  echo "error: missing fixture directory $ROOT/Examples/DependencyLab" >&2
  exit 2
fi
if [[ ! -f "$ROOT/Sources/GradleLensCore/Resources/gradlelens.init.gradle" || ! -f "$ROOT/Sources/GradleLensCore/Resources/gradlelens-collector.jar" ]]; then
  echo "error: missing bundled gradlelens.init.gradle or gradlelens-collector.jar" >&2
  exit 2
fi

mkdir -p "$ROOT/.build"
LAB="$(mktemp -d "$ROOT/.build/lab.dep-capture.XXXXXX")"
echo "Dependency capture lab: $LAB"

mkdir -p "$LAB/DependencyLab/catalog" "$LAB/DependencyLab/checkout" "$LAB/scenarios" "$LAB/home/init.d" "$LAB/home/gradlelens"

publish() {
  local module="$1" version="$2" dependency="${3:-}"
  local base="$LAB/repository/lab/$module/$version"
  mkdir -p "$base"
  {
    echo '<project><modelVersion>4.0.0</modelVersion>'
    echo "<groupId>lab</groupId><artifactId>$module</artifactId><version>$version</version>"
    if [[ -n "$dependency" ]]; then
      echo "<dependencies><dependency><groupId>lab</groupId><artifactId>shared</artifactId><version>$dependency</version></dependency></dependencies>"
    fi
    echo '</project>'
  } > "$base/$module-$version.pom"
  if [[ "$module" != descriptor ]]; then
    echo "$module-$version" > "$LAB/module.txt"
    "$JAR_BIN" --create --file "$base/$module-$version.jar" -C "$LAB" module.txt
  fi
}

for version in 1.0 2.0; do
  publish shared "$version"
  publish store "$version" "$version"
done
publish descriptor 1.0

cp "$ROOT/Examples/DependencyLab/"*.gradle "$LAB/DependencyLab/"
cp -R "$LAB/repository" "$LAB/DependencyLab/"

export GRADLE_USER_HOME="$LAB/home"
cleanup() {
  "$GRADLE_BIN" --offline --stop >/dev/null 2>&1 || true
}
trap cleanup EXIT

PROJ_REAL="$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$LAB/DependencyLab")"
cp "$ROOT/Sources/GradleLensCore/Resources/gradlelens.init.gradle" "$LAB/home/init.d/gradlelens.init.gradle"
cp "$ROOT/Sources/GradleLensCore/Resources/gradlelens-collector.jar" "$LAB/home/gradlelens/gradlelens-collector.jar"
printf "# GradleLens included projects v1\n%s\n" "$PROJ_REAL" > "$LAB/home/gradlelens/projects-v1.txt"

run_case() {
  local name="$1" expected="$2" capture_flag="$3" cache_flag="$4"
  shift 4
  local code=0
  local runs_dir="$LAB/DependencyLab/.gradle/gradlelens/runs"
  rm -rf "$runs_dir"
  if [[ "$capture_flag" == "on" ]]; then
    GRADLELENS_CAPTURE_DEPS=1 "$GRADLE_BIN" -p "$LAB/DependencyLab" --offline --console=plain --warning-mode fail \
      --parallel --max-workers=3 "$cache_flag" "$@" > "$LAB/$name.log" 2>&1 || code=$?
  else
    env -u GRADLELENS_CAPTURE_DEPS "$GRADLE_BIN" -p "$LAB/DependencyLab" --offline --console=plain --warning-mode fail \
      --parallel --max-workers=3 "$cache_flag" "$@" > "$LAB/$name.log" 2>&1 || code=$?
  fi
  if [[ "$code" != "$expected" ]]; then
    echo "error: scenario $name exited $code (expected $expected)" >&2
    cat "$LAB/$name.log" >&2
    exit 1
  fi
  if grep -q 'RESOLVING .*:unusedRuntime' "$LAB/$name.log"; then
    echo "error: scenario $name resolved unusedRuntime!" >&2
    cat "$LAB/$name.log" >&2
    exit 1
  fi
  local dest="$LAB/scenarios/$name/.gradle/gradlelens/runs"
  mkdir -p "$dest"
  cp "$runs_dir"/scan-*.json "$dest/"
  cp "$LAB/$name.log" "$LAB/scenarios/$name/gradle.log"
  python3 - "$name" "$dest" "$LAB/$name.log" <<'PY'
import json, pathlib, sys
name, dest, log_path = sys.argv[1], pathlib.Path(sys.argv[2]), pathlib.Path(sys.argv[3])
files = sorted(dest.glob("scan-*.json"))
assert len(files) == 1, f"{name}: expected 1 report, got {len(files)}"
data = json.loads(files[0].read_text())
assert data["schemaVersion"] == 2
assert data["collectorVersion"] == "0.5.2"
cc_line = next((l for l in log_path.read_text().splitlines() if "Configuration cache entry" in l or "Reusing configuration cache" in l), "")
graphs = data.get("dependencyGraphs")
enabled = data.get("dependencyCaptureEnabled")
summary = "null" if graphs is None else f"{len(graphs)} configs"
print(f"=== {name} ({cc_line or 'no-cc'}) enabled={enabled} graphs={summary} partial={data.get('dependenciesPartial')} ===")
for g in (graphs or []):
    print(f"  {g['configuration']} [{g.get('phase')}] edges={len(g['edges'])}")
    for e in g["edges"]:
        print(f"    {e['from']} -> {e['requested']} => {e['selected']} conflict={e['conflict']} unresolved={e['unresolved']} reasons={e.get('selectionReasons')}")
PY
}

run_case disabled 0 off --configuration-cache    :catalog:collect
run_case empty    0 on  --configuration-cache    :catalog:idle -PemptyGraph
run_case both     0 on  --configuration-cache    collect
run_case reuse    0 on  --configuration-cache    collect
run_case changed  0 on  --configuration-cache    collect -PcatalogVersion=2.0
run_case missing  1 on  --no-configuration-cache :catalog:broken

for scenario in disabled empty both reuse changed missing; do
  scenario_runs="$LAB/scenarios/$scenario/.gradle/gradlelens/runs"
  if [[ ! -d "$scenario_runs" ]]; then
    echo "error: missing scenario runs directory: $scenario_runs" >&2
    exit 1
  fi
  report_count="$(find "$scenario_runs" -maxdepth 1 -name 'scan-*.json' -type f | wc -l | tr -d ' ')"
  if [[ "$report_count" -ne 1 ]]; then
    echo "error: scenario $scenario expected 1 scan-*.json report, found $report_count" >&2
    exit 1
  fi
done

SWIFT_LOG="$LAB/swift-test.log"
set +e
GRADLELENS_REQUIRE_LAB=1 GRADLELENS_DEP_CAPTURE_LAB="$LAB" \
  swift test --filter DependencyCaptureTests/realGradleDependencyCaptureLab 2>&1 | tee "$SWIFT_LOG"
SWIFT_EXIT=${PIPESTATUS[0]}
set -e
if [[ "$SWIFT_EXIT" -ne 0 ]]; then
  echo "error: swift test failed with exit code $SWIFT_EXIT" >&2
  exit "$SWIFT_EXIT"
fi
python3 "$ROOT/Scripts/Probes/check-swift-lab.py" "$SWIFT_LOG" "Real Gradle DependencyLab capture verifies all 6 scenarios through BuildIndexer and BuildHistoryStore"
