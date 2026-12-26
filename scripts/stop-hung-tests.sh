#!/usr/bin/env bash
# Until LIMIT seconds pass, records every SAMPLE_INTERVAL seconds the load and the busiest processes in
# OUT_DIR/load.txt. The hosts are the app that hosts the tests and the xctest process of the package tests. Once they
# have used under STALL_CPU_PERCENT of one core for a whole interval, or TEST_OUTPUT has shown no newly finished test
# for STALL_SILENCE seconds although they are busy, it samples them: one sample per interval and one at a time, at low priority, until STALL_SAMPLES samples of
# one stall are written or STALL_TRIES were tried, keeping the newest SAMPLE_KEEP. A host that has used under
# STARTED_CPU seconds in all has not started its tests (it is still being launched) and is left alone. pgrep, ps and
# pkill can hang: each is killed and left after COMMAND_LIMIT seconds. Only the finished tests in TEST_OUTPUT count, not
# its size: the SDK keeps logging while the tests stand still. The test lines can arrive late, which costs a few samples
# of a host that was not stalled. OUT_DIR/stalls.txt and the job log get the time and the
# last finished test known by then, and the job log also the main thread of the first sample of a stall that has one (its
# heaviest path, the 40 innermost lines). A sample still running after SAMPLE_LIMIT seconds is killed and its file says so. If
# nothing stopped it by LIMIT, samples the running test processes and interrupts the caller's xcodebuild, which then
# still writes its result bundle. Every interval it also adds one line about CPU, memory, swap and disk0 to
# OUT_DIR/vitals.txt, and prints that file to the job log when it ends. Under load the intervals grow (up to 69 s
# seen). Start it in the background beside xcodebuild and kill it when xcodebuild ends.
# The watching runs in a process group of its own and this shell only waits for it: bash 5.2 loses a trap that fires
# while it parses a $(...), so the shell that is signalled must not run one.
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
silence="${STALL_SILENCE:-30}"
scratch="${TMPDIR:-/tmp}/stop-hung-tests.$$"
trap 'rm -f "$scratch" "$scratch.written" "$scratch.taken"' EXIT
each="${SAMPLE_LIMIT:-90}"
taken=0
sampler=""
pids=""
used=""
checked=$SECONDS
tries=0
stall=0
counters=""
finished=""
quiet_since=0

stopped() {
  [[ -z "${!-}" ]] || kill -- "-$!" 2>/dev/null
  wait 2>/dev/null
  [[ ! -s "$scratch.taken" ]] || read -r taken <"$scratch.taken"
  if ((taken > 0)); then
    echo "Took $taken samples of the test host, $(count 'Main Thread|com\.apple\.main-thread') of the kept ones show its main" \
      "thread, $(count 'sample wrote nothing') wrote nothing."
  fi
  print_vitals
  exit 0
}

count() {
  grep -lE "$1" "$out"/host-*.txt 2>/dev/null | wc -l | tr -d ' '
}

# bounded COMMAND...: prints the command's output and returns its status. One still running after COMMAND_LIMIT
# seconds is killed, not waited for, and the status is 124. Its output goes through a file, so that a command that
# cannot be killed holds no pipe open. Each call gets a new file, so that what a killed command left running still
# writes does not reach a later one.
bounded() {
  local job polls=0 status
  rm -f "$scratch"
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
  local processes
  mkdir -p "$out"
  processes="$(bounded ps -A -o pcpu= -o rss= -o comm= | sed 's|/.*/||')"
  {
    date -u '+%H:%M:%S'
    uptime
    sort -rn <<<"$processes" | head -n 8
  } >>"$out/load.txt" 2>/dev/null
  record_vitals "$processes"
}

