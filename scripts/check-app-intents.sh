#!/bin/bash
# Fails when a built app has no App Intents metadata: without it iOS offers no shortcut, no Siri phrase and no Focus
# filter. Usage: scripts/check-app-intents.sh <path to TwakeChat.app>
set -euo pipefail

if [ $# -ne 1 ]; then
  echo "usage: scripts/check-app-intents.sh <path to the built .app>" >&2
  exit 2
fi

metadata="$1/Metadata.appintents/extract.actionsdata"
if [ ! -f "$metadata" ]; then
  echo "App Intents check: $metadata is missing." >&2
  echo "Is LM_SKIP_METADATA_EXTRACTION set on the app target?" >&2
  exit 1
fi

missing=0
for intent in OpenChatIntent SendChatMessageIntent AccountFocusFilter; do
  if ! grep -q "\"$intent\"" "$metadata"; then
    echo "App Intents check: $intent is not in $metadata." >&2
    missing=1
  fi
done
[ "$missing" -eq 0 ] || exit 1
echo "App Intents check passed."
