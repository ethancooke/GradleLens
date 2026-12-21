#!/usr/bin/env bash
# Copy the GradleLens bootstrap init script and local collector JAR into $GRADLE_USER_HOME.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RES="$ROOT/Sources/GradleLensCore/Resources"
SRC_SCRIPT="$RES/gradlelens.init.gradle"
SRC_JAR="$RES/gradlelens-collector.jar"
HOME_DIR="${GRADLE_USER_HOME:-$HOME/.gradle}"
DEST_DIR="$HOME_DIR/init.d"
JAR_DIR="$HOME_DIR/gradlelens"
DEST="$DEST_DIR/gradlelens.init.gradle"
DEST_JAR="$JAR_DIR/gradlelens-collector.jar"
LEGACY="$DEST_DIR/gradlelens.init.gradle.kts"
if [[ ! -f "$SRC_SCRIPT" || ! -f "$SRC_JAR" ]]; then
    echo "ERROR: missing bundled capture resources in $RES" >&2
    exit 1
fi
mkdir -p "$DEST_DIR" "$JAR_DIR"
for path in "$DEST" "$DEST_JAR" "$LEGACY"; do
    if [[ -e "$path" || -L "$path" ]]; then
        echo "Existing helper artifact at $path. Review or update it in GradleLens Settings before installing." >&2
        exit 1
    fi
done
cp -n "$SRC_JAR" "$DEST_JAR"
if ! cp -n "$SRC_SCRIPT" "$DEST"; then
    rm -f "$DEST_JAR"
    exit 1
fi
echo "Installed $DEST and $DEST_JAR"
echo "Open GradleLens and choose Manage projects. Only included roots receive automatic reports."
