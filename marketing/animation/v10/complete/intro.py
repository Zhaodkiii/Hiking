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
 # Both endpoints come from the simulator. Only the route cards translate horizontally.
 region=Image.new('RGB',(886,1920))
 y=952+round(620*(1-ramp(t,.41,.86)))
 vh=1920
 def terrain(kind,zoom):
  w=int(1206/zoom);h=1870
  x=(1206-w)//2;y=2054-h
  src=shot(lang,kind).crop((x,y,x+w,y+h)).resize((886,1390),Image.Resampling.BILINEAR)
  import cv2,numpy as np
  arr=cv2.copyMakeBorder(np.asarray(src),220,310,0,0,cv2.BORDER_REPLICATE)
  arr[1610:]=cv2.GaussianBlur(arr[1610:],(101,1),32)
  return Image.fromarray(arr)
 if t<1.27:
  k=ramp(t,.5,.87)
  view=Image.blend(terrain('all',1+.07*k),terrain('first',1.055-.055*k),ramp(t,.63,.76))
 else:
  view=Image.blend(terrain('first',1.0),terrain('second',1+.07*(1-swipe)),ramp(t,1.51,1.68))
 region.paste(view)
 from edge import shade
 im=shade(region)
 tile(im,logo,49,79,62,62,15)
 txt(im,130,112,'OnTrail' if en else '在路上',44,anchor='lm',weight=1)
 txt(im,838,112,'Sai Kung East' if en else '西贡东郊野公园',29,'#c0dccb','rm')
 txt(im,46,254,'Pick a trail' if en else '选条线路',88 if en else 97,'#fffbed','lm',2 if en else 4)
 tap(im,673,y+120,(t-.30)/.43)
 a,b=panel(lang,'first'),panel(lang,'second')
 # The page indicator changes at the midpoint of the swipe.
 bar=a.copy() if swipe<.5 else b.copy()
 bar.paste(a.crop((0,85,806,309)),(-round(swipe*806),85))
 bar.paste(b.crop((0,85,806,309)),(806-round(swipe*806),85))
 tile(im,bar,40,389+y,806,309,44)
 tap(im,686,y+620,(t-2.35)/.48)
 return im
