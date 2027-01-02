#!/usr/bin/env python3
"""Capture one user-selected desktop window through the ScreenCast portal."""

import argparse
import ctypes
import json
import math
import os
from pathlib import Path
import re
import signal
import struct
import sys
import time
import uuid


BUS_NAME = "org.freedesktop.portal.Desktop"
OBJECT = "/org/freedesktop/portal/desktop"
SCREENCAST = "org.freedesktop.portal.ScreenCast"
REMOTE_DESKTOP = "org.freedesktop.portal.RemoteDesktop"
REQUEST = "org.freedesktop.portal.Request"
SESSION = "org.freedesktop.portal.Session"
MONITOR_SOURCE = 1
WINDOW_SOURCE = 2
VIRTUAL_SOURCE = 4
POINTER_DEVICE = 2
KEYBOARD_DEVICE = 1
CURSOR_EMBEDDED = 2
UNICODE_KEYSYM = 0x01000000
SETTLE_SECONDS = 0.5
FRAME_HEADER = struct.Struct("<IIIII")
PERSIST_UNTIL_REVOKED = 2
PERMISSION_BUS = "org.freedesktop.impl.portal.PermissionStore"
PERMISSION_PATH = "/org/freedesktop/impl/portal/PermissionStore"
PERMISSION_TABLE = "kde-authorized"
PERMISSION_RESOURCE = "remote-desktop"
RESTORE_SECONDS = 3
RECONNECT_SECONDS = 0.5
PORTAL_SIZE = (1920, 1080)
PERMISSION_NOTICE = ("KDE asks once if RayLiminal may control the pointer and keyboard. The question opens on "
                     "your desktop. Allow it and leave the checkbox selected.")
EXTRA_NOTICE = ("KDE asks once for each extra screen, because it treats them as separate apps. The question opens on "
                "your desktop. Allow it and leave the checkbox selected.")
PERMISSION_EXPIRED = "The saved KDE permission is no longer valid. Answer the KDE question on your desktop."


def load_runtime():
    try:
        import gi

        gi.require_version("Gst", "1.0")
        from gi.repository import Gio, GLib, Gst
    except (ImportError, ValueError) as error:
        raise RuntimeError("Desktop window capture requires PyGObject and GStreamer. "
                           "Open Setup and install the required components.") from error
    Gst.init(None)
    missing = [name for name in ("pipewiresrc", "videoconvert", "videoscale", "appsink")
               if Gst.ElementFactory.find(name) is None]
    if missing:
        raise RuntimeError("Missing GStreamer plugins: " + ", ".join(missing)
                           + ". Open Setup and install the required components.")
    return Gio, GLib, Gst


def permission_owner(cgroup):
    """Name the app the portal grants a permission to: the systemd unit without its random part."""
    unit = cgroup.strip().splitlines()[-1].rsplit("/", 1)[-1] if cgroup.strip() else ""
    match = (re.match(r"app-(.+)-[^-]+\.scope$", unit)
             or re.match(r"app-([^@]+)(?:@.*)?\.service$", unit))
    return match[1] if match else ""


def permission_store(gio, glib, method, signature, args):
    bus = gio.bus_get_sync(gio.BusType.SESSION, None)
    return bus.call_sync(PERMISSION_BUS, PERMISSION_PATH, PERMISSION_BUS, method,
                         glib.Variant(signature, args), None, gio.DBusCallFlags.NONE, 3000, None)


def authorize_screen(gio, glib, owner):
    if not re.fullmatch(r"RayLiminalScreen[1-9][0-9]*", owner):
        raise RuntimeError("KDE could not identify the RayLiminal screen helper.")
    permission_store(gio, glib, "SetPermission", "(sbssas)",
                     (PERMISSION_TABLE, True, PERMISSION_RESOURCE, owner, ["yes"]))


def revoke_screen_permissions(gio, glib):
    try:
        approvals, _data = permission_store(gio, glib, "Lookup", "(ss)",
                                            (PERMISSION_TABLE, PERMISSION_RESOURCE)).unpack()
    except glib.Error as error:
        if gio.DBusError.get_remote_error(error) == "org.freedesktop.portal.Error.NotFound":
            return
        raise
    for owner in approvals:
        if re.fullmatch(r"RayLiminalScreen[1-9][0-9]*", owner):
            permission_store(gio, glib, "DeletePermission", "(sss)",
                             (PERMISSION_TABLE, PERMISSION_RESOURCE, owner))


def keymap_keysym(keysym):
    """KDE looks for the exact number in the keyboard layout, where most letters have an older one than Unicode's."""
    if keysym <= UNICODE_KEYSYM:
        return keysym
    try:
        convert = ctypes.CDLL("libxkbcommon.so.0").xkb_utf32_to_keysym
    except (OSError, AttributeError):
        return keysym
    convert.argtypes, convert.restype = (ctypes.c_uint32,), ctypes.c_uint32
    return convert(keysym - UNICODE_KEYSYM) or keysym


class SavedPermission:
    """Keep the portal's single-use restore token between sessions."""

    def __init__(self, path):
        self.path = path
        try:
            self.owner = permission_owner(Path("/proc/self/cgroup").read_text())
        except OSError:
            self.owner = ""

    def tokens(self):
        try:
            tokens = json.loads(self.path.read_text())
        except (OSError, ValueError):
            return {}
        return tokens if isinstance(tokens, dict) else {}

    def token(self):
        token = self.tokens().get(self.owner)
        return token if isinstance(token, str) else ""

    def save(self, token):
        tokens = self.tokens()
        tokens.pop(self.owner, None)
        if token:
            tokens[self.owner] = token
        pending = self.path.with_suffix(".tmp")
        try:
            with open(pending, "w", opener=lambda path, flags: os.open(path, flags, 0o600)) as file:
                json.dump(tokens, file)
            pending.replace(self.path)
        except OSError as error:
            # The screen still opens. KDE asks again next time.
            print(f"Could not save the KDE permission: {error}", file=sys.stderr)


