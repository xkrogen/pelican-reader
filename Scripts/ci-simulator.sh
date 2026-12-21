#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

xcodebuild -version
# Select an available iPhone on the newest installed iOS simulator runtime.
simulator_id=${SIMULATOR_ID:-$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
runtimes = json.load(sys.stdin)["devices"]
candidates = []
for runtime, devices in runtimes.items():
    match = re.fullmatch(r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-(\d+)-(\d+)(?:-(\d+))?", runtime)
    if match:
        version = tuple(int(n or 0) for n in match.groups())
        for device in devices:
            if device.get("isAvailable") and device["name"].startswith("iPhone"):
                candidates.append((version, device["name"], device["udid"]))
if not candidates:
    sys.exit("No available iPhone simulator found")
print(max(candidates)[2])
')}
echo "Using iPhone simulator $simulator_id"

python3 Scripts/fixture_server.py &
fixture_pid=$!
trap 'kill "$fixture_pid" 2>/dev/null || true; wait "$fixture_pid" 2>/dev/null || true' EXIT
for attempt in {1..30}; do
  kill -0 "$fixture_pid" 2>/dev/null || { echo 'Fixture server exited' >&2; exit 1; }
  if curl --fail --silent --max-time 1 http://127.0.0.1:8765/health >/dev/null; then
    break
  fi
  if [[ $attempt == 30 ]]; then echo 'Fixture server unavailable' >&2; exit 1; fi
  sleep 1
done

runner=(xcodebuild)
if [[ ${GITHUB_ACTIONS:-} == true ]]; then
  runner=(python3 Scripts/ci_xcode.py "$simulator_id")
fi
"${runner[@]}" -project PelicanReader.xcodeproj -scheme PelicanReader \
  -destination "platform=iOS Simulator,id=$simulator_id,arch=arm64" \
  -onlyUsePackageVersionsFromResolvedFile -parallel-testing-enabled NO ARCHS=arm64 test "$@"
