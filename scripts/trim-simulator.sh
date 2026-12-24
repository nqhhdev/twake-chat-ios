#!/usr/bin/env bash
# Boots the simulator and turns off launch daemons that no unit test needs, so that its first boot does less work
# while the tests run: widgets (chronod), Spotlight search, Siri shortcuts, News, Health, photo analysis and
# suggestions. It only changes that simulator. It does not wait for the boot to finish. A daemon that cannot be
# turned off is named and left running; only a missing simulator fails the script.
# Usage: scripts/trim-simulator.sh DESTINATION, e.g. "platform=iOS Simulator,OS=26.5,name=iPhone 17"
set -uo pipefail
os="$(sed -n 's/.*OS=\([^,]*\).*/\1/p' <<<"$1")"
name="$(sed -n 's/.*name=\([^,]*\).*/\1/p' <<<"$1")"
udid="$(xcrun simctl list devices available -j |
  jq -r --arg runtime "com.apple.CoreSimulator.SimRuntime.iOS-${os//./-}" --arg name "$name" \
    'first(.devices[$runtime][]? | select(.name == $name) | .udid) // empty')"
if [[ -z "$udid" ]]; then
  echo "No available simulator named $name under iOS $os."
  exit 1
fi
xcrun simctl boot "$udid" || exit 1
off=0
for daemon in chronod searchd spotlightknowledged spotlightknowledged.updater siriactionsd newsd healthd \
  healthappd mediaanalysisd photoanalysisd suggestd; do
  label="system/com.apple.$daemon"
  if xcrun simctl spawn "$udid" launchctl disable "$label"; then
    xcrun simctl spawn "$udid" launchctl bootout "$label" || echo "com.apple.$daemon was not running."
    off=$((off + 1))
  else
    echo "com.apple.$daemon stays on."
  fi
done
echo "Turned off $off launch daemons in $name ($udid)."
xcrun simctl spawn "$udid" launchctl print-disabled system | grep -c '=> disabled\|=> true' || true
