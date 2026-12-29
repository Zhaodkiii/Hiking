"""Check the actual B2 stance anchors in map space, independently of camera zoom."""
import numpy as np
from stride import events,stride
from film import arc,pts
for i,(start,end) in enumerate(zip(events,events[1:])):
    points=[]
    for t in np.linspace(start,end,31,endpoint=False):
        phase,center,u,anchors=stride(t,arc,pts)
        assert int(phase)==i
        points.append(center+u*anchors.reshape(2,2)[i%2])
    assert np.max(np.linalg.norm(np.subtract(points,points[0]),axis=1))<1e-8
print('10 stance targets stable in map space')
