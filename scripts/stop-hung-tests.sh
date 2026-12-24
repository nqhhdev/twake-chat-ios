#!/usr/bin/env bash
# Until LIMIT seconds pass, samples the app that hosts the tests every SAMPLE_INTERVAL seconds into OUT_DIR, keeping
# the newest SAMPLE_KEEP, so a failed run shows what its main thread was doing. If nothing stopped it by then, samples
# the running test processes and interrupts the caller's xcodebuild, which then still writes its result bundle. Start
# it in the background beside xcodebuild and kill it when xcodebuild ends.
# Usage: scripts/stop-hung-tests.sh LIMIT OUT_DIR
set -u
limit="$1"
out="$2"
interval="${SAMPLE_INTERVAL:-30}"
keep="${SAMPLE_KEEP:-20}"
taken=0
timer=""
samples=""
deadline=""

stopped() {
  kill $timer $samples $deadline 2>/dev/null
  if ((taken > 0)); then
    echo "Took $taken samples of the test host, $(grep -l 'com.apple.main-thread' "$out"/host-*.txt 2>/dev/null |
      wc -l | tr -d ' ') of the kept ones show its main thread."
  fi
  exit 0
}
trap stopped TERM INT

# take PATTERN SECONDS NAME: samples every matching process into OUT_DIR/NAME-pid.txt, stopping a sample that sticks.
take() {
  local pid
  samples=""
  for pid in $(pgrep -f "$1"); do
    mkdir -p "$out"
    sample "$pid" "$2" -file "$out/$3-$pid.txt" >/dev/null 2>&1 &
    samples="$samples $!"
  done
  [[ -n "$samples" ]] || return 1
  (
    trap 'kill $! 2>/dev/null; exit 0' TERM
    sleep "${SAMPLE_LIMIT:-60}" &
    wait $! && kill -9 $samples
  ) >/dev/null 2>&1 &
  deadline=$!
  wait $samples
  kill "$deadline" 2>/dev/null
  samples=""
}

while ((SECONDS < limit)); do
  left=$((limit - SECONDS))
  sleep $((left < interval ? left : interval)) &
  timer=$!
  wait "$timer"
  ((SECONDS < limit)) || break
  if take 'TwakeChat\.app/TwakeChat' 1 "host-$((taken + 1))"; then
    taken=$((taken + 1))
    rm -f "$out/host-$((taken - keep))-"*.txt
  fi
done

echo "::error::Tests still running after ${limit}s: interrupting xcodebuild. Stacks are in $out."
mkdir -p "$out"
take 'TwakeChat\.app/TwakeChat|Agents/xctest' 5 sample
pkill -INT -P "$PPID" -x xcodebuild
