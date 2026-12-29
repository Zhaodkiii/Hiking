"""Adult expedition cast. Same mobile attachment coordinates as the classic looks."""
import numpy as np
from outfits import Garment, linear


def face(read, put, i):
    k = i-4
    features = Garment()
    v,n,t = read('face')
    x,y,z = v[:,:3].T
    # Taper below the cheekbone, lengthen the lower face, define a nasal bridge.
    jaw = np.clip((1.522-y)/.202,0,1)
    x *= 1 - jaw*[.30,.235,-.02][k]
    y -= jaw*[.017,.009,.024][k]
    def plane(u,h,a,b):
        return np.exp(-((abs(x)-u)/a)**2-((y-h)/b)**2)*np.clip((z-.14)/.084,0,1)
    z += .026*plane(0,1.534,.034,.085) + .014*plane(.154,1.497,.065,.04)
    z -= .011*plane(.11,1.561,.062,.036)
    z += .016*plane(0,1.386,.066,.052)
    v[:,3:6] *= 1-plane(.143,1.483,.072,.055)[:,None]*[.016,.22,.12]
    x[2504:] *= [.94,1.18,1.57][k]
    y[2504:] = 1.493+(y[2504:]-1.506)*[1.55,1.57,1.82][k]
    z[2504:] += .008
    if i == 6:
        weight = np.clip((1.42+.96*x*x-y)/.046,0,1)
        weight[2112:] = 0
        v[:,3:6] = v[:,3:6]*(1-weight[:,None]) + weight[:,None]*linear('a7acb3')
    put('face'+str(i),v,n,t)
    for part in ['eyes','pupils','brows','smile']:
        v,n,t = read(part)
        x,y,z = v[:,:3].T
        if part in ('eyes','pupils'):
            dx = (x-np.sign(x)*.106)*[.09,-.07,-.13][k]
            x += dx
            y[:] = 1.555 + (y-1.554)*[.97,.83,.70][k]+(abs(x)-.106)*.126
            z += .004-dx*np.sign(x)*.36
            if part=='pupils':
                for j in (312,1872):
                    v[j:j+312,3:6] = linear(['148390','985434','476273'][k])
                    v[j:j+312,3:6] *= np.clip(1.12-(y[j:j+312,None]-1.548)*15,.65,1.65)
        if part == 'brows':
            y -= .012
            y += (abs(x)-.11)*[.11,-.04,-.26][k]
            z += .009
            if i == 6:
                v[:,3:6] = linear('676476')
        if part == 'smile':
            x *= [.97,1.15,.95][k]
            y[:] = 1.435 + (y-1.458)*[.55,.88,.65][k]
            z += .005
        put(part+str(i),v,n,t)
    for side in (-1,1):
        # Lash line and wing follow the natural slope of the socket.
        if i != 6:
            a = np.linspace(-1.22,1.55,16)
            features.cord(np.c_[side*(.106+.056*np.sin(a)), 1.558+[.04,.033][k]*np.cos(a)+.007*np.sin(a),
                                .304-.017*np.sin(a)],.0045,'3b2328')
        if i==4:
            # Recessed temple studs, aqua optic and three tapered lines per side.
            features.oval((side*.304,1.54,.085),(.048,.076,.065),'233348',.7)
            features.oval((side*.34,1.54,.086),(.018,.049,.042),'72e1dd')
            for j in range(2):
                features.cord([(side*.15,1.488-j*.013,.288),(side*.188,1.461-j*.014,.258),
                               (side*.23,1.48-j*.014,.218)],.0037,['21798b','99fafa'][j])
        if i==5:
            features.oval((side*.313,1.462,.08),(.015,.017,.018),'ffd497')
            for j in range(3):
                features.oval((side*(.134+.016*j),1.498-.007*(j%2),.302-.008*j),(.005,.004,.005),'71382a')
        if i==6:
            features.oval((side*.045,1.46,.312),(.061,.021,.024),'999394')
            features.oval((side*.246,1.446,.115),(.046,.114,.058),'a5a4ab')
    if i==6:
        features.oval((0,1.325,.214),(.172,.081,.085),'a6a0a1')
    if i==4:
        for side in (-1,1):
            features.cord([(side*.054,1.578,.315),(side*.097,1.607,.301),
                           (side*.15,1.599,.278),(side*.174,1.588,.258)],.003,'a6695b')
            features.cord([(side*.012,1.478,.346),(side*.024,1.48,.339)],.0033,'9e5446')
            features.cord([(side*.062,1.449,.306),(side*.038,1.43,.314),
                           (side*.01,1.425,.317)],.006,'d4827b')
    put('features'+str(i),*features.data())


