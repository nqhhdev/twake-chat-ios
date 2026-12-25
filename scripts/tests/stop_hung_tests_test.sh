#!/usr/bin/env bash
# Runs scripts/stop-hung-tests.sh with stub pgrep, sample and pkill on the PATH.
set -euo pipefail
script="$(cd "$(dirname "$0")/.." && pwd)/stop-hung-tests.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
printf '#!/bin/sh\necho 4242\n' >"$work/bin/pgrep"
cat >"$work/bin/sample" <<'STUB'
#!/bin/sh
cat >"$4" <<'SAMPLE'
Call graph:
    9 Thread_1   DispatchQueue_1: com.apple.main-thread  (serial)
    + 9 start  (in dyld)
    +   8 waitsOnAnotherProcess  (in App)
    +   ! 8 mach_msg2_trap  (in libsystem_kernel.dylib)
    +   1 otherBranch  (in App)
    9 Thread_2
    + 9 workerFrame  (in App)
SAMPLE
STUB
printf '#!/bin/sh\necho "$@" >>"%s/killed"\n' "$work" >"$work/bin/pkill"
cat >"$work/bin/ps" <<STUB
#!/bin/sh
[ ! -e "$work/hang" ] || exec sleep 481
[ "\$2" = time= ] || exec $(command -v ps) "\$@"
[ -e "$work/busy-host" ] && echo >>"$work/ticks"
printf '0:%02d.00\n' "\$((\$(cat "$work/base" 2>/dev/null || echo 10) + \$(cat "$work/ticks" 2>/dev/null | wc -l)))"
STUB
cat >"$work/bin/vm_stat" <<STUB
#!/bin/sh
[ ! -e "$work/slow-vm_stat" ] || { rm "$work/slow-vm_stat"; exec sleep 4; }
echo >>"$work/reads"
n=\$(wc -l <"$work/reads")
echo "Mach Virtual Memory Statistics: (page size of 16384 bytes)"
echo "Pages free: 640."
echo "Pages occupied by compressor: 128."
echo "Pageins: \$((n * 64))."
STUB
printf '#!/bin/sh\necho "hw.memsize: 7516192768"\necho "hw.ncpu: 3"\n' >"$work/bin/sysctl"
cat >"$work/bin/iostat" <<STUB
#!/bin/sh
[ ! -e "$work/slow-iostat" ] || exec sleep 4
[ "\$2" != 0 ] || { printf ' us sy id 1m 5m 15m\n 7 3 90 1.00 1.00 1.00\n 10 9 81 1.00 1.00 1.00\n'; exit; }
printf ' KB/t xfrs MB\n 16.00 500 8.00\n'
STUB
chmod +x "$work"/bin/*
export PATH="$work/bin:$PATH"
echo started >"$work/output"

fail() {
  echo "FAIL: $1"
  exit 1
}

# run_for SECONDS NAME: runs the watchdog with a 60 s limit, then stops it as the CI step does.
run_for() {
  "$script" 60 "$work/$2" "$work/output" >"$work/$2.log" 2>/dev/null &
  watchdog=$!
  sleep "$1"
  kill "$watchdog"
  wait "$watchdog" || fail "$2: a stopped watchdog exits 0"
}

run_for 1 early
[[ ! -e "$work/early" && ! -e "$work/killed" ]] || fail "a stopped watchdog does nothing"

"$script" 1 "$work/late" "$work/output" >"$work/late.log"
grep -q '^::error::' "$work/late.log" || fail "a hang is reported"
[[ -f "$work/late/sample-4242.txt" ]] || fail "the test process is sampled"
grep -q -- "-INT -P $$ -x xcodebuild" "$work/killed" || fail "only the caller's xcodebuild is interrupted"
rm "$work/killed"

SAMPLE_LIMIT=487 "$script" 1 "$work/tidy" "$work/output" >"$work/tidy.log"
sleep 1
! ps -A -o args= | grep -qx 'sleep 487' || fail "the kill timer's sleep ends with its sample"
rm "$work/killed"

touch "$work/busy-host"
SAMPLE_INTERVAL=1 STALL_CPU_PERCENT=50 run_for 5 busy
compgen -G "$work/busy/host-*" >/dev/null && fail "no sample while the test host works"
grep -q 'load average' "$work/busy/load.txt" || fail "the load is recorded while the tests run"
(($(wc -l <"$work/busy/load.txt") > 6)) || fail "the busiest processes are recorded"
grep -qx 'RAM 7168MB, 3 cores' "$work/busy/vitals.txt" || fail "the hardware is recorded once"
grep -q 'free 10MB, compressor 2MB.*pagein ?.*disk ? in ? transfers; resident: all ' <(sed -n 2p "$work/busy/vitals.txt") ||
  fail "the first line has nothing to count from"
grep -q 'pagein 1MB.*disk 0MB in 0 transfers' <(sed -n 3p "$work/busy/vitals.txt") || fail "later lines count what was added"
grep -q 'CPU user 10% system 9% idle 81%,' "$work/busy/vitals.txt" || fail "the CPU split of the last second is recorded"
grep -q 'swapin ?' "$work/busy/vitals.txt" || fail "a missing figure is marked"
grep -q 'disk 0MB' "$work/busy.log" || fail "a green run prints the record to the job log"

touch "$work/slow-iostat"
SAMPLE_INTERVAL=1 COMMAND_LIMIT=1 run_for 4 slow-disk
rm "$work/slow-iostat"
grep -q 'CPU ?, .*free 10MB, compressor 2MB.*disk ? in ? transfers' "$work/slow-disk/vitals.txt" ||
  fail "a hung iostat keeps what arrived before it"
grep -qx 'RAM 7168MB, 3 cores' "$work/slow-disk/vitals.txt" || fail "a hung iostat keeps the hardware"

touch "$work/slow-vm_stat"
SAMPLE_INTERVAL=1 COMMAND_LIMIT=1 run_for 6 slow-first
grep -q 'free ?, compressor ?, .*pagein ?' <(head -n 1 "$work/slow-first/vitals.txt") || fail "missing figures are marked"
grep -q 'RAM 0MB' "$work/slow-first/vitals.txt" && fail "no hardware line before the RAM is known"
grep -qx 'RAM 7168MB, 3 cores' <(sed -n 2p "$work/slow-first/vitals.txt") || fail "the hardware follows once known"
grep -q 'pagein ?' <(sed -n 3p "$work/slow-first/vitals.txt") || fail "nothing is added without an earlier reading"

(
  scratch="$work/scratch"
  command_limit=2
  eval "$(sed -n '/^bounded() {/,/^}/p' "$script")"
  bounded sh -c '(sleep 3; echo leftover-leftover) & exec sleep 4'
  [[ "$(bounded sh -c 'sleep 1.5; echo clean')" == clean ]]
) || fail "what a killed command leaves running does not reach the next output"
rm "$work/busy-host"

printf 'Test first() passed after 1 seconds.\n' >"$work/output"
(for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do
  echo log >>"$work/output"
  sleep 0.5
done) &
writer=$!
SAMPLE_INTERVAL=1 STALL_SAMPLES=3 SAMPLE_KEEP=2 run_for 7 stall
wait "$writer"
[[ ! -e "$work/stall/host-1-4242.txt" ]] || fail "old host samples are dropped"
kept=("$work"/stall/host-*.txt)
[[ -f "${kept[0]}" && ${#kept[@]} -le 3 ]] || fail "an idle host is sampled although the output grows"
(($(wc -l <"$work/stall/stalls.txt") == 3)) || fail "one stall gets a limited number of samples"
grep -q 'last finished: Test first() passed' "$work/stall/stalls.txt" || fail "the last finished test is noted"
grep -q 'show its main thread' "$work/stall.log" || fail "the sampler says what it took"
(($(grep -c '^Main thread of the test host, stall 1' "$work/stall.log") == 1)) || fail "one stack per stall is printed"
grep -q 'mach_msg2_trap' "$work/stall.log" || fail "the stack reaches the blocking call"
grep -qE 'otherBranch|workerFrame' "$work/stall.log" && fail "only the main thread's heaviest path is printed"
[[ ! -e "$work/killed" ]] || fail "sampling does not interrupt xcodebuild"

rm -f "$work/ticks"
echo 0 >"$work/base"
SAMPLE_INTERVAL=1 run_for 5 launching
[[ ! -e "$work/launching/stalls.txt" ]] || fail "a host that has not started its tests is not sampled"
compgen -G "$work/launching/host-*" >/dev/null && fail "a launching host leaves no sample"
rm "$work/base"

cp "$work/bin/sample" "$work/sample.ok"
printf '#!/bin/sh\necho "$4" >>"%s/tried"\n' "$work" >"$work/bin/sample"
SAMPLE_INTERVAL=1 STALL_SAMPLES=2 STALL_TRIES=4 run_for 9 empty
(($(wc -l <"$work/tried") == 4)) || fail "a sample that writes nothing is tried again, a fixed number of times"

printf '#!/bin/sh\necho "$4" >>"%s/half"\n[ "$(wc -l <"%s/half")" -le 2 ] || exec "%s/sample.ok" "$@"\n' \
  "$work" "$work" "$work" >"$work/bin/sample"
SAMPLE_INTERVAL=1 STALL_SAMPLES=2 STALL_TRIES=6 run_for 9 retried
(($(wc -l <"$work/half") == 4)) || fail "only written samples use up the stall"

cp "$work/bin/pgrep" "$work/pgrep.ok"
printf '#!/bin/sh\nexec sleep 481\n' >"$work/bin/pgrep"
touch "$work/hang"
rm -f "$work/killed"
started=$SECONDS
SAMPLE_INTERVAL=1 COMMAND_LIMIT=1 run_for 3 hung
((SECONDS - started < 20)) || fail "a hung command does not keep the watchdog from stopping"
SAMPLE_INTERVAL=1 COMMAND_LIMIT=1 "$script" 3 "$work/hung-limit" "$work/output" >"$work/hung-limit.log" 2>/dev/null
((SECONDS - started < 60)) || fail "a hung command does not delay the stop for long"
grep -q -- "-INT" "$work/killed" || fail "the interrupt comes although pgrep and ps hang"
rm "$work/hang" "$work/killed"
cp "$work/pgrep.ok" "$work/bin/pgrep"

printf '#!/bin/sh\necho "$4" >>"%s/started"\nexec sleep 483\n' "$work" >"$work/bin/sample"
SAMPLE_INTERVAL=1 SAMPLE_LIMIT=100 run_for 5 single
(($(wc -l <"$work/started") == 1)) || fail "one sample runs at a time"
sleep 1
! ps -A -o args= | grep -qx 'sleep 483' || fail "a stopped watchdog leaves no sample running"

SAMPLE_INTERVAL=1 SAMPLE_LIMIT=2 run_for 7 slow
grep -q 'wrote nothing' "$work/slow/host-1-4242.txt" || fail "a killed sample leaves a note"
grep -q 'wrote nothing' "$work/slow.log" || fail "the sampler counts the samples that wrote nothing"

printf '#!/bin/sh\nexec sleep 60\n' >"$work/bin/sample"
started=$SECONDS
SAMPLE_LIMIT=1 "$script" 1 "$work/stuck" "$work/output" >"$work/stuck.log" 2>/dev/null
((SECONDS - started < 30)) || fail "a stuck sample is stopped"
grep -q -- "-INT" "$work/killed" || fail "the interrupt comes after a stuck sample"

cat >"$work/bin/uptime" <<STUB
#!/bin/sh
echo >>"$work/uptimes"
[ "\$(wc -l <"$work/uptimes")" -ne 2 ] || { touch "$work/recording"; sleep 2; }
echo "load average: 1.00"
STUB
chmod +x "$work/bin/uptime"
printf '%s\n' 'Test run started.' 'Test first() passed after 1 seconds.' 'Test case passing 1 argument to one(_:) started.' \
  'Test run with 1 test in 1 suite passed after 1 seconds.' >"$work/output"
SAMPLE_INTERVAL=1 "$script" 60 "$work/redirected" "$work/output" >"$work/redirected.log" 2>/dev/null &
watchdog=$!
for _ in $(seq 200); do
  [[ -e "$work/recording" ]] && break
  sleep 0.1
done
[[ -e "$work/recording" ]] || fail "the watchdog records a second time"
kill "$watchdog"
wait "$watchdog" || fail "redirected: a stopped watchdog exits 0"
grep -q 'Memory, swap and disk' "$work/redirected.log" ||
  fail "a stop while the load is written still reports to the job log"
grep -q '(all 0: no limit): 1 $' "$work/redirected.log" || fail "what waited for the limit is printed"
rm "$work/bin/uptime"
echo "OK"
