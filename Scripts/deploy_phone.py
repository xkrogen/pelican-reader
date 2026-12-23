"""Install a clean commit in place, or enroll the optional second iPhone."""

import argparse
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import time

import pelican_renew as renewal
import pelican_signing as signing
import setup_renewal as setup


def client_stem(local):
    matches = re.findall(r"^PELICAN_GMAIL_CLIENT_ID_STEM[ \t]*=[ \t]*([\w-]+)[ \t]*$",
                         local.read_text(), re.M)
    if len(matches) != 1 or not re.fullmatch(r"[0-9]+-[a-z0-9-]+", matches[0]):
        raise RuntimeError("Set one iOS OAuth client stem in the private build configuration.")
    return matches[0]


def verify_build(app, app_id, revision, stem):
    def read(path):
        return plistlib.loads(path.read_bytes())

    info = read(app / "Info.plist")
    share = read(app / "PlugIns/PelicanShare.appex/Info.plist")
    if (info["CFBundleIdentifier"] != app_id or share["CFBundleIdentifier"] != app_id + ".Share"
            or any(p["PelicanAppGroup"] != "group." + app_id for p in (info, share))):
        raise RuntimeError("App, Share or App Group identity mismatch.")
    schemes = [s for entry in info["CFBundleURLTypes"] for s in entry["CFBundleURLSchemes"]]
    if (info["GIDClientID"] != stem + ".apps.googleusercontent.com"
            or "com.googleusercontent.apps." + stem not in schemes):
        raise RuntimeError("Unexpected Gmail client or callback.")
    if read(app / "BuildInfo.plist")["revision"] != revision:
        raise RuntimeError("Build revision mismatch.")


def enrollment(device, team):
    if not re.fullmatch("[A-Z0-9]{10}", team):
        raise RuntimeError("Use the ten-character team identifier from Xcode.")
    hardware = renewal.device(device, "info", "details")["hardwareProperties"]
    udid = hardware["udid"]
    if hardware.get("reality") != "physical" or hardware.get("deviceType") != "iPhone" or not udid:
        raise RuntimeError("Choose a paired physical device.")
    primary = json.loads((renewal.STATE / "installed.json").read_text())
    if primary["udid"] == udid or primary["team"] == team:
        raise RuntimeError("Choose a different device and Personal Team for the second enrollment.")
    return dict(team=team, udid=udid, url=None)


def deploy(state, app_id, info, local, revision, enrolling):
    udid, team = info["udid"], info["team"]
    record = state / "installed.json"
    if enrolling != (not record.exists()):
        raise RuntimeError("Enrollment already exists or is missing.")
    if not enrolling and (json.loads(record.read_text()) != info or
                          set(info["expires"]) != {app_id, app_id + ".Share"}):
        raise RuntimeError("Enrollment changed or does not match this build.")
    if (state / "pending.json").exists() or (state / "signing-profile-backup").exists():
        raise RuntimeError("Finish pending renewal or signing recovery first.")

    def check_phone():
        if renewal.current_url(udid, app_id, allow_missing=enrolling) != info["url"]:
            raise RuntimeError("Unexpected installation on phone. Check its enrollment first.")

    check_phone()
    renewal.require_idle(udid)
    stem = client_stem(local)
    source = state / "source"
    if not enrolling and not source.is_dir():
        raise RuntimeError("Missing pinned source.")
    with tempfile.TemporaryDirectory(dir=state, prefix="deploy-") as tmp:
        stage = Path(tmp) / "source"
        setup.export_source(stage, revision, local)
        if enrolling or not (state / "SourcePackages").is_dir():
            setup.resolve_packages(stage, state)
        with renewal.signing_access(app_id):
            signing._build(stage, state, team, udid, app_id=app_id, register=enrolling)
        app = state / "BuildData/Build/Products/Debug-iphoneos/PelicanReader.app"
        verify_build(app, app_id, revision, stem)
        dates = signing.inspect_app(app, team, udid, app_id=app_id)
        if (min(dates.values()) < time.time() + signing.MINIMUM_LIFETIME or
                any(dates[key] < date for key, date in info.get("expires", {}).items())):
            raise RuntimeError("Shorter or near-expiry profiles. Renew before updating.")
        check_phone()
        backup = state / ("before-deploy-" + str(time.time_ns()))
        if not enrolling:
            backup.mkdir()
            renewal.save(backup / "installed.json", info)
        url = renewal.install(udid, app, app_id)
        if not url or url == info["url"]:
            raise RuntimeError("Phone did not report a new installation.")
        # Preserve Apple's receipt and the matching source before re-querying the device.
        if not enrolling:
            source.rename(backup / "source")
        stage.rename(source)
        renewal.save(record, dict(info, revision=revision, expires=dates, url=url, installed_at=int(time.time())))
    return url


def finish_install(state, app_id, plist, udid, url, enrolling):
    # A phone may go offline immediately after accepting the install. Finish
    # local enrollment first so its next scheduled check can recover.
    if enrolling:
        setup.prepare_job(state, app_id, plist)
        subprocess.run(["/bin/launchctl", "bootstrap", f"gui/{os.getuid()}", str(plist)], check=True)
    if renewal.current_url(udid, app_id) != url:
        raise RuntimeError("Check the new installation. Its receipt and pinned source were saved.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--secondary", action="store_true", help="Target only the second phone")
    parser.add_argument("--device", help="Paired device identifier for initial secondary enrollment")
    parser.add_argument("--team", help="Personal Team ID for initial secondary enrollment")
    args = parser.parse_args()
    os.umask(0o077)
    enrolling = bool(args.device or args.team)
    if enrolling and not (args.secondary and args.device and args.team):
        parser.error("Initial secondary enrollment requires --secondary, --device and --team.")
    if setup.git("status", "--porcelain", "--untracked-files=all", "--", *setup.SOURCES, "Scripts"):
        parser.error("Commit the app and deployment sources before installing.")
    revision = setup.git("rev-parse", "HEAD").decode().strip()
    local = setup.ROOT / "Config/Local.xcconfig"
    state, app_id = renewal.STATE, renewal.APP
    if args.secondary:
        state, app_id = renewal.SECONDARY_STATE, renewal.SECONDARY_APP
        secondary = setup.ROOT / ".private/secondary/Local.xcconfig"
        if client_stem(secondary) == client_stem(local):
            parser.error("The second app needs a distinct iOS OAuth client.")
        local = secondary
    plist = Path.home() / "Library/LaunchAgents" / (app_id + ".renew.plist")
    if enrolling:
        if plist.exists() or (state / "installed.json").exists() or (state / "source").exists():
            parser.error("Already enrolled or partial installation present. Check the existing state.")
        info = enrollment(args.device, args.team)
        state.mkdir(mode=0o700, exist_ok=True)
    else:
        info = json.loads((state / "installed.json").read_text())
    with renewal.exclusive(state / "lock"):
        url = deploy(state, app_id, info, local, revision, enrolling)
    finish_install(state, app_id, plist, info["udid"], url, enrolling)
    print(f"Installed and pinned {revision[:12]} for {app_id}.")


if __name__ == "__main__":
    main()
