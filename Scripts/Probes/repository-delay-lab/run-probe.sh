#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/../../.." && pwd)"
lab_dir="$(cd "$(dirname "$0")" && pwd)"

if [[ -z "${JAVA_HOME:-}" || ! -x "${JAVA_HOME}/bin/java" ]]; then
    fallback_jbr="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
    if [[ -x "${fallback_jbr}/bin/java" ]]; then
        export JAVA_HOME="${fallback_jbr}"
    fi
fi

gradle="${GRADLE_BIN:-$(command -v gradle || true)}"
if [[ -z "$gradle" || ! -x "$gradle" ]]; then
    echo "Gradle executable not found. Set GRADLE_BIN or install gradle." >&2
    exit 1
fi

mkdir -p "$root/.build"
lab="$(mktemp -d "$root/.build/lab.repo-delay.XXXXXX")"
echo "Repository delay probe lab: $lab"

project="$lab/project"
maven_dir="$lab/local-maven"
export GRADLE_USER_HOME="$lab/gradle-home"
mkdir -p "$project" "$maven_dir/com/lab/sample-lib/1.0" "$GRADLE_USER_HOME"

# Synthesize a tiny local JAR and POM offline so zero network access is required.
python3 - "$maven_dir/com/lab/sample-lib/1.0" <<'PY'
import os, sys, zipfile

base = sys.argv[1]
jar_path = os.path.join(base, "sample-lib-1.0.jar")
with zipfile.ZipFile(jar_path, "w", compression=zipfile.ZIP_STORED) as zf:
    zf.writestr("META-INF/MANIFEST.MF", "Manifest-Version: 1.0\n")
    zf.writestr("com/lab/sample.txt", "offline-repo-delay-probe\n")

pom_path = os.path.join(base, "sample-lib-1.0.pom")
with open(pom_path, "w") as f:
    f.write("""<?xml version="1.0" encoding="UTF-8"?>
<project xmlns="http://maven.apache.org/POM/4.0.0">
  <modelVersion>4.0.0</modelVersion>
  <groupId>com.lab</groupId>
  <artifactId>sample-lib</artifactId>
  <version>1.0</version>
</project>
""")
PY

cat > "$project/settings.gradle" <<EOF
rootProject.name = 'repo-delay-lab'
dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        maven {
            name = 'localLab'
            url = uri('${maven_dir}')
            content {
                includeGroup 'com.lab'
            }
        }
        maven {
            name = 'corpMock'
            url = uri('https://probeuser:PROBE_SECRET_PASS@artifactory.corp.internal:8443/maven?apiKey=PROBE_QUERY_999')
            content {
                excludeGroup 'com.lab'
            }
        }
    }
}
EOF

cat > "$project/build.gradle" <<'EOF'
configurations {
    sampleClasspath
}

dependencies {
    sampleClasspath 'com.lab:sample-lib:1.0'
}

tasks.register('resolveSample') {
    def resolvedFiles = configurations.sampleClasspath
    def outFile = layout.buildDirectory.file('resolved.txt')
    inputs.files(resolvedFiles)
    outputs.file(outFile)
    doLast {
        def lines = resolvedFiles.files.collect { "${it.name}:${it.length()}" }.sort()
        outFile.get().asFile.parentFile.mkdirs()
        outFile.get().asFile.text = lines.join('\n') + '\n'
    }
}
EOF

cleanup() {
    (cd "$project" && "$gradle" --offline --stop >/dev/null 2>&1) || true
}
trap cleanup EXIT

(cd "$project" && "$gradle" --version > "$lab/version.txt" 2>&1)

# Control run without init script.
control_project="$lab/control-project"
mkdir -p "$control_project"
cp "$project/settings.gradle" "$project/build.gradle" "$control_project/"
(
    cd "$control_project"
    "$gradle" --offline --no-configuration-cache --warning-mode=fail --console=plain resolveSample \
        > "$lab/control.log" 2>&1
)
grep -q 'sample-lib-1.0.jar:' "$control_project/build/resolved.txt"

