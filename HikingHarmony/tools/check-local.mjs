// Run the client protocol and algorithms directly, with no process-wide credentials or real SMS.
import assert from 'node:assert/strict'
import { stripTypeScriptTypes } from 'node:module'
import { readFileSync } from 'node:fs'
import { randomUUID } from 'node:crypto'
import { execFileSync } from 'node:child_process'
const load = async name => {
  const source = readFileSync(new URL('../entry/src/main/ets/' + name + '.ets', import.meta.url), 'utf8')
  return import('data:text/javascript;base64,' + Buffer.from(stripTypeScriptTypes(source)).toString('base64'))
}
const { decode, Installation, otpBody, BUNDLE } = await load('core/Protocol')
assert.equal(decode(204,''),'{}')
assert.deepEqual(JSON.parse(decode(200,'{"data":[1,2]}')), {items:[1,2]})
assert.throws(()=>decode(401,'{"error":{"message":"denied"}}'), /denied/)
const { Crop } = await load('profile/Crop')
for (const [width,height] of [[600,800],[4032,3024],[1024,1024]]) {
  for (const zoom of [1,1.5,4,8]) {
    for (const dx of [-5000,0,5000]) {
      const crop = new Crop(width,height,zoom,dx,-dx,268)
      assert.equal(crop.side, Math.round(Math.min(width,height)/Math.min(zoom,4)))
      assert.ok(crop.x >= 0 && crop.y >= 0 && crop.x+crop.side <= width && crop.y+crop.side <= height)
      assert.equal(crop.output,Math.min(1024,width,height))
    }
  }
}
console.log('PASS avatar crop bounds, 36 inputs')
const { Point, distance } = await load('recording/Track')
assert.ok(Math.abs(distance(new Point(0,0,0), new Point(0,1,1000)) - 111195.08) < 0.1)
console.log('PASS protocol, WGS84 distance')
const pid = execFileSync('lsof',['-nP','-t','-iTCP:18291','-sTCP:LISTEN'],{encoding:'utf8'}).trim().split('\n')[0]
assert.match(execFileSync('ps',['-p',pid,'-o','command='],{encoding:'utf8'}), /demo_server\.py --fixtures(?:\s|$)/)
const root = 'http://127.0.0.1:18291/api/v1/'
let token = ''
async function call(path, body) {
  const headers = { 'Content-Type':'application/json','X-Request-ID':randomUUID(),'Idempotency-Key':randomUUID() }
  if (token) headers.Authorization = 'Bearer ' + token
  const response = await fetch(root+path,{method:body?'POST':'GET',body,headers,redirect:'error'})
  const result = JSON.parse(decode(response.status,await response.text()))
  console.log('PASS', response.status, path.split('?')[0],Object.keys(result).join(','))
  return result
}
const install = new Installation()
install.device_id = randomUUID()
const target = '+8613800000001'
const otp = await call('otp/phone/request/',otpBody(install,'phone',target))
const s = await call('otp/phone/verify/',otpBody(install,'phone',target,otp.otp_id,'135790'))
assert.ok(s.access_token && s.user_id && s.refresh_token)
token = s.access_token
const identity = { device_id:install.device_id, bundle_id:BUNDLE }
try {
  await call('device/register/', JSON.stringify({...identity,platform:'harmonyos',app_version:'1.6.3'}))
  const p = await call('hiking/me/profile/')
  console.log('Profile fields',Object.keys(p.profile),Object.keys(p.annual))
  const portrait = await call('accounts/me/avatar/')
  assert.equal(typeof portrait.revision, 'string')
  assert.equal(typeof portrait.can_upload, 'boolean')
  await call('hiking/me/favorites/')
  await call('hiking/me/plans/?view=home&scope=created_teams&limit=50')
  await call('accounts/identities/?bundle_id='+BUNDLE)
  const renewed = await call('auth/token/refresh/',JSON.stringify({...identity,refresh_token:s.refresh_token}))
  assert.ok(renewed.access_token)
  token = renewed.access_token
} finally { await call('auth/logout/','{}') }
