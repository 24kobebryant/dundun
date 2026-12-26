"""A long-haired tail that hangs beside the hind legs, as a layer of its own.

A thin tail is a tube around its centre line (gait.lock_mask).  A feathered one is much wider, hangs in front of the
far hind leg and behind the near one, and every drawing has it a little different.  So the tail of the reference
drawing is cut out once, with its soft fringe, swayed by itself (the legs beside it must not sway along), and laid
over each frame: in front of the far leg, behind the near leg.  What the frame's own tail shows elsewhere goes.
"""
import numpy as np
from scipy import ndimage

from rig import Rig, Sine, smoothstep, warp


def _along(shape, line, n=240):
    """For every pixel: distance to the line, and how far along the line (0 base .. 1 tip) its nearest point is."""
    pts = np.asarray(line, np.float32)
    cum = np.concatenate([[0], np.cumsum(np.linalg.norm(np.diff(pts, axis=0), axis=1))])
    ss = np.linspace(0, cum[-1], n)
    px, py = np.interp(ss, cum, pts[:, 0]), np.interp(ss, cum, pts[:, 1])
    yy, xx = np.mgrid[0:shape[0], 0:shape[1]].astype(np.float32)
    best, idx = np.full(shape, 1e9, np.float32), np.zeros(shape, np.int32)
    for i in range(n):
        d = (xx - px[i]) ** 2 + (yy - py[i]) ** 2
        m = d < best
        best[m] = d[m]; idx[m] = i
    return np.sqrt(best), idx / float(n - 1)


def leg_edge(solid, x, y, y_top):
    """Rear edge of the leg above a paw, row by row (index = y; NaN where there is no leg), and which rows show the leg
    by itself.  Where the leg runs into the tail or another leg, the edge is carried on: from the leg's front edge while
    that can be followed, else straight on."""
    h, w = solid.shape
    edge, clean = np.full(h, np.nan), np.zeros(h, bool)

    def run(r, c, reach):
        lo, hi = max(0, int(c) - reach), min(w, int(c) + reach + 1)
        near = np.nonzero(solid[r, lo:hi])[0]
        if not len(near):
            return None
        i = lo + int(near[np.argmin(np.abs(near + lo - c))]); p = q = i
        while p > 0 and solid[r, p - 1]:
            p -= 1
        while q < w - 1 and solid[r, q + 1]:
            q += 1
        return p, q
    y0 = int(min(h - 1, max(0, round(y) - 6)))               # inside the paw
    # the paw itself: everything of it, down to its lowest toe
    c, prev = float(x), None
    for r in range(y0, min(h, y0 + 34)):
        f = run(r, c, 14)
        if f is None or (prev is not None and f[1] - f[0] > 1.8 * max(18, prev)):
            break
        edge[r] = f[0]; prev = max(prev or 0, f[1] - f[0]); c = (f[0] + f[1]) / 2.0
    c, a, b, usual, path = float(x), None, None, [], []
    for r in range(y0, max(0, int(y_top)) - 1, -1):
        f = run(r, c, 14)
        wide = float(np.median(usual[-24:])) if len(usual) >= 8 else 34.0
        if f and f[1] - f[0] + 1 <= 1.5 * wide and (a is None or y0 - r < 24 or f[0] > a - 5):
            a, b = f; usual.append(b - a + 1); clean[r] = True
        elif a is None:                                      # the paw lies on something else from the first row on
            a, b = float(x) - 0.5 * wide, float(x) + 0.5 * wide
        else:
            step = float(np.clip((path[-1] - path[-13]) / 12.0, -1.2, 1.2)) if len(path) > 12 else 0.0
            if f and abs(f[1] - b) <= 5:
                b = f[1]; a = min(b - 0.8 * wide, max(a - 6, b - 1.2 * wide))
            else:
                a, b = a + step, b + step
        edge[r] = a; path.append(a); c = (a + b) / 2.0
    return edge, clean


