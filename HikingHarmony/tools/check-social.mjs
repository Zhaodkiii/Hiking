// Run the same grouping, sorting and socket-origin guards as the ArkUI client.
// Pass --local only for demo_server.py --fixtures on the loopback interface.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import { randomUUID } from 'node:crypto'
import { execFileSync } from 'node:child_process'
const load = async name => {
  const src = readFileSync(new URL('../entry/src/main/ets/' + name + '.ets', import.meta.url), 'utf8')
  return import('data:text/javascript;base64,'+Buffer.from(stripTypeScriptTypes(src)).toString('base64'))
}
const { IM, grouped, upcoming, teamTime, teamAction, teamAttention, canConfirmTeam, teamSummary, socketURL, stamp } = await load('social/Rules')
const now = new Date(2026, 11, 30, 10, 15)
assert.equal(stamp(new Date(2026,11,30,5,6).toISOString(), now), '05:06')
assert.equal(stamp(new Date(2026,11,29).toISOString(), now), '昨天')
assert.equal(stamp(new Date(2026,11,28).toISOString(), now), '周一')
assert.equal(stamp(new Date(2025,11,21).toISOString(), now), '2025/12/21')
assert.equal(stamp('unknown'), '')
const original = { id:'a', mine:false, author:{id:'hiker'}, published_at:now.toISOString(), kind:'text' }
const following = { ...original, id:'b', published_at:new Date(+now+120000).toISOString() }
assert.ok(grouped(original, following, ''))
for(const shift of [{kind:'system'}, {kind:'withdrawn'}, {mine:true}, {identity:'verified'},
  {author:{id:'other'}}, {published_at:new Date(+now+120001).toISOString()}]){
  assert.ok(!grouped(original, {...following,...shift}, ''))
}
assert.ok(!grouped(original, following, 'b'))
const p={visibility:'public',lifecycle:'scheduled',role:'organizer',meet_at:new Date(+now+10000).toISOString()}
const order=upcoming([p,{...p,visibility:'private'},{...p,lifecycle:'draft'},{...p,ends_eta:now.toISOString()},
  {...p,role:'applicant',application_status:'pending'}, {...p,role:'member',application_status:'reconfirm'}],+now)
assert.deepEqual(order.map(x=>x.application_status || 'owner'), ['reconfirm','owner','pending'])
const datePlan={meet_at:'2027-01-01T23:00:00Z',timezone:'Asia/Shanghai'}
assert.equal(teamTime(datePlan,true),'1月2日 星期六')
assert.equal(teamTime(datePlan,false),'7:00')
assert.equal(teamTime({...datePlan,timezone:'America/Los_Angeles'},false),'15:00')
assert.equal(teamTime({...datePlan,timezone:'America/Los_Angeles'},true),'1月1日 星期五')
assert.equal(teamTime({...datePlan,meet_at:'invalid'},true),'')
const confirmable={...p,id:'first',allowed_actions:['confirm']}
assert.ok(canConfirmTeam(confirmable))
assert.equal(teamAction(confirmable),'确认成行')
assert.equal(teamAction({...confirmable,role:'member'}),'查看计划')
assert.equal(teamAction({...confirmable,lifecycle:'confirmed'}),'查看计划')
assert.equal(teamAction({...confirmable,home_attention:'route_unavailable'}),'查看变更')
assert.equal(teamSummary({...p,home_attention:'route_unavailable'}),'线路变更')
const applicant={...confirmable,id:'next',role:'applicant',application_status:'pending'}
assert.equal(teamAttention(applicant),'报名待审核')
assert.equal(teamAction(applicant),'查看申请')
assert.equal(teamAction({...applicant,application_status:'reconfirm'}),'查看变更')
assert.equal(upcoming([confirmable,applicant], +now,'next')[0].id,'next')
assert.equal(upcoming([confirmable,applicant], +now,'expired')[0].id,'first')
console.log('PASS team switching, pending, reconfirmation and organizer controls')
const socket='/ws/v1/hiking/map-chat/'
assert.equal(socketURL('https://example.org/app/api/v1/',socket),'wss://example.org/app'+socket)
assert.equal(socketURL('https://example.org/app/api/v1/','/app'+socket),'wss://example.org/app'+socket)
assert.equal(socketURL('https://example.org/api/v1/','wss://other.org'+socket),'')
assert.equal(socketURL('https://user@other.org/api/v1/',socket),'')
console.log('PASS social dates, chat grouping, team sorting and WebSocket path validation')

