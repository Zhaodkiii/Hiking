import struct,json,numpy as np
f=open('../../animation/assets/TrailCrew.glb','rb'); f.seek(12);n=struct.unpack('<I',f.read(4))[0];f.read(4);d=json.loads(f.read(n));f.read(8);b=f.read()
def acc(i):
 a=d['accessors'][i];v=d['bufferViews'][a['bufferView']];return np.frombuffer(b,{5121:'u1',5123:'u2',5125:'u4',5126:'f'}[a['componentType']],count=a['count']*{'VEC3':3,'VEC4':4,'SCALAR':1}[a['type']],offset=v.get('byteOffset',0)+a.get('byteOffset',0)).reshape(a['count'],-1)
if __name__=='__main__':
 for x in d['nodes'][20:37]:
  print(x['name'],np.round(x.get('translation',[]),2),x.get('rotation',''),end=' ')
  if 'mesh'in x:
   a=d['meshes'][x['mesh']]['primitives'][0]['attributes'];v=acc(a['POSITION']);print(v.min(0).round(2),v.max(0).round(2),acc(a['COLOR_0'])[0])
  else:print()
