import { startViewer } from './preview-ui.mjs'
import { randomUUID } from "node:crypto"
// Render the real ArkUI component tree in a separate SDK Previewer build.
// The preview uses a memory session, host UUIDs and scripted navigation. Login hits local Django.
import { readFileSync, writeFileSync, cpSync, mkdirSync, mkdtempSync, symlinkSync, existsSync, renameSync } from 'node:fs'
import { execFileSync, spawn } from 'node:child_process'
import { createServer } from 'node:net'
import { join, basename, resolve } from 'node:path'
import { homedir } from 'node:os'
import { setTimeout as sleep } from 'node:timers/promises'
import assert from 'node:assert/strict'
import { fileURLToPath } from 'node:url'
process.chdir(fileURLToPath(new URL('..',import.meta.url)))
const pid=execFileSync('lsof',['-nP','-t','-iTCP:18291','-sTCP:LISTEN'],{encoding:'utf8'}).trim().split('\n')[0]
assert.match(execFileSync('ps',['-p',pid,'-o','command='],{encoding:'utf8'}),/demo_server\.py --fixtures(?:\s|$)/)
const p = (await (await fetch('http://127.0.0.1:18291/api/v1/hiking/routes/?explore=true&limit=1')).json()).data.items[0]
for (const id of [p.id,p.destination_id]) assert.match(id,/^[a-f0-9-]{36}$/i)
const live = process.argv[2] === '--interactive'
const base = resolve(live ? 'build/interactive' : 'build/qa')
const output=resolve('build/parity/harmony')
mkdirSync(output,{recursive:true})
mkdirSync(base,{recursive:true})
for (const f of ['entry/src','entry/build-profile.json5','entry/oh-package.json5','entry/hvigorfile.ts','AppScope','hvigor','tools/build-open.sh','build-profile.json5','hvigorfile.ts','oh-package.json5']) {
  cpSync(f,join(base,f),{recursive:true,filter:path=>basename(path)!=='hiking-map-local.json'})
}
function edit(name,patch) {
  const f=join(base,'entry/src/main/ets',name+'.ets')
  const original=readFileSync(f,'utf8')
  const next=patch(original)
  assert.notEqual(next,original,name)
  writeFileSync(f,next)
}
edit('core/Api',s=>{
  assert.match(s,/const ROOT = 'http:\/\/127\.0\.0\.1:18291\/api\/v1\/'/)
  return s.slice(0,s.indexOf('  async init()'))+
  '  async init():Promise<void> { if (!this.install.device_id) this.install.device_id = ' + JSON.stringify(randomUUID()) + ' }\n'+
  '  private save(session: SessionData):void { this.install.session = session }\n'+s.slice(s.indexOf('  async sendCode('))
})
// The desktop SDK mock for util.generateRandomUUID() does not return a UUID.
// Provide fresh RFC 4122 request identifiers from the host for this capture only.
for (const unit of ['core/Api','social/Common']) {
  const uuids=Array.from({length:300},()=>randomUUID())
  edit(unit,s=>s.replaceAll('util.generateRandomUUID()','qaId()') +
    '\nconst qaIds:string[] = '+JSON.stringify(uuids)+'\nfunction qaId():string { return qaIds.pop() as string }\n')
}
const pages = {
  home:'home',profile:'profile', messages:'social', settings:'settings', location:'location',privacy:'privacy',
  storage:'storage',notification:'notification',cloud:'cloud',offline:'offline', record:'recording',
  identity:'login',login:'login',phone:'login',otp:'login',
  'new-home':'home', 'member-profile':'profile',monthly:'profile',awards:'profile',recent:'profile',
  edit:'edit',wardrobe:'wardrobe',appearance:'wardrobe',equipment:'wardrobe',skills:'wardrobe',
  'member-settings':'settings','member-identity':'identity','member-cloud':'cloud','member-notification':'notification',
  inbox:'social',private:'chat',attach:'chat',teams:'teams',plans:'plans','new-team':'newPlan',
  favorites:'favorites',history:'history',wugong:'place',detail:'route',live:'live','record-active':'recording'
}
const wanted = live ? ['new-home'] : process.argv.slice(2)
const keys = Object.keys(pages).filter(k => !wanted.length || wanted.includes(k))
assert.ok(keys.length)
const marker = "AppStorage.get<string>('screen')"
if(!live) {
// Exercise the active drawer without starting a real background location task.
// Only the isolated screenshot copy receives a fixed clock and empty trail.
edit('recording/Recording',s=>s.replace('    this.owner = api.userId',`    this.owner = api.userId
    if (${marker} === 'record-active') {
      this.active = true
      this.draft = true
      this.elapsedMs = 5093000
      this.up = '—'
      this.panel = 96
      return
    }`))
edit('profile/Profile',s=>s.replace('this.load()','this.monthly = '+marker+" === 'monthly'\n    this.awards = "+marker+" === 'awards'\n    if ("+marker+" === 'recent') setTimeout(():void => { this.listScroller.scrollEdge(Edge.Bottom) },450)\n    this.load()"))
edit('profile/Wardrobe',s=>s.replace('this.look = readLook','this.tab = Math.max(0,[\'wardrobe\',\'appearance\',\'equipment\',\'skills\'].indexOf('+marker+" || ''))\n    this.look = readLook"))
edit('social/Conversation',s=>s.replace('this.owner = api.userId',"this.attachmentsOpen = "+marker+" === 'attach'\n    this.owner = api.userId"))
edit('auth/Login',s=>s.replace('  aboutToAppear():void {',`  aboutToAppear():void {
    const shot = ${marker}
    this.policy = shot === 'identity'
    this.accepted = !this.policy
    if (shot === 'phone') this.step = 1
    if (shot === 'otp') { this.input='13800000000';this.step=2;this.waiting=59;this.sent=true }
  }
  private originalInit():void {`))
}
const member=Object.keys(pages).indexOf('new-home')
let logged=false
let schedule=''
for (const key of keys) {
  if (!logged && Object.keys(pages).indexOf(key)>=member) {
    logged=true
    schedule+=`
    const otp = JSON.parse(await api.sendCode('phone','+8613800000000')) as LoginCode
    await api.login('phone','+8613800000000',otp.otp_id,'135790')
    const inbox = JSON.parse(await api.get('hiking/map-chat/inbox/?limit=50&folder=main')) as Rooms
    direct = inbox.items.find((v:RoomInfo) => v.type==='direct')?.room_id ?? ''
    console.info('QA_AUTHENTICATED')
    await refreshTabs()
`
  }
  const param=pages[key]==='chat'?'direct':JSON.stringify(key==='detail'?p.id:['wugong','live','new-team'].includes(key)?p.destination_id:'')
  if(!live) schedule+='    await this.frame('+JSON.stringify(key)+','+JSON.stringify(pages[key])+','+param+')\n'
}
edit('pages/Index',s=>s.slice(0,s.indexOf('  async aboutToAppear()')).replace('class Page {',`
interface LoginCode { otp_id:string }
interface RoomInfo { type:string, room_id:string }
interface Rooms { items:RoomInfo[] }
class Page {`)+`
  private async pauseQA(ms:number):Promise<void> { return new Promise<void>((done)=>{setTimeout(done,ms)}) }
  private async frame(key:string,route:string,target:string):Promise<void> {
    this.modal = false
    await this.pauseQA(100)
    AppStorage.setOrCreate('screen',key)
    console.info('QA_FRAME_'+key+'!')
    this.open(route,target)
    await this.pauseQA(["home","new-home","wugong","detail","live","record","record-active"].includes(key) ? 2600 : 1200)
    console.info('QA_STOP!')
  }
  async aboutToAppear(): Promise<void> {
    let direct = ''
    await api.init()
    this.ready = true
    await this.pauseQA(800)
    try {
${schedule}
    } catch(e) { console.error('QA_ERROR '+ (e as Error).message) }
    finally {
      ${live ? '' : "if(api.token) await api.logout()\n      console.info('QA_END!')"}
    }
  }
`+s.slice(s.indexOf('  onPageHide()')))
const build=spawn('bash',['tools/build-open.sh'],{cwd:base,stdio:['ignore','pipe','pipe']})
let log=''
for (const stream of [build.stdout,build.stderr]) stream.on('data',b=>{log+=b})
const code=await new Promise(done=>build.on('close',done))
writeFileSync(join(base,'build.log'),log)
if(code!==0) throw Error(log.slice(-1600))
const tmp=mkdtempSync('/tmp/ontrail-preview-')
const pipe=basename(tmp)+'/ui'
let commands
const server=createServer(socket=>{commands=socket;socket.on('error',()=>{});socket.resume()})
await new Promise(done=>server.listen('/tmp/'+pipe+'_commandPipe',done))
const P=join(process.env.OHOS_BASE_SDK_HOME || join(homedir(),'Library/Huawei/OpenHarmony'),'20/previewer/common/bin')
const work=join(tmp,'bin')
mkdirSync(work)
symlinkSync(resolve(P,'../resources'),join(tmp,'resources'))
for (const f of ['fonts','fontconfig.json','fontconfig_ohos.json','module','icudt72l.dat']) {
  symlinkSync(join(P,f),join(work,f))
}
const D=join(base,'build/openharmony/entry/build/default/intermediates')
const port=live ? 43920 : 43919
const args=['-s',pipe,'-j',D+'/loader_out/default/ets','-n','entry','-device','phone','-shape','rect','-sd','480',
  '-or','1206','2622','-cr','1206','2622','-f',D+'/res/default/module.json','-av','ACE_2_0','-url','pages/Index',
  '-pages','main_pages','-arp',D+'/res/default','-pm','Stage','-l','zh_CN','-cm','light','-o','portrait','-lws',String(port),
  '-ljPath',D+'/loader/default/loader.json']
