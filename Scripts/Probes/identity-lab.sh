#!/bin/bash
# Offline real-Gradle probe exercising invocation identity protections (roadmap 1.5).
# All writes, including Gradle's user home, stay in a fresh temp directory under .build/.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root"
gradle="${GRADLE_BIN:-$(command -v gradle || true)}"
if [[ -z "${JAVA_HOME:-}" && -x "/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin/java" ]]; then
    export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
fi
if [[ ! -x "$gradle" ]]; then
    echo "Set GRADLE_BIN to an installed Gradle distribution." >&2
    exit 2
fi
mkdir -p .build
lab="$(mktemp -d "$root/.build/lab.identity.XXXXXX")"
export GRADLE_USER_HOME="$lab/home"
helper="$root/Sources/GradleLensCore/Resources"
echo "Identity lab: $lab"

unwritable_dirs=()
cleanup() {
    for dir in "${unwritable_dirs[@]:-}"; do
        if [[ -n "$dir" && -e "$dir" ]]; then
            chmod 700 "$dir" 2>/dev/null || true
        fi
    done
    "$gradle" --offline --stop >/dev/null 2>&1 || true
}
trap cleanup EXIT

base=(--offline --console=plain --warning-mode fail)
cached=("${base[@]}" --configuration-cache)

verify_session_pairs() {
    local dir="$1" expected_count="$2"
    python3 - "$dir" "$expected_count" <<'PY'
import json, pathlib, sys
inbox = pathlib.Path(sys.argv[1])
expected = int(sys.argv[2])
files = sorted(inbox.glob("scan-*.json"))
assert len(files) == expected, f"Expected {expected} reports in {inbox}, found {len(files)}: {files}"
ids = set()
sessions = set()
for path in files:
    data = json.loads(path.read_text())
    assert data["schemaVersion"] == 3, f"Expected schema 3 in {path}"
    client_session = data.get("session")
    events = data["events"]
    event_session = events.get("session")
    assert client_session and event_session, f"Missing session in {path}"
    assert client_session.lower() == event_session.lower(), f"Session mismatch in {path}: {client_session} != {event_session}"
    assert path.name == f"scan-{client_session.lower()}.json", f"Filename mismatch: {path.name} vs {client_session}"
    assert events["id"] not in ids, f"Duplicate run id {events['id']}"
    assert client_session.lower() not in sessions, f"Duplicate session {client_session}"
    ids.add(events["id"])
    sessions.add(client_session.lower())
    task_paths = [t["path"] for t in events["tasks"]]
    assert len(task_paths) == len(set(task_paths)), f"Duplicate task paths in {path}: {task_paths}"
print(f"Verified {len(files)} launcher report(s) in {inbox.parent.parent.parent.name}")
PY
}

# 1. Concurrent launcher runs (no init.d installed)
mkdir -p "$lab/ConcurrentLauncher"
cd "$lab/ConcurrentLauncher"
printf "rootProject.name = 'ConcurrentLauncher'\n" > settings.gradle
printf "tasks.register('ping') { doLast { Thread.sleep(150) } }\n" > build.gradle
/bin/zsh -f "$helper/gradlelens-run.zsh" "$gradle" "${base[@]}" ping > "$lab/conc-launcher-a.log" 2>&1 &
pid_a=$!
/bin/zsh -f "$helper/gradlelens-run.zsh" "$gradle" "${base[@]}" ping > "$lab/conc-launcher-b.log" 2>&1 &
pid_b=$!
wait "$pid_a"
wait "$pid_b"
verify_session_pairs "$lab/ConcurrentLauncher/.gradle/gradlelens/runs" 2
echo "PASS concurrent-launcher"

