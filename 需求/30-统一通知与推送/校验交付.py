"""HK-30 文档离线自检。只读取本目录文件，不连接 Apple 或业务服务。"""
import csv
import json
import re
from copy import deepcopy
from pathlib import Path
from urllib.parse import unquote

root = Path(__file__).resolve().parent
def read(name):
    return (root / name).read_text(encoding="utf-8-sig")

def table(name):
    with (root / "台账" / (name + ".csv")).open(encoding="utf-8-sig", newline="") as f:
        header, *rows = csv.reader(f)
    assert all(len(row) == len(header) for row in rows), name
    return rows

groups = {"功能需求":{"F":32},"事件矩阵":{"E":62},"逐屏验收":{"S":50},
          "工程改造":{"I":28,"B":24,"W":18},"接口清单":{"U":22,"M":38},
          "后台逐页验收":{"A":20},"跨端验收":{"T":52}}
md = "\n".join(p.read_text(encoding="utf-8") for p in root.glob("*.md"))
all_ids = set()
for name, series in groups.items():
    rows = table(name)
    expected = [f"{k}{i:02}" for k,n in series.items() for i in range(1,n+1)]
    assert [row[0] for row in rows] == expected, name
    for row in rows:
        assert "|" + row[0] + "|" in md, row[0]
    all_ids.update(expected)
    print(name, len(rows))

endpoints = table("接口清单")
assert len({(r[2], r[3]) for r in endpoints}) == len(endpoints)
events = table("事件矩阵")
assert len({r[2] for r in events}) == 62
assert [(r[0],r[3]) for r in table("事件验收")] == [(r[0],k) for r in events for k in ["正向","反向"]]
links = table("追踪矩阵")
assert [r[:3] for r in links] == [r[:3] for r in table("功能需求")]
refs = set()
for r in links:
    for value in r[3:]:
        for token in value.split():
            match = re.fullmatch(r"([A-Z])(\d\d)(?:–(\d\d))?",token)
            assert match, token
            tag,start,end = match.groups()
            assert int(start) <= int(end or start)
            for n in range(int(start),int(end or start)+1):
                ref = f"{tag}{n:02}"
                assert ref in all_ids, ref
                refs.add(ref)
    assert r[-1].split() == [t[0] for t in table("跨端验收") if t[1] == r[0]], r[0]
assert refs | {r[0] for r in links} == all_ids, sorted(all_ids - refs - {r[0] for r in links})
for link in re.findall(r"\]\(([^)]+)\)",md):
    if not link.startswith(("https:", "#", "../")):
        assert (root / unquote(link)).exists(),link
reader = read("index.html")
assert reader.count("<section id=") == 10
assert all(f"<td>{key}</td>" in reader for key in all_ids)
assert all(f'id="{target}"' in reader for target in re.findall('href="#([^"]+)"', reader))
schema = json.loads(read("契约/apns.schema.json"))
sample = json.loads(read("契约/交互样例.json"))["apns"]
assert len(json.dumps(sample,ensure_ascii=False,separators=(",",":")).encode()) <= 4096
assert set(sample) <= set(schema["properties"])
try:
    from jsonschema import Draft202012Validator
except ImportError:
    print("未安装 jsonschema，跳过完整 Schema 校验")
else:
    Draft202012Validator.check_schema(schema)
    check = Draft202012Validator(schema)
    check.validate(sample)
    for case in ["extra","badge","category","action","revision","count"]:
        x = deepcopy(sample)
        if case == "extra": x["private_text"] = "x"
        if case == "badge": x["aps"]["badge"] = -1
        if case == "category": x["aps"]["category"] = "HK_OPEN"
        if case == "action": del x["action_ref"]
        if case == "revision": x["binding_rev"] = 7
        if case == "count": del x["counter_rev"]
        assert not check.is_valid(x),case
    print("Schema 正向与六项反向校验通过")
print("编号、追踪引用、目录内链接和样例通过")

