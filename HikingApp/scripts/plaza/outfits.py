"""Four interchangeable trail outfits. Coordinates are metres in the mobile Y-up rig."""
import numpy as np


def linear(rgb):
    return (np.array(list(bytes.fromhex(rgb))) / 255.) ** 2.2


class Garment:
    """Joined draw call for a garment's panels, rounded piping and hardware."""
    def __init__(self):
        self.parts = []
        self.count = 0

    def panel(self, xyz, color):
        rows, n, _ = xyz.shape
        mid = np.arange((rows - 1) * n)
        end = mid + 1 - n * ((mid + 1) % n == 0)
        triangles = np.vstack((np.c_[mid, end, end+n], np.c_[mid, end+n, mid+n]))
        along = np.roll(xyz, -1, 1) - np.roll(xyz, 1, 1)
        normals = np.cross(along, np.gradient(xyz, axis=0)).reshape(-1, 3)
        normals /= np.maximum(1.e-10, np.linalg.norm(normals, axis=1, keepdims=True))
        light = .8 + .18 * normals[:, 1:2]
        vertices = np.c_[xyz.reshape(-1, 3), light * linear(color), np.ones(rows*n)]
        self.parts.append((vertices, normals, triangles + self.count))
        self.count += len(vertices)

    def oval(self, center, radii, color, power=1):
        t = np.linspace(-1.564, 1.564, 11)[:, None]
        a = np.arange(24)*np.pi/12
        xyz = np.stack((np.cos(t)*np.sin(a), np.sin(t)+0*a, np.cos(t)*np.cos(a)), axis=-1)
        self.panel(center + radii * np.sign(xyz)*abs(xyz)**power, color)

    def band(self, x, z, rows, color, power=.9, folds=0):
        a = np.arange(32)*np.pi/16
        def f(v): return np.sign(v)*abs(v)**power
        rings = []
        for y, w, d in rows:
            ripple = 1 + folds*np.sin(7*a+11*y)
            rings.append(np.stack((x+w*f(np.sin(a))*ripple, y+0*a, z+d*f(np.cos(a))*ripple),axis=-1))
        self.panel(np.array(rings), color)

    def cord(self, points, r, color):
        tangent = np.gradient(np.array(points), axis=0)
        tangent /= np.linalg.norm(tangent, axis=1, keepdims=True)
        axis = np.eye(3)[np.argmin(np.max(abs(tangent), axis=0))]
        u = np.cross(tangent, axis)
        u /= np.linalg.norm(u, axis=1, keepdims=True)
        v = np.cross(tangent, u)
        a = np.arange(10)[:, None] * np.pi/5
        self.panel(np.array(points)[:, None] + r*(u[:, None]*np.cos(a)+v[:, None]*np.sin(a)), color)

    def data(self, base=None):
        if base is not None:
            v,n,t = base
            self.parts.append((v,n,t+self.count))
        return tuple(np.vstack(s) for s in zip(*self.parts))


