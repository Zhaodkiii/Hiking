"""Local evidence from the two device sessions. No network calls or synthetic frames."""
from datetime import datetime
from html import escape
import json
import os
from pathlib import Path
from PIL import Image

root = Path(__file__).resolve().parents[1]/'build/parity'
out = root/'interactions'
a = root.parents[2]/'HikingAndroid/build/verified-explore'
ios = root.parents[2]/'captures/ios/legacy/地点详情与现场地图'
pages = {r['slug']: r for r in json.loads((root/'manifest.json').read_text())}
groups = []
def section(title,note,*items):
    figures=[]
    for label,key in items:
        if key.startswith('old/'):
            path=next(ios.glob(key[4:]+'-*.png'))
        elif key.startswith('ux-'):
            path=a/(key+'.png')
        elif key.startswith(('android','ios-')):
            path=out/(key+'.png')
        elif '/' in key:
            platform,slug=key.split('/')
            path=root/pages[slug]['paths'][['i','a','h'].index(platform)]
        else:
            path=out/(key+'.jpeg')
        with Image.open(path) as img:
            img.verify()
        stamp=datetime.fromtimestamp(path.stat().st_mtime).strftime('%m/%d %H:%M')
        href=escape(os.path.relpath(path,out),quote=True)
        figures.append(f'<figure><figcaption>{escape(label)}<small>{stamp}</small></figcaption><a href="{href}"><img loading="lazy" alt="{escape(label)}" src="{href}"></a></figure>')
    groups.append((title, f'<h2>{title}</h2><p>{note}</p><div class="shots">'+''.join(figures)+'</div>'))

section('进入现场','本地 Django 演示数据。两端从聚合点进入武功山，显示正在共享位置的队员。当前 Swift 在首次收到其他人的有效位置后收起线路。',
        ('安卓 · 首页','ux-home'),('安卓 · 展开','ux-expanded'),('安卓 · 现场','ux-live'),
        ('鸿蒙 · 首页','lastHome'),('鸿蒙 · 展开','lastExpanded'),('鸿蒙 · 现场','people15'))
section('全部线路','点右侧绿色线路按钮。iOS 旧版弹幕在下方，当前 Swift 在图层工具左侧。三端地图来源、轨迹版本及人员数量不同。',
        ('iOS · 历史版本','old/12'),('安卓 · 体验包','androidEnd'),('鸿蒙 · 手机模拟器','h/live'))
section('横滑选线','选中草甸环线后，地图聚焦橙色轨迹。历史 iOS 样本的路线长度与当前测试库不同。',
        ('iOS · 历史版本','old/13'),('安卓 · 横滑','androidSwipe'),('鸿蒙 · 横滑','lastSwipe'))
section('详情与返回','点标题查看地点详情，返回现场后保持第 1 条线路。第三列为返回后的画面。',
        ('iOS · 地点','i/wugong'),('安卓 · 地点','androidPlace'),('安卓 · 返回','androidRestore'),
        ('iOS · 线路','i/detail'),('鸿蒙 · 地点','lastPlace'),('鸿蒙 · 返回','lastRestore'))
section('附近队伍','在地图上查看公开的队伍信息。以前点开会误入非成员无法访问的计划页。当前流程不提交入队申请，开关仅控制地图上的标记。',
        ('修复前 · 计划不可用','nearDetails13'),('修复后 · 地图队伍卡片','team15'),('关闭附近队伍后','teamOffMap14'))
section('现场人物','点绿色人数标记，再选名单中的队员。模拟位置有过期时间。当前 3D 角色与名单共用装扮，现场没有开启本人定位共享。',
        ('iOS · 历史版本','old/19'),('安卓 · 名单','ux-visitors'),('鸿蒙 · 名单','lastRoster'),
        ('iOS · 历史版本','old/20'),('鸿蒙 · 选中队员','lastPerson'),('鸿蒙 · 装备预览','ux2camera'))
