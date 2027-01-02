"""Audit screenshot coverage. RGB errors are diagnostics, never evidence of functional parity."""
import hashlib
import json
from pathlib import Path
from PIL import Image, ImageChops, ImageStat

root = Path(__file__).resolve().parents[1] / 'build/parity'
pages = json.loads((root / 'manifest.json').read_text())
seen = {}
errors = []
scores = []
for page in pages:
    slug = page['slug']
    frames = []
    for label, rel in zip(('ios','android','harmony'),page['paths']):
        if not rel:
            if label == 'harmony' or slug not in ('live','record-active'):
                errors.append(f'{slug} missing {label}')
            frames.append(None)
            continue
        path = root / rel
        with Image.open(path) as image:
            image.load()
            frame = image.convert('RGB').resize((201,437), Image.Resampling.LANCZOS)
        frames.append(frame)
        if label == 'harmony':
            if max(ImageStat.Stat(frame).stddev) < 3:
                errors.append(f'{slug} empty frame')
            key = hashlib.sha256(frame.tobytes()).hexdigest()
            if key in seen:
                errors.append(f'identical Harmony frames: {seen[key]} and {slug}')
            seen[key] = slug
    ref, android, harmony = frames
    if ref and android and harmony:
        def error(other):
            diff = ImageChops.difference(ref,other)
            return round(sum(ImageStat.Stat(diff).mean) / 3, 2)
        scores.append(dict(slug=slug, android=error(android), harmony=error(harmony)))
scores.sort(key=lambda r: -r['harmony'])
(root / 'differences.json').write_text(json.dumps(scores, indent=2))
if errors:
    raise RuntimeError(errors)
print('PASS decoded captures:',len(pages),'pages,',len(scores),'triples,',len(seen),'distinct Harmony frames')
print('Review largest mean RGB differences first (0..255):',[(row['slug'],row['harmony']) for row in scores[:6]])

preview = [p['slug'] for p in pages if p['paths'][2].endswith('.jpg')]
print('Harmony device frames:', len(pages)-len(preview), 'Previewer only:', ', '.join(preview) or 'none')