def legs(read, put, style):
    # Each last has its own heel, shaft, outsole, lace and tread profile.
    for side, key in [(-1, 'boots'), (1, 'rightBoot')]:
        v,n,t = read(key)
        assert np.all(t[t.min(axis=1)<384] < 384)
        t = t[t.min(axis=1)>=384]-384
        v,n = v[384:],n[384:]
        x,y,z = v[:, :3].T
        width, height, length, sole, leather, laces = [
            (1.04,1.12,1.05,'322935','9b4b2a','ffb445'),
            (.88,1.22,.91,'542e29','863e2e','ffdd9d'),
            (.96,.88,.97,'392d2c','5d4230','d3894c'),
            (.93,.68,.98,'f5ebc8','155475','ffb834')
        ][style]
        x[:] = side*.19 + width*(x-side*.19)
        z *= length
        y *= height
        v[:,3:6] = linear(laces)
        v[:192,3:6] = linear(sole)
        v[192:416,3:6] = linear(leather)
        v[416:528,3:6] = linear(sole)*.55
        v[:,3:6] *= (.82+.17*n[:,1:2])
        g = Garment()
        cx,cz = .176*side,-.024*side
        if style == 0:
            # Heavyweight tapered cargos, bellows pockets, contrast buckles.
            g.band(cx,cz,[(.207,.09,.11),(.27,.116,.121),(.31,.111,.113),(.34,.147,.156),
                    (.435,.149,.15),(.48,.164,.169),(.54,.151,.165),(.7,.169,.18),(.82,.16,.168)],'354651', folds=.036)
            g.oval((side*.303,.566,cz+.048),(.067,.109,.116),'425462',.45)
            g.oval((side*.312,.625,cz+.052),(.066,.041,.125),'516776',.49)
            g.oval((side*.31,.608,cz+.178),(.023,.02,.007),'f9b663',.5)
            g.band(cx,cz,[(.26,.108,.124),(.276,.122,.13),(.305,.121,.127)],'594138')
        if style == 1:
            # High-waist cropped olive culottes above ribbed cream gaiters.
            g.band(cx,cz,[(.245,.093,.10),(.31,.102,.116),(.424,.102,.109),(.49,.091,.102)],'f4d7a7')
            g.band(cx,cz,[(.351,.105,.116),(.374,.104,.115)],'ae5c36')
            g.band(cx,cz,[(.409,.11,.12),(.418,.164,.164),(.46,.171,.18),(.555,.156,.159),
                    (.695,.151,.176),(.829,.156,.171)],'687644', folds=.025)
            g.band(cx,cz,[(.413,.162,.166),(.423,.175,.175),(.46,.176,.182),(.463,.168,.18)],'85925c')
        if style == 2:
            # Narrow cavalry trousers flowing into tall leather boots.
            g.band(cx,cz,[(.305,.082,.10),(.402,.112,.125),(.452,.118,.134),(.49,.109,.13),
                    (.512,.13,.15),(.607,.14,.152),(.784,.15,.164)],'b38857',folds=.023)
            g.band(cx,cz,[(.155,.094,.12),(.195,.118,.122),(.265,.108,.119),(.37,.123,.14)],'5d4031')
            g.band(cx,cz,[(.334,.119,.136),(.344,.133,.143),(.379,.131,.145),(.38,.12,.124)],'83512d')
            g.oval((cx+.072*side,.357,cz+.121),(.026,.022,.009),'d4ac69',.42)
        if style == 3:
            # Light shorts, bare knees, striped socks, two-tone trainers.
            g.band(cx,cz,[(.26,.077,.089),(.388,.092,.103),(.478,.096,.108),(.548,.095,.11)],'f2a47a')
            g.band(cx,cz,[(.118,.087,.095),(.18,.097,.099),(.242,.089,.096),(.33,.102,.11)],'ffefd6')
            for y0 in [.265,.3]:
                g.band(cx,cz,[(y0,.102,.109),(y0+.015,.105,.112)],'e95b29')
            g.band(cx,cz,[(.48,.097,.114),(.486,.165,.164),(.538,.16,.163),
                    (.65,.154,.171),(.79,.152,.173)],'273455',folds=.022)
            g.band(cx,cz,[(.493,.17,.168),(.512,.167,.169)],'ffb430')
        # Join the crotch at the inner seam without pulling the ankles together.
        vertices, normals, indices = g.data((v,n,t))
        vertices[:,0] -= side*.036*np.clip((vertices[:,1]-.45)/.25,0,1)
        # Splay the stance differently without moving the two hips apart.
        foot = np.clip((.72 - vertices[:,1])/.44,0,1)
        vertices[:,0] += foot * side * [.027,-.013,-.009,.022][style]
        vertices[:,2] += foot * side * [.037,-.051,-.071,.047][style]
        put(key+str(style),vertices,normals,indices)


