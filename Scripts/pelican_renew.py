"""Renew the pinned Pelican build in place. Never uninstall or launch it."""
import argparse
from contextlib import contextmanager
import datetime
import fcntl
import json
import os
from pathlib import Path
import subprocess
import sys
import time

from pelican_signing import APP_ID, inspect_app, refresh

APP = APP_ID
SECONDARY_APP = APP + ".Secondary"
STATE = Path.home() / "Library/Application Support/PelicanRenewal"
SECONDARY_STATE = STATE.with_name("PelicanRenewal-secondary")
DAY = 86400


def save(path, data):
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data) + "\n")
    tmp.replace(path)


def device(udid, *args, timeout=20):
    proc = subprocess.run(
        ["/usr/bin/xcrun", "devicectl", "device", *args, "--device", udid,
         "--timeout", str(timeout), "--json-output", "-"],
        capture_output=True, timeout=timeout + 15)
    if proc.returncode:
        raise RuntimeError("devicectl " + " ".join(args[:2]) + " failed")
    return json.loads(proc.stdout)["result"]


def current_url(udid, app_id=APP, *, allow_missing=False):
    apps = device(udid, "info", "apps", "--bundle-id", app_id)["apps"]
    if not apps and allow_missing:
        return None
    if len(apps) != 1 or apps[0]["bundleIdentifier"] != app_id or not apps[0]["builtByDeveloper"]:
        raise RuntimeError("Expected one development installation of Pelican")
    return apps[0]["url"]


def require_idle(udid):
    # iOS can keep suspended apps listed. Err on the side of avoiding interruptions.
    if device(udid, "info", "lockState")["passcodeRequired"]:
        return
    if device(udid, "info", "processes", "--search", "PelicanReader")["runningProcesses"]:
        raise RuntimeError("Deferring while Pelican may be in use")


def install(udid, app, app_id=APP):
    require_idle(udid)
    installed = device(udid, "install", "app", str(app), timeout=100)["installedApplications"]
    if len(installed) != 1 or installed[0]["bundleID"] != app_id:
        raise RuntimeError("Unexpected install result")
    return installed[0]["installationURL"]


@contextmanager
def exclusive(path):
    with path.open("a") as handle:
        try:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise RuntimeError("Another Pelican operation is in progress. Retry later.") from None
        yield


@contextmanager
def signing_access(app_id):
    # The original agent already holds its own lock. Coordinate with that
    # unmodified installation only while Xcode touches the shared profile cache.
    if app_id == SECONDARY_APP and (STATE / "lock").exists():
        with exclusive(STATE / "lock"):
            yield
    else:
        yield


def run(state, now, force=False, app_id=APP):
    record = state / "installed.json"
    info = json.loads(record.read_text())
    old = info["expires"]
    if set(old) != {app_id, app_id + ".Share"}:
        raise RuntimeError("Missing profile history")
    # A release can reuse a profile issued hours before the actual installation.
    installed = info.get("installed_at", 0)
    if not force and (min(old.values()) > now + 6 * DAY or now < installed + DAY):
        return "Not due"
    udid, team = info["udid"], info["team"]

    def check_installation():
        if current_url(udid, app_id) != info["url"]:
            raise RuntimeError("Installation changed. Re-enroll the current build")

    check_installation()
    pending = state / "pending.json"
    staged = json.loads(pending.read_text()) if pending.exists() else None
    if (staged and staged["url"] == info["url"] and
            staged["until"] > now + 5 * DAY and Path(staged["app"]).is_dir()):
        app = Path(staged["app"])
    else:
        pending.unlink(missing_ok=True)
        with signing_access(app_id):
            app = refresh(state / "source", state, team, udid, old, app_id=app_id)
    dates = inspect_app(app, team, udid, app_id=app_id)
    if (set(dates) != set(old) or min(dates.values()) < now + 5 * DAY or
            any(dates[key] <= old[key] for key in old)):
        raise RuntimeError("Both provisioning profiles must advance")
    save(pending, dict(url=info["url"], app=str(app), until=min(dates.values())))
    check_installation()
    url = install(udid, app, app_id)
    if not url or url == info["url"]:
        raise RuntimeError("No new installation path reported")
    # Commit Apple's receipt before any further network operation.
    save(record, dict(info, url=url, expires=dates, installed_at=int(time.time())))
    pending.unlink()
    if current_url(udid, app_id) != url:
        raise RuntimeError("Device did not confirm the new installation")
    return "Renewed"


def warn(state, now, expiry):
    stamp = state / "warned"
    if expiry - now > 2 * DAY or (stamp.exists() and now - stamp.stat().st_mtime < DAY):
        return
    title = "Pelican Reader needs renewal" if state != SECONDARY_STATE else "Pelican Reader needs renewal (secondary)"
    subprocess.run(["/usr/bin/osascript", "-e",
                    'display notification "Check the iPhone connection and renewal status." '
                    f'with title "{title}"'], timeout=10, capture_output=True)
    stamp.touch()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--secondary", action="store_true", help="Use the separate second phone enrollment")
    actions = parser.add_mutually_exclusive_group()
    actions.add_argument("--force", action="store_true", help="Ignore the time threshold only")
    actions.add_argument("--status", action="store_true")
    args = parser.parse_args()
    os.umask(0o077)
    secondary = args.secondary or Path(__file__).resolve().parent == SECONDARY_STATE
    state, app_id = (SECONDARY_STATE, SECONDARY_APP) if secondary else (STATE, APP)
    status = state / "status.json"
    if args.status:
        print(status.read_text() if status.exists() else "No checks yet")
        return 0
    if not (state / "installed.json").is_file():
        parser.error("Phone is not enrolled")
    with exclusive(state / "lock"):
        now = int(time.time())
        failed = False
        try:
            message = run(state, now, args.force, app_id)
        except Exception as error:
            failed = True
            message = str(error) if isinstance(error, RuntimeError) else type(error).__name__
        info = json.loads((state / "installed.json").read_text())
        expiry = min(info["expires"].values())
        def local(t):
            return datetime.datetime.fromtimestamp(t).astimezone().isoformat()
        save(status, dict(checked=local(now), result=message, expires=local(expiry),
                          revision=info["revision"][:12]))
        print(message, "• expires", local(expiry))
        if failed:
            warn(state, now, expiry)
        return int(failed)


if __name__ == "__main__":
    sys.exit(main())
