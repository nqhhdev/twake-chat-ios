#!/bin/bash
# Tests scripts/check-adr-status.sh (#301) on throwaway trees under $TMPDIR.
set -uo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/check_adr_status_test.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT

failures=0
cases=0

expect() {
  local name="$1" what="$2"; shift 2
  cases=$((cases + 1))
  if "$@"; then echo "ok   $name: $what"; else echo "FAIL $name: $what"; failures=$((failures + 1)); fi
}

put() {
  mkdir -p "$work/$1/$(dirname "$2")"
  printf '%s\n' "$3" > "$work/$1/$2"
}

index_body() {
  printf '%s\n' '# Concepts
* [ADR 0001: Record](0001-record.md) - Decisions.
* [ADR 0002: Proposed thing](0002-proposed.md) - Proposed: waits.
* [ADR 0003: Old](0003-old.md) - Superseded by ADR 0004.
'
}

put clean/docs/adr index.md "$(index_body)"
put clean/docs/adr 0001-record.md $'# ADR\n\n**Status:** Decided under the project owner'\''s delegation.\n'
put clean/docs/adr 0002-proposed.md $'# ADR\n\n**Status:** Proposed.\n'
put clean/docs/adr 0003-old.md $'# ADR\n\n**Status:** Superseded by ADR 0004.\n'
put clean/docs/adr _template-adr.md $'# Template\n'

out="$(bash "$repo/scripts/check-adr-status.sh" "$work/clean" 2>&1)"
status=$?
expect clean "exits 0" test "$status" -eq 0
expect clean "reports pass" grep -q "ADR status check passed" <<< "$out"

put mismatch/docs/adr index.md "$(index_body)"
put mismatch/docs/adr 0001-record.md $'# ADR\n\n**Status:** Proposed.\n'
put mismatch/docs/adr 0002-proposed.md $'# ADR\n\n**Status:** Proposed.\n'
put mismatch/docs/adr 0003-old.md $'# ADR\n\n**Status:** Superseded by ADR 0004.\n'

out="$(bash "$repo/scripts/check-adr-status.sh" "$work/mismatch" 2>&1)"
status=$?
expect mismatch "exits 1" test "$status" -eq 1
expect mismatch "names 0001" grep -q "0001-record.md" <<< "$out"

if [ "$failures" -ne 0 ]; then
  echo "check_adr_status_test failed: $failures/$cases"
  exit 1
fi
echo "check_adr_status_test passed: $cases cases."
