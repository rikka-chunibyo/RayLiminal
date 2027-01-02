#!/usr/bin/env python3
"""Own private X11 servers and exchange latest frames with the spatial UI."""

import argparse
import ctypes as C
from configparser import ConfigParser, Error as ConfigError
import fcntl
import json
import os
import re
from pathlib import Path
import secrets
import select
import shlex
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import time
from typing import NamedTuple

DEFAULT_SIZE = (1920, 1080)
CAPTURE_SIZES = {(960, 540), (1280, 720), DEFAULT_SIZE, (2560, 1440)}
CAPTURE_RATES = {20, 30, 60, 120}
FPS = 60
BANDS = 20
# Serial number, width and height, and the width and height of the shape to show it in.
FRAME_HEADER = struct.Struct("<IIIII")
X11_LIBRARY = "libX11.so.6"
XTEST_LIBRARY = "libXtst.so.6"
DESKTOP_WINDOW_ID = "rayliminal:desktop-window"
DESKTOP_MONITOR_ID = "rayliminal:desktop-monitor"
SCREEN_ID = "rayliminal:screen"
# How long to wait for the worker of a RayLiminal that was just closed.
CLEANUP_SECONDS = 5
OPENBOX_CONFIG = """<openbox_config xmlns="http://openbox.org/3.4/rc">
  <focus><focusNew>yes</focusNew></focus>
  <desktops><number>1</number></desktops>
  <applications>
    <application class="*" type="normal">
      <maximized>yes</maximized>
    </application>
  </applications>
</openbox_config>
"""


class FramePacer:
    """Let frames through at a steady rate, also when the source runs at that same rate."""

    def __init__(self, fps):
        self.interval = 1 / fps
        self.due = 0.0

    def wait(self, now):
        # A frame can arrive slightly before its slot. Rejecting it would halve the rate.
        return self.due - self.interval / 4 - now

    def accept(self, now):
        # Count from the slot, not from the frame, so small delays do not add up.
        self.due = (self.due if now - self.due < self.interval else now) + self.interval


def missing_dependencies():
    if sys.version_info < (3, 8):
        return ["Python 3.8+"]
    missing = []
    if not shutil.which("Xvfb"):
        missing.append("Xvfb")
    if not shutil.which("openbox"):
        missing.append("Openbox")
    for library in (X11_LIBRARY, XTEST_LIBRARY):
        try:
            C.CDLL(library)
        except OSError:
            missing.append(library)
    return missing


class XImage(C.Structure):
    _fields_ = [
        ("width", C.c_int), ("height", C.c_int), ("xoffset", C.c_int),
        ("format", C.c_int), ("data", C.c_void_p), ("byte_order", C.c_int),
        ("bitmap_unit", C.c_int), ("bitmap_bit_order", C.c_int),
        ("bitmap_pad", C.c_int), ("depth", C.c_int), ("bytes_per_line", C.c_int),
        ("bits_per_pixel", C.c_int), ("red_mask", C.c_ulong),
        ("green_mask", C.c_ulong), ("blue_mask", C.c_ulong),
    ]


def declare(library, name, result, *arguments):
    call = getattr(library, name)
    call.restype = result
    call.argtypes = arguments
    return call


class X11:
    def __init__(self):
        xlib = C.CDLL(X11_LIBRARY)
        xtst = C.CDLL(XTEST_LIBRARY)
        ptr, ulong, integer = C.c_void_p, C.c_ulong, C.c_int
        self.open = declare(xlib, "XOpenDisplay", ptr, C.c_char_p)
        self.close = declare(xlib, "XCloseDisplay", integer, ptr)
        self.socket = declare(xlib, "XConnectionNumber", integer, ptr)
        self.root = declare(xlib, "XDefaultRootWindow", ulong, ptr)
        self.image = declare(xlib, "XGetImage", C.POINTER(XImage), ptr, ulong,
                             integer, integer, C.c_uint, C.c_uint, ulong, integer)
        self.destroy = declare(xlib, "XDestroyImage", integer, C.POINTER(XImage))
        self.move = declare(xtst, "XTestFakeMotionEvent", integer, ptr, integer, integer, integer, ulong)
        self.button = declare(xtst, "XTestFakeButtonEvent", integer, ptr, C.c_uint, integer, ulong)
        self.key = declare(xtst, "XTestFakeKeyEvent", integer, ptr, C.c_uint, integer, ulong)
        self.keysym = declare(xlib, "XStringToKeysym", ulong, C.c_char_p)
        self.keycode = declare(xlib, "XKeysymToKeycode", C.c_ubyte, ptr, ulong)
        self.lookup = declare(xlib, "XkbKeycodeToKeysym", ulong, ptr, C.c_ubyte, integer, integer)
        self.sync = declare(xlib, "XSync", integer, ptr, integer)
        self.focus = declare(xlib, "XSetInputFocus", integer, ptr, ulong, integer, ulong)
        self.pointer = declare(xlib, "XQueryPointer", integer, ptr, ulong, C.POINTER(ulong), C.POINTER(ulong),
                               *([C.POINTER(integer)] * 4), C.POINTER(C.c_uint))
        self.keep_running = None
        if hasattr(xlib, "XSetIOErrorExitHandler"):
            # When a server is gone, Xlib ends this whole process, and with it every other screen. The first
            # handler replaces the one that exits, the second the exit after it. libX11 before 1.7 has no second.
            self.server_lost = C.CFUNCTYPE(integer, ptr)(lambda _display: 0)
            declare(xlib, "XSetIOErrorHandler", ptr, type(self.server_lost))(self.server_lost)
            self.stay = C.CFUNCTYPE(None, ptr, ptr)(lambda _display, _data: None)
            self.keep_running = declare(xlib, "XSetIOErrorExitHandler", None, ptr, type(self.stay), ptr)


