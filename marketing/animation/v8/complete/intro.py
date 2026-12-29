"""Reframe the app's real Hong Kong home captures to focus on the page change."""
from PIL import Image,ImageDraw
from functools import lru_cache

def ramp(t,a,b):
 x=min(1,max(0,(t-a)/(b-a)))
 return x*x*(3-2*x)

@lru_cache(None)
def shot(lang,kind):
 return Image.open('picker/'+lang+'-'+kind+'.png').convert('RGB')

@lru_cache(None)
def panel(lang,kind):
 # Extract the real place title, route index, metrics, thumbnail and detail button.
 return shot(lang,kind).crop((0,2058,1206,2520)).resize((806,309),Image.Resampling.LANCZOS)

def tap(im,x,y,phase):
 if not 0<phase<1:return
 r=int(12+48*phase);alpha=int(250*(1-phase)**.7)
 d=ImageDraw.Draw(im,'RGBA')
 d.ellipse((x-r,y-r,x+r,y+r),(249,255,248,alpha//4),outline=(255,255,255,alpha),width=6)
 d.ellipse((x-14,y-14,x+14,y+14),(238,255,178,alpha),outline=(2,79,54,alpha),width=4)

def opening(t,base,lang,logo,m,tile,txt,rounded):
 en=lang=='en'
 swipe=ramp(t,1.27,1.91)
 im=base.copy()
 tile(im,logo,49,79,62,62,15)
 txt(im,130,112,'OnTrail' if en else '在路上',44,anchor='lm',weight=1)
 txt(im,838,112,'Sai Kung East' if en else '西贡东郊野公园',29,'#c0dccb','rm')
 txt(im,46,254,'Pick a trail' if en else '选条线路',88 if en else 97,'#fffbed','lm',2 if en else 4)
 # Both endpoints come from the simulator. Only the route cards translate horizontally.
 region=Image.new('RGB',(806,1261),'#c3ddad')
 y=952+round(312*(1-ramp(t,.41,.86)))+round(326*ramp(t,2.74,3.16))
 vh=min(1261,y+48)
 def terrain(kind,zoom):
  w=int(1206/zoom);h=round(w*vh/806)
  x=(1206-w)//2;y=2054-h
  return shot(lang,kind).crop((x,y,x+w,y+h)).resize((806,vh),Image.Resampling.BILINEAR)
 if t<1.27:
  k=ramp(t,.5,.87)
  view=Image.blend(terrain('all',1+.07*k),terrain('first',1.055-.055*k),ramp(t,.63,.76))
 else:
  view=Image.blend(terrain('first',1.0),terrain('second',1+.07*(1-swipe)),ramp(t,1.51,1.68))
 region.paste(view)
 tap(region,613,y-217,(t-.30)/.43)
 a,b=panel(lang,'first'),panel(lang,'second')
 # The page indicator changes at the midpoint of the swipe.
 bar=a.copy() if swipe<.5 else b.copy()
 bar.paste(a.crop((0,85,806,309)),(-round(swipe*806),85))
 bar.paste(b.crop((0,85,806,309)),(806-round(swipe*806),85))
 tile(region,bar,0,y,806,309,44)
 tap(region,646,y+231,(t-2.35)/.48)
 rounded(im,(34,383,852,1656),68,'#d8ebc6')
 tile(im,region,40,389,806,1261,62)
 return im
