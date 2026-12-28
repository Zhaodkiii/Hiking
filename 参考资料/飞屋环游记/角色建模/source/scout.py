# Crown has a higher front panel to accommodate the swept forelock.
group('Russell.hair')
oval(0,1.384,-.051,.338,.218,.303,'241818')
for side in both:
    oval(.303*side,1.333,.059,.039,.087,.127,ink,-side*.27)
    for j in range(18):
        t=j/17
        tuft([(side*.284,1.424,.133-.193*t,.01),(side*.332,1.354,.139-.191*t,.011),
              (side*.326,1.266+.044*t+rand(-.012,.013),.095-.162*t,.0003)],pick(['201414','35211b','241818']),6)
# Groom compact clumps with a handful of finer flyaways per lock.
start=len(points)
for j in range(31):
    x=-.264+.529*j/30+rand(-.004,.004)
    z=.289-1.08*x*x
    y=1.444-.835*x*x+.009*sin(24*x)+rand(-.005,.005)
    reach=rand(.054,.1)
    for k in range(8):
        t=rand(-.011,.011) if k else 0
        r=.024 if not k else rand(.001,.0038)
        offset=0 if not k else rand(.01,.022)
        tuft([(x+.019+t,y+.018,z-.031,r*.86),
            (x+t,y+.019,z+offset,r),(x-.026+t,y+.053,z+.016+offset,r*.69),
            (x-reach*(1-.74*abs(x)/.28)+t,y+.085+rand(-.011,.029),z+.024+offset,.00025)],
            pick(['251616','2c1a17','170f11','3a231c'] if k else ['1c1211','241618']),6,3)
adjust(start,lambda x,y,z:(x,min(y,1.499-.84*x*x),z))
group('Russell.cap')
def panel(a,b,lift=0):
    r=cos(b)**.83
    gather=.002*sin(a*6)**2*sin(2*b)
    return ((.358+gather+lift)*sin(a)*r,
            1.402+.344*sin(b)+.119*cos(a)*r+lift*sin(b),
            -.055+(.341+gather+lift)*cos(a)*r)
def grid(rows,cols,point,c):
    v=[point(i,j) for i in range(rows) for j in range(cols)]
    mesh(v,[(l,l+1,l+cols+1,l+cols) for l in range(cols*(rows-1)) if (l+1)%cols],c)
for k in range(6):
    a=(k-.5)*pi/3
    grid(29,21,lambda i,j:panel(a+pi*j/60,1.57*i/28),'f6c257' if not k else 'ebb149' if k%2 else 'f4bd50')
    for offset,r,c in [(0,.002,'b5742f'),(-.017,.0013,'ffdf87'),(.017,.0013,'ffdf87')]:
        sweep([(*panel(a+offset,b,.0008),r) for b in np.linspace(.01,1.54,35)],c,6,1)
    if k:
        u=a+pi/6
        center=Vector(panel(u,.725,.002))
        right=Vector(panel(u+.01,.725))-Vector(panel(u-.01,.725))
        up=Vector(panel(u,.735))-Vector(panel(u,.715))
        right.normalize();up.normalize()
        ball(center,.009,'955d2a',10)
        sweep([(*(center+.011*(right*cos(t)+up*sin(t))),.0033) for t in np.linspace(0,2*pi,23)],'ffd270',7,1)
for b,r,col in [(0,.009,'c78330'),(.032,.002,'ffde86')]:
    sweep([(*panel(a,b,.0007),r) for a in np.linspace(0,2*pi,100)],col,8,1)
oval(0,1.75,-.055,.027,.016,.028,'cc7d25')
# Continuous rolled visor with a slightly concave underside and twin lockstitch.
def bill(a,t,h=0):
    x=sin(a)*(.33+.019*t)
    z=.071+(.176+.283*t)*cos(a)
    return (x,1.521+.161*(z-.227)-.89*x*x+h,z)
grid(15,81,lambda i,j:bill((j/40-1)*1.57,1-i/14,.009),'efb84d')
grid(15,81,lambda i,j:bill((j/40-1)*1.57,i/14,-.01),'c7903d')
sweep([(*bill(a,1),.01) for a in np.linspace(-1.57,1.57,81)],'df9e37',10,1)
for t in [.912,.826]:
    for a in np.linspace(-1.45,1.45,65):
        sweep([(*bill(a+b,t,.0098),.00135) for b in [-.016,0,.016]],'ffdf8c',6,1)
# Embroidered trail patch follows the side profile of the front panel.
q=len(points)
for r,z,col in [(.073,.279,'955123'),(.064,.284,'f6d25d'),(.052,.288,'387652')]:
    oval(0,1.621,z,r,r,.009,col,n=40)
for a in np.linspace(0,2*pi,52,endpoint=False):
    rod((.064*cos(a),1.621+.064*sin(a),.287),(.072*cos(a+.025),1.621+.072*sin(a+.025),.283),.0018,'e58a32',5)
sweep([(-.039,1.64,.298,.006),(-.022,1.601,.298,.007),(.001,1.628,.298,.006),(.021,1.601,.298,.007),(.04,1.64,.298,.006)],'ffdd75',9,3)
adjust(q,lambda x,y,z:(x,y,z-.366*(y-1.621)-.016))
