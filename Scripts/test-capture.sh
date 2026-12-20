#!/bin/bash
# All writes, including Gradle's user home and clean targets, stay in a fresh fixture copy.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
mkdir -p .build
lab="$(mktemp -d "$root/.build/lab.XXXXXX")"
export GRADLE_USER_HOME="$lab/home"
export GRADLELENS_LAB="$lab/BuildLab"
gradle="${GRADLE_BIN:-$(command -v gradle || true)}"
if [[ -z "${JAVA_HOME:-}" && -x "/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin/java" ]]; then
    export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
fi
if [[ ! -x "$gradle" ]]; then echo "Set GRADLE_BIN to an installed Gradle distribution." >&2; exit 2; fi
helper="$root/Sources/GradleLensCore/Resources"
mkdir -p "$GRADLELENS_LAB/catalog" "$GRADLELENS_LAB/checkout"
cp Examples/BuildLab/*.gradle "$GRADLELENS_LAB/"
cd "$GRADLELENS_LAB"
echo "Review project: $PWD"
trap '"$gradle" --offline --stop >/dev/null 2>&1 || true' EXIT
common=(--offline --console=plain --warning-mode fail --configuration-cache --parallel --max-workers=3 --build-cache)
run_case() {
    local name="$1" expected="$2" code=0
    shift 2
    touch "$lab/$name.begin"
    /bin/zsh -f "$helper/gradlelens-run.zsh" --explain "$gradle" "${common[@]}" "$@" > "$lab/$name.log" 2>&1 || code=$?
    touch "$lab/$name.end"
    if [[ "$code" != "$expected" ]] || ! grep -q '^BUILD ' "$lab/$name.log"; then
        cat "$lab/$name.log"; exit 1
    fi
    printf '%-16s ' "$name"
    grep '^BUILD ' "$lab/$name.log"
}
"$gradle" "${common[@]}" verifyShop > "$lab/control.log"
run_case first 0 verifyShop -Pedition=blue
run_case reuse 0 verifyShop -Pedition=blue
grep -q 'Configuration cache entry reused' "$lab/reuse.log"
run_case changed 0 verifyShop -Pedition=green
run_case forced 0 verifyShop -Pedition=green --rerun-tasks
run_case excluded 0 verifyShop -x :catalog:render
run_case clean 0 clean
run_case restored 0 verifyShop -Pedition=blue
run_case localized 0 verifyShop -Duser.language=de -Duser.country=DE
run_case selection 1 missingTask
run_case configuration 1 verifyShop -PbrokenSettings
run_case recovered 0 verifyShop
run_case failure 1 verifyShop -PrejectOrder
"$gradle" --offline --warning-mode fail clean > "$lab/cleanup.log"
mkdir -p "$lab/Diagnosis/catalog" "$lab/Diagnosis/checkout"
cp "$GRADLELENS_LAB/build.gradle" "$lab/Diagnosis/"
sed 's/BuildLab/Diagnosis/g' "$GRADLELENS_LAB/settings.gradle" > "$lab/Diagnosis/settings.gradle"
cd "$lab/Diagnosis"
for n in {1..7}; do run_case "steady-$n" 0 checkStore -Pedition=base; done
for n in 1 2; do run_case "repeated-$n" 1 checkStore -Pedition=base -PrejectOrder; done
for n in 1 2 3; do
    run_case "slow-$n" 0 checkStore -Pedition="changed-$n" -Pserialized
done
grep -q ':checkout:render UP-TO-DATE' "$lab/steady-7.log"
grep -q ':checkStore FAILED' "$lab/repeated-2.log"
mkdir -p "$lab/Isolate/catalog" "$lab/Isolate/checkout"
cp "$lab/Diagnosis/build.gradle" "$lab/Isolate/"
sed 's/Diagnosis/Isolate/g' "$lab/Diagnosis/settings.gradle" > "$lab/Isolate/settings.gradle"
cd "$lab/Isolate"
run_case isolate-warmup 0 checkStore -Pedition=fixed
run_case isolate-before 0 checkStore -Pedition=fixed
run_case isolate-serialized 0 checkStore -Pedition=fixed -Pserialized
run_case isolate-restored 0 checkStore -Pedition=fixed
run_case isolate-edition 0 checkStore -Pedition=new-edition
grep -q ':checkout:render UP-TO-DATE' "$lab/isolate-serialized.log"
mkdir -p "$lab/RuleChange/catalog" "$lab/RuleChange/checkout"
cp "$lab/Diagnosis/build.gradle" "$lab/RuleChange/"
sed 's/Diagnosis/RuleChange/g' "$lab/Diagnosis/settings.gradle" > "$lab/RuleChange/settings.gradle"
cd "$lab/RuleChange"
run_case rule-before 0 checkStore -Pedition=internal-value -PapiToken=sensitive-test-value
printf '\nproject(":checkout").tasks.named("validateSection") { mustRunAfter(":catalog:validateSection") }\n' >> build.gradle
run_case rule-after 0 checkStore -Pedition=internal-value -PapiToken=sensitive-test-value
if grep -E 'internal-value|sensitive-test-value|apiToken|Thread.sleep' .gradle/gradlelens/runs/*.json >/dev/null; then
    echo "Unexpected property or script content in trace" >&2
    exit 1
fi
mkdir -p "$lab/Direct" "$GRADLE_USER_HOME/init.d"
cp "$helper/gradlelens.init.gradle.kts" "$GRADLE_USER_HOME/init.d/"
mkdir -p "$GRADLE_USER_HOME/gradlelens"
scope="$GRADLE_USER_HOME/gradlelens/projects-v1.txt"
printf '%s\n' '# GradleLens included projects v1' "$lab/Direct" "$lab/Concurrent" "$lab/ReadOnly" > "$scope"
cd "$lab/Direct"
printf "rootProject.name = 'Direct'\nincludeBuild('tools')\n" > settings.gradle
mkdir -p tools
printf "rootProject.name = 'tools'\n" > tools/settings.gradle
printf "tasks.register('compileTools') { doLast { Thread.sleep(100) } }\n" > tools/build.gradle
printf "tasks.register('packageTools') { dependsOn gradle.includedBuild('tools').task(':compileTools') }\n" > build.gradle
"$gradle" "${common[@]}" packageTools > "$lab/direct.log"
"$gradle" "${common[@]}" packageTools > "$lab/direct-reuse.log"
grep -q 'Configuration cache entry reused' "$lab/direct-reuse.log"
printf '%s\n' '# GradleLens included projects v1' "$lab/Concurrent" "$lab/ReadOnly" > "$scope"
"$gradle" "${common[@]}" packageTools > "$lab/excluded-project.log"
grep -q 'Configuration cache entry reused' "$lab/excluded-project.log"
[[ "$(find .gradle/gradlelens/runs -name 'scan-*.json' | wc -l)" -eq 2 ]]
/bin/zsh -f "$helper/gradlelens-run.zsh" "$gradle" --offline --warning-mode fail --configuration-cache --max-workers 1 --no-parallel --no-build-cache packageTools > "$lab/options.log"
grep -q 'Configuration cache entry reused' "$lab/options.log"
mkdir "$lab/Concurrent"
cd "$lab/Concurrent"
printf "rootProject.name = 'Concurrent'\n" > settings.gradle
"$gradle" --offline --warning-mode fail help > "$lab/concurrent-a.log" &
first_pid=$!
"$gradle" --offline --warning-mode fail help > "$lab/concurrent-b.log" &
second_pid=$!
wait "$first_pid"
wait "$second_pid"
mkdir "$lab/ReadOnly"
cd "$lab/ReadOnly"
printf "rootProject.name = 'ReadOnly'\n" > settings.gradle
mkdir -p .gradle
touch .gradle/gradlelens
"$gradle" "${common[@]}" help > "$lab/blocked.log" 2>&1
grep -q 'GradleLens could not save' "$lab/blocked.log"
cd "$root"
swift test --filter BuildLab
echo "Review project: $GRADLELENS_LAB"
printf 'Launch with: swift run GradleLens --review --open "%s"\n' "$GRADLELENS_LAB"
printf 'Investigate slow builds: swift run GradleLens --review --open "%s" --open "%s" --open "%s"\n' "$lab/Diagnosis" "$lab/Isolate" "$lab/RuleChange"
printf 'Isolate one change: swift run GradleLens --review --open "%s"\n' "$lab/Isolate"
printf 'Inspect a script edit: swift run GradleLens --review --open "%s"\n' "$lab/RuleChange"
