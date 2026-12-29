"""Local inventory. No file contents, keys or credentials exported."""
import os,sys,hashlib,json,subprocess
from pathlib import Path
root=Path(__file__).resolve().parents[2]
os.chdir(root)
def digest(p):
 with open(p,'rb') as f:return hashlib.file_digest(f,'sha256').hexdigest()
def scan():
 tracked=set(os.fsdecode(s) for s in subprocess.check_output(['git','ls-files','-z']).split(b'\0'))
 for folder,dirs,files in os.walk('.'):
  for x in sorted(dirs+files):
   p=Path(folder)/x
   if str(p)=='.local/audit':dirs.remove(x);continue
   kind='dir' if x in dirs else 'file'
   if x=='.git' or p.is_symlink():
    if x in dirs:dirs.remove(x)
    kind='git' if x=='.git' else 'link'
   try:
    st=p.lstat()
    sig=digest(p) if kind=='file' and p.is_file() else hashlib.sha256(os.fsencode(os.readlink(p))).hexdigest() if kind=='link' else ''
   except FileNotFoundError:continue
   yield [str(p),kind,st.st_size,sig,str(p) in tracked]
if __name__=='__main__':
 dest=Path('.local/audit');dest.mkdir(parents=True,exist_ok=True)
 with (dest/(sys.argv[1]+'.jsonl')).open('x') as f:
  for row in scan():print(json.dumps(row,ensure_ascii=False),file=f)
