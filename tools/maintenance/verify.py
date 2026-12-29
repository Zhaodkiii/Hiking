"""Verify canonical inputs and optional pre-migration local inventory."""
from inventory import Path,json,digest,subprocess
import re
for p in [Path('marketing/animation/assets/manifest.json'),Path('marketing/app-store/releases/1.6.3/manifest.json')]:
    manifest=json.loads(p.read_text())
    for name,record in manifest.items():
        if digest(name)!=record['sha256']:raise ValueError(name)
    print(p,len(manifest))
proj=Path('HikingApp/HikingApp.xcodeproj/project.pbxproj').read_text()
refs=set(re.findall(r'\.\./data/fixtures/location/[^"]+?\.gpx',proj))
if len(refs)!=117 or not all((Path('HikingApp')/f).is_file() for f in refs):raise ValueError(len(refs))
print('GPX',len(refs))
audit=Path('.local/audit')
if (audit/'before.jsonl').exists():
    paths=json.loads(Path('docs/development/moves.json').read_text())
    count=0
    tracked=[]
    changed=[]
    for row in (audit/'before.jsonl').open():
        src,kind,size,sha,git=json.loads(row)
        if kind!='file':continue
        dst=next((src.replace(a,b,1) for a,b in paths.items() if src==a or src.startswith(a+'/')),None)
        if not dst:continue
        count+=1
        if git:tracked.append(dst)
        if digest(dst)!=sha:
            changed.append(dst)
            if digest(audit/'originals'/dst)!=sha:raise ValueError(dst)
    print('Moved',count,'with backed-up edits',len(changed))
    result=subprocess.run(['git','check-ignore','--no-index','-z','--stdin'],input='\0'.join(tracked)+'\0',capture_output=True,text=True)
    if result.returncode!=1:raise ValueError([result.stderr,result.stdout[:280]])
