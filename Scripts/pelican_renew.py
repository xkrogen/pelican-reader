"""Renew the pinned Pelican build in place. Never uninstall or launch it."""
import argparse
import datetime
import fcntl
import json
import os
from pathlib import Path
import subprocess
import sys
import time

from pelican_signing import inspect_app, refresh

APP = "io.github.xkrogen.PelicanReader"
STATE = Path.home() / "Library/Application Support/PelicanRenewal"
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


def current_url(udid):
    apps = device(udid, "info", "apps", "--bundle-id", APP)["apps"]
    if len(apps) != 1 or apps[0]["bundleIdentifier"] != APP or not apps[0]["builtByDeveloper"]:
        raise RuntimeError("Expected one development installation of Pelican")
    return apps[0]["url"]


def require_idle(udid):
    # iOS can keep suspended apps listed. Err on the side of avoiding interruptions.
    if device(udid, "info", "lockState")["passcodeRequired"]:
        return
    if device(udid, "info", "processes", "--search", "PelicanReader")["runningProcesses"]:
        raise RuntimeError("Deferring while Pelican may be in use")


def install(udid, app):
    require_idle(udid)
    installed = device(udid, "install", "app", str(app), timeout=100)["installedApplications"]
    if len(installed) != 1 or installed[0]["bundleID"] != APP:
        raise RuntimeError("Unexpected install result")
    return installed[0]["installationURL"]


def run(state, now, force=False):
    record = state / "installed.json"
    info = json.loads(record.read_text())
    old = info["expires"]
    if set(old) != {APP, APP + ".Share"}:
        raise RuntimeError("Missing profile history")
    if not force and min(old.values()) > now + 6 * DAY:
        return "Not due"
    udid, team = info["udid"], info["team"]

    def check_installation():
        if current_url(udid) != info["url"]:
            raise RuntimeError("Installation changed. Re-enroll the current build")

    check_installation()
    pending = state / "pending.json"
    staged = json.loads(pending.read_text()) if pending.exists() else None
    if (staged and staged["url"] == info["url"] and
            staged["until"] > now + 5 * DAY and Path(staged["app"]).is_dir()):
        app = Path(staged["app"])
    else:
        pending.unlink(missing_ok=True)
        app = refresh(state / "source", state, team, udid, old)
    dates = inspect_app(app, team, udid)
    if (set(dates) != set(old) or min(dates.values()) < now + 5 * DAY or
            any(dates[key] <= old[key] for key in old)):
        raise RuntimeError("Both provisioning profiles must advance")
    save(pending, dict(url=info["url"], app=str(app), until=min(dates.values())))
    check_installation()
    url = install(udid, app)
    if not url or url == info["url"]:
        raise RuntimeError("No new installation path reported")
    # Commit Apple's receipt before any further network operation.
    save(record, dict(info, url=url, expires=dates))
    pending.unlink()
    if current_url(udid) != url:
        raise RuntimeError("Device did not confirm the new installation")
    return "Renewed"


def warn(state, now, expiry):
    stamp = state / "warned"
    if expiry - now > 2 * DAY or (stamp.exists() and now - stamp.stat().st_mtime < DAY):
        return
    subprocess.run(["/usr/bin/osascript", "-e",
                    'display notification "Check the iPhone connection and renewal status." '
                    'with title "Pelican Reader needs renewal"'], timeout=10, capture_output=True)
    stamp.touch()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_mutually_exclusive_group()
    actions.add_argument("--force", action="store_true", help="Ignore the time threshold only")
    actions.add_argument("--status", action="store_true")
    args = parser.parse_args()
    os.umask(0o077)
    with (STATE / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        now = int(time.time())
        status = STATE / "status.json"
        if args.status:
            print(status.read_text() if status.exists() else "No checks yet")
            return 0
        failed = False
        try:
            message = run(STATE, now, args.force)
        except Exception as error:
            failed = True
            message = str(error) if isinstance(error, RuntimeError) else type(error).__name__
        info = json.loads((STATE / "installed.json").read_text())
        expiry = min(info["expires"].values())
        def local(t):
            return datetime.datetime.fromtimestamp(t).astimezone().isoformat()
        save(status, dict(checked=local(now), result=message, expires=local(expiry),
                          revision=info["revision"][:12]))
        print(message, "• expires", local(expiry))
        if failed:
            warn(STATE, now, expiry)
        return int(failed)


if __name__ == "__main__":
    sys.exit(main())
