"""Collect screenshots from an isolated Debug build using local fixture views."""
import datetime,json,plistlib,sys,subprocess,time,shutil
from pathlib import Path
from PIL import Image
device=sys.argv[1]
info=plistlib.loads((Path(sys.argv[2])/'Info.plist').read_bytes())
app=info['CFBundleIdentifier']
config=json.loads(Path('data/fixtures/simulator.json').read_text())
if info['CFBundleShortVersionString']!=config['version']:raise SystemExit('Update fixture version first')
def sim(cmd,*args):
 return subprocess.check_output(['xcrun','simctl',cmd,*(['--terminate-running-process'] if cmd=='launch' else []),device,*args],text=True)
sim('status_bar','override','--time',config['clock'],'--batteryState','charged','--batteryLevel','100')
sim('ui','appearance','light')
out=Path('captures/ios/generated')/config['version']/datetime.datetime.now().strftime('%Y%m%d-%H%M%S')
out.mkdir(parents=True)
shutil.copy2('data/fixtures/simulator.json',out)
(out/'source.txt').write_text(subprocess.check_output(['git','rev-parse','HEAD'],text=True)+f"Debug working tree / build {info['CFBundleVersion']} / {device}\n")
for lang,locale in config['locales'].items():
 (out/lang).mkdir()
 for name,flags in config['scenes'].items():
  dest=out/lang/(name+'.png')
  sim('launch',app,*flags,'-AppleLanguages',f'({lang})','-AppleLocale',locale)
  # The Metal view can remain blank during shader loading.
  ready=0
  for attempt in range(20):
   time.sleep(4 if attempt==0 else 2)
   sim('io','screenshot',str(dest))
   with Image.open(dest) as im:
    middle=im.convert('L').resize((80,160)).crop((0,42,80,118))
    filled=sum(middle.histogram()[:237])/(80*76)
   ready=ready+1 if filled>.06 else 0
   if ready==2:break
  else:raise SystemExit(f'Blank or incomplete scene: {dest}')
  print(dest,flush=True)