class ScreenCast:
    def __init__(self, gio, glib, interactive=False, monitor=False, permission=None, parent_window=""):
        self.gio, self.glib = gio, glib
        self.bus = gio.bus_get_sync(gio.BusType.SESSION, None)
        self.session = None
        self.stream_size = self.first_size = None
        self.devices = 0
        self.interactive = interactive
        self.permission = permission
        self.parent_window = parent_window
        self.preauthorized = False
        self.notice = PERMISSION_NOTICE
        self.report = lambda _message: None
        self.source = VIRTUAL_SOURCE if interactive else MONITOR_SOURCE if monitor else WINDOW_SOURCE
        self.closed_subscription = None
        self.closed = False
        self.cancelled = False
        self.waiter = None
        self.signal_source = glib.unix_signal_add(glib.PRIORITY_DEFAULT, signal.SIGTERM, self.cancel, None)

    def cancel(self, _user_data):
        self.cancelled = True
        self.signal_source = None
        if self.waiter:
            self.waiter.quit()
        return self.glib.SOURCE_REMOVE

    def end_with(self, worker):
        """Stop when the process that started this helper is gone. If that was killed, it could not tell us."""
        def check():
            # Not the parent at our start: it can already be another one.
            if os.getppid() == worker:
                return self.glib.SOURCE_CONTINUE
            return self.cancel(None)

        if check():
            self.glib.timeout_add_seconds(1, check)

    def call(self, interface, method, parameters, signature=None, path=OBJECT):
        value_type = self.glib.VariantType.new(signature) if signature else None
        return self.bus.call_sync(BUS_NAME, path, interface, method, parameters,
                                  value_type, self.gio.DBusCallFlags.NONE, 5000, None)

    def request(self, interface, method, signature, arguments, options, slow_message=None):
        if self.cancelled:
            raise RuntimeError("Desktop window selection cancelled.")
        variant = self.glib.Variant
        options = {**options, "handle_token": variant("s", "r" + uuid.uuid4().hex)}
        loop = self.glib.MainLoop()
        self.waiter = loop
        response = None
        path = None

        def on_response(_bus, _sender, request_path, _interface, _signal, parameters):
            nonlocal response
            if request_path == path:
                response = parameters.unpack()
                loop.quit()

        def on_timeout():
            loop.quit()
            return self.glib.SOURCE_CONTINUE

        subscription = self.bus.signal_subscribe(
            BUS_NAME, REQUEST, "Response", None, None,
            self.gio.DBusSignalFlags.NONE, on_response,
        )
        def on_slow():
            self.report(slow_message)
            return self.glib.SOURCE_CONTINUE

        timeout = self.glib.timeout_add_seconds(120, on_timeout)
        slow = self.glib.timeout_add_seconds(RESTORE_SECONDS, on_slow) if slow_message else None
        try:
            path, = self.call(interface, method, variant(signature, (*arguments, options)), "(o)").unpack()
            loop.run()
            if response is None:
                try:
                    self.call(REQUEST, "Close", None, path=path)
                except self.glib.Error:
                    pass
                if self.closed and not self.cancelled:
                    raise RuntimeError("The desktop ended the sharing request.")
                reason = "cancelled" if self.cancelled else "timed out"
                raise RuntimeError(f"Desktop window selection {reason}.")
            code, results = response
            if code == 1:
                raise RuntimeError("KDE permission was not granted. Add the screen again to retry."
                                   if self.interactive else "Desktop window selection cancelled.")
            if code != 0:
                raise RuntimeError("The desktop portal could not share the window.")
            return results
        finally:
            self.waiter = None
            self.glib.source_remove(timeout)
            if slow is not None:
                self.glib.source_remove(slow)
            self.bus.signal_unsubscribe(subscription)

    def can_persist(self):
        # RemoteDesktop accepts persist_mode and restore_token from version 2.
        if not self.interactive or self.permission is None or self.preauthorized:
            return False
        try:
            version, = self.call("org.freedesktop.DBus.Properties", "Get",
                                 self.glib.Variant("(ss)", (REMOTE_DESKTOP, "version")), "(v)").unpack()
        except self.glib.Error:
            return False
        return version >= 2

    def open(self):
        variant = self.glib.Variant
        try:
            properties, = self.call("org.freedesktop.DBus.Properties", "GetAll",
                                    variant("(s)", (SCREENCAST,)), "(a{sv})").unpack()
        except self.glib.Error as error:
            if self.gio.DBusError.get_remote_error(error) not in {
                "org.freedesktop.DBus.Error.InvalidArgs",
                "org.freedesktop.DBus.Error.UnknownInterface",
                "org.freedesktop.DBus.Error.ServiceUnknown",
            }:
                raise
            raise RuntimeError("Window sharing is unavailable. On Kubuntu, log into Plasma (Wayland) "
                               "with xdg-desktop-portal-kde installed.") from error
        source = self.source
        if not properties.get("AvailableSourceTypes", 0) & source:
            raise RuntimeError("The desktop portal does not offer the requested source. On Kubuntu, use Plasma (Wayland).")
        interface = REMOTE_DESKTOP if self.interactive else SCREENCAST
        persist = self.can_persist()
        token = self.permission.token() if persist else ""
        if self.interactive and not token and not self.preauthorized:
            self.report(self.notice)
        result = self.request(interface, "CreateSession", "(a{sv})", (),
                              {"session_handle_token": variant("s", "s" + uuid.uuid4().hex)})
        self.session = result["session_handle"]
        self.closed_subscription = self.bus.signal_subscribe(
            BUS_NAME, SESSION, "Closed", self.session, None,
            self.gio.DBusSignalFlags.NONE, self.on_closed,
        )
        if self.interactive:
            access = {"types": variant("u", POINTER_DEVICE | KEYBOARD_DEVICE)}
            if persist:
                access["persist_mode"] = variant("u", PERSIST_UNTIL_REVOKED)
            if token:
                access["restore_token"] = variant("s", token)
                # The portal invalidates a token as soon as it is used. Start returns the next one.
                self.permission.save("")
            self.request(REMOTE_DESKTOP, "SelectDevices", "(oa{sv})", (self.session,), access)
        selection = {"types": variant("u", source), "multiple": variant("b", False)}
        if not self.interactive and properties.get("AvailableCursorModes", 0) & CURSOR_EMBEDDED:
            selection["cursor_mode"] = variant("u", CURSOR_EMBEDDED)
        self.request(SCREENCAST, "SelectSources", "(oa{sv})", (self.session,), selection)
        result = self.request(interface, "Start", "(osa{sv})", (self.session, self.parent_window), {},
                              PERMISSION_EXPIRED if token else None)
        if persist:
            self.permission.save(result.get("restore_token", ""))
        streams = result.get("streams", [])
        default_source = None if self.interactive else source
        if len(streams) != 1 or streams[0][1].get("source_type", default_source) != source:
            raise RuntimeError("The desktop portal did not return the requested window or virtual monitor.")
        self.devices = result.get("devices", 0)
        self.stream_size = self.first_size = streams[0][1].get("logical_size", streams[0][1].get("size"))
        if self.interactive:
            if not self.devices & POINTER_DEVICE:
                raise RuntimeError("Pointer access was not granted for the virtual monitor.")
        return streams[0][0]

    def remote(self):
        """Open a new connection to PipeWire for the shared stream."""
        reply, fds = self.bus.call_with_unix_fd_list_sync(
            BUS_NAME, OBJECT, SCREENCAST, "OpenPipeWireRemote",
            self.glib.Variant("(oa{sv})", (self.session, {})), self.glib.VariantType.new("(h)"),
            self.gio.DBusCallFlags.NONE, 5000, None, None,
        )
        return fds.get(reply.unpack()[0])

    def forward_input(self, node, capture_size, request):
        variant = self.glib.Variant
        args = (self.session, {})
        if request["action"] == "portal_key":
            if not self.devices & KEYBOARD_DEVICE:
                return
            keysym = keymap_keysym(int(request["keysym"]))
            for state in (1, 0):
                self.call(REMOTE_DESKTOP, "NotifyKeyboardKeysym", variant("(oa{sv}iu)", (*args, keysym, state)))
            return
        if request["action"] == "portal_motion":
            self.call(REMOTE_DESKTOP, "NotifyPointerMotion",
                      variant("(oa{sv}dd)", (*args, float(request["dx"]), float(request["dy"]))))
            return
        width, height = self.stream_size or capture_size
        x, y = request["xy"][0] * width, request["xy"][1] * height
        # The portal only accepts positions inside the size that the monitor had at the start.
        limit = self.first_size or (width, height)
        near = min(x, limit[0] - 1), min(y, limit[1] - 1)
        self.call(REMOTE_DESKTOP, "NotifyPointerMotionAbsolute", variant("(oa{sv}udd)", (*args, node, *near)))
        if near != (x, y):
            self.call(REMOTE_DESKTOP, "NotifyPointerMotion",
                      variant("(oa{sv}dd)", (*args, x - near[0], y - near[1])))
        button = int(request["button"])
        pressed = bool(request["pressed"])
        if button in (1, 2, 3):
            linux_button = {1: 272, 2: 273, 3: 274}[button]
            self.call(REMOTE_DESKTOP, "NotifyPointerButton",
                      variant("(oa{sv}iu)", (*args, linux_button, int(pressed))))
        elif button in (4, 5) and pressed:
            self.call(REMOTE_DESKTOP, "NotifyPointerAxisDiscrete",
                      variant("(oa{sv}ui)", (*args, 0, -1 if button == 4 else 1)))

    def on_closed(self, *_args):
        self.closed = True
        if self.waiter:
            self.waiter.quit()

    def close(self):
        if self.signal_source is not None:
            self.glib.source_remove(self.signal_source)
        if self.closed_subscription is not None:
            self.bus.signal_unsubscribe(self.closed_subscription)
        if self.session and not self.closed:
            try:
                self.call(SESSION, "Close", None, path=self.session)
            except self.glib.Error:
                pass


