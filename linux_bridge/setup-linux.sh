#!/usr/bin/env bash
# Run from the source tree. The app also carries a copy for its own setup buttons.
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]:-$0}")" && pwd)"

as_root() {
    if (( EUID == 0 )); then
        "$@"
    elif [[ "${RAYLIMINAL_GUI_SETUP:-}" == 1 ]]; then
        if ! command -p -v pkexec >/dev/null; then
            echo 'Graphical setup requires the polkit pkexec command.' >&2
            return 1
        fi
        local executable
        executable="$(command -p -v "$1")"
        shift
        command -p pkexec "$executable" "$@"
    else
        sudo -- "$@"
    fi
}

has_python() {
    command -v python3 >/dev/null && python3 -c 'import sys; sys.exit(sys.version_info < (3, 8))'
}

install_packages() {
    local scope="$1"
    local -a manager tracking panels desktop_windows kwin_build
    # KWin looks for more than its own development package installs.
    if command -v apt-get >/dev/null; then
        manager=(apt-get install)
        kwin_build=(cmake extra-cmake-modules g++ make pkgconf kwin-dev libdrm-dev libwayland-dev qt6-declarative-dev)
        tracking=(python3)
        panels=(xvfb libx11-6 libxtst6 openbox)
        desktop_windows=(python3-gi gir1.2-gstreamer-1.0 gir1.2-gst-plugins-base-1.0 gstreamer1.0-plugins-base gstreamer1.0-pipewire)
    elif command -v dnf >/dev/null; then
        manager=(dnf install)
        kwin_build=(cmake extra-cmake-modules gcc-c++ make pkgconf-pkg-config kwin-devel libdrm-devel wayland-devel qt6-qtdeclarative-devel)
        tracking=(python3)
        panels=(xorg-x11-server-Xvfb libX11 libXtst openbox)
        desktop_windows=(python3-gobject gstreamer1-plugins-base pipewire-gstreamer)
    elif command -v pacman >/dev/null; then
        manager=(pacman -S --needed)
        kwin_build=(cmake extra-cmake-modules gcc make pkgconf kwin qt6-declarative)
        tracking=(python)
        panels=(xorg-server-xvfb libx11 libxtst openbox)
        desktop_windows=(python-gobject gst-plugins-base gst-plugin-pipewire)
    else
        echo 'Install Python 3.8+ and any missing app-panel libraries with your package manager.' >&2
        return 1
    fi

    if [[ "${RAYLIMINAL_GUI_SETUP:-}" == 1 ]]; then
        if [[ "${manager[0]}" == pacman ]]; then
            manager+=(--noconfirm)
        else
            manager+=(-y)
        fi
    fi

    case "$scope" in
        kwin_build) as_root "${manager[@]}" "${kwin_build[@]}" ;;
        panels) as_root "${manager[@]}" "${tracking[@]}" "${panels[@]}" ;;
        desktop_windows) as_root "${manager[@]}" "${tracking[@]}" "${desktop_windows[@]}" ;;
        *) as_root "${manager[@]}" "${tracking[@]}" ;;
    esac
}

check_dependencies() {
    local helper="$script_dir/panel_host.py"
    if [[ ! -r "$helper" ]]; then
        echo 'Keep setup-linux.sh and panel_host.py in the same folder.' >&2
        return 2
    fi
    if ! has_python; then
        echo 'Missing: Python 3.8 or newer. The other dependencies require Python to check.'
        return 1
    fi
    local missing
    if missing="$(python3 "$helper" --check)"; then
        echo 'Linux app panel dependencies are ready.'
        return 0
    fi
    if [[ -n "$missing" ]]; then
        echo "Missing: $missing"
    else
        echo 'Could not check Linux app panel dependencies.' >&2
    fi
    return 1
}

setup_tracking() {
    local rule="$script_dir/70-rayliminal.rules"
    if [[ ! -r "$rule" ]] || ! command -v udevadm >/dev/null; then
        echo 'USB tracking setup requires the bundled 70-rayliminal.rules and udevadm.' >&2
        return 1
    fi
    if ! has_python; then
        install_packages tracking
        has_python || { echo 'Python 3.8 or newer is required for USB tracking.' >&2; return 1; }
    fi
    # One root command, so the password prompt appears once. It gets the text and not the file, which could change meanwhile.
    as_root sh -c 'set -e; f=/etc/udev/rules.d/70-rayliminal.rules; mkdir -p "${f%/*}"
        printf "%s\n" "$1" >"$f.new"; chmod 644 "$f.new"; mv -f "$f.new" "$f"
        udevadm control --reload-rules' rayliminal-setup "$(<"$rule")"
    echo 'RayLiminal USB permissions installed. Unplug the glasses and reconnect them.'
}

