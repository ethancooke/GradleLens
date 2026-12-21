#!/usr/bin/env bash
# Offline real-Gradle 9 probe for dependency resolution profiling (roadmap 5.4).
# Exercises three modules against a disposable local Maven repository (zero network):
#   1. :eager-config — resolves eagerRuntime during configuration time (before projectsEvaluated)
#   2. :lazy-exec    — resolves lazyRuntime during task execution time (inside doLast)
#   3. :unused       — defines unusedRuntime that is NEVER resolved
# Runs with --offline --no-configuration-cache --warning-mode fail --profile,
# then runs the env-gated Swift integration test.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
PROBE_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

GRADLE_BIN="${GRADLE_BIN:-$(command -v gradle || true)}"
if [[ -z "${JAVA_HOME:-}" || ! -x "${JAVA_HOME}/bin/java" ]]; then
  FALLBACK_JBR="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
  if [[ -x "${FALLBACK_JBR}/bin/java" ]]; then
    export JAVA_HOME="$FALLBACK_JBR"
  fi
fi
if [[ -z "$GRADLE_BIN" || ! -x "$GRADLE_BIN" ]]; then
  echo "error: Gradle not found. Set GRADLE_BIN to an installed Gradle distribution." >&2
  exit 2
fi

JAR_BIN="${JAVA_HOME:+$JAVA_HOME/bin/}jar"
if [[ ! -x "$JAR_BIN" ]]; then
  JAR_BIN="$(command -v jar || true)"
fi
if [[ -z "$JAR_BIN" || ! -x "$JAR_BIN" ]]; then
  echo "error: jar executable not found." >&2
  exit 2
fi

mkdir -p "$ROOT/.build"
LAB="$(mktemp -d "$ROOT/.build/lab.resolution-profile.XXXXXX")"
export GRADLE_USER_HOME="$LAB/home"

cleanup() {
  "$GRADLE_BIN" --offline --stop >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "Resolution profile lab: $LAB"
mkdir -p "$LAB/proj/eager-config" "$LAB/proj/lazy-exec" "$LAB/proj/unused" "$LAB/repo" "$LAB/home" "$LAB/out"

publish() {
  local group="$1" artifact="$2" version="$3" dep_artifact="${4:-}" dep_version="${5:-}"
  local group_path="${group//./\/}"
  local dir="$LAB/repo/$group_path/$artifact/$version"
  mkdir -p "$dir"
  {
    echo '<project><modelVersion>4.0.0</modelVersion>'
    echo "<groupId>$group</groupId><artifactId>$artifact</artifactId><version>$version</version>"
    if [[ -n "$dep_artifact" ]]; then
      echo "<dependencies><dependency><groupId>$group</groupId><artifactId>$dep_artifact</artifactId><version>$dep_version</version></dependency></dependencies>"
    fi
    echo '</project>'
  } > "$dir/$artifact-$version.pom"
  echo "$group:$artifact:$version" > "$LAB/marker.txt"
  "$JAR_BIN" --create --file "$dir/$artifact-$version.jar" -C "$LAB" marker.txt
}

publish "lab" "eager-lib" "1.0"
publish "lab" "eager-app" "1.0" "eager-lib" "1.0"
publish "lab" "lazy-lib" "1.0"
publish "lab" "lazy-app" "1.0" "lazy-lib" "1.0"
publish "lab" "unused-app" "1.0"

cat > "$LAB/proj/settings.gradle" <<'EOF'
rootProject.name = 'ResolutionProfileLab'
include 'eager-config', 'lazy-exec', 'unused'
EOF

cat > "$LAB/proj/build.gradle" <<EOF
allprojects {
    repositories {
        maven {
            url = uri('${LAB}/repo')
        }
    }
}
EOF

cat > "$LAB/proj/eager-config/build.gradle" <<'EOF'
configurations {
    eagerRuntime {
        canBeConsumed = false
        canBeResolved = true
    }
}

dependencies {
    eagerRuntime 'lab:eager-app:1.0'
}

// Intentionally resolve at configuration time (before projectsEvaluated).
def resolved = configurations.eagerRuntime.resolve()
logger.lifecycle("EAGER_CONFIG_RESOLVED count=${resolved.size()}")

tasks.register('eagerMarker') {
    doLast {
        logger.lifecycle('eagerMarker ok')
    }
}
EOF

cat > "$LAB/proj/lazy-exec/build.gradle" <<'EOF'
configurations {
    lazyRuntime {
        canBeConsumed = false
        canBeResolved = true
    }
}

dependencies {
    lazyRuntime 'lab:lazy-app:1.0'
}

tasks.register('resolveLazy') {
    doLast {
        def resolved = configurations.lazyRuntime.resolve()
        logger.lifecycle("LAZY_EXEC_RESOLVED count=${resolved.size()}")
    }
}
EOF

cat > "$LAB/proj/unused/build.gradle" <<'EOF'
configurations {
    unusedRuntime {
        canBeConsumed = false
        canBeResolved = true
    }
}

dependencies {
    unusedRuntime 'lab:unused-app:1.0'
}

tasks.register('noopUnused') {
    doLast {
        logger.lifecycle('noopUnused ok')
    }
}
EOF

PROFILE_JSON="$LAB/out/resolution-profile.json"
LOG_FILE="$LAB/out/build.log"

(
  cd "$LAB/proj"
  "$GRADLE_BIN" --offline --no-configuration-cache --console=plain --warning-mode fail --profile \
    -I "$PROBE_DIR/resolution-profile.init.gradle" \
    -PprobeOutput="$PROFILE_JSON" \
    :eager-config:eagerMarker :lazy-exec:resolveLazy :unused:noopUnused
) > "$LOG_FILE" 2>&1

if grep -q 'RES_PROFILE_.*:unused:unusedRuntime' "$LOG_FILE"; then
  echo "error: unusedRuntime was unexpectedly resolved!" >&2
  cat "$LOG_FILE" >&2
  exit 1
fi

HTML_PROFILE="$(find "$LAB/proj/build/reports/profile" -name 'profile-*.html' | head -n 1 || true)"
if [[ -n "$HTML_PROFILE" ]]; then
  cp "$HTML_PROFILE" "$LAB/out/gradle-profile.html"
fi

echo "=== Lab build markers ==="
grep -E '^(EAGER_CONFIG_RESOLVED|LAZY_EXEC_RESOLVED|RES_PROFILE_BEFORE|RES_PROFILE_AFTER|BUILD |See the profiling report)' "$LOG_FILE" || true

echo "=== Resolution profile JSON ==="
cat "$PROFILE_JSON"

GRADLELENS_RES_PROFILE_LAB="$LAB" swift test --filter ResolutionProfileTests/realGradleResolutionProfileLab