# 2. Configuration-cache store + reuse via launcher
mkdir -p "$lab/ConfigCache"
cd "$lab/ConfigCache"
printf "rootProject.name = 'ConfigCache'\n" > settings.gradle
printf "tasks.register('work') { doLast { Thread.sleep(80) } }\n" > build.gradle
touch "$lab/cc-store.begin"
/bin/zsh -f "$helper/gradlelens-run.zsh" "$gradle" "${cached[@]}" work > "$lab/cc-store.log" 2>&1
touch "$lab/cc-store.end"
touch "$lab/cc-reuse.begin"
/bin/zsh -f "$helper/gradlelens-run.zsh" "$gradle" "${cached[@]}" work > "$lab/cc-reuse.log" 2>&1
touch "$lab/cc-reuse.end"
grep -q 'Configuration cache entry reused' "$lab/cc-reuse.log"
verify_session_pairs "$lab/ConfigCache/.gradle/gradlelens/runs" 2
python3 - "$lab/ConfigCache/.gradle/gradlelens/runs" <<'PY'
import json, pathlib, sys
files = sorted(pathlib.Path(sys.argv[1]).glob("scan-*.json"))
docs = sorted((json.loads(p.read_text()) for p in files), key=lambda d: d["startMs"])
assert docs[0]["events"]["id"] != docs[1]["events"]["id"], "Config cache reused run ID"
assert docs[1]["startMs"] >= docs[0]["startMs"], "Second run startMs moved backward"
assert docs[1]["events"]["observedMs"] > docs[0]["events"]["observedMs"], "Stale observedMs on cache reuse"
assert docs[0]["endMs"] <= docs[1]["startMs"] + 50, "Overlapping sequential run timestamps"
PY
echo "PASS config-cache-reuse"

# 3. Composite build (store + reuse via launcher; root captures :compile and :tools:compile once each)
mkdir -p "$lab/Composite/tools"
cd "$lab/Composite"
printf "rootProject.name = 'Composite'\nincludeBuild('tools')\n" > settings.gradle
printf "tasks.register('compile') { doLast { Thread.sleep(50) } }\n" > build.gradle
printf "tasks.register('packageTools') { dependsOn 'compile', gradle.includedBuild('tools').task(':compile') }\n" >> build.gradle
printf "rootProject.name = 'tools'\n" > tools/settings.gradle
printf "tasks.register('compile') { doLast { Thread.sleep(50) } }\n" > tools/build.gradle
/bin/zsh -f "$helper/gradlelens-run.zsh" "$gradle" "${cached[@]}" packageTools > "$lab/comp-store.log" 2>&1
/bin/zsh -f "$helper/gradlelens-run.zsh" "$gradle" "${cached[@]}" packageTools > "$lab/comp-reuse.log" 2>&1
grep -q 'Configuration cache entry reused' "$lab/comp-reuse.log"
verify_session_pairs "$lab/Composite/.gradle/gradlelens/runs" 2
if [[ -e "$lab/Composite/tools/.gradle/gradlelens" ]]; then
    echo "Included build unexpectedly created gradlelens output" >&2
    exit 1
fi
python3 - "$lab/Composite/.gradle/gradlelens/runs" <<'PY'
import json, pathlib, sys
for p in sorted(pathlib.Path(sys.argv[1]).glob("scan-*.json")):
    tasks = [t["path"] for t in json.loads(p.read_text())["events"]["tasks"]]
    assert ":compile" in tasks and ":tools:compile" in tasks and ":packageTools" in tasks, f"Missing composite tasks in {p}: {tasks}"
    assert len(tasks) == len(set(tasks)), f"Duplicate task paths in {p}: {tasks}"
PY
echo "PASS composite-build"

# 4. Stray GRADLELENS_SESSION without staging directory must NOT fall back to automatic capture
mkdir -p "$lab/DanglingSession"
cd "$lab/DanglingSession"
printf "rootProject.name = 'DanglingSession'\n" > settings.gradle
printf "tasks.register('ok') { doLast { } }\n" > build.gradle
dangling_id="$(/usr/bin/uuidgen | tr '[:upper:]' '[:lower:]')"
GRADLELENS_SESSION="$dangling_id" "$gradle" "${base[@]}" -I "$helper/gradlelens.init.gradle" ok > "$lab/dangling.log" 2>&1
if [[ -d "$lab/DanglingSession/.gradle/gradlelens/runs" ]] && find "$lab/DanglingSession/.gradle/gradlelens/runs" -name 'scan-*.json' | grep -q .; then
    echo "Dangling GRADLELENS_SESSION unexpectedly wrote a standalone report" >&2
    exit 1
