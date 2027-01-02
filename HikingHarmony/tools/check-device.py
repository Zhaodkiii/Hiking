"""Run a non-destructive on-device smoke test in a signed-in local Hiking session."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess as sp
import tempfile
import time
from PIL import Image

base = Path(__file__).resolve().parents[1]
out = base / 'build/parity/harmony'
out.mkdir(parents=True, exist_ok=True)
hdc = shutil.which('hdc') or '/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc'
target = os.environ.get('HIKING_HDC_TARGET')
if not target:
    raise SystemExit('Set HIKING_HDC_TARGET to the Hiking emulator serial first')
remote = f'/data/local/tmp/hiking-smoke-{os.getpid()}'
bundle = 'cn.zhaodk.DreamHua'


def run(*args):
    return sp.check_output([hdc, '-t', target, *args], text=True, timeout=20).strip()


def read_device_file(name, *cmd):
    suffix = remote + name
    with tempfile.TemporaryDirectory() as tmp:
        local = Path(tmp) / ('screen' + name)
        try:
            run('shell', *cmd, suffix)
            run('file', 'recv', suffix, str(local))
            return local.read_bytes()
        finally:
            run('shell', 'rm', '-f', suffix)


def items(node, inside=False):
    a = node['attributes']
    inside = a.get('bundleName', '') == bundle or (inside and not a.get('bundleName'))
    if inside:
        yield a
    for child in node['children']:
        yield from items(child, inside)


def find(label):
    until = time.monotonic() + 9
    while time.monotonic() < until:
        tree = json.loads(read_device_file('.json','uitest','dumpLayout','-p'))
        matches = [a for a in items(tree) if label in (a['id'],a['text']) and a['enabled'] != 'false']
        if len(matches) == 1:
            return matches[0]
        time.sleep(.3)
    raise RuntimeError(f'Expected exactly one {label} in {bundle}, got {len(matches)}')


def click(label):
    x, y, r, b = map(int, re.findall(r'-?\d+', find(label)['bounds']))
    if min(x,y) < 0 or r <= x or b <= y:
        raise RuntimeError(f'Control outside visible screen: {label}')
    result = run('shell','uitest','uiInput','click',str((x+r)//2),str((y+b)//2))
    if 'No Error' not in result:
        raise RuntimeError(result)
    time.sleep(.35)


def capture(slug, label):
    from io import BytesIO
    find(label)
    time.sleep(.5)
    with Image.open(BytesIO(read_device_file('.jpeg','snapshot_display','-f'))) as image:
        image.load()
        if image.width < 360 or image.width > image.height:
            raise RuntimeError('Expected a portrait phone frame')
        image.save(out / (slug+'.png'))
    print('PASS',slug,label,flush=True)


def back():
    tree = json.loads(read_device_file('.json','uitest','dumpLayout','-p'))
    if not next(items(tree),None):
        raise RuntimeError('Hiking is no longer visible')
    run('shell','uitest','uiInput','keyEvent','Back')
    time.sleep(.5)


if run('shell','param','get','const.product.model') != 'emulator':
    raise SystemExit('This smoke test only runs on an emulator')
if not any(row.split()[:3] == [target, 'tcp:18291', 'tcp:18291'] and '[Reverse]' in row
           for row in run('fport', 'ls').splitlines()):
    raise SystemExit('Configure local Django reverse forwarding first')
find('tab-profile')
click('tab-profile')
find('profile-settings')
find('山岚')  # Fixture-only. Never capture a personal account.
find('hiker-body')
find('hiker-face')
capture('member-profile','profile-awards')
if os.getenv('HIKING_EXTENDED') == '1':
    click('profile-account')
    capture('edit','编辑资料')
    click('取消')
    click('profile-months')
    capture('monthly','profile-months')
    click('profile-months')
    click('profile-awards')
    capture('awards','完成徒步 · 1')
    back()
    click('profile-wardrobe')
    capture('wardrobe','wardrobe-preview')
    for i, slug in enumerate(['appearance','equipment','skills'],1):
        click(f'outfit-{i}')
        capture(slug,'wardrobe-preview')
    back()
    click('profile-favorites')
    capture('favorites','saved-tab-1')
    click('saved-tab-0')
    capture('offline','saved-tab-0')
    back()
click('profile-settings')
capture('member-settings','settings-storage')
if os.getenv('HIKING_EXTENDED') == '1':
    for dest, slug, marker in [('identity','member-identity','账号信息'),('cloud','member-cloud','同步范围'),
                               ('location','location','什么时候会读取位置'),('privacy','privacy','联系权限')]:
        click('settings-'+dest)
        capture(slug,marker)
        back()
click('settings-storage')
capture('storage','在线地图')
back()
click('settings-notification')
capture('member-notification','系统通知')
back()
back()
click('tab-social')
capture('inbox','小林')
if os.getenv('HIKING_EXTENDED') == '1':
    click('小林')
    capture('private','chat.composer')
    click('chat.composer')
    find('chat.more')
    find('chat.composer')
    click('chat.attach')
    capture('attach','chat.gallery')
    back()
    back()
click('tab-teams')
find('金顶小队')
capture('teams','teams.confirm')
click('tab-home')
capture('new-home','hiking.home.search')
for step in range(3):
    click('hiking.home.handle')
    if step < 2:
        find('home.sort')
    find('hiking.home.search')
    find('tab-home')
print('PASS home drawer, search and tabs', flush=True)
click('tab-recording')
capture('record','recording.start')
click('recording.close')
find('tab-profile')
print('PASS device navigation, without sending messages or starting a recording')

# Optional scene fixture on a cold start. Verify one tap per level, then
# exercise a real native Swiper and the route selection across navigation.
if os.getenv('HIKING_SCENE') == '1':
    click('2 处')
    click('武功山 · 3条')
    find('live.compose')
    find('chat.liveComments')
    time.sleep(1.3)
    tree = json.loads(read_device_file('.json','uitest','dumpLayout','-p'))
    attrs = list(items(tree))
    if not any(re.fullmatch(r'[1-9]\d* 人共享位置', a['text']) for a in attrs):
        raise RuntimeError('Requires local --scene with at least one other active walker')
    if any(a['id']=='live.routes' for a in attrs):
        raise RuntimeError('Expected people-first map before first toggle')
    click('live.toggleRoutes')
    capture('live','live.overview')
    def swipe_card(forward):
        x,y,r,b = map(int,re.findall(r'-?\d+',find('live.routes')['bounds']))
        start,end = x+(r-x)*4//5, x+(r-x)//5
        if not forward:
            start,end=end,start
        center=str((y+b)//2)
        run('shell','uitest','uiInput','swipe',str(start),center,str(end),center,'1550')
        time.sleep(.85)
    def check_card():
        x,_,r,_ = map(int,re.findall(r'-?\d+',find('live.route.0')['bounds']))
        left,_,right,_ = map(int,re.findall(r'-?\d+',find('live.routes')['bounds']))
        if abs(x+r-left-right)>20:
            raise RuntimeError('Expected centered route card')
    swipe_card(True)
    check_card()
    click('home.livePlace')
    capture('wugong','找同行')
    back()
    find('live.compose')
    check_card()
    swipe_card(False)
    find('live.overview')
    print('PASS marker expansion, live roster, routes, swipe and return from place',flush=True)