class Plume:
    def __init__(self, canon, line, hind_paws, hip_y, ground, k=1.4, tube=19.0):
        """hind_paws: the reference drawing's own hind paws [(x, y), ...]."""
        self.h, self.w = canon.shape[:2]
        self.hip_y = int(hip_y)
        dist, s = _along((self.h, self.w), line)
        a = canon[..., 3] > 128
        # half-width of the tail where it hangs free of the legs
        left = min([p[0] for p in hind_paws] or [line[0][0]]) - 12
        free = a & (np.arange(self.w)[None, :] < left) & (s > 0.35) & (np.arange(self.h)[:, None] > self.hip_y)
        self.R = float(np.percentile(dist[free], 98)) if free.sum() > 200 else 0.0
        # is it bushy at all: in every row only the run the line goes through; a thigh or a heel that sticks out further back, beyond a gap, is no tail
        pts = sorted((float(p[1]), float(p[0])) for p in line); mid = np.interp(np.arange(self.h), [p[0] for p in pts], [p[1] for p in pts])
        for y in np.nonzero(free.any(axis=1))[0]:
            lab, n = ndimage.label(free[y])
            at = np.nonzero(lab)[0]; near = at[np.argmin(np.abs(at - mid[y]))]
            free[y] = (lab == lab[near]) & (abs(near - mid[y]) < 0.5 * tube)
        own = float(np.percentile(dist[free], 98)) if free.sum() > 200 else 0.0; self.own = own
        self.bushy = min(self.R, own) > 1.35 * tube
        if not self.bushy:
            return
        reach = tube + (self.R - tube) * np.clip((s - 0.1) / 0.75, 0, 1) ** 1.4
        yy, xx = np.mgrid[0:self.h, 0:self.w].astype(np.float32)
        hair = ndimage.gaussian_filter1d(np.random.default_rng(1).normal(size=self.w + self.h), 1.6)
        hair = 5.0 * hair[(xx + 0.5 * yy).astype(int)] / hair.std()      # where the cut crosses fur it ends in strands, not in a line
        soft = smoothstep((reach + 5.0 + np.minimum(hair, 0) - dist) / 9.0)
        pts = sorted((float(p[1]), float(p[0])) for p in line)
        mid = np.interp(np.arange(self.h), [p[0] for p in pts], [p[1] for p in pts])[:, None]
        soft = np.where((xx < mid) & (dist < self.R + 16), 1.0, soft)     # on its free side there is nothing else: all of it, no slits
        e0 = max(p[0] for p in line)
        for p in hind_paws:                                  # the reference drawing's own leg below the tail is not tail
            e, clean = leg_edge(a, p[0], p[1], self.hip_y)
            rows = np.nonzero(clean)[0]
            if len(rows):
                x0 = float(np.nanmin(e[rows])); e0 = min(e0, x0)
                cut = rows.min() + 8.0 - 0.3 * np.clip(xx - x0, 0, None) + 0.8 * hair
                soft = np.where(xx >= x0 - 2, soft * smoothstep((cut - yy) / 7.0), soft)
        opaque = canon[..., 3] >= 200
        # where a frame may show nothing but legs: from behind up to the reference drawing's own thigh
        thigh = np.cumsum(opaque & (dist > reach), axis=1) > 6
        # (nor where it is cut away below the tail: what a frame shows there is the end of its own tail)
        cut_off = (soft < 0.5) & (dist <= reach - 2)
        self.outside = (~opaque | cut_off | ndimage.binary_erosion(soft > 0.97, iterations=2)) & ~thigh & (dist <= reach + 16) & (xx < e0 + 30)
        self.beside = (np.abs(xx - e0 - 25.0) < 45) & (yy > self.hip_y + 40)
        self.inner = (xx > mid + 16) & (xx < e0 + 60) & (yy < pts[-1][0] - 45)
        layer = canon.copy()
        layer[..., 3] = (canon[..., 3] * soft).astype(np.uint8)
        lab, n = ndimage.label(layer[..., 3] > 90)           # where the cut ran across fur, tufts of the leg stay behind beside it
        if n > 1:
            main = lab == 1 + int(np.argmax(np.bincount(lab.ravel())[1:]))
            j = ndimage.distance_transform_edt(lab == 0, return_distances=False, return_indices=True)
            layer[~main[j[0], j[1]]] = 0
        self.layer = layer
        self.rig = Rig((self.w, self.h), ground)
        self.rig.tail(line, amp=Sine(6.5 * k, 1, 0.05).plus(2.0 * k, 2, 0.40), lag=0.30, radius=(self.R * 1.3, self.R * 2.2))
        self.ramp = smoothstep((np.arange(self.h, dtype=np.float32) - self.hip_y) / 30.0)
        self.free_x = float(np.interp(0.33, [0.0, 0.5, 1.0], [line[0][0], line[len(line) // 2][0], line[-1][0]]))
        self.front = float(max(line, key=lambda p: p[0])[0])

    def over(self, frame, near, far, t):
        """frame: RGBA uint8.  near, far: (x, y) of the two hind paws in it.  t: 0..1 of the stride."""
        out = frame.astype(np.float32); out[..., :3] *= out[..., 3:4] / 255.0
        solid = frame[..., 3] > 128
        xx = np.arange(self.w, dtype=np.float32)[None, :]
        # rows below a lifted paw: that leg hides nothing there; and what stands further forward is no hind leg
        n_edge, f_edge = (leg_edge(solid, p[0], p[1], self.hip_y)[0] for p in (near, far))
        e_near, e_far = (np.where(np.isnan(e), 1e4, e)[:, None].clip(None, self.w * 0.55) for e in (n_edge, f_edge))
        even = ndimage.median_filter(e_near, size=(15, 1))
        paw = np.arange(self.h)[:, None] > near[1] - 26      # the heel sticks out behind the shank: there the edge itself, unsmoothed
        for y in range(max(0, int(near[1]) - 26), min(self.h, int(near[1]) + 40)):
            on = np.nonzero(solid[y, max(0, int(near[0]) - 40):int(near[0]) + 15])[0]
            if len(on):                                      # the run that ends at the paw's middle
                gap = np.nonzero(np.diff(on) > 1)[0]
                e_near[y] = min(float(e_near[y, 0]), max(0, int(near[0]) - 40) + float(on[gap[-1] + 1] if len(gap) else on[0]))
        even = np.where(paw, e_near, even)
        smooth = ndimage.gaussian_filter1d(even, 2.0, axis=0)
        behind = np.clip(np.minimum(np.maximum(e_near, even), e_far) - xx - 1.0, 0, 1) * self.outside   # the frame's own tail, not a leg
        tail = warp(self.layer, *self.rig.field(t)).astype(np.float32)
        tail[..., :3] *= tail[..., 3:4] / 255.0
        front = np.clip((xx - smooth + 1.0) / 2.0, 0, 1)     # the near leg and all before it
        # where the frame's own tail lies beside the leg, fur meets fur: that edge is a slow change, not a line
        body = np.clip(ndimage.gaussian_filter(ndimage.binary_erosion(solid, iterations=4).astype(np.float32), 2.0) * 1.6 - 0.3, 0, 1)
        slow = smoothstep((xx - smooth + 14.0) / 16.0) * body * (tail[..., 3] / 255.0)
        front = np.where(paw, front, np.maximum(front * np.maximum(out[..., 3] / 255.0, np.clip((xx - smooth - 14.0) / 10.0, 0, 1)), slow))[..., None]
        over = 1 - tail[..., 3:4] / 255.0 * (1 - front)
        new = tail * (1 - front) + out * (over * (1 - behind[..., None]) + np.where(paw, 0.0, slow)[..., None] * behind[..., None])
        new = self.no_splinters(new, tail[..., 3])
        new = self.round_off(new, tail[..., 3] * (1 - front[..., 0]), smooth[:, 0])
        back = ndimage.gaussian_filter1d(ndimage.median_filter(np.minimum(e_near, e_far), size=(15, 1)), 2.0, axis=0)[:, 0]
        if abs(far[0] - near[0]) > 5 and far[0] < near[0]:  # the far leg stands further back: the same where the tail meets it
            new = self.round_off(new, tail[..., 3], back, sigma=4.0, high=16.0)
        new = self.no_lobe(new, tail[..., 3], back)
        new = self.tidy(new, tail[..., 3], np.minimum(smooth[:, 0], back))
        if near[0] > far[0] + 5:                             # the near heel over the far leg: the two rims meet in a tick
            rows = np.arange(self.hip_y + 40, max(self.hip_y + 41, int(near[1]) - 20))
            y0 = int(rows[int(np.argmin(even[rows, 0]))])
            d = np.hypot(np.arange(self.h, dtype=np.float32)[:, None] - y0 + 4, xx - even[y0, 0])
            new = self._rounded(new, np.clip((15.0 - d) / 5.0, 0, 1), 2.2)
        new = self.no_pinholes(self.round_top(new))
        r = self.ramp[:, None, None]
        out = out * (1 - r) + new * r
        al = out[..., 3:4]
        rgb = np.where(al > 0.5, out[..., :3] * 255.0 / np.maximum(al, 1e-3), 0)
        res = np.clip(np.concatenate([rgb, al], axis=2) + 0.5, 0, 255).astype(np.uint8)
        lab, n = ndimage.label(res[..., 3] > 24)
        if n > 1:                                            # crumbs of the frame's own tail
            size = ndimage.sum(res[..., 3] > 24, lab, range(1, n + 1))
            res[np.isin(lab, 1 + np.nonzero(size < 0.02 * size.max())[0])] = 0
        res[(res[..., 3] < 90) & (ndimage.distance_transform_edt(res[..., 3] < 128) > 9)] = 0      # and its faintest traces
        return res

    def no_pinholes(self, img, most=80):
        """Where this tail ends inside the fur and the frame's own was taken away, a see-through dot or line can be left."""
        lab, n = ndimage.label(img[..., 3] < 236)
        size = np.bincount(lab.ravel()); size[0] = 0
        hole = np.isin(lab, np.nonzero((size > 0) & (size < most))[0])
        if not hole.any():
            return img
        hole = ndimage.binary_dilation(hole, iterations=1)
        j = ndimage.distance_transform_edt(hole | (img[..., 3] < 236), return_distances=False, return_indices=True)
        out = img.copy(); out[hole] = ndimage.gaussian_filter(img[j[0], j[1]], (1.0, 1.0, 0))[hole]
        return out

    def round_off(self, img, tail_alpha, edge, sigma=2.2, high=4.0):
        """Where the lower edge of the tail runs into the back of the near leg a few pixels of either stick out: in a
        small window there the outline is rounded off (premultiplied RGBA in, the same out)."""
        ys = np.arange(self.h)
        for beside in (4, 12, 20, 28):                       # the frame's own fur may fill a gap between this tail and the leg
            at = np.clip(edge - beside, 0, self.w - 1).astype(int)
            there = (tail_alpha[ys, at] > 60) & (edge < self.w * 0.5) & (ys > self.hip_y)
            if there.any():
                break
        else:
            return img
        y0, x0 = int(ys[there].max()), float(edge[int(ys[there].max())])
        yy, xx = np.mgrid[0:self.h, 0:self.w].astype(np.float32)
        return self._rounded(img, np.clip((18.0 + high - np.abs(yy - y0 - high)) / 8.0, 0, 1) * np.clip((9.0 + beside - np.abs(xx - x0)) / 6.0, 0, 1), sigma)

    def tidy(self, img, tail_alpha, edge):
        """Where the tail, the thigh fur and the legs meet, bits a few pixels wide stay behind: a tuft on the tail's rim, a
        pinhole, a tick beside the hock.  Bits thinner than any leg go, unless they are this tail's own; holes close."""
        a = img[..., 3]
        solid = a > 128
        yy, xx = np.mgrid[0:self.h, 0:self.w].astype(np.float32)
        own = np.nonzero(tail_alpha.max(axis=1) > 128)[0]
        if not len(own):
            return img
        zone = (np.abs(xx - edge[:, None]) < 46) & (yy > self.hip_y + 25) & (yy < own.max() + 14)
        disc = lambda r: np.hypot(*np.mgrid[-r:r + 1, -r:r + 1]) <= r + 0.3
        mine = ndimage.binary_dilation(tail_alpha > 12, iterations=1)      # this tail's own fringe is thin on purpose
        kept = ndimage.binary_opening(solid | (tail_alpha > 60), structure=disc(5))
        gone = zone & solid & ~mine & ~ndimage.binary_dilation(kept, iterations=1)
        lab, n = ndimage.label(~solid)
        size = np.bincount(lab.ravel(), minlength=n + 1)
        beside = np.unique(lab[ndimage.binary_dilation(solid & (tail_alpha <= 12), iterations=1)])      # (gaps in the fringe stay)
        hole = zone & np.isin(lab, [k for k in beside if k and size[k] < 40])
        if not gone.any() and not hole.any():
            return img
        out = img.copy()
        if hole.any():
            near = ndimage.distance_transform_edt(a < 230, return_distances=False, return_indices=True)
            fill = ndimage.gaussian_filter(img[near[0], near[1]], (1.0, 1.0, 0))
            m = ndimage.binary_dilation(hole, iterations=1)
            out = np.where(m[..., None], np.maximum(fill, out), out)
        if gone.any():
            m = np.clip(1.0 - 1.6 * ndimage.gaussian_filter(ndimage.binary_dilation(gone, iterations=2).astype(np.float32), 0.8), 0, 1)
            m = np.where(ndimage.binary_dilation(kept, iterations=1) | mine, 1.0, m)
            out = out * m[..., None]
        return out

    def no_lobe(self, img, tail_alpha, edge):
        """Thigh fur that hangs lower than both the tail on its left and the notch at the leg on its right looks like a
        lump under the tail: it ends on the line between the two."""
        solid = img[..., 3] > 128
        own = np.nonzero(tail_alpha.max(axis=1) > 128)[0]
        if not len(own):
            return img
        r0 = min(self.h - 1, int(own.max()) + 4)
        xe = int(edge[r0])
        cols = np.arange(max(1, xe - 44), min(self.w - 1, xe))
        if len(cols) < 12:
            return img
        top = int(own.max()) - 45
        part = solid[top:r0 + 14, cols]
        bottom = top + np.where(part[0], np.where(part.all(axis=0), part.shape[0], np.argmin(part, axis=0)), 0)
        thin = (tail_alpha[top:r0 + 14, cols] > 60).any(axis=0)
        first = int(np.nonzero(thin)[0].max()) if thin.any() else 0
        right = [k for k in range(len(cols) - 1, first, -1) if bottom[k] < r0 + 13]
        if not right or bottom[first] <= top or right[0] - first < 4:
            return img
        k1 = right[0] - int(np.argmin(bottom[right[0]:max(first, right[0] - 10):-1]))
        if k1 - first < 4:
            return img
        lo = max(0, first - 16)                              # (the lump may begin on the tail's own rim)
        first = lo + int(np.argmin(bottom[lo:first + 1]))
        k = np.arange(first, k1 + 1)
        line = np.interp(k, [first, k1], [bottom[first], bottom[k1]])
        line = line - 2.5 * np.sin(np.pi * (k - first) / max(1, k1 - first))
        if (bottom[k] - line).max() < 2:
            return img
        out = img.copy()
        yy = np.arange(self.h, dtype=np.float32)[:, None]
        keep = np.clip(line[None, :] + 0.5 - yy, 0, 1)
        keep = np.where(yy > r0 + 16, 1.0, keep)
        out[:, cols[k]] *= keep[..., None]
        return out

    def round_top(self, img, sigma=3.0):
        """The same along the upper side, from the rump down to where the tail hangs free: there the frame's own fur
        ends and this tail begins, which leaves a nick in the outline."""
        solid = img[..., 3] > 128
        first = np.where(solid.any(axis=1), np.argmax(solid, axis=1), self.w).astype(np.float32)
        yy, xx = np.mgrid[0:self.h, 0:self.w].astype(np.float32)
        m = np.clip((yy - self.hip_y - 8.0) / 12.0, 0, 1) * np.clip((xx - self.free_x) / 14.0, 0, 1)
        return self._rounded(img, m * np.clip((12.0 - np.abs(xx - first[:, None])) / 6.0, 0, 1), sigma)

    def _rounded(self, img, m, sigma):
        b = ndimage.gaussian_filter(img, (sigma, sigma, 0))
        a0, ab = img[..., 3], b[..., 3]
        a1 = a0 * (1 - m) + 255.0 * np.clip((ab / 255.0 - 0.5) * 2.6 + 0.5, 0, 1) * m
        rgb = np.where(a0[..., None] > 128, img[..., :3] / np.maximum(a0, 1)[..., None], b[..., :3] / np.maximum(ab, 1)[..., None])
        edge_px = (m > 0) & (ab > 5) & (ab < 250)
        out = img.copy()
        out[edge_px] = np.concatenate([rgb * a1[..., None], a1[..., None]], axis=2)[edge_px]
        return out

    def no_splinters(self, img, tail_alpha, r=6):
        """Splinters of the frame's own tail below this one: narrower than any leg, so an opening finds them."""
        own = np.nonzero(tail_alpha.max(axis=1) > 128)[0]
        if not len(own):
            return img
        yy = np.arange(self.h)[:, None]
        disc = np.hypot(*np.mgrid[-r:r + 1, -r:r + 1]) <= r + 0.3
        solid = img[..., 3] > 128
        legs = ndimage.binary_opening(solid, structure=disc)
        gone = solid & ~ndimage.binary_dilation(legs, iterations=1) & (tail_alpha < 60) & self.beside & (yy < own.max() + 12) & (yy > own.max() - 45)
        lab, n = ndimage.label(gone)
        if not n:
            return img
        size = ndimage.sum(gone, lab, range(1, n + 1))
        gone = np.isin(lab, 1 + np.nonzero(size >= 12)[0])
        keep = 1.0 - ndimage.gaussian_filter(ndimage.binary_dilation(gone, iterations=2).astype(np.float32), 0.8)
        keep = np.maximum(keep, ndimage.binary_dilation(legs, iterations=1))
        return np.maximum(img * keep[..., None], 0)
