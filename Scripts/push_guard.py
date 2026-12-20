"""Check only history reachable from the refs being published, including deleted files."""
import fnmatch
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def git(*args):
    return subprocess.check_output(["git", *args], stdin=subprocess.DEVNULL)


def private(path):
    # Enforce this even if .gitignore was edited or git add -f was used.
    parts = path.casefold().split("/")
    return (bool(set(parts) & {"journal", "journals", ".private", "xcuserdata", "briefs", "deriveddata", "build"})
            or any(part.endswith((".xcresult", ".xcarchive", ".app", ".bundle")) for part in parts)
            or any(fnmatch.fnmatchcase(parts[-1], pattern) for pattern in (
                "local.xcconfig", ".env", ".env.*", "*.mobileprovision", "*.p8", "*.p12",
                "*.key", "*.pem", "*.cer", "*.ipa", "*.xctestrun", "*.eml", "*.mbox", "*.webarchive", "*.snapshot", "library.json",
                "credentials.json", "client_secret*.json", "googleservice-info.plist", "*.log"))
            or "/".join(parts) in {"docs/requirements.md", "docs/phone-backlog.md"}
            or fnmatch.fnmatchcase("/".join(parts), "docs/prototype-*.md"))


def scan(refs):
    if not refs:
        return
    if git("rev-parse", "--is-shallow-repository").strip() != b"false":
        sys.exit("Push blocked. Fetch the full history before scanning.")
    scanner = Path(os.fsdecode(git("rev-parse", "--git-path", "tools/gitleaks").strip()))
    if not scanner.is_file():
        scanner = shutil.which("gitleaks")
    if not scanner:
        sys.exit("Push blocked. Install Gitleaks and retry.")
    commits = set()
    messages = bytearray()
    for oid, ref in refs:
        messages.extend(ref + b"\n")
        while git("cat-file", "-t", oid).strip() == b"tag":
            tag = git("cat-file", "tag", oid)
            messages.extend(tag + b"\n")
            oid = tag.splitlines()[0].split()[1].decode("ascii")
        commits.add(git("rev-parse", "--verify", oid + "^{commit}").strip().decode("ascii"))

    # Full ancestry catches new branches, rewritten history and intermediate commits.
    # Diff merges against each parent so merge-only changes are included.
    opts = ["--full-history", "--root", "-m", "--no-renames", *sorted(commits)]
    paths = git("log", "--format=", "--name-only", "-z", *opts, "--")
    if any(private(os.fsdecode(path)) for path in paths.split(b"\0") if path):
        sys.exit("Push blocked. Private file in history. Remove it from every affected commit.")
    messages.extend(git("log", "--format=%B", *opts, "--"))
    with tempfile.TemporaryDirectory() as tmp:
        config = Path(tmp) / "rules.toml"
        config.write_text('[extend]\nuseDefault = true\n')
        common = [str(scanner), "--no-banner", "--redact", "--ignore-gitleaks-allow",
                  "--config", str(config), "--gitleaks-ignore-path", tmp]
        subprocess.run([*common, "stdin"], input=messages, check=True)
        subprocess.run([*common, "git", "--log-opts=" + " ".join(opts), "."], check=True)


if __name__ == "__main__":
    os.environ["GIT_NO_REPLACE_OBJECTS"] = "1"
    try:
        if sys.argv[1:] == ["--ci"]:
            ref = os.environ.get("GITHUB_REF", "HEAD")
            target = ref if ref.startswith("refs/tags/") else "HEAD"
            scan([(target, os.fsencode(ref))])
        else:
            updates = []
            for line in sys.stdin.buffer:
                _, oid, ref, _ = line.split()
                if oid.strip(b"0"):  # Remote deletion sends no new objects.
                    if not ref.startswith((b"refs/heads/", b"refs/tags/")):
                        sys.exit("Push blocked. Only branches and tags can be published.")
                    updates.append((oid.decode("ascii"), ref))
            scan(updates)
    except (OSError, subprocess.CalledProcessError, ValueError):
        sys.exit("Push blocked. A secret was detected or the scan could not complete.")
