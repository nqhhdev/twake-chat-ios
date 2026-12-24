#!/bin/bash
# Tests scripts/check-privacy-manifest.sh (#317) on throwaway trees under $TMPDIR.
set -uo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/check_privacy_manifest_test.XXXXXX")" || exit 1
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

manifest() {
  local category
  printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' '<plist version="1.0"><dict>' \
    '<key>NSPrivacyAccessedAPITypes</key><array>'
  for category in "$@"; do
    printf '%s\n' '<dict><key>NSPrivacyAccessedAPIType</key>' \
      "<string>NSPrivacyAccessedAPICategory$category</string>" \
      '<key>NSPrivacyAccessedAPITypeReasons</key><array><string>X.1</string></array></dict>'
  done
  printf '%s\n' '</array></dict></plist>'
}

product() {
  printf '\t\t%s /* %s */ = {\n\t\t\tisa = PBXNativeTarget;\n\t\t\tpackageProductDependencies = (\n' "ID$1" "$1"
  local name
  for name in "${@:2}"; do printf '\t\t\t\tA1 /* %s */,\n' "$name"; done
  printf '\t\t\t);\n\t\t};\n'
}

tree() {
  local dir
  for dir in TwakeChat TwakeChatNSE TwakeChatShare; do
    put "$1" "$dir/PrivacyInfo.xcprivacy" "$(manifest UserDefaults)"
    put "$1" "$dir/Main.swift" 'let value = 1'
  done
  put "$1" TwakeChat.xcodeproj/project.pbxproj \
    "$(product TwakeChat Room Shared; product TwakeChatNSE Shared; product TwakeChatShare)"
  put "$1" Packages/Features/Room/Package.swift '.product(name: "Deep", package: "Deep")'
  put "$1" Packages/Features/Room/Sources/Room/Room.swift 'let value = 1'
  put "$1" Packages/Shared/Package.swift 'let package = 1'
  put "$1" Packages/Shared/Sources/Shared/Shared.swift 'let defaults = UserDefaults.standard'
  put "$1" Packages/Deep/Package.swift 'let package = 1'
  put "$1" Packages/Deep/Sources/Deep/Deep.swift 'let value = 1'
}

run() {
  out="$(bash "$repo/scripts/check-privacy-manifest.sh" "$work/$1" 2>&1)"
  status=$?
}

fails_with() {
  run "$1"
  expect "$1" "exits 1" test "$status" -eq 1
  local text
  for text in "${@:2}"; do expect "$1" "says $text" grep -qF -- "$text" <<< "$out"; done
}

tree clean
run clean
expect clean "exits 0" test "$status" -eq 0
expect clean "reports pass" grep -q "PrivacyInfo check passed" <<< "$out"

tree no-manifest
rm "$work/no-manifest/TwakeChatShare/PrivacyInfo.xcprivacy"
fails_with no-manifest "missing TwakeChatShare/PrivacyInfo.xcprivacy"

tree own-source
put own-source TwakeChatShare/Main.swift 'let uptime = ProcessInfo.processInfo.systemUptime'
fails_with own-source "TwakeChatShare" "NSPrivacyAccessedAPICategorySystemBootTime" "TwakeChatShare/Main.swift"

tree linked-package
put linked-package TwakeChatNSE/PrivacyInfo.xcprivacy "$(manifest)"
fails_with linked-package "TwakeChatNSE" "NSPrivacyAccessedAPICategoryUserDefaults" "Shared.swift"
expect linked-package "keeps quiet about the app" test -z "$(grep 'TwakeChat uses' <<< "$out")"

tree transitive-package
put transitive-package Packages/Deep/Sources/Deep/Deep.swift 'let keys = UITextInputMode.activeInputModes'
fails_with transitive-package "TwakeChat uses NSPrivacyAccessedAPICategoryActiveKeyboards"

tree no-reason
put no-reason TwakeChat/PrivacyInfo.xcprivacy "$(manifest UserDefaults | sed 's|<string>X.1</string>||')"
fails_with no-reason "TwakeChat uses NSPrivacyAccessedAPICategoryUserDefaults"

for symbol in '@AppStorage("k") var k = 1' 'FileManager.default.attributesOfItem(atPath: p)' \
  'url.resourceValues(forKeys: [.contentModificationDateKey])' 'values.creationDate' 'stat(path, &info)' \
  'mach_absolute_time()' 'values.volumeAvailableCapacityForImportantUsage' 'attributes[.systemFreeSize]' \
  'statvfs(path, &info)'; do
  name="symbol-$cases"
  tree "$name"
  put "$name" TwakeChatShare/PrivacyInfo.xcprivacy "$(manifest)"
  put "$name" TwakeChatShare/Main.swift "let x = $symbol"
  fails_with "$name" "TwakeChatShare uses"
done

tree look-alikes
put look-alikes TwakeChatShare/Main.swift 'let fileStat = repository.stat(of: room); let size = values.fileSize'
run look-alikes
expect look-alikes "exits 0" test "$status" -eq 0

tree unknown-product
put unknown-product TwakeChat.xcodeproj/project.pbxproj "$(product TwakeChatNSE; product TwakeChatShare)"
fails_with unknown-product "no target TwakeChat in"

if [ "$failures" -ne 0 ]; then
  echo "check_privacy_manifest_test failed: $failures/$cases"
  exit 1
fi
echo "check_privacy_manifest_test passed: $cases cases."
