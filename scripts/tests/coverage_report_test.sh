#!/bin/bash
# Tests scripts/coverage-report.sh (#351) on a throwaway tree and hand-written xccov and llvm-cov JSON.
set -uo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/coverage_report_test.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT

failures=0
cases=0

expect() {
  local name="$1" what="$2"; shift 2
  cases=$((cases + 1))
  if "$@"; then echo "ok   $name: $what"; else echo "FAIL $name: $what"; failures=$((failures + 1)); fi
}

root="$work/root"
for dir in TwakeChat TwakeChatNSE TwakeChatShare TwakeChatWidgets Packages/Domain/Sources/Domain Packages/MatrixData/Sources/MatrixData \
  Packages/Features/Room/Sources/Room Packages/Features/Room/Sources/RoomTestSupport Packages/Features/Sources/Features; do
  mkdir -p "$root/$dir"
done

file() { printf '{"path":"%s/%s","coveredLines":%s,"executableLines":%s}' "$root" "$1" "$2" "$3"; }

cat > "$work/xccov.json" <<JSON
{"targets":[
 {"name":"TwakeChat.app","files":[$(file TwakeChat/A.swift 1 4),$(file Packages/MatrixData/Sources/MatrixData/P.swift 2 10)]},
 {"name":"TwakeChatTests.xctest","files":[$(file Tests/TwakeChatTests/T.swift 9 9),
  $(file Packages/MatrixData/Sources/MatrixData/P.swift 5 10),$(file Packages/Features/Room/Sources/RoomTestSupport/F.swift 3 3),
  $(file build/SourcePackages/checkouts/x/Sources/Other/O.swift 1 1),$(file Packages/Domain/Sources/Domain/D.swift 1 10)]}
]}
JSON

cat > "$work/host.json" <<JSON
{"data":[{"files":[
 {"filename":"$root/Packages/Domain/Sources/Domain/D.swift","summary":{"lines":{"count":10,"covered":9}}},
 {"filename":"$root/Packages/Domain/Tests/DomainTests/T.swift","summary":{"lines":{"count":5,"covered":5}}}
]}]}
JSON

cat > "$work/frameworks.json" <<JSON
{"data":[{"files":[
 {"filename":"$root/Packages/Features/Room/Sources/Room/R.swift","summary":{"lines":{"count":8,"covered":2}}}
]}]}
JSON

report() { out="$(bash "$repo/scripts/coverage-report.sh" "$root" "$@" 2>&1)"; status=$?; }
row() { grep -qF -- "| $1 |" <<< "$out"; }

cp "$work/host.json" "$work/host-Domain.json"
report "$work/xccov.json" "$work/host-Domain.json"
expect full "exits 0" test "$status" -eq 0
expect full "app row" row "TwakeChat | 25.0% | 1 / 4 | simulator"
expect full "counts a file linked into two binaries once" row "MatrixData | 50.0% | 5 / 10 | simulator"
expect full "prefers the host tests of a package" row "Domain | 90.0% | 9 / 10 | host"
expect full "says a target was not measured" row "TwakeChatNSE | not measured | - | -"
expect full "says so for a package without data" row "Room | not measured | - | -"
expect full "leaves out test support, tests, checkouts and the index package" \
  test -z "$(grep -E 'TestSupport|Tests|Other|Features' <<< "$out")"

report "$work/xccov.json" "$work/frameworks.json" "$work/host-Domain.json"
expect llvm-from-simulator "labels an llvm export by its file name" row "Room | 25.0% | 2 / 8 | simulator"
expect llvm-from-simulator "labels the host export as host" row "Domain | 90.0% | 9 / 10 | host"

report "$work/absent.json" "$work/host-Domain.json"
expect missing-input "exits 0" test "$status" -eq 0
expect missing-input "names the file it could not read" grep -qF "absent.json" <<< "$out"
expect missing-input "still reports the host data" row "Domain | 90.0% | 9 / 10 | host"

if [ "$failures" -ne 0 ]; then
  echo "coverage_report_test failed: $failures/$cases"
  exit 1
fi
echo "coverage_report_test passed: $cases cases."
