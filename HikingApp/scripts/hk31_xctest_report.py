"""Export only XCTest names, results and durations. Keep raw logs and credentials local."""
import argparse
import collections
import csv
import re
from pathlib import Path

from hk31_accept import GROUPS

RESULT = re.compile(
    r"Test Case '-\[HikingAppTests\.(\w+) (test\w+)\]' (passed|failed|skipped) \(([.\d]+) seconds\)"
)
SUMMARY = re.compile(r"Executed (\d+) tests?, with (?:(\d+) tests? skipped and )?(\d+) failures?")


def export(log, target):
    text = log.read_text(errors="replace")
    results = RESULT.findall(text)
    counts = collections.Counter(row[2] for row in results)
    totals = SUMMARY.findall(text)
    if not totals or not results or "TEST EXECUTE" not in text:
        raise ValueError("XCTest run is incomplete")
    summary = tuple(int(n or 0) for n in totals[-1])
    if summary != (len(results), counts["skipped"], counts["failed"]):
        raise ValueError("Results do not agree with the XCTest summary")
    if len({(row[0], row[1]) for row in results}) != len(results):
        raise ValueError("Duplicate test case. Use one run per report.")
    groups = {name: phase for phase, names in GROUPS.items() for name in names}
    groups["HikingOfflineRouteEndToEndTests"] = "S4"
    groups["HikingRoutePublicationEndToEndTests"] = "S3"
    totals_by_group = collections.defaultdict(collections.Counter)
    with target.open("w", encoding="utf-8-sig", newline="") as f:
        writer = csv.writer(f, lineterminator="\n")
        writer.writerow(["阶段", "测试类", "方法", "XCTest 结果", "耗时（秒）"])
        for suite, name, status, duration in results:
            group = groups.get(suite, "其他回归")
            totals_by_group[group][status] += 1
            writer.writerow([group, suite, name, status, duration])
    print(dict(counts))
    for group in sorted(totals_by_group):
        print(group, dict(totals_by_group[group]))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("target", type=Path)
    args = parser.parse_args()
    if args.target.suffix.lower() != ".csv" or args.target.resolve() == args.log.resolve():
        parser.error("Expected a separate .csv output path")
    export(args.log, args.target)