section('输入与收起','系统输入法不同。仅打开和关闭输入框，没有发送消息。',
        ('iOS · 历史版本','old/23'),('安卓 · 输入','androidKey'),('鸿蒙 · 输入','lastInput'),
        ('鸿蒙 · 私聊','ux2key'),('安卓 · 收起','androidBack'),('鸿蒙 · 收起','lastInputBack'))
section('首页与搜索','第一张保留修复前标注重叠的画面。搜索过程中核对地点与线路范围、详情返回及历史记录。',
        ('鸿蒙 · 修复前','stateAfter'),('鸿蒙 · 修复后','lastHome'),('iOS · 既有首页','i/new-home'),
        ('半展开','ux2drawer'),('上滑展开','ux2drawup'),('鸿蒙 · 原搜索结果','ux2query'),
        ('iOS · 输入武功山','ios-search'),('鸿蒙 · 修改后','search12'),('鸿蒙 · 仅线路','searchScopes11'))
section('搜索操作','点正文打开详情。点右侧地图图标预览线路或进入现场，返回时保留范围。',
        ('线路地图预览','searchPreview12'),('点查看详情','searchDetails12'),('返回地图','searchRet12'),
        ('仅地点','searchPlaces11'),('点地图进现场','searchToLive11'),('返回地点范围','searchBackLive11'))
section('记录和图层','本轮未开始新的徒步记录。长期后台定位与锁屏恢复待真机验证。',
        ('iOS · 记录','i/record'),('安卓 · 既有截图','a/record'),('鸿蒙 · 记录','h/record'),
        ('鸿蒙 · 图层选择','ux4recordlayers'),('鸿蒙 · 图层详情','ux4layerdetails'))
for name,key in [('我的','member-profile'),('搭配','wardrobe'),('外观','appearance'),('队伍','teams'),('附件','attach')]:
    section(name,'对照截图的采集时间、角色动作阶段和账号状态不同。',('iOS · 既有截图','i/'+key),('安卓 · 既有截图','a/'+key),('鸿蒙 · 手机模拟器','h/'+key))
html="""<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>在路上 · 交互核对</title><style>
*{box-sizing:border-box}body{margin:0;background:#f3f6f3;color:#16382e;font:15px/1.6 system-ui}main{max-width:1140px;margin:auto;padding:2rem 4%}
h1,h2,p{margin:0 0 12px}h1{letter-spacing:-1px}p,small{color:#536b64}a{color:#006047;text-decoration:none}
nav{display:flex;gap:6px;background:#f3f6f3f5;padding:12px 0;overflow:auto;position:sticky;top:0}nav a{padding:7px 14px;border-radius:24px;white-space:nowrap;background:white}
nav a:hover,nav a:focus{background:#006047;color:white}section{scroll-margin-top:78px;margin:1rem 0 3rem}.shots{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:16px}
figure{margin:0;background:white;padding:12px;border-radius:21px}figcaption{font-weight:600;margin:2px 0 10px}small{font-size:12px;font-weight:400;float:right}
img{display:block;width:100%;aspect-ratio:.45;object-fit:contain;cursor:zoom-in;border-radius:13px}
@media(max-width:740px){.shots{gap:4px}figure{padding:4px;border-radius:8px}figcaption{font-size:12px}small{display:block;float:none;font-size:10px}main{padding:4% 2%}}
</style><main><a href="../index.html#live">三端逐页对照 ↗</a>　<a href="../amap/index.html">高德图层与形象 ↗</a>
<h1>在路上 · 交互核对</h1><p>本机实测，点击截图可查看原图。安卓体验包和鸿蒙使用同一本地测试服务。iOS 采用已有模拟器截图，当前交互以仓库 Swift 为准。截图只记录操作前后的状态，动画、帧率与真机体验另行验收。</p>"""
html+='<nav>'+''.join(f'<a href="#step{i}">{title}</a>' for i,(title,_) in enumerate(groups))+'</nav>'
html+=''.join(f'<section id="step{i}">{body}</section>' for i,(_,body) in enumerate(groups))
(out/'index.html').write_text(html+'</main></html>',encoding='utf-8')
print('Verified',len(groups),'groups,',html.count('<figure>'),'frames')
