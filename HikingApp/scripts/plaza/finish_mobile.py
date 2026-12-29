"""Sculpt mobile faces and separate moving parts at clothing seams (Y-up)."""
import numpy as np


def finish(library):
    def read(name):
        mesh=library[name]
        return (np.frombuffer(mesh['vertices'],'<f4').reshape(-1,7).copy(),
                np.frombuffer(mesh['normals'],'<f4').reshape(-1,3).copy(),
                np.frombuffer(mesh['triangles'],'<u4').reshape(-1,3))
    def put(name,v,n,t):
        library[name]=dict(vertices=v.astype('<f4').tobytes(),normals=n.astype('<f4').tobytes(),
                           triangles=t.astype('<u4').tobytes())
    def split(name,mask,other):
        v,n,t=read(name)
        assert np.all(mask[t]==mask[t[:,0:1]])
        for key,take in ((other,mask),(name,~mask)):
            index=np.cumsum(take)-1
            put(key,v[take],n[take],index[t[take[t[:,0]]]])
    # Rotate the upper arm and forearm around different centres.
    split('holdSleeves',np.arange(1440)%720<180,'shoulders')
    split('waveSleeves',np.arange(720)<180,'waveShoulder')
    split('boots',np.arange(3744)>=1872,'rightBoot')
    for key in ('boots','rightBoot'):
        v,n,t=read(key)
        x,y,z=v[:,:3].T
        w=np.clip((.43-y)/.23,0,1)
        x-=(x-np.sign(x)*.19)*.18*w
        z-=.145*w*z
        x+=np.sign(x)*.014*np.exp(-((y-.42)/.13)**2)
        put(key,v,n,t)
    v,n,t=read('face')
    x,y,z=v[:,:3].T
    # Sculpt the socket, soft cheek plane and lower jaw.
    def patch(px,py,w,h):
        return np.exp(-((abs(x)-px)/w)**2-((y-py)/h)**2)*np.clip((z-.10)/.10,0,1)
    blush=patch(.156,1.489,.081,.05)
    socket=patch(.109,1.556,.064,.039)
    z+=.012*blush-.010*socket
    x*=1-.068*np.clip((1.46-y)/.16,0,1)
    v[:,3:6]*=1+blush[:,None]*np.array([.04,-.25,-.19])-.19*socket[:,None]
    x[2504:]*=1.47
    z[2504:]+=.005
    v[2504:,4:6]*=.78
    put('face',v,n,t)
    # Warm sclera, limbal ring, amber iris, pupil and paired catchlights.
    def surfaces(key,parts):
        vertices=[]; normals=[]; faces=[]
        for side in [-1,1]:
            for u,h,d,w,b,l,col in parts:
                offset=len(vertices)
                for ring in range(13):
                    a=np.pi*(ring/12-.5)
                    for k in range(24):
                        r=k*np.pi/12
                        dx,dy,dz=np.cos(a)*np.cos(r),np.sin(a),np.cos(a)*np.sin(r)
                        X=u*side+w*dx
                        Z=d+l*dz-.315*(X-side*.106)*side
                        vertices.append([X,h+b*dy,Z,*((np.array(col)/255)**2.2),1])
                        normal=np.array([dx/w+.315*side*dz/l,dy/b,dz/l])
                        normals.append(normal/np.linalg.norm(normal))
                        if ring:
                            i=offset+24*ring+k
                            j=offset+24*ring+(k+1)%24
                            faces.extend([(i-24,i,j),(i-24,j,j-24)])
        put(key,np.asarray(vertices),np.asarray(normals),np.asarray(faces))
    surfaces('eyes',[(.106,1.554,.291,.053,.043,.02,(255,242,219)),
                     (.106,1.567,.291,.055,.036,.016,(73,40,28))])
    surfaces('pupils',[(.102,1.554,.309,.034,.039,.007,(49,26,20)),
                       (.102,1.551,.313,.030,.034,.006,(129,68,34)),
                       (.102,1.558,.318,.024,.028,.004,(25,17,24)),
                       (.091,1.573,.323,.009,.009,.004,(255,255,248)),
                       (.115,1.542,.323,.004,.004,.002,(250,185,107))])
    v,n,t=read('brows')
    v[:,1]+=.008*np.sign(v[:,0])
    put('brows',v,n,t)
    v,n,t=read('smile')
    v[:,1]=1.466+(v[:,1]-1.466)*.82+.045*v[:,0]
    v[:,2]+=.003
    put('smile',v,n,t)
    for key in ('hair0','hair1','hair2'):
        v,n,t=read(key)
        x,y,z=v[:,:3].T
        w=np.clip((y-1.6)/.17,0,1)
        x-=w*(.046+.028*np.sin(27*x+4*z))
        y+=.016*w*np.sin(16*x+7*z)
        v[:,3:6]*=1+.18*np.sin(95*x[:,None]+46*y[:,None])
        put(key,v,n,t)
    from outfits import outfits, fit_accessories
    outfits(read, put)
    fit_accessories(read, put)
    from expedition import expedition
    expedition(read,put)
    return library