def frame_size(chosen, received):
    """Keep the received shape. The chosen size only limits the number of pixels."""
    scale = min(1.0, math.sqrt(chosen[0] * chosen[1] / (received[0] * received[1])))
    return max(1, round(received[0] * scale)), max(1, round(received[1] * scale))


def request_size(chosen, monitor):
    """The stream size to ask KWin for.

    Plasma 6.8 and newer give a virtual monitor the size that the stream asks for. If the monitor is
    rotated, the picture is squeezed into that size, so then ask for the size the monitor has.
    Plasma 6.6 keeps the monitor's own size and also squeezes the picture of a rotated one.
    """
    if abs(chosen[0] * monitor[1] / (chosen[1] * monitor[0]) - 1) < 0.01:
        return chosen
    for width, height in (chosen, PORTAL_SIZE):
        for size in ((width, height), (height, width)):
            # A fractional scale can round the reported size by a pixel or two.
            if abs(size[0] - monitor[0]) <= 2 and abs(size[1] - monitor[1]) <= 2:
                return size
    return monitor


class VirtualMonitor:
    """Keep the stream in the shape of our own Plasma virtual monitor."""

    def __init__(self, portal, workspace, output, chosen):
        self.portal, self.workspace, self.output, self.chosen = portal, workspace, output, chosen
        self.pixels = None
        self.scale = 1.0
        self.requested = chosen
        self.turning = None
        self.rotated = False
        self.stop = workspace.watch_size(output, self.resized)

    def resized(self, state):
        width, height = round(state["width"]), round(state["height"])
        if width <= 0 or height <= 0:
            return
        self.portal.stream_size = (width, height)
        self.pixels = (round(width * state["scale"]), round(height * state["scale"]))
        self.scale = state["scale"]
        if self.turning:
            if not self.has_chosen_shape():
                return
            self.turning = None
        self.requested = request_size(self.chosen, self.pixels)

    def has_chosen_shape(self):
        return (self.pixels[1] > self.pixels[0]) == (self.chosen[1] > self.chosen[0])

    def turn(self, portrait):
        """Make the monitor tall or wide. The windows on it lay themselves out again."""
        self.chosen = tuple(sorted(self.chosen, reverse=not portrait))
        if self.pixels and not self.has_chosen_shape():
            # Rotating works on every Plasma version, also where a virtual monitor has one fixed size.
            self.turning = time.monotonic() + 4
            self.rotate(not self.rotated)

    def rotate(self, rotated):
        self.rotated = rotated
        self.workspace.reset_output(self.output, "right" if rotated else "none")

    def check_turn(self):
        if self.turning and time.monotonic() >= self.turning:
            self.turning = None
            if not self.has_chosen_shape():
                self.chosen = self.chosen[::-1]
                self.rotate(not self.rotated)
                self.portal.report("This screen could not be turned.")

    def close(self):
        self.stop()
        if self.rotated:
            # Plasma would remember it for the next virtual monitor.
            self.rotate(False)

    def is_ready(self):
        return self.requested == self.chosen and self.scale == 1

    def wait(self, condition, seconds):
        context = self.portal.glib.MainContext.default()
        deadline = time.monotonic() + seconds
        while not condition() and time.monotonic() < deadline and not (self.portal.cancelled or self.portal.closed):
            if not context.iteration(False):
                time.sleep(0.01)

    def prepare(self):
        self.wait(lambda: self.pixels, 3)
        if self.pixels and not self.is_ready():
            self.workspace.reset_output(self.output)
            self.wait(self.is_ready, 2)


