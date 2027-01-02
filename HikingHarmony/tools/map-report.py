"""Render the locally captured AMap and character review without duplicating images."""
from html import escape
from pathlib import Path
import json
import os

root = Path(__file__).resolve().parents[1] / 'build/parity'
out = root / 'amap'
pages = {r['slug']: r for r in json.loads((root/'manifest.json').read_text())}
android = root.parents[2]/'HikingAndroid/build/parity/amap'

def panel(title, files):
    content = []
    for label, file in files:
        if not file.is_file():
            raise SystemExit(f'Missing device capture: {file}')
        href = escape(os.path.relpath(file,out),quote=True)
        content.append(f'<figure><a href="{href}"><img loading="lazy" alt="{label}" src="{href}"></a><figcaption>{label}</figcaption></figure>')
    return f'<h2>{title}</h2><section>' + ''.join(content) + '</section>'

def series(title, items, directory=out, suffix='.jpeg'):
    return panel(title, [(caption,directory/(name+suffix)) for name,caption in items])

body = """<!doctype html><html lang="zh-CN"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>在路上 · 地图和角色核对</title>
<style>
body{background:#f4f6f3;color:#123a32;font:16px/1.5 system-ui;max-width:1150px;margin:auto;padding:4vw}
h1{margin:8px 0}h2{font-size:20px;margin-top:36px}a{color:#00634d}p{color:#536660}
section{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,212px),1fr));gap:18px}
figure{margin:0;padding:10px;background:white;border-radius:18px;text-align:center}
img{width:100%;object-fit:contain;aspect-ratio:0.45;border-radius:12px;cursor:zoom-in}figcaption{padding:4px}
</style><a href="../index.html">← 三端页面核对</a><h1>地图和角色</h1>
<p>本机模拟器实测 · 点击查看原图。各端测试地点、截图时间和角色动作阶段不同。截图用于比较布局，帧率、定位精度和手势仍需在真机复测。</p>"""
styles = [('original','原生地图'),('standard','高德标准'),('satellite','高德卫星'),('hybrid','高德混合')]
body += series('鸿蒙 · 同一地点切换底图',styles)
body += series('安卓 · 切换底图',[styles[0],('home','高德标准'),*styles[2:]],android,'.png')
body += series('鸿蒙 · 地图选择和授权',[('menu','首页图层'),('consent','首次启用'),('inspector','记录页图层')])
body += series('鸿蒙 · 底部面板和地点卡片',[('half','半展开'),('full','展开'),('zoom','聚合点放大'),('place','地点卡片')])
body += series('鸿蒙 · 武功山测试数据',[('wugong','地点'),('detail','线路详情'),('live','现场地图')],root/'harmony','.png')
body += series('安卓 · 选择地点后更换地图来源',[('routes','线路'),('selected-amap','已选高德'),('selected-original','切回原生')],android,'.png')
for slug, title in [('member-profile','个人页'),('wardrobe','徒步形象')]:
    body += panel(title,[(name,root/path) for name,path in zip(['iOS','安卓','鸿蒙'],pages[slug]['paths'])])
body += panel('鸿蒙 · 角色动作和换装',[('更换装备',out/'camera.jpeg'),('举起相机',root/'harmony/appearance.png'),('发型与帽子',out/'hat.jpeg'),('转身预览',out/'turn.jpeg')])
(out/'index.html').write_text(body+'</html>',encoding='utf-8')
print('Verified device captures:',body.count('<figure>'))
