"""Build a local screenshot viewer. Only explicitly matched captures are paired."""
from pathlib import Path
import json
import struct

root = Path(__file__).resolve().parents[1] / "build/parity"
pages = [
    ("账号", "member-profile", "我的 · 已登录"), ("账号","edit","编辑资料"),
    ("账号","monthly","月度趋势"), ("账号","awards","我的勋章"), ("账号","recent","最近徒步"),
    ("形象","wardrobe","搭配"), ("形象","appearance","外观"), ("形象","equipment","装备"), ("形象","skills","特长"),
    ("消息与行程","inbox","收件箱"), ("消息与行程","private","私聊"), ("消息与行程","attach","发送附件"),
    ("消息与行程","teams","队伍"), ("消息与行程","new-team","发起队伍"), ("消息与行程","plans","我的计划"),
    ("路线与地图","history","路线与活动"), ("路线与地图","favorites","收藏线路"), ("路线与地图","offline","离线下载"),
    ("路线与地图","home","首页"), ("路线与地图","record","徒步记录"),
    ("设置","member-settings","设置"), ("设置","member-identity","账号与安全"), ("设置","privacy","隐私设置"),
    ("设置","location","定位与隐私"), ("设置","member-notification","消息通知"), ("设置","member-cloud","徒步云同步"),
    ("设置","storage","存储空间"),
    ("游客与登录","profile","我的 · 游客"), ("游客与登录","messages","消息 · 游客"), ("游客与登录","settings","设置 · 游客"),
    ("游客与登录","notification","通知 · 游客"), ("游客与登录","cloud","同步 · 游客"),
    ("游客与登录","identity","首次协议"), ("游客与登录","login","登录方式"), ("游客与登录","phone","手机号码"),
    ("游客与登录","otp","短信验证码"),
]
# Additional screens require visual inspection before inclusion.
extra = [
    ("武功山","new-home","首页 · 已登录"),
    ("武功山","wugong","地点详情"),
    ("武功山","detail","草甸环线 · 演示"),
]
notes = {
    "new-home":"地图源不同。iOS 与 Android 的路线目录和聚合数据来自同一本地服务。",
    "wugong":"6 支队伍和 6 位独行用户。演示区域来自本地数据库，地图底色和标注不同。",
    "detail":"本地未配置真实 OSS。完整轨迹不可用时保留预览与重试入口，演示线路禁止用于导航。",
    "record":"同一模拟坐标，底图、图标、定位精度圈与地图标注有差异。",
    "home":"iOS 截图时瓦片未加载。请对照聚合点、浮动按钮、搜索框及底栏。",
    "wardrobe":"动画取帧时刻不同。右侧角色使用原网格和关键姿态，光照、相机与变换仍有差异。",
    "login":"本地安卓使用手机号和邮箱。未配置 Apple 网页登录或 Google 客户端。",
    "attach":"系统相册授权和照片选择流程依平台而异。",
    "storage":"缓存项目及大小取自各自模拟器。离线数据和用户原件独立保留。",
    "member-cloud":"安卓提供结束后备份和手动恢复。单张拍摄后立即上传与自动恢复尚有差异。",
    "member-identity":"第三方身份的可用操作取决于平台和服务配置。",
    "recent":"两端滚动距离不同。安卓仍保留其他入口。",
}
rows = []
for group, slug, label in pages + extra:
    urls = [f"ios/ontrail-{slug}.png",f"android/{slug}.png"]
    if (root / f"before/{slug}.png").exists():
        urls.append(f"before/{slug}.png")
    for path in urls:
        with (root/path).open("rb") as f:
            header=f.read(24)
        assert header.startswith(b"\x89PNG") and struct.unpack(">II",header[16:])==(1206,2622),path
    rows.append(dict(group=group,id=slug,title=label,paths=urls,note=notes.get(slug,"")))