// Exercise the route declarations, even when no device or local test server is attached.
const read = file => readFileSync(new URL('../entry/src/main/ets/'+file+'.ets',import.meta.url),'utf8')
const index=read('pages/Index')
const entry=read('social/Social')
const directory=read('social/Directory')
const routeBlock=index.match(/const messages:\s*string\[\]\s*=\s*\[([^\]]+)\]/)?.[1]
assert.ok(routeBlock,'social routes not registered')
const registered=[...routeBlock.matchAll(/['"]([a-zA-Z]+)['"]/g)].map(m=>m[1])
const destination={
  social:'Inbox',requests:'Inbox',chat:'Conversation',teamChat:'Conversation',
  teams:'Teams',team:'Teams',plans:'Teams',findTeams:'Teams',joinTeam:'Teams',
  newPlan:'PlanEditor',editPlan:'PlanEditor',people:'Community',
  notices:'Directory',savedMessages:'Directory',contacts:'Directory',outings:'Directory',
  applications:'Directory',briefing:'Directory',invites:'Directory',blocks:'Directory',
  privacyChat:'Directory',scheduled:'Directory',reportCases:'Directory',
  noticeCenter:'NoticeCenter',roomPolicy:'RoomPolicy'
}
for(const [route,page] of Object.entries(destination)){
  assert.ok(registered.includes(route),route+' not registered')
  assert.ok(entry.includes(page+'({'),page+' not mounted')
  assert.ok((page==='Directory'?directory:entry).includes("'"+route+"'"),route+' lacks handler')
}
assert.ok(index.includes('NoticeSettings({'))
console.log('PASS',Object.keys(destination).length,'social route registrations, screen mounts, notification settings')

if(process.argv.includes('--local')){
  const pid=execFileSync('lsof',['-nt','-iTCP:18291','-sTCP:LISTEN'],{encoding:'utf8'}).trim().split('\n')[0]
  assert.match(execFileSync('ps',['-p',pid,'-o','command='],{encoding:'utf8'}),/demo_server\.py --fixtures(?:\s|$)/)
  const root='http://127.0.0.1:18291/api/v1/'
  const {Installation,decode,otpBody,BUNDLE}=await load('core/Protocol')
  const install=new Installation()
  install.device_id=randomUUID()
  let token=''
  async function call(path,body,method=body?'POST':'GET',headers={}) {
    const res=await fetch(root+path,{method,redirect:'error',
      headers:{'X-Request-ID':randomUUID(),'Idempotency-Key':randomUUID(),'Content-Type':'application/json',
        ...(token?{Authorization:'Bearer '+token}:{}),...headers},body:typeof body==='object'?JSON.stringify(body):body})
    return JSON.parse(decode(res.status,await res.text()))
  }
  const target='+8613800000000'
  const otp=await call('otp/phone/request/',otpBody(install,'phone',target))
  const login=await call('otp/phone/verify/',otpBody(install,'phone',target,otp.otp_id,'135790'))
  assert.ok(login.access_token)
  token=login.access_token
  try {
    await call('device/register/',{bundle_id:BUNDLE,device_id:install.device_id,platform:'harmonyos',app_version:'1.6.3'})
    const inbox=await call(IM+'inbox/?limit=50&folder=main')
    for(const kind of ['destination','team','direct']){
      const thread=inbox.items.find(t=>t.type===kind)
      assert.ok(thread,kind+' thread')
      const base=IM+'rooms/'+thread.room_id+'/'
      const room=await call(base)
      const page=await call(base+'messages/?limit=30')
      assert.equal(page.visibility_revision,room.visibility_revision)
      assert.ok(page.items.length && page.items.every(m=>m.room_id===thread.room_id))
      if(kind==='team') {
        assert.ok(room.actions.includes('schedule'))
        const scheduled=await call(base+'scheduled/',{body:'鸿蒙定时任务回归',time_zone:'Asia/Shanghai',
          send_at:new Date(Date.now()+3600000).toISOString()})
        const done=await call(IM+'me/scheduled/'+scheduled.schedule_id+'/?expected_version='+scheduled.version,undefined,'DELETE')
        assert.equal(done.state,'cancelled')
      }
      if(kind==='direct') {
        const key=randomUUID()
        const payload={client_message_id:key,kind:'text',body:'鸿蒙本地回归 · '+key.slice(0,6)}
        const headers={'Idempotency-Key':key}
        const first=await call(base+'messages/',payload,'POST',headers)
        try {
          const second=await call(base+'messages/',payload,'POST',headers)
          assert.equal(first.message_id,second.message_id)
          const after=await call(base+'messages/?limit=30')
          assert.equal(after.items.filter(m=>m.id===first.message_id).length,1)
        } finally {
          await call(base+'messages/'+first.message_id+'/',undefined,'DELETE')
        }
      }
    }
    console.log('PASS Django inbox, three room types, message idempotency, withdrawal and schedule cancellation')
    const own=await call('hiking/me/plans/?view=home&scope=all&limit=12')
    const plans=upcoming(own.items,Date.now())
    assert.ok(plans.length)
    const team=await call(IM+'plan-live/'+plans[0].id+'/')
    assert.equal(team.plan_id,plans[0].id)
    assert.ok(team.members.length>=2 && team.room_id)
    const lists=['friends/','me/saved/','me/scheduled/','me/contact-settings/','me/blocks/','me/cases/']
    for(const path of lists) await call(IM+path)
    for(const path of ['creators/recommended/','profiles/demo/', 'outings/','me/plan-notifications/',
      'plans/'+plans[0].id+'/applications/','plans/'+plans[0].id+'/briefing/']) await call('hiking/'+path)
    const prefs=await call('notifications/preferences/?scope=room&scope_id='+team.room_id)
    assert.ok(prefs.values.mode)
    console.log('PASS Django social directories, creators, applications, briefing and team room policy')
    const places=await call('hiking/spatial-catalog/?places_only=1')
    const catalog=await call('hiking/spatial-catalog/?destinations='+places.destinations.slice(0,20).map(d=>d.id).join(','))
    assert.ok(catalog.items.some(d=>d.name))
    const settings=await call('notifications/preferences/')
    assert.ok(settings.values?.topics && settings.values?.quiet)
    await call('notifications/preferences/',{changes:{in_app_sound:settings.values.in_app_sound}},'PATCH',
      {'If-Match':'"'+settings.revision+'"'})
    const notices=await call('notifications/sync/',{mode:'bootstrap'})
    assert.ok(Array.isArray(notices.items)&&notices.snapshot)
    const ticket=await call(IM+'realtime-tickets/',{})
    const ws=new WebSocket(socketURL(root,ticket.socket_path))
    try {
      await new Promise((resolve,reject)=>{
        const timer=setTimeout(()=>reject(new Error('WebSocket timeout')),9000)
        ws.onopen=()=>ws.send(JSON.stringify({type:'auth',id:randomUUID(),ticket:ticket.ticket}))
        ws.onmessage=e=>{
          const msg=JSON.parse(e.data)
          if(msg.type==='ready'){clearTimeout(timer);resolve()}
          if(msg.type==='error'){clearTimeout(timer);reject(new Error('Socket authentication failed'))}
        }
        ws.onerror=()=>{clearTimeout(timer);reject(new Error('WebSocket unavailable'))}
      })
    } finally { ws.close() }
    console.log('PASS local team, destination catalog, preference PATCH, notification sync and socket auth')
  } finally {
    await call('auth/logout/',{})
  }
}