def haircut(put, i):
    g=Garment()
    base,shine=[('172039','34436c'),('351b26','6d3731'),('a2a5ae','e6e0d3')][i-4]
    g.oval((0,1.631,-.063),(.329,.297,.309),base)
    for side in [-1,1]:
        if i==4:
            # Scalloped, tapered bob with a side part. The fringe follows
            # the brow line and the longer ends fan behind the jaw.
            a = np.linspace(-.56,1.69,50)
            rows = []
            for f in np.linspace(.01,1,22):
                w = np.sin(f*1.73)**.76
                y = 1.93-f*(.71-.095*(side==1)+.025*np.cos(14*a))
                x = side*(.323+.009*np.sin(a*24+f*2))*np.cos(a)*w
                z = -.335*np.sin(a)*w+.031*f
                rows.append(np.stack((x,y,z),axis=-1))
            g.panel(np.array(rows),base)
            for j in range(8):
                u = j/8
                path = []
                for f in np.linspace(0,1,14):
                    x = -.089*(1-f)+side*(.30-.022*u)*f
                    y = 1.855-.21*f+.068*np.sin(f*3)-.091*u
                    z = .256-.17*x*x-.072*f*f-.11*u*f
                    path.append((x,y,z))
                g.cord(path,.037,base if j%4 else '273452')
            for j in range(4):
                g.cord([(side*.24,1.77,.197),(side*(.273+j*.009),1.599,.169),
                        (side*(.288+j*.009),1.424,.142),(side*.266,1.302,.119)],.017,base)
        if i==5:
            g.oval((side*.254,1.692,.039),(.071,.126,.104),base)
        if i==6:
            g.oval((side*.28,1.651,.03),(.052,.156,.101),base)
            for j in range(7 if side == 1 else 0):
                u = j/7
                g.cord([(-.277,1.676+.082*u,.087),(-.153,1.743+.107*u,.226),
                        (.017,1.767+.106*u,.243),(.184,1.732+.134*u,.195),
                        (.274,1.711+.105*u,.089)],.044,shine if j%3 else base)
            for j in range(6):
                a = j*.22
                g.oval((side*.25*np.cos(a),1.426-.082*np.sin(a),.149+.092*np.sin(a)),
                       (.061,.086,.057),'929198')
    if i==5:
        g.oval((0,1.919,-.16),(.161,.143,.146),base)
        for j in range(9):
            a=j*2*np.pi/9
            g.oval((.133*np.sin(a),1.929+.092*np.cos(a),-.157),(.065,.073,.106),base)
        g.band(0,0,[(1.652,.316,.301),(1.663,.341,.319),(1.726,.328,.312),(1.736,.313,.296)],'e35745')
        g.band(0,0,[(1.673,.343,.32),(1.686,.341,.321)],'ffce7a')
    put('cut'+str(i),*g.data())


