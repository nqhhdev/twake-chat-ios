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
  for dir in TwakeChat TwakeChatNSE TwakeChatShare TwakeChatWidgets; do
    put "$1" "$dir/PrivacyInfo.xcprivacy" "$(manifest UserDefaults)"
    put "$1" "$dir/Main.swift" 'let value = 1'
  done
  put "$1" TwakeChat.xcodeproj/project.pbxproj \
    "$(product TwakeChat Room Shared; product TwakeChatNSE Shared; product TwakeChatShare; product TwakeChatWidgets)"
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
put unknown-product TwakeChat.xcodeproj/project.pbxproj "$(product TwakeChatNSE; product TwakeChatShare; product TwakeChatWidgets)"
fails_with unknown-product "no target TwakeChat in"

tree suite-without-1c8f
put suite-without-1c8f Packages/Shared/Sources/Shared/Shared.swift 'let d = UserDefaults(suiteName: group)'
fails_with suite-without-1c8f "TwakeChatNSE" "1C8F.1" "Shared.swift:1"

tree suite-split-lines
put suite-split-lines TwakeChatShare/Main.swift $'let d = UserDefaults.init(\n  suiteName: group)'
fails_with suite-split-lines "TwakeChatShare" "1C8F.1"

tree suite-with-1c8f
put suite-with-1c8f Packages/Shared/Sources/Shared/Shared.swift 'let d = UserDefaults(suiteName: group)'
for dir in TwakeChat TwakeChatNSE TwakeChatShare TwakeChatWidgets; do
  put suite-with-1c8f "$dir/PrivacyInfo.xcprivacy" "$(manifest UserDefaults | sed 's/X\.1/1C8F.1/')"
done
run suite-with-1c8f
expect suite-with-1c8f "exits 0" test "$status" -eq 0

for symbol in 'Darwin.stat(path, &info)' 'Darwin.lstat(path, &info)' '"\(Darwin.stat(path, &info))"'; do
  name="darwin-$cases"
  tree "$name"
  put "$name" TwakeChatShare/PrivacyInfo.xcprivacy "$(manifest)"
  put "$name" TwakeChatShare/Main.swift "let x = $symbol"
  fails_with "$name" "TwakeChatShare uses NSPrivacyAccessedAPICategoryFileTimestamp"
done

tree comments-and-strings
put comments-and-strings TwakeChatShare/PrivacyInfo.xcprivacy "$(manifest)"
put comments-and-strings TwakeChatShare/Main.swift "$(cat <<'SWIFT'
// UserDefaults(suiteName: x) and systemUptime
/* outer /* systemUptime */ still a comment: activeInputModes */
let a = "see // UserDefaults and \" systemUptime"
let b = """
  UserDefaults(suiteName: x) "activeInputModes"
  """
let c = #"systemUptime \(activeInputModes)"#
SWIFT
)"
put comments-and-strings TwakeChatShare/Shim.c $'char q = \'"\'; // systemUptime\nconst char *s = "mach_absolute_time";'
run comments-and-strings
expect comments-and-strings "exits 0" test "$status" -eq 0

tree code-after-string
put code-after-string TwakeChatShare/PrivacyInfo.xcprivacy "$(manifest)"
put code-after-string TwakeChatShare/Main.swift 'let a = "https://x"; let t = ProcessInfo.processInfo.systemUptime'
fails_with code-after-string "NSPrivacyAccessedAPICategorySystemBootTime" "Main.swift:1"

if [ "$failures" -ne 0 ]; then
  echo "check_privacy_manifest_test failed: $failures/$cases"
  exit 1
fi
echo "check_privacy_manifest_test passed: $cases cases."