class PipeWireRate:
    """Sample source buffers before conversion, pacing, or Godot's texture import."""

    def __init__(self, path):
        self.path = path
        self.reset()

    def reset(self):
        self.sequence = None
        self.frames = self.last_frames = 0
        self.last_sample = time.monotonic()

    def record(self, sequence):
        if sequence == 2**64 - 1:  # GST_BUFFER_OFFSET_NONE
            sequence = None
        if sequence is None or sequence != self.sequence:
            self.frames += 1
        self.sequence = sequence

    def attach(self, pipeline, gst):
        self.reset()

        def count(_pad, info):
            buffer = info.get_buffer()
            if buffer is not None and not buffer.has_flags(gst.BufferFlags.CORRUPTED):
                self.record(buffer.offset)
            return gst.PadProbeReturn.OK

        pipeline.get_by_name("pipewire").get_static_pad("src").add_probe(gst.PadProbeType.BUFFER, count)

    def sample(self):
        now = time.monotonic()
        elapsed = now - self.last_sample
        if elapsed < 1:
            return
        frames = self.frames
        fps = round((frames - self.last_frames) / elapsed)
        self.last_frames, self.last_sample = frames, now
        try:
            write_json(self.path, fps)
        except OSError:
            pass  # A telemetry file must not bring down capture.


class Stream:
    """The picture of a shared source.

    KWin 6.6 stops sending pictures when the size of a virtual monitor changes while the stream runs.
    A new connection to the same stream works, so make one after every change.
    """

    def __init__(self, portal, gst, node, width, height, monitor=None, rate=None):
        self.portal, self.gst, self.node, self.monitor = portal, gst, node, monitor
        self.width, self.height = width, height
        self.rate = rate
        self.pipeline = self.fd = None
        self.tries = 0
        try:
            self.connect()
        except Exception:
            self.close()
            raise

    def connect(self):
        self.close()
        self.fd = self.portal.remote()
        self.pipeline, self.sink = frame_pipeline(
            self.gst, f"pipewiresrc name=pipewire fd={self.fd} path={self.node}", self.width, self.height)
        if self.rate is not None:
            self.rate.attach(self.pipeline, self.gst)
        self.source = self.pipeline.get_by_name("source")
        self.bus = self.pipeline.get_bus()
        self.pixels = self.monitor and self.monitor.pixels
        self.fits = not self.monitor
        self.started = time.monotonic()
        if self.monitor:
            # Older Plasma versions have one fixed size, so any other size must stay possible.
            self.source.set_property("caps", self.gst.Caps.from_string(
                "video/x-raw,width=%d,height=%d;video/x-raw" % self.monitor.requested))
        if self.pipeline.set_state(self.gst.State.PLAYING) == self.gst.StateChangeReturn.FAILURE:
            raise RuntimeError("Could not start the PipeWire window stream.")

    def check(self):
        """Connect again after the monitor changed, or if the picture still has the old shape."""
        if not self.monitor or self.monitor.turning:
            return
        if self.monitor.pixels != self.pixels:
            self.tries = 0
            self.connect()
        elif not self.fits and self.tries < 4 and time.monotonic() - self.started > RECONNECT_SECONDS:
            self.tries += 1
            self.connect()

    def accept(self, picture):
        """Whether to show this picture. One in the old shape was drawn before the change."""
        size = self.monitor and self.monitor.pixels
        self.fits = not size or abs(picture[0] * size[1] / (picture[1] * size[0]) - 1) < 0.01
        return self.fits or self.tries >= 4

    def close(self):
        if self.pipeline:
            self.pipeline.set_state(self.gst.State.NULL)
        if self.fd is not None:
            os.close(self.fd)
        self.pipeline = self.fd = None


