#!/usr/bin/env bash
# boot: starts booting the simulator that DESTINATION names and returns at once, so its first-boot work runs beside
# the build. wait: waits until it has booted, then until the 1-minute load is at most QUIET_LOAD (4 per core), for no
# longer than QUIET_LIMIT seconds, and prints the load either way.
# Usage: scripts/quiet-simulator.sh boot|wait DESTINATION
set -euo pipefail
command="$1"
destination="$2"
os="$(sed -nE 's/.*OS=([^,]+).*/\1/p' <<<"$destination")"
name="$(sed -nE 's/.*name=([^,]+).*/\1/p' <<<"$destination")"
udid="$(xcrun simctl list devices available -j |
  jq -r --arg runtime "com.apple.CoreSimulator.SimRuntime.iOS-${os//./-}" --arg name "$name" \
    'first(.devices[$runtime][]? | select(.name == $name) | .udid) // empty')"
if [[ -z "$udid" ]]; then
  echo "::error::No available simulator matches $destination."
  exit 1
fi

load() {
  sysctl -n vm.loadavg | awk '{print $2}'
}

case "$command" in
  boot)
    xcrun simctl boot "$udid"
    echo "Booting $name ($udid); load $(load)."
    ;;
  wait)
    started=$SECONDS
    xcrun simctl bootstatus "$udid" -b
    echo "Booted after $((SECONDS - started))s of waiting; load $(load)."
    cores="$(sysctl -n hw.ncpu)"
    quiet="${QUIET_LOAD:-$((4 * cores))}"
    limit="${QUIET_LIMIT:-180}"
    started=$SECONDS
    until awk -v now="$(load)" -v quiet="$quiet" 'BEGIN { exit !(now <= quiet) }'; do
      if ((SECONDS - started >= limit)); then
        echo "::warning::Load still $(load) after ${limit}s (quiet is $quiet on $cores cores): going on."
        exit 0
      fi
      echo "Load $(load), waiting for $quiet."
      sleep "${QUIET_INTERVAL:-10}"
    done
    echo "Quiet after $((SECONDS - started))s; load $(load) on $cores cores."
    ;;
  *)
    echo "usage: $0 boot|wait DESTINATION" >&2
    exit 2
    ;;
esac
