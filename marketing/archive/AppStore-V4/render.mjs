import {spawn} from 'node:child_process'
import fs from 'node:fs'
import {pathToFileURL} from 'node:url'
let p=spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',['--allow-file-access-from-files','--disable-component-update','--disk-cache-size=1000000','--headless','--disable-gpu','--hide-scrollbars','--no-first-run','--disable-background-networking','--user-data-dir=/tmp/OnTrailArtV4','--remote-debugging-port=0','about:blank'])
let url=await new Promise(res=>p.stderr.on('data',x=>{let m=x.toString().match(/DevTools listening on ws:\/\/([^/]+)/);if(m)res(m[1])}))
try{
let page=(await(await fetch('http://'+url+'/json/list')).json()).find(x=>x.type=='page')
let ws=new WebSocket(page.webSocketDebuggerUrl),seq=0,cb={}
await new Promise(r=>ws.onopen=r)
ws.onmessage=e=>{let m=JSON.parse(e.data);if(m.id)cb[m.id](m.result)}
function c(method,params={}){return new Promise(r=>{cb[++seq]=r;ws.send(JSON.stringify({method,params,id:seq}))})}
await c('Page.navigate',{url:pathToFileURL('art.html').href})
await new Promise(r=>setTimeout(r,550))
async function ev(expression){let a=await c('Runtime.evaluate',{expression,awaitPromise:true,returnByValue:true});if(a.exceptionDetails)throw Error(a.exceptionDetails.exception?.description||a.exceptionDetails.text);return a.result.value}
for(let lang of process.argv.slice(2)){
await ev("load('"+lang+"')")
for(let i=1;i<=11;i++){
 let img=await ev('draw('+i+')')
 fs.writeFileSync(lang+'/'+(i<=8?'final/0'+i:'bg'+(i-8))+'.png',Buffer.from(img,'base64'))
}
}
ws.close()
}finally{p.kill();p.unref();p.stderr.destroy();p.stdout.destroy();p.stdin.destroy()}
