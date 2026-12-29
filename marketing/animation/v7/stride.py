"""Map-relative step targets, in source image coordinates. One event per footfall."""
import numpy as np
from math import sin,pi
events=np.array([0,.53,1.02,1.48,1.95,2.4,2.86,3.34,3.82,4.37,5.])
def stride(t,arc,pts):
    n=len(events)-1
    progress=np.interp(t,events,np.arange(n+1))
    step=arc[-1]/n
    def point(i):
        return np.array([np.interp(i*step,arc,c) for c in pts.T])
    center=point(progress)
    def target(foot):
        # Alternate feet. Hold the stance foot in map space, then swing it to its next mark.
        start=2*np.floor((progress-foot)/2)+foot
        r=max(0.,progress-start-1)
        f=r*r*(3-2*r)
        return point(start+.50)*(1-f)+point(start+2.50)*f
    unit=step/.55
    return progress,center,unit,np.hstack([(target(i)-center)/unit for i in (0,1)])
