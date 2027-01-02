"""Linux package setup and user launcher checks without privileged operations."""

import os
import re
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

BRIDGE = Path(__file__).resolve().parent.parent / "linux_bridge"


class TrackingSetupTests(unittest.TestCase):
    def run_setup(self, with_rule=True, exit_code=0):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            setup, fake = tmp / "setup", tmp / "fake"
            setup.mkdir()
            fake.mkdir()
            shutil.copy(BRIDGE / "setup-linux.sh", setup)
            if with_rule:
                shutil.copy(BRIDGE / "70-rayliminal.rules", setup)
            log = tmp / "log"
            # as_root uses sudo for a normal user and runs sh directly for root.
            for name in ("sudo", "sh", "udevadm", "install"):
                command = fake / name
                command.write_text('#!/bin/sh\nprintf "%s\\n" "${0##*/}" "$@" >>"$FAKE_LOG"\n'
                                   f'[ {exit_code} = 0 ] || echo "refused" >&2\nexit {exit_code}\n')
                command.chmod(0o755)
            environment = dict(os.environ, PATH=f"{fake}:{os.environ['PATH']}", FAKE_LOG=str(log))
            environment.pop("RAYLIMINAL_GUI_SETUP", None)
            result = subprocess.run([shutil.which("bash"), str(setup / "setup-linux.sh"), "--tracking"],
                                    env=environment, capture_output=True, text=True)
            commands = log.read_text().splitlines() if log.exists() else []
            return result, commands, str(setup / "70-rayliminal.rules")

    def test_installs_the_rule_beside_the_script_with_one_prompt(self):
        result, commands, rule = self.run_setup()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(commands[-1], rule)
        self.assertEqual(sum("install -D" in line for line in commands), 1)
        self.assertTrue(any("udevadm control --reload-rules" in line for line in commands))
        self.assertIn("reconnect", result.stdout)

    def test_refused_prompt_fails_with_its_reason(self):
        result, _, _ = self.run_setup(exit_code=126)
        self.assertEqual(result.returncode, 126)
        self.assertEqual(result.stderr.strip(), "refused")

    def test_missing_rule_stops_before_the_prompt(self):
        result, commands, _ = self.run_setup(with_rule=False)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(commands, [])
        self.assertIn("70-rayliminal.rules", result.stderr)


