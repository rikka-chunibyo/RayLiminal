"""Offline coverage of panel pacing, the saved KDE permission and virtual monitors."""

import ctypes
import json
import os
from pathlib import Path
import sys
import tempfile
import types
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "linux_bridge"))

import desktop_window
import kwin_workspace
import panel_host


def delivered(fps, arrivals):
    pacer = panel_host.FramePacer(fps)
    count = 0
    for now in arrivals:
        if pacer.wait(now) <= 0:
            pacer.accept(now)
            count += 1
    return count


class PacingTests(unittest.TestCase):
    def test_reaches_the_selected_rate(self):
        for source in (60, 120, 144):
            for fps in (20, 30, 60, 120):
                if fps > source:
                    continue
                # Ten seconds with up to 2 ms of alternating jitter.
                arrivals = [100 + i / source + (i % 3 - 1) * 0.002 for i in range(source * 10)]
                self.assertAlmostEqual(delivered(fps, arrivals), fps * 10, delta=fps * 0.2,
                                       msg=f"{fps} FPS from {source} Hz")

    def test_a_pause_does_not_cause_a_burst(self):
        pacer = panel_host.FramePacer(60)
        pacer.accept(100)
        pacer.accept(200)
        self.assertGreater(pacer.wait(200.001), 0)


class ConvertTests(unittest.TestCase):
    def test_only_changed_bands_are_converted(self):
        panel = panel_host.Panel.__new__(panel_host.Panel)
        size = panel_host.BANDS * 8
        panel.bands = [b""] * panel_host.BANDS
        panel.pixels = bytearray(b"\xff" * size)
        source = ctypes.create_string_buffer(bytes(index % 251 for index in range(size)), size)
        address = ctypes.addressof(source)

        def expected():
            raw = source.raw
            return b"".join(bytes((raw[i + 2], raw[i + 1], raw[i], 255)) for i in range(0, size, 4))

        self.assertTrue(panel.convert(address))
        self.assertEqual(bytes(panel.pixels), expected())
        self.assertFalse(panel.convert(address))
        first = panel.bands[0]
        source[size - 2] = 77
        self.assertTrue(panel.convert(address))
        self.assertEqual(bytes(panel.pixels), expected())
        self.assertIs(panel.bands[0], first)


class FakeGLib:
    class Error(Exception):
        pass

    PRIORITY_DEFAULT = 0
    VariantType = types.SimpleNamespace(new=lambda signature: signature)

    @staticmethod
    def Variant(_signature, value):
        return value

    @staticmethod
    def unix_signal_add(*_args):
        return 1


class FakePortal(desktop_window.ScreenCast):
    """Answer portal requests the way KDE does, and note when it would show its dialog."""

    def __init__(self, permission, version=2):
        bus = types.SimpleNamespace(
            signal_subscribe=lambda *args: 1,
            call_with_unix_fd_list_sync=lambda *args: (
                types.SimpleNamespace(unpack=lambda: (0,)), types.SimpleNamespace(get=lambda index: 7)))
        gio = types.SimpleNamespace(
            BusType=types.SimpleNamespace(SESSION=0), bus_get_sync=lambda *args: bus,
            DBusSignalFlags=types.SimpleNamespace(NONE=0), DBusCallFlags=types.SimpleNamespace(NONE=0))
        super().__init__(gio, FakeGLib, interactive=True, permission=permission)
        self.version = version
        self.valid_token = "valid"
        self.remember = True
        self.dialogs = 0
        self.notices = []
        self.report = self.notices.append

    def call(self, _interface, method, parameters, signature=None, path=None):
        value = {"AvailableSourceTypes": 7} if method == "GetAll" else self.version
        return types.SimpleNamespace(unpack=lambda: (value,))

    def request(self, _interface, method, _signature, _arguments, options, slow_message=None):
        if method == "CreateSession":
            return {"session_handle": "/session"}
        if method == "SelectDevices":
            self.devices_options = options
        if method != "Start":
            return {}
        self.parent_from_start = _arguments[1]
        self.slow_message = slow_message
        if self.devices_options.get("restore_token") != self.valid_token:
            self.dialogs += 1
        result = {"streams": [(5, {"source_type": desktop_window.VIRTUAL_SOURCE})], "devices": 3}
        if self.remember and self.devices_options.get("persist_mode"):
            result["restore_token"] = "next"
        return result


class PermissionTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = Path(folder.name) / "kde-permission.json"

    def saved(self):
        return desktop_window.SavedPermission(self.path)

    def test_preauthorize_only_rayliminal_screen_helpers(self):
        with patch.object(desktop_window, "permission_store") as store:
            desktop_window.authorize_screen(None, None, "RayLiminalScreen3")
            self.assertEqual(store.call_args.args[-1], ("kde-authorized", True, "remote-desktop",
                                                        "RayLiminalScreen3", ["yes"]))
            for owner in ("", "RayLiminal", "firefox"):
                with self.assertRaises(RuntimeError):
                    desktop_window.authorize_screen(None, None, owner)
            store.assert_called_once()

    def test_revoke_leaves_other_kde_grants_untouched(self):
        result = types.SimpleNamespace(unpack=lambda: ({
            "RayLiminalScreen1": ["yes"], "firefox": ["yes"], "RayLiminal2": ["yes"]
        }, 0))
        with patch.object(desktop_window, "permission_store", return_value=result) as store:
            desktop_window.revoke_screen_permissions(None, None)
            self.assertEqual(store.call_count, 2)
            self.assertEqual(store.call_args.args[-1], ("kde-authorized", "remote-desktop",
                                                        "RayLiminalScreen1"))

    def test_portal_dialog_parent_for_virtual_screen(self):
        portal = FakePortal(self.saved())
        portal.parent_window = "x11:1234"
        portal.open()
        self.assertEqual(portal.parent_from_start, "x11:1234")

    def test_asks_once_and_survives_a_restart(self):
        first = FakePortal(self.saved())
        first.open()
        self.assertEqual((first.dialogs, first.notices), (1, [desktop_window.PERMISSION_NOTICE]))
        second = FakePortal(self.saved())
        second.valid_token = "next"
        second.open()
        self.assertEqual((second.dialogs, second.notices), (0, []))

    def test_an_invalid_permission_falls_back_to_one_dialog(self):
        self.saved().save("revoked")
        portal = FakePortal(self.saved())
        portal.open()
        self.assertEqual(portal.dialogs, 1)
        self.assertEqual(portal.slow_message, desktop_window.PERMISSION_EXPIRED)
        self.assertEqual(self.saved().token(), "next")

    def test_a_used_token_is_not_kept_without_a_new_one(self):
        self.saved().save("valid")
        portal = FakePortal(self.saved())
        portal.remember = False
        portal.open()
        self.assertEqual(self.saved().token(), "")

    def test_preauthorized_capture_does_not_restore_a_single_use_token(self):
        permission = self.saved()
        permission.save("valid")
        portal = FakePortal(permission)
        portal.preauthorized = True
        portal.open()
        self.assertEqual(portal.devices_options, {"types": 3})
        self.assertEqual(portal.notices, [])

    def test_virtual_output_selects_its_own_name(self):
        workspace = kwin_workspace.Workspace.__new__(kwin_workspace.Workspace)
        workspace.portal = types.SimpleNamespace(cancelled=False, closed=False)
        workspace.glib = types.SimpleNamespace(Error=RuntimeError)
        prefix = kwin_workspace.VIRTUAL_PREFIX
        workspace.outputs = lambda: ["DP-1", prefix + "RayLiminalScreen2", prefix + "RayLiminalScreen1"]
        self.assertEqual(workspace.new_output(["DP-1"], "RayLiminalScreen1"), prefix + "RayLiminalScreen1")

    def test_each_extra_screen_has_its_own_permission(self):
        first, second = self.saved(), self.saved()
        first.owner, second.owner = "RayLiminal", "RayLiminal2"
        first.save("one")
        portal = FakePortal(second)
        portal.notice = desktop_window.EXTRA_NOTICE
        portal.open()
        self.assertEqual((portal.dialogs, portal.notices), (1, [desktop_window.EXTRA_NOTICE]))
        self.assertEqual((first.token(), second.token()), ("one", "next"))

    def test_old_portal_gets_no_persistence_options(self):
        portal = FakePortal(self.saved(), version=1)
        portal.open()
        self.assertEqual(set(portal.devices_options), {"types"})
        self.assertEqual(portal.notices, [desktop_window.PERMISSION_NOTICE])

    def test_owner_ignores_the_random_unit_part(self):
        owner = desktop_window.permission_owner
        prefix = "0::/user.slice/user-1000.slice/user@1000.service/app.slice/"
        self.assertEqual(owner(prefix + "app-org.kde.konsole-4242.scope\n"), "org.kde.konsole")
        self.assertEqual(owner(prefix + "app-rayliminal@6f1c.service\n"), "rayliminal")
        self.assertEqual(owner(prefix + "app-rayliminal.service\n"), "rayliminal")
        self.assertEqual(owner(prefix + "tab(4242).scope\n"), "")
        self.assertEqual(owner(""), "")


class WorkerTests(unittest.TestCase):
    def helper(self, parents):
        """A helper of worker 42. parents are the parent processes it finds, one for each look."""
        timers = []
        portal = FakePortal(None)
        portal.glib = types.SimpleNamespace(SOURCE_CONTINUE=True, SOURCE_REMOVE=False,
                                            timeout_add_seconds=lambda _seconds, call: timers.append(call))
        with patch.object(desktop_window.os, "getppid", side_effect=parents):
            portal.end_with(42)
            looks = [timers[0]() for _ in parents[1:]]
        return portal, timers, looks

    def test_a_helper_ends_when_its_worker_is_gone(self):
        portal, _, looks = self.helper([42, 42, 1])
        self.assertEqual((looks, portal.cancelled), ([True, False], True))

    def test_a_helper_ends_when_its_worker_was_gone_before_it_started(self):
        portal, timers, _ = self.helper([1])
        self.assertEqual((timers, portal.cancelled), ([], True))


