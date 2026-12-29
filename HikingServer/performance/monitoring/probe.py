"""Stream aggregated Linux counters without copying database credentials."""

import json
import subprocess
import time


def read(path):
    with open(path) as f:
        return f.read().splitlines()


def cpu():
    v = list(map(int, read("/proc/stat")[0].split()[1:9]))
    return sum(v), v[3], v[4]


prev = cpu()
while True:
    time.sleep(2)
    now = cpu()
    delta = max(1, now[0] - prev[0])
    mem = {l.split(":")[0]: int(l.split()[1]) for l in read("/proc/meminfo")}
    vm = dict(l.split() for l in read("/proc/vmstat"))
    db = (
        subprocess.check_output(
            [
                "mysql",
                "-NBe",
                "select @@max_connections;show global status where Variable_name in ('Threads_connected','Threads_running','Slow_queries')",
            ],
            timeout=3,
        )
        .decode()
        .splitlines()
    )
    metrics = {k: int(v) for k, v in (row.split() for row in db[1:])}
    pid = (
        subprocess.check_output(
            ["systemctl", "show", "hiking-web", "-p", "MainPID", "--value"], timeout=2
        )
        .decode()
        .strip()
    )
    rss = next(
        int(l.split()[1])
        for l in read("/proc/" + pid + "/status")
        if l.startswith("VmRSS:")
    )
    print(
        json.dumps(
            dict(
                metrics,
                ts=time.time(),
                pid=pid,
                web_mb=rss // 1024,
                cpu=round(100 * (1 - (now[1] - prev[1]) / delta), 1),
                io=round(100 * (now[2] - prev[2]) / delta, 1),
                free_mb=mem["MemAvailable"] // 1024,
                swap_mb=(mem["SwapTotal"] - mem["SwapFree"]) // 1024,
                swap_out=int(vm["pswpout"]),
                oom=int(vm["oom_kill"]),
                max_conn=int(db[0]),
            )
        ),
        flush=True,
    )
    prev = now
