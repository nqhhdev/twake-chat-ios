#!/bin/bash
# Fails when TwakeChat, NSE or share extension has no PrivacyInfo.xcprivacy (#317).
set -euo pipefail
if [ $# -gt 0 ]; then
  cd "$1"
else
  cd "$(dirname "$0")/.."
fi
missing=0
for dir in TwakeChat TwakeChatNSE TwakeChatShare; do
  if [ ! -f "$dir/PrivacyInfo.xcprivacy" ]; then
    echo "PrivacyInfo (#317): missing $dir/PrivacyInfo.xcprivacy"
    missing=1
  fi
done
if [ "$missing" -ne 0 ]; then
  exit 1
fi
echo "PrivacyInfo check passed: 3 manifest(s)."
