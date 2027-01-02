// Run the client storage algorithm against a bounded, fault-injectable Asset Store.
import assert from 'node:assert/strict'
import { stripTypeScriptTypes } from 'node:module'
import { readFileSync } from 'node:fs'
const src = name => readFileSync(new URL('../entry/src/main/ets/'+name+'.ets',import.meta.url),'utf8').replace(/^import .*$/gm,'')
const load = async source=>import('data:text/javascript;base64,'+Buffer.from(stripTypeScriptTypes(source)).toString('base64'))
const {SessionStore,db,fail}=await load(`
const util={TextEncoder:class {encodeInto(txt){return new TextEncoder().encode(txt)}},TextDecoder:{create:()=>({decodeToString:b=>new TextDecoder().decode(b)})}}
export const db=new Map()
let crash=''
export function fail(key){crash=key}
const key=q=>new TextDecoder().decode(q.get(1))
const asset={Tag:{ALIAS:1,SECRET:2,RETURN_TYPE:3,CONFLICT_RESOLUTION:4},ReturnType:{ALL:2},ConflictResolution:{OVERWRITE:1},ErrorCode:{NOT_FOUND:404},
  querySync(q){if(!db.has(key(q)))throw {code:404};return [new Map([[2,db.get(key(q))]])]},
  addSync(q){if(key(q)===crash || q.get(2).length>1024)throw Error('write failed');db.set(key(q),q.get(2))},
  removeSync(q){db.delete(key(q))}
}
`+src('core/SessionStore'))
const open=()=>new SessionStore('local')
const store=open()
const state={device_id:'fixture',session:{display_name:'',access_token:''}}
assert.equal(store.read(),undefined)
store.save(state)
assert.deepEqual(open().read(),state)
const long={...state,session:{display_name:'山岚'.repeat(330),access_token:'X'.repeat(1500)}}
store.save(long)
assert.deepEqual(open().read(),long)
for(const key of ['OnTrail.session.local.1.1','OnTrail.session.local']) {
  fail(key)
  assert.throws(()=>store.save({...long,device_id:'replacement'}))
  assert.deepEqual(open().read(),long)
}
fail('')
store.save({...long,device_id:'fresh'})
assert.equal(open().read().device_id,'fresh')
assert.equal(open().read().session.display_name,long.session.display_name)
store.save(state)
assert.equal(db.size,1)
assert.deepEqual(open().read(),state)
console.log('PASS Asset Store 1024-byte cap, legacy data, Unicode, rollback, refresh and logout')

const { Session, api, disk }=await load(src('recording/Track')+'\n'+`
export const api={userId:'local'}
export const disk=new Map()
const fs={accessSync:key=>disk.has(key),unlinkSync:key=>disk.delete(key)}
function write(key,text){disk.set(key,text)}
class SyncPreference {}
`+src('recording/Session').slice(src('recording/Session').indexOf('export class Session {')))
const test=new Session()
test.owner='local'
test.directory='/qa'
test.active=true
test.hike={route:'old',id:'abc',active:55000}
const route=[{lat:20,lon:110,segment:0},{lat:21,lon:110,segment:0}]
disk.set('/qa/abc.route',JSON.stringify(route))
test.save=()=>{throw Error('out of space')}
assert.throws(()=>test.replaceReference('other',route,true))
assert.equal(test.hike.route,'old')
assert.deepEqual(JSON.parse(disk.get('/qa/abc.route')),route)
test.save=()=>{}
test.replaceReference('other',route.slice().reverse(),true)
assert.deepEqual(JSON.parse(disk.get('/qa/abc.route.alt')),route.slice().reverse())
assert.equal(test.hike.active,55000)
assert.equal(test.active,true)
assert.throws(()=>test.replaceReference('wrong',[route[0],route[0]],false))
test.active=false
test.replaceReference('',[],false)
assert.equal(test.active,false)
assert.equal(test.hike.route,'')
assert.equal(disk.size,0)
api.userId='new'
assert.throws(()=>test.replaceReference('other',route,true))
console.log('PASS route switch, rollback, reverse, stop while paused and owner change')
