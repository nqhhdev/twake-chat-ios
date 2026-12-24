#!/bin/bash
# Fails when TwakeChat, NSE or share extension has no PrivacyInfo.xcprivacy, or when its own sources or a local
# package it links use a required-reason API whose category the manifest does not declare with a reason (#317).
# Usage: scripts/check-privacy-manifest.sh [ROOT]
set -euo pipefail
if [ $# -gt 0 ]; then
  cd "$1"
else
  cd "$(dirname "$0")/.."
fi

targets="TwakeChat TwakeChatNSE TwakeChatShare"
project=TwakeChat.xcodeproj/project.pbxproj

apis="
UserDefaults UserDefaults|@AppStorage
FileTimestamp attributesOfItem|creationDate|modificationDate|ModificationDate|getattrlist|(^|[^A-Za-z0-9_.])[fl]?stat(at)?\\(
SystemBootTime systemUptime|mach_absolute_time
DiskSpace volume[A-Za-z]*Capacity|systemFreeSize|systemSize|attributesOfFileSystem|(^|[^A-Za-z0-9_])f?stat(v)?fs[^A-Za-z0-9_]|getattrlist
ActiveKeyboards activeInputModes
"

missing=0
for target in $targets; do
  if [ ! -f "$target/PrivacyInfo.xcprivacy" ]; then
    echo "PrivacyInfo (#317): missing $target/PrivacyInfo.xcprivacy"
    missing=1
  fi
done
if [ "$missing" -ne 0 ]; then
  exit 1
fi

linked_products() {
  awk -v target="$1" '
    index($0, "/* " target " */ = {") { block = 1 }
    block && /isa = PBXNativeTarget;/ { native = 1 }
    native && /packageProductDependencies = \(/ { list = 1; next }
    list && /\);/ { exit }
    list { name = $0; sub(/^.*\/\* /, "", name); sub(/ \*\/.*$/, "", name); print name }
    block && !list && /^[[:space:]]*};/ { block = 0; native = 0 }
  ' "$project"
}

package_dir() {
  local dir
  for dir in "Packages/$1" "Packages/Features/$1"; do
    if [ -f "$dir/Package.swift" ]; then
      echo "$dir"
      return
    fi
  done
}

source_dirs() {
  local queue seen=" " name dir
  queue="$(linked_products "$1")"
  echo "$1"
  while [ -n "$queue" ]; do
    name="$(head -n 1 <<< "$queue")"
    queue="$(tail -n +2 <<< "$queue")"
    case "$seen" in *" $name "*) continue ;; esac
    seen="$seen$name "
    dir="$(package_dir "$name")"
    [ -n "$dir" ] || continue
    echo "$dir/Sources/$name"
    queue="$queue
$(sed -nE 's/.*\.product\(name: "([^"]+)".*/\1/p' "$dir/Package.swift")"
    queue="$(sed '/^$/d' <<< "$queue")"
  done
}

declared_categories() {
  python3 -I -c '
import plistlib, sys
with open(sys.argv[1], "rb") as manifest:
    for entry in plistlib.load(manifest).get("NSPrivacyAccessedAPITypes", []):
        if entry.get("NSPrivacyAccessedAPITypeReasons"):
            print(entry["NSPrivacyAccessedAPIType"])
' "$1"
}

violations=0
for target in $targets; do
  if ! grep -qF "/* $target */ = {" "$project"; then
    echo "PrivacyInfo (#317): no target $target in $project"
    exit 1
  fi
  declared="$(declared_categories "$target/PrivacyInfo.xcprivacy")"
  dirs="$(source_dirs "$target")"
  while read -r category pattern; do
    [ -n "$category" ] || continue
    name="NSPrivacyAccessedAPICategory$category"
    grep -qx "$name" <<< "$declared" && continue
    uses="$(tr '\n' '\0' <<< "$dirs" | xargs -0 grep -rnE --include='*.swift' --include='*.m' --include='*.mm' \
      --include='*.c' --include='*.h' -- "$pattern" 2> /dev/null || true)"
    [ -n "$uses" ] || continue
    echo "PrivacyInfo (#317): $target uses $name, which $target/PrivacyInfo.xcprivacy does not declare:"
    head -n 3 <<< "$uses" | cut -c1-160 | sed 's/^/  /'
    violations=$((violations + 1))
  done <<< "$apis"
done

if [ "$violations" -ne 0 ]; then
  exit 1
fi
echo "PrivacyInfo check passed: 3 manifest(s), no undeclared required-reason API."
