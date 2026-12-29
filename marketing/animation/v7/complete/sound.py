"""Mix the project's original ambient recording, score and foley."""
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
for t in [1.98,2.23,2.48,2.73,3.2,3.62,4.04,4.46,4.88,6.36,6.78,7.2,7.62,10,10.41,10.82,11.23,12.9,13.32,13.74,14.16,17.7,18.12,18.54,20.3,20.72,21.14,21.56,21.98]:
 add('step',t-.055,2.4,.32,.03,4.545)
for t in [8.15,20,26.13]:add('snap',t-.25,.86,1)
for t in [2.85,5,9.83,11.52,12.99,13.27,16.58,17.22,17.86,21.37,24.76,28.16]:
 add('ping',t-.05,.24 if 12<t<15 else .41,.95,.008)
with wave.open('output/mix.wav','wb') as f:
 f.setparams((2,2,sr,0,'NONE',''));f.writeframes((np.tanh(mix*1.65)*31000).astype('<i2').tobytes())