const preview=spawn(join(P,'Previewer'),args,{cwd:work,env:{...process.env,DYLD_LIBRARY_PATH:P}})
let frame='',last=null,ended=false,authenticated=false
const shots = new Set()
const handle = line=>{
  const match=line.match(/QA_FRAME_([a-z-]+)!/)
  if(match && keys.includes(match[1])) {frame=match[1];last=null}
  if(line.includes('QA_AUTHENTICATED')) {authenticated=true;console.log('PASS Native phone login + authenticated inbox')}
  if(line.includes('QA_STOP!') && frame) {
    if(last) {
      const path=join(output,frame+'.jpg')
      writeFileSync(path+'.tmp',last)
      renameSync(path+'.tmp',path)
      shots.add(frame)
      console.log(frame,last.length)
    }
    frame='';last=null
  }
  if(line.includes('QA_END!')) ended=true
  if(line.includes('QA_ERROR')||line.includes('Error message:')) console.warn(frame,line.slice(-180))
}
for(const stream of [preview.stdout,preview.stderr]){
  let tail=''
  stream.on('data',b=>{const rows=(tail+b).split('\n');tail=rows.pop().slice(-1000);rows.forEach(handle)})
}
preview.on('exit',()=>ended=true)
let socket,viewer
try {
  if(live) {
    viewer=await startViewer(message=>commands?.write(JSON.stringify(message)+'\0'))
    for(const sig of ['SIGINT','SIGTERM'])process.once(sig,()=>{ended=true})
  }
  await sleep(400)
  for(let i=0;i<20 && !ended;i++) {
    socket=new WebSocket('ws://127.0.0.1:'+port,'ws')
    socket.binaryType='arraybuffer'
    socket.onmessage=e=>{
      if((!live && !frame) || typeof e.data==='string')return
      const data=Buffer.from(e.data), at=data.indexOf(Buffer.from([255,216,255]))
      if(at>=0){ last=data.subarray(at);viewer?.render(last) }
    }
    if(await new Promise(done=>{socket.onopen=()=>done(true);socket.onerror=()=>done(false)})) break
    await sleep(150)
  }
  if(live)socket.onclose=()=>{ended=true}
  const limit=live ? Infinity : Date.now()+keys.length*1800+30000
  while(!ended && Date.now()<limit)await sleep(120)
} finally {
  viewer?.close()
  socket?.close()
  if(preview.exitCode===null)preview.kill('SIGKILL')
  server.close()
}
if(logged)assert.ok(authenticated,'Login failed')
if(!live)assert.deepEqual(keys.filter(k=>!shots.has(k)),[],'Missing rendered frames')
