"""Offline coverage of X11 panel lifetime and failed launches."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import types
import unittest

HELPERS = Path(__file__).resolve().parent.parent / "linux_bridge"
sys.path.insert(0, str(HELPERS))

import panel_host


def panel(server_status):
    result = panel_host.Panel.__new__(panel_host.Panel)
    result.closed_with_xlib = []
    result.connection_fd, writer = os.pipe()
    os.close(writer)
    result.x11 = types.SimpleNamespace(close=result.closed_with_xlib.append,
                                       socket=lambda _connection: result.connection_fd)
    result.connection = 1
    result.wm = result.snap_workspace = None
    result.apps = []
    result.server = types.SimpleNamespace(poll=lambda: server_status, terminate=lambda: None,
                                          wait=lambda timeout=None: server_status)
    return result


class CloseTests(unittest.TestCase):
    def test_xlib_is_not_used_after_the_server_stopped(self):
        stopped = panel(1)
        stopped.close()
        self.assertEqual(stopped.closed_with_xlib, [])
        with self.assertRaises(OSError):
            os.fstat(stopped.connection_fd)

    def test_running_server_is_closed_normally(self):
        running = panel(None)
        running.close()
        self.assertEqual(running.closed_with_xlib, [1])
        os.close(running.connection_fd)


@unittest.skipUnless(sys.platform == "linux", "needs process groups")
class ProcessTests(unittest.TestCase):
    def wait_for_exit(self, command):
        child = subprocess.Popen(["sh", "-c", command], start_new_session=True)
        child.wait(5)
        return child

    def test_launcher_may_exit_before_its_app(self):
        child = self.wait_for_exit("sleep 5 >/dev/null 2>&1 &")
        self.assertFalse(panel_host.has_ended(child))
        os.killpg(child.pid, 15)

    def test_finished_and_failed_apps_have_ended(self):
        self.assertTrue(panel_host.has_ended(self.wait_for_exit("exit 0")))
        self.assertTrue(panel_host.has_ended(self.wait_for_exit("exit 3")))

    def test_a_screen_keeps_its_other_apps(self):
        with tempfile.TemporaryDirectory() as folder:
            (Path(folder) / "app-1.log").write_text("no display")
            open_app = subprocess.Popen(["sleep", "5"], start_new_session=True)
            apps = [(panel_host.DesktopApp(name, []), process, f"app-{index}.log") for index, (name, process) in enumerate(
                (("Kate", open_app), ("Broken", self.wait_for_exit("exit 3")), ("Closed", self.wait_for_exit("exit 0"))))]
            screen = types.SimpleNamespace(apps=list(apps), directory=Path(folder))
            message = panel_host.remove_ended_apps(screen)
            self.assertEqual(message["message"], "Broken closed. no display")
            self.assertEqual(screen.apps, apps[:1])
            os.killpg(open_app.pid, 15)
            open_app.wait(5)

    def test_failed_launch_is_reported(self):
        with tempfile.TemporaryDirectory() as folder:
            instance = Path(folder) / "instance"
            instance.mkdir()
            host = subprocess.Popen([sys.executable, "-B", str(HELPERS / "panel_host.py"), str(instance), str(os.getpid())])
            try:
                request = instance / "1.tmp"
                request.write_text(json.dumps({"action": "launch", "index": 4, "app_id": "missing"}))
                request.rename(instance / "1.request")
                deadline = time.monotonic() + 5
                failed = []
                while not failed and time.monotonic() < deadline:
                    time.sleep(0.05)
                    if (instance / "status.json").exists():
                        failed = json.loads((instance / "status.json").read_text())["failed"]
                self.assertEqual(failed, [4])
            finally:
                host.terminate()
                host.wait(5)


if __name__ == "__main__":
    unittest.main()