html="""<!doctype html><html lang=zh-CN><meta charset=utf-8><meta name=viewport content="width=device-width, initial-scale=1">
<title>在路上 · 双端界面核对</title>
<style>
*{box-sizing:border-box}body{margin:0;background:#f4f6f3;color:#142c26;font:14px system-ui,sans-serif}
body{display:grid;grid-template-columns:218px 1fr;height:100dvh}nav{overflow:auto;padding:20px 14px;background:#122f28;color:#fff}h1{font-size:19px;margin:2px 0 6px}small{font-size:12px;color:#b5d3c8}nav h3{color:#8cb6a7;font-size:12px;margin:22px 9px 6px}
button,a{font:inherit;cursor:pointer;border:0;text-decoration:none;border-radius:12px;padding:8px 12px;color:inherit;background:none}
nav a{display:block;margin-top:2px}nav a:hover{background:#21463b}nav [aria-current=true]{background:#c3f4d9;color:#113328}
main{overflow:auto;padding:18px 24px;text-align:center}header,.bar{display:flex;align-items:center;justify-content:center;gap:8px;flex-wrap:wrap}
header{justify-content:space-between}h2{margin:0;font-size:21px}header button{border:1px solid #cbd8d0;background:white}button.selected{background:#12624b;color:#fff}#images{display:flex;justify-content:center;gap:24px;margin:16px auto}
figure{margin:0;min-width:0;width:min(43vw,calc((100dvh - 192px)*.46),435px)}figcaption{font-weight:600;margin-bottom:10px}figure a{padding:0;display:block;position:relative}
img{display:block;width:100%;border-radius:18px;box-shadow:0 4px 20px #1a483019}img.over{position:absolute;inset:0}p{margin:8px auto;color:#536c61;line-height:1.5}footer{color:#6e817a;font-size:12px}input{accent-color:#12624b;width:235px}
@media(max-width:780px){body{display:block;height:auto}nav{white-space:nowrap;padding:8px}nav h3,nav a,nav h1,nav small{display:inline-block;margin:0 4px}main{padding:14px 10px}figure{width:46vw}#images{gap:8px}h2{font-size:16px}header{justify-content:center}}
</style>
<nav><h1>在路上</h1><small></small></nav><main>
<header><h2></h2><div class=bar><button id=prev>上一页</button><button id=next>下一页</button><button id=pair>并排</button><button id=overlay>叠加</button><button id=old>加入改前版本</button></div></header>
<p id=note></p><div id=images></div><div id=slider hidden>iOS　<input type=range min=0 max=100 value=50 aria-label=安卓不透明度>　Android</div>
<footer>两端原图均为 1206 × 2622。点图查看原始截图，方向键切换页面。截图采自隔离联调环境的多轮构建，时间、未读数与姿态可能变化。</footer>
</main><script>
const data=__DATA__, el=s=>document.querySelector(s), nav=el('nav')
let group='',idx=0,mode=0
el('small').textContent=data.length+' 组实测截图'
data.forEach((p,i)=>{if(p.group!=group){group=p.group;nav.insertAdjacentHTML('beforeend','<h3>'+p.group+'</h3>')}
nav.insertAdjacentHTML('beforeend','<a href="#'+p.id+'">'+p.title+'</a>')})
function draw(){
idx=Math.max(data.findIndex(p=>p.id==location.hash.slice(1)),0)
const p=data[idx], links=document.querySelectorAll('nav a')
links.forEach((a,i)=>a.setAttribute('aria-current',i===idx))
links[idx].scrollIntoView({block:'nearest',inline:'nearest'})
el('h2').textContent=(idx+1)+' / '+data.length+'　'+p.title
el('#note').textContent=p.note||'同一套 Django 测试数据 · 中文浅色模式'
el('#old').hidden=p.paths.length<3
if(mode===2&&p.paths.length<3)mode=0
;['#pair','#overlay','#old'].forEach((b,i)=>el(b).classList.toggle('selected',i===mode))
const fig=(title,src,over='')=>'<figure><figcaption>'+title+'</figcaption><a target="_blank" href="'+src+'"><img alt="'+title+'" src="'+src+'">'+(over?'<img class="over" alt="Android" src="'+over+'">':'')+'</a></figure>'
const [ios,droid,before]=p.paths
el('#images').innerHTML=mode===1?fig('iOS × Android',ios,droid):fig('iOS',ios)+(mode===2?fig('Android · 改前',before):'')+fig('Android · 本轮',droid)
el('#slider').hidden=mode!==1
if(mode===1)el('.over').style.opacity=el('input').value/100
}
const step=n=>location.hash=data[(idx+n+data.length)%data.length].id
el('#prev').onclick=()=>step(-1)
el('#next').onclick=()=>step(1)
el('input').oninput=()=>el('.over').style.opacity=el('input').value/100
;['#pair','#overlay','#old'].forEach((b,i)=>el(b).onclick=()=>{mode=i;draw()})
addEventListener('hashchange',draw)
addEventListener('keydown',e=>{if(e.target.tagName!=='INPUT'){if(e.key==='ArrowLeft')step(-1);if(e.key==='ArrowRight')step(1)}})
draw()
</script></html>"""
(root/"index.html").write_text(html.replace("__DATA__",json.dumps(rows,ensure_ascii=False)),encoding="utf-8")
print(len(rows),"screen pairs")