def outfit(read, put, i, rise):
    k=i-4
    seed=[2,0,0][k]
    for key in ('boots','rightBoot'):
        v,n,t = read(key+str(seed))
        x,y,z = v[:,:3].T
        w = np.clip((y-.24)/.51,0,1)
        side = -1 if key=='boots' else 1
        x[:] = side*.167+(x-side*.167)*[.78,.72,1][k]
        z *= [.86,.82,1][k]
        # Colour-block the technical leggings and shoe uppers.
        if i in (4,5):
            v[y>.27,3:6] = linear(['263047','34304b'][k])
            v[y<.26,3:6] = linear(['182535','f1e5dd'][k])
            v[(y>.055)&(y<.135),3:6] = linear(['415a73','e25447'][k])
            v[(y>.3)&(y<.5)&(abs(x)>.203),3:6] = linear(['43cfc6','ff9767'][k])
        y += rise*w
        g=Garment()
        if i in (4,5):
            sole,upper,accent = ('182431','24415e','68efe6') if i==4 else ('f9ead7','be443f','ffb365')
            x0=side*.172
            g.band(x0,0,[(.145,.086,.114),(.225,.10,.117),(.331,.09,.108),(.46,.114,.14),
                    (.541,.117,.143),(.605,.108,.126),(.775,.137,.164),(.976,.149,.161),
                    (1.122,.138,.154)],'24263c',folds=.015)
            for h in (.36,.384):
                g.band(x0,0,[(h,.107,.13),(h+.012,.109,.132)],accent)
            g.oval((x0,.056,.047),(.122,.049,.208),sole,.55)
            g.oval((x0,.114,.048),(.117,.067,.204),upper,.65)
            g.band(x0,0,[(.081,.112,.164),(.16,.114,.152),(.234,.10,.124)],upper)
            for h in range(3):
                g.cord([(x0-.069,.141+h*.024,.179-h*.023),(x0,.143+h*.024,.192-h*.021),
                        (x0+.069,.144+h*.024,.18-h*.023)],.007,accent)
            g.cord([(side*.27,.46,.064),(side*.282,.625,.05),(side*.302,.94,.045)],.009,accent)
            put(key+str(i),*g.data())
            continue
        if i==6:
            g.band(side*.18,0,[(.18,.124,.16),(.24,.14,.16),(.32,.147,.145)],'405673')
            g.band(side*.18,0,[(.3,.147,.158),(.334,.149,.15)],'e69836')
        put(key+str(i),*g.data((v,n,t)))
    v,n,t=read('pole')
    y=v[:,1]
    y -= rise*np.clip((.646-y)/.47,0,1)
    put('pole'+str(i),v,n,t)
    for part in ('coat','body'):
        v,n,t=read(part)
        x,y,z=v[:,:3].T
        x *= 1-[.19,.145,-.04][k]*np.exp(-((y-.867)/.18)**2)
        y += [.03,.086,-.061][k]*np.clip((1.12-y)/.4,0,1)
        put(part+str(i),v,n,t)
    g=Garment()
    g.band(0,0,[(1.164,.145,.178),(1.252,.163,.172),(1.376,.115,.119)],['29374c','742f2b','2c3345'][k])
    if i==4:
        g.band(0,0,[(.76,.277,.24),(.78,.299,.251),(.869,.28,.247)],'19283e')
        g.oval((0,.822,.25),(.061,.036,.017),'70eee8',.45)
        for side in (-1,1):
            g.cord([(side*.034,.849,.246),(side*.147,1.058,.22),(side*.209,1.228,.195)],.035,'283855')
            g.cord([(side*.037,.85,.274),(side*.146,1.056,.258),(side*.201,1.22,.227)],.009,'77f5ed')
    if i==5:
        for side in (-1,1):
            g.oval((side*.172,1.044,.213),(.085,.166,.062),'33374b',.55)
            g.oval((side*.169,1.096,.273),(.047,.014,.009),'fff3d4',.44)
        g.band(0,0,[(.757,.271,.208),(.774,.303,.243),(.824,.288,.242)],'252639')
    if i==6:
        g.band(0,0,[(1.115,.178,.206),(1.177,.286,.276),(1.245,.258,.284),(1.291,.21,.231)],'bb402b')
        g.band(0,0,[(.66,.318,.233),(.725,.342,.249)],'273445')
        for f in np.arange(5):
            a = np.linspace(0,np.pi*2,28)
            g.cord(np.c_[.21+(.107-f*.011)*np.sin(a),.87+(.151-f*.011)*np.cos(a),.262+.003*np.cos(8*a)],.008,'ef9e35')
        g.oval((.21,1.004,.267),(.039,.031,.018),'4f342f',.4)
    put('trim'+str(i),*g.data())


def expedition(read,put):
    for i,rise in enumerate((.33,.28,.21),4):
        face(read,put,i)
        haircut(put,i)
        outfit(read,put,i,rise)

    for i in (3,5):
        g=Garment()
        for part in ('eyes','pupils'):
            v,n,t=read(part+str(i))
            keep=v[:,0] > 0
            idx=np.cumsum(keep)-1
            tri=idx[t[keep[t].all(axis=1)]]
            g.parts.append((v[keep],n[keep],tri+g.count))
            g.count+=keep.sum()
        a=np.linspace(-1,1,19)
        g.cord(np.c_[-.107+.054*a,1.559-.018*a*a,.311+.016*a-.006*a*a],.007,'37232a')
        put('wink'+str(i),*g.data())
