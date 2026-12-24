#!/usr/bin/env bash
# Until LIMIT seconds pass, records every SAMPLE_INTERVAL seconds the load and the busiest processes in
# OUT_DIR/load.txt. Once the app that hosts the tests has used under STALL_CPU_PERCENT of one core for a whole
# interval, it samples it: one sample per interval and one at a time, at low priority, at most STALL_SAMPLES for one
# stall, keeping the newest SAMPLE_KEEP. TEST_OUTPUT does not decide: the SDK keeps logging while the tests stand
# still, and the test lines can arrive only after a stall. OUT_DIR/stalls.txt and the job log get the time and the
# last finished test known by then, and the job log also the main thread of the first sample of a stall that has one (its
# heaviest path, the 40 innermost lines). A sample still running after SAMPLE_LIMIT seconds is killed and its file says so. If
# nothing stopped it by LIMIT, samples the running test processes and interrupts the caller's xcodebuild, which then
# still writes its result bundle. Start it in the background beside xcodebuild and kill it when xcodebuild ends.
# Usage: scripts/stop-hung-tests.sh LIMIT OUT_DIR TEST_OUTPUT
set -u
limit="$1"
out="$2"
output="$3"
interval="${SAMPLE_INTERVAL:-30}"
keep="${SAMPLE_KEEP:-20}"
percent="${STALL_CPU_PERCENT:-10}"
per_stall="${STALL_SAMPLES:-3}"
each="${SAMPLE_LIMIT:-90}"
taken=0
sampler=""
pids=""
used=""
checked=$SECONDS
in_stall=0
stall=0

stopped() {
  kill $(jobs -p) 2>/dev/null
  wait
  if ((taken > 0)); then
    echo "Took $taken samples of the test host, $(count 'Main Thread|com\.apple\.main-thread') of the kept ones show its main" \
      "thread, $(count 'sample wrote nothing') wrote nothing."
  fi
  exit 0
}
trap stopped TERM INT

count() {
  grep -lE "$1" "$out"/host-*.txt 2>/dev/null | wc -l | tr -d ' '
}

record() {
  mkdir -p "$out"
  {
    date -u '+%H:%M:%S'
    uptime
    ps -A -o pcpu= -o rss= -o comm= | sort -rn | head -n 8 | sed 's|/.*/||'
  } >>"$out/load.txt" 2>/dev/null
}

# cpu_time PID...: the CPU seconds the processes have used so far.
cpu_time() {
  local pid
  for pid in "$@"; do ps -o time= -p "$pid" 2>/dev/null; done |
    awk '{ n = split($1, part, ":"); t = 0; for (i = 1; i <= n; i++) t = t * 60 + part[i]; sum += t }
      END { printf "%.2f", sum }'
}

last_finished() {
  grep -aE '(Test|Test Case) .* (passed|failed)' "$output" 2>/dev/null | tail -n 1 | cut -c1-200
}

# main_stack FILE: the main thread's heaviest path in a sample, its 40 innermost lines.
main_stack() {
  awk '/^ +[0-9]+ Thread_/ { if (on) exit; on = /Main Thread|com\.apple\.main-thread/; if (on) print; next }
    on { if (!match($0, /^[ +!:|]+[0-9]/) || RLENGTH <= depth) exit; depth = RLENGTH; sub(/^[ +!:|]+/, "  "); print }' "$1" |
    cut -c1-200 | tail -n 40
}

# print_stack NAME PID...: once per stall, the first main thread stack among the samples NAME-pid.txt, to the job log.
print_stack() {
  local name="$1" pid stack
  shift
  [[ -e "$out/stack-$stall.txt" ]] && return
  for pid in "$@"; do
    stack="$(main_stack "$out/$name-$pid.txt" 2>/dev/null)"
    [[ -n "$stack" ]] || continue
    printf 'Main thread of the test host, stall %s, %s:\n%s\n' "$stall" "$name" "$stack" | tee "$out/stack-$stall.txt"
    return
  done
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
  before_pids="$pids"
  before="$used"
  since=$((SECONDS - checked))
  checked=$SECONDS
  pids="$(pgrep -f 'TwakeChat\.app/TwakeChat' | tr '\n' ' ')"
  used="$(cpu_time $pids)"
  [[ -n "$pids" && "$pids" == "$before_pids" ]] || { in_stall=0; continue; }
  spent="$(awk -v now="$used" -v before="$before" 'BEGIN { printf "%.2f", now - before }')"
  if ! awk -v spent="$spent" -v since="$since" -v percent="$percent" 'BEGIN { exit !(spent * 100 < since * percent) }'; then
    in_stall=0
    continue
  fi
  ((in_stall < per_stall)) || continue
  [[ -n "$sampler" ]] && kill -0 "$sampler" 2>/dev/null && continue
  ((in_stall > 0)) || stall=$((stall + 1))
  in_stall=$((in_stall + 1))
  taken=$((taken + 1))
  rm -f "$out/host-$((taken - keep))-"*.txt
  mkdir -p "$out"
  echo "$(date -u '+%H:%M:%S') host-$taken: the test host used ${spent}s of CPU in ${since}s;" \
    "last finished: $(last_finished)" | tee -a "$out/stalls.txt"
  {
    take 1 "host-$taken" $pids
    print_stack "host-$taken" $pids
  } &
  sampler=$!
done

echo "::error::Tests still running after ${limit}s: interrupting xcodebuild. Stacks are in $out."
mkdir -p "$out"
pids="$(pgrep -f 'TwakeChat\.app/TwakeChat|Agents/xctest')" && take 5 sample $pids &
wait
pkill -INT -P "$PPID" -x xcodebuild
