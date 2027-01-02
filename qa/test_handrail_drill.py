"""Local tests for the drill guardrails. No Docker or Kubernetes access."""
import runpy
import subprocess
import unittest
from pathlib import Path
from unittest.mock import patch


class DrillTest(unittest.TestCase):
    def setUp(self):
        self.drill = runpy.run_path(str(Path(__file__).parent / "bin" / "handrail-drill"))
        self.scope = self.drill["start"].__globals__

    def test_rejects_different_compose_project_before_exec(self):
        with patch("subprocess.check_output", return_value='{"com.docker.compose.project":"other"}') as cmd:
            with self.assertRaises(SystemExit):
                self.drill["node"]()
            self.assertEqual(cmd.call_count, 1)
            self.assertEqual(cmd.call_args.args[0][:2], ("docker", "inspect"))

    def test_skips_paused_and_unready_workers(self):
        for state in ((True, True), (False, False)):
            with patch.dict(self.scope, node=lambda: state, master=self.fail):
                with self.assertRaises(SystemExit):
                    self.drill["start"]("worker")

    def test_does_not_reenable_an_unowned_worker(self):
        calls = []

        def no_timer(*args):
            calls.append(args)
            raise subprocess.CalledProcessError(3, args)

        with patch.dict(self.scope, master=no_timer):
            with self.assertRaises(subprocess.CalledProcessError):
                self.drill["restore"]("worker")
        self.assertEqual(len(calls), 1)
        self.assertIn("is-active", calls[0])

    def test_worker_repaired_by_handrail_only_needs_timer_cleanup(self):
        calls = []
        with patch.dict(self.scope, node=lambda: (True, False), master=lambda *args: calls.append(args)):
            self.drill["restore"]("worker")
        self.assertEqual([args[1] for args in calls], ["is-active", "stop"])

    def test_leak_needs_an_empty_namespace_and_its_own_timer(self):
        calls = []

        def busy(*args):
            calls.append(args)
            return "deployment.apps/filebrowser"

        with patch.dict(self.scope, master=busy):
            with self.assertRaises(SystemExit):
                self.drill["start"]("leak")
        self.assertEqual(len(calls), 1)

        def no_timer(*args):
            calls.append(args)
            raise subprocess.CalledProcessError(3, args)

        for name in ("restore", "clean"):
            with patch.dict(self.scope, master=no_timer):
                with self.assertRaises(subprocess.CalledProcessError):
                    self.drill[name]("leak")
        self.assertEqual(len(calls), 3)

    def test_wrong_disk_never_allocates(self):
        with patch("subprocess.check_output", return_value=b"/dev/root ext4"), patch("tempfile.TemporaryFile") as temp:
            with self.assertRaises(SystemExit):
                exec(self.drill["PRESSURE"], {})
            temp.assert_not_called()


if __name__ == "__main__":
    unittest.main()
