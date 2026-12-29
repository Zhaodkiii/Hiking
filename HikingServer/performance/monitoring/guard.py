import json
import os
import select
import subprocess
import sys
import time
from pathlib import Path


def alarm(row, base):
    if row["free_mb"] < 200:
        return "memory"
    if row["Threads_connected"] >= 0.85 * row["max_conn"]:
        return "database"
    if row["cpu"] >= 90 or row["io"] >= 40:
        return "cpu/io"
    if base and (row["oom"] != base["oom"] or row["pid"] != base["pid"]):
        return "oom/restart"
    if base and row["swap_out"] - base["swap_out"] > 8192:
        return "swap"


def stop(proc):
    if proc and proc.poll() is None:
        proc.terminate()
        try:
            proc.wait(timeout=4)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()


def run(target, profile):
    if profile not in (
        "smoke",
        "recovery",
        "baseline",
        "load",
        "stress",
        "spike",
        "endurance",
    ):
        raise SystemExit("invalid profile")
    if target not in ("production", "local", "staging"):
        raise SystemExit("invalid target")
    base = json.loads(Path("config/" + target + ".json").read_text())["base"]
    if target == "production" and (
        profile not in ("smoke", "recovery", "baseline")
        or base != "https://hiking.dreamwhale.top"
    ):
        raise SystemExit("production capped at five VUs")
    if target == "local" and (
        base != "http://127.0.0.1:18286"
        or profile not in ("smoke", "recovery", "baseline")
    ):
        raise SystemExit("use isolated staging for high load")
    if target == "staging" and (
        not base or "dreamwhale.top" in base or not os.getenv("STAGING_SSH")
    ):
        raise SystemExit("dedicated staging URL and STAGING_SSH required")
    prefix = "reports/" + target + "-" + profile + "-" + time.strftime("%Y%m%d-%H%M%S")
    for key in tuple(os.environ):
        if key.startswith("K6_"):
            del os.environ[key]
    cmd = [
        "k6",
        "run",
        "-q",
        "--no-usage-report",
        "--summary-export",
        prefix + ".json",
        "-e",
        "TARGET=" + target,
        "-e",
        "PROFILE=" + profile,
        "-e",
        "MONITORED=1",
        "tests/" + profile + ".js",
    ]
    if target == "local":
        return subprocess.call(cmd)
    host = "root@39.106.39.110" if target == "production" else os.environ["STAGING_SSH"]
    with open("monitoring/probe.py") as source:
        probe = subprocess.Popen(
            [
                "ssh",
                "-oBatchMode=yes",
                "-oConnectTimeout=8",
                "-oServerAliveInterval=4",
                host,
                "python3 -u -",
            ],
            stdin=source,
            stdout=subprocess.PIPE,
            bufsize=0,
        )
    load = first = None
    try:
        with open(prefix + ".jsonl", "x") as f:
            while True:
                if not select.select([probe.stdout], [], [], 35 if not first else 8)[0]:
                    raise SystemExit("STOP missing heartbeat")
                line = probe.stdout.readline()
                if not line:
                    raise SystemExit("STOP monitor disconnected")
                row = json.loads(line)
                print(line.decode().strip(), file=f, flush=True)
                print(row, flush=True)
                reason = alarm(row, first)
                if reason:
                    raise SystemExit("STOP " + reason)
                if not first:
                    first = row
                    continue
                if load is None:
                    load = subprocess.Popen(cmd)
                if load.poll() is not None:
                    return load.returncode
    except BaseException as exc:
        Path(prefix + ".stop").write_text(str(exc) or type(exc).__name__)
        raise
    finally:
        stop(load)
        stop(probe)


if __name__ == "__main__":
    import signal

    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    sys.exit(run(*sys.argv[1:]))