def jackets(read, put, style):
    # Same shoulder sockets, different waist heights, drape and hem widths.
    for key in ('coat','body'):
        v,n,t = read(key)
        x,y,z = v[:,:3].T
        lower = np.clip((1.16-y)/.44,0,1)
        waist = np.exp(-((y-.934)/.113)**2)
        x *= 1 + [.06,-.12,-.08,.012][style]*lower + [.02,-.07,-.07,.04][style]*waist
        y += [-.021,.086,-.079,.018][style]*lower
        if key == 'coat':
            v[840:1152,3:6] *= [.52,.74,.64,.44][style]
            v[1152:,3:6] *= [.89,1,.79,.93][style]
        put(key+str(style),v,n,t)
    g = Garment()
    if style == 0:
        g.band(0,0,[(.76,.316,.228),(.772,.335,.243),(.84,.331,.241),(.85,.312,.221)],'493734')
        g.oval((0,.801,.241),(.072,.046,.018),'e4aa54',.36)
        g.oval((0,.801,.255),(.046,.027,.009),'493734',.42)
        g.cord([(.20,1.257,.187),(.212,1.157,.27),(.223,1.027,.285),(.24,.93,.175)],.034,'4e3b31')
        g.band(0,0,[(1.16,.163,.21),(1.204,.223,.271),(1.26,.195,.23),(1.32,.154,.149)],'24465a')
    if style == 1:
        g.band(0,0,[(.763,.22,.205),(.778,.271,.232),(.818,.273,.238),(.83,.227,.212)],'724431')
        g.band(0,0,[(1.183,.18,.231),(1.206,.227,.272),(1.26,.196,.252),(1.3,.164,.182)],'ce4030')
        g.oval((.191,1.2,.212),(.067,.057,.052),'e45035')
        g.cord([(.191,1.21,.21),(.213,1.137,.253),(.253,1.066,.252)],.038,'bc3127')
    if style == 2:
        g.band(0,0,[(.832,.249,.222),(.84,.262,.243),(.91,.26,.246),(.92,.241,.223)],'5f3926')
        g.oval((-.12,.873,.234),(.098,.062,.045),'85532b',.47)
        g.oval((-.12,.902,.272),(.098,.034,.015),'a67143',.42)
        g.oval((-.12,.885,.289),(.013,.013,.008),'ffe197')
        for h in [.707,.782,.968,1.045,1.12]:
            g.oval((0,h,.249),(.017,.017,.009),'d29748')
    if style == 3:
        g.band(0,0,[(.73,.295,.214),(.749,.32,.233),(.788,.316,.228)],'152e50')
        for side in [-1,1]:
            g.cord([(0,1.003,.25),(.12*side,1.08,.232),(.242*side,1.15,.194)],.029,'fff2ce')
        g.oval((.115,.871,.246),(.157,.074,.057),'e67625',.57)
        g.cord([(-.018,.89,.292),(.114,.89,.306),(.245,.89,.283)],.008,'5f3329')
        g.oval((.066,.872,.311),(.013,.025,.008),'ffcd6c',.5)
    put('trim'+str(style),*g.data())


def portraits(read, put, style):
    # Mesh-space expressions. Keep the eyelids, iris and catchlights in register.
    for key in ('face','brows','eyes','pupils','smile'):
        v,n,t = read(key)
        x,y,z = v[:,:3].T
        if key == 'face':
            jaw = np.clip((1.525-y)/.213,0,1)
            x *= 1 + [.16,-.165,-.06,.09][style]*jaw
            y += [-.016,.014,-.022,.019][style]*jaw
            nose = slice(2504,None)
            x[nose] *= [1.28,.82,1.4,1.07][style]
            y[nose] = 1.505+(y[nose]-1.505)*[1.65,.89,1.82,1.12][style]
            z[nose] += [.008,0,.011,.005][style]
            v[nose,4:6] *= .83
            if style == 0:
                # A soft stubble gradient across the chin and sideburns.
                beard = np.clip((1.393+.72*abs(x)**1.5-y)/.076,0,.83)
                beard[2112:] = 0
                v[:,3:6] *= 1-beard[:,None]*[.8,.91,.92]
        if key in ('eyes','pupils'):
            center = np.sign(x)*.106
            dx = (x-center)*[.01,.09,-.10,.13][style]+center*[.055,-.055,.07,.028][style]
            x += dx
            z += .002-.34*np.sign(x)*dx
            y[:] = 1.554+(y-1.554)*[.85,1.1,.88,1.14][style]
            if key == 'pupils':
                for first in (312,1872):
                    v[first:first+312,3:6] = linear(['873c1b','437668','5c472a','325178'][style])
        if key == 'brows':
            y[:] = 1.633 + (y-1.633)*[1.55,1,1.25,.78][style]
            y += (abs(x)-.106)*[.11,-.09,-.19,.21][style]
            z += .004
        if key == 'smile':
            x *= [1.14,.89,.85,1.06][style]
            y[:] = 1.455+(y-1.455)*[.63,.91,.44,1.22][style]+x*[.074,-.085,-.12,.01][style]
            z += .004
        put(key+str(style),v,n,t)
    if style in (1,3):
        g = Garment()
        # Tiny warm freckles, staggered on the upper cheek.
        for side in (-1,1):
            for xx,yy,zz in [(.143,1.502,.292),(.165,1.512,.281),(.172,1.494,.275)]:
                g.oval((side*xx, yy+side*.004, zz),(.005,.004,.004),'b06240')
        put('face'+str(style),*g.data(read('face'+str(style))))
    if style == 2:
        g = Garment()
        for side in (-1,1):
            theta = np.linspace(0,np.pi*2,49)
            g.cord(np.c_[side*(.11+.085*np.cos(theta)),1.556+.071*np.sin(theta),
                        .341-.017*np.cos(theta)],.009,'3a3136')
            g.cord([(side*.194,1.566,.324),(side*.258,1.56,.192),(side*.29,1.537,.046)],.008,'543429')
            g.oval((side*.191,1.566,.332),(.012,.009,.008),'efb858')
        g.cord([(-.027,1.567,.361),(0,1.574,.358),(.027,1.567,.361)],.008,'3a3136')
        put('spectacles',*g.data())


