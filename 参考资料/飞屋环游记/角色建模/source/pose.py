
# Authored asymmetrical silhouettes. All pieces share their character's deformation.
group('Carl.suit')
for i in both:
    # Jacket pockets, buttons and sleeve wrinkles.
    tuft([(i*.247,.713,.232,.005),(i*.301,.724,.257,.014),(i*.399,.757,.199,.006)],'49332b')
    for j in range(3):
        oval(i*.294,.837+.072*j,.245,.013,.013,.007,'23191a',n=10)
    for j in range(2):
        x=i*.17
        tuft([(x-.124,.197+.03*j,.06,.002),(x-.065,.175+j*.04,.143,.004),(x+.044,.171+.034*j,.168-.005*j,.005),(x+.133,.186+.027*j,.07,.002)],'594a40')
    for j in range(3):
        x=i*.464
        y=.719+j*.031 if i<0 else .88+j*.028
        z=.273 if i<0 else .204
        tuft([(x-.089,y+.024,z-.063,.002),(x-.041,y,z,.012),(x+.031,y+.013,z+.009,.01),(x+.087,y+.049,z-.011,.001)],coat)
group('Russell.suit')
for i in both:
    for j in range(3):
        tuft([(i*.123,.209+.014*j,.067,.002),(i*.172,.209+.014*j,.086,.005),(i*.228,.209+.014*j,.046,.002)],'b29f83')
    tuft([(i*.24,.572,.305,.001),(i*.314,.563,.259,.012),(i*.357,.581,.202,.003)],'c99340')
group('Russell.pack')
for j in range(5):
    oval(.26+.005*sin(j),.656-j*.033,.335,.016,.018,.017,'5e983c',n=10)
group('Carl.head')
for i in both:
    for j in range(3):
        tuft([(i*.215,1.54-j*.026,.405,.001),(i*.26,1.54-j*.026,.397,.003),(i*.31,1.55-j*.033,.38,.0003)],'bd8472',6)
    tuft([(i*.08,1.42,.454,.001),(i*.157,1.351,.459,.011),(i*.201,1.307,.453,.006),(i*.236,1.254,.435,.001)],'edb598')
def smooth(v):
    v=np.clip(v,0,1)
    return v*v*(3-2*v)
exec((here/'expression.py').read_text())
for key,(v,f,c) in list(parts.items()):
    for label,data in expressions(key,v,c).items():
        parts[key+'@'+label]=(data,f,c)
for key,(v,f,c) in parts.items():
    who,part=key.split('@')[0].split('.')
    x,y,z=np.asarray(v).T.copy()
    y=-y
    if who=='Carl':
        # Shift shoulders onto the cane, compress the chest and lower the chin.
        w=smooth((z-.15)/1.09)
        anchored=smooth((x-.265)/.207)*(1-smooth((z-.759)/.367))
        w*=1-anchored
        if part!='walker':
            x+=w*.069
            y+=w*w*.112
            z-=w*(.07+x*.102)
            if part in ['head','hair','nose','eye','glasses','iris','mouth','lids','brows']:
                z+=.04*(x-.05)
                y+=.03*(z-1.45)
                x=.05+(x-.05)*1.046
                if part=='head':
                    y+=.011*np.exp(-((z-1.219)/.041)**2)*smooth((y-.46)/.07)
            if part=='head':
                u=abs(x-.061)
                front=smooth((y-.316)/.16)
                zlocal=z+.065+.061*(x-.061)
                y+=front*(.012*np.exp(-((u-.162)/.1)**2-((zlocal-1.44)/.046)**2)
                   -.016*np.exp(-((u-.148)/.119)**2-((zlocal-1.522)/.058)**2)
                   -.006*np.exp(-((u-.146)/.113)**2-((zlocal-1.395)/.019)**2))
            if part=='suit':
                y+=.012*np.sin(72*z+6*x)*np.exp(-((z-.226)/.086)**2)
                x+=.009*np.cos(66*z+x*9)*np.exp(-((z-.934)/.084)**2)*smooth((abs(x)-.34)/.1)
    if who=='Russell':
        # Counter-rotate hips and shoulders. Heel off the ground on the right.
        w=smooth((z-.188)/.74)
        x-=.043*w
        z-=.114*x*w
        y+=.058*w*x
        t=smooth((.472-z)/.19)*smooth((x-.005)/.11) if part=="suit" else np.zeros_like(x)
        z+=t*(.149-.365*y)
        x+=t*.121
        y-=t*.099
        if part=='suit':y+=smooth((.52-z)/.27)*smooth(-x/.1)*.06
        if part in ['head','eye','iris','mouth','lids','brows','mouth','hair','cap']:
            z+=.24*(x+.043)
            y+=.048*(z-1.24)
            if part=='head':
                y-=.012*np.exp(-((abs(x+.043)-.087)/.068)**2-((z-1.32-.124*(x+.043))/.042)**2)*smooth((y-.11)/.14)
                y+=.018*np.exp(-((abs(x+.043)-.165)/.088)**2-((z-1.233)/.089)**2)*smooth((y-.119)/.168)
        if part in ['suit','badges','sleeves']:
            w=np.exp(-((z-.645)/.174)**2)
            x+=w*x*.037
            y+=w*(.011+.006*np.sin(71*z-5*x))
    if who=='Dug':
        if part in ['head','eye','iris','mouth','lids','brows','ears','nose','mouth']:
            z+=x*.182
            x-=.163*(z-.898)
    if who=='Kevin':
        w=smooth((z-1.021)/1.124)
        y+=.09*w-.162*np.sin(pi*w)
        z-=.052*w
        if part in ['eye','beak','head']:
            z-=.116*(y-.23)
    v[:]=[tuple(p) for p in np.column_stack((x,-y,z)).tolist()]
