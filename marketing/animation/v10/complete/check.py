"""Check each map anchor, all four timelines and the two exported media streams."""
import json,subprocess
import numpy as np
from film import beats,layouts,markers,deviation
assert np.all(np.diff(beats[:,1:],axis=0)>=0)
assert np.all(beats[-1,1:]==1)
assert deviation(14)==1 and deviation(17)==0
for j in range(85,742):
    _,actual,scale,ox,oy,top=layouts[j]
    assert np.all((actual[:,0]>40)&(actual[:,0]<846)),j
    assert np.all((actual[:,1]>top)&(actual[:,1]<1650)),j
    assert np.isfinite(markers(j/30)).all()
for lang in ('zh','en'):
    media='output/OnTrail-V10-'+lang+'.mp4'
    v,a=json.loads(subprocess.check_output(['ffprobe','-v','error','-show_streams','-of','json',media]))['streams']
    assert (v['width'],v['height'],v['nb_frames'],v['codec_name'])==(886,1920,'900','h264')
    assert (a['sample_rate'],a['channels'],a['codec_name'])==('48000',2,'aac')
    assert float(v['duration'])==float(a['duration'])==30
    print(lang,'passed')
