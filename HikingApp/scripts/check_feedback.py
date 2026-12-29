#!/usr/bin/env python3
"""Report feedback and presentation sites per Swift file. Run from any directory."""
import argparse
import collections
import csv
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1] / "HikingAppClient"
RULES = {
    "统一反馈": r"\b(?:feedback|appFeedback|notificationClient)\s*\.\s*(?:publish|success|error|warning|info)\s*\(",
    "地图提示转发": r"\.chatNotice\s*\(",
    "原生警告框": r"\.alert\s*\(|\bUIAlertController\s*\(",
    "确认菜单": r"\.confirmationDialog\s*\(",
    "弹层": r"\.(?:sheet|fullScreenCover|popover)\s*\(",
    "UIKit宿主": r"\bUIHostingController(?:<[^>]*>)?\s*\(",
    "就地状态候选": r"\b(?:ContentUnavailableView|ProgressView|NoticeStatus|OTPVerificationCard|errorMessage|inlineError|failureMessage)\b",
    "叠层候选": r"\.overlay\s*(?:\(|\{)",
    "提示关键词": r"(?i)\b\w*(?:toast|banner)\w*\b",
}
OBSOLETE = re.compile(r"\b(?:NoticeOverlay|notificationFullScreenCover|NotificationToastView|NotificationBannerView|showToast)\b|\b(?:appFeedback|feedback)\.offline\s*\(")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--csv", type=pathlib.Path, help="Write a review inventory including line numbers")
    args = parser.parse_args()
    entries = []
    summary = collections.defaultdict(collections.Counter)
    findings = []
    for path in sorted(ROOT.rglob("*.swift")):
        relative = path.relative_to(ROOT)
        area = relative.parts[1] if relative.parts[0] == "Features" else relative.parts[0]
        lines = path.read_text(encoding="utf-8").splitlines()
        hits = {key: [] for key in RULES}
        for number, line in enumerate(lines, 1):
            if line.lstrip().startswith("//"):
                continue
            if OBSOLETE.search(line):
                findings.append(f"{relative}:{number} obsolete feedback path")
            for key, pattern in RULES.items():
                hits[key].extend([str(number)] * len(re.findall(pattern, line)))
        entries.append([area, str(relative)] + [" ".join(value) for value in hits.values()])
        summary[area]["Swift"] += 1
        summary[area].update({key: len(value) for key, value in hits.items()})
    if args.csv:
        with args.csv.open("w", newline="", encoding="utf-8-sig") as output:
            writer = csv.writer(output, lineterminator="\n")
            writer.writerow(["模块", "相对路径", *RULES])
            writer.writerows(entries)
    print("模块", "Swift", *RULES, sep=" | ")
    for area, counts in sorted(summary.items()):
        print(area, counts["Swift"], *(counts[k] for k in RULES), sep=" | ")
    print(f"Scanned {len(entries)} Swift files. {len(findings)} obsolete feedback sites.")
    for finding in findings:
        print(finding, file=sys.stderr)
    return int(bool(findings))


if __name__ == "__main__":
    sys.exit(main())
