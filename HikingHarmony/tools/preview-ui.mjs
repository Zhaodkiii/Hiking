// The UI is rendered by the SDK Previewer. Only the JPEG and pointer coordinates
// travel between this loopback-only viewer and the Previewer command pipe.
import { createServer } from 'node:http'

const html = `<!doctype html><html lang="zh-CN"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>在路上 · ArkUI 本地预览</title>
<style>
body {margin:0;background:#eff3f0;color:#214537;font:14px system-ui;
display:grid;place-content:center;justify-items:center;gap:12px;min-height:100dvh}
h1 {font-size:16px;margin:0} small {color:#526d61}
img {width:min(94vw,calc((100dvh - 95px)*402/874),440px);aspect-ratio:402/874;
background:white;border-radius:25px;box-shadow:0 8px 32px #264b401c;touch-action:none;user-select:none}
</style>
<h1>在路上 · ArkUI 本地预览</h1>
<img  alt="正在连接本机预览器" draggable="false">
<small>点击或拖动屏幕操作 · Django 测试账号 · 无系统硬件</small>
<script>
const img=document.querySelector('img')
async function paint(){
 let revision=0
 for(;;){
  try{
   const response=await fetch('/frame/'+revision)
   if(response.status===204)continue
   if(!response.ok)throw new Error('Disconnected')
   revision=response.headers.get('X-Revision')
   const prev=img.src
   img.src=URL.createObjectURL(await response.blob())
   if(prev)URL.revokeObjectURL(prev)
   await img.decode()
  }catch{revision=0;await new Promise(done=>setTimeout(done,900))}
 }
}
paint()
let active=null,queue=Promise.resolve()
function send(action,e) {
 const r=img.getBoundingClientRect()
 const x=Math.max(0,Math.min(1205,Math.round((e.clientX-r.left)*1206/r.width)))
 const y=Math.max(0,Math.min(2621,Math.round((e.clientY-r.top)*2622/r.height)))
 queue=queue.then(()=>fetch('/'+action+'/'+x+'/'+y,{method:'POST'})).catch(()=>{})
}
img.onpointerdown=e=>{if(active!==null)return;active=e.pointerId;img.setPointerCapture(active);send('Press',e)}
img.onpointermove=e=>{if(e.pointerId===active)send('Move',e)}
img.onpointerup=img.onpointercancel=img.onlostpointercapture=e=>{
 if(e.pointerId===active){active=null;send('Release',e)}
}
</script></html>`

export async function startViewer(dispatch) {
  const host='127.0.0.1:18292'
  let latest,revision=0
  const viewers=new Set()
  function writeFrame(res) {
    viewers.delete(res)
    res.writeHead(200,{'Content-Type':'image/jpeg','X-Revision':revision}).end(latest)
  }
  const server=createServer((req,res)=>{
    res.setHeader('Cache-Control','no-store')
    res.setHeader('Cross-Origin-Resource-Policy','same-origin')
    res.setHeader('Content-Security-Policy',"default-src 'self'; img-src blob:; style-src 'unsafe-inline'; script-src 'unsafe-inline'; frame-ancestors 'none'")
    if(req.headers.host!==host || (req.url!=='/' && req.headers['sec-fetch-site'] && !['none','same-origin'].includes(req.headers['sec-fetch-site']))) {
      return res.writeHead(403).end()
    }
    if(req.method==='GET' && req.url==='/')return res.writeHead(200,{'Content-Type':'text/html; charset=utf-8'}).end(html)
    const frame=req.url.match(/^\/frame\/(\d+)$/)
    if(req.method==='GET' && frame){
      if(latest && +frame[1]!==revision)return writeFrame(res)
      viewers.add(res)
      const timeout=setTimeout(()=>res.writeHead(204).end(),15000)
      res.on('close',()=>{clearTimeout(timeout);viewers.delete(res)})
      return
    }
    const match=req.url.match(/^\/(Press|Move|Release)\/(\d{1,4})\/(\d{1,4})$/)
    if(req.method==='POST' && req.headers.origin==='http://'+host && match && +match[2]<1206 && +match[3]<2622){
      dispatch({version:'1.0.1',type:'action',command:'Mouse'+match[1],args:{x:+match[2],y:+match[3]}})
      return res.writeHead(204).end()
    }
    res.writeHead(404).end()
  })
  await new Promise((done,fail)=>server.once('error',fail).listen(18292,'127.0.0.1',done))
  console.log('ArkUI Previewer http://'+host+'/')
  return {
    render(data){ latest=data; revision++; viewers.forEach(writeFrame) },
    close(){ server.close(); server.closeAllConnections() }
  }
}
