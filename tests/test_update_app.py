"""Replacing an installed copy, with small stand-ins for the app."""

import base64
import hashlib
import io
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tarfile
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "linux_bridge"))
import update_app  # noqa: E402

NEW = b"#!/bin/sh\necho new smoke test: passed\n"


class UpdateTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.opt = self.root / "opt"
        self.opt.mkdir()

    def install(self, name):
        folder = self.opt / name
        folder.mkdir(mode=0o700)
        for file in (update_app.APP, "rayliminal_gpu.so", "rayliminal.png"):
            (folder / file).write_text("old")
        return folder / update_app.APP

    def package(self, files=None, kind=tarfile.REGTYPE):
        path = self.root / "package.tar.gz"
        with tarfile.open(path, "w:gz") as archive:
            folder = tarfile.TarInfo("./")
            folder.type = tarfile.DIRTYPE
            archive.addfile(folder)
            for name, data in (files or {update_app.APP: NEW, "rayliminal_gpu.so": b"new"}).items():
                member = tarfile.TarInfo("./" + name)
                member.size, member.mode, member.type = len(data), 0o755, kind
                member.linkname = "/etc/passwd"
                archive.addfile(member, io.BytesIO(data))
        return path, hashlib.sha256(path.read_bytes()).hexdigest()

    def update(self, app, current="1.0"):
        update_app.prepare(app, current, "1.1", *self.package())
        return update_app.switch(app, current, "1.1")

    def job(self, app, action, **values):
        values = {"action": action, "app": str(app), "current": "1.0", "version": "1.1", **values}
        return [sys.executable, update_app.__file__, base64.b64encode(json.dumps(values).encode()).decode()]

    def switch_until(self, app, step, action):
        """Runs the switch in another process and calls the action just before the given change to a file."""
        changes = ("os.rename", "os.remove", "os.rmdir", "os.symlink", "os.chmod", "os.utime")
        child = os.fork()
        if child == 0:
            count = 0

            def hook(event, _arguments):
                nonlocal count
                if event in changes:
                    count += 1
                    if count == step:
                        action()
            sys.addaudithook(hook)
            try:
                update_app.switch(app, "1.0", "1.1")
            except OSError:
                os._exit(2)
            os._exit(0 if count < step else 1)
        return os.waitpid(child, 0)[1]

    def listing(self):
        return sorted(path.name for path in self.opt.iterdir())

    def test_versioned_folder_is_replaced_and_its_links_follow(self):
        app = self.install("RayLiminal-1.0")
        (self.opt / "RayLiminal").symlink_to("RayLiminal-1.0")
        (self.opt / "absolute").symlink_to(self.opt / "RayLiminal-1.0")
        (self.opt / "other").symlink_to(self.root)
        new = self.update(app)
        self.assertEqual(new, self.opt / "RayLiminal-1.1" / update_app.APP)
        self.assertEqual(new.read_bytes(), NEW)
        self.assertEqual(new.parent.stat().st_mode & 0o777, 0o700)
        self.assertEqual(os.readlink(self.opt / "RayLiminal"), "RayLiminal-1.1")
        self.assertEqual(os.readlink(self.opt / "absolute"), str(self.opt / "RayLiminal-1.1"))
        self.assertEqual(os.readlink(self.opt / "other"), str(self.root))
        self.assertEqual(self.listing(), ["RayLiminal", "RayLiminal-1.1", "absolute", "other"])

    def test_other_folder_keeps_its_name(self):
        app = self.install("RayLiminal")
        (app.parent / "mine.txt").write_text("keep")
        self.assertEqual(self.update(app), app)
        self.assertEqual(app.read_bytes(), NEW)
        self.assertEqual(sorted(path.name for path in app.parent.iterdir()), [update_app.APP, "mine.txt", "rayliminal_gpu.so"])
        self.assertEqual(self.listing(), ["RayLiminal"])

    def test_other_folder_is_all_it_needs(self):
        # The folder can be a mount of its own, or the only one that belongs to the user.
        app = self.install("RayLiminal")
        self.assertEqual(update_app.staging_folder(app, "1.0", "1.1").parent, app.parent)
        self.opt.chmod(0o500)
        self.addCleanup(self.opt.chmod, 0o700)
        self.assertEqual(self.update(app).read_bytes(), NEW)
        self.assertEqual(sorted(path.name for path in app.parent.iterdir()), [update_app.APP, "rayliminal_gpu.so"])

    def test_failed_replacement_puts_every_file_back(self):
        app = self.install("RayLiminal")
        (app.parent / "zz").mkdir()
        update_app.prepare(app, "1.0", "1.1", *self.package({name: NEW for name in (update_app.APP, "added", "rayliminal_gpu.so", "zz")}))
        with self.assertRaises(OSError):
            update_app.switch(app, "1.0", "1.1")
        self.assertEqual(sorted(path.name for path in app.parent.iterdir()),
                         [".rayliminal-update", update_app.APP, "rayliminal.png", "rayliminal_gpu.so", "zz"])
        for name in (update_app.APP, "rayliminal_gpu.so", "rayliminal.png"):
            self.assertEqual((app.parent / name).read_text(), "old")

    def test_an_update_stopped_at_any_step_can_be_repeated(self):
        for name in ("RayLiminal-1.0", "RayLiminal"):
            for step in range(1, 40):
                with self.subTest(name=name, step=step), tempfile.TemporaryDirectory() as folder:
                    self.opt = Path(folder).resolve()
                    app = self.install(name)
                    links = [self.opt / "a", self.opt / "b"]
                    for link in links:
                        link.symlink_to(name)
                    update_app.prepare(app, "1.0", "1.1", *self.package())
                    status = self.switch_until(app, step, lambda: os.kill(os.getpid(), signal.SIGKILL))
                    for link in links:
                        self.assertIn((link / update_app.APP).read_bytes(), (b"old", NEW))
                    if status == 0:
                        break
                    self.assertEqual(status, signal.SIGKILL)
                    if app.exists() and app.read_bytes() == b"old":
                        new = self.update(app)
                        self.assertEqual(new.read_bytes(), NEW)
                        self.assertFalse([path.name for path in new.parent.iterdir() if path.name.startswith(".")])
                        for link in links:
                            self.assertTrue(link.samefile(new.parent))
            self.assertGreater(step, 5)
            self.assertEqual(status, 0)

    def test_a_failed_switch_leaves_the_old_version_and_its_links(self):
        for step in range(1, 8):
            with self.subTest(step=step), tempfile.TemporaryDirectory() as folder:
                self.opt = Path(folder).resolve()
                app = self.install("RayLiminal-1.0")
                (self.opt / "a").symlink_to("RayLiminal-1.0")
                (self.opt / "b").symlink_to("RayLiminal-1.0")
                update_app.prepare(app, "1.0", "1.1", *self.package())

                def fail():
                    raise OSError(28, "No space left on device")
                if os.waitstatus_to_exitcode(self.switch_until(app, step, fail)) == 2:
                    self.assertEqual(app.read_text(), "old")
                    self.assertTrue((self.opt / "a").samefile(app.parent) and (self.opt / "b").samefile(app.parent))
                    self.assertFalse((self.opt / "RayLiminal-1.1").exists())

    def test_two_updates_do_not_mix(self):
        app = self.install("RayLiminal-1.0")
        package, digest = self.package()
        update_app.prepare(app, "1.0", "1.1", package, digest)
        staging = update_app.staging_folder(app, "1.0", "1.1")
        running = subprocess.Popen(["sleep", "30"])
        self.addCleanup(running.wait)
        self.addCleanup(running.kill)
        finishing = subprocess.Popen(self.job(app, "finish", pid=running.pid, arguments=[]), stdout=subprocess.PIPE)
        self.addCleanup(finishing.stdout.close)
        while (held := update_app.lock(staging)) is not None:
            os.close(held)
            self.assertIsNone(finishing.poll())
        with self.assertRaisesRegex(update_app.UpdateError, "already running"):
            update_app.prepare(app, "1.0", "1.1", package, digest)
        subprocess.run(self.job(app, "discard"), stdout=subprocess.DEVNULL, check=True)
        self.assertTrue((staging / update_app.APP).exists())
        running.kill()
        self.assertIn(b"new", finishing.communicate(timeout=5)[0])
        self.assertEqual(self.listing(), ["RayLiminal-1.1"])

    def test_finish_waits_for_an_update_that_is_still_unpacking(self):
        app = self.install("RayLiminal-1.0")
        update_app.prepare(app, "1.0", "1.1", *self.package())
        staging = update_app.staging_folder(app, "1.0", "1.1")
        held = update_app.lock(staging)
        update_app.finish(app, "1.0", "1.1", 2 ** 30, [], patience=0.2)
        os.close(held)
        self.assertEqual(self.listing(), [".rayliminal-update", "RayLiminal-1.0"])

    def test_the_self_test_cannot_reach_the_desktop_of_the_user(self):
        app, seen = self.root / "app", self.root / "seen"
        folders = ("HOME", "XDG_RUNTIME_DIR", "XDG_DATA_HOME", "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "XDG_STATE_HOME", "PWD")
        desktop = ("DISPLAY", "WAYLAND_DISPLAY", "DBUS_SESSION_BUS_ADDRESS")
        values = "\\n".join(f"${{{name}-}}" for name in folders + desktop)
        app.write_text(f'#!/bin/sh\nprintf "{values}\\n$*" >"{seen}"\ntouch "$HOME/settings"\necho smoke test: passed\n')
        app.chmod(0o755)
        with mock.patch.dict(os.environ, {name: "/user" for name in folders + desktop}):
            self.assertTrue(update_app.starts(app))
        home, *others = seen.read_text().split("\n")
        self.assertEqual(others, [home] * (len(folders) - 1) + [""] * len(desktop) + ["--headless -- --smoke-test"])
        self.assertNotEqual(home, "/user")
        self.assertFalse(Path(home).exists())

    def test_links_that_lead_nowhere_or_to_a_private_place_are_skipped(self):
        app = self.install("RayLiminal-1.0")
        private = self.root / "private"
        (private / "folder").mkdir(parents=True)
        (self.opt / "private").symlink_to(private / "folder")
        (self.opt / "broken").symlink_to("missing")
        (self.opt / "RayLiminal").symlink_to("RayLiminal-1.0")
        private.chmod(0)
        self.addCleanup(private.chmod, 0o700)
        self.assertEqual(update_app.links_to(app.parent), [self.opt / "RayLiminal"])

    def test_a_folder_of_the_user_is_never_in_the_way_of_a_link(self):
        app = self.install("RayLiminal-1.0")
        (self.opt / "RayLiminal").symlink_to("RayLiminal-1.0")
        mine = self.opt / ".RayLiminal.new"
        mine.mkdir()
        (mine / "file").write_text("keep")
        with self.assertRaises(OSError):
            self.update(app)
        self.assertEqual((mine / "file").read_text(), "keep")
        self.assertEqual((self.opt / "RayLiminal" / update_app.APP).read_text(), "old")

    def test_files_of_the_user_survive_in_the_old_folder(self):
        app = self.install("RayLiminal-1.0")
        (app.parent / "mine.txt").write_text("keep")
        self.update(app)
        self.assertEqual([path.name for path in app.parent.iterdir()], ["mine.txt"])

    def test_bad_packages_change_nothing(self):
        app = self.install("RayLiminal-1.0")
        cases = {"checksum": (self.package()[0], "0" * 64)}
        for name, arguments in cases.items():
            with self.subTest(name), self.assertRaises(update_app.UpdateError):
                update_app.prepare(app, "1.0", "1.1", *arguments)
        for name, files, kind in (("path", {"../evil": b"x"}, tarfile.REGTYPE), ("link", {"evil": b""}, tarfile.SYMTYPE),
                                  ("no app", {"readme": b"x"}, tarfile.REGTYPE),
                                  ("does not start", {update_app.APP: b"#!/bin/sh\nexit 1\n"}, tarfile.REGTYPE),
                                  ("does not work", {update_app.APP: b"#!/bin/sh\necho 4.5\n"}, tarfile.REGTYPE)):
            with self.subTest(name), self.assertRaises(update_app.UpdateError):
                update_app.prepare(app, "1.0", "1.1", *self.package(files, kind))
        self.assertEqual(self.listing(), ["RayLiminal-1.0"])
        self.assertEqual(app.read_text(), "old")
        self.assertFalse((self.root / "evil").exists() or (self.opt / "evil").exists())

    def test_an_abandoned_update_can_be_discarded(self):
        app = self.install("RayLiminal-1.0")
        update_app.prepare(app, "1.0", "1.1", *self.package())
        self.assertIn(".rayliminal-update", self.listing())
        for _again in range(2):
            answer = subprocess.run(self.job(app, "discard"), stdout=subprocess.PIPE, check=True)
            self.assertEqual(json.loads(answer.stdout), {"problem": ""})
            self.assertEqual(self.listing(), ["RayLiminal-1.0"])

    def test_existing_new_folder_is_left_alone(self):
        app = self.install("RayLiminal-1.0")
        self.install("RayLiminal-1.1")
        with self.assertRaises(update_app.UpdateError):
            update_app.prepare(app, "1.0", "1.1", *self.package())

    @unittest.skipIf(os.geteuid() == 0, "root can write everywhere")
    def test_read_only_folder_is_not_offered(self):
        app = self.install("RayLiminal-1.0")
        self.assertTrue(update_app.can_install(app, "1.0", "1.1"))
        self.opt.chmod(0o500)
        self.addCleanup(self.opt.chmod, 0o700)
        self.assertFalse(update_app.can_install(app, "1.0", "1.1"))

    def test_finish_waits_and_opens_the_new_version_with_its_arguments(self):
        app = self.install("RayLiminal-1.0")
        script = b'#!/bin/sh\necho "smoke test: passed $0 $* failed=$RAYLIMINAL_UPDATE_FAILED"\n'
        for blocked in (False, True):
            with self.subTest(blocked=blocked):
                app.write_bytes(script)
                app.chmod(0o755)
                update_app.prepare(app, "1.0", "1.1", *self.package({update_app.APP: script}))
                if blocked:
                    (self.opt / "RayLiminal-1.1").mkdir()
                running = subprocess.Popen(["sleep", "0.3"])
                code = ("import sys; from pathlib import Path; import update_app; "
                        "update_app.finish(Path(sys.argv[1]), '1.0', '1.1', int(sys.argv[2]), ['--', 'a b'])")
                result = subprocess.run([sys.executable, "-c", code, str(app), str(running.pid)], capture_output=True, text=True,
                                        timeout=5, env=dict(os.environ, PYTHONPATH=str(Path(update_app.__file__).parent)))
                # Not reaped yet, as under a desktop that is slow to notice.
                self.assertEqual(running.wait(), 0)
                version, failed = ("1.0", "1") if blocked else ("1.1", "")
                self.assertEqual(result.stdout.strip(), f"smoke test: passed {self.opt}/RayLiminal-{version}/{update_app.APP} -- a b failed={failed}")
                if not blocked:
                    (self.opt / "RayLiminal-1.1").rename(self.opt / "RayLiminal-1.0")
        self.assertEqual(self.listing(), ["RayLiminal-1.0", "RayLiminal-1.1"])


if __name__ == "__main__":
    unittest.main()
