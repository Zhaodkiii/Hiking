# Sculpted in rest space. Eye close follows the curved lid line, the iris
# retreats into the socket while the brows and glasses keep their shape.
def expressions(key,v,c):
    who,p=key.split('.')
    x,z,y=np.asarray(v).T
    a=np.abs(x)
    result={}
    carl=who=='Carl'
    def save(k,u=x,h=y,d=z):
        result[k]=np.stack((u,d,h),1).tolist()
    if who in ('Carl','Russell'):
        yc=1.529 if carl else 1.319
        xc=.145 if carl else .084
        if p in ('eye','iris','lids'):
            curve=((a-xc)/(.1 if carl else .049))**2
            line=yc-.012+.006*np.minimum(curve,1)
            if p=='lids':
                top=y>yc
                blink=line+(y-yc)*.093+.001
                save('Blink',h=blink,d=z-.014)
                save('Smile',h=y+np.where(top,-.002,.006))
                save('Wonder',h=y+np.where(top,.013,-.003))
            else:
                save('Blink',h=line+(y-yc)*.04,d=z+.044)
                save('Smile',h=yc+(y-yc)* .94+.004)
                save('Wonder',h=yc+(y-yc)*1.113+.003)
        if p=='brows':
            save('Smile',h=y+(.04 if carl else .021)-(.412 if carl else .077)*(a-xc)+.006*np.sign(x),d=z+.002)
            save('Wonder',h=y+.024+.021*(x<0)-.117*(a-xc),d=z+.009)
        if p=='mouth':
            if carl:
                t=x/.193
                u=1.335+.013*t*t+.007*t
                frac=np.clip((u-y)/np.maximum(.00001,.01*(1-t*t)),0,1)
                h=1.336+.028*t*t+.004*t-.06*(1-t*t)*frac
                h[164:]=1.298+.081*t[164:]**2+.004*t[164:]+(y[164:]-1.331-.017*t[164:]**2-.007*t[164:])*4.4
                save('Smile',u=x*.982,h=h,d=z-.006-.002*(np.arange(len(t))>=164))
                save('Wonder',u=x*.813,h=y-.012-.024*t*t,d=z-.003+.012*(np.arange(len(t))>=164))
            else:
                t=np.clip(x/.114,-1,1)
                h=1.196+(y-1.196)*1.38+.021*t*t+.004*t
                save('Smile',u=x*1.074,h=h,d=z-.004+.001*t*t)
                save('Wonder',u=x*.725,h=1.19+(y-1.19)*.72-.01*t*t,d=z-.001)
        if p=='head':
            cheek=np.exp(-((a-xc*1.34)/.077)**2-((y-yc+.089)/.088)**2)*smooth((-z-.18)/.16)
            jaw=smooth((yc-.19-y)/.12)*smooth((-z-.13)/.15)
            save('Smile',h=y+.018*cheek-.017*jaw,d=z-.007*cheek)
            save('Wonder',h=y+.005*jaw)
    if who=='Dug':
        if p in ('eye','iris'):
            save('Blink',h=1.045+.049*(y-1.045),d=z+.036)
            save('Wonder',h=y+.011)
        if p=='mouth':
            tip=smooth((-z-.52)/.155)
            save('Smile',h=y-.043*tip,u=x+.009*tip)
            save('Wonder',h=y+.038*tip)
        if p=='ears':
            save('Wonder',u=x*(1+.17*smooth((1.04-y)/.38)),h=y+.047)
    if who=='Kevin':
        if p=='eye':
            save('Blink',h=2.133+(y-2.133)*.09)
            save('Wonder',h=y+.006)
        if p=='beak':
            save('Smile',h=y+.068*smooth((-z-.34)/.42))
            save('Wonder',h=y-.04*smooth((-z-.35)/.43))
    # Wrist follows the forearm. Finger flexion remains independent.
    if who=='Russell' and p=='waveHand':
        arm=np.maximum(smooth((-.525-x)/.117),smooth((y-1.034)/.097))
        wrist=smooth((y-1.086)/.114)
        for name,theta in [('WaveIn',-.273),('WaveOut',.156)]:
            angle=arm*theta
            u=-.565+(x+.565)*np.cos(angle)-(y-.997)*np.sin(angle)
            h=.997+(x+.565)*np.sin(angle)+(y-.997)*np.cos(angle)
            turn=angle*wrist*1.14
            px=-.565-.135*np.cos(angle)-.157*np.sin(angle)
            py=.997-.135*np.sin(angle)+.157*np.cos(angle)
            save(name,u=px+(u-px)*np.cos(turn)-(h-py)*np.sin(turn),
                 h=py+(u-px)*np.sin(turn)+(h-py)*np.cos(turn),d=z+theta*.25*arm*wrist)
        flex=np.maximum(0,y-1.25-.25*(x+.748))
        bend=flex*(5.3-11*(x+.75))
        save('Curl',u=x-.31*(x+.748)*smooth(flex/.107),
                 h=y-flex*(1-np.cos(bend)),d=z-flex*np.sin(bend))
    if carl and p=='caneHand':
        t=smooth((.844-y)/.078)*smooth((-z-.376)/.065)
        save('Grip',u=x+(.569-x)*.065*t,h=y+.012*t,d=z+.012*t)
    if (carl and p in ('suit','restHand')) or (who=='Russell' and p=='restHand'):
        t=smooth((.992-y)/.38)*smooth(((-x if carl else x)-.303)/.06)
        fingers=smooth((.524-y)/.1)
        save('Swing',u=x+(-.042 if carl else .043)*t,
             h=y+t*(.018+.033*fingers),d=z-((.082 if carl else .107)-.053*fingers)*t)
    if who=='Dug' and p=='tail':
        t=smooth((x-.19)/.56)
        save('Wag',u=x-.078*t,h=y+.218*t,d=z+.194*t)
    if who=='Kevin' and p=='feathers':
        t=smooth((z+.137)/.53)
        save('Ruffle',u=x*(1+.33*t),h=y+.056*t,d=z-.028*t)
    return result