def frame_pipeline(gst, source, width, height):
    """Pass on frames as they arrive, with no more pixels than chosen."""
    # Scale the source first so color conversion only touches the delivered pixels.
    pipeline = gst.parse_launch(
        f"{source} ! capsfilter name=source caps=video/x-raw ! videoscale add-borders=false ! videoconvert ! "
        "capsfilter name=panel caps=video/x-raw,format=RGBA ! "
        "appsink name=frames max-buffers=1 drop=true sync=false"
    )
    panel = pipeline.get_by_name("panel")

    size = None

    def follow_size(pad, _info):
        # This runs in the stream's own thread before a frame continues, so no frame is ever stretched.
        nonlocal size
        wanted = frame_size((width, height), caps_size(pad.get_current_caps()))
        if wanted != size:
            size = wanted
            panel.set_property("caps", gst.Caps.from_string(
                "video/x-raw,format=RGBA,pixel-aspect-ratio=1/1,width=%d,height=%d" % size))
        return gst.PadProbeReturn.OK

    pipeline.get_by_name("source").get_static_pad("src").add_probe(gst.PadProbeType.BUFFER, follow_size)
    return pipeline, pipeline.get_by_name("frames")


def caps_size(caps):
    if caps is None:
        return None
    structure = caps.get_structure(0)
    return structure.get_value("width"), structure.get_value("height")


def write_json(path, value):
    pending = path.with_suffix(".tmp")
    pending.write_text(json.dumps(value))
    pending.replace(path)


def write_status(directory, message):
    write_json(directory / "app-status.json", message)


