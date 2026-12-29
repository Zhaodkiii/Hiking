import {spawn} from 'node:child_process'
import fs from 'node:fs'
import {pathToFileURL} from 'node:url'
let p=spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',['--headless','--disable-gpu','--hide-scrollbars','--no-first-run','--disable-background-networking','--user-data-dir=/tmp/OnTrailArtV1','--remote-debugging-port=0','about:blank'])
let url=await new Promise(res=>p.stderr.on('data',x=>{let m=x.toString().match(/DevTools listening on ws:\/\/([^/]+)/);if(m)res(m[1])}))
try{
let page=(await(await fetch('http://'+url+'/json/list')).json()).find(x=>x.type=='page')
let ws=new WebSocket(page.webSocketDebuggerUrl),seq=0,cb={}
await new Promise(r=>ws.onopen=r)
ws.onmessage=e=>{let m=JSON.parse(e.data);if(m.id)cb[m.id](m.result)}
function c(method,params={}){return new Promise(r=>{cb[++seq]=r;ws.send(JSON.stringify({method,params,id:seq}))})}
for(let f of process.argv.slice(2)){
let [lang,n]=f.split('-'), cap=n.startsWith('v'),w=cap?886:1320,h=cap?1920:2868
await c('Emulation.setDeviceMetricsOverride',{width:w,height:h,deviceScaleFactor:1,mobile:false})
if(cap)await c('Emulation.setDefaultBackgroundColorOverride',{color:{r:0,g:0,b:0,a:0}})
await c('Page.navigate',{url:pathToFileURL('art.html').href+'?'+f})
await new Promise(r=>setTimeout(r,330))
let check=await c('Runtime.evaluate',{expression:'Promise.all([...document.images].map(im=>im.decode())).then(()=>document.fonts.ready).then(()=>document.body.innerText)',awaitPromise:true})
if(check.exceptionDetails)throw Error('image failure '+f)
let img=await c('Page.captureScreenshot',{format:'png',fromSurface:true})
fs.mkdirSync(lang+'/final',{recursive:true})
fs.writeFileSync(lang+(cap?'/':'/final/0')+n+'.png',Buffer.from(img.data,'base64'));console.log(f)
}
ws.close()
}finally{p.kill()}
