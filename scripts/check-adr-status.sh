#!/bin/bash
# Fails when docs/adr/index.md disagrees with each ADR's **Status:** line (#301).
set -euo pipefail
if [ $# -gt 0 ]; then
  cd "$1"
else
  cd "$(dirname "$0")/.."
fi

index="docs/adr/index.md"
if [ ! -f "$index" ]; then
  echo "ADR status (#301): missing $index"
  exit 1
fi

violations=0
for file in docs/adr/*.md; do
  base="$(basename "$file")"
  case "$base" in
    index.md | _template-adr.md) continue ;;
  esac
  line="$(grep -F "]($base)" "$index" || true)"
  if [ -z "$line" ]; then
    echo "ADR status (#301): $file is not listed in $index"
    violations=$((violations + 1))
    continue
  fi
  status="$(grep -m1 '^\*\*Status:\*\*' "$file" || true)"
  if [ -z "$status" ]; then
    echo "ADR status (#301): $file has no **Status:** line"
    violations=$((violations + 1))
    continue
  fi
  if printf '%s\n' "$line" | grep -q ' - Proposed:'; then
    expected=Proposed
  elif printf '%s\n' "$line" | grep -q 'Superseded by'; then
    expected=Superseded
  else
    expected=Accepted
  fi
  case "$expected" in
    Proposed)
      ok="$(printf '%s\n' "$status" | grep -q 'Proposed' && echo yes || true)"
      ;;
    Superseded)
      ok="$(printf '%s\n' "$status" | grep -q 'Superseded' && echo yes || true)"
      ;;
    Accepted)
      ok="$(
        printf '%s\n' "$status" | grep -qE 'Accepted|Proposal approved|Decided' && echo yes || true
      )"
      ;;
  esac
  if [ "${ok:-}" != yes ]; then
    echo "ADR status (#301): $file index is $expected but status is: $status"
    violations=$((violations + 1))
  fi
done

if [ "$violations" -ne 0 ]; then
  echo "ADR status check failed: $violations mismatch(es)."
  exit 1
fi
echo "ADR status check passed."