# record_vitals PS_OUTPUT: one line in OUT_DIR/vitals.txt, and once one with the RAM and cores. The paging and disk
# figures are what was added since the last line that had them, so a lost reading is counted in the next one. A figure
# that did not arrive, or has no earlier reading to count from, is "?"; readings from before a command hung are kept.
# The resident sizes count shared pages in every process.
record_vitals() {
  local readings report largest
  readings="$(bounded sh -c 'vm_stat
    sysctl vm.loadavg vm.swapusage kern.memorystatus_vm_pressure_level hw.memsize hw.ncpu
    iostat -d -I disk0
    iostat -n 0 -c 2 -w 1' || cat "$scratch")"
  report="$(awk -v before="$counters" '
    function had(i) { return (i in old) && old[i] != "-" }
    function added(i, scale, unit) {
      return (i in now) && had(i) && scale ? sprintf("%.0f%s", (now[i] - old[i]) * scale, unit) : "?"
    }
    function pages(n) { return page && n != "" ? sprintf("%.0fMB", n * page / 1048576) : "?" }
    function known(v) { return v != "" ? v : "?" }
    BEGIN { split(before, old) }
    /page size of/ { page = $8 }
    /^Pages (free|speculative):/ { free = free + $3 }
    /^Pages occupied by compressor:/ { packed = $5 }
    /^Pageins:/ { now[1] = $2 + 0 }
    /^Pageouts:/ { now[2] = $2 + 0 }
    /^Swapins:/ { now[3] = $2 + 0 }
    /^Swapouts:/ { now[4] = $2 + 0 }
    /^Decompressions:/ { now[5] = $2 + 0 }
    /^ *[0-9.]+ +[0-9]+ +[0-9.]+ *$/ { now[6] = $3; now[7] = $2 }
    /^ *[0-9]+ +[0-9]+ +[0-9]+ +[0-9.]+ +[0-9.]+ +[0-9.]+ *$/ { cpu = "user " $1 "% system " $2 "% idle " $3 "%" }
    /^vm.loadavg:/ { load = $3 }
    /^vm.swapusage:/ { swap = $7 }
    /pressure_level:/ { pressure = $2 }
    /^hw.memsize:/ { ram = $2 / 1048576 }
    /^hw.ncpu:/ { cores = $2 }
    END {
      if (ram && cores) printf "RAM %.0fMB, %d cores", ram, cores
      printf "\n"
      mb = page / 1048576
      printf "load %s, CPU %s, pressure %s, free %s, compressor %s, swap used %s; added: pagein %s, pageout %s,", \
        known(load), known(cpu), known(pressure), pages(free), pages(packed), known(swap), \
        added(1, mb, "MB"), added(2, mb, "MB")
      printf " swapin %s, swapout %s, decompressed %s, disk %s in %s transfers\n", \
        added(3, mb, "MB"), added(4, mb, "MB"), added(5, mb, "MB"), added(6, 1, "MB"), added(7, 1, "")
      for (i = 1; i <= 7; i++) printf "%s ", (i in now) ? sprintf("%.2f", now[i]) : had(i) ? old[i] : "-"
    }' <<<"$readings")"
  largest="$(sort -k 2 -rn <<<"$1" | awk '{ total += $2 }
    NR <= 4 && NF > 2 { size = $2; $1 = $2 = ""; sub(/^ +/, ""); top = top sprintf(", %s %.0fMB", $0, size / 1024) }
    END { if (total) printf "all %.0fMB%s", total / 1024, top; else printf "?" }')"
  grep -q '^RAM ' "$out/vitals.txt" 2>/dev/null || sed -n '1{/^RAM /p;}' <<<"$report" >>"$out/vitals.txt"
  counters="$(sed -n 3p <<<"$report")"
  echo "$(date -u '+%H:%M:%S') $(sed -n 2p <<<"$report"); resident: $largest" >>"$out/vitals.txt"
}

print_vitals() {
  [[ -s "$out/vitals.txt" ]] || return 0
  echo "Memory, swap and disk while the tests ran (added: since the reading before):"
  cat "$out/vitals.txt"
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

watch() {
  while ((SECONDS < limit)); do
    left=$((limit - SECONDS))
    sleep $((left < interval ? left : interval))
    ((SECONDS < limit)) || break
    record
    latest="$(last_finished)"
    [[ "$latest" == "$finished" ]] || { finished="$latest"; quiet_since=$SECONDS; }
    found="$(bounded pgrep -f 'TwakeChat\.app/TwakeChat|Agents/xctest')"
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
    if ! awk -v spent="$spent" -v since="$since" -v percent="$percent" 'BEGIN { exit !(spent * 100 < since * percent) }' &&
      ! { [[ -n "$finished" ]] && ((SECONDS - quiet_since >= silence)); }; then
      tries=0
      continue
    fi
    [[ -n "$sampler" ]] && kill -0 "$sampler" 2>/dev/null && continue
    ((tries > 0)) || stall=$((stall + 1))
    written="$(grep -cx "$stall" "$scratch.written" 2>/dev/null)"
    ((tries < max_tries && written < per_stall)) || continue
    tries=$((tries + 1))
    taken=$((taken + 1))
    echo "$taken" >"$scratch.taken"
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
  print_vitals
  bounded pkill -INT -P "$PPID" -x xcodebuild
}

trap stopped TERM INT
set -m
watch &
set +m
wait $!
