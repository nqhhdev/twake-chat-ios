#!/usr/bin/env bash
# Finds the simulator of an xcodebuild destination that names OS=X.Y and name=N, starts its boot without
# waiting for it and prints its udid. LOG gets simctl's boot status and the time the boot finished.
# Usage: scripts/boot-simulator.sh DESTINATION LOG
set -euo pipefail
os="$(sed -n 's/.*OS=\([0-9.]*\).*/\1/p' <<<"$1")"
name="$(sed -n 's/.*name=\([^,]*\).*/\1/p' <<<"$1")"
udid="$(xcrun simctl list devices available --json |
  jq -er --arg runtime "com.apple.CoreSimulator.SimRuntime.iOS-${os//./-}" --arg name "$name" \
    'first(.devices[$runtime][]? | select(.name == $name).udid)')"
nohup bash -c 'date -u "+%H:%M:%S boot started"
  xcrun simctl bootstatus "$0" -b && date -u "+%H:%M:%S boot finished"' "$udid" >"$2" 2>&1 </dev/null &
echo "$udid"
