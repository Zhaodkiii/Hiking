"""Run isolated Django chat tests, then check which OpenAPI operations returned a 2xx."""
import csv
import json
import os
import sys
from collections import defaultdict
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]


def main():
    sys.path.insert(0, str(ROOT))
    os.environ["DJANGO_SETTINGS_MODULE"] = "hiking_server.test_settings"
    import django

    django.setup()
    from django.conf import settings
    from django.test.utils import get_runner
    from map_chat.urls import Endpoint, spec

    if settings.DATABASES["default"]["NAME"] != ":memory:":
        raise SystemExit("Requires an in-memory test database")
    docs = ROOT.parent / "需求" / "即时通讯" / "技术设计" / "契约"
    for filename in ("openapi.json", "ws.schema.json"):
        if (docs / filename).read_bytes() != (ROOT / "apps" / "map_chat" / filename).read_bytes():
            raise SystemExit(f"Contract differs from the app copy: {filename}")
    manifest = docs.parents[1] / "18K-消息与对话改版" / "目标接口.csv"
    with manifest.open(encoding="utf-8-sig", newline="") as stream:
        expected = {(r["operationId"], r["方法"], r["目标路径"]) for r in csv.DictReader(stream)}
    actual = {(op["operationId"], method.upper(), path)
              for path, methods in spec["paths"].items() for method, op in methods.items()}
    operations = {op for op, _, _ in actual}
    if expected != actual or len(operations) != len(actual):
        raise SystemExit(f"Operation manifest differs: {sorted(expected ^ actual)}")
    observed = defaultdict(set)
    original = Endpoint.finalize_response

    def record(view, request, response, *args, **kwargs):
        result = original(view, request, response, *args, **kwargs)
        name = view.operations.get(request.method.lower(), {}).get("operationId")
        if name:
            observed[name].add(result.status_code)
        return result

    with patch.object(Endpoint, "finalize_response", record):
        errors = get_runner(settings)(verbosity=0, interactive=False).run_tests(["map_chat"])
    if errors:
        return 1
    missing = sorted(key for key in operations if not any(200 <= s < 300 for s in observed[key]))
    print(json.dumps({key: sorted(observed[key]) for key in sorted(operations)}, ensure_ascii=False))
    print(f"HTTP operations with 2xx: {len(operations)-len(missing)}/{len(operations)}")
    if missing:
        print("Not exercised successfully:", ", ".join(missing))
    return int(bool(missing))


if __name__ == "__main__":
    sys.exit(main())