# Observed run with read-only public API probe init script.
observed_log="$lab/observed.log"
(
    cd "$project"
    "$gradle" --offline --no-configuration-cache --warning-mode=fail --console=plain \
        -I "$lab_dir/repo-probe.init.gradle" \
        resolveSample -PprobeScenario=offline-local-maven \
        > "$observed_log" 2>&1
)

# Confirm identical resolution output and zero leaked secrets in the probe output.
diff -u "$control_project/build/resolved.txt" "$project/build/resolved.txt"
for secret in probeuser PROBE_SECRET_PASS artifactory.corp.internal PROBE_QUERY_999 apiKey; do
    if grep -q "$secret" "$observed_log"; then
        echo "ERROR: Probe log leaked secret token '$secret'!" >&2
        exit 1
    fi
done

echo "=== Observed repo probe lines ==="
grep -E '^REPO_PROBE_(REPO|RESOLVE|REGISTRY|INTERNAL) ' "$observed_log" || true

python3 - "$lab" <<'PY'
import json, os, re, sys

lab = sys.argv[1]
version_text = open(os.path.join(lab, "version.txt")).read()
gradle_m = re.search(r"Gradle\s+([0-9.]+)", version_text)
jvm_m = re.search(r"Launcher JVM:\s+([^\n]+)", version_text)

def parse_kv(line):
    prefix, rest = line.split(" ", 1)
    out = {}
    for part in rest.strip().split("|"):
        if "=" in part:
            k, v = part.split("=", 1)
            out[k] = v
    return prefix, out

registry_methods = []
public_api = {}
internal_types = []
repositories = []
resolutions = []

for line in open(os.path.join(lab, "observed.log")).read().splitlines():
    if not line.startswith("REPO_PROBE_"):
        continue
    tag, kv = parse_kv(line)
    if tag == "REPO_PROBE_REGISTRY" and not registry_methods:
        registry_methods = [m for m in kv.get("methods", "").split(",") if m]
    elif tag == "REPO_PROBE_PUBLIC_API":
        t = kv.get("type", "unknown")
        if t not in public_api:
            public_api[t] = [m for m in kv.get("methods", "").split(";") if m]
    elif tag == "REPO_PROBE_INTERNAL":
        entry = {
            "name": kv.get("name"),
            "exists": kv.get("exists") == "true",
            "package": kv.get("package"),
            "isInternal": kv.get("isInternal") == "true",
        }
        if entry not in internal_types:
            internal_types.append(entry)
    elif tag == "REPO_PROBE_REPO":
        repositories.append({
            "scope": kv.get("scope"),
            "name": kv.get("name"),
            "type": kv.get("type"),
            "scheme": kv.get("scheme"),
            "hostLabel": kv.get("hostLabel"),
            "isPrivate": kv.get("isPrivate") == "true",
            "redactedCredentials": kv.get("redactedCredentials") == "true",
            "redactedQuery": kv.get("redactedQuery") == "true",
        })
    elif tag == "REPO_PROBE_RESOLVE":
        resolutions.append({
            "configuration": kv.get("configuration"),
            "components": int(kv.get("components", "0")),
            "dependencies": int(kv.get("dependencies", "0")),
            "unresolved": int(kv.get("unresolved", "0")),
        })

summary = {
    "gradleVersion": gradle_m.group(1) if gradle_m else "unknown",
    "launcherJvm": jvm_m.group(1).strip() if jvm_m else "unknown",
    "registryMethods": registry_methods,
    "publicApiMethods": public_api,
    "internalResourceOperationTypes": internal_types,
    "repositories": repositories,
    "resolutions": resolutions,
    "controlOutputMatches": True,
}

out_path = os.path.join(lab, "probe-summary.json")
with open(out_path, "w") as f:
    json.dump(summary, f, indent=2, sort_keys=True)
print(f"Wrote {out_path}")
PY

cleanup
trap - EXIT

echo "Running env-gated RepositoryDelaysTests against $lab"
if [[ -f "$root/Tests/GradleLensCoreTests/RepositoryDelaysTests.swift" ]]; then
    (cd "$root" && GRADLELENS_REPO_DELAY_LAB="$lab" swift test --filter RepositoryDelaysTests)
else
    echo "Skipping swift test (RepositoryDelaysTests.swift not yet created)"
fi