def capture(portal, gst, directory, width, height, screen=False, fps=60, frame_path=None, parent=0, gpu_socket=None):
    from panel_host import FramePacer, take_json_request

    workspace = monitor = None
    if screen:
        from kwin_workspace import Workspace

        workspace = Workspace(portal, directory)
        portal.report = lambda message: write_status(directory, message)
        previous_outputs = workspace.outputs()
    node = portal.open()
    stream = None

    frame_path = frame_path or directory / "frame.rgba"
    rate = PipeWireRate(frame_path.with_name(frame_path.stem + "-pipewire-fps.json"))
    restart_request = directory / "restart-capture"
    restarting = False

    def restart_requested():
        nonlocal restarting
        if not workspace or not restart_request.exists():
            return False
        restart_request.unlink(missing_ok=True)
        restarting = True
        write_status(directory, "Restarting capture…")
        return True

    def report_restart_failure(error):
        print(f"Capture restart failed: {error}", file=sys.stderr)
        write_status(directory, "Could not restart capture. Use Restart capture to try again.")

    def forward_pending_input():
        for path in sorted(directory.glob("*.input")):
            try:
                request = take_json_request(path)
                if request is not None:
                    portal.forward_input(node, (width, height), request)
            except (OSError, ValueError, TypeError, KeyError, portal.glib.Error) as error:
                print(f"Desktop input failed: {error}", file=sys.stderr)

    try:
        if workspace:
            owner = portal.permission.owner if getattr(portal, "permission", None) else ""
            output = workspace.new_output(previous_outputs, owner)
            (directory / "monitor-name").write_text(output)
            monitor = VirtualMonitor(portal, workspace, output, (width, height))
            monitor.prepare()
        if gpu_socket:
            from gpu_capture import stream as gpu_stream

            ready = directory / "gpu-ready"
            if workspace:
                (directory / "managed-ready").touch()
            def gpu_started():
                nonlocal restarting
                ready.touch()
                print("GPU capture active (PipeWire DMA-BUF).", file=sys.stderr)
                if restarting:
                    write_status(directory, "Capture restarted.")
                    restarting = False

            size = monitor and monitor.pixels
            changed_at = None

            def mode_changed():
                nonlocal size, changed_at
                size = size or (monitor and monitor.pixels)
                # A new scale can round the size by a pixel or two, and KWin reports the two one after the other.
                if size and any(abs(now - before) > 2 for now, before in zip(monitor.pixels, size)):
                    changed_at = changed_at or time.monotonic()
                    if time.monotonic() - changed_at > SETTLE_SECONDS:
                        # Turned in KDE's own settings. KWin may send no more pictures on this connection.
                        print("Switching to CPU capture because the monitor changed.", file=sys.stderr)
                        return True
                else:
                    changed_at = None
                for filename in ("turn.json", "resolution.json"):
                    if (directory / filename).exists():
                        print(f"Switching to CPU capture to apply {filename}.", file=sys.stderr)
                        return True
                return False

            try:
                gpu_stream(portal, gst, gpu_socket, node=node, fps=fps, on_frame=gpu_started,
                           stop_when=mode_changed, service_input=forward_pending_input if workspace else None,
                           restart_when=restart_requested, rate=rate)
            except (RuntimeError, ValueError, TypeError, ImportError, OSError, struct.error, portal.glib.Error) as error:
                print(f"GPU capture unavailable. Falling back to CPU capture: {error}", file=sys.stderr)
            finally:
                ready.unlink(missing_ok=True)
            if portal.closed or portal.cancelled:
                return
        try:
            stream = Stream(portal, gst, node, width, height, monitor, rate)
        except (RuntimeError, OSError, portal.glib.Error) as error:
            if not restarting:
                raise
            report_restart_failure(error)
        events = gst.MessageType.ERROR | gst.MessageType.EOS
        context = portal.glib.MainContext.default()
        sequence = 0
        # KWin always draws the whole virtual monitor into the stream. If the stream keeps another shape,
        # the picture arrives squeezed, and showing it in the shape of the monitor undoes that.
        pixels = picture = None
        shown = False
        first_frame_deadline = time.monotonic() + 15
        pending = frame_path.with_suffix(".tmp")
        pacer = FramePacer(fps)
        turn_request = directory / "turn.json"
        resolution_request = directory / "resolution.json"
        sizes = None
        if workspace:
            (directory / "managed-ready").touch()
        while not portal.cancelled and not portal.closed:
            while context.pending():
                context.iteration(False)
            if portal.closed or portal.cancelled:
                break
            if restart_requested():
                if stream:
                    stream.close()
                stream = None
                pixels = picture = None
                first_frame_deadline = time.monotonic() + 15
                try:
                    stream = Stream(portal, gst, node, width, height, monitor, rate)
                except (RuntimeError, OSError, portal.glib.Error) as error:
                    report_restart_failure(error)
            if stream is None:
                forward_pending_input()
                time.sleep(0.05)
                continue
            event = stream.bus.pop_filtered(events)
            if event:
                error = "The PipeWire stream ended."
                if event.type == gst.MessageType.ERROR:
                    detail, _ = event.parse_error()
                    error = detail.message
                if restarting:
                    stream.close()
                    stream = None
                    report_restart_failure(error)
                    continue
                if event.type == gst.MessageType.ERROR:
                    raise RuntimeError("Window capture failed: " + error)
                break
            if resolution_request.exists():
                new_size = tuple(take_json_request(resolution_request)["size"])
                if new_size != (width, height):
                    width, height = new_size
                    stream.width, stream.height = new_size
                    if monitor:
                        monitor.chosen = tuple(sorted(new_size, reverse=monitor.chosen[0] > monitor.chosen[1]))
                        if monitor.pixels:
                            monitor.requested = request_size(monitor.chosen, monitor.pixels)
                    stream.tries = 0
                    stream.connect()
            if monitor:
                if turn_request.exists():
                    monitor.turn(take_json_request(turn_request)["portrait"])
                monitor.check_turn()
                stream.check()
            if workspace:
                forward_pending_input()
            rate.sample()
            # The sink always holds the newest frame, so pacing here never loses the last one.
            wait = pacer.wait(time.monotonic())
            if wait > 0:
                time.sleep(min(wait, 0.01))
                continue
            if picture is None and time.monotonic() >= first_frame_deadline:
                error = "The desktop portal approved sharing, but no usable frames arrived."
                if not restarting:
                    raise RuntimeError(error)
                stream.close()
                stream = None
                report_restart_failure(error)
                continue
            sample = stream.sink.emit("try-pull-sample", 50 * gst.MSECOND)
            if sample:
                pacer.accept(time.monotonic())
                size = caps_size(sample.get_caps())
                if (monitor and monitor.turning) or not stream.accept(size):
                    continue
                buffer = sample.get_buffer()
                picture = size
                if buffer.get_size() != picture[0] * picture[1] * 4:
                    raise RuntimeError("Unexpected PipeWire window frame size.")
                pixels = buffer.extract_dup(0, buffer.get_size())
                shown = False
            if pixels is None or shown:
                continue
            shown = True
            shape = (monitor and monitor.pixels) or picture
            delivered = {"stream": caps_size(stream.source.get_static_pad("src").get_current_caps()), "monitor": monitor and portal.stream_size}
            if delivered != sizes:
                sizes = delivered
                write_json(directory / "sizes.json", sizes)
            sequence = (sequence % 0xFFFFFFFF) + 1
            with pending.open("wb") as frame:
                frame.write(FRAME_HEADER.pack(sequence, *picture, *shape))
                frame.write(pixels)
            pending.replace(frame_path)
            if restarting:
                write_status(directory, "Capture restarted.")
                restarting = False
    finally:
        if monitor:
            workspace.clear(output, parent)
            monitor.close()
        if stream:
            stream.close()
        rate.path.unlink(missing_ok=True)


