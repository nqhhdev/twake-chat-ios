#!/usr/bin/env bash
# Until LIMIT seconds pass, records every SAMPLE_INTERVAL seconds the load and the busiest processes in
# OUT_DIR/load.txt. Once the app that hosts the tests has used under STALL_CPU_PERCENT of one core for a whole
# interval, it samples it: one sample per interval and one at a time, at low priority, until STALL_SAMPLES samples of
# one stall are written or STALL_TRIES were tried, keeping the newest SAMPLE_KEEP. A host that has used under
# STARTED_CPU seconds in all has not started its tests (it is still being launched) and is left alone. pgrep, ps and
# pkill can hang: each is killed and left after COMMAND_LIMIT seconds. TEST_OUTPUT does not decide: the SDK keeps logging while the tests stand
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
max_tries="${STALL_TRIES:-6}"
started_cpu="${STARTED_CPU:-3}"
command_limit="${COMMAND_LIMIT:-5}"
scratch="${TMPDIR:-/tmp}/stop-hung-tests.$$"
trap 'rm -f "$scratch" "$scratch.written"' EXIT
each="${SAMPLE_LIMIT:-90}"
taken=0
sampler=""
pids=""
used=""
checked=$SECONDS
tries=0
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

# bounded COMMAND...: prints the command's output and returns its status. One still running after COMMAND_LIMIT
# seconds is killed, not waited for, and the status is 124. Its output goes through a file, so that a command that
# cannot be killed holds no pipe open.
bounded() {
  local job polls=0 status
  "$@" >"$scratch" 2>/dev/null &
  job=$!
  while kill -0 "$job" 2>/dev/null; do
    if ((polls++ >= command_limit * 10)); then
      kill -9 "$job" 2>/dev/null
      return 124
    fi
    sleep 0.1
  done
  wait "$job"
  status=$?
  cat "$scratch"
  return "$status"
}

record() {
  mkdir -p "$out"
  {
    date -u '+%H:%M:%S'
    uptime
    bounded ps -A -o pcpu= -o rss= -o comm= | sort -rn | head -n 8 | sed 's|/.*/||'
  } >>"$out/load.txt" 2>/dev/null
}

# cpu_time PID...: the CPU seconds the processes have used so far; status 124 if ps hung.
cpu_time() {
  local pid line times=""
  for pid in "$@"; do
    line="$(bounded ps -o time= -p "$pid")"
    (($? != 124)) || return 124
    times="$times$line"$'\n'
  done
  awk '{ n = split($1, part, ":"); t = 0; for (i = 1; i <= n; i++) t = t * 60 + part[i]; sum += t }
    END { printf "%.2f", sum }' <<<"$times"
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
  local seconds="$1" name="$2" pid samples="" deadline="" wrote=0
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
    if [[ -s "$out/$name-$pid.txt" ]]; then
      wrote=1
    else
      echo "sample wrote nothing for pid $pid within ${each}s; load: $(sysctl -n vm.loadavg 2>/dev/null)" \
        >"$out/$name-$pid.txt"
    fi
  done
  ((wrote == 0)) || echo "$stall" >>"$scratch.written"
}

while ((SECONDS < limit)); do
  left=$((limit - SECONDS))
  sleep $((left < interval ? left : interval)) &
  wait $!
  ((SECONDS < limit)) || break
  record
  found="$(bounded pgrep -f 'TwakeChat\.app/TwakeChat')"
  (($? != 124)) || continue
  found="$(tr '\n' ' ' <<<"$found")"
  total="$(cpu_time $found)" || continue
  before_pids="$pids"
  before="$used"
  since=$((SECONDS - checked))
  checked=$SECONDS
  pids="$found"
  used="$total"
  [[ -n "${pids// /}" && "$pids" == "$before_pids" ]] || { tries=0; continue; }
  awk -v used="$used" -v started="$started_cpu" 'BEGIN { exit !(used >= started) }' || continue
  spent="$(awk -v now="$used" -v before="$before" 'BEGIN { printf "%.2f", now - before }')"
  if ! awk -v spent="$spent" -v since="$since" -v percent="$percent" 'BEGIN { exit !(spent * 100 < since * percent) }'; then
    tries=0
    continue
  fi
  [[ -n "$sampler" ]] && kill -0 "$sampler" 2>/dev/null && continue
  ((tries > 0)) || stall=$((stall + 1))
  written="$(grep -cx "$stall" "$scratch.written" 2>/dev/null)"
  ((tries < max_tries && written < per_stall)) || continue
  tries=$((tries + 1))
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
pids="$(bounded pgrep -f 'TwakeChat\.app/TwakeChat|Agents/xctest')" && take 5 sample $pids &
wait
bounded pkill -INT -P "$PPID" -x xcodebuild
