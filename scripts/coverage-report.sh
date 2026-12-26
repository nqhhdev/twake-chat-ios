#!/bin/bash
# Prints per-target line coverage as a Markdown table (#351). Report only: nothing here judges a number.
# Usage: scripts/coverage-report.sh ROOT JSON...    each JSON is `xccov view --report --json` or `llvm-cov export`;
#        a file named host*.json comes from `swift test`, every other one from the simulator run.
set -euo pipefail

python3 -I - "$@" <<'PY'
import json, os, re, sys

root = os.path.realpath(sys.argv[1])
app_targets = ["TwakeChat", "TwakeChatNSE", "TwakeChatShare", "TwakeChatWidgets"]


def target_of(path):
    path = os.path.relpath(os.path.realpath(path), root)
    package = re.match(r"Packages/(?:(?!Sources/)[^/]+/){1,2}Sources/([^/]+)/", path)
    if package:
        return package.group(1)
    top = path.split("/")[0]
    return top if top in app_targets else None


expected = set(app_targets)
for directory, names, _ in os.walk(os.path.join(root, "Packages")):
    if os.path.basename(directory) == "Sources":
        expected.update(names)
        names.clear()
    else:
        names[:] = [name for name in names if not name.startswith(".")]
expected = {name for name in expected if not name.endswith("TestSupport") and name != "Features"}

measured = {"simulator": {}, "host": {}}
unreadable = []
for source in sys.argv[2:]:
    try:
        with open(source) as handle:
            report = json.load(handle)
        kind = "host" if os.path.basename(source).startswith("host") else "simulator"
        if "targets" in report:
            files = [
                (f["path"], f["coveredLines"], f["executableLines"])
                for t in report["targets"]
                for f in t.get("files", [])
            ]
        else:
            files = [
                (f["filename"], f["summary"]["lines"]["covered"], f["summary"]["lines"]["count"])
                for d in report["data"]
                for f in d["files"]
            ]
    except (OSError, ValueError, KeyError) as error:
        unreadable.append(f"Could not read `{os.path.basename(source)}`: {type(error).__name__}.")
        continue
    for path, covered, lines in files:
        name = target_of(path)
        if name not in expected:
            continue
        known = measured[kind].setdefault(name, {})
        if covered >= known.get(path, (0, 0))[0]:
            known[path] = (covered, lines)

print("## Line coverage per target (report only)\n")
print("| Target | Lines | Covered / executable | Measured by |")
print("|---|---|---|---|")
for name in sorted(expected):
    kind = "host" if name in measured["host"] else "simulator"
    files = measured[kind].get(name, {}).values()
    covered = sum(c for c, _ in files)
    lines = sum(n for _, n in files)
    if lines:
        print(f"| {name} | {100 * covered / lines:.1f}% | {covered} / {lines} | {kind} |")
    else:
        print(f"| {name} | not measured | - | - |")
for note in unreadable:
    print(f"\n{note}")
PY
