import wave,numpy as np
sr=48000
def load(n):
 a=wave.open('../../animation/assets/audio/'+n+'.wav')
 assert a.getframerate()==sr and a.getnchannels()==2
 return np.frombuffer(a.readframes(a.getnframes()),'i2').astype('f').reshape(-1,2)/32768
def add(n,t,g,dur,fade=.035):
 a=load(n)[:round(dur*sr)].copy()*10**(g/20)
 f=min(len(a)//2,round(sr*fade));w=np.linspace(0,1,f)[:,None];a[:f]*=w;a[-f:]*=w[::-1]
 i=round(t*sr);mix[i:i+len(a)]+=a
for cut in ['promo','store']:
 mix=np.zeros((30*sr,2),'f')
 add('score',0,0,30,.5);add('air',0,25,30,.7)
 if cut=='promo':
  for t,dur in [(.12,2.4),(3.82,5),(10.78,1.52),(13.55,2.2),(21.25,2.14)]:add('step',t,9,dur,.16)
  for t in [9.95,12.74]:add('snap',t-.25,-1,1.16)
  for t in [2.29,3.31,6.94,14.86,15.64,16.42,24.8,27.46]:add('ping',t-.05,-8,1.1,.008)
 else:
  for t in [4.5,8.5,15.3,18.3,23.2]:add('ping',t-.05,-12,1.1,.008)
 print(cut,abs(mix).max())
 with wave.open(cut+'.wav','wb') as a:
  a.setparams((2,2,sr,0,'NONE',''));a.writeframes((np.tanh(mix*1.32)*29800).astype('i2').tobytes())
