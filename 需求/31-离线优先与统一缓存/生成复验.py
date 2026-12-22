"""汇总四份人工核查 CSV，校验基线双向关联。只生成报告，不运行测试。"""

import collections
import csv
from html import escape
from pathlib import Path

root = Path(__file__).resolve().parent


def read_csv(path):
    with path.open(encoding="utf-8-sig", newline="") as stream:
        return list(csv.reader(stream))


def save(path, rows):
    with path.open("w", encoding="utf-8-sig", newline="") as stream:
        csv.writer(stream, lineterminator="\n").writerows(rows)


def rows_by_case():
    expected = read_csv(root / "台账/验收用例.csv")
    inputs = {}
    for path in sorted(root.glob("复验-*.csv")):
        for key, status, result, todo in read_csv(path)[1:]:
            assert key not in inputs and status in (
                "通过",
                "部分通过",
                "阻塞",
                "未通过",
            ), key
            assert result and (status == "通过" or (todo and todo != "无")), key
            inputs[key] = (status, result, todo or "无", path.stem)
    assert (
        set(inputs)
        == {f"T{n:03d}" for n in range(1, 91)}
        == {r[0] for r in expected[1:]}
    )
    assert len(expected) == 91
    for row in expected[1:]:
        status, proof, todo, group = inputs[row[0]]
        assert (root / (group + ".md")).is_file(), group
        row[5:] = [
            status,
            "2026-12-22 · " + group[3:],
            "本轮工程复验",
            proof,
            "",
            "../" + group + ".md",
            todo,
        ]
    save(root / "台账/90条复验结果.csv", expected)
    return expected


def coverage(expected):
    header = [
        "编号",
        "优先级或分级",
        "验收要求或资源",
        "关联场景数",
        "通过",
        "部分通过",
        "阻塞",
        "未通过",
        "仍需验证",
        "依据",
    ]
    rows = [header]
    for name, col, prio, label, count in [
        ("需求追踪矩阵", 5, 3, 4, 58),
        ("资源策略表", 7, 2, 1, 32),
    ]:
        source = read_csv(root / f"台账/{name}.csv")[1:]
        assert len(source) == count
        for item in source:
            linked = [r for r in expected[1:] if item[0] in r[1].split()]
            assert linked and {r[0] for r in linked} == set(item[col].split()), item[0]
            counts = collections.Counter(r[5] for r in linked)
            rows.append(
                [
                    item[0],
                    item[prio],
                    item[label],
                    len(linked),
                    *[counts[k] for k in ("通过", "部分通过", "阻塞", "未通过")],
                    " ".join(r[0] for r in linked if r[5] != "通过"),
                    name + ".csv",
                ]
            )
    save(root / "台账/需求与资源复验覆盖.csv", rows)
    print("关联场景均通过的需求和策略", [r[0] for r in rows[1:] if not r[-2]])


orig = rows_by_case()
coverage(orig)
counts = collections.Counter(r[5] for r in orig[1:])
print(counts)
page = """<!DOCTYPE html><html lang=zh-CN><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1"><title>HK-31 · 逐条验收</title>
<style>body{font:16px/1.7 -apple-system,BlinkMacSystemFont,sans-serif;margin:auto;padding:32px 5%;max-width:1220px;color:#17332c;background:#f5f7f5}h1{font-size:clamp(24px,4vw,40px);line-height:1.2;margin:10px 0}header{padding:18px 0}a{color:#12624f}details[hidden]{display:none}summary{cursor:pointer;display:grid;grid-template-columns:52px 82px 1fr;gap:8px;align-items:start}details{scroll-margin-top:155px;border:1px solid #d6e3dd;background:white;border-radius:10px;padding:15px;margin:9px 0}summary b{font-size:14px;color:#925107}details[data-s="通过"] b{color:#007153}details[data-s="阻塞"] b,details[data-s="未通过"] b{color:#a23422}details[open] summary{border-bottom:1px solid #ddd;padding-bottom:12px}dl{display:grid;grid-template-columns:6em 1fr;gap:12px;overflow-wrap:anywhere}dd{margin:0}dt{color:#5a6c63}nav{position:sticky;top:0;background:#f5f7f5;padding:10px 0}button,input{border:1px solid #bfcfc5;border-radius:8px;font:inherit;margin:4px 4px 4px 0;background:white;padding:7px 12px}button{cursor:pointer}button[aria-pressed=true]{color:white;background:#16483a}small{color:#526859}p{max-width:900px}input{max-width:82%}@media(max-width:650px){nav{position:static}dl{display:block}dd{margin-bottom:12px}summary{grid-template-columns:48px 1fr}summary span{grid-column:1/-1}}</style>
<header><small>HIKING　/　HK-31　·　2026-12-22</small><h1>离线与缓存逐条验收</h1><p>依据 58 项需求和 32 类资源策略逐项核对。部分通过表示仍有条件未经验证，不能据此放行。点击条目可查看预期、实际证据和剩余条件。</p><p>放行前优先核对历史对象权限、CDN 命中后的鉴权，以及断网重启后持续记录和清理保护。</p><a href="台账/90条复验结果.csv">下载明细 CSV</a>　<a href="台账/需求与资源复验覆盖.csv">需求与资源覆盖</a>　<a href="台账/iOS全量复验.csv">iOS 测试明细</a>　<a href="index.html">需求原文</a></header><nav>"""
for k, v in [("全部", 90)] + list(counts.items()):
    page += f'<button data-filter="{k}" aria-pressed="{str(k == "全部").lower()}">{k} {v}</button>'
page += '<input type=search placeholder="用例、资源、关键词" aria-label="搜索验收条目"><output aria-live=polite>90 条</output></nav>'
for r in orig[1:]:
    page += f'<details data-s="{r[5]}" id="{r[0]}"><summary><strong>{r[0]}</strong><b>{r[5]}</b><span>{escape(r[3])}</span></summary><dl>'
    for l, i in [
        ("需求与资源", 1),
        ("前置条件", 2),
        ("预期结果", 4),
        ("实测证据", 8),
        ("剩余条件", 11),
    ]:
        page += f"<dt>{l}</dt><dd>{escape(r[i])}</dd>"
    page += f'<dt>分项记录</dt><dd><a href="{escape(Path(r[10]).name)}">{escape(Path(r[10]).stem)}</a></dd></dl></details>'
page += """<script>let mode='全部', input=document.querySelector('input');function filter(){let shown=0;for(let d of document.querySelectorAll('details')){d.hidden=(mode!='全部'&&d.dataset.s!=mode)||!d.textContent.toLowerCase().includes(input.value.trim().toLowerCase());if(!d.hidden)shown++}document.querySelector('output').value=shown+' 条'}for(let b of document.querySelectorAll('button'))b.onclick=()=>{mode=b.dataset.filter;for(let other of document.querySelectorAll('button'))other.setAttribute('aria-pressed',other===b);filter()};input.oninput=filter;if(/^#T[0-9]{3}$/.test(location.hash)){let d=document.getElementById(location.hash.slice(1));if(d)d.open=true}</script></html>"""
(root / "90条复验.html").write_text(page)
