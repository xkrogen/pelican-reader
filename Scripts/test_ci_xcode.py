import io
import subprocess
import unittest
from contextlib import redirect_stdout
from unittest.mock import MagicMock, patch

import ci_xcode


def process(output, status):
    child = MagicMock()
    child.__enter__.return_value.stdout = io.StringIO(output)
    child.__enter__.return_value.wait.return_value = status
    return child


class SimulatorRecoveryTests(unittest.TestCase):
    def run_ci(self, *processes, boot=None):
        with patch("ci_xcode.subprocess.Popen", side_effect=processes) as xcode, \
             patch("ci_xcode.subprocess.run", side_effect=boot) as simctl, \
             patch("ci_xcode.report") as report, redirect_stdout(io.StringIO()):
            status = ci_xcode.main("phone", ["test"])
        self.commands = [call.args[0] for call in simctl.call_args_list]
        self.reports = [call.args[0] for call in report.call_args_list]
        self.invocations = xcode.call_args_list
        return status

    def test_one_retry_in_a_new_process_and_visible_failures(self):
        output = "Test Case '-[AppTests.Reader testBody]' failed (5 seconds).\n✘ Test title() recorded an issue\n"
        self.assertEqual(self.run_ci(process(output, 0)), 0)
        self.assertEqual(self.invocations[0].args[0], [
            "xcodebuild", "test", "-retry-tests-on-failure", "-test-iterations", "2",
            "-test-repetition-relaunch-enabled", "YES",
        ])
        self.assertEqual(len(self.reports), 2)
        self.assertIn("testBody", self.reports[0])
        self.assertIn("title", self.reports[1])

    def test_fresh_boot_for_accessibility_initialization(self):
        failure = process("Timed out while loading Accessibility.", 65)
        self.assertEqual(self.run_ci(failure, process("", 0)), 0)
        self.assertEqual([c[2] for c in self.commands], ["bootstatus", "shutdown", "bootstatus"])

    def test_bounded_recovery(self):
        failure = "Failed to initialize for UI testing"
        self.assertEqual(self.run_ci(process(failure, 65), process(failure, 65)), 65)
        self.assertEqual(len(self.invocations), 2)

    def test_boot_timeout(self):
        boot = [subprocess.TimeoutExpired("bootstatus", 180), None, None]
        self.assertEqual(self.run_ci(process("", 0), boot=boot), 0)
        self.assertEqual(len(self.commands), 3)

    def test_build_failure_and_partial_runs_are_never_restarted(self):
        for line in ["Compilation failed", "Test Case '-[App.Reader testTitle]' started.",
                     "◇ Test title() started.", "Test Case '-[App.Reader testTitle]' failed (5 seconds)."]:
            with self.subTest(line=line):
                log = line if line == "Compilation failed" else line + "\nTimed out while loading Accessibility."
                self.assertEqual(self.run_ci(process(log, 65)), 65)
                self.assertEqual(len(self.commands), 1)