kwin_version() {
    kwin_wayland --version 2>/dev/null | awk '/^kwin / { print $2 }'
}

kwin_pointer_path() {
    local plugin_dir
    # Another Qt may come first in PATH, but KWin uses the one of the system.
    if command -p -v qtpaths6 >/dev/null; then
        plugin_dir="$(command -p qtpaths6 --plugin-dir)" || return
    elif command -v qtpaths6 >/dev/null; then
        plugin_dir="$(qtpaths6 --plugin-dir)" || return
    elif [[ "$(uname -m)" == x86_64 && -d /usr/lib/x86_64-linux-gnu/qt6/plugins ]]; then
        plugin_dir=/usr/lib/x86_64-linux-gnu/qt6/plugins
    else
        return 1
    fi
    [[ -n "$plugin_dir" ]] || return 1
    printf '%s/kwin/effects/plugins/rayliminal-pointer.so\n' "$plugin_dir"
}

running_kwin_version() {
    gdbus call --session --timeout 2 --dest org.kde.KWin --object-path /KWin \
        --method org.kde.KWin.supportInformation 2>/dev/null | sed -n 's/.*\\nKWin version: \([^\\]*\)\\n.*/\1/p'
}

# What the pointer still needs: "update VERSION", "login drag", "login mouse", or nothing.
kwin_pointer_state() {
    local current plugin running
    current="$(kwin_version)" || return 0
    plugin="$(kwin_pointer_path)" || return 0
    [[ -n "$current" && -f "$plugin" && -r "$plugin" ]] || return 0
    running="$(running_kwin_version)"
    [[ -n "$running" ]] || return 0
    if ! pointer_matches "$plugin" "$current"; then
        # A package update can finish while the previous compositor is still running.
        [[ "$running" != "$current" ]] || printf 'update %s\n' "$current"
    elif [[ "$(pointer_loaded)" == '(true,)' ]]; then
        pointer_is_current || echo 'login drag'
    elif [[ "$running" != "$current" ]]; then
        echo 'login mouse'
    fi
}

# KWin keeps the code of an effect it has loaded, even after the file is replaced.
pointer_is_current() {
    local info
    info="$(gdbus call --session --timeout 2 --dest org.kde.KWin --object-path /Effects \
        --method org.kde.kwin.Effects.supportInformation rayliminal-pointer 2>/dev/null)" || return 0
    [[ "$info" == *'\nrevision: 3\n'* ]]
}

setup_kwin_pointer() {
    local bundle="$1" current plugin
    current="$(kwin_version)" || current=""
    if [[ -z "$current" ]]; then
        echo 'Could not determine the installed KWin version.' >&2
        return 1
    fi
    plugin="$(kwin_pointer_path)" || {
        echo 'Could not find the Qt 6 plugin directory.' >&2
        return 1
    }
    if pointer_matches "$plugin" "$current"; then
        load_kwin_pointer
        return
    fi
    if pointer_matches "$bundle/rayliminal-pointer.so" "$current"; then
        install_pointer "$bundle/rayliminal-pointer.so" "$plugin"
    else
        build_and_install_pointer "$current" "$plugin"
    fi
    load_kwin_pointer
}

# The file belongs to the user and could change during the password prompt, so root checks its own copy.
install_pointer() {
    as_root sh -c 'install -D -m 0644 -- "$1" "$2.new" || exit
        if [ "$(sha256sum <"$2.new")" = "$3" ]; then
            mv -f -- "$2.new" "$2"
        else
            rm -f -- "$2.new"
            echo "The KDE pointer changed during its installation. Try again." >&2
            exit 1
        fi' rayliminal-setup "$1" "$2" "$(sha256sum <"$1")"
}

pointer_loaded() {
    gdbus call --session --dest org.kde.KWin --object-path /Effects \
        --method org.kde.kwin.Effects.isEffectLoaded rayliminal-pointer 2>/dev/null || true
}

