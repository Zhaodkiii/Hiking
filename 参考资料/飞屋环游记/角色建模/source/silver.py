# A sculpted continuous foundation, with finer fibres following a curved part.
group('Carl.hair')
oval(0,1.783,.056,.343,.163,.329,'dbd6d0',0,.78)
for side in both:
    oval(.301*side,1.714,.063,.062,.166,.235,'dbd6d0',-.18*side,.82)
    tuft([(.315*side,1.573,.238,.025),(.321*side,1.738,.283,.057),
          (.268*side,1.824,.311,.068),(.166*side,1.868,.26,.052)],hair,16)
def wave(t,fluff=0):
    b=sin(t*2.3)
    z=.369-.475*t**1.44
    return [(-.288,1.734+.048*t,z-.09,.022),
        (-.228,1.818+.08*b,z+.006,.061),
        (-.126,1.851+.091*b+fluff,z+.032,.073),
        (.036,1.822+.116*b,z+.028,.068),
        (.197,1.825+.107*b+.008*sin(t*9),z+.009,.062),
        (.295,1.836+.061*b,z-.021,.037),
        (.326,1.837+.058*b,z-.084,.005)]
for t in np.linspace(0,1,14):
    sweep(wave(t),hair,14)
unify('ece7e1',.0055,7400)
from mathutils.bvhtree import BVHTree
shell=BVHTree.FromPolygons(points,faces)
# Trace roots directly on the cap, letting tips break the silhouette.
for i in range(194):
    a=rand(-.57,1.56)
    flight=rand(.004,.027)
    path=[]
    for j in range(20):
        t=j/19
        x=-.274+.586*t
        slope=a+.091*sin(t*6+a*2)+.16*t
        normal=Vector((-.16*(1-t)**2,-cos(slope),sin(slope)))
        base=Vector((x,-.105,1.806))
        p=shell.ray_cast(base+.65*normal,-normal)[0]
        if not p:continue
        p+=normal*(.001+flight*t**4)
        r=(.0011+.0015*(i%7==0))*sin(pi*t)**.46+.00023
        path.append((p.x,-.018*t**3+p.z,-p.y,r))
    if len(path)>5:
        x,h,d,_=path[-1]
        path.append((x+rand(.016,.074),h+rand(-.012,.043),d-.067,.0002))
        tuft(path,pick(['ded8d0','fffaf4','d2c9bf','faf6ee','f7ebe3']),5,1)
for side in both:
    for j in range(82):
        t=j/81
        path=[]
        for k in range(16):
            u=k/15
            d=.322-.438*u
            h=1.60+.20*t+.049*sin(pi*u)-.035*u+.009*sin(14*t+u)
            p=shell.ray_cast(Vector((side*.57,-d,h)),Vector((-side,0,0)))[0]
            if p:path.append((p.x+side*.001,h,d,.0003+.0016*sin(pi*u)))
        if len(path)>4:tuft(path,pick(['f9f6ef','d1c6bc','ede6df','fffefa']),5,1)
