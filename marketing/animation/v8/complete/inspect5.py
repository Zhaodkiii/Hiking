import struct,json,numpy as np
f=open('../../assets/TrailCrew.glb','rb'); f.seek(12);n=struct.unpack('<I',f.read(4))[0];f.read(4);d=json.loads(f.read(n));f.read(8);b=f.read()
def acc(i):
 a=d['accessors'][i];v=d['bufferViews'][a['bufferView']];return np.frombuffer(b,{5121:'u1',5123:'u2',5125:'u4',5126:'f'}[a['componentType']],count=a['count']*{'VEC3':3,'VEC4':4,'SCALAR':1}[a['type']],offset=v.get('byteOffset',0)+a.get('byteOffset',0)).reshape(a['count'],-1)
