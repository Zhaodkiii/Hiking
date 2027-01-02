import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'

const load = async file => {
  const source = readFileSync(new URL('../entry/src/main/ets/social/'+file+'.ets', import.meta.url), 'utf8')
  return import('data:text/javascript;base64,'+Buffer.from(stripTypeScriptTypes(source)).toString('base64'))
}

const { mountSocialBack, unmountSocialBack, socialBack } = await load('SocialBack')
assert.equal(socialBack(), false)
const prev = () => false
let open = true
const next = () => {
  if (!open) return false
  open = false
  return true
}
mountSocialBack(prev)
mountSocialBack(next)
unmountSocialBack(prev)
assert.equal(socialBack(), true)
assert.equal(socialBack(), false)
unmountSocialBack(next)
open = true
assert.equal(socialBack(), false)

const { teamTime, planDeparture } = await load('Rules')
const plan = { meet_at:'2027-01-01T23:00:00Z', starts_at:'2027-01-01T23:30:00Z', timezone:'Asia/Shanghai' }
assert.equal(teamTime(plan,false),'7:00')
assert.equal(planDeparture(plan),'2027年1月2日 7:30')
assert.equal(planDeparture({...plan,timezone:'America/Los_Angeles'}),'2027年1月1日 15:30')
assert.equal(planDeparture({...plan,starts_at:null}),'2027年1月2日 7:00')
assert.equal(planDeparture({}),'')
console.log('PASS social back ownership, meeting and departure times across time zones')