fi
echo "PASS dangling-session"

# 5. Interrupted / cancelled build mid-execution via launcher
mkdir -p "$lab/Cancelled"
cd "$lab/Cancelled"
printf "rootProject.name = 'Cancelled'\n" > settings.gradle
cat > build.gradle <<'EOF'
tasks.register('slow') {
    doLast {
        file('started.marker').text = 'running'
        Thread.sleep(30000)
    }
}
EOF
cancel_code=0
/bin/zsh -f "$helper/gradlelens-run.zsh" "$gradle" "${base[@]}" --no-daemon slow > "$lab/cancelled.log" 2>&1 &
launcher_pid=$!
for _ in $(seq 1 120); do
    if [[ -f "$lab/Cancelled/started.marker" ]]; then break; fi
    if ! kill -0 "$launcher_pid" 2>/dev/null; then break; fi
    sleep 0.25
done
if [[ ! -f "$lab/Cancelled/started.marker" ]]; then
    echo "Cancelled fixture did not reach slow task" >&2
    cat "$lab/cancelled.log" >&2 || true
    kill -TERM "$launcher_pid" 2>/dev/null || true
    wait "$launcher_pid" 2>/dev/null || true
    exit 1
fi
pkill -TERM -P "$launcher_pid" 2>/dev/null || true
sleep 0.2
if kill -0 "$launcher_pid" 2>/dev/null; then
    pkill -KILL -P "$launcher_pid" 2>/dev/null || true
fi
wait "$launcher_pid" || cancel_code=$?
if [[ "$cancel_code" -eq 0 ]]; then
    echo "Cancelled build unexpectedly exited 0" >&2
    exit 1
fi
python3 - "$lab/Cancelled/.gradle/gradlelens/runs" <<'PY'
import json, pathlib, sys
inbox = pathlib.Path(sys.argv[1])
if inbox.exists():
    for path in sorted(inbox.glob("scan-*.json")):
        data = json.loads(path.read_text())
        assert data["exitCode"] != 0, f"Cancelled report claimed exitCode 0: {path}"
        assert data["events"]["outcome"] != "succeeded", f"Cancelled report claimed succeeded: {path}"
    leftovers = list(inbox.glob(".session-*"))
    assert not leftovers, f"Staging directories left behind after cancelled run: {leftovers}"
PY
echo "PASS cancelled-launcher (exit=$cancel_code)"

# 6. Unwritable destination under launcher (exit 0 and exit 1 preserved, stderr warns)
mkdir -p "$lab/UnwritableLauncher/.gradle/gradlelens/runs"
cd "$lab/UnwritableLauncher"
printf "rootProject.name = 'UnwritableLauncher'\n" > settings.gradle
printf "tasks.register('ok') { doLast { } }\ntasks.register('boom') { doLast { throw new GradleException('boom') } }\n" > build.gradle
chmod 500 "$lab/UnwritableLauncher/.gradle/gradlelens/runs"
unwritable_dirs+=("$lab/UnwritableLauncher/.gradle/gradlelens/runs")

uw_ok_code=0
/bin/zsh -f "$helper/gradlelens-run.zsh" "$gradle" "${base[@]}" ok > "$lab/uw-launcher-ok.log" 2>&1 || uw_ok_code=$?
if [[ "$uw_ok_code" -ne 0 ]]; then
    echo "Unwritable launcher changed exit 0 to $uw_ok_code" >&2
    cat "$lab/uw-launcher-ok.log" >&2
    exit 1
fi
grep -q 'GradleLens could not save' "$lab/uw-launcher-ok.log"

uw_fail_code=0
/bin/zsh -f "$helper/gradlelens-run.zsh" "$gradle" "${base[@]}" boom > "$lab/uw-launcher-fail.log" 2>&1 || uw_fail_code=$?
if [[ "$uw_fail_code" -ne 1 ]]; then
    echo "Unwritable launcher changed exit 1 to $uw_fail_code" >&2
    cat "$lab/uw-launcher-fail.log" >&2
    exit 1
