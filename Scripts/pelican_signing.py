"""Renew Pelican Reader's two iOS development profiles with Xcode."""

from __future__ import annotations

import os
import plistlib
import shutil
import signal
import subprocess
import time
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path
from xml.parsers.expat import ExpatError


APP_ID = "io.github.xkrogen.PelicanReader"
SHARE_ID = f"{APP_ID}.Share"
APP_GROUP = f"group.{APP_ID}"
MINIMUM_LIFETIME = 5 * 24 * 60 * 60


class SigningError(RuntimeError):
    pass


def _read_plist(data: bytes) -> dict:
    try:
        result = plistlib.loads(data)
    except (ValueError, plistlib.InvalidFileException, ExpatError):
        raise SigningError("Signing metadata is not a valid property list.") from None
    if not isinstance(result, dict):
        raise SigningError("Signing metadata is not a property list dictionary.")
    return result


def _tool(command: list[str], error: str) -> bytes:
    try:
        return subprocess.run(command, capture_output=True, check=True, timeout=30).stdout
    except (OSError, subprocess.SubprocessError):
        raise SigningError(error) from None


def _profile(path: Path) -> dict:
    return _read_plist(_tool(
        ["/usr/bin/security", "cms", "-D", "-i", str(path)],
        "Could not decode provisioning profile.",
    ))


def _identity_matches(entitlements: object, bundle_id: str, team: str) -> bool:
    return (
        isinstance(entitlements, dict)
        and entitlements.get("application-identifier") == f"{team}.{bundle_id}"
        and entitlements.get("com.apple.developer.team-identifier") == team
    )


def _profile_matches(profile: dict, bundle_id: str, team: str, udid: str) -> bool:
    devices = profile.get("ProvisionedDevices")
    return (
        profile.get("TeamIdentifier") == [team]
        and _identity_matches(profile.get("Entitlements"), bundle_id, team)
        and isinstance(devices, list)
        and udid in devices
    )


