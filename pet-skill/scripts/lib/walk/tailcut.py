"""A tail of another colour than the thighs (a white cat's orange or striped one) is taken out of every drawing.

Where tail and thigh have one colour, only the shape says which is which (plume.py: the leg's rear edge, followed from
the paw up).  A broad thigh that reaches the tail then loses its back, and a strip of the drawing's own tail stays beside
the one laid over.  Where the colours differ neither has to happen: tail and leg are told apart by colour, the drawing
keeps the whole leg and nothing of its tail, and the reference tail goes behind it.
"""
import numpy as np
from scipy import ndimage

from plume import _along
from rig import Rig, Sine, warp


def _mean(img, on, sigma):
    """Colour of the neighbourhood, of the given pixels only."""
    w = ndimage.gaussian_filter(on.astype(np.float32), sigma)
    return ndimage.gaussian_filter(img * on[..., None], (sigma, sigma, 0)) / np.maximum(w, 1e-3)[..., None], w


class TailCut:
    def __init__(self, canon, line, hip_y, ground, reach, least=30.0):
        """canon: the reference drawing (RGBA) as it came.  reach: half-width of its tail."""
        self.dist, self.s = _along(canon.shape[:2], line)
        self.reach, self.hip_y, self.ground = float(reach), int(hip_y), float(ground)
        rgb, on = canon[..., :3].astype(np.float32), canon[..., 3] > 200
        yy, xx = np.mgrid[0:canon.shape[0], 0:canon.shape[1]]
        tail = on & (self.dist < 0.6 * reach) & (self.s > 0.1)
        leg = on & (self.dist > reach + 14) & (yy > hip_y - 0.2 * (ground - hip_y)) & (xx > line[0][0]) & (xx < line[0][0] + 1.2 * (ground - hip_y))
        self.usable = False
        if tail.sum() < 300 or leg.sum() < 300:
            return
        self.leg = np.median(rgb[leg], axis=0)
        off = self._off(rgb[tail])
        spread = np.percentile(self._off(rgb[leg]), 95)
        self.limit = float(max(16.0, min(spread, 24.0)))
        self.told = [round(float(v), 1) for v in (np.median(off), np.mean(off > self.limit), spread)]
        self.usable = bool(np.median(off) > least and np.mean(off > self.limit) > 0.6 and spread < 24.0)

    def _off(self, rgb):
        """How far a colour is from the leg's, whatever the light: a lighter or darker leg counts a little only."""
        k = np.clip(rgb.mean(axis=-1, keepdims=True) / self.leg.mean(), 0.5, 1.35)
        return np.abs(rgb - self.leg * k).max(axis=-1)

    def cut(self, frame):
        """The drawing without its tail (alpha gone there)."""
        rgb, al = frame[..., :3].astype(np.float32), frame[..., 3]
        solid = al > 128
        soft, w = _mean(rgb, solid, 1.5)
        other = self._off(soft) > self.limit
        near = self.dist < self.reach + 26
        seed = solid & other & near & (self.dist < self.reach)
        lab, n = ndimage.label(ndimage.binary_opening(seed, iterations=2))
        if not n:
            return frame
        size = np.bincount(lab.ravel()); size[0] = 0
        tail = np.isin(lab, np.nonzero(size > 0.04 * size.max())[0])
        # light bands and hairs between the coloured ones belong to it too: whatever lies nearer to the coloured tail
        # than to the leg, the leg being the large pieces of its own colour that go on away from the tail
        plain = ndimage.binary_opening(solid & ~other, iterations=3)
        lab, n = ndimage.label(plain)
        away = np.unique(lab[plain & (self.dist > self.reach + 26)])
        leg = np.isin(lab, away[away > 0])
        near |= ndimage.binary_dilation(tail, iterations=3) | (ndimage.distance_transform_edt(~tail) < 26) & other
        d_tail = ndimage.distance_transform_edt(~tail); d_leg = ndimage.distance_transform_edt(~leg)
        mine = near & (d_tail + 0.5 < np.where(other, d_leg, d_leg - 3.0)) & (d_tail < 14)      # (the leg's own soft edge stays)
        mine |= near & other & (d_tail < 4)
        mine &= (d_leg > 2.2) | solid & other                # (the leg's own soft edge stays)
        # the cut follows the leg evenly: no tufts of the tail left standing on it
        touch = ndimage.binary_dilation(mine & solid, iterations=7)
        rest = solid & ~mine
        round_ = ndimage.binary_opening(rest, structure=np.hypot(*np.mgrid[-7:8, -7:8]) <= 7.3)
        left = ndimage.gaussian_filter((rest & (round_ | ~touch)).astype(np.float32), 1.3)
        out = frame.copy()
        out[..., 3] = np.where(mine, 0, np.where(touch, np.minimum(al, 255.0 * np.clip((left - 0.35) / 0.35, 0, 1)), al)).astype(np.uint8)
        lab, n = ndimage.label(out[..., 3] > 60)             # crumbs of the tail
        if n > 1:
            size = np.bincount(lab.ravel()); size[0] = 0
            bits = np.isin(lab, np.nonzero(size < 0.02 * size.max())[0]) & near
            out[..., 3][ndimage.binary_dilation(bits, iterations=2) & near & (d_leg > 2.2)] = 0
        rim = near & (out[..., 3] > 0) & ndimage.binary_dilation(mine, iterations=8) & ~ndimage.binary_erosion(leg, iterations=5)
        if rim.any():                                        # the seam's mixed colour: from the leg beside it
            clean = ndimage.binary_erosion(leg, iterations=5)
            j = ndimage.distance_transform_edt(~clean, return_distances=False, return_indices=True)
            out[..., :3][rim] = ndimage.gaussian_filter(frame[j[0], j[1], :3].astype(np.float32), (1, 1, 0))[rim]
        return out


