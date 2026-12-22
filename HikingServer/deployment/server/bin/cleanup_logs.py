"""Remove expired daily application logs. Never recursively delete directories."""

import argparse
from datetime import datetime, timedelta
import os
from pathlib import Path
import re
from zoneinfo import ZoneInfo

SHARED = Path("/opt/hiking/shared")
FILES = {
    "access.log",
    "access_api_io.log",
    "app.log",
    "celery.log",
    "file_manager.log",
    "notification_center.log",
}


def retention_days(envfile):
    values = {}
    if envfile.is_file():
        for line in envfile.read_text().splitlines():
            key, _, value = line.partition("=")
            if key.strip() in {"LOG_RETENTION_DAYS", "LOG_BACKUP_COUNT"}:
                values[key.strip()] = value.split("#", 1)[0].strip().strip("'\"")
    raw = os.getenv(
        "LOG_RETENTION_DAYS",
        values.get("LOG_RETENTION_DAYS", values.get("LOG_BACKUP_COUNT", "30")),
    )
    if not raw.isdecimal() or not 1 <= int(raw) <= 36500:
        raise ValueError("Invalid LOG_RETENTION_DAYS")
    return int(raw)


def clean(root, today, days, dry_run=False):
    if not root.is_dir() or root.is_symlink():
        return 0
    cutoff = today - timedelta(days=days - 1)
    removed = 0
    for directory in root.iterdir():
        if not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", directory.name):
            continue
        if directory.is_symlink() or not directory.is_dir():
            continue
        try:
            day = datetime.strptime(directory.name, "%Y-%m-%d").date()
        except ValueError:
            continue
        if day >= cutoff:
            continue
        for path in directory.iterdir():
            if path.name not in FILES or path.is_symlink() or not path.is_file():
                continue
            if not dry_run:
                path.unlink(missing_ok=True)
            print("would remove" if dry_run else "removed", path)
            removed += 1
        if not dry_run and not any(directory.iterdir()):
            directory.rmdir()
    return removed


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    days = retention_days(SHARED / ".deploy.env")
    today = datetime.now(ZoneInfo("Asia/Shanghai")).date()
    count = clean(SHARED / "logs", today, days, args.dry_run)
    print(f"retention_days={days} files={count} dry_run={args.dry_run}")
