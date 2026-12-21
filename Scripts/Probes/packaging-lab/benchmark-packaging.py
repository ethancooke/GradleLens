"""Compare collector packaging (kts init script vs minimal bootstrap + local JAR) offline."""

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


LAB_DIR = Path(__file__).resolve().parent
ROOT = LAB_DIR.parents[2]
KTS_HELPER = LAB_DIR / "gradlelens-legacy.init.gradle.kts"
GROOVY_BOOTSTRAP = LAB_DIR / "gradlelens-bootstrap.init.gradle"
KTS_BOOTSTRAP = LAB_DIR / "gradlelens-bootstrap.init.gradle.kts"
BUILD_SCRIPT = LAB_DIR / "build-collector.sh"

FLAGS = [
    "--offline",
    "--console=plain",
    "--warning-mode",
    "fail",
    "--parallel",
    "--max-workers=3",
    "--build-cache",
]
OUTCOMES = {
    "": "executed",
    "UP-TO-DATE": "upToDate",
    "FAILED": "failed",
    "FROM-CACHE": "fromCache",
    "SKIPPED": "skipped",
    "NO-SOURCE": "noSource",
}
EXPECTED_TOP_LEVEL_KEYS = {
    "projectProperties",
    "scripts",
    "schemaVersion",
    "collectorVersion",
    "id",
    "observedMs",
    "outcome",
    "failure",
    "partial",
    "scriptFailed",
    "requests",
    "exclusions",
    "directory",
    "gradle",
    "jdk",
    "flags",
    "branch",
    "commit",
    "tasks",
}
EXPECTED_TASK_KEYS = {
    "path",
    "result",
    "startMs",
    "endMs",
    "incremental",
    "reasons",
    "changedInputs",
}