class KeysymTests(unittest.TestCase):
    def test_characters_get_the_number_from_the_keyboard_layout(self):
        convert = types.SimpleNamespace(xkb_utf32_to_keysym=unittest.mock.Mock(side_effect=lambda code: {0x44F: 0x6D1}.get(code, 0)))
        with patch.object(desktop_window.ctypes, "CDLL", return_value=convert):
            for sent, used in ((0x61, 0x61), (0xFF0D, 0xFF0D), (0x0100044F, 0x6D1), (0x01000999, 0x01000999)):
                self.assertEqual(desktop_window.keymap_keysym(sent), used)
        with patch.object(desktop_window.ctypes, "CDLL", side_effect=OSError):
            self.assertEqual(desktop_window.keymap_keysym(0x0100044F), 0x0100044F)


class CaptureRequestTests(unittest.TestCase):
    def test_new_pointer_input_survives_processing_the_previous_input(self):
        from panel_host import take_json_request

        with tempfile.TemporaryDirectory() as name:
            request = Path(name) / "pointer-move.input"
            request.write_text('{"dx": 2}')
            read_text = Path.read_text

            def read_claimed(path):
                request.write_text('{"dx": 5}')
                return read_text(path)

            with patch.object(Path, "read_text", read_claimed):
                self.assertEqual(take_json_request(request), {"dx": 2})
            self.assertEqual(take_json_request(request), {"dx": 5})
            self.assertEqual(list(request.parent.iterdir()), [])


class PipeWireRateTests(unittest.TestCase):
    def test_counts_delivered_video_buffers_and_reports_stalls_and_reconnects(self):
        with tempfile.TemporaryDirectory() as name, patch("desktop_window.time.monotonic") as clock:
            path = Path(name) / "pipewire-fps.json"
            clock.return_value = 10.0
            rate = desktop_window.PipeWireRate(path)
            for sequence in (100, 101, 103, 103):
                rate.record(sequence)
            clock.return_value = 11.1
            rate.sample()
            self.assertEqual(json.loads(path.read_text()), 3)
            clock.return_value = 12.2
            rate.sample()
            self.assertEqual(json.loads(path.read_text()), 0)
            rate.reset()
            rate.record(800)
            rate.record(2**64 - 1)
            clock.return_value = 13.3
            rate.sample()
            self.assertEqual(json.loads(path.read_text()), 2)


