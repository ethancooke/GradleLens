#!/usr/bin/env bash
# Rebuilds the collector JAR from packaging-lab/src and verifies exact .class
# SHA-256 parity against Sources/GradleLensCore/Resources/gradlelens-collector.jar,
# ignoring zip timestamps/metadata. Also checks Java 21 (major 65) bytecode and
# presence of com/gradlelens/collector/GradleLensPlugin.class.
set -euo pipefail

LAB_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$LAB_DIR/../../.." && pwd)"
BUNDLED_JAR="$REPO_ROOT/Sources/GradleLensCore/Resources/gradlelens-collector.jar"
BUILD_SCRIPT="$LAB_DIR/build-collector.sh"

if [[ ! -f "$BUNDLED_JAR" ]]; then
  echo "error: bundled collector JAR not found at $BUNDLED_JAR" >&2
  exit 1
fi
if [[ ! -f "$BUILD_SCRIPT" ]]; then
  echo "error: build script not found at $BUILD_SCRIPT" >&2
  exit 1
fi

mkdir -p "$REPO_ROOT/.build"
TMP_DIR="$REPO_ROOT/.build/jar-parity.$$-$(date +%s)"
mkdir -p "$TMP_DIR/tmp"
trap 'rm -rf "$TMP_DIR"' EXIT

REBUILT_JAR="$TMP_DIR/gradlelens-collector.jar"
TMPDIR="$TMP_DIR/tmp" bash "$BUILD_SCRIPT" "$REBUILT_JAR" >/dev/null

if [[ ! -s "$REBUILT_JAR" ]]; then
  echo "error: rebuilt collector JAR is missing or empty at $REBUILT_JAR" >&2
  exit 1
fi

python3 - "$REBUILT_JAR" "$BUNDLED_JAR" <<'PY'
import hashlib
import pathlib
import struct
import sys
import zipfile

rebuilt_path, bundled_path = sys.argv[1], sys.argv[2]
REQUIRED_PLUGIN_CLASS = "com/gradlelens/collector/GradleLensPlugin.class"
EXPECTED_MAJOR = 65  # Java 21

bundled = pathlib.Path(bundled_path)
digest = hashlib.sha256(bundled.read_bytes()).hexdigest()
if f"def expectedDigest = '{digest}'" not in bundled.with_name("gradlelens.init.gradle").read_text():
    sys.exit("Collector JAR and bootstrap digest differ. Rebuild the bundled pair.")


def read_classes(jar_path: str) -> dict[str, bytes]:
    classes: dict[str, bytes] = {}
    with zipfile.ZipFile(jar_path, "r") as zf:
        for info in zf.infolist():
            if info.is_dir() or not info.filename.endswith(".class"):
                continue
            classes[info.filename] = zf.read(info.filename)
    return classes


rebuilt = read_classes(rebuilt_path)
bundled = read_classes(bundled_path)

errors: list[str] = []

if not rebuilt:
    errors.append(f"rebuilt JAR contains no .class entries: {rebuilt_path}")
if not bundled:
    errors.append(f"bundled JAR contains no .class entries: {bundled_path}")

if REQUIRED_PLUGIN_CLASS not in bundled:
    errors.append(f"bundled JAR is missing required class: {REQUIRED_PLUGIN_CLASS}")

for name in sorted(bundled):
    data = bundled[name]
    if len(data) < 8 or data[:4] != b"\xca\xfe\xba\xbe":
        errors.append(f"bundled class has invalid classfile magic: {name}")
        continue
    major = struct.unpack(">H", data[6:8])[0]
    if major != EXPECTED_MAJOR:
        errors.append(
            f"bundled class {name} has major version {major} "
            f"(expected {EXPECTED_MAJOR} for Java 21)"
        )

rebuilt_names = set(rebuilt)
bundled_names = set(bundled)

missing_in_bundled = sorted(rebuilt_names - bundled_names)
extra_in_bundled = sorted(bundled_names - rebuilt_names)
changed: list[tuple[str, str, str]] = []

for name in sorted(rebuilt_names & bundled_names):
    rh = hashlib.sha256(rebuilt[name]).hexdigest()
    bh = hashlib.sha256(bundled[name]).hexdigest()
    if rh != bh:
        changed.append((name, rh, bh))

if missing_in_bundled:
    errors.append("missing in bundled JAR: " + ", ".join(missing_in_bundled))
if extra_in_bundled:
    errors.append("extra in bundled JAR: " + ", ".join(extra_in_bundled))
if changed:
    for name, rh, bh in changed:
        errors.append(
            f"class content mismatch: {name} "
            f"(rebuilt={rh[:16]}... bundled={bh[:16]}...)"
        )

if errors:
    print("error: collector JAR class parity check failed:", file=sys.stderr)
    for err in errors:
        print(f"  - {err}", file=sys.stderr)
    sys.exit(1)

print(
    f"Collector JAR parity OK: {len(bundled)} .class entries match SHA-256, "
    f"all major version {EXPECTED_MAJOR} (Java 21), {REQUIRED_PLUGIN_CLASS} present."
)
PY
