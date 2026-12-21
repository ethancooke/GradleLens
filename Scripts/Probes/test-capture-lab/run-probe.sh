#!/usr/bin/env bash
# Offline real-Gradle probe for live test capture (roadmap 4.1).
# Runs Examples/TestLab using the shipped Groovy bootstrap + compiled collector JAR
# (never the lab-only tests.init.gradle.kts) and validates all 7 scenarios through Swift.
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

if [[ ! -d "$ROOT/Examples/TestLab/src" ]]; then
  echo "error: missing fixture directory $ROOT/Examples/TestLab/src" >&2
  exit 2
fi
if [[ ! -f "$ROOT/Sources/GradleLensCore/Resources/gradlelens.init.gradle" || ! -f "$ROOT/Sources/GradleLensCore/Resources/gradlelens-collector.jar" ]]; then
  echo "error: missing bundled gradlelens.init.gradle or gradlelens-collector.jar" >&2
  exit 2
fi
if [[ -n "${GRADLELENS_TEST_LIBS:-}" && ! -d "$GRADLELENS_TEST_LIBS" ]]; then
  echo "error: GRADLELENS_TEST_LIBS directory does not exist: $GRADLELENS_TEST_LIBS" >&2
  exit 2
fi

mkdir -p "$ROOT/.build"
LAB="$(mktemp -d "$ROOT/.build/lab.test-capture.XXXXXX")"
echo "Test capture lab: $LAB"

mkdir -p "$LAB/TestLab/lib" "$LAB/cache" "$LAB/scenarios" "$LAB/home/init.d" "$LAB/home/gradlelens"
cp "$ROOT/Examples/TestLab/"*.gradle "$LAB/TestLab/"
cp -R "$ROOT/Examples/TestLab/src" "$LAB/TestLab/"

# Support -PincludeRetry inside the disposable copy without modifying Examples/TestLab.
cat >> "$LAB/TestLab/build.gradle" <<'EOF'

if (providers.gradleProperty('includeRetry').isPresent()) {
    tasks.named('test') {
        setIncludes(['**/RetryTest.class'])
    }
}
EOF

cat > "$LAB/TestLab/settings.gradle" <<EOF
rootProject.name = 'TestLab'
buildCache {
    local {
        directory = file('$LAB/cache')
    }
}
EOF

