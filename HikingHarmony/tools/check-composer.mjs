// Run directly against the app's platform-independent ArkTS sources.
// Uses no user data, network, media devices, uploaded images, or recorded audio.
import { strict as assert } from 'node:assert'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'

const read = relative => readFileSync(new URL(relative,import.meta.url),'utf8')
const ark = async name => {
  const source = read('../entry/src/main/ets/'+name+'.ets')
  return import('data:text/javascript;base64,'+Buffer.from(stripTypeScriptTypes(source)).toString('base64'))
}

const { regions, parsePhone, maskedLogin, validLogin } = await ark('auth/LoginDestination')
const swift = read('../../HikingApp/HikingAppClient/Core/UI/PhoneNumber/PhoneRegions.swift')
const expected = [...swift.matchAll(/dial:\s*"([^"]+)",\s*flag:\s*"[^"]+",\s*countryCode:\s*"([^"]+)"/g)]
  .map(m=>[m[1],m[2]])
assert.ok(expected.length>0)
assert.deepEqual(regions.map(r=>[r.dial,r.country]),expected)
for (const [raw,dial,digits] of [
  ['+86 138 0000 0000','+86','13800000000'], ['008613800000000','+86','13800000000'],
  ['8613800000000','+86','13800000000'], ['(+852) 6123-4567','+852','61234567'],
  ['+1(123)4567890','+1','1234567890'], ['+971 123456789','+971','123456789']
]) {
  const value = parsePhone(raw,'+86')
  assert.equal(value.dial,dial)
  assert.equal(value.number,digits)
  assert.ok(validLogin('phone',value.number,value.dial))
}
assert.equal(maskedLogin('email','  Auser@Example.com','+86'),'a***@example.com')
assert.equal(maskedLogin('phone','12345678','+852'),'+852 123****78')
assert.equal(maskedLogin('phone','13800000000','+86'),'+86 138****0000')
assert.ok(!validLogin('email','abc@invalid','+86'))
assert.ok(!validLogin('phone','12345','+86'))
assert.ok(!validLogin('phone','12345678901234','+86'))
console.log('PASS',expected.length,'iOS regions, international prefixes, masking and verification input')

const {draftLength,draftLines,replaceDraft,photoLimit,photoLayout} = await ark('social/Rules')
for (const s of ['🙂','🏔️','👍🏽','🇨🇳','👨‍👩‍👧‍👦','é']) assert.equal(draftLength(s),1)
assert.equal(draftLength('一二三四五🙌'),6)
assert.equal(draftLines('a\rb\nc\r\nd'),4)
assert.equal(replaceDraft('abcdef',1,5,'• '),'a• f')
assert.equal(replaceDraft('abc',2,2,'🥾'),'ab🥾c')
assert.equal(replaceDraft('去过这里',3,1,'拍照'),'去拍照里')
assert.equal(photoLimit({capabilities:['image'],limits:{photos_per_send:16}}),9)
assert.equal(photoLimit({capabilities:['image']}),1)
assert.equal(photoLimit({capabilities:[]}),0)
assert.equal(photoLayout(1,true),'')
assert.equal(photoLayout(2,true),'stack')
assert.equal(photoLayout(4,true),'grid')
assert.equal(photoLayout(9,false),'rows')
console.log('PASS draft selections, emoji counts, line breaks, room photo limits and album modes')

const {SpeechFrames,MAX_FRAMES,FRAME_BYTES} = await ark('social/SpeechTypes')
assert.equal(MAX_FRAMES*FRAME_BYTES/16000/2,60)
for (const chunk of [1,527,640,1280,5100]) {
  const packets = []
  const framer = new SpeechFrames(packet => packets.push(packet))
  const src = Uint8Array.from({length:18111},(_,i)=>i%197)
  for (let start=0;start<src.length;start+=chunk) framer.append(src.slice(start,start+chunk))
  framer.flush()
  framer.flush()
  assert.equal(packets.length,29)
  assert.ok(packets.every(p=>p.byteLength===640))
  const joined=Buffer.concat(packets)
  assert.deepEqual(joined.subarray(0,src.length),Buffer.from(src))
  assert.ok(joined.subarray(src.length).every(byte=>byte===0))
  framer.append(new Uint8Array(MAX_FRAMES*FRAME_BYTES))
  framer.flush()
  assert.equal(packets.length,MAX_FRAMES)
}
console.log('PASS five PCM chunk sizes, 640-byte frames, zero-padded tail and 60-second cap')
