"""Compare local iOS, Android and HarmonyOS captures with a Previewer fallback."""
import argparse
import ast
import json
import os
from pathlib import Path
import shutil
import subprocess
from datetime import datetime

base = Path(__file__).resolve().parents[1]
parent = base.parent / "HikingAndroid"
root = base / 'build/parity'
root.mkdir(parents=True, exist_ok=True)
data = ast.parse((parent/'tools/parity_report.py').read_text())
labels = [row for item in data.body if isinstance(item, ast.Assign) and
          getattr(item.targets[0], 'id', '') in ('pages','extra') for row in ast.literal_eval(item.value)]
labels.extend([('武功山','live','现场地图'), ('记录','record-active','记录中 · 收起面板')])
parser = argparse.ArgumentParser()
parser.add_argument('--capture-current', choices=[s for _,s,_ in labels],
                    help='Capture the currently displayed page on each selected simulator or device')
parser.add_argument('--platform', choices=['ios','android','harmony','all'],default='all')
args = parser.parse_args()

def capture(slug):
    platforms = ['ios','android','harmony'] if args.platform == 'all' else [args.platform]
    for which in platforms:
        target = root/which/(slug+'.png')
        target.parent.mkdir(exist_ok=True)
        temp = target.with_suffix('.new.png')
        if which=='ios':
            subprocess.run(['xcrun','simctl','io',os.getenv('IOS_UDID','booted'),'screenshot',str(temp)],check=True)
        elif which=='android':
            adb = shutil.which('adb') or str(Path.home()/'Library/Android/sdk/platform-tools/adb')
            temp.write_bytes(subprocess.check_output([adb,'exec-out','screencap','-p']))
        else:
            hdc = shutil.which('hdc') or str(Path.home()/'Library/Huawei/OpenHarmony/20/toolchains/hdc')
            from PIL import Image
            # HarmonyOS 6.0 snapshot_display requires a JPEG suffix.
            device = os.getenv('HIKING_HDC_TARGET')
            client = [hdc, '-t',device] if device else [hdc]
            remote = '/data/local/tmp/ontrail-'+str(os.getpid())+'.jpeg'
            jpeg = temp.with_suffix('.jpeg')
            try:
                subprocess.run(client+['shell','snapshot_display','-f',remote],check=True)
                subprocess.run(client+['file','recv',remote,str(jpeg)],check=True)
                with Image.open(jpeg) as frame:
                    frame.save(temp, 'PNG')
            finally:
                subprocess.run(client+['shell','rm','-f',remote],check=False)
                jpeg.unlink(missing_ok=True)
        if not temp.read_bytes().startswith(b'\x89PNG'): raise ValueError('Invalid capture: '+which)
        temp.replace(target)
if args.capture_current:
    capture(args.capture_current)

rows = []
for group,slug,title in labels:
    paths, sources = [], []
    for which in ('ios','android','harmony'):
        file = root/which/(slug+'.png')
        source = '设备截图'
        archive=base.parent/'captures/ios/legacy/地点详情与现场地图/12-全部线路.png'
        ux=parent/'build/verified-explore'/('ux-'+{'new-home':'home','live':'routes'}.get(slug,'')+'.png')
        if not file.is_file() and which=='ios' and slug=='live' and archive.is_file():
            file=archive
            source='iOS 历史版本 · 弹幕位置已改'
        if not file.is_file() and which=='android' and slug in ('new-home','live') and ux.is_file():
            file=ux
            source='Android 体验包 · 原生底图'
        if not file.is_file():
            if which=='harmony':
                file = root/which/(slug+'.jpg')
                source = 'OpenHarmony 预览器' + (' · 固定计时，无定位' if slug == 'record-active' else '')
            else:
                file = parent/'build/parity'/which/(('ontrail-' if which=='ios' else '')+slug+'.png')
                source = '既有模拟器截图'
        paths.append(os.path.relpath(file,root) if file.is_file() else '')
        sources.append(source+' · '+datetime.fromtimestamp(file.stat().st_mtime).strftime('%m/%d %H:%M') if file.is_file() else '缺少截图')
    rows.append(dict(slug=slug,title=title,group=group,paths=paths,sources=sources))
