#!/usr/bin/env python3
"""Installs a downloaded RayLiminal package over the running copy.

"check" and "prepare" run while the app is open and only add a hidden folder beside it.
"discard" removes that folder again. "finish" waits for the app to close, switches to the new version and opens it.
"""

import base64
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import time

APP = "RayLiminal.x86_64"
# Everything that Linux packages have had in them, see build.sh.
BUNDLED = (APP, "rayliminal_gpu.so", "rayliminal_gpu.gdextension", "rayliminal-pointer.so", "OFL-RayLiminalSansSC.txt",
           "rayliminal.png", "kwin-version.txt")
SIZE_LIMIT = 1024 ** 3


class UpdateError(Exception):
    """A reason the user can read."""


def staging_folder(app):
    return app.parent.parent / ".rayliminal-update"


def can_install(app):
    return (app.name == APP and app.is_absolute() and app.is_file() and app.parent.parent != app.parent
            and all(os.access(folder, os.W_OK | os.X_OK) for folder in (app.parent, app.parent.parent)))


def target_folder(app, current, version):
    """A folder named after its version makes way for a new one. Any other folder keeps its name."""
    folder = app.parent
    if folder.name.endswith("-" + current):
        return folder.with_name(folder.name[:-len(current)] + version)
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


def prepare(app, current, version, package, digest):
    if not can_install(app):
        raise UpdateError("RayLiminal cannot change its own folder.")
    target = target_folder(app, current, version)
    if target != app.parent and os.path.lexists(target):
        raise UpdateError("The folder for the new version already exists.")
    checksum = hashlib.sha256()
    with open(package, "rb") as file:
        for block in iter(lambda: file.read(1 << 20), b""):
            checksum.update(block)
    if checksum.hexdigest() != digest:
        raise UpdateError("The download does not match its checksum.")
    staging = staging_folder(app)
    clear(staging)
    try:
        staging.mkdir(mode=0o700)
        unpack(package, staging)
        # A copy that cannot even start must not replace one that works.
        try:
            started = subprocess.run([str(staging / APP), "--headless", "--version"], stdin=subprocess.DEVNULL,
                                     stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=20)
        except (OSError, subprocess.TimeoutExpired):
            started = None
        if started is None or not started.stdout.strip():
            raise UpdateError("The new version does not start on this computer.")
    except BaseException:
        shutil.rmtree(staging, ignore_errors=True)
        raise


def links_to(folder):
    return [link for link in folder.parent.iterdir()
            if link.is_symlink() and link.lstat().st_uid == os.getuid() and link.is_dir() and link.samefile(folder)]


def point(link, folder):
    """Replace the link in one step, so that the shortcut never leads nowhere."""
    relative = not os.path.isabs(os.readlink(link))
    pending = link.with_name(f".{link.name}.new")
    clear(pending)
    pending.symlink_to(folder.name if relative else folder)
    os.replace(pending, link)


def switch(app, current, version):
    """Returns the new executable. The old one still works if this fails."""
    staging, old = staging_folder(app), app.parent
    target = target_folder(app, current, version)
    names = [path.name for path in staging.iterdir()]
    if target == old:
        # The executable goes last. Until then the old version can still open.
        for name in sorted(names, key=lambda name: name == APP):
            os.replace(staging / name, old / name)
        staging.rmdir()
        leftover = set(BUNDLED) - set(names)
    else:
        if os.path.lexists(target):
            raise UpdateError("The folder for the new version already exists.")
        staging.chmod(old.stat().st_mode & 0o777)
        links = links_to(old)
        staging.rename(target)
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
        leftover = BUNDLED
    # Only files that came with RayLiminal go. A folder with anything else in it stays.
    for name in leftover:
        try:
            (old / name).unlink()
        except OSError:
            pass
    if target != old:
        try:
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
    while is_running(pid):
        if time.monotonic() > deadline:
            clear(staging_folder(app))
            return
        time.sleep(0.1)
    environment = dict(os.environ)
    try:
        app = switch(app, current, version)
    except (OSError, UpdateError) as error:
        print(f"RayLiminal update: {error}", file=sys.stderr)
        environment["RAYLIMINAL_UPDATE_FAILED"] = "1"
        shutil.rmtree(staging_folder(app), ignore_errors=True)
    os.chdir(app.parent)
    os.execve(app, [str(app), *arguments], environment)


def main():
    job = json.loads(base64.b64decode(sys.argv[1]))
    app = Path(job["app"])
    if job["action"] == "finish":
        finish(app, job["current"], job["version"], job["pid"], job["arguments"])
        return
    problem = ""
    try:
        if job["action"] == "check":
            problem = "" if can_install(app) else "RayLiminal cannot change its own folder."
        elif job["action"] == "discard":
            if can_install(app):
                clear(staging_folder(app))
        else:
            prepare(app, job["current"], job["version"], job["package"], job["digest"])
    except UpdateError as error:
        problem = str(error)
    except (OSError, tarfile.TarError, EOFError) as error:
        print(f"RayLiminal update: {error}", file=sys.stderr)
        problem = "The update could not be unpacked. Check the free disk space."
    print(json.dumps({"problem": problem}))


if __name__ == "__main__":
    main()
