"""Separate islands at existing clothing seams, keeping every expression target aligned."""
import numpy as np

def articulate(lib):
    def arrays(part):
        return (np.frombuffer(part['vertices'],'<f4').reshape(-1,7).copy(),
                np.frombuffer(part['normals'],'<f4').reshape(-1,3).copy(),
                np.frombuffer(part['triangles'],'<u4').reshape(-1,3))
    def encode(v,n,t):
        return dict(vertices=v.tobytes(),normals=n.tobytes(),triangles=t.astype('<u4').tobytes())
    for key,part in list(lib.items()):
        who,label=key.lstrip('@').split('.')[:2]
        v,n,t=arrays(part)
        x,h,z=v[:,:3].T
        if who in ('Carl','Russell') and label=='head':
            # Soft cheek flush defined in head space. Use the same mask for all visemes.
            ref=arrays(lib[who+'.head'])[0]
            rx,rh,rz=ref[:,:3].T
            cheekX,cheekY,center,depth=(.222,1.36,.064,.43) if who=='Carl' else (.176,1.241,-.043,.20)
            blush=np.exp(-((abs(rx-center)-cheekX)/.10)**2-((rh-cheekY)/.077)**2)*np.clip((rz-depth)/.09,0,1)
            v[:,3:6]*=1+blush[:,None]*np.array([.035,-.23,-.13])
        if who=='Russell' and label=='iris':
            x+=np.sign(x+.043)*.005
        if label!='suit':
            lib[key]=encode(v,n,t)
            continue
        # Original builder emits connected triangle islands in drawing order.
        # Keep knees, sock stripes and independent boot laces with the same hip.
        limit=np.zeros(len(x),int)
        np.maximum.at(limit,t.min(1),t.max(1))
        ends=np.flatnonzero(np.maximum.accumulate(limit)<=np.arange(len(x)))+1
        joint=np.zeros(len(x),int)
        for lo,hi in zip([0]+list(ends[:-1]),ends):
            q=v[lo:hi,:3]
            low,high=q[:,1].min(),q[:,1].max()
            if (who=='Russell' and low<.344 and high<.62) or (who=='Carl' and low<.24 and high<.86):
                joint[lo:hi]=1 if q[:,0].mean()<0 else 2
        if who=='Russell':
            # Undo the baked airborne heel pose. The runtime drives the leg from the hip.
            w=np.clip((.50-h)/.19,0,1)
            w=w*w*(3-2*w)*(joint==2)
            z+=w*.071
            h-=w*(.149-.365*(z+.028))
            x-=w*.077
            for j in (1,2):
                sel=joint==j
                h[sel]-=h[sel].min()-.009
        assert np.all(joint[t]==joint[t[:,0:1]])
        for j,name in enumerate(('suit','leftLeg','rightLeg')):
            take=joint==j
            assert take.any()
            idx=np.cumsum(take)-1
            sub=idx[t[joint[t[:,0]]==j]]
            lib[key.replace('suit',name)]=encode(v[take],n[take],sub)
    return lib
