#!/usr/bin/env python3
"""Installs a downloaded RayLiminal package over the running copy.

"check" and "prepare" run while the app is open and only add a hidden folder.
"discard" removes that folder again. "finish" waits for the app to close, switches to the new version and opens it.
"""

import base64
import fcntl
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time

APP = "RayLiminal.x86_64"
# Everything that Linux packages have had in them, see build.sh.
BUNDLED = (APP, "rayliminal_gpu.so", "rayliminal_gpu.gdextension", "rayliminal-pointer.so", "OFL-RayLiminalSansSC.txt",
           "rayliminal.png", "kwin-version.txt")
SIZE_LIMIT = 1024 ** 3
# In the folder of a new version for as long as the old one may still be in use.
UNFINISHED = ".unfinished-update"


class UpdateError(Exception):
    """A reason the user can read."""


def staging_folder(app, current, version):
    """Always where a rename reaches the new place, even if the app folder is a mount of its own."""
    parent = app.parent if target_folder(app, current, version) == app.parent else app.parent.parent
    return parent / ".rayliminal-update"


def can_install(app, current, version):
    return (app.name == APP and app.is_absolute() and app.is_file() and app.parent.parent != app.parent
            and all(os.access(folder, os.R_OK | os.W_OK | os.X_OK)
                    for folder in (app.parent, staging_folder(app, current, version).parent)))


def target_folder(app, current, version):
    """A folder named after its version makes way for a new one. Any other folder keeps its name."""
    folder = app.parent
    if folder.name.endswith("-" + current):
        return folder.with_name(folder.name[:-len(current)] + version)
    return folder


def check_target(app, target):
    """What an interrupted update left there can go."""
    if target != app.parent and os.path.lexists(target) and not (target / UNFINISHED).is_file():
        raise UpdateError("The folder for the new version already exists.")