pointer_matches() {
    [[ -f "$1" && -r "$1" && -n "$2" ]] || return 1
    python3 -I - "$1" "$2" <<'PYTHON'
import re
import sys
from pathlib import Path

filename, version = sys.argv[1:]
iid = b"org.kde.kwin.EffectPluginFactory" + version.encode("ascii")
effect = Path(filename).read_bytes()
# The same text is in spatial_pointer.cpp.
current = b"RayLiminalPointerRevision=3\0" in effect
sys.exit(0 if current and re.search(re.escape(iid) + rb"(?![.0-9A-Za-z_+-])", effect) else 1)
PYTHON
}

build_and_install_pointer() (
    local version="$1" plugin="$2" build
    if [[ ! -r "$script_dir/kwin_effect/CMakeLists.txt" ]]; then
        echo 'The KWin pointer source is missing from this build.' >&2
        return 1
    fi
    if (( EUID == 0 )); then
        echo 'Run the KWin build as your regular desktop user.' >&2
        return 1
    fi
    build="$(mktemp -d)"
    trap 'rm -rf -- "$build"' EXIT
    local -a configure=(cmake -S "$script_dir/kwin_effect" -B "$build"
        -DCMAKE_BUILD_TYPE=Release "-DRAYLIMINAL_KWIN_VERSION=$version")
    if ! command -v cmake >/dev/null || ! "${configure[@]}"; then
        install_packages kwin_build
        "${configure[@]}" || {
            echo "Could not configure the pointer for KWin $version. See setup.log for the build error." >&2
            return 1
        }
    fi
    cmake --build "$build" --parallel 2
    if ! pointer_matches "$build/rayliminal-pointer.so" "$version"; then
        echo "The built pointer does not match KWin $version." >&2
        return 1
    fi
    install_pointer "$build/rayliminal-pointer.so" "$plugin"
)

load_kwin_pointer() {
    kwriteconfig6 --file kwinrc --group Plugins --key rayliminal-pointerEnabled true
    gdbus call --session --dest org.kde.KWin --object-path /Effects \
        --method org.kde.kwin.Effects.loadEffect rayliminal-pointer >/dev/null
    if [[ "$(pointer_loaded)" != '(true,)' ]]; then
        if [[ "$(running_kwin_version)" != "$(kwin_version)" ]]; then
            echo 'KDE spatial pointer installed. Log out and back in to start using it.'
            return
        fi
        echo 'KWin could not load the installed RayLiminal pointer effect. Check the KDE session log.' >&2
        return 1
    fi
    if pointer_is_current; then
        echo 'KDE spatial pointer installed and active.'
    else
        echo 'KDE spatial pointer updated. Log out and back in to start using it.'
    fi
}

