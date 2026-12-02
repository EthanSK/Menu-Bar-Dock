#!/usr/bin/env python3
"""Replace an existing local Menu Bar Dock installation with a signed app."""

import argparse
import ctypes
import fcntl
import json
import os
import plistlib
import re
import shutil
import stat
import subprocess
import tempfile
import time
from dataclasses import asdict, dataclass
from pathlib import Path

APP = "Menu Bar Dock.app"
BUNDLE_ID = "com.ethansk.MenuBarDock"
PAYLOAD = "replacement.noindex"


class InstallError(RuntimeError):
    pass


def directory_id(path):
    try:
        item = path.lstat()
    except FileNotFoundError:
        return None
    if not stat.S_ISDIR(item.st_mode):
        raise InstallError(f"Expected a real directory at {path}")
    return [item.st_dev, item.st_ino]


def native_stage(destination):
    from Foundation import NSFileManager, NSItemReplacementDirectory, NSUserDomainMask, NSURL

    url, error = NSFileManager.defaultManager().URLForDirectory_inDomain_appropriateForURL_create_error_(
        NSItemReplacementDirectory, NSUserDomainMask, NSURL.fileURLWithPath_(str(destination)), True, None
    )
    if url is None:
        raise InstallError(f"Foundation could not create a replacement directory: {error}")
    return Path(url.path())


def safe_location(path, destination):
    path = path.resolve()
    forbidden = (Path("/Applications"), Path.home() / "Applications", destination.parent)
    return all(path != folder.resolve() and folder.resolve() not in path.parents for folder in forbidden)


def stage_directory(destination):
    try:
        created = native_stage(destination)
    except (InstallError, OSError) as error:
        print(error)
    else:
        stage = created.resolve()
        if (not created.is_symlink() and safe_location(stage, destination) and stage.is_dir()
                and stage.stat().st_dev == destination.stat().st_dev
                and stage.stat().st_uid == os.getuid() and not any(stage.iterdir())):
            stage.chmod(0o700)
            return stage
        print(f"Foundation returned an unsafe replacement directory: {created}")

    destination_device = destination.stat().st_dev
    for base in (Path(tempfile.gettempdir()), Path.home() / "Library/Caches"):
        base = base.resolve()
        if safe_location(base, destination) and base.is_dir() and base.stat().st_dev == destination_device:
            try:
                return Path(tempfile.mkdtemp(prefix="menu-bar-dock-replacement-", dir=base))
            except OSError:
                continue
    raise InstallError("No safe temporary replacement directory on the app's volume")


def exchange(left, right):
    # Both names stay valid across an interrupted swap. The journal records what each name owned.
    swap = ctypes.CDLL(None, use_errno=True).renameatx_np
    swap.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
    swap.restype = ctypes.c_int
    at_fdcwd, rename_swap = -2, 0x00000002
    if swap(at_fdcwd, os.fsencode(left), at_fdcwd, os.fsencode(right), rename_swap):
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error), str(left))


@dataclass
class Transaction:
    destination: str
    stage: str
    stage_id: list[int]
    payload_id: list[int]
    installed_id: list[int]
    candidate_id: list[int]
    previous_commit: str
    verified: bool = False

    def write(self, journal):
        with tempfile.NamedTemporaryFile(mode="w", dir=journal.parent, prefix=".transaction-", delete=False) as stream:
            path = Path(stream.name)
            try:
                json.dump(asdict(self), stream)
                stream.flush()
                os.fsync(stream.fileno())
                path.replace(journal)
            finally:
                path.unlink(missing_ok=True)

    @classmethod
    def read(cls, journal):
        if journal.is_symlink():
            raise InstallError(f"Unexpected journal link at {journal}")
        try:
            return cls(**json.loads(journal.read_text()))
        except (TypeError, ValueError) as error:
            raise InstallError(f"Unrecognized transaction at {journal}") from error

    def owned_paths(self, destination):
        stage = Path(self.stage)
        payload = stage / PAYLOAD
        app = payload / APP
        if (self.destination != str(destination) or stage != stage.resolve()
                or not safe_location(stage, destination)
                or self.stage_id[0] != destination.parent.stat().st_dev):
            raise InstallError(f"Replacement journal refers to an unsafe location: {stage}")
        for path, expected, allowed in (
            (stage, self.stage_id, payload.name), (payload, self.payload_id, app.name)
        ):
            current = directory_id(path)
            if current is not None and (current != expected or {child.name for child in path.iterdir()} - {allowed}):
                raise InstallError(f"Unexpected ownership or contents at {path}; staging preserved")
        return stage, payload, app

    def reconcile(self, journal, destination, require_stopped):
        stage, payload, app = self.owned_paths(destination)
        live = directory_id(destination)
        temporary = directory_id(app)
        if live == self.installed_id and not self.verified:
            expected = self.candidate_id
        elif live == self.candidate_id and self.verified:
            expected = self.installed_id
        elif live == self.candidate_id and temporary == self.installed_id:
            # A kill or launch failure can leave the incoming app installed with the original still staged.
            require_stopped()
            exchange(destination, app)
            expected = self.candidate_id
        else:
            raise InstallError(f"Cannot reconcile {stage}; preserve it and check source {self.previous_commit}")

        if temporary is not None:
            if directory_id(app) != expected:
                raise InstallError(f"Unknown bundle at {app}; staging preserved")
            shutil.rmtree(app)
        for directory in (payload, stage):
            if directory.exists():
                directory.rmdir()
        journal.unlink()


