"""Object-space hair geometry. Dense wisps follow the groom and leave the core visible."""
import bpy
import numpy as np

def strands(title, material, xyz, radii):
    curves=bpy.data.hair_curves.new(title)
    curves.add_curves([len(p) for p in xyz])
    curves.position_data.foreach_set('vector',np.concatenate(xyz).astype('f').ravel())
    attr=curves.attributes.new("radius","FLOAT","POINT")
    attr.data.foreach_set("value",np.concatenate(radii).astype("f").ravel())
    curves.materials.append(material)
    o=bpy.data.objects.new(title,curves);bpy.context.collection.objects.link(o)
    return o

class Groom:
    def __init__(self):
        self.rng=np.random.default_rng(79)
        self.pts=[];self.r=[]
    def add(self, path, front, phase, twist):
        # Fan related hairs around each sub-lock, then loosen their tips.
        f=self.rng
        n=44 if front else 25
        k=n*9
        t=np.linspace(0,1,len(path))[None,:]
        def cl(a,b):return np.repeat(f.uniform(a,b,(n,1)),9,axis=0)
        def var(a,b):return f.uniform(a,b,(k,1))
        c,e,g,r=[np.array(x) for x in zip(*path)]
        env=np.maximum(0,np.sin(t*np.pi))**.68
        a=cl(0,6.283)+var(-.18,.18)+cl(-.58,.58)*t-twist*t
        a+=cl(.02,.13)*np.sin(7*t+cl(0,6.28))+var(-.09,.09)*np.sin(t*12+var(0,6.28))
        u=a+twist*t+.12*np.sin(phase+6*t)
        ridge=1+.037*np.sin(3*u+phase)+.038*np.sin(6*u+.3*phase)+.037*np.cos(9*u+phase)
        loose=(var(0,1)**5)*var(.34,1.32)
        radius=r*ridge*cl(.86,1.06)+env*(var(-.07,.23)+loose)+t**5*cl(.01,.72)
        radius+=np.sin(t*16+var(0,6.28))*var(.008,.065)
        pt=c+(e*np.cos(a)[:,:,None]+g*np.sin(a)[:,:,None])*radius[:,:,None]
        pt+=f.normal(0,.028,pt.shape)
        rad=var(.011,.031)*(1-t**4*.97)/(1+loose)
        self.pts.extend(pt);self.r.extend(rad)
    def finish(self):
        m=bpy.data.materials.new('Walnut • individual strands');m.use_nodes=True;m.diffuse_color=(.079,.031,.014,1)
        nt=m.node_tree;bs=nt.nodes['Principled BSDF']
        bs.inputs['Roughness'].default_value=.54
        bs.inputs['Specular IOR Level'].default_value=.24
        bs.inputs['Sheen Weight'].default_value=.22
        bs.inputs['Sheen Tint'].default_value=(.51,.29,.16,1)
        hi=nt.nodes.new('ShaderNodeHairInfo');hi.location=(-740,50)
        ramp=nt.nodes.new('ShaderNodeValToRGB');ramp.location=(-455,90)
        for x,v in [(0,(.019,.006,.004)),(.59,(.093,.038,.019)),(1,(.28,.132,.071))]:
            el=ramp.color_ramp.elements.new(x) if x==.59 else ramp.color_ramp.elements[int(x>0)*-1]
            el.color=(*v,1)
        nt.links.new(hi.outputs['Random'],ramp.inputs[0]);nt.links.new(ramp.outputs[0],bs.inputs['Base Color'])
        strands("Hair • 04 | Loose curls",m,self.pts,self.r)