desktop_shortcut() {
    python3 -I - "$1" "$2" "$3" <<'PYTHON'
import configparser
import os
from pathlib import Path
import shlex
import shutil
import sys
import tempfile

mode, executable, picture = sys.argv[1:]
data = Path(os.environ.get("XDG_DATA_HOME", ""))
if not data.is_absolute():
    data = Path.home() / ".local/share"
entry = data / "applications/io.github.rikka_chunibyo.RayLiminal.desktop"
icon = data / "icons/hicolor/256x256/apps/io.github.rikka_chunibyo.RayLiminal.png"
marker = "X-RayLiminal-Managed=true"

if entry.is_symlink() or (entry.exists() and (not entry.is_file() or marker not in entry.read_text().splitlines())):
    sys.exit("The shortcut exists and is managed outside RayLiminal.")
if mode == "--remove-shortcut":
    entry.unlink(missing_ok=True)
    icon.unlink(missing_ok=True)
    print("RayLiminal shortcut removed.")
    sys.exit(0)

app = Path(executable)
if not app.is_absolute() or not app.is_file() or not os.access(app, os.X_OK):
    sys.exit("The RayLiminal executable was moved. Open it again to create a shortcut.")

def opens_app(path):
    """Whether another visible launcher already starts this copy of RayLiminal, also through a link."""
    launcher = configparser.ConfigParser(interpolation=None, strict=False)
    try:
        launcher.read_string(path.read_text(encoding="utf-8"))
        section = launcher["Desktop Entry"]
        if "true" in (section.get("NoDisplay", ""), section.get("Hidden", "")):
            return False
        command = shlex.split(section.get("Exec", ""))
        return bool(command) and os.path.isabs(command[0]) and os.path.samefile(command[0], app)
    except (OSError, ValueError, KeyError, configparser.Error):
        return False

folders = [data] + [Path(name) for name in (os.environ.get("XDG_DATA_DIRS") or "/usr/local/share:/usr/share").split(":") if name]
if any(path != entry and path.is_file() and opens_app(path)
       for folder in folders for path in (folder / "applications").glob("*.desktop")):
    print("RayLiminal is already in the app launcher.")
    sys.exit(0)

def stable_path(app):
    """The path through a link beside the app folder, such as RayLiminal -> RayLiminal-1.0, which outlives an update."""
    try:
        for link in sorted(app.parent.parent.iterdir()):
            if (link.is_symlink() and link.lstat().st_uid in (0, os.getuid())
                    and link.is_dir() and link.samefile(app.parent)):
                return link / app.name
    except OSError:
        pass
    return app

def field(value):
    return value.replace(chr(92), chr(92) * 2).replace(chr(10), chr(92) + "n").replace(chr(13), chr(92) + "r").replace(chr(9), chr(92) + "t")

exec_value = str(stable_path(app)).replace("%", "%%")
for char in (chr(92), '"', chr(96), chr(36)):
    exec_value = exec_value.replace(char, chr(92) + char)

# The icon stays in place when the app folder is replaced.
icon.parent.mkdir(parents=True, exist_ok=True)
shutil.copyfile(picture, icon)
entry.parent.mkdir(parents=True, exist_ok=True)
with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=entry.parent, delete=False) as file:
    pending = Path(file.name)
    file.write(
        "[Desktop Entry]\nType=Application\nName=RayLiminal\n"
        "Comment=Spatial workspace for glasses and VR\n"
        f'Exec="{field(exec_value)}"\nIcon={field(str(icon))}\n'
        "Terminal=false\nCategories=Utility;\n"
        f"{marker}\n"
    )
try:
    pending.replace(entry)
finally:
    pending.unlink(missing_ok=True)
print("RayLiminal shortcut created.")
PYTHON
}

case "${1:-}" in
    --create-shortcut|--remove-shortcut)
        desktop_shortcut "$1" "${4:-}" "${5:-}"
        exit ;;
    --full-kde)
        bash "$0" "${3:---desktop-windows}"
        if ! cmp -s "$script_dir/70-rayliminal.rules" /etc/udev/rules.d/70-rayliminal.rules; then
            setup_tracking
        fi
        setup_kwin_pointer "${2:?Expected the effect bundle directory}"
        exit ;;
    --full-linux)
        bash "$0"
        if ! cmp -s "$script_dir/70-rayliminal.rules" /etc/udev/rules.d/70-rayliminal.rules; then
            setup_tracking
        fi
        exit ;;
    --check) check_dependencies; exit ;;
    --pointer-state) kwin_pointer_state; exit ;;
    --check-kwin-pointer) pointer_matches "${2:?Expected the effect file}" "${3:?Expected the KWin version}"; exit ;;
    --tracking) setup_tracking; exit ;;
    --kwin-pointer) setup_kwin_pointer "${2:?Expected the effect bundle directory}"; exit ;;
    --desktop-windows|--gpu-capture)
        check_flag=--check
        [[ "$1" != --gpu-capture ]] || check_flag=--check-gpu
        if ! has_python || ! python3 "$script_dir/desktop_window.py" "$check_flag"; then
            install_packages desktop_windows
        fi
        python3 "$script_dir/desktop_window.py" "$check_flag"
        echo 'Linux desktop window capture dependencies are ready.'
        exit ;;
    "") ;;
    *) echo "Usage: $0 [--check | --tracking | --desktop-windows | --gpu-capture | --full-linux | --full-kde DIRECTORY [--gpu-capture] | --kwin-pointer DIRECTORY]" >&2; exit 2 ;;
esac

if check_dependencies; then
    exit 0
else
    check_status=$?
    if (( check_status != 1 )); then
        exit "$check_status"
    fi
fi
install_packages panels
check_dependencies
