"""Render wardrobe previews from the iOS archive. Run with
blender -b -P HikingHarmony/tools/render-thumbnails.py
"""
import math
import plistlib
from pathlib import Path

import bpy
import numpy as np
from mathutils import Matrix

ROOT = Path(__file__).resolve().parents[1]
MEDIA = ROOT / 'entry/src/main/resources/base/media'
ARCHIVE = ROOT.parent / 'HikingApp/HikingAppClient/Features/Plaza/TrailPlaza.meshdata'
PARTS = plistlib.loads(ARCHIVE.read_bytes())
PRESETS = ['00023', '12211', '21332', '21100', '20432', '10500', '00123']
COATS = ['FF831A', '268DE1', 'F9D7A0', '729542', 'B39AF0', 'F9706E']
SKINS = ['F5C7A8', 'FFEEE3', 'E9C6AA', 'FFDAC4', 'FFEBE6', 'C89678', 'E9C3A3']


def rotation(axis, radians):
    return np.array(Matrix.Rotation(radians, 3, axis))


def unit(v):
    return v / np.maximum(1e-8, np.linalg.norm(v, axis=-1, keepdims=True))


def actor(style, equipment):
    """Assemble PlazaScene's standing pose, retaining the archive's Y-up axes."""
    hair, hat, coat, _, _ = map(int, PRESETS[style])
    tint, skin = COATS[coat], SKINS[style]
    pose = ['bare', 'hold', 'grip', 'hold'][equipment]
    rise = [0, 0, 0, 0, .33, .28, .21][style]
    build = np.diag([(1.035,1.015,1.025), (.94,.97,.97), (.965,1.058,1), (.98,.912,.98),
                     (.78,.952,.85), (.8,.92,.83), (.964,.97,.96)][style])
    head = np.diag([(1.06,.99,1.02), (.93,1.02,1), (.9,1.09,1.01), (1.09,1.04,1.06),
                    (.76,.87,.86), (.81,.89,.89), (.89,.93,.94)][style])
    head = rotation('Z', .066 if hair == 2 else -.03) @ rotation('Y', .082) @ head
    view = rotation('X', math.atan(.15)) @ rotation('Y', -math.atan(.1))
    vertices, faces, colors = [], [], []

    def add(name, color='FFFFFF', portrait=False, side=0):
        part = PARTS.get(name + str(style)) or PARTS[name]
        data = np.frombuffer(part['vertices'], '<f').reshape(-1, 7)
        normals = np.frombuffer(part['normals'], '<f').reshape(-1, 3)
        pos = data[:, :3].astype(float)
        transform = np.eye(3)
        if side:
            angle = side * [.18,.11,.13,.2,.16,.23,.15][style]
            transform = rotation('Y', angle)
            hip = [side * .15, .72 + rise, 0]
            pos = (pos - hip) @ transform.T + hip
            pos[:, 2] += side * [.05,-.024,.02,.064,-.093,.129,-.058][style]
        else:
            if portrait:
                if name == 'smile':
                    pos[:, 2] += [.001,0,.002,0,.011,.008,.009][style]
                transform = head
                pivot = [0,1.548,0]
                pos = (pos - pivot) @ head.T + pivot
            pos[:, 1] += rise
        # Inverse transpose for normals on non-uniformly scaled parts.
        n = unit(normals @ np.linalg.inv(build @ transform))
        key = np.maximum(0, n @ unit(np.array([2,3,4])))
        rim = np.maximum(0, n @ unit(np.array([-2,2,-3])))
        diffuse = np.array(list(bytes.fromhex(color))) / 255
        rgb = data[:, 3:6] * diffuse ** 2.2 * (.70 + .60 * key + 1.25 * rim)[:, None]
        if color == skin:
            rgb = (.76 * np.maximum(rgb, 0) ** (1/2.2) + .24 * np.array([1,.86,.75])) ** 2.2
        colors.append(np.column_stack((rgb, data[:, 6])))
        indices = np.frombuffer(part['triangles'], '<I').reshape(-1, 3)
        faces.append(indices + sum(map(len, vertices)))
        vertices.append(pos @ build.T @ view.T)

    add('boots', side=-1)
    add('rightBoot', side=1)
    add('body')
    add('trim')
    add('coat', tint)
    add(pose + 'Hands', skin)
    add(pose + 'Sleeves', tint)
    if pose == 'hold':
        add('shoulders', tint)
    if equipment:
        add(['', 'camera', 'pole', 'map'][equipment])
    for name in ['eyes', 'pupils', 'smile', 'brows']:
        add(name, portrait=True)
    add('face', skin, True)
    if style == 2:
        add('spectacles', portrait=True)
    if style >= 4:
        add('features', portrait=True)
    hair_name = ('covered' if hat else '') + 'hair' + str(hair)
    add('cut' if style >= 4 and not hat else hair_name, portrait=True)
    if hat == 1:
        add('cap', tint, True)
        add('capBadge', portrait=True)
    elif hat == 2:
        add('hat', portrait=True)
    return np.vstack(vertices), np.vstack(faces), np.vstack(colors)


