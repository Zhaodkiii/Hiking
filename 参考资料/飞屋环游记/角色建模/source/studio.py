
owners={}
scene=bpy.context.scene
def obj(name,data=None,parent=None,loc=(0,0,0)):
    o=bpy.data.objects.new(name,data)
    bpy.context.collection.objects.link(o)
    o.parent=parent;o.location=loc
    return o
for name,x,y,yaw,h in [('Carl',-.788,0,.219,1.5),('Russell',.814,-.087,-.241,1.234),('Kevin',-1.869,.19,1.152,2.133),('Dug',2.083,-.072,-.488,.898)]:
    root=obj(name,loc=(x,y,0))
    root.rotation_euler.z=yaw
    head=obj('Head'+name,parent=root,loc=(0,0,h))
    owners[name]=(root,head,h)
mats={}
for name,(v,f,c) in parts.items():
    if '@' in name:continue
    who,part=name.split('.')
    root,head,h=owners[who]
    geo=bpy.data.meshes.new(name)
    geo.from_pydata(v,[],f)
    geo.update()
    upper=part in ['head','hair','nose','glasses','eye','iris','brows','lids','cap','mouth','beak','ears']
    ob=obj(name,geo,head if upper else root,(0,0,-h if upper else 0))
    targets=[t for t in parts if t.startswith(name+'@')]
    if targets:
        ob.shape_key_add(name='Basis')
        for t in targets:
            sk=ob.shape_key_add(name=t.split('@')[1],from_mix=False)
            sk.data.foreach_set('co',np.asarray(parts[t][0],dtype='f').ravel())
            sk.value=0
    geo.polygons.foreach_set('use_smooth',np.ones(len(f),dtype=bool))
    rgb=np.frombuffer(b''.join(c),dtype='u1').reshape(-1,3)/255
    xyz=np.asarray(v)
    if who in ['Carl','Russell'] and part in ['nose','skin','head','lids','restHand','waveHand','caneHand']:
        # Warmth follows the anatomy in local head coordinates; the shadow
        # around the orbit is deliberately cooler than the central cheek.
        x,z,y=xyz.T.copy()
        if who=='Carl':
            x-=.061
            y+=.065+.061*x
            z+=.108
        else:
            x+=.043
            y-=.124*x
            z+=.058*x
        def glaze(cx,cy,wx,wy,shade,weight):
            g=np.exp(-((np.abs(x)-cx)/wx)**2-((y-cy)/wy)**2)[:,None]
            return g*np.array(shade)[None,:]*weight
        shift=np.zeros_like(rgb)
        if who=='Carl' and part in ('head','lids'):
            shift+=glaze(.22,1.393,.119,.112,[.016,-.112,-.082],.66)
            shift+=glaze(.149,1.483,.142,.059,[-.103,-.116,-.096],.63)
            shift+=glaze(.169,1.454,.086,.018,[.062,.034,.028],.63)
            shift+=glaze(.096,1.62,.175,.082,[.031,-.044,-.03],1)
            shift+=glaze(.343,1.491,.064,.122,[.033,-.137,-.1],.63)
            shift+=glaze(0,1.186,.43,.091,[-.119,-.079,-.031],.95)
            shift+=glaze(.001,1.349,.177,.047,[-.061,-.099,-.065],.57)
        if who=='Carl' and part=='nose':
            shift+=glaze(.002,1.408,.121,.073,[.021,-.091,-.045],.67)
            shift+=glaze(.04,1.491,.077,.045,[.081,.087,.062],1)
        if who=='Russell' and part in ('head','lids'):
            shift+=glaze(.21,1.215,.093,.085,[.009,-.185,-.076],.96)
            shift+=glaze(.034,1.26,.05,.044,[0,-.077,-.038],.7)
            shift+=glaze(.355,1.223,.048,.102,[0,-.146,-.082],.84)
            shift+=glaze(.085,1.352,.087,.054,[-.098,-.122,-.081],.72)
            shift+=glaze(.137,1.281,.069,.036,[.025,.033,.036],1)
            shift+=glaze(.001,1.157,.132,.087,[-.014,-.071,-.032],1)
        if part=='lids':shift*=.18
        if part in ('skin','restHand','caneHand','waveHand'):
            shift+=glaze(.51,.865,.12,.056,[.02,-.064,-.054],.85) if part=='caneHand' else glaze(.748,1.39,.24,.063,[0,-.079,-.027],1)
            shift+=glaze(.46,.54,.19,.154,[.02,-.084,-.05],.93)
        pattern=np.sin(129*x+np.sin(y*62))*np.sin(113*y+np.sin(z*81))
        shift+=pattern[:,None]*np.array([.005,.009,.009])
        rgb=np.clip(rgb+shift,0,1)
    base=geo.color_attributes.new(name='Base',type='FLOAT_COLOR',domain='POINT')
    base.data.foreach_set('color',np.column_stack((rgb**2.2,np.ones(len(v)))).astype('f').ravel())
    mt='glass' if part in ['eye','iris','glasses'] else 'cloth' if part in ['cap','suit','pack'] else 'hair' if part=='hair' or who=='Dug' else 'skin' if part in ['head','skin','nose','lids','restHand','waveHand','caneHand'] else 'matte'
    if mt not in mats:
        mat=bpy.data.materials.new(mt);mat.use_nodes=True
        mats[mt]=mat
        nt=mat.node_tree
        bs=nt.nodes.get('Principled BSDF')
        bs.inputs['Roughness'].default_value={'glass':.24,'cloth':.83,'skin':.55}.get(mt,.63)
        if mt=='skin':
            bs.inputs['Subsurface Weight'].default_value=.235
            bs.inputs['Subsurface Scale'].default_value=.018
        vc=nt.nodes.new('ShaderNodeVertexColor');vc.layer_name='Base';vc.location=(-540,320)
        nt.links.new(vc.outputs[0],bs.inputs[0])
        if mt in ['cloth','hair','skin']:
            noise=nt.nodes.new('ShaderNodeTexNoise')
            noise.location=(-790,-100)
            noise.inputs['Scale'].default_value=152
            noise.inputs['Detail'].default_value=2
            bump=nt.nodes.new('ShaderNodeBump')
            bump.location=(-320,-125)
            bump.inputs['Distance'].default_value=.005 if mt=='cloth' else .00095
            bump.inputs['Strength'].default_value=.55 if mt=='cloth' else .27
            nt.links.new(noise.outputs[0],bump.inputs['Height'])
            nt.links.new(bump.outputs[0],bs.inputs['Normal'])
    geo.materials.append(mats[mt])