def replace(source, destination, state, previous_commit, validate, launch_and_verify, require_stopped, copy_bundle):
    source = source.resolve() if source is not None else None
    destination = destination.parent.resolve() / destination.name
    if source is not None and not re.fullmatch(r"[0-9a-f]{40}", previous_commit):
        raise InstallError("Supply the exact full Git commit of the previously installed build")
    state.mkdir(mode=0o700, parents=True, exist_ok=True)
    if state.is_symlink() or state.stat().st_uid != os.getuid() or state.stat().st_mode & 0o077:
        raise InstallError(f"Installer state must be a private, owned directory: {state}")

    with os.fdopen(os.open(state / "lock", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600), "r+") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise InstallError("Another Menu Bar Dock replacement is active") from error
        journal = state / "transaction.json"
        if journal.exists() or journal.is_symlink():
            Transaction.read(journal).reconcile(journal, destination, require_stopped)
            print("Reconciled the previous replacement transaction")
        if source is None:
            return

        require_stopped()
        installed_id = directory_id(destination)
        if installed_id is None or source == destination or destination in source.parents:
            raise InstallError("Expected a separate candidate and an existing local installation")
        validate(destination, source)

        stage = stage_directory(destination)
        payload = stage / PAYLOAD
        staged_app = payload / APP
        try:
            staged_app.mkdir(parents=True)
            record = Transaction(str(destination), str(stage), directory_id(stage), directory_id(payload),
                                 installed_id, directory_id(staged_app), previous_commit)
            record.write(journal)
        except OSError:
            for directory in (staged_app, payload, stage):
                try:
                    directory.rmdir()
                except FileNotFoundError:
                    continue
                except OSError:
                    break  # A foreign file or directory appeared; leave it in place.
            raise
        try:
            # Pre-create the staged bundle so the journal can recognize a partial copy from an interrupted ditto.
            copy_bundle(source, staged_app, lock.fileno())
            record.owned_paths(destination)
            if directory_id(destination) != record.installed_id or directory_id(staged_app) != record.candidate_id:
                raise InstallError("An app bundle changed before the atomic replacement")
            validate(destination, staged_app)
            require_stopped()
            exchange(destination, staged_app)
            validate(staged_app, destination)
            launch_and_verify(destination)
        except Exception:
            record.reconcile(journal, destination, require_stopped)
            raise
        record.verified = True
        record.write(journal)
        record.reconcile(journal, destination, require_stopped)
        print(f"Menu Bar Dock is running from {destination}")


def info(bundle):
    return plistlib.loads((bundle / "Contents/Info.plist").read_bytes())


def designated_requirement(bundle):
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", bundle], check=True, timeout=20)
    result = subprocess.run(["/usr/bin/codesign", "-dr", "-", bundle], check=True,
                            capture_output=True, text=True, timeout=10)
    return next((line for line in result.stdout.splitlines() if line.startswith("designated =>")), None)


def validate_pair(installed, candidate):
    first, second = info(installed), info(candidate)
    key = first.get("SUPublicEDKey")
    identity = designated_requirement(installed)
    if (first.get("CFBundleIdentifier") != BUNDLE_ID or second.get("CFBundleIdentifier") != BUNDLE_ID
            or not key or second.get("SUPublicEDKey") != key
            or not identity or designated_requirement(candidate) != identity):
        raise InstallError("The app identity, signing requirement, or Sparkle key changed")


def running_apps():
    from AppKit import NSRunningApplication

    return [app for app in NSRunningApplication.runningApplicationsWithBundleIdentifier_(BUNDLE_ID)
            if not app.isTerminated()]


def require_stopped():
    if running_apps():
        raise InstallError("Menu Bar Dock is still running; complete the normal local-install checks first")


def launch_and_verify(destination):
    subprocess.run(["/usr/bin/open", "-g", destination], check=True, timeout=10)
    deadline = time.monotonic() + 12
    while time.monotonic() < deadline:
        apps = running_apps()
        if len(apps) == 1 and apps[0].isFinishedLaunching() and Path(apps[0].bundleURL().path()) == destination:
            return
        time.sleep(0.25)
    raise InstallError("Menu Bar Dock did not finish launching from the installed path")


def copy_bundle(source, destination, lock_fd):
    subprocess.run(["/usr/bin/ditto", source, destination], check=True, timeout=60,
                   pass_fds=(lock_fd,))  # Keep recovery locked if the caller exits before ditto closes the staged files.


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    install = commands.add_parser("replace")
    install.add_argument("candidate", type=Path)
    install.add_argument("--previous-commit", required=True)
    commands.add_parser("recover")
    args = parser.parse_args()
    try:
        replace(getattr(args, "candidate", None), Path("/Applications") / APP,
                Path.home() / "Library/Application Support/Menu Bar Dock/Local Install",
                getattr(args, "previous_commit", None), validate_pair, launch_and_verify, require_stopped, copy_bundle)
    except (InstallError, OSError, subprocess.SubprocessError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