def key_label(keys):
    """Name the first shortcut that KDE reports. The numbers are Qt key codes."""
    code = next((key for key in keys if key), 0)
    key = code & 0x01FFFFFF
    names = {0x01000000: "Esc", 0x01000001: "Tab", 0x01000003: "Backspace", 0x01000004: "Return", 0x20: "Space",
             0x01000006: "Ins", 0x01000007: "Del", 0x01000010: "Home", 0x01000011: "End", 0x01000012: "Left",
             0x01000013: "Up", 0x01000014: "Right", 0x01000015: "Down", 0x01000016: "PgUp", 0x01000017: "PgDown"}
    name = names.get(key) or (f"F{key - 0x0100002F}" if 0x01000030 <= key < 0x01000053
                              else chr(key) if 0x20 < key < 0x7F else "")
    modifiers = ((0x10000000, "Meta"), (0x04000000, "Ctrl"), (0x08000000, "Alt"), (0x02000000, "Shift"))
    return "+".join([label for mask, label in modifiers if code & mask] + [name]) if name else ""


class InputSwitch:
    """Move keyboard and pointer when the glasses view says which side has them now."""

    def __init__(self, workspace, directory, parent):
        self.workspace, self.directory, self.parent = workspace, directory, parent
        self.serial = 0
        self.pending = None
        self.resume = ""
        self.selected_output = ""
        self.side = None
        self.place = None
        self.place_windows("glasses")

    def check(self):
        try:
            state = json.loads((self.directory / "input-side.json").read_text())
            serial, side, output = state["serial"], state["side"], state.get("output", "")
        except (OSError, ValueError, TypeError, KeyError, AttributeError):
            # Returning anything else would end the timer, and with it all switching.
            return True
        changed_output = output != self.selected_output
        self.selected_output = output
        if serial != self.serial:
            # The effect lets go of the pointer within a frame or two. Move it only after that.
            self.serial, self.pending = serial, side
        elif self.pending:
            side, self.pending = self.pending, None
            try:
                self.apply(side)
            except (OSError, RuntimeError, self.workspace.glib.Error) as error:
                print(f"Switching keyboard and mouse failed: {error}", file=sys.stderr)
        elif changed_output and self.side == "glasses":
            try:
                self.place_windows(self.side)
            except (OSError, RuntimeError, self.workspace.glib.Error) as error:
                print(f"Updating the launcher screen failed: {error}", file=sys.stderr)
        return True

    def place_windows(self, side):
        """Open the launcher and new windows on the side that has keyboard and mouse. None ends it."""
        from kwin_workspace import PLACE_WINDOWS

        if self.place:
            self.place()
            self.place = None
        self.side = side
        self.place = self.workspace.start(PLACE_WINDOWS, {"side": side, "pid": self.parent,
                                                          "selected": self.selected_output},
                                          lambda _result: None, "rayliminal-place") if side else None

    def apply(self, side):
        from kwin_workspace import FOCUS

        # The view can open again while keyboard and mouse stay on the desktop.
        # While everything is hidden, the view itself has the keyboard. The app from before must get it back.
        left_app = side != "glasses" and self.side not in {side, "hidden"}
        self.place_windows(side)

        def receive(result):
            if left_app:
                self.resume = result["resume"]
            if result["dx"] or result["dy"]:
                write_json(self.directory / "pointer-move.json", {"dx": result["dx"], "dy": result["dy"]})
            self.workspace.glib.idle_add(finish)

        def finish():
            stop()
            return False

        stop = self.workspace.start(FOCUS, {"side": side, "pid": self.parent,
                                            "resume": self.resume}, receive, "rayliminal-input-" + side)

    def key(self):
        """The shortcut can be changed in KDE's settings, so ask for the current one."""
        from kwin_workspace import SWITCH_ACTION, SWITCH_KEY

        try:
            keys, = self.workspace.call(
                "/kglobalaccel", "org.kde.KGlobalAccel", "shortcut",
                self.workspace.glib.Variant("(as)", (["kwin", SWITCH_ACTION, "KWin", SWITCH_ACTION],)), "(ai)",
                service="org.kde.kglobalaccel").unpack()
            return key_label(keys)
        except self.workspace.glib.Error:
            return SWITCH_KEY


class ScreenArranger:
    """Keep KDE's display layout like the one in the glasses, so windows and the mouse cross where they look adjacent."""

    SETTLE_SECONDS = 5  # After that, a change made in KDE's own display settings stays.

    def __init__(self, workspace, directory):
        self.workspace, self.path = workspace, directory / "arrangement.json"
        self.outputs = []
        self.wanted = None
        self.tries = 0
        self.until = self.next_try = 0
        self.stop = workspace.watch_geometry(self.receive)

    def receive(self, outputs):
        self.outputs = outputs

    def target(self, panels):
        from kwin_workspace import VIRTUAL_PREFIX, arrange

        virtual = {output["name"]: output for output in self.outputs if output["name"].startswith(VIRTUAL_PREFIX)}
        normal = [output for output in self.outputs if output["name"] not in virtual]
        # While a screen is being added or removed, the two lists differ.
        if not panels or not normal or sorted(virtual) != sorted(panel["output"] for panel in panels):
            return None
        last = max(normal, key=lambda output: output["x"] + output["width"])
        sizes = {name: (output["width"], output["height"]) for name, output in virtual.items()}
        return arrange(panels, sizes, (last["x"] + last["width"], last["y"]))

    def check(self):
        try:
            wanted = self.target(json.loads(self.path.read_text()))
        except (OSError, ValueError, TypeError, KeyError, ZeroDivisionError):
            return
        now = time.monotonic()
        if wanted != self.wanted:
            self.wanted, self.tries = wanted, 0
            self.until, self.next_try = now + self.SETTLE_SECONDS, now
        if not wanted or self.tries >= 3 or not self.next_try <= now < self.until:
            return
        current = {output["name"]: (output["x"], output["y"]) for output in self.outputs}
        if any(current[name] != place for name, place in wanted.items()):
            self.tries += 1
            self.workspace.move_outputs(wanted)
            self.next_try = time.monotonic() + 1


