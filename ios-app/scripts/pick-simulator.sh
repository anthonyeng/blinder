#!/usr/bin/env bash
# Prints the UDID of an available iPhone simulator on an iOS 26+ runtime.
# Override with SIMULATOR_UDID=... . Prefers a simulator that is not already booted, so we
# never take over a simulator someone is using for another project.
set -euo pipefail

if [[ -n "${SIMULATOR_UDID:-}" ]]; then
  echo "$SIMULATOR_UDID"
  exit 0
fi

xcrun simctl list -j devices available | /usr/bin/python3 -c '
import json, re, sys
data = json.load(sys.stdin)["devices"]
candidates = []
for runtime, devices in data.items():
    m = re.search(r"iOS-(\d+)-(\d+)", runtime)
    if not m or int(m.group(1)) < 26:
        continue
    version = (int(m.group(1)), int(m.group(2)))
    for d in devices:
        if d["name"].startswith("iPhone") and d.get("isAvailable", True):
            booted = d["state"] == "Booted"
            # sort: not booted first, newest runtime first, then name
            candidates.append((booted, (-version[0], -version[1]), d["name"], d["udid"]))
if not candidates:
    sys.exit("No iPhone simulator with an iOS 26+ runtime is installed.")
candidates.sort()
print(candidates[0][3])
'
