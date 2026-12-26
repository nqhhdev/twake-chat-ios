#!/bin/bash
# Tests scripts/check-sdk-advisories.py (#361) on throwaway trees under $TMPDIR with a stub `gh`; no network.
set -uo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/check_sdk_advisories_test.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT

failures=0
cases=0

expect() {
  local name="$1" what="$2"; shift 2
  cases=$((cases + 1))
  if "$@"; then echo "ok   $name: $what"; else echo "FAIL $name: $what"; failures=$((failures + 1)); fi
}

mkdir -p "$work/bin"
cat > "$work/bin/gh" << 'STUB'
#!/bin/bash
case "$1 $*" in
  api*security-advisories*) [ -f "$CASE/advisories.json" ] || exit 1; printf '[%s]' "$(cat "$CASE/advisories.json")" ;;
  api*issues*) printf '[%s]' "$(cat "$CASE/issues.json")" ;;
  issue*)
    if [ -f "$CASE/fail-once" ]; then rm "$CASE/fail-once"; exit 1; fi
    echo "$2" >> "$CASE/calls"
    while [ $# -gt 0 ]; do
      [ "$1" = --body ] && printf '%s' "$2" > "$CASE/body"
      [ "$1" = --title ] && printf '%s' "$2" > "$CASE/title"
      shift
    done
    ;;
esac
STUB
chmod +x "$work/bin/gh"

tree() {  # tree <case> <components in the pin file> <release>
  CASE="$work/$1"
  mkdir -p "$CASE/Packages/MatrixData"
  printf '.package(url: "https://github.com/matrix-org/matrix-rust-components-swift", exact: "26.1.1"),\n' \
    > "$CASE/Packages/MatrixData/Package.swift"
  printf '{"pins":[{"identity":"matrix-rust-components-swift","state":{"version":"26.1.1"}}]}' \
    > "$CASE/Packages/MatrixData/Package.resolved"
  printf '{"components":"%s","sdk_commit":"%040d","sdk_release":"%s","crates":["matrix-sdk","matrix-sdk-crypto"]}' \
    "$2" 0 "$3" > "$CASE/Packages/MatrixData/matrix-rust-sdk.json"
  echo '[]' > "$CASE/issues.json"
  : > "$CASE/calls"
}

advisory() {  # advisory <range> [crate] [severity] [id suffix]
  printf '{"ghsa_id":"GHSA-aaaa-bbbb-%s","severity":"%s","published_at":"2026-01-01T10:00:00Z",' \
    "${4:-cccc}" "${3:-high}"
  printf '"summary":"$(touch pwned) @someone",'
  printf '"vulnerabilities":[{"package":{"name":"%s"},"vulnerable_version_range":"%s"}]}' "${2:-matrix-sdk}" "$1"
}

run() {
  out="$(CASE="$CASE" GITHUB_REPOSITORY=o/r PATH="$work/bin:$PATH" \
    python3 -I "$repo/scripts/check-sdk-advisories.py" "$@" "$CASE" 2>&1)"
  status=$?
}

calls() { test "$(tr '\n' ' ' < "$CASE/calls")" = "$1"; }

for spec in '<= 0.20.0' '< 0.20.1' '>= 0.12.0, <= 0.20.0' '>= 0.11, < 0.13' '0.20.0' '< 0.5'; do
  tree unaffected 26.1.1 0.20.1
  echo "[$(advisory "$spec")]" > "$CASE/advisories.json"
  run
  expect "outside '$spec'" "exits 0" test "$status" -eq 0
  expect "outside '$spec'" "writes nothing" calls ''
done

for spec in '<= 0.20.1' '< 0.21' '>= 0.12.0,  < 0.21.0' '0.20.1' '= 0.20.1' '> 0.9.0'; do
  tree affected 26.1.1 0.20.1
  echo "[$(advisory "$spec")]" > "$CASE/advisories.json"
  : > "$CASE/calls"
  run
  expect "inside '$spec'" "exits 0" test "$status" -eq 0
  expect "inside '$spec'" "opens one issue" calls 'create '
done

tree open 26.1.1 0.20.1
echo "[$(advisory '< 1.0')]" > "$CASE/advisories.json"
run
expect open "title names the advisory" grep -q "GHSA-aaaa-bbbb-cccc" "$CASE/title"
expect open "high is due in 7 days" grep -q "Fix merged by: 2026-01-08" "$CASE/body"
expect open "advisory text stays out" test -z "$(grep -E 'pwned|@someone' "$CASE/body")"

body="$(cat "$CASE/body")"
python3 -I -c 'import json,sys; print(json.dumps([{"number": 7, "body": sys.argv[1]}]))' \
  "$body
Exposure noted by hand." > "$CASE/issues.json"
: > "$CASE/calls"
run
expect again "no duplicate and no edit" calls ''

echo "[$(advisory '< 1.0' matrix-sdk critical)]" > "$CASE/advisories.json"
run
expect changed "edits the issue" calls 'edit '
expect changed "has the new severity" grep -q "Severity: critical" "$CASE/body"
expect changed "keeps the hand-written note" grep -q "Exposure noted by hand." "$CASE/body"

tree medium 26.1.1 0.20.1
echo "[$(advisory '< 1.0' matrix-sdk medium)]" > "$CASE/advisories.json"
run
expect medium "is due in 30 days" grep -q "Fix merged by: 2026-01-31" "$CASE/body"

tree dry 26.1.1 0.20.1
echo "[$(advisory '< 1.0')]" > "$CASE/advisories.json"
run --dry-run
expect dry "exits 0" test "$status" -eq 0
expect dry "reports the advisory" grep -q "1 affect the pin" <<< "$out"
expect dry "writes nothing" calls ''

undecided() {  # undecided <case> <advisories JSON> [components]
  tree "$1" "${3:-26.1.1}" 0.20.1
  printf '%s' "$2" > "$CASE/advisories.json"
  run
  expect "$1" "exits 2" test "$status" -eq 2
  expect "$1" "says so" grep -q "cannot decide" <<< "$out"
  expect "$1" "writes nothing" calls ''
}

undecided bad-range "[$(advisory '< 0.21.0-rc1')]"
undecided no-range "[$(advisory '')]"
undecided unknown-crate "[$(advisory '< 1.0' ruma)]"
undecided no-crates '[{"ghsa_id":"GHSA-aaaa-bbbb-cccc","vulnerabilities":[]}]'
for spec in '>= 0.22.0' '>= 0.21.1, < 0.22.1' '> 0.20.1' '0.22.0' '= 0.20.2'; do
  undecided later-range "[$(advisory "$spec")]"
  expect "later '$spec'" "names the reason" grep -q "starts above sdk_release" <<< "$out"
done
undecided no-advisories '[]'
undecided not-json 'oops'
undecided stale-pin-file "[$(advisory '< 1.0')]" 25.1.1

expect stale-pin-file "gives the steps" grep -q "Steps: in .*matrix-rust-sdk.json set components" <<< "$out"

tree no-severity 26.1.1 0.20.1
echo "[$(advisory '< 1.0' matrix-sdk unknown)]" > "$CASE/advisories.json"
run
expect no-severity "exits 2" test "$status" -eq 2
expect no-severity "still opens the issue" calls 'create '
expect no-severity "takes the strictest date" grep -q "Fix merged by: 2026-01-08" "$CASE/body"

tree odd-entry 26.1.1 0.20.1
echo "[7,$(advisory '< 1.0')]" > "$CASE/advisories.json"
run
expect odd-entry "exits 2" test "$status" -eq 2
expect odd-entry "still opens the readable one" calls 'create '

tree write-fails 26.1.1 0.20.1
echo "[$(advisory '< 1.0'),$(advisory '< 1.0' matrix-sdk critical dddd)]" > "$CASE/advisories.json"
: > "$CASE/fail-once"
run
expect write-fails "exits 2" test "$status" -eq 2
expect write-fails "still opens the next one" calls 'create '

tree unreachable 26.1.1 0.20.1
run
expect unreachable "exits 2" test "$status" -eq 2

tree mixed 26.1.1 0.20.1
echo "[$(advisory '< 1.0'),$(advisory 'junk')]" > "$CASE/advisories.json"
run
expect mixed "exits 2" test "$status" -eq 2
expect mixed "still opens the decidable one" calls 'create '

out="$(python3 -I -c '
import runpy, sys
script = runpy.run_path(sys.argv[1])
try:
    script["load_pin"](sys.argv[2])
except script["Undecided"] as error:
    sys.exit(str(error))' "$repo/scripts/check-sdk-advisories.py" "$repo" 2>&1)"
status=$?
[ "$status" -eq 0 ] || echo "$out"
expect repository "the pin file matches the pinned package" test "$status" -eq 0

if [ "$failures" -ne 0 ]; then
  echo "check_sdk_advisories_test failed: $failures/$cases"
  exit 1
fi
echo "check_sdk_advisories_test passed: $cases cases."
