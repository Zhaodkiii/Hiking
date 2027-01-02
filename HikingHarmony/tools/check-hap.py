"""Verify a local, uninstrumented HAP before running on a device."""
import argparse
import json
from pathlib import Path
from zipfile import ZipFile

parser = argparse.ArgumentParser()
parser.add_argument('sdk', choices=['HarmonyOS', 'OpenHarmony'])
sdk = parser.parse_args().sdk
root = Path(__file__).resolve().parents[1]
commercial = sdk == 'HarmonyOS'
if not commercial:
    root = root / 'build/openharmony'
path = root / 'entry/build/default/outputs/default/entry-default-unsigned.hap'
with ZipFile(path) as hap:
    if hap.testzip() is not None:
        raise ValueError('Invalid HAP CRC')
    app = json.loads(hap.read('module.json'))['app']
    if app['compileSdkType'] != sdk or app['bundleName'] != 'cn.zhaodk.DreamHua':
        raise ValueError('Unexpected SDK or application identifier')
    if (app['minAPIVersion'] % 1000, app['targetAPIVersion'] % 1000) != (15, 20):
        raise ValueError('Unexpected minimum or target API')
    if any(p.lower().endswith(('.p8','.p12','.p7b','.env','.jks','.pem','.csr')) for p in hap.namelist()):
        raise ValueError('Unexpected local configuration or signing material')
    code = hap.read('ets/modules.abc')
    if any(marker in code for marker in (b'135790', b'QA_FRAME_', b'QA_AUTHENTICATED', b'QA_STOP!', b'QA_END!')):
        raise ValueError('Unexpected preview instrumentation')
    if (b'speechRecognizer' in code) != commercial:
        raise ValueError('Wrong recognizer implementation for SDK')
    if ('libs/arm64-v8a/libAMapOpenMapJNI.so' in hap.namelist()) != commercial:
        raise ValueError('Wrong AMap native engine for SDK')
    if ('libs/arm64-v8a/libhiker.so' in hap.namelist()) != commercial:
        raise ValueError('Unexpected 3D renderer for SDK')
    local = 'resources/rawfile/hiking-map-local.json'
    if local in hap.namelist():
        if not commercial:
            raise ValueError('Local map config found in preview build')
        config = json.loads(hap.read(local))
        if set(config) != {'key', 'appId'} or not config['appId'].startswith(app['bundleName'] + '_'):
            raise ValueError('Unexpected map resource')
    if commercial and (root/'entry/src/main'/local).exists():
        if local not in hap.namelist() or (root/'entry/src/main'/local).read_bytes() != hap.read(local):
            raise ValueError('Stale map build')
    print('PASS', sdk, app['compileSdkVersion'], 'unsigned HAP, API 15–20, CRC and test markers')
