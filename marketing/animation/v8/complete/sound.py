"""Mix the project's original ambient recording, score and foley."""
from timeline import at
import wave,numpy as np
sr=48000
mix=np.zeros((30*sr,2),'f')
def add(name,t,gain,length,fade=.018,start=0):
 with wave.open('../../assets/audio/'+name+'.wav') as f:
  assert (f.getframerate(),f.getnchannels(),f.getsampwidth())==(sr,2,2)
  f.setpos(round(start*sr))
  a=np.frombuffer(f.readframes(round(length*sr)),'<i2').reshape(-1,2).astype('f')/32768
 n=min(round(fade*sr),len(a)//2)
 r=np.linspace(0,1,n)[:,None]
 a[:n]*=r;a[-n:]*=r[::-1]
 i=round(t*sr);mix[i:i+len(a)]+=gain*a
add('score',0,.65,30,1.35)
add('air',0,14,30,.6)
for t in [1.98,2.23,2.48,2.73,3.2,3.62,4.04,4.46,4.88,6.36,6.78,7.2,7.62,10,10.41,10.82,11.23,14.74,15.01,15.28,15.55,15.82,17.7,18.12,18.54,20.3,20.72,21.14,21.56,21.98,23.33,23.62,23.91,24.20,24.49]:
 add('step',at(t)-.055,2.4,.32,.03,4.545)
for t in [8.15,20,26.13]:add('snap',at(t)-.25,.86,1)
for t in [2.85,5,9.83,11.52,16.58,17.22,17.86,21.37,24.76,28.16]:
 add('ping',at(t)-.05,.24 if 12<t<15 else .41,.95,.008)
for t in [.55,1.83,2.48,at(25),at(25.38),at(25.75)]:
 add('ping',t-.05,.27,.35,.018)
# Shape the original UI tap into two different navigation cues.
with wave.open('../../assets/audio/ping.wav') as f:
 tap=np.frombuffer(f.readframes(5500),'<i2').reshape(-1,2).astype(float)/32768
def soundmark(ratio,endratio):
 # Short pitch sweep and two low-level early reflections.
 time=np.arange(8800)/sr
 index=(ratio*time+(endratio-ratio)*time*time/.106)*sr+1900
 shaped=np.stack([np.interp(index,np.arange(len(tap)),c,right=0.) for c in tap.T],axis=1)
 shaped[:180]*=np.linspace(0,1,180)[:,None]
 for n,gain in [(1056,.24),(1783,.15),(2463,.09)]:
  shaped[n:]+=gain*shaped[:-n,::-1]
 return shaped
def place(buf,t,clip,gain):
 i=int(t*sr)
 buf[i:i+len(clip)]+=clip*gain
warn=np.zeros((sr,2));safe=warn.copy()
place(warn,.04,soundmark(.97,.81),.63)
place(warn,.25,soundmark(.77,.62),.68)
place(safe,.04,soundmark(.78,1.19),.66)
for t,clip,stem in [(at(12.94),warn,'off-route'),(at(15.74),safe,'back-on-track')]:
 i=int((t-.06)*sr)
 mix[i:i+sr]*=(1-.38*np.sin(np.linspace(0,np.pi,sr))**2)[:,None]
 mix[i:i+sr]+=clip
 with wave.open('output/'+stem+'.wav','wb') as f:
  f.setparams((2,2,sr,0,'NONE',''));f.writeframes((clip*31000).astype('<i2').tobytes())
with wave.open('output/mix.wav' ,'wb') as f:
 f.setparams((2,2,sr,0,'NONE',''));f.writeframes((np.tanh(mix*1.65)*31000).astype('<i2').tobytes())
