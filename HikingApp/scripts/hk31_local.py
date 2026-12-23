"""Start two disposable Django fixtures, run iOS checks, then remove local fixture data."""
import argparse
import contextlib
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from hk31_accept import GROUPS, UPLOAD_GROUPS

SCRIPTS = Path(__file__).resolve().parent
SERVER = SCRIPTS.parent.parent / "HikingServer"
PYTHON = SERVER / ".venv/bin/python"


@contextlib.contextmanager
def service(folder, script, readiness, *args, env=None):
    log = folder / (Path(script).stem + ".log")
    with log.open("wb") as file:
        child = subprocess.Popen([PYTHON, "-u", script, *args], cwd=SERVER,
                                 stdout=file, stderr=subprocess.STDOUT, env=env)
    try:
        for _ in range(600):
            if child.poll() is not None:
                raise RuntimeError(f"{script} exited before readiness ({child.returncode})")
            match = re.search(readiness, log.read_text(errors="replace"))
            if match:
                yield match.group(1)
                return
            time.sleep(0.1)
        raise TimeoutError(f"{script} did not become ready")
    finally:
        if child.poll() is None:
            child.terminate()
            try:
                child.wait(timeout=5)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()


@contextlib.contextmanager
def teams(folder, device):
    # Use only a dedicated simulator. Never reuse or overwrite any existing test data.
    app = Path(subprocess.check_output(
        ["xcrun", "simctl", "get_app_container", device, "cn.zhaodk.DreamHua", "data"],
        text=True).strip())
    target = app / "Documents/HK27"
    if device not in app.parts or not (app / "Documents").is_dir() or target.exists():
        raise RuntimeError("Requires a dedicated simulator and an unused Documents/HK27")
    with service(folder, "scripts/run_trail_local.py",
                 r"HK-27 info: (.+?)/info\n[\s\S]*Uvicorn running on http://127\.0\.0\.1:18947",
                 env={**os.environ, "HK18K_ARCHIVE_FIXTURE": "1", "HK18L_ATTACHMENT_FIXTURE": "1",
                      "HK31_PLANS_FIXTURE": "1"}) as source:
        target.mkdir(mode=0o700)
        try:
            for name in ("info", "token", "peer-token", "nearby-token", "archive-token", "empty-token"):
                shutil.copyfile(Path(source) / name, target / name)
            yield target
        finally:
            # App reinstall may move the simulator data container.
            current = Path(subprocess.check_output(
                ["xcrun", "simctl", "get_app_container", device, "cn.zhaodk.DreamHua", "data"],
                text=True).strip()) / "Documents/HK27"
            if current.is_dir() and (current / "info").read_bytes() == (Path(source) / "info").read_bytes():
                shutil.rmtree(current)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--products", type=Path, required=True)
    parser.add_argument("--device", required=True)
    parser.add_argument("--stage", choices=[*GROUPS, *UPLOAD_GROUPS, "all", "suite"], default="all")
    parser.add_argument("--teams", action="store_true", help="Include disposable trail, chat and calendar fixtures for suite")
    args = parser.parse_args()
    if args.stage == "C3":
        args.teams = True
    if args.teams and args.stage not in ("suite", "C3"):
        parser.error("--teams is only for --stage suite or C3")
    with tempfile.TemporaryDirectory(prefix="hk31-") as tmp, contextlib.ExitStack() as stack:
        folder = Path(tmp)
        port = stack.enter_context(service(folder, "scripts/run_cache_contract.py",
                                   r"HK-31 test fixture http://127\.0\.0\.1:(\d+)/", "--port", "0"))
        command = [sys.executable, SCRIPTS / "hk31_accept.py", "--device", args.device,
                   "--products", args.products, "--port", port, "--stage", args.stage]
        if args.stage in ("all", "suite", "S3", "S4", "U3"):
            env = folder / "env.json"
            stack.enter_context(service(folder, "scripts/tests/publication_fixture.py",
                                        r"Fixture ready (\d+)", env))
            command += ["--offline-env", env]
            if args.stage != "S4":
                command.append("--publication")
        if args.teams:
            directory = stack.enter_context(teams(folder, args.device))
            command += ["--teams-directory", directory]
        raise SystemExit(subprocess.run(command, check=False).returncode)


if __name__ == "__main__":
    main()