fi
grep -q 'GradleLens could not save' "$lab/uw-launcher-fail.log"
chmod 700 "$lab/UnwritableLauncher/.gradle/gradlelens/runs"
if find "$lab/UnwritableLauncher/.gradle/gradlelens/runs" -mindepth 1 | grep -q .; then
    echo "Unexpected files in unwritable launcher inbox" >&2
    exit 1
fi
echo "PASS unwritable-launcher"

# 7. Install init script in isolated GRADLE_USER_HOME for automatic capture checks
mkdir -p "$GRADLE_USER_HOME/init.d" "$GRADLE_USER_HOME/gradlelens"
cp "$helper/gradlelens.init.gradle" "$GRADLE_USER_HOME/init.d/"
cp "$helper/gradlelens-collector.jar" "$GRADLE_USER_HOME/gradlelens/"
mkdir -p "$lab/ConcurrentAutomatic" "$lab/UnwritableAuto/.gradle/gradlelens/runs"
printf '%s\n' '# GradleLens included projects v1' \
    "$lab/ConcurrentAutomatic" "$lab/UnwritableAuto" \
    > "$GRADLE_USER_HOME/gradlelens/projects-v1.txt"

# 7a. Concurrent automatic runs
cd "$lab/ConcurrentAutomatic"
printf "rootProject.name = 'ConcurrentAutomatic'\n" > settings.gradle
printf "tasks.register('ping') { doLast { Thread.sleep(150) } }\n" > build.gradle
"$gradle" "${base[@]}" ping > "$lab/conc-auto-a.log" 2>&1 &
auto_a=$!
"$gradle" "${base[@]}" ping > "$lab/conc-auto-b.log" 2>&1 &
auto_b=$!
wait "$auto_a"
wait "$auto_b"
python3 - "$lab/ConcurrentAutomatic/.gradle/gradlelens/runs" <<'PY'
import json, pathlib, sys
files = sorted(pathlib.Path(sys.argv[1]).glob("scan-*.json"))
assert len(files) == 2, f"Expected 2 automatic reports, found {len(files)}"
ids = set()
for p in files:
    d = json.loads(p.read_text())
    assert d["schemaVersion"] == 2
    assert "session" not in d, f"Automatic report should not carry session: {p}"
    assert d["id"] not in ids
    ids.add(d["id"])
    assert p.name == f"scan-{d['id']}.json"
PY
echo "PASS concurrent-automatic"

# 7b. Unwritable destination under automatic capture
cd "$lab/UnwritableAuto"
printf "rootProject.name = 'UnwritableAuto'\n" > settings.gradle
printf "tasks.register('ok') { doLast { } }\n" > build.gradle
chmod 500 "$lab/UnwritableAuto/.gradle/gradlelens/runs"
unwritable_dirs+=("$lab/UnwritableAuto/.gradle/gradlelens/runs")
uw_auto_code=0
"$gradle" "${base[@]}" ok > "$lab/uw-auto-ok.log" 2>&1 || uw_auto_code=$?
if [[ "$uw_auto_code" -ne 0 ]]; then
    echo "Unwritable automatic capture changed exit 0 to $uw_auto_code" >&2
    cat "$lab/uw-auto-ok.log" >&2
    exit 1
fi
grep -q 'GradleLens could not save' "$lab/uw-auto-ok.log"
chmod 700 "$lab/UnwritableAuto/.gradle/gradlelens/runs"
if find "$lab/UnwritableAuto/.gradle/gradlelens/runs" -mindepth 1 | grep -q .; then
    echo "Unexpected files in unwritable automatic inbox" >&2
    exit 1
fi
echo "PASS unwritable-automatic"

# 8. Replay all real Gradle reports through Swift EventParser, BuildIndexer, and BuildHistoryStore
cd "$root"
GRADLELENS_IDENTITY_LAB="$lab" swift test --filter InvocationIdentityTests
echo "All identity-lab checks passed: $lab"
