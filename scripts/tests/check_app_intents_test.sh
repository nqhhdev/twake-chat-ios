#!/bin/bash
# Tests scripts/check-app-intents.sh on made-up app folders under $TMPDIR. Exits non-zero if any case fails.
set -uo pipefail

check="$(cd "$(dirname "$0")/.." && pwd)/check-app-intents.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/check_app_intents_test.XXXXXX")"
trap 'rm -rf "$work"' EXIT
failures=0

app() {  # app <name> <intent...>: an app folder whose metadata names the intents
  local folder="$work/$1.app/Metadata.appintents"
  shift
  mkdir -p "$folder"
  local body="" intent
  for intent in "$@"; do body="$body\"$intent\":{},"; done
  printf '{"actions":{%s"end":{}}}' "$body" > "$folder/extract.actionsdata"
}

expect() {  # expect <name> <exit status> <app folder>
  "$check" "$3" > "$work/out.txt" 2>&1
  local status=$?
  if [ "$status" -eq "$2" ]; then
    echo "ok   $1"
  else
    echo "FAIL $1: exit $status, expected $2"
    sed 's/^/     | /' "$work/out.txt"
    failures=$((failures + 1))
  fi
}

app complete OpenChatIntent SendChatMessageIntent AccountFocusFilter
app partial OpenChatIntent SendChatMessageIntent
mkdir -p "$work/bare.app"

expect "all three intents pass" 0 "$work/complete.app"
expect "a missing Focus filter fails" 1 "$work/partial.app"
expect "an app without metadata fails" 1 "$work/bare.app"

[ "$failures" -eq 0 ] || exit 1
