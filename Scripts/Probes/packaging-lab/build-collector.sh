#!/usr/bin/env bash
set -euo pipefail

LAB_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$LAB_DIR/../../.." && pwd)"
OUT_JAR="${1:-$REPO_ROOT/.build/packaging-lab/gradlelens-collector.jar}"

if [[ -n "${JAVA_HOME:-}" && -x "$JAVA_HOME/bin/javac" && -x "$JAVA_HOME/bin/jar" ]]; then
  JDK_HOME="$JAVA_HOME"
elif [[ -x "/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin/javac" ]]; then
  JDK_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
elif command -v javac >/dev/null 2>&1 && command -v jar >/dev/null 2>&1; then
  JDK_HOME="$(cd "$(dirname "$(command -v javac)")/.." && pwd)"
else
  echo "error: JDK with javac and jar not found (set JAVA_HOME)." >&2
  exit 1
fi

GRADLE_CMD="${GRADLE_BIN:-gradle}"
GRADLE_PATH="$(command -v "$GRADLE_CMD" || true)"
if [[ -z "$GRADLE_PATH" ]]; then
  echo "error: gradle executable not found (set GRADLE_BIN)." >&2
  exit 1
fi

# Resolve symlinks (Homebrew installs bin/gradle -> Cellar/.../bin/gradle with libs under ../libexec/lib).
GRADLE_REAL="$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$GRADLE_PATH")"
GRADLE_BIN_DIR="$(dirname "$GRADLE_REAL")"
GRADLE_ROOT="$(dirname "$GRADLE_BIN_DIR")"

if [[ -d "$GRADLE_ROOT/lib" ]]; then
  GRADLE_LIB="$GRADLE_ROOT/lib"
elif [[ -d "$GRADLE_ROOT/libexec/lib" ]]; then
  GRADLE_LIB="$GRADLE_ROOT/libexec/lib"
else
  echo "error: could not locate Gradle lib/ directory next to $GRADLE_REAL" >&2
  exit 1
fi

CP=""
for jar_file in "$GRADLE_LIB"/*.jar "$GRADLE_LIB"/plugins/*.jar; do
  [[ -f "$jar_file" ]] || continue
  if [[ -z "$CP" ]]; then
    CP="$jar_file"
  else
    CP="$CP:$jar_file"
  fi
done

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/gradlelens-collector-build.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/classes" "$(dirname "$OUT_JAR")"

SOURCES=()
while IFS= read -r -d '' file; do
  SOURCES+=("$file")
done < <(find "$LAB_DIR/src" -name '*.java' -print0 | sort -z)

"$JDK_HOME/bin/javac" \
  --release 21 \
  -Xlint:all \
  -cp "$CP" \
  -d "$STAGE/classes" \
  "${SOURCES[@]}"

"$JDK_HOME/bin/jar" \
  --create --date=2020-01-01T00:00:00Z \
  --file "$OUT_JAR" \
  -C "$STAGE/classes" .

python3 - "$REPO_ROOT/Sources/GradleLensCore/Resources" "$OUT_JAR" <<'PYTHON'
import hashlib, pathlib, re, sys
resources, output = map(pathlib.Path, sys.argv[1:])
if output.resolve() == resources / "gradlelens-collector.jar":
    bootstrap = resources / "gradlelens.init.gradle"
    digest = hashlib.sha256(output.read_bytes()).hexdigest()
    script, count = re.subn("def expectedDigest = '[0-9a-f]{64}'", f"def expectedDigest = '{digest}'", bootstrap.read_text())
    if count != 1:
        sys.exit("Missing unique bootstrap digest")
    bootstrap.write_text(script)
PYTHON
echo "$OUT_JAR"
