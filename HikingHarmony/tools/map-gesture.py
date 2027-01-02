"""Run a controlled gesture on the foreground Hiking_API20 map. Requires hmdriver2==1.4.4."""
import argparse
import math
import os
from pathlib import Path
import re
import subprocess as sp
import time

from hmdriver2.driver import Driver

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('gesture', choices=['pan', 'return', 'zoom', 'unzoom', 'rotate', 'reset-angle'])
parser.add_argument('--record', type=Path, help='Save emulator frames to a new local MP4 (requires opencv-python-headless)')
args = parser.parse_args()
target = os.environ['HIKING_HDC_TARGET']
log = Path.home()/'.Huawei/Emulator/deployed/Hiking_API20/Log/qemu.log'
port = re.findall(r'listen bridge socket port (\d+)', log.read_text(errors='ignore'))[-1]
if target != '127.0.0.1:' + port:
    raise SystemExit('Select the Hiking_API20 bridge')
def shell(*command):
    return sp.check_output(['hdc','-t',target,'shell',*command],text=True,timeout=10)
if shell('param','get','const.product.model').strip() != 'emulator':
    raise SystemExit('Only emulator targets supported')
windows = shell('hidumper -s WindowManagerService -a "-a"')
focus = re.search(r'Focus window: (\d+)',windows)
if not focus or not re.search(r'^DreamHua0\s+\d+\s+\d+\s+'+focus[1]+r'\s+.*1280\s+2832',windows,re.M):
    raise SystemExit('Open the Hiking map in portrait 1280x2832 first')
if args.record and (args.record.exists() or args.record.suffix != '.mp4'):
    raise SystemExit('Choose a new .mp4 file')
driver = Driver(target)
invoke = driver._client.invoke
steps = 25
kind = args.gesture
count = 1 if kind in ('pan','return') else 2
matrix = invoke('PointerMatrix.create',this=None,args=[count,steps]).result
for i in range(steps):
    t = min(1, i/(steps-4))
    if kind in ('return','unzoom','reset-angle'):
        t = 1-t
    angle = t * math.pi/3 if kind in ('rotate','reset-angle') else 0
    radius = 165+240*t if kind in ('zoom','unzoom') else 340
    for finger in range(count):
        r = radius if finger else -radius
        x,y = (320+470*t,1490-350*t) if count==1 else (640+r*math.cos(angle),1250+r*math.sin(angle))
        invoke('PointerMatrix.setPoint',this=matrix,args=[finger,i,dict(x=round(x),y=round(y))])
def apply():
    time.sleep(.45)
    result = invoke('Driver.injectMultiPointerAction',args=[matrix,840])
    if not result.result:
        raise RuntimeError('Gesture injection failed')
    time.sleep(1.35)
if args.record:
    with driver.screenrecord.start(str(args.record)):
        apply()
else:
    apply()
print('Injected',kind)
