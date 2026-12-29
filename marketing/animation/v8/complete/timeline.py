"""Seconds on screen mapped to the established shot cues."""
import numpy as np
clock=[0,3.22,5.39,7.94,10.92,12.35,16.61,19.3,21.38,24.05,30]
cues=[0,0,2.85,6.20,10.17,11.9,16.45,19.48,21.63,24.76,30]
def cue(seconds):return float(np.interp(seconds,clock,cues))
def at(t):return float(np.interp(t,cues,clock))