class CaptureTests(unittest.TestCase):
    size = (4, 2)
    pixels = bytes(range(32))

    def capture(self, folder, pulled, **options):
        """Run the capture. pulled() is called for each frame it asks for and says if there is one."""
        portal = types.SimpleNamespace(cancelled=False, closed=False, stream_size=None)
        portal.open = lambda: 5
        portal.remote = lambda: os.open(os.devnull, os.O_RDONLY)
        portal.glib = types.SimpleNamespace(Error=FakeGLib.Error, MainContext=types.SimpleNamespace(
            default=lambda: types.SimpleNamespace(pending=lambda: False)))
        buffer = types.SimpleNamespace(get_size=lambda: 32, extract_dup=lambda start, length: self.pixels)

        def pull(_signal, _timeout):
            if pulled(portal):
                return types.SimpleNamespace(get_buffer=lambda: buffer, get_caps=lambda: caps_of(self.size))
            return None

        def caps_of(shape):
            values = dict(zip(("width", "height"), shape))
            return types.SimpleNamespace(get_structure=lambda index: types.SimpleNamespace(get_value=values.get))

        probes, panel_caps = [], []
        source = types.SimpleNamespace(set_property=lambda name, value: None, get_static_pad=lambda name: types.SimpleNamespace(
            get_current_caps=lambda: caps_of((1080, 1920)), add_probe=lambda kind, call: probes.append(call)))
        panel = types.SimpleNamespace(set_property=lambda name, value: panel_caps.append(value))
        pipewire = types.SimpleNamespace(get_static_pad=lambda name: types.SimpleNamespace(
            add_probe=lambda kind, call: None))
        elements = {"source": source, "pipewire": pipewire, "panel": panel, "frames": types.SimpleNamespace(emit=pull)}
        pipeline = types.SimpleNamespace(
            set_state=lambda state: 1, get_by_name=elements.get,
            get_bus=lambda: types.SimpleNamespace(pop_filtered=lambda events: None))
        gst = types.SimpleNamespace(
            parse_launch=lambda text: pipeline, MSECOND=1, State=types.SimpleNamespace(PLAYING=1, NULL=0),
            StateChangeReturn=types.SimpleNamespace(FAILURE=0),
            PadProbeType=types.SimpleNamespace(BUFFER=1), PadProbeReturn=types.SimpleNamespace(OK=1),
            Caps=types.SimpleNamespace(from_string=str), MessageType=types.SimpleNamespace(ERROR=1, EOS=2))
        desktop_window.capture(portal, gst, folder, *self.size, frame_path=folder / "panel-0.rgba", **options)
        for _ in range(2):
            probes[0](types.SimpleNamespace(get_current_caps=lambda: caps_of((2, 1))), None)
        return panel_caps

    def test_writes_the_newest_frame_to_the_requested_file(self):
        pulls = []

        def pulled(portal):
            pulls.append(True)
            portal.cancelled = len(pulls) == 3
            return True

        with tempfile.TemporaryDirectory() as name:
            folder = Path(name)
            panel_caps = self.capture(folder, pulled)
            self.assertEqual((folder / "panel-0.rgba").read_bytes(),
                             desktop_window.FRAME_HEADER.pack(3, *self.size, *self.size) + self.pixels)
            self.assertEqual(json.loads((folder / "sizes.json").read_text()), {"stream": [1080, 1920], "monitor": None})
        self.assertEqual(len(panel_caps), 1)
        self.assertTrue(panel_caps[0].endswith("width=2,height=1"))

    def test_gpu_rejection_falls_back_on_the_same_portal_node(self):
        def pulled(portal):
            portal.cancelled = True
            return True

        with tempfile.TemporaryDirectory() as name:
            folder = Path(name)
            socket_path = folder / "renderer.sock"
            with patch("gpu_capture.stream", side_effect=RuntimeError("no compatible DMA-BUF")) as stream:
                self.capture(folder, pulled, gpu_socket=socket_path)
            self.assertEqual(stream.call_args.args[2], socket_path)
            self.assertEqual(stream.call_args.kwargs["node"], 5)
            self.assertEqual((folder / "panel-0.rgba").read_bytes(),
                             desktop_window.FRAME_HEADER.pack(1, *self.size, *self.size) + self.pixels)
            self.assertFalse((folder / "gpu-ready").exists())

    def test_gpu_capture_ends_when_the_monitor_changes_in_the_kde_settings(self):
        answers = []

        def gpu_stream(portal, *_args, stop_when, **_options):
            landscape, portrait = (1920, 1080), (1080, 1920)
            for pixels, now in ((None, 0), (landscape, 1), ((1921, 1080), 5), (portrait, 6), (landscape, 6.1),
                                (portrait, 8), (portrait, 8.3), (portrait, 8.6)):
                monitor.return_value.pixels = pixels
                with patch.object(desktop_window.time, "monotonic", return_value=now):
                    answers.append(stop_when())
            portal.cancelled = True

        with (tempfile.TemporaryDirectory() as name, patch("kwin_workspace.Workspace") as workspace,
              patch("desktop_window.VirtualMonitor") as monitor, patch("gpu_capture.stream", gpu_stream),
              patch.object(desktop_window.sys, "stderr")):
            workspace.return_value.new_output.return_value = "Virtual-virtual-xdp-kde-RayLiminal1"
            monitor.return_value.pixels = None
            with self.assertRaises(IndexError):  # The CPU pipeline that capture() checks was never made.
                self.capture(Path(name), lambda _portal: False, screen=True, gpu_socket="renderer.sock")
        self.assertEqual(answers, [False] * 7 + [True])  # Rounding and a brief change do not count.

    def test_restart_reconnects_to_the_same_portal_node_and_keeps_the_monitor(self):
        with tempfile.TemporaryDirectory() as name:
            folder = Path(name)
            pulls = 0

            def pulled(portal):
                nonlocal pulls
                pulls += 1
                if pulls == 1:
                    (folder / "restart-capture").touch()
                if pulls == 3:
                    portal.cancelled = True
                return True

            output = "Virtual-virtual-xdp-kde-RayLiminalScreen1"
            original_connect = desktop_window.Stream.connect
            with (patch("kwin_workspace.Workspace") as workspace,
                  patch("desktop_window.VirtualMonitor") as monitor,
                  patch.object(desktop_window.Stream, "connect", autospec=True,
                               side_effect=original_connect) as connect):
                workspace.return_value.new_output.return_value = output
                monitor.return_value.pixels = self.size
                monitor.return_value.requested = self.size
                monitor.return_value.turning = False
                self.capture(folder, pulled, screen=True)

            self.assertEqual([call.args[0].node for call in connect.call_args_list], [5, 5])
            workspace.return_value.new_output.assert_called_once()
            monitor.assert_called_once()
            self.assertEqual((folder / "monitor-name").read_text(), output)
            self.assertEqual((folder / "panel-0.rgba").read_bytes(),
                             desktop_window.FRAME_HEADER.pack(3, *self.size, *self.size) + self.pixels)
            self.assertEqual(json.loads((folder / "app-status.json").read_text()), "Capture restarted.")

    def test_a_picture_in_the_old_shape_is_not_shown_after_a_turn(self):
        turned = []

        class Workspace:
            def __init__(self, _portal, directory):
                self.directory = directory

            confirm = None

            def outputs(self):
                return []

            def new_output(self, _previous, _owner=""):
                return "Virtual-virtual-xdp-kde-"

            def watch_size(self, _output, resized):
                self.report = resized
                resized({"width": 1920, "height": 960, "scale": 1.0})
                turned.append(self)
                return lambda: None

            def reset_output(self, _output, rotation="none"):
                pass

            def clear(self, output, parent):
                turned.append((output, parent))

        with tempfile.TemporaryDirectory() as name, patch.object(kwin_workspace, "Workspace", Workspace):
            folder = Path(name)
            seen = []

            def pulled(portal):
                header = folder / "panel-0.rgba"
                seen.append(desktop_window.FRAME_HEADER.unpack(header.read_bytes()[:20]) if header.exists() else None)
                step = len(seen)
                if step == 3:
                    (folder / "turn.json").write_text('{"portrait": true}')
                elif step == 6:
                    turned[0].report({"width": 960, "height": 1920, "scale": 1.0})
                portal.cancelled = step == 10
                # The first picture, one while turning, one in the old shape and one in the new shape.
                self.size = (2, 4) if step == 8 else (4, 2)
                return step in (1, 5, 7, 8)

            self.capture(folder, pulled, screen=True, parent=42)
        before, after = (1, 4, 2, 1920, 960), (2, 2, 4, 960, 1920)
        self.assertEqual(turned[1:], [("Virtual-virtual-xdp-kde-", 42)])
        self.assertEqual(seen, [None, *[before] * 7, *[after] * 2])


