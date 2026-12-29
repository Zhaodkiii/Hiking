import {spawn} from 'node:child_process'
import fs from 'node:fs'
import {pathToFileURL} from 'node:url'
let p=spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',['--allow-file-access-from-files','--disable-component-update','--disk-cache-size=1000000','--headless','--disable-gpu','--hide-scrollbars','--no-first-run','--disable-background-networking','--user-data-dir=/tmp/OnTrailArtV2','--remote-debugging-port=0','about:blank'])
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
async function ev(expression){let a=await c('Runtime.evaluate',{expression,awaitPromise:true,returnByValue:true});if(a.exceptionDetails)throw Error(a.exceptionDetails.exception?.description||a.exceptionDetails.text);return a.result.value}
await ev("ready")
fs.mkdirSync(lang+'/final',{recursive:true})
if(n=='count'){fs.writeFileSync(lang+'/count.png',Buffer.from(await ev("copy[2][1]='数万条线路';copy[2][2]='从附近挑一条';copy[2][4]='Tens of thousands';copy[2][5]='of trails to explore.';still(2)"),'base64'))}else if(!cap){
for(let i=1;i<=6;i++)fs.writeFileSync(lang+'/final/0'+i+'.png',Buffer.from(await ev('still('+i+')'),'base64'))
}else{
let ff=spawn('ffmpeg',('-y -v error -f image2pipe -framerate 30 -vcodec mjpeg -i - -an -c:v libx264 -threads 4 -preset veryfast -pix_fmt yuv420p -crf 18 -maxrate 10M -bufsize 20M -movflags +faststart '+lang+'/final/00-OnTrail.mp4').split(' '),{stdio:['pipe','ignore','inherit']})
for(let j=0;j<660;j++){
let frame=Buffer.from(await ev('movie('+j+'/30)'),'base64')
if(!ff.stdin.write(frame))await new Promise(r=>ff.stdin.once('drain',r))
if(j%120===0)console.log(lang,j)
}
ff.stdin.end();await new Promise(r=>ff.on('close',r))
}
}
ws.close()
}finally{p.kill();p.unref();p.stderr.destroy();p.stdout.destroy();p.stdin.destroy()}
