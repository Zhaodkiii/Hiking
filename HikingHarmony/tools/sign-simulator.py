"""Sign only a local Hiking emulator build using the SDK's OpenHarmony test CA."""
import json, os, secrets, subprocess as sp, time, tempfile, uuid
from pathlib import Path
import shutil, re
from zipfile import ZipFile
os.umask(0o077)
base = Path(__file__).resolve().parents[1]
sdk = Path(os.environ['HDC_HOME']) / 'lib'
target = os.environ['HIKING_HDC_TARGET']
out = base / 'entry/build/default/outputs/default'
src = out / 'entry-default-unsigned.hap'
dest = out / 'entry-local-simulator.hap'
with ZipFile(src) as pkg:
    app = json.loads(pkg.read('module.json'))['app']
    if app['bundleName'] != 'cn.zhaodk.DreamHua' or not app['debug']:
        raise SystemExit('Only the Hiking debug build is supported')
def query(*args):
    return sp.check_output(['hdc','-t',target,'shell',*args],text=True).strip()
if query('param','get','const.product.model') != 'emulator':
    raise SystemExit('Only the local emulator is supported')
udid = query('bm','get','--udid').splitlines()[-1]
if not re.fullmatch('[0-9a-fA-F]{64}', udid):
    raise SystemExit('Missing emulator identifier')
folder = Path.home()/'.config/hiking/harmony-simulator'
folder.mkdir(mode=0o700,parents=True,exist_ok=True)
alias = 'hiking-local'
tool = ['java','-jar',sdk/'hap-sign-tool.jar']
def run(*args):
    result = sp.run(args,stdout=sp.PIPE,stderr=sp.STDOUT,text=True)
    if result.returncode:
        print(result.stdout.replace(password,'***')[-1200:])
        raise SystemExit('Local signing step failed')
passfile = folder/'local-password'
if not passfile.exists():
    passfile.write_text(secrets.token_hex(20))
password = passfile.read_text().strip()
keystore = folder/'hiking.p12'
cert = folder/'hiking.cer'
# The SDK ships a public sample CA for local development only.
sample = sdk/'OpenHarmony.p12'
sample_pass = '123456'
sign = ['-signAlg','SHA256withECDSA']
with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    if not keystore.exists():
        temp = work/'test.p12'
        shutil.copyfile(sample,temp)
        auth = ['-keystoreFile',temp,'-keyAlias',alias,'-keystorePwd',sample_pass,'-keyPwd',sample_pass]
        run(*tool,'generate-keypair',*auth,'-keyAlg','ECC','-keySize','NIST-P-256')
        for name in ['root ca','ca']:
            run('keytool','-exportcert','-alias','openharmony application '+name,'-keystore',sample,
                '-storepass',sample_pass,'-rfc','-file',work/(name+'.cer'))
        run(*tool,'generate-app-cert',*auth,*sign,'-issuer','C=CN,O=OpenHarmony,OU=OpenHarmony Team,CN=OpenHarmony Application CA',
            '-issuerKeyAlias','openharmony application ca','-issuerKeyPwd',sample_pass,'-subject','C=CN,O=Hiking,OU=Local,CN=Hiking Simulator',
            '-validity','365','-rootCaCertFile',work/'root ca.cer','-subCaCertFile',work/'ca.cer',
            '-outForm','certChain','-outFile',cert)
        run('keytool','-importkeystore','-srckeystore',temp,'-srcstorepass',sample_pass,'-srcalias',alias,
            '-destkeystore',keystore,'-deststorepass',password,'-destkeypass',password,'-deststoretype','PKCS12','-noprompt')
    profile = json.loads((sdk/'UnsgnedDebugProfileTemplate.json').read_text())
    profile['uuid'] = str(uuid.uuid4())
    profile['bundle-info']['bundle-name'] = app['bundleName']
    profile['bundle-info']['development-certificate'] = cert.read_text().split('-----END CERTIFICATE-----')[0]+'-----END CERTIFICATE-----\n'
    profile['debug-info']['device-ids'] = [udid]
    now = int(time.time())
    profile['validity'] = {'not-before':now-300,'not-after':now+86400*30}
    (work/'profile.json').write_text(json.dumps(profile))
    run(*tool,'sign-profile','-mode','localSign','-keyAlias','openharmony application profile debug',
        '-keyPwd',sample_pass,'-profileCertFile',sdk/'OpenHarmonyProfileDebug.pem','-inFile',work/'profile.json',
        *sign,'-keystoreFile',sample,'-keystorePwd',sample_pass,'-outFile',work/'profile.p7b')
    run(*tool,'sign-app','-mode','localSign','-keyAlias',alias,'-appCertFile',cert,'-profileFile',work/'profile.p7b',
        '-inFile',src,*sign,'-keystoreFile',keystore,'-keystorePwd',password,'-keyPwd',password,
        '-outFile',dest,'-compatibleVersion','15')
print('Signed for the local test emulator only:',dest.name)