class StreamTests(unittest.TestCase):
    def test_connects_again_until_the_picture_fits_the_monitor(self):
        connections = []
        monitor = types.SimpleNamespace(pixels=(1920, 1080), requested=(1920, 1080), turning=None)
        with patch.object(desktop_window.Stream, "connect", lambda stream: connections.append(monitor.pixels) or
                          stream.__dict__.update(pixels=monitor.pixels, fits=False, started=0)):
            stream = desktop_window.Stream(None, None, 5, 1920, 1080, monitor)
            self.assertTrue(stream.accept((1280, 720)))
            stream.check()
            self.assertEqual(len(connections), 1)
            monitor.turning = 9
            stream.check()
            self.assertEqual(len(connections), 1)
            monitor.turning, monitor.pixels = None, (1080, 1920)
            stream.check()
            self.assertEqual(connections[1:], [(1080, 1920)])
            # A picture from before the turn is not shown. If nothing better comes, it is.
            shown = []
            for _ in range(6):
                shown.append(stream.accept((1920, 1080)))
                stream.check()
            self.assertEqual((shown, len(connections)), ([False] * 4 + [True] * 2, 6))
            self.assertTrue(stream.accept((1080, 1920)))


class MonitorShapeTests(unittest.TestCase):
    def monitor(self, chosen, width, height, scale=1.0, upright_works=True):
        workspace = types.SimpleNamespace(turned=[])

        def watch_size(_output, resized):
            workspace.resized = resized
            resized({"width": width, "height": height, "scale": scale})
            return lambda: None

        def reset_output(output, rotation="none"):
            workspace.rotation = rotation
            workspace.turned.append(output)
            if upright_works:
                workspace.resized({"width": 1920, "height": 1080, "scale": 1.0})

        workspace.watch_size, workspace.reset_output = watch_size, reset_output
        portal = types.SimpleNamespace(cancelled=False, closed=False, stream_size=None, glib=types.SimpleNamespace(
            MainContext=types.SimpleNamespace(default=lambda: types.SimpleNamespace(iteration=lambda block: False))))
        monitor = desktop_window.VirtualMonitor(portal, workspace, "Virtual-virtual-xdp-kde-", chosen)
        with patch.object(desktop_window.time, "monotonic", side_effect=range(100)):
            monitor.prepare()
        return monitor, workspace, portal

    def test_a_normal_monitor_gets_the_chosen_size(self):
        for chosen in ((960, 540), (1280, 720), (1920, 1080), (2560, 1440)):
            monitor, workspace, _ = self.monitor(chosen, 1920, 1080)
            self.assertEqual(monitor.requested, chosen)
            self.assertEqual(workspace.turned, [])

    def test_a_sideways_monitor_is_turned_upright(self):
        monitor, workspace, portal = self.monitor((1920, 1080), 1080, 1920)
        self.assertEqual(workspace.turned, ["Virtual-virtual-xdp-kde-"])
        self.assertEqual(monitor.requested, (1920, 1080))
        self.assertEqual(portal.stream_size, (1920, 1080))

    def test_a_remembered_scale_is_reset(self):
        _, workspace, portal = self.monitor((1920, 1080), 1280, 720, 1.5)
        self.assertEqual(len(workspace.turned), 1)
        self.assertEqual(portal.stream_size, (1920, 1080))

    def test_a_monitor_that_stays_sideways_keeps_its_shape(self):
        monitor, _, _ = self.monitor((1920, 1080), 1080, 1920, upright_works=False)
        self.assertEqual(monitor.requested, (1080, 1920))
        # 1129 x 1.7 is one pixel short. Asking for 1919 would resize the monitor again.
        monitor, _, _ = self.monitor((1920, 1080), 635, 1129, 1.7, upright_works=False)
        self.assertEqual(monitor.requested, (1080, 1920))

    def test_a_change_while_running_changes_the_stream(self):
        monitor, workspace, portal = self.monitor((1920, 1080), 1920, 1080)
        workspace.resized({"width": 720, "height": 1280, "scale": 1.5})
        self.assertEqual(monitor.requested, (1080, 1920))
        workspace.resized({"width": 1280, "height": 720, "scale": 1.5})
        self.assertEqual(monitor.requested, (1920, 1080))
        self.assertEqual(portal.stream_size, (1280, 720))

    def test_a_window_turns_to_portrait_and_back(self):
        monitor, workspace, portal = self.monitor((1280, 720), 1920, 1080)
        portal.report = self.fail
        for portrait, rotation, size in ((True, "right", (720, 1280)), (False, "none", (1280, 720)), (True, "right", (720, 1280))):
            monitor.turn(portrait)
            self.assertEqual(workspace.rotation, rotation)
            # Another report can come before the change. It must not undo the request.
            workspace.resized({"width": 1920 if portrait else 1080, "height": 1080 if portrait else 1920, "scale": 1.0})
            workspace.resized({"width": 1080 if portrait else 1920, "height": 1920 if portrait else 1080, "scale": 1.0})
            monitor.check_turn()
            self.assertEqual((monitor.chosen, monitor.requested, monitor.turning), (size, size, None))
        monitor.close()
        self.assertEqual(workspace.rotation, "none")

    def test_a_monitor_that_cannot_turn_stays_as_it_is(self):
        monitor, workspace, portal = self.monitor((1280, 720), 1920, 1080)
        messages = []
        portal.report = messages.append
        monitor.pixels = (1920, 1080)
        monitor.workspace = types.SimpleNamespace(reset_output=lambda _output, rotation: messages.append(rotation))
        monitor.turn(True)
        monitor.turning = 1
        monitor.check_turn()
        monitor.check_turn()
        self.assertEqual((messages, monitor.chosen), (["right", "none", "This screen could not be turned."], (1280, 720)))

    def test_only_our_own_monitor_is_turned(self):
        listing = ("\x1b[01;32mOutput: \x1b[0;0m1 DP-1 aaaa-1\n\tRotation: 2\n"
                   "\x1b[01;32mOutput: \x1b[0;0m2 Virtual-virtual-xdp-kde-org.app.x bbbb-2\n"
                   "\x1b[01;32mOutput: \x1b[0;0m3 Virtual-virtual-xdp-kde-org.app.x-1 cccc-3\n")
        workspace = kwin_workspace.Workspace.__new__(kwin_workspace.Workspace)
        with patch.object(kwin_workspace.subprocess, "run",
                          return_value=types.SimpleNamespace(stdout=listing)) as run:
            workspace.reset_output("DP-1")
            run.assert_not_called()
            workspace.reset_output("Virtual-virtual-xdp-kde-org.app.x")
            self.assertEqual([call.args[0] for call in run.call_args_list],
                             [["kscreen-doctor", "-o"], ["kscreen-doctor", "output.bbbb-2.rotation.none", "output.bbbb-2.scale.1"]])
            workspace.reset_output("Virtual-virtual-xdp-kde-org.app.x", "right")
            self.assertEqual(run.call_args.args[0][1], "output.bbbb-2.rotation.right")
        with patch.object(kwin_workspace.subprocess, "run", side_effect=FileNotFoundError):
            workspace.reset_output("Virtual-virtual-xdp-kde-org.app.x")

    def test_pointer_uses_the_monitor_size(self):
        portal = FakePortal(None)
        portal.session, portal.stream_size = "/session", (1080, 1920)
        sent = []
        portal.call = lambda _interface, method, parameters, *_: sent.append((method, parameters))
        with patch.object(FakeGLib, "Variant", lambda signature, value: value):
            portal.forward_input(5, (1920, 1080), {
                "action": "portal_pointer", "button": 1, "pressed": True, "xy": [0.1, 0.25]})
            self.assertEqual(sent[0][1][-2:], (108.0, 480.0))
            # The portal still thinks that the turned monitor is 1080 pixels high.
            sent.clear()
            portal.first_size = (1920, 1080)
            portal.forward_input(5, (1920, 1080), {
                "action": "portal_pointer", "button": 0, "pressed": False, "xy": [0.1, 0.75]})
        self.assertEqual([(method, values[-2:]) for method, values in sent],
                         [("NotifyPointerMotionAbsolute", (108.0, 1079)), ("NotifyPointerMotion", (0.0, 361.0))])

    def test_pointer_moves_between_the_screens(self):
        portal = FakePortal(None)
        portal.session = "/session"
        sent = []
        portal.call = lambda _interface, method, parameters, *_: sent.append((method, parameters))
        portal.forward_input(5, (1920, 1080), {"action": "portal_motion", "dx": -900, "dy": 20.5})
        self.assertEqual(sent, [("NotifyPointerMotion", ("/session", {}, -900.0, 20.5))])

    def test_a_frame_keeps_the_received_shape(self):
        for received, expected in (((1080, 1920), (1080, 1920)), ((800, 600), (800, 600)),
                                   ((3840, 2160), (1920, 1080)), ((3440, 1440), (2226, 932))):
            self.assertEqual(desktop_window.frame_size((1920, 1080), received), expected)


