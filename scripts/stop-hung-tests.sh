#!/usr/bin/env bash
# Waits LIMIT seconds. If nothing stopped it by then, samples the running test processes into OUT_DIR and interrupts
# the caller's xcodebuild, which then still writes its result bundle. Start it in the background beside xcodebuild and
# kill it when xcodebuild ends.
# Usage: scripts/stop-hung-tests.sh LIMIT OUT_DIR
set -u
limit="$1"
out="$2"

sleep "$limit" &
timer=$!
trap 'kill "$timer" 2>/dev/null; exit 0' TERM INT
wait "$timer"

echo "::error::Tests still running after ${limit}s: interrupting xcodebuild. Stacks are in $out."
mkdir -p "$out"
samples=""
for pid in $(pgrep -f 'TwakeChat\.app/TwakeChat|Agents/xctest'); do
  sample "$pid" 5 -file "$out/sample-$pid.txt" >/dev/null 2>&1 &
  samples="$samples $!"
done
if [[ -n "$samples" ]]; then
  (sleep "${SAMPLE_LIMIT:-60}" && kill -9 $samples) >/dev/null 2>&1 &
  deadline=$!
  wait $samples
  kill "$deadline" 2>/dev/null
fi
pkill -INT -P "$PPID" -x xcodebuild
