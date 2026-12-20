#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
lab="$(mktemp -d "$root/.build/lab.tests.XXXXXX")"
echo "Test evidence: $lab"
mkdir "$lab/TestLab"
cp "$root/Examples/TestLab/"*.gradle "$lab/TestLab/"
cp -R "$root/Examples/TestLab/src" "$lab/TestLab/"
cd "$lab/TestLab"
mkdir -p lib
cache="${GRADLE_USER_HOME:-$HOME/.gradle}/caches/modules-2/files-2.1"
copy_jar() {
    local path="$1" jar="$2" expected="$3" source
    for source in "${GRADLELENS_TEST_LIBS:-$lab/lib}/$jar" "$cache/$path"/*/"$jar"; do
        if [[ -f "$source" ]] && [[ "$(shasum -a 256 "$source" | cut -d ' ' -f 1)" == "$expected" ]]; then
            cp "$source" "lib/$jar"
            return
        fi
    done
    echo "Missing verified $jar. Set GRADLELENS_TEST_LIBS to a directory with the test jars." >&2
    exit 2
}
copy_jar junit/junit/4.13.2 junit-4.13.2.jar 8e495b634469d64fb8acfa3495a065cbacc8a0fff55ce1e31007be4c16dc57d3
copy_jar org.hamcrest/hamcrest-core/1.3 hamcrest-core-1.3.jar 66fdef91e9739348df7a096aa384a5685f4e875584cce89386a7a47251c4d8e9

export GRADLE_USER_HOME="$lab/home"
gradle="$1"
trap '"$gradle" --offline --stop >/dev/null 2>&1 || true' EXIT
run_case() {
    local name="$1" expected="$2" code=0 report
    local options=(-I "$root/Scripts/Probes/tests.init.gradle.kts")
    if [[ "$name" == control-* ]]; then options=(--rerun-tasks); fi
    shift 2
    "$gradle" --offline --console=plain --warning-mode fail --configuration-cache --build-cache \
        "${options[@]}" "$@" > "$lab/$name.log" 2>&1 || code=$?
    if [[ "$code" != "$expected" ]]; then cat "$lab/$name.log"; exit 1; fi
    echo "$name"
    grep -E '^CASE |^> Task |^BUILD |^Configuration cache entry' "$lab/$name.log"
    case "${name#control-}" in
        clean) return ;;
        separate) report=separateTest/TEST-lab.RetryTest.xml ;;
        merged|repeated) report=mergedTest/TEST-lab.RetryTest.xml ;;
        *) report=test/TEST-lab.PassingTest.xml ;;
    esac
    cp "build/test-results/$report" "$lab/$name.xml"
}
run_case first 0 test
run_case unchanged 0 test
run_case forced 0 test --rerun-tasks
run_case clean 0 clean
run_case restored 0 test
run_case separate 1 separateTest
run_case merged 1 mergedTest
run_case repeated 1 mergedTest
run_case control-first 0 test
run_case control-separate 1 separateTest
run_case control-merged 1 mergedTest
cd "$root"
GRADLELENS_TEST_LAB="$lab" swift test --filter TestExecutionProbeTests
echo "Compare $lab/merged.xml and $lab/separate.xml in the JUnit inspector"
