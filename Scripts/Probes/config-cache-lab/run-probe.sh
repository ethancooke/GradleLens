#!/usr/bin/env bash
# Offline real-Gradle 9 lab for configuration-cache reuse diagnosis (roadmap 3.2).
# Runs 5 scenarios in a disposable project with a tracked Gradle property (`mode`),
# a task-only input (`edition`), and a seeded secret property (`secretToken`).
# Validates all 5 real logs via ConfigurationCacheLabTests/realGradleConfigCacheLab.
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
LAB="$(mktemp -d "$ROOT/.build/lab.config-cache-diagnosis.XXXXXX")"
export GRADLE_USER_HOME="$LAB/home"

cleanup() {
  "$GRADLE_BIN" --offline --stop >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "Configuration cache diagnosis lab: $LAB"
mkdir -p "$LAB/proj" "$LAB/home" "$LAB/logs"

cat > "$LAB/proj/settings.gradle" <<'EOF'
rootProject.name = 'ConfigCacheDiagnosisLab'
EOF

cat > "$LAB/proj/build.gradle" <<'EOF'
import org.gradle.api.DefaultTask
import org.gradle.api.file.RegularFileProperty
import org.gradle.api.provider.Property
import org.gradle.api.tasks.Input
import org.gradle.api.tasks.OutputFile
import org.gradle.api.tasks.TaskAction

abstract class CheckTask extends DefaultTask {
    @Input
    abstract Property<String> getEdition()

    @Input
    abstract Property<String> getModeValue()

    @OutputFile
    abstract RegularFileProperty getOutputFile()

    @TaskAction
    void run() {
        def target = outputFile.get().asFile
        target.parentFile.mkdirs()
        target.text = "${modeValue.get()}:${edition.get()}\n"
    }
}

def configuredMode = providers.gradleProperty('mode').orElse('default')
// Seed a sensitive-looking property read at configuration time to verify redaction.
def _unusedModeMarker = configuredMode.get()

tasks.register('checkTask', CheckTask) {
    modeValue.set(_unusedModeMarker)
    edition.set(providers.gradleProperty('edition').orElse('v1'))
    outputFile.set(layout.buildDirectory.file('result.txt'))
}
EOF

SECRET_VALUE="SEEDED_SECRET_VALUE_9F3A"

run_scenario() {
  local name="$1"
  shift
  local log="$LAB/logs/$name.log"
  "$GRADLE_BIN" -p "$LAB/proj" --offline --console=plain --warning-mode fail "$@" > "$log" 2>&1
  echo "=== $name ==="
  grep -E "Calculating task graph|Reusing configuration cache|Configuration cache entry|BUILD " "$log" || echo "(no cache lines)"
}

run_scenario "first-store" \
  --configuration-cache checkTask -Pmode=alpha -Pedition=v1 -PsecretToken="$SECRET_VALUE"

run_scenario "second-reuse" \
  --configuration-cache checkTask -Pmode=alpha -Pedition=v1 -PsecretToken="$SECRET_VALUE"

run_scenario "task-input-still-reuses" \
  --configuration-cache checkTask -Pmode=alpha -Pedition=v2 -PsecretToken="$SECRET_VALUE"
grep -qx "alpha:v2" "$LAB/proj/build/result.txt" || {
  echo "error: expected task input update alpha:v2 in result.txt" >&2
  exit 1
}

run_scenario "config-property-invalidates" \
  --configuration-cache checkTask -Pmode=beta -Pedition=v2 -PsecretToken="$SECRET_VALUE"
grep -qx "beta:v2" "$LAB/proj/build/result.txt" || {
  echo "error: expected property update beta:v2 in result.txt" >&2
  exit 1
}

run_scenario "disabled-no-cc" \
  --no-configuration-cache checkTask -Pmode=beta -Pedition=v2 -PsecretToken="$SECRET_VALUE"

if [[ "${GRADLELENS_SKIP_SWIFT_TEST:-0}" != "1" ]]; then
  GRADLELENS_CC_DIAGNOSIS_LAB="$LAB" swift test --filter ConfigurationCacheLabTests/realGradleConfigCacheLab
fi
