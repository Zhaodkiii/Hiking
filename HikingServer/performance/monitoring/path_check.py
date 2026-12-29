"""Paired, sequential health probes. No route data and no concurrent traffic."""

import json
import subprocess
import time

url = "https://hiking.dreamwhale.top/health/"


def measure(loopback):
    args = [
        "curl",
        "--max-time",
        "6",
        "-fsS",
        "-o",
        "/dev/null",
        "-w",
        "%{time_connect},%{time_appconnect},%{time_starttransfer},%{time_total}",
    ]
    if loopback:
        args = (
            ["ssh", "-oBatchMode=yes", "-oConnectTimeout=8", "root@39.106.39.110"]
            + args
            + ["--resolve", "hiking.dreamwhale.top:443:127.0.0.1"]
        )
    values = (
        subprocess.check_output(args + [url], timeout=20).decode().strip().split(",")
    )
    return dict(
        zip(
            ["tcp", "tls", "ttfb", "total"], [round(float(x) * 1000, 1) for x in values]
        )
    )


for num in range(5):
    print(json.dumps({"loopback": measure(True), "public": measure(False)}), flush=True)
    time.sleep(2)
