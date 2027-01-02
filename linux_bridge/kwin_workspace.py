"""Arrange portal-created KWin outputs with small KWin scripts."""

import contextlib
import fcntl
import json
import os
from pathlib import Path
import re
import statistics
import subprocess
import tempfile
import time
import uuid


SERVICE = "org.kde.KWin"
SCRIPTING = "org.kde.kwin.Scripting"
CALLBACK = "org.rayliminal.Workspace"
CALLBACK_PATH = "/org/rayliminal/Workspace"
VIRTUAL_PREFIX = "Virtual-virtual-xdp-kde-"
SWITCH_ACTION = "RayLiminalSwitchInput"
SWITCH_KEY = "Meta+Shift+G"
CLOSE_KEY = "Meta+Shift+X"
REMOVE_KEY = "Meta+Shift+Backspace"
# Sent to the app as they are. R and S with Meta+Shift belong to Spectacle, and the arrows to KWin.
WORKSPACE_KEYS = {
    "recenter": ("RayLiminalRecenter", "Recenter the RayLiminal workspace", "Meta+Shift+C"),
    "maximize": ("RayLiminalMaximize", "Maximize or restore the RayLiminal screen in use", "Meta+Shift+M"),
    "follow": ("RayLiminalFollow", "Let the RayLiminal screen in use follow your head or stay", "Meta+Shift+F"),
    "hide": ("RayLiminalHide", "Hide or show everything in the RayLiminal glasses view", "Meta+Shift+H"),
}
OUTPUTS = "send(workspace.screens.map(output => output.name));"
WATCH_SIZE = """
const output = workspace.screens.find(candidate => candidate.name === target.output);
if (output) {
    const report = () => send({width: output.geometry.width, height: output.geometry.height,
                               scale: output.devicePixelRatio});
    output.geometryChanged.connect(report);
    output.scaleChanged.connect(report);
    report();
}
"""

WATCH_GEOMETRY = """
let watched = [];
const report = () => send(workspace.screens.map(({name, geometry: area}) =>
    ({name, x: area.x, y: area.y, width: area.width, height: area.height})));
const watch = () => {
    for (const output of workspace.screens) {
        if (!watched.includes(output)) output.geometryChanged.connect(report);
    }
    watched = [...workspace.screens];
    report();
};
workspace.screensChanged.connect(watch);
watch();
"""

# The three kinds of outputs: our virtual ones, the one that shows the glasses view, and normal ones.
OUTPUT_KINDS = """
const findScene = () => workspace.windowList().find(window =>
    window.pid === target.pid && String(window.caption) === "RayLiminal Spatial Output");
const isVirtual = output => output && output.name.startsWith("%s");
const showsScene = output => {
    const scene = findScene();
    return output && scene && output === scene.output;
};
// Without glasses the view covers the only real screen. That screen is then the desktop as well.
const isNormal = output => output && !isVirtual(output)
    && (!showsScene(output) || workspace.screens.filter(other => !isVirtual(other)).length === 1);
const outputUnder = ({x, y}) => workspace.screens.find(({geometry: area}) =>
    x >= area.x && x < area.x + area.width && y >= area.y && y < area.y + area.height);
""" % VIRTUAL_PREFIX

PLACE_PRESENTATION = OUTPUT_KINDS + """
const output = workspace.screens.find(screen => screen.name === target.output && !isVirtual(screen));
let placed = false;
let requested = false;
const move = () => {
    const scene = findScene();
    if (requested || !scene) return;
    requested = true;
    const finish = () => {
        if (placed || !scene.output || scene.output.name !== output.name) return;
        placed = true;
        scene.fullScreen = true;
        send({placed: true, output: scene.output.name});
    };
    scene.outputChanged.connect(finish);
    if (!scene.output || scene.output.name !== output.name) workspace.sendClientToScreen(scene, output);
    finish();
};
if (output) {
    workspace.windowAdded.connect(window => {
        if (window.pid === target.pid) window.captionChanged.connect(move);
        move();
    });
    move();
} else {
    send({placed: false});
}
"""