def sha256_file(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def copy_buildlab(project):
    for module in ("checkout", "catalog"):
        (project / module).mkdir(parents=True, exist_ok=True)
    for script in (ROOT / "Examples/BuildLab").glob("*.gradle"):
        shutil.copyfile(script, project / script.name)


def build_jar(gradle, target_jar):
    env = dict(os.environ, GRADLE_BIN=gradle)
    start = time.perf_counter_ns()
    subprocess.run(["bash", str(BUILD_SCRIPT), str(target_jar)], env=env, check=True, stdout=subprocess.PIPE)
    elapsed_ms = round((time.perf_counter_ns() - start) / 1e6, 3)
    return elapsed_ms


def mode_spec(include_kts_bootstrap):
    specs = [
        ("off", "none", False),
        ("kts-included", "kts", True),
        ("kts-excluded", "kts", False),
        ("jar-bootstrap-included", "jar-groovy", True),
        ("jar-bootstrap-excluded", "jar-groovy", False),
    ]
    if include_kts_bootstrap:
        specs.extend([
            ("kts-bootstrap-included", "jar-kts", True),
            ("kts-bootstrap-excluded", "jar-kts", False),
        ])
    return specs


def prepare(folder, variant, included, jar_path):
    project = folder / "BuildLab"
    home = folder / "home"
    home.mkdir(parents=True)
    copy_buildlab(project)

    if variant != "none":
        (home / "init.d").mkdir()
        (home / "gradlelens").mkdir()
        if variant == "kts":
            shutil.copyfile(KTS_HELPER, home / "init.d/gradlelens.init.gradle.kts")
        elif variant == "jar-groovy":
            shutil.copyfile(GROOVY_BOOTSTRAP, home / "init.d/gradlelens.init.gradle")
            shutil.copyfile(jar_path, home / "gradlelens/gradlelens-collector.jar")
        elif variant == "jar-kts":
            shutil.copyfile(KTS_BOOTSTRAP, home / "init.d/gradlelens.init.gradle.kts")
            shutil.copyfile(jar_path, home / "gradlelens/gradlelens-collector.jar")
        scope = str(project) + "\n" if included else ""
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


def measure(gradle, project, env, fresh_home_index, mode, variant, included, case, number):
    flag = "--no-configuration-cache" if case in ("first", "warm") else "--configuration-cache"
    command = [gradle, *FLAGS, flag, "verifyShop"]
    if case == "failure":
        command.append("-PrejectOrder")
    inbox = project / ".gradle/gradlelens/runs"
    before = set(inbox.glob("scan-*.json"))
    log = project.parent / f"{case}-{number}.log"
    with log.open("wb") as output:
        start = time.perf_counter_ns()
        result = subprocess.run(
            command,
            cwd=project,
            env=env,
            stdout=output,
            stderr=subprocess.STDOUT,
            timeout=180,
        )
        elapsed = round((time.perf_counter_ns() - start) / 1e6, 3)
    text = log.read_text(errors="replace")
    tasks = re.findall(r"^> Task (:\S+)(?: (\S+))?$", text, re.M)
    states = re.findall(r"^Configuration cache entry (stored|reused)\.$", text, re.M)
    reports = sorted(inbox.glob("scan-*.json"))
    new = [path for path in reports if path not in before]
    return dict(
        freshHome=fresh_home_index,
        mode=mode,
        variant=variant,
        included=included,
        case=case,
        repetition=number,
        command=command,
        exit=result.returncode,
        elapsedMs=elapsed,
        tasks=sorted((path, OUTCOMES.get(status, status)) for path, status in tasks),
        configurationCache=states[0] if len(states) == 1 else "multiple" if states else "unobserved",
        reports=[path.name for path in new],
        reportBytes=sum(path.stat().st_size for path in new),
        totalReports=len(reports),
        log=str(log.relative_to(log.parents[2])),
    )


def verify_report_structure(report, path, expected_tasks, failure, expected_cc):
    keys = set(report.keys())
    if keys != EXPECTED_TOP_LEVEL_KEYS:
        raise ValueError(f"Top-level key mismatch: {sorted(keys ^ EXPECTED_TOP_LEVEL_KEYS)}")
    if report["schemaVersion"] != 2 or report["collectorVersion"] != "0.2.0":
        raise ValueError("Unexpected schemaVersion or collectorVersion")
    if path.name != f"scan-{report['id']}.json":
        raise ValueError("Report filename does not match embedded UUID")
    if report["partial"] is not False:
        raise ValueError("Report marked partial")
    expected_outcome = "failed" if failure else "succeeded"
    if report["outcome"] != expected_outcome:
        raise ValueError(f"Expected outcome {expected_outcome}, got {report['outcome']}")
    if failure and (report["failure"] is None or report["scriptFailed"] is not False):
        raise ValueError(f"Unexpected failure metadata: {report['failure']}, scriptFailed={report['scriptFailed']}")
    if not failure and (report["failure"] is not None or report["scriptFailed"] is not False):
        raise ValueError(f"Unexpected failure metadata on success: {report['failure']}, scriptFailed={report['scriptFailed']}")
    if expected_cc != "disabled" and "configuration cache" not in report["flags"]:
        raise ValueError(f"Expected configuration cache flag in report flags: {report['flags']}")
    tasks = []
    for task in report["tasks"]:
        if set(task.keys()) != EXPECTED_TASK_KEYS:
            raise ValueError(f"Task key mismatch: {sorted(set(task.keys()) ^ EXPECTED_TASK_KEYS)}")
        if task["startMs"] > task["endMs"] or task["endMs"] > report["observedMs"]:
            raise ValueError(f"Invalid timestamps for task {task['path']}")
        tasks.append((task["path"], task["result"]))
    if sorted(tasks) != expected_tasks:
        raise ValueError(f"Captured tasks {sorted(tasks)} != expected {expected_tasks}")


def verify(sample, project, expected_cache, invocation):
    failure = sample["case"] == "failure"
    render = "executed" if sample["case"] == "first" else "upToDate"
    expected = [
        (":catalog:render", render),
        (":checkout:render", render),
        (":verifyShop", "failed" if failure else "executed"),
    ]
    if sample["exit"] != int(failure) or sample["tasks"] != expected:
        raise ValueError(f"Unexpected Gradle result/tasks for {sample['mode']} {sample['case']}: exit={sample['exit']} tasks={sample['tasks']}")
    expected_cc_msg = "unobserved" if expected_cache == "disabled" else expected_cache
    if sample["configurationCache"] != expected_cc_msg:
        raise ValueError(f"Expected configuration cache {expected_cc_msg}, got {sample['configurationCache']} ({sample['mode']} {sample['case']})")
    for module in ("catalog", "checkout"):
        output = project / module / "build/generated/catalog.txt"
        if not output.is_file() or output.read_text() != f"{module} first":
            raise ValueError(f"Unexpected output for {module}")
    included = sample["included"]
    if len(sample["reports"]) != int(included) or sample["totalReports"] != (invocation if included else 0):
        raise ValueError(f"Unexpected report count for {sample['mode']} {sample['case']}: new={sample['reports']} total={sample['totalReports']}")
    if included:
        path = project / ".gradle/gradlelens/runs" / sample["reports"][0]
        report = json.loads(path.read_text())
        verify_report_structure(report, path, expected, failure, expected_cache)
        return report
    return None


def compare_reports(kts_report, jar_report, label):
    fields = [
        "schemaVersion",
        "collectorVersion",
        "outcome",
        "failure",
        "scriptFailed",
        "partial",
        "requests",
        "exclusions",
        "directory",
        "gradle",
        "jdk",
        "flags",
        "branch",
        "commit",
        "projectProperties",
        "scripts",
    ]
    diffs = []
    for field in fields:
        if kts_report.get(field) != jar_report.get(field):
            diffs.append(f"{field}: kts={kts_report.get(field)!r} jar={jar_report.get(field)!r}")
    kts_tasks = sorted(
        (
            t["path"],
            t["result"],
            t["incremental"],
            t["reasons"],
            t["changedInputs"],
        )
        for t in kts_report["tasks"]
    )
    jar_tasks = sorted(
        (
            t["path"],
            t["result"],
            t["incremental"],
            t["reasons"],
            t["changedInputs"],
        )
        for t in jar_report["tasks"]
    )
    if kts_tasks != jar_tasks:
        diffs.append(f"tasks: kts={kts_tasks!r} jar={jar_tasks!r}")
    if diffs:
        raise ValueError(f"Report parity mismatch ({label}): " + "; ".join(diffs))


def run_trace_and_git_parity_check(gradle, lab, jar_path, variants):
    """Verify full parity for git HEAD/branch/commit, session trace, scripts, changedInputs, and toggle-off on CC reuse."""
    parity_root = lab / "parity"
    reports = {}
    session_id = "11111111-2222-3333-4444-555555555555"
    fake_commit = "a" * 40
    results = {}

    for variant in variants:
        folder = parity_root / variant
        project, env = prepare(folder, variant, True, jar_path)
        git_dir = project / ".git/refs/heads"
        git_dir.mkdir(parents=True)
        (project / ".git/HEAD").write_text("ref: refs/heads/main\n")
        (git_dir / "main").write_text(fake_commit + "\n")

        session_dir = project / ".gradle/gradlelens/runs" / f".session-{session_id}"
        session_dir.mkdir(parents=True)
        (session_dir / "explain").write_text("edition\nsecretToken\nserialized\n")
        env_trace = dict(env, GRADLELENS_SESSION=session_id)

        try:
            cmd = [gradle, *FLAGS, "--configuration-cache", "verifyShop", "-Pedition=parity"]
            out = subprocess.run(cmd, cwd=project, env=env_trace, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=180)
            if out.returncode != 0:
                raise ValueError(f"Parity trace build failed for {variant}:\n{out.stdout}")
            events_path = session_dir / "events.json"
            if not events_path.is_file():
                raise ValueError(f"Missing session events.json for {variant}")
            report = json.loads(events_path.read_text())
            if set(report.keys()) != (EXPECTED_TOP_LEVEL_KEYS | {"session"}):
                raise ValueError(f"Parity trace key mismatch for {variant}: {sorted(report.keys())}")
            if report.get("session") != session_id:
                raise ValueError(f"Session ID mismatch for {variant}: {report.get('session')}")
            if report["branch"] != "main" or report["commit"] != fake_commit:
                raise ValueError(f"Git metadata mismatch for {variant}: {report['branch']} / {report['commit']}")
            if report["projectProperties"] != ["edition", "serialized"]:
                raise ValueError(f"Trace property filtering mismatch for {variant}: {report['projectProperties']}")
            if not report["scripts"] or len(report["scripts"]) < 2:
                raise ValueError(f"Missing traced scripts for {variant}")
            reports[variant] = report

            # Now test changedInputs with a second invocation changing -Pedition=second (no session, automatic capture)
            cmd2 = [gradle, *FLAGS, "--configuration-cache", "verifyShop", "-Pedition=second"]
            out2 = subprocess.run(cmd2, cwd=project, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=180)
            if out2.returncode != 0:
                raise ValueError(f"Parity changedInputs build failed for {variant}:\n{out2.stdout}")
            auto_reports = sorted((project / ".gradle/gradlelens/runs").glob("scan-*.json"))
            if len(auto_reports) != 1:
                raise ValueError(f"Expected 1 automatic report for {variant}, got {len(auto_reports)}")
            changed_report = json.loads(auto_reports[0].read_text())
            reports[f"{variant}-changed"] = changed_report
            render_inputs = [t["changedInputs"] for t in changed_report["tasks"] if t["path"].endswith(":render")]
            if any(inputs != ["edition"] for inputs in render_inputs):
                raise ValueError(f"Unexpected changedInputs for {variant}: {render_inputs}")

            # Toggle project exclusion off and verify a CC-reused build emits ZERO new reports.
            scope_file = folder / "home/gradlelens/projects-v1.txt"
            scope_file.write_text("# GradleLens included projects v1\n")
            cmd3 = [gradle, *FLAGS, "--configuration-cache", "verifyShop", "-Pedition=second"]
            out3 = subprocess.run(cmd3, cwd=project, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=180)
            if out3.returncode != 0 or "Configuration cache entry reused." not in out3.stdout:
                raise ValueError(f"Expected CC reuse on toggle-off check for {variant}:\n{out3.stdout}")
            after_reports = sorted((project / ".gradle/gradlelens/runs").glob("scan-*.json"))
            if len(after_reports) != 1:
                raise ValueError(f"Toggle-off on CC reuse produced unexpected report for {variant}: {len(after_reports)}")

            results[variant] = dict(
                traceBytes=events_path.stat().st_size,
                changedBytes=auto_reports[0].stat().st_size,
                tracedScripts=[s["file"] for s in report["scripts"]],
                toggleOffOnReuseVerified=True,
            )
        finally:
            subprocess.run([gradle, "--offline", "--stop"], cwd=project, env=env, stdout=subprocess.DEVNULL)

    for variant in variants:
        if variant != "kts":
            compare_reports(reports["kts"], reports[variant], f"trace+git kts vs {variant}")
            compare_reports(reports["kts-changed"], reports[f"{variant}-changed"], f"changedInputs kts vs {variant}")

    return results


def summarize(samples, specs, include_kts_bootstrap):
    modes = [name for name, _, _ in specs]
    print("\n### Packaging Benchmark Summary (ms, median across samples; paired deltas per fresh home & repetition)\n")
    headers = ["Case", "n", "off", "kts-inc", "Δkts-inc", "kts-exc", "Δkts-exc", "jar-inc", "Δjar-inc", "Δjar-kts-inc", "jar-exc", "Δjar-exc", "Δjar-kts-exc"]
    if include_kts_bootstrap:
        headers.extend(["ktsb-inc", "Δktsb-inc", "ktsb-exc", "Δktsb-exc"])
    print("| " + " | ".join(headers) + " |")
    print("| " + " | ".join(["---"] + ["---:"] * (len(headers) - 1)) + " |")

    summary = {}
    for case in dict.fromkeys(row["case"] for row in samples):
        by_mode = {}
        for mode in modes:
            by_mode[mode] = {
                (s["freshHome"], s["repetition"]): s["elapsedMs"]
                for s in samples
                if s["case"] == case and s["mode"] == mode
            }
        keys = sorted(by_mode["off"].keys())
        n = len(keys)
        medians = {mode: round(statistics.median(by_mode[mode][k] for k in keys), 3) for mode in modes}
        deltas_vs_off = {
            mode: round(statistics.median(by_mode[mode][k] - by_mode["off"][k] for k in keys), 3)
            for mode in modes
            if mode != "off"
        }
        jar_vs_kts = {
            "included": round(statistics.median(by_mode["jar-bootstrap-included"][k] - by_mode["kts-included"][k] for k in keys), 3),
            "excluded": round(statistics.median(by_mode["jar-bootstrap-excluded"][k] - by_mode["kts-excluded"][k] for k in keys), 3),
        }
        summary[case] = dict(
            countPerMode=n,
            medianMs=medians,
            medianPairedDeltaVsOffMs=deltas_vs_off,
            medianPairedDeltaJarVsKtsMs=jar_vs_kts,
        )
        row = [
            case,
            str(n),
            f"{medians['off']:.1f}",
            f"{medians['kts-included']:.1f}",
            f"{deltas_vs_off['kts-included']:+.1f}",
            f"{medians['kts-excluded']:.1f}",
            f"{deltas_vs_off['kts-excluded']:+.1f}",
            f"{medians['jar-bootstrap-included']:.1f}",
            f"{deltas_vs_off['jar-bootstrap-included']:+.1f}",
            f"{jar_vs_kts['included']:+.1f}",
            f"{medians['jar-bootstrap-excluded']:.1f}",
            f"{deltas_vs_off['jar-bootstrap-excluded']:+.1f}",
            f"{jar_vs_kts['excluded']:+.1f}",
        ]
        if include_kts_bootstrap:
            row.extend([
                f"{medians['kts-bootstrap-included']:.1f}",
                f"{deltas_vs_off['kts-bootstrap-included']:+.1f}",
                f"{medians['kts-bootstrap-excluded']:.1f}",
                f"{deltas_vs_off['kts-bootstrap-excluded']:+.1f}",
            ])
        print("| " + " | ".join(row) + " |")
    return summary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fresh-homes", type=int, default=3, help="number of independent fresh Gradle home rounds")
    parser.add_argument("--repetitions", type=int, default=5, help="samples per fresh home for warm and reuse")
    parser.add_argument("--quick", action="store_true", help="run 1 fresh home and 1 repetition for parity smoke check")
    parser.add_argument("--include-kts-bootstrap", action="store_true", help="also benchmark minimal Kotlin DSL bootstrap loading the JAR")
    parser.add_argument("--jar", type=Path, default=None, help="use prebuilt collector JAR instead of building offline")
    args = parser.parse_args()

    if args.quick:
        args.fresh_homes = 1
        args.repetitions = 1
    if args.fresh_homes < 1 or args.repetitions < 1:
        parser.error("--fresh-homes and --repetitions must be positive")

    gradle = shutil.which(os.environ.get("GRADLE_BIN") or "gradle")
    if not gradle:
        parser.error("Set GRADLE_BIN to an installed Gradle executable")

    (ROOT / ".build").mkdir(exist_ok=True)
    lab = Path(tempfile.mkdtemp(prefix="lab.packaging.", dir=ROOT / ".build"))
    print(f"Packaging lab evidence: {lab}", flush=True)

    jar_path = args.jar.resolve() if args.jar else (lab / "gradlelens-collector.jar")
    jar_build_ms = None
    if not args.jar:
        jar_build_ms = build_jar(gradle, jar_path)
        print(f"Built collector JAR offline in {jar_build_ms:.1f} ms ({jar_path.stat().st_size} bytes)", flush=True)

    specs = mode_spec(args.include_kts_bootstrap)
    variants = ["kts", "jar-groovy"] + (["jar-kts"] if args.include_kts_bootstrap else [])
    version = subprocess.check_output(
        [gradle, "--offline", "--version"],
        cwd=lab,
        text=True,
        env=dict(os.environ, GRADLE_USER_HOME=str(lab / "version-home")),
    )

    artifacts = dict(
        ktsHelperBytes=KTS_HELPER.stat().st_size,
        ktsHelperSHA256=sha256_file(KTS_HELPER),
        groovyBootstrapBytes=GROOVY_BOOTSTRAP.stat().st_size,
        groovyBootstrapSHA256=sha256_file(GROOVY_BOOTSTRAP),
        collectorJarBytes=jar_path.stat().st_size,
        collectorJarSHA256=sha256_file(jar_path),
        collectorJarBuildMs=jar_build_ms,
    )
    if args.include_kts_bootstrap:
        artifacts["ktsBootstrapBytes"] = KTS_BOOTSTRAP.stat().st_size
        artifacts["ktsBootstrapSHA256"] = sha256_file(KTS_BOOTSTRAP)

    data = dict(
        gradleVersionOutput=version.strip(),
        freshHomes=args.fresh_homes,
        repetitions=args.repetitions,
        includeKtsBootstrap=args.include_kts_bootstrap,
        artifacts=artifacts,
        traceGitParity=None,
        samples=[],
        summary=None,
    )
    evidence = lab / "benchmark.json"

    parity = run_trace_and_git_parity_check(gradle, lab, jar_path, variants)
    data["traceGitParity"] = parity
    evidence.write_text(json.dumps(data, indent=2) + "\n")
    print("Verified trace, git HEAD/commit, changedInputs, and toggle-off CC reuse parity", flush=True)

    for home_idx in range(1, args.fresh_homes + 1):
        round_dir = lab / f"home-{home_idx}"
        setups = {
            name: (prepare(round_dir / name, variant, included, jar_path), variant, included)
            for name, variant, included in specs
        }
        try:
            for index, (case, number, cache) in enumerate(cases(args.repetitions)):
                offset = (home_idx - 1 + index) % len(specs)
                rotated = specs[offset:] + specs[:offset]
                reports_this_case = {}
                for mode, variant, included in rotated:
                    (project, env), _, _ = setups[mode]
                    sample = measure(gradle, project, env, home_idx, mode, variant, included, case, number)
                    data["samples"].append(sample)
                    evidence.write_text(json.dumps(data, indent=2) + "\n")
                    try:
                        report = verify(sample, project, cache, index + 1)
                    except ValueError as error:
                        raise SystemExit(f"{error}. Inspect {lab / sample['log']} and {evidence}")
                    if report is not None:
                        reports_this_case[mode] = report
                kts_ref = reports_this_case["kts-included"]
                for mode, report in reports_this_case.items():
                    if mode != "kts-included":
                        compare_reports(kts_ref, report, f"home {home_idx} {case} {number} {mode}")
                print(f"Verified home {home_idx}/{args.fresh_homes} {case} {number} across {len(specs)} modes", flush=True)
        finally:
            for (project, env), _, _ in setups.values():
                subprocess.run([gradle, "--offline", "--stop"], cwd=project, env=env, stdout=subprocess.DEVNULL)

    data["summary"] = summarize(data["samples"], specs, args.include_kts_bootstrap)
    evidence.write_text(json.dumps(data, indent=2) + "\n")
    print(f"\nSaved JSON evidence: {evidence}", flush=True)


if __name__ == "__main__":
    main()
