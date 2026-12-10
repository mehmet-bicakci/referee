#!/usr/bin/env python3
"""manage a per-archive, per-user macOS login updater."""

import argparse
import fcntl
import hashlib
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import time


SOURCE = Path(__file__).resolve().parent
LEGACY_LABEL = "org.peerreview.index-watcher"


def run_launchctl(*arguments):
    return subprocess.run(["/bin/launchctl", *arguments], capture_output=True, text=True, timeout=15)


def require(result):
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or "macOS rejected the login agent operation.")


def agent_paths(root):
    suffix = hashlib.sha256(os.fsencode(root)).hexdigest()[:16]
    label = f"{LEGACY_LABEL}.{suffix}"
    directory = Path.home() / "Library/LaunchAgents"
    return label, directory / f"{label}.plist", directory / f"{LEGACY_LABEL}.plist"


def existing_bytes(path, root):
    if path.is_symlink():
        raise ValueError(f"expected a regular login agent file at {path.name}.")
    if not path.exists():
        return None
    data = path.read_bytes()
    previous = plistlib.loads(data)
    if previous.get("WorkingDirectory") != str(root) or previous.get("Label") != path.stem:
        raise ValueError(f"the login agent {path.name} belongs to a different archive.")
    return data


def replace_plist(path, data):
    with tempfile.NamedTemporaryFile("wb", dir=path.parent, prefix=".peer-review-", delete=False) as stream:
        temporary = Path(stream.name)
        try:
            stream.write(data)
            stream.close()
            temporary.replace(path)
        finally:
            temporary.unlink(missing_ok=True)


def stop(domain, label):
    if run_launchctl("print", f"{domain}/{label}").returncode == 0:
        require(run_launchctl("bootout", f"{domain}/{label}"))
        return True
    return False


def wait_for_refresh(log, offset):
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        if log.exists():
            with log.open("rb") as stream:
                if log.stat().st_size >= offset:
                    stream.seek(offset)
                if b" entries from " in stream.read():
                    return True
        time.sleep(0.5)
    return False


def private_logs(root, label):
    # launchd reopens these paths at every login. Keep them out of the archive.
    directory = Path.home() / "Library/Logs/referee" / label
    if directory.resolve().is_relative_to(root.resolve()):
        raise ValueError("the archive cannot contain the login agent logs.")
    for folder in (directory.parent, directory):
        if folder.is_symlink():
            raise ValueError("expected a private directory for the login updater logs.")
        folder.mkdir(parents=True, mode=0o700, exist_ok=True)
        info = folder.stat()
        if info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise ValueError("the login updater log directory must be private to this user.")
    logs = (directory / "watcher.log", directory / "watcher-error.log")
    for path in logs:
        if path.is_symlink() or (path.exists() and (not path.is_file() or path.stat().st_nlink != 1)):
            raise ValueError("expected regular files for the login updater logs.")
    return logs


def install(root, label, plist, legacy_plist, domain, replace=False):
    if SOURCE.resolve().is_relative_to(root.resolve()) or Path(sys.executable).resolve().is_relative_to(root.resolve()):
        raise ValueError("run the login updater from a separate software checkout and Python outside the archive. "
                         "specify the initialized archive with --root.")
    support = root / "Index Tools"
    inbox = root / "New Reviews"
    if any(path.is_symlink() or not path.is_dir() for path in (inbox, support)):
        raise ValueError("initialize this archive with build_index.py --init first.")
    plist.parent.mkdir(mode=0o700, exist_ok=True)
    prior = existing_bytes(plist, root)
    legacy = None
    if legacy_plist.is_file() and not legacy_plist.is_symlink():
        if plistlib.loads(legacy_plist.read_bytes()).get("WorkingDirectory") == str(root):
            legacy = existing_bytes(legacy_plist, root)
    if (prior is not None or legacy is not None) and not replace:
        raise ValueError("a login updater already exists. use --replace to upgrade it explicitly.")
    if prior is None and run_launchctl("print", f"{domain}/{label}").returncode == 0:
        raise ValueError("an unrecognized login updater is loaded. stop it before installing.")
    lock_fd = os.open(support / ".watcher.lock", os.O_WRONLY | os.O_CREAT | os.O_APPEND | os.O_NOFOLLOW, 0o600)
    with os.fdopen(lock_fd, "a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            registered = [name for name, data in ((label, prior), (LEGACY_LABEL, legacy)) if data]
            if not any(run_launchctl("print", f"{domain}/{name}").returncode == 0 for name in registered):
                raise RuntimeError("stop the foreground watcher before enabling the login agent.") from error

    log, error_log = private_logs(root, label)
    original_size = log.stat().st_size if log.exists() else 0
    service = {
        "Label": label,
        "ProgramArguments": [sys.executable, "-I", str(SOURCE / "build_index.py"), "--root", str(root), "--watch"],
        "WorkingDirectory": str(root),
        "RunAtLoad": True,
        "KeepAlive": True,
        "ThrottleInterval": 15,
        "ProcessType": "Background",
        "StandardOutPath": str(log),
        "StandardErrorPath": str(error_log),
        "Umask": 0o077,
    }
    stopped = []
    installed = False
    try:
        for name, config, saved in ((LEGACY_LABEL, legacy_plist, legacy), (label, plist, prior)):
            if saved and stop(domain, name):
                stopped.append(config)
        replace_plist(plist, plistlib.dumps(service))
        installed = True
        require(run_launchctl("bootstrap", domain, str(plist)))
        if not wait_for_refresh(log, original_size):
            raise RuntimeError("the first refresh is unverified. "
                               f"check the login watcher logs under {log.parent}.")
        if legacy:
            legacy_plist.unlink()
    except (OSError, RuntimeError, subprocess.SubprocessError):
        if installed:
            stop(domain, label)
            if prior is None:
                plist.unlink(missing_ok=True)
            else:
                replace_plist(plist, prior)
        for config in stopped:
            require(run_launchctl("bootstrap", domain, str(config)))
        raise
    print("the login updater refreshed the index and is registered for future logins.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=SOURCE.parents[1])
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--replace", action="store_true", help="explicitly upgrade a registered login updater")
    mode.add_argument("--status", action="store_true")
    mode.add_argument("--uninstall", action="store_true")
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.exit(1, "this installer requires macOS. use build_index.py --watch in a terminal.\n")
    root = args.root.resolve()
    label, plist, legacy_plist = agent_paths(root)
    domain = f"gui/{os.getuid()}"
    try:
        if args.status:
            registered = existing_bytes(plist, root) is not None
            running = run_launchctl("print", f"{domain}/{label}").returncode == 0
            print(f"login agent: {'registered' if registered else 'unregistered'}, {'loaded' if running else 'unloaded'}")
        elif args.uninstall:
            if existing_bytes(plist, root):
                stop(domain, label)
                plist.unlink()
                print("removed the login updater for this archive.")
            else:
                print("this archive has no registered login updater.")
        else:
            install(root, label, plist, legacy_plist, domain, replace=args.replace)
    except (OSError, RuntimeError, ValueError, plistlib.InvalidFileException, subprocess.SubprocessError) as error:
        parser.exit(1, f"login updater: {error}\n")


if __name__ == "__main__":
    main()
