"""Require one specific Swift Testing completion. The aggregate includes skipped tests."""
import pathlib
import re
import sys


def passed(log, name):
    text = re.sub(r"\x1b\[[0-9;]*[A-Za-z]", "", log)
    completed = re.findall(r'^.*?Test "([^"\n]+)" passed after ', text, re.MULTILINE)
    summaries = re.findall(r"Test run with (\d+) tests?\b[^\n]*\bpassed\b", text)
    return completed == [name] and summaries == ["1"] and not re.search(r"\bskipped\b", text)


if __name__ == "__main__":
    if sys.argv[1:] == ["--self-test"]:
        summary = "✔ Test run with 1 test in 1 suite passed after 0.01 seconds."
        ok = '✔ Test "required" passed after 0.01 seconds.\n' + summary
        for log, expected in [
            (ok, True), (ok.replace("required", "unrelated"), False),
            ('➜ Test "required" skipped.\n' + summary, False),
            ("✔ Test run with 0 tests passed after 0.01 seconds.", False),
            (summary, False), (ok + "\n" + ok, False),
        ]:
            if passed(log, "required") != expected:
                sys.exit(f"Unexpected Swift Testing result for {log!r}")
    else:
        path, name = sys.argv[1:]
        if not passed(pathlib.Path(path).read_text(errors="replace"), name):
            sys.exit(f"Required Swift test did not pass exactly once: {name}")
        print(f"Verified Swift test: {name}")