class PointerAndShortcutTests(unittest.TestCase):
    def run_option(self, *args, **env):
        return subprocess.run(["bash", str(BRIDGE / "setup-linux.sh"), *args],
                              env=dict(os.environ, **env), capture_output=True, text=True, timeout=2)

    def test_kwin_version_must_match_the_plugin_iid_exactly(self):
        with tempfile.TemporaryDirectory() as name:
            effect = Path(name) / "rayliminal-pointer.so"
            effect.write_bytes(b"RayLiminalPointerRevision=3\x00org.kde.kwin.EffectPluginFactory6.6.70\x03metadata")
            self.assertEqual(self.run_option("--check-kwin-pointer", str(effect), "6.6.7").returncode, 1)
            self.assertEqual(self.run_option("--check-kwin-pointer", str(effect), "6.6.70").returncode, 0)
            effect.write_bytes(b"org.kde.kwin.EffectPluginFactory6.6.70\x03metadata")
            self.assertEqual(self.run_option("--check-kwin-pointer", str(effect), "6.6.70").returncode, 1,
                             "an effect from an older RayLiminal needs an update")

    def test_setup_picks_the_bundled_pointer_by_its_own_version(self):
        with tempfile.TemporaryDirectory() as name:
            folder = Path(name)
            (folder / "rayliminal-pointer.so").write_bytes(
                b"RayLiminalPointerRevision=3\x00org.kde.kwin.EffectPluginFactory6.6.7\x00")
            source = (BRIDGE / "setup-linux.sh").read_text().split('case "${1:-}" in')[0]
            for version, expected in (("6.6.7", "install"), ("6.6.8", "build")):
                result = subprocess.run(["bash", "-s", "--", name], text=True, capture_output=True, timeout=3, input=source + f"""
kwin_version() {{ echo {version}; }}
kwin_pointer_path() {{ echo "$TARGET"; }}
as_root() {{ echo "$1"; }}
build_and_install_pointer() {{ echo build; }}
load_kwin_pointer() {{ :; }}
setup_kwin_pointer "$1"
""", env=dict(os.environ, TARGET=str(folder / "installed.so")))
                self.assertEqual(result.stdout.strip(), expected, result.stderr)

    def test_the_effect_has_the_revision_that_setup_expects(self):
        setup = (BRIDGE / "setup-linux.sh").read_text()
        effect = (BRIDGE / "kwin_effect/spatial_pointer.cpp").read_text()
        revisions = {re.search(pattern, text)[1] for text, pattern in (
            (setup, r"RayLiminalPointerRevision=(\d+)"), (setup, r"revision: (\d+)"),
            (effect, r"RayLiminalPointerRevision=(\d+)"), (effect, r"int pointerRevision = (\d+);"))}
        self.assertEqual(len(revisions), 1, revisions)

    def test_pointer_state_tells_an_update_from_a_pending_login(self):
        with tempfile.TemporaryDirectory() as name:
            folder = Path(name)
            plugin_directory = folder / "plugins"
            effect_directory = plugin_directory / "kwin/effects/plugins"
            effect_directory.mkdir(parents=True)
            effect = effect_directory / "rayliminal-pointer.so"
            fake = folder / "bin"
            fake.mkdir()
            commands = {
                "kwin_wayland": 'echo "kwin 6.6.8"',
                "qtpaths6": 'printf "%s\\n" "$TEST_PLUGIN_DIRECTORY"',
                "gdbus": r"""case "$*" in
*isEffectLoaded*) printf '(%s,)\n' "$TEST_LOADED" ;;
*Effects.supportInformation*) printf '%s\n' "('rayliminal-pointer:\n$TEST_REVISION',)" ;;
*) printf '%s\n' "('Info\nKWin version: $TEST_RUNNING_VERSION\nQt version: 6.10\n',)" ;;
esac""",
            }
            for executable, command in commands.items():
                path = fake / executable
                path.write_text(f"#!/bin/bash\n{command}\n")
                path.chmod(0o755)

            def state(running, loaded="true", revision=r"revision: 3\n"):
                env = dict(os.environ, PATH=f"{fake}:{os.environ['PATH']}", TEST_LOADED=loaded, TEST_REVISION=revision,
                           TEST_PLUGIN_DIRECTORY=str(plugin_directory), TEST_RUNNING_VERSION=running)
                source = (BRIDGE / "setup-linux.sh").read_text()
                result = subprocess.run(["bash", "-s", "--", "--pointer-state"], input=source,
                                        env=env, capture_output=True, text=True, timeout=3, check=True)
                return result.stdout.strip()

            effect.write_bytes(b"RayLiminalPointerRevision=3\x00org.kde.kwin.EffectPluginFactory6.6.7\x00")
            self.assertEqual(state("6.6.7"), "", "the new KWin is not running yet")
            self.assertEqual(state("6.6.8", "false"), "update 6.6.8")
            effect.write_bytes(b"RayLiminalPointerRevision=3\x00org.kde.kwin.EffectPluginFactory6.6.8\x00")
            self.assertEqual(state("6.6.8"), "")
            self.assertEqual(state("6.6.8", revision=""), "login drag", "KWin still runs the old code")
            self.assertEqual(state("6.6.7", "false"), "login mouse", "KWin itself was updated")
            self.assertEqual(state("6.6.8", "false"), "", "turned off in the KDE settings")
            effect.unlink()
            self.assertEqual(state("6.6.8"), "")

    def test_shortcut_is_not_added_beside_another_launcher(self):
        with tempfile.TemporaryDirectory() as name:
            folder = Path(name)
            app = folder / "RayLiminal-1"
            app.mkdir()
            (app / "RayLiminal.x86_64").write_text("#!/bin/sh\n")
            (app / "RayLiminal.x86_64").chmod(0o755)
            picture = folder / "rayliminal.png"
            picture.write_bytes(b"picture")
            (folder / "current").symlink_to(app)
            launchers = folder / "data/applications"
            launchers.mkdir(parents=True)
            own = launchers / "io.github.rikka_chunibyo.RayLiminal.desktop"
            other = launchers / "RayLiminal.desktop"

            def create():
                result = self.run_option("--create-shortcut", "", "", str(app / "RayLiminal.x86_64"), str(picture),
                                         XDG_DATA_HOME=str(folder / "data"), XDG_DATA_DIRS=str(folder / "system"))
                self.assertEqual(result.returncode, 0, result.stderr)
                return result.stdout.strip()

            entry = f"[Desktop Entry]\nName=RayLiminal\nExec={folder}/current/RayLiminal.x86_64\n"
            other.write_text(entry)
            (launchers / "broken.desktop").write_bytes(b"\xff not a launcher")
            self.assertEqual(create(), "RayLiminal is already in the app launcher.")
            self.assertFalse(own.exists())
            for unrelated in (entry + "NoDisplay=true\n", "[Desktop Entry]\nExec=/bin/true\n"):
                own.unlink(missing_ok=True)
                other.write_text(unrelated)
                self.assertEqual(create(), "RayLiminal shortcut created.")
                self.assertTrue(own.exists())
            self.assertEqual(create(), "RayLiminal shortcut created.", "its own entry can be refreshed")
            icon = folder / "data/icons/hicolor/256x256/apps/io.github.rikka_chunibyo.RayLiminal.png"
            self.assertIn(f"Icon={icon}\n", own.read_text())
            self.assertEqual(icon.read_bytes(), b"picture")
            self.assertEqual(self.run_option("--remove-shortcut", XDG_DATA_HOME=str(folder / "data")).returncode, 0)
            self.assertFalse(own.exists() or icon.exists())

    def test_shortcut_uses_a_link_that_outlives_an_update(self):
        with tempfile.TemporaryDirectory() as name:
            folder = Path(name)
            picture = folder / "rayliminal.png"
            picture.write_bytes(b"picture")
            own = folder / "data/applications/io.github.rikka_chunibyo.RayLiminal.desktop"
            for version in ("1", "2"):
                app = folder / f"RayLiminal-{version}/RayLiminal.x86_64"
                app.parent.mkdir()
                app.write_text("#!/bin/sh\n")
                app.chmod(0o755)

            def target():
                result = self.run_option("--create-shortcut", "", "", str(folder / "RayLiminal-2/RayLiminal.x86_64"), str(picture),
                                         XDG_DATA_HOME=str(folder / "data"), XDG_DATA_DIRS=str(folder / "system"))
                self.assertEqual(result.returncode, 0, result.stderr)
                return re.search(r'^Exec="(.*)"$', own.read_text(), re.M)[1]

            (folder / "broken").symlink_to("missing")
            (folder / "RayLiminal").symlink_to("RayLiminal-1")
            self.assertEqual(target(), f"{folder}/RayLiminal-2/RayLiminal.x86_64", "the link opens another version")
            (folder / "RayLiminal").unlink()
            (folder / "RayLiminal").symlink_to("RayLiminal-2")
            self.assertEqual(target(), f"{folder}/RayLiminal/RayLiminal.x86_64")

    def test_unmanaged_non_file_shortcut_is_not_opened_or_removed(self):
        with tempfile.TemporaryDirectory() as name:
            directory = Path(name) / "applications"
            directory.mkdir()
            shortcut = directory / "io.github.rikka_chunibyo.RayLiminal.desktop"
            os.mkfifo(shortcut)
            result = self.run_option("--remove-shortcut", XDG_DATA_HOME=name)
            self.assertEqual(result.returncode, 1)
            self.assertTrue(shortcut.is_fifo())


if __name__ == "__main__":
    unittest.main()
