"""Validate the production template locally, without real credentials or a DB."""

import os
from pathlib import Path
import secrets
import subprocess
import sys
import tempfile

from cryptography.fernet import Fernet
from dotenv import dotenv_values

ROOT = Path(__file__).resolve().parents[2]


def main():
    values = dotenv_values(
        ROOT / "deployment/server/.deploy.env.example", interpolate=False
    )
    with tempfile.TemporaryDirectory() as logs:
        env = dict(
            values,
            PATH=os.environ["PATH"],
            LOG_ROOT=logs,
            DJANGO_SETTINGS_MODULE="hiking_server.settings.production",
            DJANGO_SECRET_KEY=secrets.token_hex(48),
            DB_PASSWORD=secrets.token_hex(16),
            ALIYUN_OSS_BUCKET="hiking-check",
            PUSH_ENDPOINT_KEY=Fernet.generate_key().decode(),
            IM_PIN_KEY=Fernet.generate_key().decode(),
        )
        for args in [["check", "--deploy", "--fail-level", "WARNING"], ["check_push"]]:
            subprocess.run(
                [sys.executable, "manage.py", *args], cwd=ROOT, env=env, check=True
            )
        for key, value in {
            "DJANGO_DEBUG": "true",
            "DJANGO_SECRET_KEY": "",
            "DB_NAME": "hiking_local",
            "DJANGO_ALLOWED_HOSTS": "*",
            "IM_PIN_KEY": "",
            "HIKING_OSS_ENV": "dev",
            "APNS_USE_SANDBOX": "true",
            "OTP_WHITELIST_PHONES": "123",
        }.items():
            result = subprocess.run(
                [sys.executable, "-c", "import hiking_server.settings.production"],
                cwd=ROOT,
                env={**env, key: value},
                capture_output=True,
            )
            if not result.returncode or b"ImproperlyConfigured" not in result.stderr:
                raise RuntimeError(f"Expected production configuration to reject {key}")
        print("Production template and rejection checks passed")


if __name__ == "__main__":
    main()