def inspect_app(app: Path, team: str, udid: str, app_id: str = APP_ID) -> dict[str, int]:
    """Verify both bundles and return their profile expirations as UTC epoch seconds."""
    _tool(
        ["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)],
        "App code signature verification failed.",
    )
    expirations = {}
    app_group = f"group.{app_id}"
    for bundle, bundle_id, name in (
        (app, app_id, "app"),
        (app / "PlugIns/PelicanShare.appex", f"{app_id}.Share", "share extension"),
    ):
        try:
            info = _read_plist((bundle / "Info.plist").read_bytes())
        except OSError:
            raise SigningError(f"Could not read the {name} bundle metadata.") from None
        if info.get("CFBundleIdentifier") != bundle_id:
            raise SigningError(f"Unexpected {name} bundle identifier.")
        signed = _read_plist(_tool(
            ["/usr/bin/codesign", "--display", "--entitlements", "-", "--xml", str(bundle)],
            f"Could not read the {name} signed entitlements.",
        ))
        if (
            not _identity_matches(signed, bundle_id, team)
            or signed.get("com.apple.security.application-groups") != [app_group]
        ):
            raise SigningError(f"Unexpected {name} signed entitlements.")
        profile = _profile(bundle / "embedded.mobileprovision")
        if not _profile_matches(profile, bundle_id, team, udid):
            raise SigningError(f"The {name} provisioning profile does not match this installation.")
        groups = profile["Entitlements"].get("com.apple.security.application-groups")
        if not isinstance(groups, list) or app_group not in groups:
            raise SigningError(f"The {name} provisioning profile lacks the required App Group.")
        expires = profile.get("ExpirationDate")
        if not isinstance(expires, datetime):
            raise SigningError(f"The {name} provisioning profile has no valid expiration.")
        if expires.tzinfo is None:
            expires = expires.replace(tzinfo=timezone.utc)
        expirations[bundle_id] = int(expires.timestamp())
    return expirations


def _restore_profiles(backup: Path, cache: Path) -> None:
    if not backup.exists():
        return
    cache.mkdir(parents=True, exist_ok=True)
    conflict = False
    for saved in backup.iterdir():
        destination = cache / saved.name
        # Linking is atomic and preserves a file that Xcode may have added concurrently.
        try:
            os.link(saved, destination)
        except FileExistsError:
            if destination.is_symlink() or destination.read_bytes() != saved.read_bytes():
                conflict = True
                continue
        saved.unlink()
    if conflict:
        raise SigningError("A cached profile changed during signing. Recovery copies are in signing-profile-backup.")
    backup.rmdir()


@contextmanager
def _replace_profiles(cache: Path, state: Path, team: str, udid: str, app_id: str = APP_ID):
    backup = state / "signing-profile-backup"
    previous = state / "signing-profile-previous"
    _restore_profiles(backup, cache)
    backup.mkdir(mode=0o700)
    bundle_ids = (app_id, f"{app_id}.Share")
    try:
        for path in cache.glob("*.mobileprovision"):
            if path.is_symlink() or not path.is_file():
                continue
            try:
                profile = _profile(path)
            except SigningError:
                continue
            if any(_profile_matches(profile, bundle_id, team, udid) for bundle_id in bundle_ids):
                path.rename(backup / path.name)
        yield
        if previous.exists():
            shutil.rmtree(previous)
        backup.rename(previous)
    except BaseException:
        _restore_profiles(backup, cache)
        raise


@contextmanager
def _signing_signals():
    def interrupt(signum, frame):
        raise SigningError("Xcode signing was interrupted.")

    handlers = {}
    try:
        for signum in (signal.SIGHUP, signal.SIGTERM):
            handlers[signum] = signal.signal(signum, interrupt)
        yield
    finally:
        for signum, handler in handlers.items():
            signal.signal(signum, handler)


def _build(root: Path, state: Path, team: str, udid: str, app_id: str = APP_ID, *, register: bool = False) -> None:
    command = [
        "/usr/bin/xcodebuild", "-project", "PelicanReader.xcodeproj",
        "-scheme", "PelicanReader", "-configuration", "Debug",
        "-destination", f"platform=iOS,id={udid}",
        "-derivedDataPath", str(state / "BuildData"),
        "-clonedSourcePackagesDirPath", str(state / "SourcePackages"),
        "-disableAutomaticPackageResolution", "-allowProvisioningUpdates",
    ]
    if register:
        command.append("-allowProvisioningDeviceRegistration")
    command.append(f"DEVELOPMENT_TEAM={team}")
    if app_id != APP_ID:
        command.extend([f"PELICAN_BUNDLE_ID={app_id}", f"APP_GROUP_IDENTIFIER=group.{app_id}"])
    command.append("build")
    log_path = state / "signing-build.log"
    descriptor = os.open(log_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o600)
    with os.fdopen(descriptor, "wb") as log:
        os.fchmod(log.fileno(), 0o600)
        process = subprocess.Popen(
            command, cwd=root, stdin=subprocess.DEVNULL, stdout=log,
            stderr=subprocess.STDOUT, start_new_session=True,
        )
        try:
            status = process.wait(timeout=15 * 60)
        except BaseException:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            process.wait()
            raise
    if status:
        raise SigningError("Xcode signing build failed. See signing-build.log.")


def refresh(
    root: Path, state: Path, team: str, udid: str, previous: dict[str, int], app_id: str = APP_ID,
) -> Path:
    """Build from frozen source while the caller holds the exclusive renewal lock."""
    if not (root / "Config/Local.xcconfig").is_file():
        raise SigningError("Frozen source is missing its local signing configuration.")
    if previous.keys() != {app_id, f"{app_id}.Share"} or any(type(value) is not int for value in previous.values()):
        raise SigningError("Both previous provisioning expirations are required.")
    state = state.resolve()
    cache = Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles"
    app = state / "BuildData/Build/Products/Debug-iphoneos/PelicanReader.app"
    try:
        with _signing_signals(), _replace_profiles(cache, state, team, udid, app_id):
            _build(root, state, team, udid, app_id)
            expires = inspect_app(app, team, udid, app_id)
            minimum = time.time() + MINIMUM_LIFETIME
            if any(expiry <= previous[bundle_id] or expiry < minimum for bundle_id, expiry in expires.items()):
                raise SigningError("Both provisioning profiles must be extended and valid for at least five days.")
    except subprocess.TimeoutExpired:
        raise SigningError("Xcode signing build timed out. See signing-build.log.") from None
    except OSError:
        raise SigningError("Xcode signing could not access its files. Check the private signing state.") from None
    return app
