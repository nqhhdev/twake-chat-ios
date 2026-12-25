#!/usr/bin/env bash
# Boots the simulator of an xcodebuild destination that names OS=X.Y and name=N, waits for the boot and stops
# system services the tests do not use, so that they take no memory beside the tests. Prints its udid; the rest
# goes to stderr. A service the runtime does not have is skipped.
# Usage: scripts/quiet-simulator.sh DESTINATION
set -euo pipefail
services="PosterBoard chronod newsd weatherd calaccessd healthd healthappd healthrecordsd finhealthd passd siriactionsd
  email.maild icloudmailagent sharingd contacts.postersyncd suggestd photoanalysisd mediaanalysisd"
os="$(sed -n 's/.*OS=\([0-9.]*\).*/\1/p' <<<"$1")"
name="$(sed -n 's/.*name=\([^,]*\).*/\1/p' <<<"$1")"
udid="$(xcrun simctl list devices available --json |
  jq -er --arg runtime "com.apple.CoreSimulator.SimRuntime.iOS-${os//./-}" --arg name "$name" \
    'first(.devices[$runtime][]? | select(.name == $name).udid)')"
{
  date -u '+%H:%M:%S boot started'
  xcrun simctl bootstatus "$udid" -b
  date -u '+%H:%M:%S boot finished'
  echo "Services before:"
  xcrun simctl spawn "$udid" launchctl list || true
  for service in $services; do
    (
      label="com.apple.$service"
      xcrun simctl spawn "$udid" launchctl disable "system/$label" || echo "not disabled: $label"
      xcrun simctl spawn "$udid" launchctl bootout "system/$label" || echo "not stopped: $label"
    ) &
  done
  wait
  echo "Services after:"
  xcrun simctl spawn "$udid" launchctl list || true
  date -u '+%H:%M:%S services stopped'
} >&2
echo "$udid"
