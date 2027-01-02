// Run the production Actor, Character dress/pose methods, GLB accessor parser
// and native renderer on a desktop host without a phone. Only the Scene and
// PixelMap boundaries are replaced. Pass an output folder to retain RGBA frames.
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { readFileSync, writeFileSync, mkdirSync, mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { stripTypeScriptTypes } from 'node:module'
import { fileURLToPath } from 'node:url'

const root=fileURLToPath(new URL('..',import.meta.url))
const profile=join(root,'entry/src/main/ets/profile')
const read=name=>readFileSync(join(profile,name+'.ets'),'utf8').replace(/^import .*$/gm,'')
const character=read('Character')
const mesh=read('TrailMesh')
const source=[
  'const util={TextDecoder:{create:()=>({decodeToString:b=>new TextDecoder().decode(b)})}}',
  'const loadMesh=()=>({}), releaseMesh=()=>{}, renderFrame=(_,packet)=>packet',
  read('TrailActing'),
  mesh.slice(0,mesh.indexOf('    return image.createPixelMap'))+'return rgba\n  }\n}',
  character.slice(0,character.indexOf('@Component')).replace(/\$r\('[^']*'\)/g,'0'),
  'export class Cast {',
  character.slice(character.indexOf('  private apply('),character.indexOf('  private async submit(')),
  character.slice(character.indexOf('  private rise('),character.indexOf('  build()')),
  'submit(){}\n}'
].join('\n')
const {Cast,TrailMesh,Look}=await import('data:text/javascript;base64,'+Buffer.from(stripTypeScriptTypes(source)).toString('base64'))
const temp=mkdtempSync(join(tmpdir(),'hiker-'))
const glb=join(root,'entry/src/main/resources/rawfile/hiker.glb')
const bytes=readFileSync(glb)
const output=process.argv[2] ? resolve(process.argv[2]) : temp
mkdirSync(output,{recursive:true})
try {
  const cast=new Cast()
  cast.parts=new Map()
  cast.visibleParts=new Map()
  cast.raster=new TrailMesh()
  cast.model=await cast.raster.open({getRawFileContent:async()=>bytes},cast.parts)
  cast.revision=0
  cast.nodAt=-1
  let now=0
  const clock=Date.now
  const packets=[]
  try {
    Date.now=()=>now
    for(let style=0;style<7;++style) {
      const look=cast.look=new Look(style)
      for(const [portrait,yaw] of [[false,-4.584],[false,74],[true,0]]) {
        cast.portrait=portrait
        cast.yaw=yaw
        cast.dress()
        now+=1900
        cast.pose()
        const packet=await cast.raster.frame(portrait,portrait?224:640)
        assert.ok(packet.length%20===0 && packet.length>180)
        assert.ok(packet.every(Number.isFinite))
        packets.push(Buffer.from(packet.buffer))
      }
    }
    for(let gear=0;gear<4;gear++){
      cast.look=new Look(0)
      cast.look.gear=gear
      cast.look.coat=gear+1
      cast.portrait=false
      cast.yaw=-4.584
      cast.dress()
      now+=2600
      cast.pose()
      const packet=await cast.raster.frame(false,640)
      packets.push(Buffer.from(packet.buffer))
    }
  } finally {
    Date.now=clock
    cast.raster.close()
  }
  for(let i=0;i<packets.length;i++) writeFileSync(join(temp,'pose-'+i),packets[i])
  const exe=join(temp,'frame-test')
  const native=join(root,'entry/src/main/cpp/hiker')
  execFileSync('clang++',['-O3','-std=c++17','-I',native,join(native,'renderer.cpp'),
    join(root,'tools/check-renderer.cpp'),'-o',exe])
  execFileSync(exe,[glb,temp,output,String(packets.length)],{stdio:'inherit'})
  assert.notDeepEqual(readFileSync(join(output,'0.rgba')),readFileSync(join(output,'1.rgba')))
} finally {
  rmSync(temp,{recursive:true,force:true})
}