def take_json_request(path):
    """Claim one publication without unlinking a newer request written to the same path."""
    claimed = path.with_name(path.name + ".processing")
    try:
        path.replace(claimed)
    except FileNotFoundError:
        return None
    try:
        return json.loads(claimed.read_text())
    finally:
        claimed.unlink(missing_ok=True)


def atomic_write(path, *parts):
    pending = path.with_suffix(".tmp")
    with pending.open("wb") as file:
        for part in parts:
            file.write(part)
    pending.replace(path)


def auth_record(cookie):
    # FamilyWild keeps the same local cookie when -displayfd chooses the display number.
    fields = [b"", b"", b"MIT-MAGIC-COOKIE-1", cookie]
    return struct.pack(">H", 65535) + b"".join(struct.pack(">H", len(f)) + f for f in fields)


def firefox_snap(args):
    executable = Path(shutil.which(args[0]) or args[0])
    if executable.name == "snap":
        return args[1:3] == ["run", "firefox"]
    if executable.name != "firefox":
        return False
    if executable.parent in (Path("/snap/bin"), Path("/var/lib/snapd/snap/bin")):
        return True
    try:
        with executable.open("rb") as launcher:
            prefix = launcher.read(8192)
        return prefix.startswith(b"#!") and any(
            command in prefix for command in (b"/snap/bin/firefox", b"snap run firefox")
        )
    except OSError:
        return False


class DesktopApp(NamedTuple):
    name: str
    argv: list
    desktop_profile: bool = False
    icon: str = ""


def find_icon(name, roots):
    """A picture Godot can load for an app, or an empty string."""
    if not name or name.startswith("/"):
        return name if name.lower().endswith((".png", ".svg")) and os.path.isfile(name) else ""
    for root in roots:
        folders = [f"icons/hicolor/{size}/apps" for size in ("128x128", "64x64", "48x48", "256x256", "scalable")]
        for folder in (*folders, "icons/breeze/apps/48", "pixmaps"):
            for suffix in (".png", ".svg"):
                path = os.path.join(root, folder, name + suffix)
                if os.path.isfile(path):
                    return path
    return ""


def split_desktop_command(args):
    if Path(args[0]).name == "env":
        end = 1
        while end < len(args) and re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", args[end]):
            end += 1
        if 1 < end < len(args):
            return dict(item.split("=", 1) for item in args[1:end]), args[end:]
    return {}, args


def uses_explicit_firefox_profile(args):
    return any(arg in ("-profile", "--profile", "-P", "--ProfileManager", "-ProfileManager")
               or arg.startswith(("--profile=", "-profile=")) for arg in args[1:])


def desktop_apps():
    data_home = os.environ.get("XDG_DATA_HOME") or str(Path.home() / ".local/share")
    data_dirs = (os.environ.get("XDG_DATA_DIRS") or "/usr/local/share:/usr/share").split(":")
    roots = [data_home, *data_dirs, str(Path.home() / ".local/share/flatpak/exports/share"),
             "/var/lib/flatpak/exports/share", "/var/lib/snapd/desktop"]
    desktop = set(os.environ.get("XDG_CURRENT_DESKTOP", "").split(":")) - {""}
    icon_roots = [root for root in dict.fromkeys(roots) if root]
    entries, seen = {}, set()
    for root in filter(None, roots):
        directory = Path(root) / "applications"
        for path in sorted(directory.rglob("*.desktop")):
            app_id = str(path.relative_to(directory)).replace("/", "-")
            if app_id in seen:
                continue
            entry = ConfigParser(interpolation=None, strict=False)
            try:
                entry.read(path, encoding="utf-8")
                app = entry["Desktop Entry"]
                seen.add(app_id)
                if app.get("Type") != "Application":
                    continue
                if any(app.getboolean(key, fallback=False) for key in ("Hidden", "NoDisplay", "Terminal")):
                    continue
                if desktop and app.get("OnlyShowIn") and not desktop.intersection(app["OnlyShowIn"].split(";")):
                    continue
                if desktop.intersection(app.get("NotShowIn", "").split(";")):
                    continue
                if app.get("TryExec") and not shutil.which(app["TryExec"]):
                    continue
                name = app["Name"]
                argv = []
                for token in shlex.split(app["Exec"]):
                    if token == "%i":
                        if app.get("Icon"):
                            argv.extend(("--icon", app["Icon"]))
                        continue
                    expanded = re.sub(r"%([%cfFuUdkDnNvm])",
                                      lambda m: {"%": "%", "c": name, "k": str(path)}.get(m[1], ""), token)
                    if expanded:
                        argv.append(expanded)
                if argv and shutil.which(argv[0]):
                    entries[app_id] = DesktopApp(
                        name, argv, icon=find_icon(app.get("Icon", ""), icon_roots))
                    _, command = split_desktop_command(argv)
                    if ((Path(command[0]).name in ("firefox", "firefox-esr") or firefox_snap(command))
                            and not uses_explicit_firefox_profile(command)):
                        entries[f"desktop-profile:{app_id}"] = DesktopApp(
                            f"{name} (desktop profile)", argv, desktop_profile=True,
                        )
            except (OSError, UnicodeError, ConfigError, KeyError, ValueError):
                continue
    return entries


