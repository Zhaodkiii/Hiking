"""Copy only the local HarmonyOS SDK key and its matching public app ID into a debug build."""
from pathlib import Path
import os,json,re
home=Path.home()/'.config/hiking'
settings=home/'maps.properties'
resource=Path(__file__).resolve().parents[1]/'entry/src/main/resources/rawfile/hiking-map-local.json'
if resource.exists():
    raise SystemExit('A local map resource already exists. Finish the other build before starting this one.')
if not settings.is_file():
    raise SystemExit(0)
data=dict(line.strip().split('=',1) for line in settings.read_text().splitlines() if line.startswith('AMAP_HARMONY_') and '=' in line)
key=data.get('AMAP_HARMONY_KEY','')
if not key: raise SystemExit(0)
app_id=data.get('AMAP_HARMONY_APP_ID','')
if not re.fullmatch('[0-9a-fA-F]{32}',key) or not re.fullmatch(r'cn\.zhaodk\.DreamHua_[A-Za-z0-9+/]{87}=',app_id):
    raise SystemExit('Invalid or incomplete local HarmonyOS map key and app ID. See README.md.')
os.umask(0o077)
with resource.open('x') as dest:
    json.dump(dict(key=key,appId=app_id),dest)
