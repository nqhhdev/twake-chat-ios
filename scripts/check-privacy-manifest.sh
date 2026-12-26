#!/bin/bash
# Fails when TwakeChat, NSE, share or widget extension has no PrivacyInfo.xcprivacy, or when its own sources or a local
# package it links use a required-reason API whose category the manifest does not declare with a reason (#317).
# UserDefaults(suiteName:) is App Group access and needs reason 1C8F.1. Comments and string literals are ignored.
# Usage: scripts/check-privacy-manifest.sh [ROOT]
set -euo pipefail
if [ $# -gt 0 ]; then
  cd "$1"
else
  cd "$(dirname "$0")/.."
fi

targets="TwakeChat TwakeChatNSE TwakeChatShare TwakeChatWidgets"
project=TwakeChat.xcodeproj/project.pbxproj

apis="
UserDefaults UserDefaults|@AppStorage
FileTimestamp attributesOfItem|creationDate|modificationDate|ModificationDate|getattrlist|(^|[^A-Za-z0-9_.])[fl]?stat(at)?\\(|Darwin\\.[fl]?stat(at)?\\(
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

declared_reasons() {
  python3 -I -c '
import plistlib, sys
with open(sys.argv[1], "rb") as manifest:
    for entry in plistlib.load(manifest).get("NSPrivacyAccessedAPITypes", []):
        for reason in entry.get("NSPrivacyAccessedAPITypeReasons", []):
            print(entry["NSPrivacyAccessedAPIType"], reason)
' "$1"
}

code_uses() {
  python3 -I - "$@" <<'PY'
import os, re, sys

TOKEN = re.compile(r'//[^\n]*|/\*|(#*)("""|")|\'(?:\\.|[^\'\\\n])+\'|[()]')


def code_only(text, swift):
    out = list(text)

    def blank(start, end):
        for i in range(start, end):
            if out[i] != "\n":
                out[i] = " "

    def comment(start):
        depth, i = 0, start
        for mark in re.compile(r"/\*|\*/").finditer(text, start):
            if mark.group() == "*/":
                depth -= 1
            elif swift or depth == 0:
                depth += 1
            i = mark.end()
            if depth == 0:
                return i
        return len(text)

    def string(start, hashes, quote):
        escape = "\\" + hashes
        stop = re.compile(re.escape(quote + hashes) + "|" + re.escape(escape) + r"(?s:.)" + ("" if len(quote) == 3 else "|\n"))
        i = start
        while True:
            mark = stop.search(text, i)
            if not mark:
                blank(i, len(text))
                return len(text)
            blank(i, mark.start())
            if mark.group() == escape + "(":
                i = code(mark.end(), inside=True)
            elif mark.group().startswith(escape):
                blank(mark.start(), mark.end())
                i = mark.end()
            else:
                return mark.end()

    def code(i, inside=False):
        depth = 0
        while True:
            mark = TOKEN.search(text, i)
            if not mark:
                return len(text)
            token = mark.group()
            i = mark.end()
            if token.startswith("//"):
                blank(mark.start(), i)
            elif token == "/*":
                i = comment(mark.start())
                blank(mark.start(), i)
            elif mark.group(2):
                i = string(i, mark.group(1), mark.group(2))
            elif token.startswith("'"):
                blank(mark.start(), i)
            elif token == "(":
                depth += 1
            elif depth:
                depth -= 1
            elif inside:
                return i

    code(0)
    return "".join(out)


pattern = re.compile(sys.argv[1], re.MULTILINE)
for top in sys.argv[2:]:
    for directory, names, files in os.walk(top):
        names.sort()
        for name in sorted(files):
            extension = os.path.splitext(name)[1]
            if extension not in (".swift", ".m", ".mm", ".c", ".h"):
                continue
            path = os.path.join(directory, name)
            with open(path, encoding="utf-8", errors="replace") as source:
                text = source.read()
            lines = text.split("\n")
            code = code_only(text, extension == ".swift")
            for match in pattern.finditer(code):
                number = code.count("\n", 0, match.end()) + 1
                if "\n" in match.group():
                    number = code.count("\n", 0, match.start() + 1) + 1
                print(f"{path}:{number}:{lines[number - 1]}"[:160])
PY
}

report() {
  echo "PrivacyInfo (#317): $1:"
  head -n 3 <<< "$2" | sed 's/^/  /'
  violations=$((violations + 1))
}

violations=0
for target in $targets; do
  if ! grep -qF "/* $target */ = {" "$project"; then
    echo "PrivacyInfo (#317): no target $target in $project"
    exit 1
  fi
  manifest="$target/PrivacyInfo.xcprivacy"
  declared="$(declared_reasons "$manifest")"
  dirs=()
  while read -r dir; do
    dirs+=("$dir")
  done <<< "$(source_dirs "$target")"
  while read -r category pattern; do
    [ -n "$category" ] || continue
    name="NSPrivacyAccessedAPICategory$category"
    grep -q "^$name " <<< "$declared" && continue
    uses="$(code_uses "$pattern" "${dirs[@]}")"
    [ -n "$uses" ] || continue
    report "$target uses $name, which $manifest does not declare" "$uses"
  done <<< "$apis"
  if ! grep -qx "NSPrivacyAccessedAPICategoryUserDefaults 1C8F.1" <<< "$declared"; then
    uses="$(code_uses 'UserDefaults(\.init)?\(\s*suiteName' "${dirs[@]}")"
    if [ -n "$uses" ]; then
      report "$target uses UserDefaults(suiteName:), which needs reason 1C8F.1 in $manifest" "$uses"
    fi
  fi
done

if [ "$violations" -ne 0 ]; then
  exit 1
fi
echo "PrivacyInfo check passed: 4 manifest(s), no undeclared required-reason API."
