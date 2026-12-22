"""Build/test a fresh local MySQL schema. Never open the application's configured DB.

Requires mysqld 8 and an unprivileged OS account. The disposable instance listens
only on a private Unix socket, with MySQL X and TCP disabled. No Apple credentials.
"""

from pathlib import Path
from tempfile import TemporaryDirectory
import os
import shutil
import subprocess
import sys
import time

import pymysql


def run(*, admin_contention=False):
    if os.geteuid() == 0:
        raise SystemExit("Run as a non-root user")
    base = Path(__file__).resolve().parents[1]
    binary = Path(
        os.environ.get("MYSQLD")
        or shutil.which("mysqld")
        or "/usr/local/mysql/bin/mysqld"
    ).resolve(strict=True)
    with TemporaryDirectory(prefix="hk30-sql-", dir="/tmp") as directory:
        path = Path(directory)
        socket = str(path / "mysql.sock")
        args = [
            str(binary),
            "--no-defaults",
            "--basedir=" + str(binary.parent.parent),
            "--datadir=" + str(path / "data"),
            "--socket=" + socket,
            "--pid-file=" + str(path / "mysql.pid"),
            "--skip-networking",
            "--mysqlx=OFF",
            "--log-error=" + str(path / "error.log"),
        ]
        subprocess.run([*args, "--initialize-insecure"], check=True)
        server = subprocess.Popen(args)
        try:
            for _ in range(300):
                if server.poll() is not None:
                    raise RuntimeError("MySQL failed to start")
                try:
                    conn = pymysql.connect(unix_socket=socket, user="root")
                    break
                except pymysql.OperationalError:
                    time.sleep(0.1)
            else:
                raise RuntimeError("MySQL startup timed out")
            with conn.cursor() as c:
                c.execute("CREATE DATABASE hk30_clean CHARACTER SET utf8mb4")
            env = {
                **os.environ,
                "DB_ENGINE": "django.db.backends.mysql",
                "DB_HOST": socket,
                "DB_NAME": "hk30_clean",
                "DB_USER": "root",
                "DB_PASSWORD": "",
                "APNS_AUTH_KEY_PATH": "",
                "PUSH_EXTERNAL_ENABLED": "false",
                "PYTHONPATH": directory + os.pathsep + os.environ.get("PYTHONPATH", ""),
            }
            env["HK30_ADMIN_MP"] = "1"
            labels = ["push_admin.mysql_contention"]
            if not admin_contention:
                labels.extend(["push_core", "push_mobile", "push_admin"])
            manage = [sys.executable, "manage.py"]
            if not admin_contention:
                subprocess.run(
                    [*manage, "migrate", "--noinput", "--skip-checks"],
                    cwd=base,
                    env=env,
                    check=True,
                )
                with conn.cursor() as c:
                    c.execute(
                        "SELECT COUNT(*) FROM information_schema.tables WHERE TABLE_SCHEMA='hk30_clean' AND TABLE_NAME LIKE 'push%'"
                    )
                    print("New push tables", c.fetchone()[0])
            conn.close()
            (path / "hk30_disposable_settings.py").write_text(
                "from hiking_server.test_settings import *\nfrom hiking_server.settings.base import DATABASES\n"
                "DATABASES['default']['TEST']={'NAME':'hk30_tests'}\nMIGRATION_MODULES={}\n"
                "assert DATABASES['default']['HOST'].startswith('/tmp/hk30-sql-')\n"
            )
            subprocess.run(
                [
                    *manage,
                    "test",
                    *labels,
                    "--settings=hk30_disposable_settings",
                    "--noinput",
                ],
                cwd=base,
                env=env,
                check=True,
            )
        finally:
            server.terminate()
            server.wait(30)


if __name__ == "__main__":
    import argparse

    options = argparse.ArgumentParser(description=__doc__)
    options.add_argument(
        "--admin-contention",
        action="store_true",
        help="Run HK-30 cross-process management verification",
    )
    run(admin_contention=options.parse_args().admin_contention)
