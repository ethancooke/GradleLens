#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
lab="$(mktemp -d "$root/.build/lab.dependencies.XXXXXX")"
echo "Dependency evidence: $lab"
gradle="$1"
jar="${JAVA_HOME:+$JAVA_HOME/bin/}jar"

publish() {
    local module="$1" version="$2" dependency="${3:-}"
    local base="$lab/repository/lab/$module/$version"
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
        echo "$module-$version" > "$lab/module.txt"
        "$jar" --create --file "$base/$module-$version.jar" -C "$lab" module.txt
    fi
}
for version in 1.0 2.0; do
    publish shared "$version"
    publish store "$version" "$version"
done
publish descriptor 1.0

run_case() {
    local name="$1" expected="$2" code=0 cache=--configuration-cache
    shift 2
    local log="$directory/$name.log"
    if [[ "$name" == uncached || "$name" == missing ]]; then cache=--no-configuration-cache; fi
    "$gradle" --offline --warning-mode fail --console=plain --parallel "$cache" \
        "${options[@]}" "$@" > "$log" 2>&1 || code=$?
    if [[ "$code" != "$expected" ]] || grep -q 'RESOLVING .*:unusedRuntime' "$log"; then
        cat "$log"; exit 1
    fi
    echo "$mode / $name"
    grep -E '^RESOLVING |^METADATA |^EMPTY |^> Task |^BUILD |^Configuration cache entry' "$log"
}

check_files() {
    local module="$1" store="$2" shared="$3"
    local out="$module/build/selected"
    [[ "$(find "$out" -type f | wc -l)" -eq 2 ]]
    cmp "$out/store-$store.jar" "repository/lab/store/$store/store-$store.jar"
    cmp "$out/shared-$shared.jar" "repository/lab/shared/$shared/shared-$shared.jar"
}

for mode in control observed; do
    directory="$lab/$mode"
    export GRADLE_USER_HOME="$directory/home"
    mkdir -p "$directory/DependencyLab/"{catalog,checkout}
    cd "$directory/DependencyLab"
    cp "$root/Examples/DependencyLab/"*.gradle .
    cp -R "$lab/repository" .
    options=(--max-workers=3)
    if [[ "$mode" == observed ]]; then
        options+=(-I "$root/Scripts/Probes/dependencies.init.gradle.kts")
    fi
    trap '"$gradle" --offline --stop >/dev/null 2>&1 || true' EXIT
    run_case idle 0 :catalog:idle
    run_case empty 0 :catalog:idle -PemptyGraph
    run_case metadata 0 :catalog:idle -Pmetadata
    run_case single 0 :catalog:collect
    check_files catalog 1.0 1.0
    [[ ! -e checkout/build/selected ]]
    run_case both 0 collect
    check_files catalog 1.0 1.0
    check_files checkout 1.0 2.0
    run_case reuse 0 collect
    run_case forced 0 collect --rerun-tasks
    check_files catalog 1.0 1.0
    check_files checkout 1.0 2.0
    run_case uncached 0 collect
    run_case changed 0 collect -PcatalogVersion=2.0
    check_files catalog 2.0 2.0
    check_files checkout 1.0 2.0
    run_case missing 1 :catalog:broken
    "$gradle" --offline --stop >/dev/null
    trap - EXIT
done
cd "$root"
GRADLELENS_DEPENDENCY_LAB="$lab" swift test --filter DependencyProbeTests
echo "Compare $lab/observed/both.log with $lab/observed/changed.log"
