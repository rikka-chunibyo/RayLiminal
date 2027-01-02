"""Replacing an installed copy, with small stand-ins for the app."""

import base64
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "linux_bridge"))
import update_app  # noqa: E402

NEW = b"#!/bin/sh\necho 4.5 new\n"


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
                                  ("does not start", {update_app.APP: b"#!/bin/sh\nexit 1\n"}, tarfile.REGTYPE)):
            with self.subTest(name), self.assertRaises(update_app.UpdateError):
                update_app.prepare(app, "1.0", "1.1", *self.package(files, kind))
        self.assertEqual(self.listing(), ["RayLiminal-1.0"])
        self.assertEqual(app.read_text(), "old")
        self.assertFalse((self.root / "evil").exists() or (self.opt / "evil").exists())

    def test_an_abandoned_update_can_be_discarded(self):
        app = self.install("RayLiminal-1.0")
        update_app.prepare(app, "1.0", "1.1", *self.package())
        self.assertIn(".rayliminal-update", self.listing())
        job = base64.b64encode(json.dumps({"action": "discard", "app": str(app)}).encode()).decode()
        for _again in range(2):
            answer = subprocess.run([sys.executable, update_app.__file__, job], stdout=subprocess.PIPE, check=True)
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
        self.assertTrue(update_app.can_install(app))
        self.opt.chmod(0o500)
        self.addCleanup(self.opt.chmod, 0o700)
        self.assertFalse(update_app.can_install(app))

    def test_finish_waits_and_opens_the_new_version_with_its_arguments(self):
        app = self.install("RayLiminal-1.0")
        script = b'#!/bin/sh\necho "4.5 $0 $* failed=$RAYLIMINAL_UPDATE_FAILED"\n'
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
                self.assertEqual(result.stdout.strip(), f"4.5 {self.opt}/RayLiminal-{version}/{update_app.APP} -- a b failed={failed}")
                if not blocked:
                    (self.opt / "RayLiminal-1.1").rename(self.opt / "RayLiminal-1.0")
        self.assertEqual(self.listing(), ["RayLiminal-1.0", "RayLiminal-1.1"])


if __name__ == "__main__":
    unittest.main()