def xterm_defaults(args):
    options = args[1:args.index("-e")] if "-e" in args else args[1:]
    defaults = []
    if not any(option in options for option in ("-fn", "-font", "-fa", "-xrm")):
        defaults += ["-fa", "Monospace"]
    if not any(option in options for option in ("-fs", "-fn", "-font", "-xrm")):
        defaults += ["-fs", "16"]
    if not any(option in options for option in ("-geometry", "-fullscreen", "+fullscreen", "-xrm")):
        defaults += ["-geometry", "70x19+0+0"]
    return [args[0], *defaults, *args[1:]]


def recent_log(path):
    try:
        with path.open("rb") as log:
            log.seek(max(0, path.stat().st_size - 4096))
            lines = log.read(4096).decode(errors="replace").strip().splitlines()
    except OSError:
        return ""
    return " ".join(line.strip() for line in lines[-2:])[:280]


class Panel:
    def __init__(self, x11, directory, size=DEFAULT_SIZE, fps=60, frame_path=None):
        self.size = size
        self.fps = fps
        self.pacer = FramePacer(fps)
        self.frame_path = frame_path or directory / "frame.rgba"
        self.x11 = x11
        self.directory = directory
        self.server = self.wm = self.connection = None
        # Each app with its process and the name of its log.
        self.apps = []
        self.snap_workspace = None
        self.sequence = 0
        self.bands = [b""] * BANDS
        self.pixels = bytearray(b"\xff" * (size[0] * size[1] * 4))
        directory.mkdir(mode=0o700, parents=True, exist_ok=True)
        auth = directory / "authority"
        with open(auth, "xb", opener=lambda path, flags: os.open(path, flags, 0o600)) as file:
            file.write(auth_record(secrets.token_bytes(16)))
        read_fd, write_fd = os.pipe()
        try:
            with (directory / "xvfb.log").open("wb") as output:
                self.server = subprocess.Popen(
                    ["Xvfb", "-displayfd", str(write_fd), "-screen", "0",
                     f"{size[0]}x{size[1]}x24", "-nolisten", "tcp", "-auth", str(auth)],
                    stdout=output, stderr=output, pass_fds=(write_fd,),
                )
            os.close(write_fd)
            write_fd = -1
            if not select.select([read_fd], [], [], 5)[0]:
                raise RuntimeError("Xvfb did not start. See xvfb.log.")
            number = os.read(read_fd, 64).decode().strip()
            if not number.isdigit():
                raise RuntimeError("Xvfb stopped before opening a display. See xvfb.log.")
            self.display = ":" + number
            self.environment = os.environ.copy()
            for name in ("WAYLAND_DISPLAY", "WAYLAND_SOCKET"):
                self.environment.pop(name, None)
            self.environment.update(
                DISPLAY=self.display, XAUTHORITY=str(auth), GDK_BACKEND="x11",
                QT_QPA_PLATFORM="xcb", MOZ_ENABLE_WAYLAND="0", XDG_SESSION_TYPE="x11",
            )
            # XOpenDisplay takes the authorization path from this process.
            original = os.environ.get("XAUTHORITY")
            os.environ["XAUTHORITY"] = str(auth)
            try:
                self.connection = x11.open(self.display.encode())
            finally:
                if original is None:
                    os.environ.pop("XAUTHORITY")
                else:
                    os.environ["XAUTHORITY"] = original
            if not self.connection:
                raise RuntimeError("Could not open the private X11 display.")
            if x11.keep_running:
                x11.keep_running(self.connection, x11.stay, None)
            self.root = x11.root(self.connection)
            self.wm = self.start_window_manager()
        except Exception:
            self.close()
            auth.unlink(missing_ok=True)
            raise
        finally:
            os.close(read_fd)
            if write_fd >= 0:
                os.close(write_fd)

    def launch(self, app):
        """Open an app on this screen, beside those that are already there."""
        environment = self.environment.copy()
        variables, args = split_desktop_command(app.argv)
        environment.update({key: value for key, value in variables.items() if key not in
                                 ("DISPLAY", "XAUTHORITY", "WAYLAND_DISPLAY", "WAYLAND_SOCKET")})
        program = Path(args[0]).name
        snap_firefox = firefox_snap(args)
        if snap_firefox and program != "snap" and shutil.which("snap"):
            args = ["snap", "run", "firefox", *args[1:]]
            program = "snap"
        if snap_firefox:
            # The Snap launcher can rediscover the desktop's Wayland socket
            # and select it even after we remove WAYLAND_DISPLAY.
            environment["DISABLE_WAYLAND"] = "1"
            # Snap can read its common directory. Keep the cookie there so
            # Firefox can authenticate without changing access to the X server.
            common = Path.home() / "snap" / "firefox" / "common"
            common.mkdir(mode=0o700, parents=True, exist_ok=True)
            if self.snap_workspace is None:
                self.snap_workspace = Path(tempfile.mkdtemp(prefix="rayliminal-", dir=common))
                shutil.copy(self.directory / "authority", self.snap_workspace / "authority")
            environment["XAUTHORITY"] = str(self.snap_workspace / "authority")

        if program in ("chromium", "chromium-browser", "google-chrome", "google-chrome-stable"):
            if not any(arg.startswith("--user-data-dir=") for arg in args[1:]):
                args.insert(1, "--user-data-dir=" + str(self.directory / "browser-profile"))
        elif snap_firefox or program in ("firefox", "firefox-esr"):
            index = 3 if program == "snap" else 1
            if app.desktop_profile:
                # Use Firefox's normal profile selection and native profile lock.
                # A locked profile must never forward this launch to the desktop.
                args = [*args[:index], "--new-instance", *args[index:]]
            elif not uses_explicit_firefox_profile(args):
                profile_root = self.snap_workspace if snap_firefox else self.directory
                profile = profile_root / "browser-profile"
                profile.mkdir(exist_ok=True)
                args = [*args[:index], "--profile", str(profile), *args[index:]]
        elif program == "dolphin" and "--new-window" not in args[1:]:
            args = [args[0], "--new-window", *args[1:]]
        elif program == "xterm":
            args = xterm_defaults(args)
        log = f"app-{len(list(self.directory.glob('app-*.log')))}.log"
        process = self.spawn(args, log, environment)
        self.apps.append((app, process, log))

    def start_window_manager(self):
        config = self.directory / "openbox.xml"
        config.write_text(OPENBOX_CONFIG, encoding="utf-8")
        return self.spawn(["openbox", "--config-file", str(config)], "wm.log")

    def spawn(self, argv, log, environment=None):
        with (self.directory / log).open("wb") as output:
            return subprocess.Popen(argv, env=environment or self.environment, stdin=subprocess.DEVNULL,
                                    stdout=output, stderr=output, start_new_session=True)

    def frame(self):
        now = time.monotonic()
        if self.pacer.wait(now) > 0:
            return
        self.pacer.accept(now)
        width, height = self.size
        image = self.x11.image(self.connection, self.root, 0, 0, width, height, C.c_ulong(-1).value, 2)
        if not image:
            return
        try:
            spec = image.contents
            if (spec.bits_per_pixel, spec.byte_order, spec.red_mask, spec.green_mask, spec.blue_mask) != (
                32, 0, 0xff0000, 0xff00, 0xff
            ) or spec.bytes_per_line != width * 4:
                raise RuntimeError("Unsupported Xvfb pixel format.")
            changed = self.convert(spec.data)
        finally:
            self.x11.destroy(image)
        if changed:
            self.sequence += 1
            atomic_write(self.frame_path, FRAME_HEADER.pack(self.sequence, *self.size, *self.size), self.pixels)

    def convert(self, data):
        """Convert BGRX to RGBA, only where the picture changed since the last frame."""
        changed = False
        length = len(self.pixels) // BANDS
        for index in range(BANDS):
            start = index * length
            end = start + length
            band = C.string_at(data + start, length)
            if band == self.bands[index]:
                continue
            changed = True
            self.bands[index] = band
            self.pixels[start:end:4] = band[2::4]
            self.pixels[start + 1:end:4] = band[1::4]
            self.pixels[start + 2:end:4] = band[0::4]
        return changed

    def mouse(self, start, end, duration):
        x11, connection = self.x11, self.connection
        x, y = start
        x11.move(connection, 0, x, y, 0)
        x11.sync(connection, 0)
        if self.wm is None:
            root, child = C.c_ulong(), C.c_ulong()
            coordinate = [C.c_int() for _ in range(4)]
            mask = C.c_uint()
            x11.pointer(connection, self.root, C.byref(root), C.byref(child),
                        *(C.byref(c) for c in coordinate), C.byref(mask))
            if child.value:
                x11.focus(connection, child.value, 2, 0)
        x11.button(connection, 1, 1, 0)
        if start != end:
            steps = max(1, min(16, duration // 20))
            for step in range(1, steps + 1):
                t = step / steps
                x11.move(connection, 0, round(x + (end[0] - x) * t), round(y + (end[1] - y) * t), 10)
        x11.button(connection, 1, 0, 0)
        x11.sync(connection, 0)

    def pointer_event(self, xy, button, pressed):
        x11, connection = self.x11, self.connection
        x, y = xy
        x11.move(connection, 0, x, y, 0)
        if 1 <= button <= 3:
            if pressed and self.wm is None:
                root, child = C.c_ulong(), C.c_ulong()
                coords = [C.c_int() for _ in range(4)]
                mask = C.c_uint()
                x11.pointer(connection, self.root, C.byref(root), C.byref(child),
                            *(C.byref(c) for c in coords), C.byref(mask))
                if child.value:
                    x11.focus(connection, child.value, 2, 0)
            x11.button(connection, button, int(pressed), 0)
        elif button in (4, 5) and pressed:
            x11.button(connection, button, 1, 0)
            x11.button(connection, button, 0, 0)
        x11.sync(connection, 0)

    def keyboard(self, key):
        x11, connection = self.x11, self.connection
        symbol = x11.keysym(key.encode("ascii", "ignore"))
        code = x11.keycode(connection, symbol)
        if not code:
            return
        shift = x11.keycode(connection, x11.keysym(b"Shift_L"))
        needs_shift = shift and x11.lookup(connection, code, 0, 0) != symbol and x11.lookup(connection, code, 0, 1) == symbol
        if needs_shift:
            x11.key(connection, shift, 1, 0)
        x11.key(connection, code, 1, 0)
        x11.key(connection, code, 0, 0)
        if needs_shift:
            x11.key(connection, shift, 0, 0)
        x11.sync(connection, 0)

    def press_together(self, *names):
        x11, connection = self.x11, self.connection
        keys = [x11.keycode(connection, x11.keysym(name)) for name in names]
        if not all(keys):
            return
        for key in keys:
            x11.key(connection, key, 1, 30)
        for key in reversed(keys):
            x11.key(connection, key, 0, 30)
        x11.sync(connection, 0)

    def switch_app(self):
        # Openbox goes through the windows from the least recently used one, so repeating this shows each of them.
        self.press_together(b"Alt_L", b"Shift_L", b"Tab")

    def quit_desktop_firefox(self):
        """Close windows normally until Firefox has ended, so that it can save the session."""
        for app, process, _ in self.apps:
            if app.desktop_profile and process.poll() is None:
                for _ in self.apps:
                    self.press_together(b"Alt_L", b"F4")
                    try:
                        process.wait(timeout=4 / len(self.apps))
                        break
                    except subprocess.TimeoutExpired:
                        pass

    def close(self):
        if self.connection and self.server.poll() is None:
            self.quit_desktop_firefox()
        if self.connection:
            if self.server.poll() is None:
                self.x11.close(self.connection)
            else:
                # XCloseDisplay talks to the server. An older Xlib ends this whole process, and with it
                # every other panel, when that server is gone.
                os.close(self.x11.socket(self.connection))
            self.connection = None
        for child in (*(process for _, process, _ in self.apps), self.wm, self.server):
            if child is None:
                continue
            try:
                if child is self.server:
                    child.terminate()
                else:
                    os.killpg(child.pid, signal.SIGTERM)
                child.wait(timeout=0.5)
            except ProcessLookupError:
                pass
            except subprocess.TimeoutExpired:
                if child is self.server:
                    child.kill()
                else:
                    os.killpg(child.pid, signal.SIGKILL)
                child.wait()
        if self.snap_workspace is not None:
            shutil.rmtree(self.snap_workspace, ignore_errors=True)


def shares_screen_names(version):
    """Before Plasma 6.7, KDE gives all virtual monitors of one app the same name. If in doubt, assume so."""
    found = re.search(r"^kwin (\d+)\.(\d+)", version, re.MULTILINE)
    return not found or (int(found[1]), int(found[2])) < (6, 7)


def kwin_version():
    try:
        return subprocess.run(["kwin_wayland", "--version"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              text=True, timeout=5).stdout
    except (OSError, subprocess.SubprocessError):
        return ""


def as_own_app(command, number, preauthorize=False):
    """Run an extra screen under its own app name, so that KDE gives its monitor a name of its own.

    The portal takes the name from the systemd unit, but only if there is a desktop file for it. The name
    belongs to the number of the screen, so KDE asks for its permission only once.
    """
    if not shutil.which("systemd-run"):
        return command
    app = f"RayLiminalScreen{number}" if preauthorize else f"RayLiminal{number}"
    entry = Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local/share") / "applications" / f"{app}.desktop"
    text = f"[Desktop Entry]\nType=Application\nName=RayLiminal (screen {number})\nExec=true\nNoDisplay=true\n"
    if not entry.exists() or entry.read_text() != text:
        entry.parent.mkdir(parents=True, exist_ok=True)
        atomic_write(entry, text.encode())
    return ["systemd-run", "--user", "--scope", "--quiet", "--collect",
            f"--unit=app-{app}-{secrets.token_hex(4)}", *command]


def free_number(slots):
    """The lowest available virtual screen number."""
    used = {slot.number for slot in slots if isinstance(slot, DesktopCapture) and slot.managed}
    return next(number for number in range(1, len(used) + 2) if number not in used)


class DesktopCapture:
    def __init__(self, directory, size=DEFAULT_SIZE, fps=60, monitor=False, managed=False, frame_path=None, number=1, parent_window="", preauthorize=False, gpu_socket=""):
        self.directory = directory
        self.frame_path = frame_path or directory / "frame.rgba"
        self.managed = managed
        self.number = number
        self.preauthorize = preauthorize
        self.capture_size, self.capture_fps = size, fps
        self.parent_window = parent_window
        directory.mkdir(mode=0o700, parents=True, exist_ok=True)
        helper = Path(__file__).with_name("desktop_window.py")
        # Its error output is shown to the user, so keep warnings for developers out of it.
        command = [sys.executable, "-W", "ignore", str(helper), str(directory), str(size[0]), str(size[1]),
                   "--fps", str(fps), "--frame", str(self.frame_path), "--worker", str(os.getpid())]
        if monitor:
            command.append("--monitor")
        if gpu_socket:
            command.extend(("--gpu-socket", gpu_socket))
        if self.managed:
            # Next to the instance directories, so the permission outlives this run.
            permission = directory.parent.parent / "kde-permission.json"
            command.extend(("--interactive", "--permission", str(permission), "--parent", str(os.getppid())))
        if parent_window:
            command.extend(("--parent-window", parent_window))
        if self.managed:
            if number > 1:
                command.append("--extra")
            if preauthorize:
                command.append("--preauthorize")
            command = as_own_app(command, number, preauthorize)
        with (directory / "capture.log").open("wb") as log:
            self.process = subprocess.Popen(
                command,
                stdin=subprocess.DEVNULL, stdout=log, stderr=log,
            )
        self.ready = False

    def close(self):
        if self.process.poll() is None:
            self.process.terminate()
            try:
                # Moving the windows and turning the monitor back take a moment.
                self.process.wait(timeout=4)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()


def frame_directory(instance):
    """Frames are rewritten up to 60 times a second. Keep them in memory instead of on the disk."""
    runtime = os.environ.get("XDG_RUNTIME_DIR")
    if runtime:
        directory = Path(runtime) / ("rayliminal-" + instance.name)
        try:
            directory.mkdir(mode=0o700, exist_ok=True)
            return directory
        except OSError:
            pass
    return instance


def wait_for_last_worker(keep_waiting):
    """Return the file that this worker keeps locked while it runs.

    The last one can still be closing its screens. KDE knows them and the shortcuts by the same names as ours.
    """
    path = Path(os.environ.get("XDG_RUNTIME_DIR") or tempfile.gettempdir()) / f"rayliminal-worker-{os.getuid()}.lock"
    try:
        lock = open(path, "w")
    except OSError:
        return None
    deadline = time.monotonic() + CLEANUP_SECONDS
    while keep_waiting() and time.monotonic() < deadline:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            break
        except BlockingIOError:
            time.sleep(0.05)
        except OSError:
            break
    return lock


def display_status(template, *args):
    return {"message": template % args if args else template,
            "message_template": template, "message_args": args}


def main(instance, parent):
    instance.chmod(0o700)
    frames = frame_directory(instance)
    x11 = None
    slots = {}
    failed = set()
    removals = 0
    last_status = display_status("Linux display backend ready.")
    quitting = False
    release_helper = None
    shared_names = None
    release_request = instance / "release-request"
    release_ready = instance / "release-ready"
    pointer_move = instance / "pointer-move.json"

    def stop(signum, frame):
        nonlocal quitting
        quitting = True

    def start_shortcuts():
        nonlocal release_helper
        if release_helper is None or release_helper.poll() is not None:
            release_ready.unlink(missing_ok=True)
            helper = Path(__file__).with_name("desktop_window.py")
            with (instance / "release.log").open("wb") as log:
                release_helper = subprocess.Popen(
                    [sys.executable, str(helper), "--release-shortcut", str(instance), "--parent", str(parent),
                     "--worker", str(os.getpid())],
                    stdin=subprocess.DEVNULL, stdout=log, stderr=log,
                )

    signal.signal(signal.SIGTERM, stop)
    lock = None
    try:
        lock = wait_for_last_worker(lambda: not quitting and os.getppid() == parent)
        tick = time.monotonic()
        while not quitting and os.getppid() == parent:
            if release_request.exists():
                release_request.unlink(missing_ok=True)
                removals += 1
                for index, slot in list(slots.items()):
                    if isinstance(slot, DesktopCapture) and slot.managed:
                        slot.close()
                        del slots[index]
                        slot.frame_path.unlink(missing_ok=True)
                        # One that was still opening must not keep the app waiting for it.
                        failed.add(index)
                last_status = display_status("Screens removed. Your apps are still open.")
            if pointer_move.exists():
                try:
                    move = take_json_request(pointer_move)
                    # Only the session of an open screen may move the pointer.
                    slot = next((slot for slot in slots.values()
                                 if isinstance(slot, DesktopCapture) and slot.managed and slot.ready), None)
                    if slot and isinstance(move, dict):
                        move["action"] = "portal_motion"
                        atomic_write(slot.directory / "pointer-move.input", json.dumps(move).encode())
                except (OSError, ValueError) as error:
                    print(f"Could not read desktop pointer movement: {error}", file=sys.stderr)
            for path in sorted(instance.glob("*.request")):
                index = action = None
                try:
                    request = json.loads(path.read_text())
                    index, action = request["index"], request["action"]
                    if not isinstance(index, int) or index < 0:
                        continue
                    if action == "launch":
                        parent_window = request.get("parent_window", "")
                        if not re.fullmatch(r"(?:x11:[0-9a-fA-F]+)?", parent_window):
                            raise ValueError("Invalid desktop portal parent window.")
                        size = tuple(request.get("size", DEFAULT_SIZE))
                        fps = request.get("fps", 60)
                        if size not in CAPTURE_SIZES or fps not in CAPTURE_RATES:
                            raise ValueError("Unsupported panel capture settings.")
                        frame_path = frames / f"panel-{index}.rgba"
                    if action == "shortcuts":
                        start_shortcuts()
                    elif action == "launch":
                        if index in slots:
                            raise ValueError("This screen is already open.")
                        directory = instance / f"panel-{index}"
                        if directory.exists():
                            shutil.rmtree(directory)
                        if request["app_id"] in (DESKTOP_WINDOW_ID, DESKTOP_MONITOR_ID):
                            monitor = request["app_id"] == DESKTOP_MONITOR_ID
                            slots[index] = DesktopCapture(directory, size=size, fps=fps, monitor=monitor,
                                                         frame_path=frame_path, parent_window=parent_window,
                                                         gpu_socket=request.get("gpu_socket", ""))
                            last_status = display_status("Choose a source in the system sharing dialog.")
                            continue
                        if request["app_id"] != SCREEN_ID:
                            raise ValueError("Unknown screen source.")
                        if request["managed"]:
                            if any(isinstance(other, DesktopCapture) and other.managed and not other.ready
                                   for other in slots.values()):
                                raise ValueError("Wait until the last screen is ready.")
                            start_shortcuts()
                            number = free_number(slots.values())
                            if number > 1:
                                if shared_names is None:
                                    shared_names = shares_screen_names(kwin_version())
                                number = number if shared_names else 1
                            slots[index] = DesktopCapture(directory, size, fps, managed=True, frame_path=frame_path,
                                                         number=number, parent_window=parent_window,
                                                         preauthorize=request.get("preauthorize") is True,
                                                         gpu_socket=request.get("gpu_socket", ""))
                            last_status = display_status("Adding a screen.")
                            continue
                        if not shutil.which("Xvfb"):
                            raise RuntimeError("Xvfb is required for screens. On Debian or Ubuntu, run: sudo apt install xvfb")
                        if x11 is None:
                            x11 = X11()
                        slots[index] = Panel(x11, directory, size=size, fps=fps, frame_path=frame_path)
                        last_status = display_status("Screen ready. Choose an app for it.")
                    elif action == "stop" and index in slots:
                        slot = slots.pop(index)
                        slot.close()
                        slot.frame_path.unlink(missing_ok=True)
                        last_status = display_status("Panel %d stopped.", index + 1)
                    elif action == "restart_capture":
                        slot = slots.get(index)
                        if isinstance(slot, DesktopCapture) and slot.managed and slot.ready:
                            atomic_write(slot.directory / "restart-capture", b"")
                    elif action == "resolution":
                        slot = slots.get(index)
                        size = tuple(request["size"])
                        if isinstance(slot, DesktopCapture) and size in CAPTURE_SIZES:
                            atomic_write(slot.directory / "resolution.json", json.dumps({"size": size}).encode())
                            slot.capture_size = size
                    elif action == "turn":
                        slot = slots.get(index)
                        if isinstance(slot, DesktopCapture) and slot.managed:
                            atomic_write(slot.directory / "turn.json", json.dumps(
                                {"portrait": bool(request["portrait"])}).encode())
                    elif action in {"portal_pointer", "portal_key"}:
                        slot = slots.get(index)
                        if isinstance(slot, DesktopCapture) and slot.managed and slot.ready:
                            filename = path.with_suffix(".input").name
                            atomic_write(slot.directory / filename, json.dumps(request).encode())
                    elif not isinstance(slots.get(index), Panel):
                        continue
                    elif action == "open_app":
                        app = desktop_apps().get(request["app_id"])
                        if app is None:
                            last_status = display_status("The selected app is no longer available.")
                            continue
                        slots[index].launch(app)
                        last_status = display_status("Opening %s.", app.name)
                    elif action == "switch_app":
                        slots[index].switch_app()
                    elif action == "gesture":
                        slots[index].mouse(request["start"], request["end"], request["duration"])
                    elif action == "pointer":
                        slots[index].pointer_event(request["xy"], request["button"], request["pressed"])
                    elif action == "key":
                        slots[index].keyboard(request["key"])
                except (OSError, RuntimeError, ValueError, KeyError, TypeError) as error:
                    last_status = display_status(str(error))
                finally:
                    path.unlink(missing_ok=True)
                    if isinstance(index, int) and action == "launch":
                        (failed.discard if index in slots else failed.add)(index)
            for index, panel in list(slots.items()):
                failure = None
                try:
                    if isinstance(panel, DesktopCapture):
                        if panel.process.poll() is not None:
                            # Without an error, the log only tells how the capture went.
                            details = recent_log(panel.directory / "capture.log") if panel.process.returncode else ""
                            failure = display_status(details or "Desktop window sharing ended.")
                        elif not panel.ready and (panel.frame_path.exists() or (panel.directory / "gpu-ready").exists()):
                            panel.ready = not panel.managed or (panel.directory / "managed-ready").exists()
                            if panel.managed and panel.ready:
                                last_status = display_status("Screen ready. Move the mouse onto it and open apps with the KDE launcher.")
                            elif not panel.managed:
                                last_status = display_status("Sharing a live desktop window. Use your desktop to interact with it.")
                        app_status = panel.directory / "app-status.json"
                        if panel.managed and app_status.exists():
                            try:
                                last_status = display_status(take_json_request(app_status))
                            except ValueError:
                                pass # An unreadable message is no reason to close the screen.
                        if failure is None:
                            continue
                    else:
                        failure = update_screen(index, panel)
                        last_status = remove_ended_apps(panel) or last_status
                except (OSError, RuntimeError) as error:
                    failure = display_status(str(error))
                if failure is not None:
                    panel.close()
                    del slots[index]
                    panel.frame_path.unlink(missing_ok=True)
                    if isinstance(panel, DesktopCapture) and panel.preauthorize and not panel.ready:
                        try:
                            (panel.directory / "capture.log").replace(panel.directory / "preauthorization.log")
                            for name in ("monitor-name", "managed-ready", "app-status.json"):
                                (panel.directory / name).unlink(missing_ok=True)
                            slots[index] = DesktopCapture(
                                panel.directory, panel.capture_size, panel.capture_fps,
                                managed=True, frame_path=panel.frame_path, number=panel.number,
                                parent_window=panel.parent_window)
                            last_status = display_status("KDE did not start the pre-authorized screen. Retrying with its normal permission flow.")
                            continue
                        except OSError as error:
                            failure = display_status(str(error))
                    failed.add(index)
                    last_status = failure
            state = json.dumps({**last_status, "panels": sorted(slots), "frames": str(frames),
                                "desktop_windows": sorted(i for i, panel in slots.items()
                                                          if isinstance(panel, DesktopCapture) and not panel.managed),
                                "desktop_monitors": sorted(i for i, panel in slots.items()
                                                           if isinstance(panel, DesktopCapture) and panel.managed and panel.ready),
                                "failed": sorted(failed), "removals": removals}).encode()
            status = instance / "status.json"
            if not status.exists() or status.read_bytes() != state:
                atomic_write(status, state)
            # Subtract the time this round took. A fixed sleep never reaches the full rate.
            # Only an X11 panel set to 120 needs more rounds. Other captures run on their own.
            rate = max([FPS] + [panel.fps for panel in slots.values() if isinstance(panel, Panel)])
            tick = max(tick + 1 / rate, time.monotonic())
            time.sleep(max(0.0, tick - time.monotonic()))
    finally:
        # Before the screens, which can take long. Its KWin scripts have the same names as those of the next worker.
        if release_helper is not None and release_helper.poll() is None:
            release_helper.terminate()
            try:
                release_helper.wait(timeout=4)
            except subprocess.TimeoutExpired:
                release_helper.kill()
                release_helper.wait()
        for panel in slots.values():
            try:
                panel.close()
            except Exception as error:
                # The other screens and the folders below still have to go.
                print(f"Could not close a screen: {error}", file=sys.stderr)
        shutil.rmtree(instance, ignore_errors=True)
        shutil.rmtree(frames, ignore_errors=True)
        if lock is not None:
            lock.close()


def has_ended(child):
    """A launcher may exit successfully and leave the app running in its process group."""
    status = child.poll()
    if status != 0:
        return status is not None
    try:
        os.killpg(child.pid, 0)
    except ProcessLookupError:
        return True
    except PermissionError:
        pass
    return False


def remove_ended_apps(panel):
    """The screen stays when its apps close. Return what to say about one that failed."""
    message = None
    for entry in [entry for entry in panel.apps if has_ended(entry[1])]:
        panel.apps.remove(entry)
        app, process, log = entry
        if process.returncode:
            message = display_status("%s closed. %s", app.name, recent_log(panel.directory / log))
    return message


def update_screen(index, panel):
    children = ((panel.server, "xvfb.log"), (panel.wm, "wm.log"))
    failed_log = next((name for child, name in children if child.poll() is not None), None)
    if failed_log is None:
        panel.frame()
        return None
    log = panel.directory / failed_log
    details = recent_log(log)
    if details:
        return display_status("Screen %d closed. %s", index + 1, details)
    return display_status("Screen %d closed. See %s.", index + 1, str(log))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--apps", action="store_true", help="list desktop apps")
    parser.add_argument("--check", action="store_true", help="report missing app-panel dependencies")
    parser.add_argument("instance", type=Path, nargs="?")
    parser.add_argument("parent", type=int, nargs="?")
    args = parser.parse_args()
    if args.apps:
        apps = [{"id": key, "label": app.name, "icon": app.icon} for key, app in desktop_apps().items()]
        print(json.dumps(sorted(apps, key=lambda app: (app["label"].casefold(), app["id"]))))
        sys.exit(0)
    if args.check:
        missing = missing_dependencies()
        print(json.dumps(missing))
        sys.exit(1 if missing else 0)
    if args.instance is None or args.parent is None:
        parser.error("instance and parent are required when starting the panel host")
    try:
        main(args.instance, args.parent)
    except (OSError, RuntimeError) as error:
        atomic_write(args.instance / "status.json",
                     json.dumps({"message": str(error), "panels": []}).encode())
        sys.exit(1)
