#!/usr/bin/env bash
# Runs scripts/stop-hung-tests.sh with stub pgrep, sample and pkill on the PATH.
set -euo pipefail
script="$(cd "$(dirname "$0")/.." && pwd)/stop-hung-tests.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
printf '#!/bin/sh\necho 4242\n' >"$work/bin/pgrep"
printf '#!/bin/sh\necho stacks >"$4"\n' >"$work/bin/sample"
printf '#!/bin/sh\necho "$@" >>"%s/killed"\n' "$work" >"$work/bin/pkill"
chmod +x "$work"/bin/*
export PATH="$work/bin:$PATH"

fail() {
  echo "FAIL: $1"
  exit 1
}

"$script" 30 "$work/early" >"$work/early.log" &
watchdog=$!
sleep 1
kill "$watchdog"
wait "$watchdog" || fail "a stopped watchdog exits 0"
[[ ! -e "$work/early" && ! -e "$work/killed" ]] || fail "a stopped watchdog does nothing"

"$script" 1 "$work/late" >"$work/late.log"
grep -q '^::error::' "$work/late.log" || fail "a hang is reported"
[[ -f "$work/late/sample-4242.txt" ]] || fail "the test process is sampled"
grep -q -- "-INT -P $$ -x xcodebuild" "$work/killed" || fail "only the caller's xcodebuild is interrupted"
rm "$work/killed"
printf '#!/bin/sh\nexec sleep 60\n' >"$work/bin/sample"
started=$SECONDS
SAMPLE_LIMIT=1 "$script" 1 "$work/stuck" >"$work/stuck.log" 2>/dev/null
((SECONDS - started < 30)) || fail "a stuck sample is stopped"
grep -q -- "-INT" "$work/killed" || fail "the interrupt comes after a stuck sample"
echo "OK"
