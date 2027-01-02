"""Measure marker drift relative to geographic features in a pure pan.
Use a unique marker crop (x y width height in capture pixels). Requires OpenCV + NumPy.
Run separately from rotation/zoom. Does not infer render FPS from capture rate.
"""
import argparse
import json
import cv2 as cv
import numpy as np

p = argparse.ArgumentParser(description=__doc__)
p.add_argument('video')
p.add_argument('rect', type=int, nargs=4)
p.add_argument('--limit', type=float, default=6, help='maximum relative displacement in recorded pixels')
p.add_argument('--json')
args = p.parse_args()
cap = cv.VideoCapture(args.video)
x,y,w,h = args.rect
start = np.array([x, y])
detector = cv.SIFT_create(nfeatures=1000)
matcher = cv.BFMatcher()
rows = []
idx = 0
while True:
    ok,frame = cap.read()
    if not ok:
        break
    gray = cv.cvtColor(frame,cv.COLOR_BGR2GRAY)
    height,width = gray.shape
    top, bottom = int(height*.18), int(height*.72)
    if not idx:
        if not (top <= y < y+h <= bottom and 0 <= x < x+w <= width):
            raise SystemExit('Marker outside usable map region')
        template = gray[y:y+h,x:x+w].copy()
    heat = cv.matchTemplate(gray[top:bottom],template,cv.TM_CCOEFF_NORMED)
    _,score,_,(mx,my) = cv.minMaxLoc(heat)
    my += top
    # Exclude screen chrome and the marker itself from the independent map estimate.
    mask = np.zeros_like(gray)
    mask[top:bottom] = 255
    if score > .75:
        cv.rectangle(mask,(mx-w//3,my-h//2),(mx+w+w//3,my+h+h//2),0,-1)
    kp,desc = detector.detectAndCompute(gray,mask)
    row = dict(frame=idx,score=round(score,3))
    if not idx:
        initial,ref = kp,desc
    if ref is not None and desc is not None and len(desc)>=2:
        shifts = [np.subtract(kp[a.trainIdx].pt,initial[a.queryIdx].pt)
                  for a,b in matcher.knnMatch(ref,desc,k=2) if a.distance < .7*b.distance]
        if len(shifts)>=10:
            shift = np.median(shifts,axis=0)
            agree = np.linalg.norm(shifts-shift,axis=1)<3
            if agree.sum() >= max(10,len(shifts)*.5):
                shift = np.median(np.array(shifts)[agree],axis=0)
                row.update(map=shift.round(2).tolist(),support=int(agree.sum()))
                expected = start+shift
                if 4<expected[0]<width-w-4 and top+4<expected[1]<bottom-h-4:
                    if score < .75:
                        row['missing'] = True
                    else:
                        move = [mx,my]-start
                        row.update(marker=move.tolist(),error=round(float(np.linalg.norm(move-shift)),2))
    rows.append(row)
    idx += 1
cap.release()
valid = [r for r in rows if 'error' in r]
missing = sum(bool(r.get('missing')) for r in rows)
if args.json:
    with open(args.json,'w') as f:
        json.dump(rows,f,indent=2)
moves = {tuple(round(x/6) for x in r['map']) for r in valid}
print(f'{len(rows)} frames, {len(valid)} matched, {len(moves)} distinct offsets, {missing} missing in visible region')
if len(moves)<4 or max(np.linalg.norm(r['map']) for r in valid)<width*.08:
    raise SystemExit('Insufficient measurable motion')
worst = max(valid,key=lambda r:r['error'])
print('Largest measured drift:',worst)
if worst['error']>args.limit or missing:
    raise SystemExit('Check marker motion or visibility')
