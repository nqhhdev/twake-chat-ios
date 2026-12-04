#!/bin/bash
# Tests scripts/check-usage-descriptions.sh (#326) on throwaway trees.
set -uo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/check_usage_test.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT

failures=0
cases=0

expect() {
  local name="$1" what="$2"; shift 2
  cases=$((cases + 1))
  if "$@"; then echo "ok   $name: $what"; else echo "FAIL $name: $what"; failures=$((failures + 1)); fi
}

mkdir -p "$work/pass/App" "$work/fail/App"
cat > "$work/pass/App/Info.plist" <<'EOF'
<key>NSCameraUsageDescription</key>
<string>Camera</string>
EOF
cat > "$work/pass/App/InfoPlist.xcstrings" <<'EOF'
{"sourceLanguage":"en","strings":{"NSCameraUsageDescription":{"localizations":{"fr":{"stringUnit":{"state":"translated","value":"Appareil"}},"vi":{"stringUnit":{"state":"translated","value":"Camera"}}}}}}
EOF
cat > "$work/fail/App/Info.plist" <<'EOF'
<key>NSMicrophoneUsageDescription</key>
<string>Mic</string>
EOF
cat > "$work/fail/App/InfoPlist.xcstrings" <<'EOF'
{"sourceLanguage":"en","strings":{"NSMicrophoneUsageDescription":{"localizations":{"fr":{"stringUnit":{"state":"translated","value":"Micro"}}}}}}
EOF

pass_out="$(bash "$repo/scripts/check-usage-descriptions.sh" "$work/pass" 2>&1)"
pass_status=$?
expect pass "exits 0" test "$pass_status" -eq 0

fail_out="$(bash "$repo/scripts/check-usage-descriptions.sh" "$work/fail" 2>&1)"
fail_status=$?
expect fail "exits 1" test "$fail_status" -eq 1
expect fail "names Vietnamese" grep -q "missing vi" <<< "$fail_out"

echo "$((cases - failures))/$cases checks passed."
[ "$failures" -eq 0 ]