class InputSwitchTests(unittest.TestCase):
    def test_names_the_shortcut_from_kde(self):
        for keys, name in (([0x12000047], "Meta+Shift+G"), ([0, 0x1C000000 | 0x0100003B], "Meta+Ctrl+Alt+F12"),
                           ([0x10000000 | 0x01000006], "Meta+Ins"), ([0], ""), ([], "")):
            self.assertEqual(desktop_window.key_label(keys), name)

    def test_selected_screen_updates_launcher_without_switching_keyboard(self):
        workspace = types.SimpleNamespace(start=unittest.mock.Mock(return_value=lambda: None))
        with tempfile.TemporaryDirectory() as folder:
            directory = Path(folder)
            switch = desktop_window.InputSwitch(workspace, directory, 42)
            virtual = "Virtual-virtual-xdp-kde-RayLiminal2"
            desktop_window.write_json(directory / "input-side.json", {
                "serial": 0, "side": "glasses", "output": virtual,
            })
            switch.check()
            switch.check()
            self.assertEqual(workspace.start.call_count, 2)
            self.assertEqual(workspace.start.call_args.args[1], {
                "side": "glasses", "pid": 42, "selected": virtual,
            })
            self.assertFalse((directory / "pointer-move.json").exists())

    def test_an_unreadable_state_does_not_end_switching(self):
        workspace = types.SimpleNamespace(start=unittest.mock.Mock(return_value=lambda: None))
        with tempfile.TemporaryDirectory() as folder:
            directory = Path(folder)
            switch = desktop_window.InputSwitch(workspace, directory, 42)
            for state in ("", "{", "[]", "{}", '{"serial": 1}', "null"):
                (directory / "input-side.json").write_text(state)
                self.assertIs(switch.check(), True)
            self.assertEqual(switch.serial, 0)

    def test_follows_the_side_and_remembers_the_app(self):
        started, idle = [], []
        workspace = types.SimpleNamespace(glib=types.SimpleNamespace(Error=FakeGLib.Error, idle_add=idle.append))

        def start(_script, target, receive, name):
            if name == "rayliminal-place":
                started.append("place " + target["side"])
                return lambda: started.append("leave")
            started.append((target["side"], target["resume"], target["pid"]))
            receive({"resume": "{app}" if target["side"] == "desktop" else "", "dx": -900, "dy": 0})
            return lambda: started.append("stopped")

        workspace.start = start
        with tempfile.TemporaryDirectory() as folder:
            directory = Path(folder)
            switch = desktop_window.InputSwitch(workspace, directory, 42)
            self.assertTrue(switch.check())
            for serial, side in ((1, "desktop"), (1, "desktop"), (2, "glasses")):
                desktop_window.write_json(directory / "input-side.json", {"serial": serial, "side": side})
                switch.check()
                switch.check()
                while idle:
                    idle.pop()()
            self.assertEqual(started, ["place glasses", "leave", "place desktop", ("desktop", "", 42), "stopped",
                                       "leave", "place glasses", ("glasses", "{app}", 42), "stopped"])
            self.assertEqual(json.loads((directory / "pointer-move.json").read_text()), {"dx": -900, "dy": 0})
            workspace.start = unittest.mock.Mock(side_effect=RuntimeError("no KWin"))
            desktop_window.write_json(directory / "input-side.json", {"serial": 3, "side": "desktop"})
            with patch.object(desktop_window.sys, "stderr"):
                self.assertTrue(switch.check())
                self.assertTrue(switch.check())
            workspace.start.assert_called_once()


    def test_a_view_that_opens_again_keeps_the_app_for_later(self):
        focus = []

        def start(_script, target, receive, name):
            if name != "rayliminal-place":
                focus.append((target["side"], target["resume"]))
                receive({"resume": "{app}" if len(focus) == 1 else "", "dx": 0, "dy": 0})
            return lambda: None

        workspace = types.SimpleNamespace(start=start, glib=types.SimpleNamespace(Error=FakeGLib.Error, idle_add=lambda _: 1))
        with tempfile.TemporaryDirectory() as folder:
            switch = desktop_window.InputSwitch(workspace, Path(folder), 42)
            for side in ("desktop", "desktop", "glasses"):
                switch.apply(side)
        self.assertEqual(focus, [("desktop", ""), ("desktop", "{app}"), ("glasses", "{app}")])

    def test_the_app_gets_the_keyboard_back_after_everything_was_hidden(self):
        for sides in (("glasses", "hidden", "glasses"), ("glasses", "hidden", "desktop", "glasses")):
            focus = []

            def start(_script, target, receive, name):
                if name != "rayliminal-place":
                    focus.append((target["side"], target["resume"]))
                    receive({"resume": "{app}" if len(focus) == 2 else "{other}", "dx": 0, "dy": 0})
                return lambda: None

            workspace = types.SimpleNamespace(start=start, glib=types.SimpleNamespace(Error=FakeGLib.Error, idle_add=lambda _: 1))
            with tempfile.TemporaryDirectory() as folder:
                switch = desktop_window.InputSwitch(workspace, Path(folder), 42)
                for side in sides:
                    switch.apply(side)
            self.assertEqual(focus[1], ("hidden", ""))
            self.assertEqual(focus[-1], ("glasses", "{app}"))


