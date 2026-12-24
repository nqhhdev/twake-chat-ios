#!/usr/bin/env bash
# Runs scripts/stop-hung-tests.sh with stub pgrep, sample and pkill on the PATH.
set -euo pipefail
script="$(cd "$(dirname "$0")/.." && pwd)/stop-hung-tests.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
printf '#!/bin/sh\necho 4242\n' >"$work/bin/pgrep"
printf '#!/bin/sh\necho com.apple.main-thread >"$4"\n' >"$work/bin/sample"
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

SAMPLE_LIMIT=487 "$script" 1 "$work/tidy" >"$work/tidy.log"
sleep 1
! ps -A -o args= | grep -qx 'sleep 487' || fail "the kill timer's sleep ends with its sample"
rm "$work/killed"

SAMPLE_INTERVAL=1 SAMPLE_KEEP=2 "$script" 60 "$work/ring" >"$work/ring.log" &
watchdog=$!
sleep 5
kill "$watchdog"
wait "$watchdog" || fail "a stopped sampler exits 0"
[[ ! -e "$work/ring/host-1-4242.txt" ]] || fail "old host samples are dropped"
kept=("$work"/ring/host-*.txt)
[[ -f "${kept[0]}" && ${#kept[@]} -le 3 ]] || fail "the newest host samples are kept"
grep -q 'show its main thread' "$work/ring.log" || fail "the sampler says what it took"
[[ ! -e "$work/killed" ]] || fail "sampling does not interrupt xcodebuild"

printf '#!/bin/sh\necho "$4" >>"%s/started"\nexec sleep 483\n' "$work" >"$work/bin/sample"
SAMPLE_INTERVAL=1 SAMPLE_LIMIT=3 "$script" 60 "$work/slow" >"$work/slow.log" 2>/dev/null &
watchdog=$!
sleep 7
kill "$watchdog"
wait "$watchdog" || fail "a sampler with slow samples exits 0"
(($(wc -l <"$work/started") >= 5)) || fail "a slow sample does not delay the next one"
grep -q 'wrote nothing' "$work/slow/host-1-4242.txt" || fail "a killed sample leaves a note"
grep -q 'wrote nothing' "$work/slow.log" || fail "the sampler counts the samples that wrote nothing"
sleep 1
! ps -A -o args= | grep -qx 'sleep 483' || fail "a stopped sampler leaves no sample running"

printf '#!/bin/sh\nexec sleep 60\n' >"$work/bin/sample"
started=$SECONDS
SAMPLE_LIMIT=1 "$script" 1 "$work/stuck" >"$work/stuck.log" 2>/dev/null
((SECONDS - started < 30)) || fail "a stuck sample is stopped"
grep -q -- "-INT" "$work/killed" || fail "the interrupt comes after a stuck sample"
echo "OK"
