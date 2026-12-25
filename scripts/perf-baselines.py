#!/usr/bin/env python3
import json
import statistics
import sys


def main(summary_path, metrics_path, commit):
    with open(summary_path) as file:
        summary = json.load(file)
    with open(metrics_path) as file:
        tests = json.load(file)
    rows = []
    for test in sorted(tests, key=lambda test: test["testIdentifier"]):
        for run in test["testRuns"]:
            for metric in run["metrics"]:
                values = metric["measurements"]
                if not values:
                    continue
                mean = statistics.fmean(values)
                spread = 100 * statistics.pstdev(values) / mean if mean else 0
                rows.append(
                    f"| `{test['testIdentifier']}` | {metric['displayName']} | {mean:.4g} "
                    f"| {metric['unitOfMeasurement']} | {spread:.1f}% | {len(values)} |"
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
    print("| Test | Metric | Average | Unit | Relative std. dev. | Iterations |")
    print("|---|---|---|---|---|---|")
    print("\n".join(rows))


if __name__ == "__main__":
    main(*sys.argv[1:])
