"""Compare HK-30 V1 route table, live DRF method maps, scene registry and APNs schema."""

import csv
import json
import os
import re
import sys
from pathlib import Path

import django

ROOT = Path(__file__).resolve().parents[1]
DOCS = ROOT.parent / "需求" / "30-统一通知与推送"
sys.path.insert(0, str(ROOT))
os.environ["DJANGO_SETTINGS_MODULE"] = "hiking_server.test_settings"


def rows(name):
    with (DOCS / "台账" / f"{name}.csv").open(encoding="utf-8-sig", newline="") as f:
        return list(csv.reader(f))[1:]


def main():
    django.setup()
    from django.urls import resolve
    from push_admin.catalog import SCENES as ADMIN
    from push_core.catalog import SCENES
    from push_core.payload import validator
    from push_mobile.urls import urlpatterns as mobile
    from notification_center.urls import urlpatterns as admin

    contracts = rows("接口清单")
    assert len(contracts) == 60
    for group, routes, field in (("U", mobile, "handlers"), ("M", admin, "operations")):
        assert sum(len(r.callback.view_initkwargs[field]) for r in routes) == sum(
            r[0].startswith(group) for r in contracts
        )
        for ident, _, method, path, *_ in contracts:
            if not ident.startswith(group):
                continue
            sample = path.replace("{id}", "193134ae-f4ef-4a35-9672-6ba501f92eb0")
            match = resolve(re.sub(r"\{\w+\}", "sample", sample))
            actions = match.func.view_initkwargs[field]
            assert method in actions, (ident, path, method)
            if group == "M":
                assert actions[method] == ident, (ident, path)
    scenes = rows("事件矩阵")
    assert len(scenes) == 62 == len(SCENES) == len(ADMIN)
    for ident, _, key, _, mode, *_ in scenes:
        assert SCENES[key].code == ADMIN[key]["code"] == ident, key
        assert SCENES[key].mode == mode, key
    assert validator.schema == json.loads((DOCS / "契约/apns.schema.json").read_text())
    print(
        "HK-30 contracts OK: 22 mobile + 38 admin methods, 62 scene policies, APNs schema"
    )


if __name__ == "__main__":
    main()
