"""Evaluate two adjacent aggregate windows locally. Never changes deployment or deletes cache."""

import argparse
import json
import math
from pathlib import Path

MODULES = {"api", "image", "route", "prefetch"}
INCIDENTS = {"account_mix", "unauthorized", "data_loss", "corrupt_package", "bad_merge"}


def causes(window):
    keys = (
        "first_frame_ratio",
        "error_rate_delta",
        "origin_ratio",
        "missing_body_rate",
        "cellular_prefetch_bytes",
        "revocation_ratio",
    )
    for key in keys:
        if type(window[key]) not in (int, float) or not math.isfinite(window[key]):
            raise ValueError("invalid metric")
        if window[key] < 0 and key != "error_rate_delta":
            raise ValueError("negative measurement")
    if abs(window["error_rate_delta"]) > 1 or window["missing_body_rate"] > 1:
        raise ValueError("invalid rate")
    return {
        k
        for k, threshold in zip(keys, (1.2, 0.005, 1.2, 0.001, 0, 1), strict=True)
        if window[k] > threshold or (k == "error_rate_delta" and window[k] == threshold)
    }


def evaluate(report):
    module = report["module"]
    if module not in MODULES or not report["owner"].strip():
        raise ValueError("module or on-call owner missing")
    incidents = set(report["incidents"])
    if not incidents.issubset(INCIDENTS):
        raise ValueError("unknown incident")
    result = {
        "module": module,
        "owner": report["owner"],
        "dry_run": True,
        "decision": "hold",
        "reasons": [],
    }
    if incidents:
        result.update(decision="freeze_access", reasons=sorted(incidents))
        return result
    if len(report["windows"]) != 2:
        return result
    first, last = report["windows"]
    if last["start"] - first["start"] != 300:
        return result
    for window in (first, last):
        if window["seconds"] != 300 or window["sample_sufficient"] is not True:
            return result
    previous, current = causes(first), causes(last)
    if previous & current:
        result.update(decision="pause_module", reasons=sorted(previous & current))
    elif not (previous | current):
        result["decision"] = "eligible_for_manual_review"
    return result


def drill():
    good = {
        "start": 0,
        "seconds": 300,
        "sample_sufficient": True,
        "first_frame_ratio": 1,
        "error_rate_delta": 0,
        "origin_ratio": 1,
        "missing_body_rate": 0,
        "cellular_prefetch_bytes": 0,
        "revocation_ratio": 1,
    }
    report = {"module": "api", "owner": "exercise-only", "incidents": [], "windows": []}
    checks = 0
    for key, value in (
        ("first_frame_ratio", 1.25),
        ("error_rate_delta", 0.005),
        ("origin_ratio", 1.21),
        ("missing_body_rate", 0.002),
        ("cellular_prefetch_bytes", 100),
        ("revocation_ratio", 2),
    ):
        bad = {**good, key: value}
        report["windows"] = [good, dict(bad, start=300)]
        assert evaluate(report)["decision"] == "hold"
        report["windows"] = [bad, dict(bad, start=300)]
        assert evaluate(report)["reasons"] == [key]
        report["windows"] = [bad, dict(bad, start=300, sample_sufficient=False)]
        assert evaluate(report)["decision"] == "hold"
        checks += 3
    for incident in INCIDENTS:
        assert (
            evaluate(dict(report, incidents=[incident], windows=[]))["decision"]
            == "freeze_access"
        )
        checks += 1
    report["windows"] = [good, dict(good, start=300)]
    assert evaluate(report)["decision"] == "eligible_for_manual_review"
    return {"dry_run": True, "checks": checks + 1}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    verdict = evaluate(json.loads(args.report.read_text())) if args.report else drill()
    print(json.dumps(verdict, ensure_ascii=False))