# Runs from the first time the glasses view or a screen opens until RayLiminal closes.
SHORTCUTS = OUTPUT_KINDS + """
const onPress = (name, text, key, run) => registerShortcut(name, text, key, action => {
    // Held keys would repeat it, and so undo it again.
    action.autoRepeat = false;
    run();
});
// The mouse may still be on a normal screen because it never entered the glasses view.
onPress("%s", "Switch keyboard and mouse between RayLiminal and the desktop", "%s", () => {
    const output = outputUnder(workspace.cursorPos);
    send(findScene() && (isVirtual(output) || showsScene(output)) ? "desktop" : "glasses");
});
onPress("RayLiminalCloseView", "Close the RayLiminal glasses view", "%s", () => send("close"));
const ready = onPress("RayLiminalRemoveScreens", "Remove all RayLiminal screens", "%s", () => send("release"));
for (const [action, names] of Object.entries(%s)) onPress(...names, () => send(action));
send(ready ? "ready" : "unavailable");

// When the glasses are unplugged, KWin moves the view to another monitor, where it would cover the desktop.
// Hide it before KWin draws that monitor again.
let watched = null;
let home = "";
const isConnected = name => workspace.screens.some(output => output.name === name);
const followScene = () => {
    if (watched.output && isConnected(home)) home = watched.output.name;
};
const watchScene = () => {
    const scene = findScene();
    if (!scene || scene === watched) return;
    watched = scene;
    home = scene.output ? scene.output.name : "";
    scene.outputChanged.connect(followScene);
};
workspace.windowAdded.connect(window => {
    if (window.pid === target.pid) window.captionChanged.connect(watchScene);
    watchScene();
});
workspace.screensChanged.connect(() => {
    const scene = findScene();
    if (!scene || scene.minimized || isConnected(home)) return;
    scene.minimized = true;
    send("lost");
});
watchScene();
""" % (SWITCH_ACTION, SWITCH_KEY, CLOSE_KEY, REMOVE_KEY, json.dumps(WORKSPACE_KEYS))

# Runs as long as the glasses view is open, and starts again when keyboard and mouse change sides.
PLACE_WINDOWS = OUTPUT_KINDS + """
// Plasma opens its launcher on a screen with a panel, and new windows follow the launcher.
// In the glasses, bring both to the screen that has the mouse, or had it before the toolbar.
// On the desktop, KWin may still use the screen in the glasses that was active last.
let focused = workspace.activeWindow;
let last = isVirtual(focused?.output) ? focused.output.name : "";
const focusedScreen = () => workspace.screens.find(output => isVirtual(output) && output.name === target.selected)
    || workspace.screens.find(({name}) => name === last) || workspace.screens.find(isVirtual);
const nameFor = window => {
    if (target.side === "desktop") {
        const normal = isNormal(window.output) ? window.output : workspace.screens.find(isNormal);
        return normal ? normal.name : "";
    }
    const output = outputUnder(workspace.cursorPos);
    if (isVirtual(output)) return output.name;
    if (!showsScene(output)) return "";
    return focusedScreen()?.name || "";
};
workspace.windowActivated.connect(window => {
    if (window && isVirtual(window.output)) last = window.output.name;
    if (!window || (!window.appletPopup && !window.dock)) focused = window;
});
workspace.windowAdded.connect(window => {
    if (window.pid === target.pid || window.dock) return;
    if (!window.appletPopup && (window.transient || !window.normalWindow)) return;
    const popupTarget = () => {
        const pointer = outputUnder(workspace.cursorPos);
        if (target.side === "desktop") {
            // KDE can reuse the last output. Return a misplaced applet popup to the desktop.
            return isVirtual(window.output)
                ? ((isNormal(pointer) ? pointer : workspace.screens.find(isNormal))?.name || "")
                : "";
        }
        if (isVirtual(pointer)) return pointer.name;
        // Meta stays with KDE. Its launcher should still reach the selected
        // virtual screen when keyboard focus is on the glasses toolbar.
        if (showsScene(pointer) && (focused === findScene() || isVirtual(focused?.output))) {
            return focusedScreen()?.name || "";
        }
        return "";
    };
    const name = window.appletPopup ? popupTarget() : nameFor(window);
    if (!name) return;
    const move = () => {
        const output = workspace.screens.find(candidate => candidate.name === name);
        if (output && window.output !== output) workspace.sendClientToScreen(window, output);
    };
    move();
    // Keep an in-use launcher on its virtual screen as Plasma resizes it.
    if (window.appletPopup) {
        window.outputChanged.connect(() => {
            if (popupTarget() === name) move();
        });
    }
});
"""

