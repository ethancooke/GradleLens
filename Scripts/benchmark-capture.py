"""Compare automatic capture against uninstrumented Gradle using disposable BuildLab copies."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import statistics
import subprocess
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
HELPER = ROOT / "Sources/GradleLensCore/Resources/gradlelens.init.gradle"
COLLECTOR_JAR = ROOT / "Sources/GradleLensCore/Resources/gradlelens-collector.jar"
MODES = ("off", "included", "excluded")
FLAGS = ["--offline", "--console=plain", "--warning-mode", "fail", "--parallel",
         "--max-workers=3", "--build-cache"]
OUTCOMES = {"": "executed", "UP-TO-DATE": "upToDate", "FAILED": "failed",
            "FROM-CACHE": "fromCache", "SKIPPED": "skipped", "NO-SOURCE": "noSource"}


def prepare(folder, mode):
    project = folder / "BuildLab"
    home = folder / "home"
    home.mkdir(parents=True)
    for module in ("checkout", "catalog"):
        (project / module).mkdir(parents=True)
    for script in (ROOT / "Examples/BuildLab").glob("*.gradle"):
        shutil.copyfile(script, project / script.name)
    if mode != "off":
        (home / "init.d").mkdir()
        shutil.copyfile(HELPER, home / "init.d" / HELPER.name)
        (home / "gradlelens").mkdir()
        shutil.copyfile(COLLECTOR_JAR, home / "gradlelens" / COLLECTOR_JAR.name)
        scope = str(project) + "\n" if mode == "included" else ""
        (home / "gradlelens/projects-v1.txt").write_text("# GradleLens included projects v1\n" + scope)
    env = dict(os.environ, GRADLE_USER_HOME=str(home))
    env.pop("GRADLELENS_SESSION", None)
    return project, env


def cases(count):
    yield "first", 1, "disabled"
    for number in range(1, count + 1):
        yield "warm", number, "disabled"
    yield "store", 1, "stored"
    for number in range(1, count + 1):
        yield "reuse", number, "reused"
    yield "failure", 1, "reused"


def measure(gradle, project, env, mode, case, number):
    flag = "--no-configuration-cache" if case in ("first", "warm") else "--configuration-cache"
    command = [gradle, *FLAGS, flag, "verifyShop"]
    if case == "failure":
        command.append("-PrejectOrder")
    inbox = project / ".gradle/gradlelens/runs"
    before = set(inbox.glob("scan-*.json"))
    log = project.parent / f"{case}-{number}.log"
    with log.open("wb") as output:
        start = time.perf_counter_ns()
        result = subprocess.run(command, cwd=project, env=env, stdout=output,
                                stderr=subprocess.STDOUT, timeout=180)
        elapsed = round((time.perf_counter_ns() - start) / 1e6, 3)
    text = log.read_text()
    tasks = re.findall(r"^> Task (:\S+)(?: (\S+))?$", text, re.M)
    states = re.findall(r"^Configuration cache entry (stored|reused)\.$", text, re.M)
    reports = sorted(inbox.glob("scan-*.json"))
    new = [path for path in reports if path not in before]
    return dict(mode=mode, case=case, repetition=number, command=command, exit=result.returncode,
                elapsedMs=elapsed, tasks=sorted((path, OUTCOMES.get(status, status)) for path, status in tasks),
                configurationCache=states[0] if len(states) == 1 else "multiple" if states else "unobserved",
                reports=[path.name for path in new], reportBytes=sum(path.stat().st_size for path in new),
                totalReports=len(reports), log=log.name)


def verify(sample, project, expected_cache, invocation):
    failure = sample["case"] == "failure"
    render = "executed" if sample["case"] == "first" else "upToDate"
    expected = [(":catalog:render", render), (":checkout:render", render),
                (":verifyShop", "failed" if failure else "executed")]
    if sample["exit"] != int(failure) or sample["tasks"] != expected:
        raise ValueError("Unexpected Gradle result or task outcomes")
    if sample["configurationCache"] != ("unobserved" if expected_cache == "disabled" else expected_cache):
        raise ValueError(f"Expected configuration cache {expected_cache}")
    for module in ("catalog", "checkout"):
        output = project / module / "build/generated/catalog.txt"
        if not output.is_file() or output.read_text() != f"{module} first":
            raise ValueError(f"Unexpected output for {module}")
    included = sample["mode"] == "included"
    if len(sample["reports"]) != int(included) or sample["totalReports"] != (invocation if included else 0):
        raise ValueError("Unexpected number of automatic reports")
    if included:
        path = project / ".gradle/gradlelens/runs" / sample["reports"][0]
        report = json.loads(path.read_text())
        tasks = sorted((task["path"], task["result"]) for task in report["tasks"])
        if (tasks != expected or report["partial"] or path.name != f'scan-{report["id"]}.json'
                or report["outcome"] != ("failed" if failure else "succeeded")):
            raise ValueError("Capture disagrees with the observed build")


def summarize(samples):
    print("Client elapsed time (ms), median by mode and median paired change from off")
    print(f"{'Case':12} {'n':>3} {'off':>9} {'included':>10} {'delta':>9} {'excluded':>10} {'delta':>9}")
    summary = {}
    for case in dict.fromkeys(row["case"] for row in samples):
        times = {mode: [s["elapsedMs"] for s in samples if s["case"] == case and s["mode"] == mode]
                 for mode in MODES}
        medians = {mode: round(statistics.median(values), 3) for mode, values in times.items()}
        changes = {mode: round(statistics.median(a - b for a, b in zip(times[mode], times["off"])), 3)
                   for mode in MODES[1:]}
        n = len(times["off"])
        summary[case] = dict(countPerMode=n, medianMs=medians, medianPairedDeltaMs=changes)
        print(f"{case:12} {n:3} {medians['off']:9.1f} {medians['included']:10.1f} "
              f"{changes['included']:+9.1f} {medians['excluded']:10.1f} {changes['excluded']:+9.1f}")
    return summary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repetitions", type=int, default=9, help="samples per mode for warm and reuse")
    args = parser.parse_args()
    if args.repetitions < 1:
        parser.error("--repetitions must be positive")
    gradle = shutil.which(os.environ.get("GRADLE_BIN") or "gradle")
    if not gradle:
        parser.error("Set GRADLE_BIN to an installed Gradle executable")
    (ROOT / ".build").mkdir(exist_ok=True)
    lab = Path(tempfile.mkdtemp(prefix="lab.benchmark.", dir=ROOT / ".build"))
    print(f"Benchmark evidence: {lab}", flush=True)
    setups = {mode: prepare(lab / mode, mode) for mode in MODES}
    version = subprocess.check_output([gradle, "--offline", "--version"], cwd=lab, text=True,
                                      env=dict(os.environ, GRADLE_USER_HOME=str(lab / "version-home")))
    data = dict(gradleVersionOutput=version.strip(), repetitions=args.repetitions, samples=[],
                helperSHA256=hashlib.sha256(HELPER.read_bytes()).hexdigest())
    evidence = lab / "benchmark.json"
    try:
        for index, (case, number, cache) in enumerate(cases(args.repetitions)):
            # Rotate which mode goes first to spread machine warm-up and load across the pairs.
            offset = index % len(MODES)
            for mode in MODES[offset:] + MODES[:offset]:
                project, env = setups[mode]
                sample = measure(gradle, project, env, mode, case, number)
                data["samples"].append(sample)
                evidence.write_text(json.dumps(data, indent=2) + "\n")
                try:
                    verify(sample, project, cache, index + 1)
                except ValueError as error:
                    raise SystemExit(f"{error}. Inspect {project.parent / sample['log']} and {evidence}")
            print(f"Verified {case} {number} across all three modes", flush=True)
        data["summary"] = summarize(data["samples"])
        evidence.write_text(json.dumps(data, indent=2) + "\n")
    finally:
        for project, env in setups.values():
            subprocess.run([gradle, "--offline", "--stop"], cwd=project, env=env, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