class ShortcutTests(unittest.TestCase):
    def run_shortcuts(self, *events):
        """The files that the events of the KWin script leave for the app."""
        class FakeWorkspace:
            glib = FakeGLib

            def __init__(self, *_args):
                pass

            def forget_old_shortcut(self):
                pass

            def start(self, *_args):
                return lambda: None

            def watch_geometry(self, _changed):
                return lambda: None

            def call(self, *_args, **_options):
                raise FakeGLib.Error

            def run(self, _script, _target, on_event):
                for event in events:
                    on_event(event)

        portal = types.SimpleNamespace(glib=types.SimpleNamespace(
            Error=FakeGLib.Error, timeout_add=lambda *_args: 1, source_remove=lambda _source: None))
        with tempfile.TemporaryDirectory() as folder, patch.object(kwin_workspace, "Workspace", FakeWorkspace):
            desktop_window.run_shortcuts(portal, Path(folder), 42)
            return sorted(path.name for path in Path(folder).iterdir())

    def test_every_quick_press_reaches_the_app_in_order(self):
        presses = ["maximize", "maximize", "recenter", "follow", "hide", "maximize"] * 5
        files = self.run_shortcuts("ready", *presses)
        self.assertEqual([name.removesuffix(".action").partition("-")[2] for name in files if name.endswith(".action")], presses)

    def test_the_other_events_keep_their_files(self):
        self.assertEqual(self.run_shortcuts("ready", "desktop", "close", "release", "lost"),
                         ["close-request", "output-lost", "release-request", "switch-key.json", "switch-request"])

    def test_keys_do_not_clash(self):
        ours = [kwin_workspace.SWITCH_KEY, kwin_workspace.CLOSE_KEY, kwin_workspace.REMOVE_KEY,
                *(key for _name, _text, key in kwin_workspace.WORKSPACE_KEYS.values())]
        # What Plasma and Spectacle use with Meta+Shift.
        theirs = {"Meta+Shift+" + key for key in ("A", "D", "O", "R", "S", "W", "Y", "Esc", "Tab", "Print", "F11", "F12",
                                                  "Left", "Right", "Up", "Down", "Space")}
        self.assertEqual(len(set(ours) - theirs), 7)


