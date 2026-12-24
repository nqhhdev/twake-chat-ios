#!/usr/bin/env bash
# Until LIMIT seconds pass, records every SAMPLE_INTERVAL seconds the load and the busiest processes in
# OUT_DIR/load.txt. Once TEST_OUTPUT has not grown for SAMPLE_AFTER_QUIET seconds, it also samples the app that hosts
# the tests, one sample at a time at low priority, keeping the newest SAMPLE_KEEP, so a failed run shows what its main
# thread was doing. A sample still running after SAMPLE_LIMIT seconds is killed and its file says so. If nothing stopped
# it by LIMIT, samples the running test processes and interrupts the caller's xcodebuild, which then still writes its
# result bundle. Start it in the background beside xcodebuild and kill it when xcodebuild ends.
# Usage: scripts/stop-hung-tests.sh LIMIT OUT_DIR TEST_OUTPUT
set -u
limit="$1"
out="$2"
output="$3"
interval="${SAMPLE_INTERVAL:-30}"
keep="${SAMPLE_KEEP:-20}"
quiet="${SAMPLE_AFTER_QUIET:-90}"
each="${SAMPLE_LIMIT:-90}"
taken=0
sampler=""
size=""
grown=$SECONDS

stopped() {
  kill $(jobs -p) 2>/dev/null
  wait
  if ((taken > 0)); then
    echo "Took $taken samples of the test host, $(count 'com.apple.main-thread') of the kept ones show its main" \
      "thread, $(count 'sample wrote nothing') wrote nothing."
  fi
  exit 0
}
trap stopped TERM INT

count() {
  grep -l "$1" "$out"/host-*.txt 2>/dev/null | wc -l | tr -d ' '
}

record() {
  mkdir -p "$out"
  {
    date -u '+%H:%M:%S'
    uptime
    ps -A -o pcpu= -o rss= -o comm= | sort -rn | head -n 8 | sed 's|/.*/||'
  } >>"$out/load.txt" 2>/dev/null
}

# take SECONDS NAME PID...: samples the processes at once into OUT_DIR/NAME-pid.txt. Run it in the background.
take() {
  local seconds="$1" name="$2" pid samples="" deadline=""
  shift 2
  trap 'kill $samples $deadline 2>/dev/null; exit 0' TERM
  mkdir -p "$out"
  for pid in "$@"; do
    nice -n 10 sample "$pid" "$seconds" -file "$out/$name-$pid.txt" >/dev/null 2>&1 &
    samples="$samples $!"
  done
  (
    trap 'kill $! 2>/dev/null; exit 0' TERM
    sleep "$each" &
    wait $! && kill -9 $samples
  ) >/dev/null 2>&1 &
  deadline=$!
  wait $samples
  kill "$deadline" 2>/dev/null
  for pid in "$@"; do
    [[ -s "$out/$name-$pid.txt" ]] ||
      echo "sample wrote nothing for pid $pid within ${each}s; load: $(sysctl -n vm.loadavg 2>/dev/null)" \
        >"$out/$name-$pid.txt"
  done
}

while ((SECONDS < limit)); do
  left=$((limit - SECONDS))
  sleep $((left < interval ? left : interval)) &
  wait $!
  ((SECONDS < limit)) || break
  record
  now="$(wc -c 2>/dev/null <"$output")"
  if [[ "$now" != "$size" ]]; then
    size="$now"
    grown=$SECONDS
  fi
  ((SECONDS - grown >= quiet)) || continue
  [[ -n "$sampler" ]] && kill -0 "$sampler" 2>/dev/null && continue
  pids="$(pgrep -f 'TwakeChat\.app/TwakeChat')" || continue
  taken=$((taken + 1))
  rm -f "$out/host-$((taken - keep))-"*.txt
  take 1 "host-$taken" $pids &
  sampler=$!
done

echo "::error::Tests still running after ${limit}s: interrupting xcodebuild. Stacks are in $out."
mkdir -p "$out"
pids="$(pgrep -f 'TwakeChat\.app/TwakeChat|Agents/xctest')" && take 5 sample $pids &
wait
pkill -INT -P "$PPID" -x xcodebuild