print('三端齐备', sum(all(row['paths']) for row in rows),'组，鸿蒙',sum(bool(row['paths'][2]) for row in rows),'页')
(root/'manifest.json').write_text(json.dumps(rows,ensure_ascii=False,indent=2))
(root/'index.html').write_text("""<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>在路上 · 三端界面核对</title>
<style>
*{box-sizing:border-box}body{margin:0;background:#f2f5f2;color:#172e28;font:14px system-ui;display:grid;grid-template-columns:212px 1fr;height:100dvh}
nav{overflow:auto;padding:22px 12px;background:white;border-right:1px solid #dfe6e1}h1{margin:0 0 12px;font-size:21px}nav h1{padding:0 10px}small,p{color:#64756f}
nav h3{color:#66877c;font-size:12px;margin:19px 10px 6px}a{color:inherit;text-decoration:none;display:block;padding:8px 10px;border-radius:8px}
a:hover{background:#eef4f1}a.on{background:#0a5744;color:white}main{display:flex;flex-direction:column;min-width:0;padding:20px 3vw;overflow:auto}header,.controls{display:flex;align-items:center;gap:12px;flex-wrap:wrap}
header{justify-content:space-between}button{background:white;border:1px solid #cadad3;border-radius:24px;padding:9px 15px;font:inherit;color:#005841;cursor:pointer}
button.on{background:#163e31;color:white}input{accent-color:#00664c}#panes{display:flex;justify-content:center;gap:2vw;flex:1;position:relative;min-height:480px}
figure{margin:0;text-align:center;display:flex;flex-direction:column;align-items:center;gap:9px;min-width:0;flex:1}
figcaption{font-size:16px;font-weight:600}figure img{display:block;width:100%;height:100%;object-fit:contain;min-height:0;flex:1;cursor:zoom-in}
.overlay figure{position:absolute;inset:0}.overlay figcaption,.overlay small{visibility:hidden}.overlay figure:nth-child(2){display:none}
.overlay figure:first-child img{opacity:1}dialog{padding:0;border:0;max-height:94vh;border-radius:14px}dialog img{display:block;width:min(94vw,600px)}dialog::backdrop{background:#001c16ba}
@media(max-width:780px){body{grid-template-columns:1fr;grid-template-rows:58px 1fr}nav{display:flex;white-space:nowrap;padding:10px}nav h3,nav h1{display:none}main{padding:12px}#panes{min-height:280px}small{font-size:10px}}
</style>
<nav><h1>在路上</h1><div id="links" style="display:contents"></div></nav>
<main><header><h1 id="title"></h1><a href="interactions/index.html" id="actions" hidden>操作对照 ↗</a><div class="controls"><button id="pair">三端并排</button><button id="mix">iOS 与鸿蒙叠加</button><input type="range" min="0" max="100" value="55" aria-label="鸿蒙透明度" id="opacity" hidden></div></header>
<p id="note"></p><div id="panes"></div><p>左右方向键切换页面 · 点击图片查看大图。各端采集时间、系统权限与账号状态可能不同。预览器使用内存凭据。手机模拟器使用本地 3D 渲染，桌面预览器使用静态缩略图。</p></main>
<dialog><img alt="页面原图"></dialog><script>
const rows=DATA, $=s=>document.querySelector(s), panes=$('#panes')
if (HAS_ACTIONS) $('#actions').removeAttribute('hidden')
else $('#actions').remove()
let category='',idx=0,overlay=false
for(const r of rows){
 if(category!==r.group){category=r.group;$('#links').insertAdjacentHTML('beforeend','<h3>'+category+'</h3>')}
 const link=document.createElement('a');link.href='#'+r.slug;link.textContent=r.title;$('#links').append(link)
}
function select(){
 idx=Math.max(0,rows.findIndex(r=>r.slug===location.hash.slice(1)))
 const r=rows[idx]
 document.querySelectorAll('nav a').forEach((a,i)=>a.classList.toggle('on',i===idx))
 $('a.on').scrollIntoView({block:'nearest',inline:'nearest'})
 $('#title').textContent=r.title
 $('#note').textContent=(idx+1)+' / '+rows.length+'　'+r.group+'　'+(r.paths.every(Boolean)?'已采集三端画面，待逐项验收':'仅展示已有画面')
 panes.replaceChildren()
 r.paths.forEach((path,i)=>{
  const f=document.createElement('figure');f.innerHTML='<figcaption>'+['iOS','Android','鸿蒙'][i]+'</figcaption><small>'+r.sources[i]+'</small>'
  if(path){const img=new Image();img.src=path;img.alt=r.title;img.onclick=()=>{$('dialog img').src=path;$('dialog').showModal()};f.append(img)}
  panes.append(f)
 });mode(overlay)
}
function mode(m){overlay=m;panes.classList.toggle('overlay',m);$('#pair').classList.toggle('on',!m);$('#mix').classList.toggle('on',m);$('#opacity').hidden=!m;panes.lastElementChild.style.opacity=m?$('#opacity').value/100:1}
$('#pair').onclick=()=>mode(false);$('#mix').onclick=()=>mode(true);$('#opacity').oninput=()=>mode(true);$('dialog').onclick=()=>$('dialog').close()
onhashchange=select;onkeydown=e=>{if(!e.target.matches('input')&&['ArrowLeft','ArrowRight'].includes(e.key))location.hash=rows[(idx+(e.key==='ArrowLeft'?-1:1)+rows.length)%rows.length].slug};select()
</script></html>""".replace('HAS_ACTIONS',json.dumps((root/'interactions/index.html').is_file())).replace('const rows=DATA','const rows='+json.dumps(rows,ensure_ascii=False)))