class OutputTests(unittest.TestCase):
    def test_finds_the_monitor_that_was_added(self):
        workspace = kwin_workspace.Workspace.__new__(kwin_workspace.Workspace)
        workspace.portal = types.SimpleNamespace(cancelled=False, closed=False)
        old = ["eDP-1", "Virtual-virtual-xdp-kde-"]
        answers = [old, [*old, "DP-1"], [*old, "DP-1", "Virtual-virtual-xdp-kde--1"]]
        workspace.outputs = lambda: answers.pop(0)
        with patch.object(kwin_workspace.time, "sleep", lambda _seconds: None):
            self.assertEqual(workspace.new_output(old), "Virtual-virtual-xdp-kde--1")


class ScreenNameTests(unittest.TestCase):
    def test_knows_which_plasma_needs_extra_names(self):
        for version, needed in (("kwin 6.6.6\n", True), ("kwin 6.6.90\n", True), ("kwin 6.7.0\n", False),
                                ("kwin 7.0.1\n", False), ("", True)):
            self.assertEqual(panel_host.shares_screen_names(version), needed)

    def test_a_removed_screen_frees_its_number(self):
        def screen(number, managed=True):
            slot = panel_host.DesktopCapture.__new__(panel_host.DesktopCapture)
            slot.number, slot.managed = number, managed
            return slot

        self.assertEqual(panel_host.free_number([]), 1)
        self.assertEqual(panel_host.free_number([screen(1, managed=False), object()]), 1)
        self.assertEqual(panel_host.free_number([screen(1), screen(2)]), 3)
        self.assertEqual(panel_host.free_number([screen(3), screen(2)]), 1)

    def test_an_extra_screen_runs_as_its_own_app(self):
        with tempfile.TemporaryDirectory() as folder, patch.dict(os.environ, {"XDG_DATA_HOME": folder}), \
                patch.object(panel_host.shutil, "which", lambda _name: "/usr/bin/systemd-run"):
            command = panel_host.as_own_app(["python3", "helper"], 2)
            entry = Path(folder) / "applications/RayLiminal2.desktop"
            self.assertIn("NoDisplay=true", entry.read_text())
            unit = next(part for part in command if part.startswith("--unit=")).split("=")[1]
            self.assertEqual(desktop_window.permission_owner(f"0::/user.slice/{unit}.scope"), "RayLiminal2")
            self.assertEqual(command[-2:], ["python3", "helper"])
            self.assertNotIn(unit, panel_host.as_own_app(["python3"], 2)[-2])


class IconTests(unittest.TestCase):
    def test_finds_pictures_godot_can_load(self):
        with tempfile.TemporaryDirectory() as folder:
            icons = Path(folder) / "icons/hicolor/scalable/apps"
            icons.mkdir(parents=True)
            (icons / "kate.svg").touch()
            self.assertEqual(panel_host.find_icon("kate", ["/missing", folder]), str(icons / "kate.svg"))
            self.assertEqual(panel_host.find_icon(str(icons / "kate.svg"), []), str(icons / "kate.svg"))
            self.assertEqual(panel_host.find_icon("other", [folder]), "")
            self.assertEqual(panel_host.find_icon("", [folder]), "")


if __name__ == "__main__":
    unittest.main()