def outfits(read, put):
    for style in range(4):
        portraits(read,put,style)
        jackets(read,put,style)
        legs(read,put,style)
    v,n,t = read('hat')
    assert len(v) == 1948
    v[:312,3:6] *= [.8,.74,.68]
    v[624:1824,1] -= .046*(v[624:1824,0]/.44)**2
    g = Garment()
    g.band(0,0,[(1.738,.347,.34),(1.748,.38,.375),(1.81,.376,.372),(1.816,.35,.351)],'7c482c',.74)
    v[1824:,2] += .03
    put('hat',*g.data((v,n,t)))

def fit_accessories(read, put):
    # Fit the hair under both hats, keeping loose braids below the brim.
    for hair in ['hair0','hair1','hair2']:
        v,n,t = read(hair)
        x,y,z = v[:,:3].T
        # The original baked rim is orange on dark hair. Compress it to avoid a
        # second, skin-coloured highlight under the runtime backlight.
        if hair != 'hair1':
            v[:,3:6] = np.minimum(v[:,3:6], [.1,.035,.045])
        if hair == 'hair0':
            x[:264] = (x[:264]+.031)*1.05
            z[:264] += .021
            # The side part wraps round the temples even at three-quarter angles.
            g = Garment()
            for i in (-1,1):
                g.oval((.246*i,1.721,.092),(.089,.113,.118),'442635')
                g.oval((.207*i,1.778,.117),(.11,.104,.119),'4c2931')
                for k in range(4):
                    g.oval((i*(.238-.018*k),1.747+.016*np.sin(k*2),.016-k*.069),
                           (.094,.093,.091),'462536' if k%2 else '492835')
            put(hair,*g.data((v,n,t)))
        w = np.clip((y-1.628)/.135,0,1)
        x *= 1-.26*w
        z *= 1-.23*w
        y -= .105*w
        put('covered'+hair, v,n,t)
    # Curl fingers around the grip rather than stacking parallel cylinders.
    for key in ['gripHands','holdHands','bareHands','restHands']:
        v,n,t = read(key)
        for offset in range(0,len(v),672):
            hand=v[offset:offset+672]
            center = hand[:112,:3].mean(0)
            side = np.sign(center[0])
            for i in range(4):
                finger = hand[(1+i)*112:(2+i)*112]
                finger[:,0] = center[0]+(finger[:,0]-center[0])*[.71,.93,1,.91][i]+.011*side*(1.5-i)
                finger[:,1] -= side*(finger[:,0]-center[0])*.24
                finger[:,2] += .012 - 1.9*(finger[:,0]-center[0])**2
                finger[:,3:6] *= .92
            hand[:,:3] = center+(hand[:,:3]-center)*[.92,.88,.95]
        put(key,v,n,t)