def lock(staging):
    """Keeps other updates away until this process ends or closes the result. Returns None if one is running."""
    folder = os.open(staging.parent, os.O_RDONLY)
    try:
        fcntl.flock(folder, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        os.close(folder)
        return None
    except OSError:
        pass  # Some network folders have no locks.
    return folder


def clear(folder):
    if folder.is_symlink() or folder.is_file():
        folder.unlink()
    elif folder.exists():
        shutil.rmtree(folder)


def unpack(package, folder):
    """Packages are flat. Anything else in one is a reason to stop."""
    total = 0
    with tarfile.open(package, "r:gz") as archive:
        for member in archive:
            name = member.name[2:] if member.name.startswith("./") else member.name
            if member.isdir() and name in ("", "."):
                continue
            total += member.size
            if not member.isreg() or not name or "/" in name or name in (".", "..") or total > SIZE_LIMIT:
                raise UpdateError("The downloaded package is damaged.")
            with archive.extractfile(member) as source, open(folder / name, "xb") as file:
                shutil.copyfileobj(source, file)
                file.flush()
                os.fsync(file.fileno())
            (folder / name).chmod(0o755 if member.mode & 0o100 else 0o644)


def starts(app):
    """Runs the self-test of a new version, apart from the settings, desktop and open copy of the user."""
    home = tempfile.mkdtemp(prefix="rayliminal-update-")
    hidden = ("DISPLAY", "WAYLAND_DISPLAY", "DBUS_SESSION_BUS_ADDRESS", "XDG_CURRENT_DESKTOP", "XDG_SESSION_TYPE")
    environment = {name: value for name, value in os.environ.items() if name not in hidden}
    for name in ("HOME", "XDG_RUNTIME_DIR", "XDG_DATA_HOME", "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "XDG_STATE_HOME"):
        environment[name] = home
    try:
        test = subprocess.run([str(app), "--headless", "--", "--smoke-test"], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, timeout=30, cwd=home, env=environment)
        return b"smoke test: passed" in test.stdout
    except (OSError, subprocess.TimeoutExpired):
        return False
    finally:
        shutil.rmtree(home, ignore_errors=True)


def prepare(app, current, version, package, digest):
    if not can_install(app, current, version):
        raise UpdateError("RayLiminal cannot change its own folder.")
    check_target(app, target_folder(app, current, version))
    checksum = hashlib.sha256()
    with open(package, "rb") as file:
        for block in iter(lambda: file.read(1 << 20), b""):
            checksum.update(block)
    if checksum.hexdigest() != digest:
        raise UpdateError("The download does not match its checksum.")
    staging = staging_folder(app, current, version)
    locked = lock(staging)
    if locked is None:
        raise UpdateError("Another update is already running.")
    try:
        clear(staging)
        staging.mkdir(mode=0o700)
        unpack(package, staging)
        # A copy that does not work here must not replace one that does.
        if not starts(staging / APP):
            raise UpdateError("The new version does not start on this computer.")
    except BaseException:
        shutil.rmtree(staging, ignore_errors=True)
        raise
    finally:
        os.close(locked)


def links_to(folder):
    links = []
    for link in folder.parent.iterdir():
        try:
            if link.is_symlink() and link.lstat().st_uid == os.getuid() and link.samefile(folder):
                links.append(link)
        except OSError:
            pass  # It leads nowhere, or to a place that cannot be read.
    return links


def point(link, folder):
    """Replace the link in one step, so that the shortcut never leads nowhere."""
    relative = not os.path.isabs(os.readlink(link))
    pending = link.with_name(f".{link.name}.new")
    if pending.is_symlink():
        pending.unlink()
    pending.symlink_to(folder.name if relative else folder)
    os.replace(pending, link)


def replace_files(staging, folder, names):
    """Puts everything back if one file cannot be replaced."""
    # The executable goes last. Until then the old version can still open, so it needs no backup.
    names = sorted(names, key=lambda name: name == APP)
    backup = staging / ".backup"
    backup.mkdir()
    for name in names[:-1]:
        if (folder / name).is_file():
            shutil.copy2(folder / name, backup / name, follow_symlinks=False)
    replaced = []
    try:
        for name in names:
            os.replace(staging / name, folder / name)
            replaced.append(name)
    except OSError:
        for name in replaced:
            if os.path.lexists(backup / name):
                os.replace(backup / name, folder / name)
            else:
                (folder / name).unlink()
        raise


def switch(app, current, version):
    """Returns the new executable. The old one still works if this fails."""
    staging, old = staging_folder(app, current, version), app.parent
    target = target_folder(app, current, version)
    names = [path.name for path in staging.iterdir()]
    if target == old:
        replace_files(staging, old, names)
        shutil.rmtree(staging, ignore_errors=True)
        leftover = set(BUNDLED) - set(names)
    else:
        check_target(app, target)
        (staging / UNFINISHED).touch()
        staging.chmod(old.stat().st_mode & 0o777)
        links = links_to(old)
        if os.path.lexists(target):
            # Links may already lead there, so it makes way in one step.
            target.rename(staging / ".interrupted")
        staging.rename(target)
        shutil.rmtree(target / ".interrupted", ignore_errors=True)
        moved = []
        try:
            for link in links:
                point(link, target)
                moved.append(link)
        except OSError:
            for link in moved:
                point(link, old)
            shutil.rmtree(target, ignore_errors=True)
            raise
        leftover = (*BUNDLED, UNFINISHED)
    # Only files that came with RayLiminal go. A folder with anything else in it stays.
    for name in leftover:
        try:
            (old / name).unlink()
        except OSError:
            pass
    if target != old:
        try:
            (target / UNFINISHED).unlink()
            old.rmdir()
        except OSError:
            pass
    return target / APP


def is_running(pid):
    try:
        os.readlink(f"/proc/{pid}/exe")
        return True
    except OSError:
        return False


def finish(app, current, version, pid, arguments, patience=60):
    deadline = time.monotonic() + patience
    staging = staging_folder(app, current, version)
    locked = lock(staging)
    while is_running(pid) or locked is None:
        if time.monotonic() > deadline:
            if locked is not None:
                clear(staging)
            return
        time.sleep(0.1)
        if locked is None:
            locked = lock(staging)
    environment = dict(os.environ)
    try:
        app = switch(app, current, version)
    except (OSError, UpdateError) as error:
        print(f"RayLiminal update: {error}", file=sys.stderr)
        environment["RAYLIMINAL_UPDATE_FAILED"] = "1"
        shutil.rmtree(staging, ignore_errors=True)
    os.chdir(app.parent)
    os.execve(app, [str(app), *arguments], environment)


def main():
    job = json.loads(base64.b64decode(sys.argv[1]))
    app, current, version = Path(job["app"]), job["current"], job["version"]
    if job["action"] == "finish":
        finish(app, current, version, job["pid"], job["arguments"])
        return
    problem = ""
    try:
        if job["action"] == "check":
            problem = "" if can_install(app, current, version) else "RayLiminal cannot change its own folder."
        elif job["action"] == "discard":
            staging = staging_folder(app, current, version)
            # While another update runs, the folder belongs to that one.
            if can_install(app, current, version) and lock(staging) is not None:
                clear(staging)
        else:
            prepare(app, current, version, job["package"], job["digest"])
    except UpdateError as error:
        problem = str(error)
    except (OSError, tarfile.TarError, EOFError) as error:
        print(f"RayLiminal update: {error}", file=sys.stderr)
        problem = "The update could not be unpacked. Check the free disk space."
    print(json.dumps({"problem": problem}))


if __name__ == "__main__":
    main()
