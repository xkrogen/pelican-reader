"""Bounded recovery for GitHub's disposable iOS simulators."""

import os
import re
import subprocess
import sys

RUNNER_ERRORS = (
    "Failed to initialize for UI testing",
    "The test runner failed to initialize for UI testing",
    "Timed out while loading Accessibility",
    "Failed to boot the Simulator",
)


def report(message):
    print(f"::warning::{message}", flush=True)
    if path := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(path, "a", encoding="utf-8") as summary:
            print(f"- {message}", file=summary)


def run_tests(args):
    command = ["xcodebuild", *args, "-retry-tests-on-failure", "-test-iterations", "2",
               "-test-repetition-relaunch-enabled", "YES"]
    runner_error = started = False
    failures = set()
    with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          text=True, errors="replace") as process:
        for line in process.stdout:
            print(line, end="", flush=True)
            if ("Test Case '" in line and "started." in line) or "◇ Test " in line:
                started = True
            if any(marker in line for marker in RUNNER_ERRORS):
                runner_error = True
            match = re.search(r"Test Case '-\[([\w. ]+)\]' failed", line)
            if match:
                failures.add(match[1])
            elif "recorded an issue" in line:
                swift = re.search(r"Test ([\w.]+)\(", line)
                failures.add(swift[1] if swift else "Swift Testing")
        status = process.wait()
    for name in sorted(failures):
        outcome = "passed on retry" if status == 0 else "observed during failed run"
        report(f"Test failure {outcome} — {name}")
    return status, runner_error and not started and not failures


def main(device, args):
    for attempt in range(2):
        try:
            subprocess.run(["xcrun", "simctl", "bootstatus", device, "-b"], check=True, timeout=180)
        except (subprocess.TimeoutExpired, subprocess.CalledProcessError):
            if attempt:
                raise
        else:
            status, recoverable = run_tests(args)
            if status == 0 or not recoverable or attempt:
                return status
        report("Simulator startup failed. Restarting the simulator once.")
        subprocess.run(["xcrun", "simctl", "shutdown", device], timeout=60, check=False)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], sys.argv[2:]))