proof=draft
if not proof:
    bpy.ops.export_scene.gltf(filepath=str(out/'UpCast.glb'),export_format='GLB',
        export_animations=False,export_materials='EXPORT',export_vertex_color='ACTIVE',export_yup=True)
for o in scene.objects:
    if o.type=='MESH' and o.data.shape_keys:
        keys=o.data.shape_keys.key_blocks
        if 'Smile' in keys:keys['Smile'].value=.62 if 'Carl.' in o.name else .68
def aim(ob,p):
    ob.rotation_euler=(Vector(p)-ob.location).to_track_quat('-Z','Y').to_euler()
camera=obj('Portrait',bpy.data.cameras.new('Portrait'),loc=(0,-10,2.23))
camera.data.type='ORTHO'
camera.data.ortho_scale=5.76
aim(camera,(0,0,1.205))
scene.camera=camera
def light(name,loc,power,size,color):
    source=bpy.data.lights.new(name,'AREA')
    source.energy=power
    source.shape='DISK'
    source.size=size
    source.color=color
    ob=obj(name,source,loc=loc)
    aim(ob,(0,0,.9))
light('Morning',(-3.9,-4.2,5.9),865,1.32,(1,.819,.644))
light('Lake bounce',(4.2,-3,3.3),116,4,(.69,.863,1))
light('Rim',(1.2,2.2,4.81),1290,2.09,(1,.883,.66))
world=bpy.data.worlds.new('Open sky')
world.use_nodes=True
world.node_tree.nodes.get('Background').inputs[0].default_value=(.59,.7,.87,1)
world.node_tree.nodes.get('Background').inputs[1].default_value=.145
scene.world=world
bpy.ops.mesh.primitive_plane_add(size=200,location=(0,0,-.007))
floor=bpy.context.object
floor.name='Soft sage'
mat=bpy.data.materials.new('Soft sage')
mat.diffuse_color=(.39,.585,.478,1)
mat.roughness=.82
floor.data.materials.append(mat)
# Keep film-only weave out of the mobile shader. Object-space avoids swimming in close-ups.
for kind,mat in mats.items():
    if kind not in ('hair','skin','cloth'): continue
    nt=mat.node_tree
    bs=nt.nodes.get('Principled BSDF')
    tex=next(n for n in nt.nodes if n.type=='VERTEX_COLOR')
    coord=nt.nodes.new('ShaderNodeTexCoord');coord.location=(-1100,-130)
    noise=next(n for n in nt.nodes if n.type=='TEX_NOISE')
    nt.links.new(coord.outputs['Object'],noise.inputs[0])
    noise.inputs['Scale'].default_value=154 if kind=='cloth' else 224
    tint=nt.nodes.new('ShaderNodeMixRGB');tint.blend_type='MULTIPLY';tint.location=(-220,220)
    tint.inputs[0].default_value={'cloth':.43,'hair':.24,'skin':.085}[kind]
    nt.links.new(tex.outputs[0],tint.inputs[1])
    nt.links.new(noise.outputs[0],tint.inputs[2])
    nt.links.new(tint.outputs[0],bs.inputs[0])
    if kind=='cloth':
        bs.inputs['Sheen Weight'].default_value=.14
scene.render.engine='CYCLES'
scene.cycles.samples=4 if proof else 15
scene.cycles.max_bounces=4
scene.cycles.use_denoising=True
scene.view_settings.view_transform='AgX'
scene.view_settings.look='AgX - Medium High Contrast'
scene.render.resolution_x=1250 if proof else 2784
scene.render.resolution_y=618 if proof else 1378
scene.render.resolution_percentage=100
scene.render.image_settings.file_format='PNG'
scene.render.filepath='/tmp/plaza/upreview.png' if proof else str(out/'飞屋小队.png')
if not proof:
    bpy.context.preferences.filepaths.save_version=0
    bpy.ops.wm.save_as_mainfile(filepath=str(out/'UpCast.blend'),compress=True)
if proof and os.getenv("MACRO"):
    sc=scene
    sc.render.resolution_x=544
    sc.render.resolution_y=468
    dest=Path('/tmp/plaza')
    camera=sc.camera
    for o in scene.objects:
        if o.type=='MESH' and o.data.shape_keys:
            for sk in o.data.shape_keys.key_blocks:
                if sk.name in ['WaveIn','Grip']:sk.value=.94
    exec((here/'macro.py').read_text())
else:
    bpy.ops.render.render(write_still=True)
