"""Run the original Swift, Kotlin and ArkTS elevation accumulators on identical samples."""
from pathlib import Path
import subprocess as sp
import json
import math
import random
import os
import tempfile

repo = Path(__file__).resolve().parents[2]
ts = repo / 'HikingHarmony/entry/src/main/ets/recording/Track.ets'
kt = repo / 'HikingAndroid/app/src/main/java/cn/zhaodk/hiking/recording/TrackEngine.kt'
swift = repo / 'HikingApp/HikingAppClient/Features/HikingRecording/Domain/HikingFixFilter.swift'
rng = random.Random(134)
samples = [(0, 40.0), (1, 43.0), (2, 44.0), (3, 43.0), (4, 46.0), (5, None)]
for step in range(1, 501):
    t = samples[-1][0] + (128 if step % 73 == 0 else 1)
    z = 100 + 8*math.sin(step / 17) + (rng.uniform(-1,1) if step < 150 else 0)
    samples.append((t, None if step % 83 == 0 else round(z+(22 if step % 41 == 0 else 0),3)))
text = ''.join(f'{t} {z if z is not None else "x"}\n' for t,z in samples)
def run(cmd):
    output=sp.check_output(cmd,text=True,input=text)
    return [tuple(float(x) for x in row.split()) for row in output.strip().splitlines()]

def jar(group,name,version='*'):
    cache = Path.home()/'.gradle/caches/modules-2/files-2.1'/group/name
    return sorted(cache.glob(version+'/*/'+name+'-*.jar'))[-1]

with tempfile.TemporaryDirectory(prefix='ontrail-metrics-') as tmp:
    d = Path(tmp)
    src=swift.read_text()
    acc=src[src.index('nonisolated struct HikingHeightAccumulator'):src.index('nonisolated struct HikingMotionEvidence')]
    (d/'check.swift').write_text('import Foundation\n'+acc+"""
var a = HikingHeightAccumulator()
var ascent=0.0, descent=0.0
while let line = readLine() {
  let v = line.split(separator:" ")
  let result = a.add(Double(v[1]), at: Date(timeIntervalSince1970:Double(v[0])!))
  ascent += result.up
  descent += result.down
  print(ascent, descent)
}
""")
    ios=run(['xcrun','swift',str(d/'check.swift')])
    print('Swift',len(ios),ios[-1])
    (d/'Check.kt').write_text(kt.read_text()+"""
fun main() {
    val heights = HeightAccumulator()
    var up = 0.0
    var down = 0.0
    generateSequence(::readLine).forEach { line ->
        val v = line.split(" ")
        val p = Fix(0.0,0.0,v[0].toLong()*1000,height=v[1].toDoubleOrNull(),verticalAccuracy=2.0)
        val delta=heights.update(p)
        up += delta.first
        down += delta.second
        println("$up $down")
    }
}
""")
    java=Path(os.environ.get('HIKING_JAVA_HOME','/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home'))/'bin/java'
    std=jar('org.jetbrains.kotlin','kotlin-stdlib','2.1.21')
    libs=[std,jar('org.jetbrains.kotlin','kotlin-compiler-embeddable','2.1.21'),
          jar('org.jetbrains.kotlin','kotlin-reflect'),jar('org.jetbrains.kotlin','kotlin-script-runtime'),
          jar('org.jetbrains.intellij.deps','trove4j'),jar('org.jetbrains','annotations'),
          jar('org.jetbrains.kotlinx','kotlinx-coroutines-core-jvm')]
    sp.run([java,'-cp',os.pathsep.join(map(str,libs)),'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler',
            '-no-reflect','-no-stdlib','-classpath',str(std),str(d/'Check.kt'),'-d',str(d/'check.jar')],check=True)
    android=run([java,'-cp',f'{d}/check.jar:{std}','cn.zhaodk.hiking.recording.CheckKt'])
    print('Kotlin',len(android),android[-1])
    (d/'check.mjs').write_text('''import {stripTypeScriptTypes} from 'node:module'
import {readFileSync} from 'node:fs'
const source=readFileSync(process.argv[2],'utf8')+'\\nexport {Heights}'
const {Heights,Point,Totals}=await import('data:text/javascript;base64,'+Buffer.from(stripTypeScriptTypes(source)).toString('base64'))
const a=new Heights(), v=new Totals()
let prev=0
for (const row of readFileSync(0,'utf8').trim().split('\\n')) {
  const [t,z]=row.split(' ')
  const p=new Point(0,0,t*1000)
  if(z!=='x') {p.height=Number(z);p.vertical=2}
  a.add(p,t-prev,v)
  prev=Number(t)
  console.log(v.ascent,v.descent)
}''')
    harmony=run(['node',str(d/'check.mjs'),str(ts)])
    print('ArkTS',len(harmony),harmony[-1])
    assert len(ios)==len(android)==len(harmony)==len(samples)
    for i,(a,b,c) in enumerate(zip(ios,android,harmony)):
        for up_down in zip(a,b,c):
            assert all(map(math.isfinite,up_down)) and max(up_down)-min(up_down)<1e-6,(i,a,b,c)
    print('PASS',len(samples),'samples, cumulative ascent and descent within 0.000001 m at every step')