CACHE="${GRADLE_USER_HOME:-$HOME/.gradle}/caches/modules-2/files-2.1"
copy_jar() {
  local path="$1" jar="$2" expected="$3" source
  for source in "${GRADLELENS_TEST_LIBS:-$LAB/TestLab/lib}/$jar" "$CACHE/$path"/*/"$jar"; do
    if [[ -f "$source" ]] && [[ "$(shasum -a 256 "$source" | cut -d ' ' -f 1)" == "$expected" ]]; then
      cp "$source" "$LAB/TestLab/lib/$jar"
      return
    fi
  done
  echo "Missing verified $jar. Set GRADLELENS_TEST_LIBS to a directory with the test jars." >&2
  exit 2
}
copy_jar junit/junit/4.13.2 junit-4.13.2.jar 8e495b634469d64fb8acfa3495a065cbacc8a0fff55ce1e31007be4c16dc57d3
copy_jar org.hamcrest/hamcrest-core/1.3 hamcrest-core-1.3.jar 66fdef91e9739348df7a096aa384a5685f4e875584cce89386a7a47251c4d8e9

export GRADLE_USER_HOME="$LAB/home"
cleanup() {
  "$GRADLE_BIN" --offline --stop >/dev/null 2>&1 || true
}
trap cleanup EXIT

PROJ_REAL="$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$LAB/TestLab")"
cp "$ROOT/Sources/GradleLensCore/Resources/gradlelens.init.gradle" "$LAB/home/init.d/gradlelens.init.gradle"
cp "$ROOT/Sources/GradleLensCore/Resources/gradlelens-collector.jar" "$LAB/home/gradlelens/gradlelens-collector.jar"
printf "# GradleLens included projects v1\n%s\n" "$PROJ_REAL" > "$LAB/home/gradlelens/projects-v1.txt"

run_case() {
  local name="$1" expected="$2" code=0
  shift 2
  local runs_dir="$LAB/TestLab/.gradle/gradlelens/runs"
  rm -rf "$runs_dir"
  "$GRADLE_BIN" -p "$LAB/TestLab" --offline --console=plain --warning-mode fail \
    --build-cache --configuration-cache "$@" > "$LAB/$name.log" 2>&1 || code=$?
  if [[ "$code" != "$expected" ]]; then
    echo "error: scenario $name exited $code (expected $expected)" >&2
    cat "$LAB/$name.log" >&2
    exit 1
  fi
  local dest="$LAB/scenarios/$name/.gradle/gradlelens/runs"
  mkdir -p "$dest"
  cp "$runs_dir"/scan-*.json "$dest/"
  if [[ -f "$LAB/TestLab/build/test-results/test/TEST-lab.PassingTest.xml" ]]; then
    cp "$LAB/TestLab/build/test-results/test/TEST-lab.PassingTest.xml" "$LAB/scenarios/$name/junit-present.xml"
  fi
  python3 - "$name" "$dest" "$LAB/$name.log" <<'PY'
import json, pathlib, sys
name, dest, log_path = sys.argv[1], pathlib.Path(sys.argv[2]), pathlib.Path(sys.argv[3])
files = sorted(dest.glob("scan-*.json"))
assert len(files) == 1, f"{name}: expected 1 report, got {len(files)}"
raw = files[0].read_text()
assert "PRIVATE_ASSERTION_SENTINEL" not in raw, f"{name}: leaked assertion sentinel"
assert "PRIVATE_OUTPUT_SENTINEL" not in raw, f"{name}: leaked output sentinel"
data = json.loads(raw)
assert data["schemaVersion"] == 2
assert data["collectorVersion"] == "0.5.2"
cc_line = next((l for l in log_path.read_text().splitlines() if "Configuration cache entry" in l or "Reusing configuration cache" in l), "")
target_task = ":distinctSuitesTest" if name == "distinct-suites" else (":independentTest" if name == "independent" else ":test")
test_task = next((t for t in data["tasks"] if t["path"] == target_task), None)
tests = data.get("tests")
print(f"=== {name} ({cc_line or 'no-cc'}) task={test_task['result'] if test_task else 'none'} tests={'null' if tests is None else len(tests)} ===")
for row in (tests or []):
    retry_flag = row.get("retryConfirmed")
    print(f"  {row['task']} [{row['suite']}] {row['className']}.{row['name']} attempt={row['attempt']} result={row['result']} retryConfirmed={retry_flag} failures={row['failures']} durMs={row['endMs'] - row['startMs']}")
if name == "distinct-suites":
    assert tests is not None and len(tests) == 2, f"{name}: expected 2 tests, got {tests}"
    assert all(r["attempt"] == 1 for r in tests), f"{name}: expected attempt=1 for both suites"
    assert all(not r.get("retryConfirmed") for r in tests), f"{name}: unexpected retryConfirmed"
    shop = [r for r in tests if "shop" in r["suite"].split(" > ")]
    orders = [r for r in tests if "orders" in r["suite"].split(" > ")]
    assert len(shop) == 1 and shop[0]["result"] == "failed", f"{name}: expected 1 failed shop test, got {shop}"
    assert len(orders) == 1 and orders[0]["result"] == "passed", f"{name}: expected 1 passed orders test, got {orders}"
elif name == "independent":
    import xml.etree.ElementTree as ET
    xml = ET.parse(log_path.parent / "TestLab/build/test-results/independentTest/TEST-lab.IndependentTest.xml")
    assert xml.getroot().get("tests") == "2" and xml.getroot().get("failures") == "1"
    assert [r["result"] for r in tests] == ["failed", "passed"]
    assert all(not r.get("retryConfirmed") for r in tests)
elif name in ("retries", "retries-cc-reuse"):
    assert tests is not None and len(tests) == 5, f"{name}: expected 5 attempts, got {tests}"
    assert all(not r.get("retryConfirmed") for r in tests), f"{name}: unconfigured retry must not set retryConfirmed"
PY
}

run_case passing          0 test
run_case up-to-date       0 test
"$GRADLE_BIN" -p "$LAB/TestLab" --offline --console=plain --warning-mode fail clean > "$LAB/clean.log" 2>&1
run_case restored         0 test
run_case retries          1 test -PincludeRetry
run_case retries-cc-reuse 1 test -PincludeRetry --rerun-tasks
run_case distinct-suites  1 distinctSuitesTest
run_case independent  1 independentTest

for scenario in passing up-to-date restored retries retries-cc-reuse distinct-suites independent; do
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
GRADLELENS_REQUIRE_LAB=1 GRADLELENS_TEST_CAPTURE_LAB="$LAB" \
  swift test --filter TestCaptureTests/realGradleTestCaptureLab 2>&1 | tee "$SWIFT_LOG"
SWIFT_EXIT=${PIPESTATUS[0]}
set -e
if [[ "$SWIFT_EXIT" -ne 0 ]]; then
  echo "error: swift test failed with exit code $SWIFT_EXIT" >&2
  exit "$SWIFT_EXIT"
fi
python3 "$ROOT/Scripts/Probes/check-swift-lab.py" "$SWIFT_LOG" "Real Gradle TestLab capture verifies all 7 scenarios through BuildIndexer and BuildHistoryStore"