def run_shortcuts(portal, directory, parent):
    from kwin_workspace import SHORTCUTS, WORKSPACE_KEYS, Workspace

    workspace = Workspace(portal, directory)
    workspace.forget_old_shortcut()
    switch = InputSwitch(workspace, directory, parent)
    def on_event(event):
        if event == "ready":
            (directory / "release-ready").touch()
            write_json(directory / "switch-key.json", switch.key())
        elif event in {"desktop", "glasses"}:
            write_json(directory / "switch-request", event)
        elif event in WORKSPACE_KEYS:
            # Each press has its own file, in order, so that quick ones neither get lost nor run twice.
            (directory / f"{time.monotonic_ns():020}-{event}.action").touch()
        elif event == "close":
            (directory / "close-request").touch()
        elif event == "lost":
            (directory / "output-lost").touch()
        elif event == "release":
            (directory / "release-request").touch()
        elif event == "unavailable":
            portal.cancel(None)

    arranger = None
    try:
        arranger = ScreenArranger(workspace, directory)
    except (RuntimeError, portal.glib.Error) as error:
        print(f"Matching the KDE display layout failed: {error}", file=sys.stderr)

    def check():
        if arranger:
            arranger.check()
        return switch.check()

    timer = portal.glib.timeout_add(100, check)
    try:
        workspace.run(SHORTCUTS, {"pid": parent}, on_event=on_event)
    finally:
        portal.glib.source_remove(timer)
        switch.place_windows(None)
        if arranger:
            arranger.stop()
        (directory / "release-ready").unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser()
    check_mode = parser.add_mutually_exclusive_group()
    check_mode.add_argument("--check", action="store_true")
    check_mode.add_argument("--check-gpu", action="store_true")
    parser.add_argument("--check-json", action="store_true")
    parser.add_argument("--interactive", action="store_true")
    parser.add_argument("--monitor", action="store_true")
    parser.add_argument("--fps", type=int, choices=(20, 30, 60, 120), default=60)
    parser.add_argument("--frame", type=Path)
    parser.add_argument("--gpu-socket", type=Path, help="Experimental DMA-BUF renderer socket")
    parser.add_argument("--permission", type=Path)
    parser.add_argument("--parent-window", default="")
    parser.add_argument("--preauthorize", action="store_true")
    parser.add_argument("--revoke-preauthorization", action="store_true")
    parser.add_argument("--extra", action="store_true")
    parser.add_argument("--release-shortcut", type=Path)
    parser.add_argument("--place-presentation", type=Path)
    parser.add_argument("--output-name", default="")
    parser.add_argument("--parent", type=int, default=0)
    parser.add_argument("--worker", type=int, default=0, help="end when this parent process is gone")
    parser.add_argument("directory", nargs="?", type=Path)
    parser.add_argument("width", nargs="?", type=int)
    parser.add_argument("height", nargs="?", type=int)
    args = parser.parse_args()
    portal = None
    try:
        if args.revoke_preauthorization:
            from gi.repository import Gio, GLib
            revoke_screen_permissions(Gio, GLib)
            print("[]")
            return 0
        if args.place_presentation:
            from gi.repository import Gio, GLib
            from kwin_workspace import PLACE_PRESENTATION, Workspace

            portal = ScreenCast(Gio, GLib)
            workspace = Workspace(portal, args.place_presentation.parent)
            try:
                result = workspace.run(PLACE_PRESENTATION, {"pid": args.parent, "output": args.output_name})
            except (RuntimeError, GLib.Error):
                result = {"placed": False}
            write_json(args.place_presentation, result)
            return 0
        gio, glib, gst = load_runtime()
        if args.check_json:
            print("[]")
        elif args.check_gpu:
            from gpu_capture import load_bindings

            load_bindings()
        elif args.release_shortcut:
            portal = ScreenCast(gio, glib)
            if args.worker:
                portal.end_with(args.worker)
            run_shortcuts(portal, args.release_shortcut, args.parent)
        elif args.gpu_socket and args.directory is None:
            if args.interactive:
                parser.error("Interactive GPU capture requires the normal capture session arguments")
            from gpu_capture import stream

            portal = ScreenCast(gio, glib, monitor=args.monitor, parent_window=args.parent_window)
            stream(portal, gst, args.gpu_socket)
        elif not args.check:
            if args.directory is None or not args.width or not args.height:
                parser.error("directory, width and height are required")
            permission = SavedPermission(args.permission) if args.permission else None
            portal = ScreenCast(gio, glib, args.interactive, args.monitor, permission, args.parent_window)
            if args.worker:
                portal.end_with(args.worker)
            if args.interactive and args.preauthorize and permission is not None:
                try:
                    authorize_screen(gio, glib, permission.owner)
                    portal.preauthorized = True
                except (RuntimeError, glib.Error) as error:
                    print(f"KDE pre-authorization failed: {error}", file=sys.stderr)
            if args.extra:
                portal.notice = EXTRA_NOTICE
            capture(portal, gst, args.directory, args.width, args.height, args.interactive, args.fps, args.frame,
                    args.parent, args.gpu_socket)
    except Exception as error:
        if args.check_json or args.revoke_preauthorization:
            print(json.dumps([str(error)]))
        else:
            print(str(error), file=sys.stderr)
        return 1
    finally:
        if portal:
            portal.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
