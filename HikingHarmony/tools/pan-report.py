"""Local-only review of captured device frames and check-pan.py measurements."""
import json
from pathlib import Path
from html import escape
from os.path import relpath

out = Path(__file__).resolve().parents[1] / 'build/parity/native'
android = out.parents[3] / 'HikingAndroid/build/parity/native'

def link(path):
    if not path.is_file():
        raise FileNotFoundError(path)
    return escape(relpath(path,out),quote=True)

body = """<!DOCTYPE html><html lang="zh-CN"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>在路上 · 地图拖动回归</title>
<style>
*{box-sizing:border-box}body{margin:auto;max-width:1130px;padding:32px 4%;font:15px/1.6 system-ui;color:#153f35;background:#f3f6f3}
h1,h2{margin:8px 0}h2{font-size:20px;margin-top:34px}p,small{color:#52645e}section{display:grid;gap:12px;grid-template-columns:repeat(auto-fit,minmax(min(215px,100%),1fr))}
article,figure{background:white;margin:0;padding:14px;border-radius:16px}a{color:#086551}strong{font-size:28px}svg,img{width:100%;display:block;margin:10px 0}img{border-radius:10px}figcaption{text-align:center}header{font-weight:600}
</style><header>在路上　/　高德地图　/　本地模拟器</header>
<h1>拖动时，标记跟上底图了吗？</h1>
<p>在武功山附近跟踪「2 处」标记。用底图特征估计每帧相对第一帧的平移量，再与标记位移比较。以下为可测帧的最大相对偏移。单位为录屏像素，越小越好。数值小于 1 px 时只能判断为像素级对齐。</p>
<section>"""
for kind,title,video in [('old','鸿蒙 · 改造前',out/'old.mp4'),('stable','鸿蒙 · 原生标记',out/'stable.mp4'),('android-stable','安卓 · 原生标记',android/'pan-stable.mp4')]:
    rows=json.loads((out/(kind+'.json')).read_text())
    valid=[r for r in rows if 'error' in r]
    missing=sum(bool(r.get('missing')) for r in rows)
    largest=max(r['error'] for r in valid)
    color='#c65d28' if largest>6 else '#007458'
    dots=''.join(f'<circle cx="{6+268*i/(len(valid)-1)}" cy="{87-80*r["error"]/max(largest,70)}" r="2.6" fill="{color}"><title>帧 {r["frame"]} · {r["error"]} px</title></circle>' for i,r in enumerate(valid))
    body+=f"""<article><header>{title}</header><strong style="color:{color}">{largest:g} px</strong>
<svg viewBox="0 0 280 96"><path d="M0 7H280M0 87H280" stroke="#dee3dc"/>{dots}</svg>
<small>匹配 {len(valid)} / {len(rows)} 帧 · 可见区未检出 {missing} 帧</small><br>
<a href="{link(video)}">打开录屏</a>　<a href="{kind}.json">逐帧数据</a></article>"""
body+="""</section><p>鸿蒙使用相同起点与单指滑动脚本。标记移出可测区域，或底图特征不足时不计入偏移。安卓使用另一次往返拖动，机型、输入与分辨率不同。录屏包含重复帧，不能用于推算设备帧率。安卓模拟器采用软件 GPU，有明显掉帧。静态误差、旋转和缩放均不计入这项平移测量。</p>"""
def gallery(title,base,items):
    result='<h2>'+title+'</h2><section>'
    for name,label in items:
        path=base/name
        if not path.exists():
            continue
        href=link(path)
        result+=f'<figure><a href="{href}"><img loading="lazy" src="{href}" alt="{label}"></a><figcaption>{label}</figcaption></figure>'
    return result+'</section>'

body+=gallery('鸿蒙 · 双指手势与地点选择',out,[('start2.jpeg','初始'),('rotated.jpeg','旋转'),('zoomed.jpeg','放大'),('cluster.jpeg','点击聚合点')])
body+='<p><a href="turn.mp4">旋转录屏</a>　<a href="zoom.mp4">缩放录屏</a></p>'
body+=gallery('安卓 · 双指手势',android,[('capture2.png','初始'),('capture5.png','放大'),('capture6.png','旋转'),('capture7.png','缩小')])
body+=f'<p><a href="{link(android/"zoom-rotation.mp4")}">安卓双指缩放与旋转录屏</a></p>'
body+=gallery('安卓 · 地点与底图切换',android,[('tapresult.png','展开聚合点'),('tapdetail.png','武功山线路'),('original.png','切回原有底图'),('reselect.png','切回高德')])
body+=gallery('鸿蒙 · 现场与地图切换',out,[('live.jpeg','武功山线路'),('people.jpeg','现场地图'),('original.jpeg','原有底图'),('reselect.jpeg','恢复高德')])
body+=gallery('鸿蒙 · 多人聚合和旋转',out,[('live-rotated.jpeg','旋转后'),('avatars.jpeg','展开头像'),('person.jpeg','选中人物')])
body+='<p><a href="turn-live.mp4">现场旋转录屏</a></p>'
(out/'index.html').write_text(body+'</html>')
print(out/'index.html')
