"""Offline coverage of X11 panel lifetime and failed launches."""

import ctypes
import fcntl
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import types
import unittest
from unittest.mock import patch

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
            host = subprocess.Popen([sys.executable, "-B", str(HELPERS / "panel_host.py"), str(instance), str(os.getpid())],
                                    env={**os.environ, "XDG_RUNTIME_DIR": folder})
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


# Stands in for desktop_window.py. The name of the folder above the instance says what it does.
HELPER = """
import pathlib, signal, sys, time
def note(text):
    with open(pathlib.Path(__file__).with_name("events"), "a") as file:
        file.write(text + chr(10))
def stop(*_):
    note("end " + name)
    sys.exit()
name = "shortcuts" if "--release-shortcut" in sys.argv else "screen"
signal.signal(signal.SIGTERM, stop)
note("start " + name)
if name == "screen" and pathlib.Path(__file__).with_name("ends").exists():
    folder = pathlib.Path(sys.argv[1])
    (folder / "managed-ready").touch()
    (folder / "gpu-ready").touch()
    print("GPU capture active.", file=sys.stderr, flush=True)
    time.sleep(0.3)
    sys.exit()
time.sleep(20)
"""


@unittest.skipUnless(sys.platform == "linux", "needs /proc and signals")
class WorkerTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        shutil.copy(HELPERS / "panel_host.py", self.folder)
        (self.folder / "desktop_window.py").write_text(HELPER)
        # Without systemd-run in the PATH, the helpers start directly.
        self.environment = {**os.environ, "PATH": "", "XDG_RUNTIME_DIR": folder.name, "XDG_DATA_HOME": folder.name}

    def start(self, name):
        instance = self.folder / name
        instance.mkdir()
        host = subprocess.Popen([sys.executable, "-B", str(self.folder / "panel_host.py"), str(instance), str(os.getpid())],
                                env=self.environment)
        self.addCleanup(lambda: host.poll() is None and (host.terminate(), host.wait(10)))
        (instance / "1.tmp").write_text(json.dumps({"action": "launch", "index": 7, "app_id": panel_host.SCREEN_ID, "managed": True}))
        (instance / "1.tmp").rename(instance / "1.request")
        return host, instance

    def wait_for(self, check):
        deadline = time.monotonic() + 8
        while time.monotonic() < deadline:
            try:
                if check():
                    return
            except (OSError, ValueError):
                pass
            time.sleep(0.02)
        self.fail("timed out")

    def events(self):
        return (self.folder / "events").read_text().split("\n")[:-1]

    def status(self, instance):
        return json.loads((instance / "status.json").read_text())

    def test_removing_all_screens_counts_one_that_was_still_opening_as_failed(self):
        _, instance = self.start("instance")
        self.wait_for(lambda: self.status(instance)["panels"] == [7])
        (instance / "release-request").touch()
        self.wait_for(lambda: self.status(instance)["panels"] == [])
        self.assertEqual(self.status(instance)["failed"], [7])

    def test_a_normal_end_is_not_explained_with_the_log(self):
        (self.folder / "ends").touch()
        _, instance = self.start("instance")
        self.wait_for(lambda: self.status(instance)["failed"] == [7])
        self.assertEqual(self.status(instance)["message"], "Desktop window sharing ended.")

    def test_the_next_worker_starts_after_the_last_one_has_cleaned_up(self):
        first, _ = self.start("first")
        self.wait_for(lambda: len(self.events()) == 2)
        _, second = self.start("second")
        time.sleep(0.3)
        self.assertFalse((second / "status.json").exists())
        first.terminate()
        self.wait_for(lambda: len(self.events()) == 6)
        # The shortcuts of the first one end before its screen, and both before anything of the second one starts.
        self.assertEqual(self.events()[2:4], ["end shortcuts", "end screen"])

    def test_a_worker_that_never_ends_is_not_waited_for_for_long(self):
        with patch.dict(os.environ, self.environment), patch.object(panel_host, "CLEANUP_SECONDS", 0.2):
            with panel_host.wait_for_last_worker(lambda: True) as lock:
                started = time.monotonic()
                panel_host.wait_for_last_worker(lambda: True).close()
                self.assertGreater(time.monotonic() - started, 0.15)
                # A worker that has to stop does not wait at all.
                started = time.monotonic()
                panel_host.wait_for_last_worker(lambda: False).close()
                self.assertLess(time.monotonic() - started, 0.1)
                fcntl.flock(lock, fcntl.LOCK_UN)


@unittest.skipIf(panel_host.missing_dependencies(), "needs Xvfb, openbox and libXtst")
class LostServerTests(unittest.TestCase):
    def test_other_screens_outlive_a_server_that_was_killed(self):
        if not hasattr(ctypes.CDLL(panel_host.X11_LIBRARY), "XSetIOErrorExitHandler"):
            self.skipTest("needs libX11 1.7")
        script = """
import pathlib, sys
import panel_host
x11 = panel_host.X11()
lost, other = (panel_host.Panel(x11, pathlib.Path(sys.argv[1]) / name, (960, 540)) for name in ("lost", "other"))
lost.server.kill()
lost.server.wait()
lost.frame()
lost.pointer_event((1, 1), 1, True)
lost.keyboard("a")
lost.close()
other.pacer.due = 0
other.frame()
print("frames", other.sequence)
other.close()
"""
        with tempfile.TemporaryDirectory() as folder:
            result = subprocess.run([sys.executable, "-B", "-c", script, folder], cwd=HELPERS, capture_output=True, text=True, timeout=30)
        self.assertEqual((result.stdout, result.returncode), ("frames 1\n", 0), result.stderr)

    def test_an_older_libx11_still_works(self):
        load = ctypes.CDLL

        class Older:
            def __init__(self, name):
                self.library = load(name)

            def __getattr__(self, name):
                if name == "XSetIOErrorExitHandler":
                    raise AttributeError(name)
                return getattr(self.library, name)

        with patch.object(panel_host.C, "CDLL", Older):
            self.assertIsNone(panel_host.X11().keep_running)


if __name__ == "__main__":
    unittest.main()
