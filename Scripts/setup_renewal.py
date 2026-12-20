"""Enroll one verified Debug install and prepare its per-user launchd job."""
import argparse
import json
import os
import plistlib
import re
import shutil
import subprocess
from pathlib import Path

from pelican_renew import APP, STATE, current_url, device, inspect_app, save

LABEL = APP + ".renew"
ROOT = Path(__file__).resolve().parent.parent
SOURCES = ["Config", "PelicanReader.xcodeproj", "PelicanReader", "PelicanShare",
           "PelicanShared", "PelicanReaderTests", "PelicanReaderUITests"]


def git(*args):
    return subprocess.check_output(["/usr/bin/git", *args], cwd=ROOT)


def resolve_packages(source, state):
    subprocess.run(["/usr/bin/xcodebuild", "-resolvePackageDependencies",
                    "-project", "PelicanReader.xcodeproj", "-scheme", "PelicanReader",
                    "-onlyUsePackageVersionsFromResolvedFile",
                    "-derivedDataPath", state / "BuildData",
                    "-clonedSourcePackagesDirPath", state / "SourcePackages"],
                   cwd=source, check=True, timeout=360)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, help="Debug PelicanReader.app built from HEAD")
    parser.add_argument("receipt", type=Path, help="devicectl install --json-output file")
    args = parser.parse_args()
    os.umask(0o077)
    plist = Path.home() / "Library/LaunchAgents" / (LABEL + ".plist")
    if STATE.exists() or plist.exists():
        raise SystemExit("Already configured. Disable and archive the previous enrollment first.")
    if git("status", "--porcelain", "--untracked-files=all", "--", *SOURCES):
        raise SystemExit("App sources must be clean before pinning.")
    local = ROOT / "Config/Local.xcconfig"
    team = re.search(r"^DEVELOPMENT_TEAM\s*=\s*([A-Z0-9]{10})\s*$", local.read_text(), re.M)
    if not team:
        raise SystemExit("Set DEVELOPMENT_TEAM in Config/Local.xcconfig.")
    receipt = json.loads(args.receipt.read_text())["result"]
    udid = device(receipt["deviceIdentifier"], "info", "details")["hardwareProperties"]["udid"]
    installed, = receipt["installedApplications"]
    if installed["bundleID"] != APP or current_url(udid) != installed["installationURL"]:
        raise SystemExit("The receipt does not match the phone's current Pelican install.")
    expires = inspect_app(args.app, team[1], udid)
    revision = git("rev-parse", "HEAD").decode().strip()
    STATE.mkdir(mode=0o700)
    source = STATE / "source"
    source.mkdir()
    subprocess.run(["/usr/bin/tar", "-xf", "-", "-C", source],
                   input=git("archive", revision, "--", *SOURCES), check=True)
    shutil.copyfile(local, source / "Config/Local.xcconfig")
    # SwiftPM checkouts can point to absolute cache paths. Resolve in the final location.
    resolve_packages(source, STATE)
    for script in ("pelican_renew.py", "pelican_signing.py"):
        shutil.copyfile(ROOT / "Scripts" / script, STATE / script)
    save(STATE / "installed.json", dict(udid=udid, team=team[1], revision=revision,
                                        expires=expires, url=installed["installationURL"]))
    job = dict(Label=LABEL, RunAtLoad=True, StartInterval=3600, ProcessType="Background",
               ProgramArguments=["/usr/bin/python3", "-B", str(STATE / "pelican_renew.py")],
               StandardErrorPath=str(STATE / "agent-error.log"), Umask=0o077)
    plist.parent.mkdir(exist_ok=True)
    with plist.open("xb") as f:
        plistlib.dump(job, f)
    print("Prepared", plist)


if __name__ == "__main__":
    main()