class Behind:
    """The reference drawing's own tail as a layer behind the animal, swaying by itself."""
    bushy = True
    inner = None

    def __init__(self, drawn, bare, line, ground, reach, k=1.4, under=16):
        """drawn: the reference drawing; bare: the same without its tail (TailCut.cut)."""
        h, w = drawn.shape[:2]
        al = drawn[..., 3].astype(np.float32)
        own = np.clip((al - bare[..., 3]) / np.maximum(al, 1.0), 0, 1)
        own[al < 8] = 0
        layer = drawn.astype(np.float32); layer[..., 3] = al * own
        # it goes on a little way under the fur of the rump: where the two edges meet nothing shines through
        solid = own > 0.9
        d, j = ndimage.distance_transform_edt(~solid, return_indices=True)
        hidden = (bare[..., 3] > 60) & (d <= under) & solid.any()
        fill = ndimage.gaussian_filter(drawn[j[0], j[1], :3].astype(np.float32), (2, 2, 0))
        layer[hidden, :3] = fill[hidden]; layer[hidden, 3] = 255.0 * np.clip((under - d[hidden]) / 4.0, 0, 1)
        self.layer = np.clip(layer + 0.5, 0, 255).astype(np.uint8)
        self.rig = Rig((w, h), ground)
        self.rig.tail(line, amp=Sine(6.5 * k, 1, 0.05).plus(2.0 * k, 2, 0.40), lag=0.30, radius=(reach * 1.5, reach * 2.4))

    def over(self, frame, near, far, t):
        tail = warp(self.layer, *self.rig.field(t)).astype(np.float32); f = frame.astype(np.float32)
        a, b = f[..., 3:4] / 255.0, tail[..., 3:4] / 255.0
        al = a + b * (1 - a)
        rgb = (f[..., :3] * a + tail[..., :3] * b * (1 - a)) / np.maximum(al, 1e-3)
        return np.clip(np.concatenate([rgb, al * 255.0], axis=2) + 0.5, 0, 255).astype(np.uint8)
