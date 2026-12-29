"""Snapshot declared package inputs and non-package build dependencies."""
from inventory import Path,json,digest,subprocess
app=Path('HikingApp/HikingApp.xcodeproj')
server=Path('HikingServer')
web=server/'backoffice-web'
package=json.loads((web/'package.json').read_text())
locks=[Path('HikingApp/Vendor/GoogleSignIn-versions.json'),web/'pnpm-lock.yaml']
requirements=[*server.glob('requirements*.txt'),*server.glob('requirements/*.txt'),Path('marketing/animation/requirements.txt')]
report={
 'swift':json.loads(locks[0].read_text()),
 'javascript':{k:package.get(k,{}) for k in ['dependencies','devDependencies','packageManager']},
 'requirements':{str(p):p.read_text().splitlines() for p in sorted(requirements)},
 'locks':{str(p):digest(p) for p in locks},
 'system':['macOS','Xcode + iOS Simulator','Python 3.12','FFmpeg + ffprobe','OpenGL 3.3','Node + pnpm','Redis','MySQL'],
 'resources':['data/fixtures/location','参考资料/飞屋环游记/角色建模/UpCast.meshdata','HikingApp/HikingAppClient/Features/Plaza/TrailPlaza.meshdata','HikingApp/HikingAppClient/Features/Plaza/Vista0.png','HikingApp/HikingAppClient/Features/Plaza/Vista2.png','marketing/animation/assets/manifest.json','marketing/app-store/releases/1.6.3/manifest.json'],
 'independent_repositories':{}
}
for meta in Path('参考资料').rglob('.git'):
    report['independent_repositories'][str(meta.parent)]=subprocess.run(['git','-C',str(meta.parent),'rev-parse','HEAD'],capture_output=True,text=True).stdout.strip()
for p in report['resources']:
    if not Path(p).exists():raise FileNotFoundError(p)
Path('docs/development/dependencies.json').write_text(json.dumps(report,ensure_ascii=False,indent=2)+'\n')
