#!/usr/bin/env bash
# Runs scripts/quiet-simulator.sh with stub xcrun and sysctl on the PATH.
set -euo pipefail
script="$(cd "$(dirname "$0")/.." && pwd)/quiet-simulator.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
cat >"$work/bin/xcrun" <<STUB
#!/bin/sh
if [ "\$2" = list ]; then
  echo '{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-5":[{"name":"iPhone 17 Pro","udid":"PRO"},{"name":"iPhone 17","udid":"UDID"}]}}'
else
  echo "\$2 \$3" >>"$work/calls"
fi
STUB
cat >"$work/bin/sysctl" <<STUB
#!/bin/sh
[ "\$2" = hw.ncpu ] && echo 3 && exit 0
echo "{ \$(head -n 1 "$work/loads") 0 0 }"
[ "\$(wc -l <"$work/loads")" -gt 1 ] && sed 1d "$work/loads" >"$work/rest" && mv "$work/rest" "$work/loads"
exit 0
STUB
chmod +x "$work"/bin/*
export PATH="$work/bin:$PATH"
destination="platform=iOS Simulator,OS=26.5,name=iPhone 17"

fail() {
  echo "FAIL: $1"
  exit 1
}

echo 30 >"$work/loads"
"$script" boot "$destination" >/dev/null
grep -qx 'boot UDID' "$work/calls" || fail "the named simulator boots"

printf '40\n40\n40\n11\n' >"$work/loads"
QUIET_INTERVAL=0 "$script" wait "$destination" >"$work/quiet.log"
grep -qx 'bootstatus UDID' "$work/calls" || fail "the boot is awaited"
grep -q '^Quiet after' "$work/quiet.log" || fail "a falling load is waited for"

echo 40 >"$work/loads"
QUIET_LIMIT=1 QUIET_INTERVAL=1 "$script" wait "$destination" >"$work/busy.log" || fail "a busy runner goes on"
grep -q '^::warning::Load still 40' "$work/busy.log" || fail "the load is printed when the limit is reached"

"$script" boot "platform=iOS Simulator,OS=26.5,name=iPhone 99" >"$work/none.log" && fail "an unknown simulator fails"
grep -q '^::error::' "$work/none.log" || fail "an unknown simulator is reported"
echo "OK"
