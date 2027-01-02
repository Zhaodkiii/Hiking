"""Convert the shared iOS mesh archive to standard glTF; preserve native part names and vertex colors."""
import json
import plistlib
import struct
from pathlib import Path

root = Path(__file__).resolve().parents[1]
source = root.parent / 'HikingApp/HikingAppClient/Features/Plaza/TrailPlaza.meshdata'
parts = plistlib.loads(source.read_bytes())
out = root / 'entry/src/main/resources/rawfile/hiker.glb'
out.parent.mkdir(exist_ok=True)
data = bytearray()
g = dict(asset=dict(version="2.0"), scene=0, scenes=[dict(nodes=[0])],
         nodes=[dict(name="Hiker", children=[])], meshes=[], materials=[], accessors=[], bufferViews=[])

def field(raw, kind, count, component=5126, **bounds):
    assert len(raw) % 4 == 0
    view = len(g["bufferViews"])
    g["bufferViews"].append(dict(buffer=0, byteOffset=len(data), byteLength=len(raw)))
    data.extend(raw)
    g["accessors"].append(dict(bufferView=view, componentType=component, count=count, type=kind, **bounds))
    return len(g["accessors"]) - 1

for name, part in sorted(parts.items()):
    vertices = list(struct.iter_unpack('<7f', part['vertices']))
    n = len(vertices)
    assert n * 12 == len(part['normals'])
    xyz = list(zip(*(v[:3] for v in vertices)))
    points = b''.join(struct.pack('<3f', *v[:3]) for v in vertices)
    colors = b''.join(struct.pack('<4f', *(min(max(value, 0), 1) for value in v[3:])) for v in vertices)
    pos = field(points, 'VEC3', n, min=list(map(min, xyz)), max=list(map(max, xyz)))
    rgba = field(colors, 'VEC4', n)
    norm = field(part['normals'], 'VEC3', n)
    triangles = part['triangles']
    assert len(triangles)%12 == 0 and max(x[0] for x in struct.iter_unpack('<I',triangles)) < n
    indices = field(triangles, 'SCALAR', len(triangles)//4, 5125)
    g['materials'].append(dict(name=name, doubleSided=True, pbrMetallicRoughness=dict(metallicFactor=0, roughnessFactor=0.85)))
    primitive = dict(attributes=dict(POSITION=pos, COLOR_0=rgba, NORMAL=norm), indices=indices, material=len(g['materials'])-1)
    g['nodes'][0]['children'].append(len(g['nodes']))
    g['nodes'].append(dict(name=name, mesh=len(g['meshes'])))
    g['meshes'].append(dict(name=name, primitives=[primitive]))
g['buffers'] = [dict(byteLength=len(data))]
header = json.dumps(g, separators=(',',':')).encode()
header += b' ' * (-len(header)%4)
out.write_bytes(struct.pack('<4sIII4s', b'glTF', 2, len(header)+len(data)+28, len(header), b'JSON') +
                header + struct.pack('<I4s',len(data), b'BIN\0') + data)
print(len(parts), 'parts', out.stat().st_size, 'bytes')
