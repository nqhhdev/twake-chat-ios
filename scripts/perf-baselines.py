#!/usr/bin/env python3
import json
import statistics
import subprocess
import sys

BUDGETS = {
    "testColdLaunchTime": "under 2 s (simulator, Debug)",
    "ScrollHitches": "hitches under 5 ms/s (device; the simulator reports duration only)",
    "MentionSuggestionsPerformanceTests": "under 0.2 s (2 ms a keystroke, #365)",
}


def require_clean_tree():
    changes = subprocess.run(
        ["git", "status", "--porcelain", "--", ".", ":(exclude)docs/performance-baselines.md"],
        check=True, capture_output=True, text=True,
    ).stdout.strip()
    if changes:
        sys.exit("error: commit or remove the changes in the tree before recording baselines")


def budget(identifier, unit):
    if unit != "s":
        return ""
    return next((text for name, text in BUDGETS.items() if name in identifier), "")


def main(record, summary_path, metrics_path, commit):
    with open(summary_path) as file:
        summary = json.load(file)
    with open(metrics_path) as file:
        tests = json.load(file)
    if record:
        require_clean_tree()
        if summary.get("skippedTests"):
            sys.exit(f"error: {summary['skippedTests']} test(s) were skipped and have no measurements")
    rows = []
    for test in sorted(tests, key=lambda test: test["testIdentifier"]):
        metrics = [metric for run in test["testRuns"] for metric in run["metrics"]]
        if not metrics or not all(metric["measurements"] for metric in metrics):
            sys.exit(f"error: {test['testIdentifier']} has no measurements")
        for metric in metrics:
            values = metric["measurements"]
            mean = statistics.fmean(values)
            spread = 100 * statistics.pstdev(values) / mean if mean else 0
            unit = metric["unitOfMeasurement"]
            rows.append(
                f"| `{test['testIdentifier']}` | {metric['displayName']} | {mean:.4g} "
                f"| {unit} | {budget(test['testIdentifier'], unit)} | {spread:.1f}% | {len(values)} |"
            )
    if not rows:
        sys.exit("error: the result bundle has no measurements")
    devices = [
        f"{device.get('modelName') or device.get('deviceName')}, iOS {device.get('osVersion', 'unknown')}"
        for device in (entry["device"] for entry in summary["devicesAndConfigurations"])
    ]
    print("# Performance baselines")
    print()
    print("Written by `scripts/test.sh perf record`; do not edit. See [performance.md](performance.md).")
    print()
    print(f"Simulator: {'; '.join(devices)}. Debug build. Commit `{commit}`.")
    print()
    print("Compare these numbers only with runs on the same Mac, simulator and iOS version.")
    print()
    print("Budgets: [Test](../.okf/workflows/test.md), from #96, and #365.")
    print()
    print("| Test | Metric | Average | Unit | Budget | Relative std. dev. | Iterations |")
    print("|---|---|---|---|---|---|---|")
    print("\n".join(rows))


if __name__ == "__main__":
    arguments = sys.argv[1:]
    if arguments == ["--check-tree"]:
        require_clean_tree()
    else:
        record = arguments[:1] == ["--record"]
        main(record, *arguments[1 if record else 0:])
