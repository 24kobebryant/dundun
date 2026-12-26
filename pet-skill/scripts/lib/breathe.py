"""Split long holds into 80 ms frames and add a slow breathing stretch. Usage: breathe.py <in_dir> <out_dir> [amp=0.007] [period=3840]"""
import sys, os, json, math, shutil
from PIL import Image
src, dst = sys.argv[1], sys.argv[2]
kv = dict(a.split('=') for a in sys.argv[3:]); amp = float(kv.get('amp', 0.007)); period = float(kv.get('period', 3840))
meta = json.load(open(os.path.join(src, 'meta.json'))); g = meta['ground_y']
fs = sorted(f for f in os.listdir(src) if f.endswith('.png'))
if os.path.isdir(dst): shutil.rmtree(dst)
os.makedirs(dst); t = 0; durs = []; k = 0; was = []
for f, d in zip(fs, meta['durations']):
    im = Image.open(os.path.join(src, f)).convert('RGBA'); n = max(1, round(d / 80)) if d > 80 else 1
    for j in range(n):
        dd = d // n if j < n - 1 else d - (d // n) * (n - 1)
        s = 1 + amp * 0.5 * (1 - math.cos(2 * math.pi * (t + dd / 2) / period))
        # output y -> input y: yin = g - (g - y) / s
        o = im.transform(im.size, Image.AFFINE, (1, 0, 0, 0, 1 / s, g - g / s), Image.BICUBIC) if amp > 0 else im
        o.save(os.path.join(dst, f'{k:03d}.png')); durs.append(dd); t += dd; k += 1; was.append(fs.index(f))
meta['durations'] = durs; meta['n'] = k; meta['frame_was'] = was
json.dump(meta, open(os.path.join(dst, 'meta.json'), 'w')); print(dst, k, 'frames', sum(durs), 'ms')