def render(scene, material, name, style, equipment):
    xyz, faces, colors = actor(style, equipment)
    mesh = bpy.data.meshes.new(name)
    mesh.from_pydata(xyz.tolist(), [], faces.tolist())
    layer = mesh.color_attributes.new(name='Color', type='FLOAT_COLOR', domain='POINT')
    layer.data.foreach_set('color', colors.astype('f').ravel())
    mesh.materials.append(material)
    obj = bpy.data.objects.new(name, mesh)
    scene.collection.objects.link(obj)
    lo, hi = xyz.min(axis=0), xyz.max(axis=0)
    scene.camera.location = (0, (lo[1] + hi[1])/2, 8)
    scene.camera.data.ortho_scale = max(hi[1]-lo[1], 3 * max(-lo[0], hi[0])) * 1.045
    scene.render.filepath = str(MEDIA / (name + '.png'))
    bpy.ops.render.render(write_still=True)
    bpy.data.objects.remove(obj, do_unlink=True)
    bpy.data.meshes.remove(mesh)


def main():
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    scene.render.engine = 'CYCLES'
    scene.cycles.samples = 48
    scene.cycles.use_denoising = False
    scene.cycles.use_adaptive_sampling = False
    scene.render.film_transparent = True
    scene.render.dither_intensity = 0
    scene.render.use_stamp_date = False
    scene.render.use_stamp_render_time = False
    scene.render.use_stamp_memory = False
    scene.render.use_stamp_filename = False
    scene.render.resolution_x, scene.render.resolution_y = 400, 600
    scene.render.resolution_percentage = 100
    scene.render.image_settings.file_format = 'PNG'
    scene.render.image_settings.color_mode = 'RGBA'
    scene.view_settings.view_transform = 'Standard'
    camera = bpy.data.cameras.new('Portrait')
    camera.type = 'ORTHO'
    scene.camera = bpy.data.objects.new('Portrait', camera)
    scene.collection.objects.link(scene.camera)
    material = bpy.data.materials.new('Trail')
    if bpy.app.version < (5, 0, 0):
        material.use_nodes = True
    nodes, links = material.node_tree.nodes, material.node_tree.links
    nodes.clear()
    attr = nodes.new('ShaderNodeVertexColor')
    attr.layer_name = 'Color'
    emission = nodes.new('ShaderNodeEmission')
    links.new(attr.outputs['Color'], emission.inputs['Color'])
    links.new(emission.outputs[0], nodes.new('ShaderNodeOutputMaterial').inputs['Surface'])
    MEDIA.mkdir(parents=True, exist_ok=True)
    for i, preset in enumerate(PRESETS):
        render(scene, material, f'look_{i}', i, int(preset[3]))
    for i in range(4):
        render(scene, material, f'gear_{i}', 0, i)


if __name__ == '__main__':
    main()