# KWin itself would use the nearest output. That can be the one behind the glasses view.
CLEAR_OUTPUT = OUTPUT_KINDS + """
const normal = workspace.screens.find(isNormal);
for (const window of normal ? workspace.windowList() : []) {
    if (window.normalWindow && window.output && window.output.name === target.output) {
        workspace.sendClientToScreen(window, normal);
    }
}
send(true);
"""

FOCUS = OUTPUT_KINDS + """
const scene = findScene();
const active = workspace.activeWindow;
const result = {resume: active && isVirtual(active.output) ? String(active.internalId) : "", dx: 0, dy: 0};
let area = null;
if (target.side === "desktop") {
    // The topmost window is the one that was used last.
    const next = [...workspace.stackingOrder].reverse().find(window =>
        window !== scene && window.normalWindow && !window.minimized && isNormal(window.output)
        && (window.onAllDesktops || window.desktops.includes(workspace.currentDesktop)));
    const screen = workspace.screens.find(isNormal);
    area = next ? next.frameGeometry : screen ? screen.geometry : null;
    workspace.activeWindow = next || null;
} else if (scene) {
    // While the view is hidden, no app may get what is typed.
    const app = target.side === "hidden" ? null : workspace.windowList().find(window =>
        String(window.internalId) === target.resume && isVirtual(window.output));
    area = scene.frameGeometry;
    // Desktop windows can lie over the view if both are on the same screen.
    workspace.raiseWindow(scene);
    workspace.activeWindow = app || scene;
}
const pointer = workspace.cursorPos;
const isThere = target.side === "desktop" && isNormal(outputUnder(pointer));
if (area && !isThere && !(pointer.x >= area.x && pointer.x < area.x + area.width
                          && pointer.y >= area.y && pointer.y < area.y + area.height)) {
    result.dx = area.x + area.width / 2 - pointer.x;
    result.dy = area.y + area.height / 2 - pointer.y;
}
send(result);
"""



def arrange(panels, sizes, origin):
    """Place monitors like the windows in the glasses, without gaps that would stop the mouse.

    Panels have their middle and size in degrees, with y up. Sizes and the result are in desktop pixels.
    """
    rows = []
    for panel in sorted(panels, key=lambda panel: -panel["y"]):
        row = rows[-1] if rows else []
        level = statistics.mean(other["y"] for other in row) if row else 0
        if row and level - panel["y"] < min(other["height"] for other in (*row, panel)) / 2:
            row.append(panel)
        else:
            rows.append([panel])
    scale = statistics.median(sizes[panel["output"]][0] / panel["width"] for panel in panels)
    places = {}
    top = 0
    above = None
    for row in rows:
        row.sort(key=lambda panel: panel["x"])
        widths = [sizes[panel["output"]][0] for panel in row]
        height = max(sizes[panel["output"]][1] for panel in row)
        starts = [sum(widths[:index]) for index in range(len(row))]
        left = statistics.mean(panel["x"] * scale - width / 2 - start
                               for panel, width, start in zip(row, widths, starts))
        if above:
            # Line up with the row above if they nearly do, and always share an edge with it.
            nearest = min((edge - left - start for edge in above for start in starts), key=abs)
            if abs(nearest) < 0.15 * min(widths):
                left += nearest
            share = min(widths[0], widths[-1], above[-1] - above[0]) / 2
            left = min(max(left, above[0] + share - sum(widths)), above[-1] - share)
        for panel, start in zip(row, starts):
            inset = (height - sizes[panel["output"]][1]) // 2
            places[panel["output"]] = (left + start, top + inset)
        above = [left + start for start in (*starts, sum(widths))]
        top += height
    shift = min(x for x, _ in places.values())
    return {output: (origin[0] + round(x - shift), origin[1] + y) for output, (x, y) in places.items()}


