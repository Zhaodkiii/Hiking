
# Fine directional details, in rest space.
group('Carl.brows')
for i in both:
    for j in range(45):
        x=rand(.053,.221);h=1.614+.154*x
        tuft([(i*x,h,.471,.0022),(i*(x+.036),h+.021,.462,.002),(i*(x+rand(.052,.082)),h+rand(.037,.079),.451,.0002)],pick(['faf3e9','efede7','fff8e6']),5,2)
group('Carl.head')
for j in range(270):
    x=rand(-.282,.278);y=rand(1.225,1.303)
    depth=.172+.285*(max(.016,1-abs(x/.335)**3.85))**.26
    ball((x,y,depth+.004),rand(.0008,.00165),pick(['dcaa92','ba9284','efbfa8']),6)
group('Carl.suit')
for i in both:
    for j in range(23):
        t=j/22
        x=i*(.215+.051*t)
        y=.808+.24*t
        z=.232+.061*t
        tuft([(x,y,z,.001),(x+.001*i,y+.005,z,.001)],'9c8373',5,1)
group('Russell.suit')
for i in both:
    # Raised shoulder folds, scarf creases, sewn edge and folded ends.
    tuft([(i*.289,.973,.236,.001),(i*.222,.94,.323,.01),(i*.13,.91,.377,.005),(i*.051,.872,.404,.001)],'fa7c36',9)
    tuft([(i*.025,.826,.424,.001),(i*.054,.762,.451,.009),(i*.069,.679,.453,.001)],'aa3615',8)
    for j in range(17):
        t=j/17
        x=i*(.142*t+.119)
        y=.893+.072*t
        z=.387-.074*t
        tuft([(x,y,z,.0014),(x+i*.003,y+.002,z-.002,.0014)],'fb8244',5,1)
group('Russell.badges')
for i in both:
    for j in range(44):
        t=j/44
        x=badge_x(t)+i*.046;y=1.017-t*.52-i*.073
        z=belly(x,y)+.026
        rod((x,y,z),(x-.006,y-.003,z+.0015),.0016,'d5ac56',5)
group('Russell.brows')
for i in both:
    for j in range(29):
        x=rand(.058,.127)
        t=(x-.092)/.038
        y=1.413-.009*t**2
        z=.317-.39*(x-.059)
        tuft([(i*x,y-.013,z+.01,.0015),(i*(x+.009),y+.003,z+.01,.0017),(i*(x+.018),y+.001,z+.008,.0004)],'3b2318',5,2)
group('Dug.fleece')
for j in range(480):
    a=rand(-1.26,1.26);b=rand(.47,1.36)
    x=.292*sin(a)*cos(b);y=.87+.284*sin(b);z=.067+.27*cos(a)*cos(b)
    if abs(x)<.15 and y<1.088:continue
    t=rand(-.006,.006)
    tuft([(x*.995,y,z,.0016),(x*1.04,y+.009,z+.004,.0013),(x*1.076+t,y+.013,z-.002,.0001)],pick(['f5c489','dc9856','e2a662','e4a457']),4,2)
