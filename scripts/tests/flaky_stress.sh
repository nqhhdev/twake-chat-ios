#!/usr/bin/env bash
# usage: flaky_stress.sh SCRIPT RUNS PARALLEL
script="$1"
runs="$2"
par="$3"
work="$(mktemp -d "${TMPDIR:-/tmp}/flaky504.XXXXXX")"
mkdir "$work/bin"
printf '#!/bin/sh\necho 4242\n' >"$work/bin/pgrep"
printf '#!/bin/sh\n[ -z "$HANG" ] || exec sleep 9\necho "com.apple.main-thread" >"$4"\n' >"$work/bin/sample"
printf '#!/bin/sh\n[ "$2" = time= ] && { echo 0:10.00; exit; }\nexec %s "$@"\n' "$(command -v ps)" >"$work/bin/ps"
for t in vm_stat sysctl iostat pkill; do printf '#!/bin/sh\necho x\n' >"$work/bin/$t"; done
chmod +x "$work"/bin/*
export PATH="$work/bin:$PATH"

one() {
  export HANG=""
  (($1 % 2)) || export HANG=1 SAMPLE_LIMIT=1
  PS4='+${BASHPID:-}:$LINENO ' BASH_XTRACEFD=9 SAMPLE_INTERVAL=1 bash -x "$script" 60 "$work/$1" /dev/null \
    >"$work/$1.log" 2>"$work/$1.err" 9>"$work/$1.trace" &
  w=$!
  sleep "$((2 + RANDOM % 3)).$((RANDOM % 10))$((RANDOM % 10))"
  kill $w
  wait $w
  s=$?
  if [[ $s != 0 ]] || { [[ -s "$work/$1/stalls.txt" ]] && ! grep -q '^Took ' "$work/$1.log"; }; then
    {
      echo "LOST run $1 status $s; stderr:"
      head -20 "$work/$1.err"
      echo "trace:"
      tail -80 "$work/$1.trace" | cut -c1-160
      echo "log:"
      tail -6 "$work/$1.log" | cut -c1-150
    } >"$work/$1.lost"
  fi
}
for ((i = 1; i <= runs; i += par)); do
  for ((j = i; j < i + par && j <= runs; j++)); do one $j & done
  wait
done
shopt -s nullglob
lost=("$work"/*.lost)
echo "done $runs, lost ${#lost[@]}"
((${#lost[@]} == 0)) || cat "${lost[@]:0:3}"
rm -rf "$work"