@contextlib.contextmanager
def display_settings():
    """kscreen-doctor writes back the settings of all monitors, so let one process change them at a time."""
    path = Path(os.environ.get("XDG_RUNTIME_DIR") or tempfile.gettempdir()) / f"rayliminal-displays-{os.getuid()}.lock"
    with open(path, "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


class Workspace:
    def __init__(self, portal, directory):
        self.portal = portal
        self.gio, self.glib, self.bus = portal.gio, portal.glib, portal.bus
        self.directory = directory

    def call(self, path, interface, method, parameters=None, result=None, service=SERVICE):
        reply_type = self.glib.VariantType.new(result) if result else None
        return self.bus.call_sync(service, path, interface, method, parameters, reply_type,
                                  self.gio.DBusCallFlags.NONE, 3000, None)

    def start(self, script, target, receive, name):
        """Run a KWin script that passes its results to receive. Return the function that ends it."""
        variant = self.glib.Variant
        try:
            owner, = self.call("/org/freedesktop/DBus", "org.freedesktop.DBus", "GetNameOwner",
                               variant("(s)", (SERVICE,)), "(s)", service="org.freedesktop.DBus").unpack()
        except self.glib.Error as error:
            raise RuntimeError("RayLiminal could not connect to the Plasma window manager.") from error

        def report(_bus, sender, _path, _interface, _method, parameters, invocation):
            if sender != owner:
                invocation.return_dbus_error("org.rayliminal.Error.InvalidSender", "Expected KWin")
                return
            response, = parameters.unpack()
            invocation.return_value(None)
            receive(json.loads(response))

        schema = self.gio.DBusNodeInfo.new_for_xml(
            f'<node><interface name="{CALLBACK}"><method name="Report">'
            '<arg type="s" direction="in"/></method></interface></node>'
        )
        # Scripts can run side by side, so each one reports to its own path.
        callback_path = f"{CALLBACK_PATH}/{uuid.uuid4().hex}"
        registration = self.bus.register_object(
            callback_path, schema.interfaces[0], report, None, None,
        )
        path = None
        loaded = False

        def stop():
            if loaded:
                try:
                    self.call("/Scripting", SCRIPTING, "unloadScript", variant("(s)", (name,)), "(b)")
                except self.glib.Error:
                    pass
            self.bus.unregister_object(registration)
            if path is not None:
                path.unlink(missing_ok=True)

        try:
            with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", suffix=".js",
                                             dir=self.directory, delete=False) as file:
                path = Path(file.name)
                destination = json.dumps(self.bus.get_unique_name())
                file.write(f'const send = value => callDBus({destination}, "{callback_path}", '
                           f'"{CALLBACK}", "Report", JSON.stringify(value));\n')
                file.write("const target = " + json.dumps(target) + ";\n")
                file.write(script)
            # One with this name can be left from a run that did not end normally.
            self.call("/Scripting", SCRIPTING, "unloadScript", variant("(s)", (name,)), "(b)")
            script_id, = self.call("/Scripting", SCRIPTING, "loadScript",
                                   variant("(ss)", (str(path), name)), "(i)").unpack()
            if script_id < 0:
                raise RuntimeError("KWin could not load RayLiminal's window script.")
            loaded = True
            # KWin numbers a script by how many are loaded, so two can get the same number, and running
            # it by number then reaches the wrong one. This runs every script that does not run yet.
            self.call("/Scripting", SCRIPTING, "start")
        except BaseException:
            stop()
            raise
        return stop

    def run(self, script, target=None, on_event=None):
        received = []
        loop = self.glib.MainLoop()

        def receive(response):
            if on_event is None:
                received.append(response)
                loop.quit()
            else:
                on_event(response)

        def expire():
            loop.quit()
            return self.glib.SOURCE_CONTINUE

        name = "rayliminal-" + uuid.uuid4().hex if on_event is None else "rayliminal-pointer-release"
        stop = self.start(script, target, receive, name)
        timeout = None
        try:
            if on_event is None:
                timeout = self.glib.timeout_add_seconds(3, expire)
            self.portal.waiter = loop
            # The worker can already have been gone before this loop existed.
            if not self.portal.cancelled:
                loop.run()
            if on_event is not None:
                return None
            if not received:
                raise RuntimeError("KWin did not finish the window request.")
            return received[0]
        finally:
            self.portal.waiter = None
            if timeout is not None:
                self.glib.source_remove(timeout)
            stop()

    def watch_size(self, output, resized):
        """Report the logical size and scale of an output now and after every change."""
        return self.start(WATCH_SIZE, {"output": output}, resized, "rayliminal-" + uuid.uuid4().hex)

    def reset_output(self, output, rotation="none"):
        """Replace the rotation and scale that Plasma remembered for our own virtual monitor."""
        if not output.startswith(VIRTUAL_PREFIX):
            return
        self.change_outputs({output: (f"rotation.{rotation}", "scale.1")})

    def move_outputs(self, places):
        self.change_outputs({output: (f"position.{x},{y}",) for output, (x, y) in places.items()})

    def watch_geometry(self, changed):
        """Report the place and size of all outputs now and after every change."""
        return self.start(WATCH_GEOMETRY, None, changed, "rayliminal-geometry")

    @staticmethod
    def change_outputs(changes):
        """Change settings of our own virtual monitors. Without success they stay as they are."""
        changes = {output: settings for output, settings in changes.items() if output.startswith(VIRTUAL_PREFIX)}
        if not changes:
            return
        try:
            with display_settings():
                listing = subprocess.run(["kscreen-doctor", "-o"], capture_output=True, text=True, timeout=5).stdout
                listing = re.sub(r"\x1b\[[\d;]*m", "", listing)
                command = []
                for output, settings in changes.items():
                    # The name can contain dots, which kscreen-doctor uses as separators. The UUID has none.
                    found = re.findall(rf"^Output: \d+ {re.escape(output)} ([^\s.]+)$", listing, re.MULTILINE)
                    if len(found) == 1:
                        command += [f"output.{found[0]}.{setting}" for setting in settings]
                if command:
                    subprocess.run(["kscreen-doctor", *command], capture_output=True, timeout=5)
        except (OSError, subprocess.SubprocessError):
            pass

    def forget_old_shortcut(self):
        """Older versions wanted Meta+Shift+Escape, which KWin 6.6 has itself, so the entry in KDE has no key."""
        try:
            self.call("/kglobalaccel", "org.kde.KGlobalAccel", "unregister",
                      self.glib.Variant("(ss)", ("kwin", "RayLiminalReleasePointer")), "(b)",
                      service="org.kde.kglobalaccel")
        except self.glib.Error:
            pass

    def outputs(self):
        # KScreen can list outputs without loading a transient KWin script. That matters
        # when the portal creates a pre-approved monitor while other scripts are starting.
        try:
            listing = subprocess.run(["kscreen-doctor", "-j"], capture_output=True,
                                     text=True, timeout=2, check=True)
            values = json.loads(listing.stdout)["outputs"]
            return [output["name"] for output in values if output.get("connected", True)]
        except (OSError, subprocess.SubprocessError, ValueError, TypeError, KeyError):
            return self.run(OUTPUTS)

    def new_output(self, previous, owner=""):
        expected = VIRTUAL_PREFIX + owner if owner else ""
        deadline = time.monotonic() + 8
        while time.monotonic() < deadline and not self.portal.cancelled and not self.portal.closed:
            try:
                added = [name for name in self.outputs()
                         if name.startswith(VIRTUAL_PREFIX) and name not in previous]
            except (RuntimeError, self.glib.Error):
                added = []
            if expected in added:
                return expected
            if len(added) == 1 and (not expected or added[0].startswith(expected + "-")):
                return added[0]
            time.sleep(0.15)
        raise RuntimeError("RayLiminal could not identify the new Plasma virtual monitor.")

    def clear(self, output, parent):
        """Bring the windows on our output to a normal screen before the output goes away."""
        try:
            self.run(CLEAR_OUTPUT, {"output": output, "pid": parent})
        except (RuntimeError, self.glib.Error):
            pass  # KWin then moves them itself.
