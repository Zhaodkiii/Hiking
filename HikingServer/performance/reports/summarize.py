"""Generate a concise review of k6 summary-export and Linux samples."""

import json
from pathlib import Path

root = Path(__file__).resolve().parent
print(
    "# k6 实测汇总\n\n各档按实际发送请求统计。单位为毫秒。阈值失败或停测的样本不能认定为安全容量。\n"
)
print("|批次|请求|业务失败|RPS|P50|P95|P99|503|结果|")
print("|---|---:|---:|---:|---:|---:|---:|---:|---|")
for path in sorted(root.rglob("*.json")):
    metrics = json.loads(path.read_text()).get("metrics")
    if not metrics:
        continue
    req = metrics["http_reqs"]
    t = metrics["http_req_duration"]
    stop = path.with_suffix(".stop")
    bad = [
        key for key, val in metrics.items() if any(val.get("thresholds", {}).values())
    ]
    result = (
        ("中止 " + stop.read_text().strip())
        if stop.exists()
        else ("超标" if bad else "达标")
    )
    print(
        f'|[{path.stem}]({path.relative_to(root)})|{req["count"]}|{metrics["invalid"]["passes"]}|{req["rate"]:.2f}|{t["med"]:.1f}|{t["p(95)"]:.1f}|{t["p(99)"]:.1f}|{metrics["status_503"]["count"]}|{result}|'
    )
print(
    "\n|监控批次|采样次数|峰值 CPU|最低可用 MiB|峰值 MySQL 连接|峰值 I/O 等待|换出页增量|"
)
print("|---|---:|---:|---:|---:|---:|---:|")
for path in sorted(root.glob("production-*.jsonl")):
    rows = [json.loads(line) for line in path.read_text().splitlines()]
    if not rows:
        continue
    print(
        f'|[{path.stem}]({path.name})|{len(rows)}|{max(i["cpu"] for i in rows)}%|{min(i["free_mb"] for i in rows)}|{max(i["Threads_connected"] for i in rows)}|{max(i["io"] for i in rows)}%|{rows[-1]["swap_out"]-rows[0]["swap_out"]}|'
    )
