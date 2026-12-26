"""Secondary motion for finished frames: small, smooth warps that make a pinned body move again.

The stabilising steps (lock_core, stabilize_static) copy one reference drawing of the body into every
frame so the fur does not shimmer.  That also removes every sign of life: the body becomes a sticker.
This module puts motion back *without* bringing the shimmer back: every frame is the same pixels,
resampled through a smooth displacement field that changes over time.

A rig is a list of components.  Each component gives a displacement field D(x, y, t) in pixels
(positive x = right, positive y = down) for canvas position (x, y) at loop time t in [0, 1).
All fields are added and the frame is resampled once (premultiplied bilinear).

    from rig import Rig, Sine
    r = Rig(size=(w, h), ground=265)
    r.seesaw(x_front=355, x_rear=135, front=Sine(3.5, 2, 0.10), rear=Sine(3.0, 2, 0.29), fade_top=175)
    r.head(pivot=(352, 95), x0=350, x1=410, follow=..., angle=Sine(1.2, 2, 0.16))
    r.tail([(113, 100), (100, 135), (80, 160), (52, 180), (12, 193)], amp=Sine(7, 1, 0.0), lag=0.35)
    out = r.apply(frame_rgba, t)

Time functions are small sums of sines so every loop closes exactly.
"""
import numpy as np
from scipy.ndimage import gaussian_filter, gaussian_filter1d, map_coordinates


class Sine:
    """a * cos(2*pi*(f*t - phase)) (+ more terms).  `phase` is the loop time of the first maximum."""

    def __init__(self, amp, freq=1, phase=0.0, bias=0.0):
        self.terms = [(amp, freq, phase)]
        self.bias = bias

    def plus(self, amp, freq=1, phase=0.0):
        self.terms.append((amp, freq, phase))
        return self

    def __call__(self, t):
        return self.bias + sum(a * np.cos(2 * np.pi * (f * (t - p))) for a, f, p in self.terms)


class Pulse:
    """A short bump: 0 outside [t0, t0+dur], a raised cosine of height amp inside.  Loops with period 1."""

    def __init__(self, amp, t0, dur, repeat=1):
        self.amp, self.t0, self.dur, self.repeat = amp, t0, dur, repeat

    def __call__(self, t):
        u = ((np.asarray(t, np.float32) * self.repeat - self.t0) % 1.0) / self.dur
        return np.where(u <= 1.0, self.amp * 0.5 * (1 - np.cos(2 * np.pi * np.clip(u, 0, 1))), 0.0)


def const(v):
    return lambda t: v


def smoothstep(x):
    x = np.clip(x, 0.0, 1.0)
    return x * x * (3 - 2 * x)


class Rig:
    def __init__(self, size, ground=None):
        self.w, self.h = size
        self.ground = ground if ground is not None else self.h - 1
        self.yy, self.xx = np.mgrid[0:self.h, 0:self.w].astype(np.float32)
        self.parts = []          # callables t -> (dx, dy) arrays

    # ---- weights -------------------------------------------------------------------------
    def ground_fade(self, fade_top):
        """1 above fade_top, falling to 0 at the ground line: paws on the ground do not move."""
        return smoothstep((self.ground - 3 - self.yy) / max(1.0, self.ground - 3 - fade_top))

    def blob(self, cx, cy, sx, sy):
        return np.exp(-0.5 * (((self.xx - cx) / sx) ** 2 + ((self.yy - cy) / sy) ** 2))

    # ---- components ----------------------------------------------------------------------
    def seesaw(self, x_front, x_rear, front, rear, fade_top, x_fn=None):
        """Vertical motion of the trunk: `front(t)` px at x_front, `rear(t)` px at x_rear (negative = up),
        linear in between and constant beyond; fades to zero toward the ground."""
        a = np.clip((self.xx - x_rear) / float(x_front - x_rear), 0.0, 1.0)
        g = self.ground_fade(fade_top)
        self.parts.append(lambda t: (0.0, (a * front(t) + (1 - a) * rear(t)) * g))
        return self

    def bump(self, center, sigma, dx=None, dy=None, fade_top=None):
        w = self.blob(center[0], center[1], sigma[0], sigma[1])
        if fade_top is not None:
            w = w * self.ground_fade(fade_top)
        fx = dx or const(0.0)
        fy = dy or const(0.0)
        self.parts.append(lambda t: (w * fx(t), w * fy(t)))
        return self

    def head(self, pivot, x0, x1, angle=None, dx=None, dy=None, axis=(1.0, 0.0), y_fade=None):
        """Everything past x1 along `axis` (from x0) belongs to the head: it is rotated by angle(t) degrees
        about `pivot` and shifted by (dx(t), dy(t)); between x0 and x1 the neck blends in.
        y_fade = (y_full, y_zero): the head ends there (full above y_full, nothing below y_zero).  Needed where
        something else reaches under the head: a front paw stretched forward must not nod along."""
        proj = self.xx * axis[0] + self.yy * axis[1]
        w = smoothstep((proj - x0) / float(x1 - x0))
        if y_fade is not None:
            w = w * smoothstep((y_fade[1] - self.yy) / float(y_fade[1] - y_fade[0]))
        rx, ry = self.xx - pivot[0], self.yy - pivot[1]
        fa = angle or const(0.0)
        fx = dx or const(0.0)
        fy = dy or const(0.0)

        def part(t):
            th = np.deg2rad(fa(t))
            c, s = np.cos(th) - 1.0, np.sin(th)
            return (w * (c * rx - s * ry + fx(t)), w * (s * rx + c * ry + fy(t)))
        self.parts.append(part)
        return self

    def turn(self, pivot, weight, angle=None, dx=None, dy=None):
        """Whatever `weight` (an array, 0..1) covers is rotated by angle(t) degrees about `pivot` and shifted:
        an ear that flicks, a tail tip that lifts, a head that tilts."""
        w = np.asarray(weight, np.float32)
        rx, ry = self.xx - pivot[0], self.yy - pivot[1]
        fa = angle or const(0.0)
        fx = dx or const(0.0)
        fy = dy or const(0.0)

        def part(t):
            th = np.deg2rad(fa(t))
            c, s = np.cos(th) - 1.0, np.sin(th)
            return (w * (c * rx - s * ry + fx(t)), w * (s * rx + c * ry + fy(t)))
        self.parts.append(part)
        return self

    def tail(self, line, amp, lag=0.35, power=1.4, radius=(13, 30), root=0.12, along=None):
        """A travelling wave along a tail.  `line` is the tail's centre line from base to tip.
        Each point moves sideways (normal to the tail) by amp(t - lag*s) * s**power, s = 0 at the base, 1 at the tip.
        Pixels within radius[0] px of the centre line move fully, beyond radius[1] not at all."""
        pts = np.asarray(line, np.float32)
        seg = np.linalg.norm(np.diff(pts, axis=0), axis=1)
        cum = np.concatenate([[0], np.cumsum(seg)])
        n = 240
        ss = np.linspace(0, cum[-1], n)
        px = np.interp(ss, cum, pts[:, 0])
        py = np.interp(ss, cum, pts[:, 1])
        tx, ty = np.gradient(px), np.gradient(py)
        # the line has corners at its points and the direction would jump there: a crack across the tail when it sways
        tx, ty = (gaussian_filter1d(v, 14, mode="nearest") for v in (tx, ty))
        ln = np.hypot(tx, ty) + 1e-6
        nx, ny = -ty / ln, tx / ln
        # nearest centre-line sample for every pixel (in blocks to bound memory)
        best = np.full((self.h, self.w), 1e9, np.float32)
        idx = np.zeros((self.h, self.w), np.int32)
        for i in range(n):
            d = (self.xx - px[i]) ** 2 + (self.yy - py[i]) ** 2
            m = d < best
            best[m] = d[m]
            idx[m] = i
        dist = np.sqrt(best)
        s = (ss[idx] / cum[-1]).astype(np.float32)
        w = smoothstep((radius[1] - dist) / float(radius[1] - radius[0])) * smoothstep(s / root)
        gain = w * s ** power
        nxm, nym = nx[idx].astype(np.float32), ny[idx].astype(np.float32)
        txm, tym = (tx / ln)[idx].astype(np.float32), (ty / ln)[idx].astype(np.float32)

        # on the inner side of a bend neighbouring pixels belong to points of the line far apart: evened out too
        s, gain, nxm, nym, txm, tym = (gaussian_filter(v, 4.0) for v in (s, gain, nxm, nym, txm, tym))

        def part(t):
            a = amp(t - lag * s) if not np.isscalar(s) else amp(t)
            dxv, dyv = gain * a * nxm, gain * a * nym
            if along is not None:
                b = along(t - lag * s)
                dxv, dyv = dxv + gain * b * txm, dyv + gain * b * tym
            return dxv, dyv
        self.parts.append(part)
        return self

    def breathe(self, anchor, amount, region=None, sigma=None):
        """Scale about `anchor` by (1 + amount_x(t), 1 + amount_y(t)); amount is a pair of time functions.
        Optional soft region (cx, cy) with sigma (sx, sy) limits it to the chest."""
        w = 1.0 if region is None else self.blob(region[0], region[1], sigma[0], sigma[1])
        rx, ry = self.xx - anchor[0], self.yy - anchor[1]
        ax, ay = amount
        self.parts.append(lambda t: (w * rx * ax(t), w * ry * ay(t)))
        return self

    # ---- evaluation ----------------------------------------------------------------------
    def field(self, t):
        dx = np.zeros((self.h, self.w), np.float32)
        dy = np.zeros((self.h, self.w), np.float32)
        for p in self.parts:
            a, b = p(t)
            dx += a
            dy += b
        return dx, dy

    def apply(self, rgba, t, extra=None):
        """rgba: HxWx4 uint8.  Returns the warped frame (uint8)."""
        dx, dy = self.field(t)
        if extra is not None:
            dx, dy = dx + extra[0], dy + extra[1]
        return warp(rgba, dx, dy)


def warp(rgba, dx, dy, refine=True):
    """Move every pixel by (dx, dy), premultiplied bilinear.
    refine=True : (dx, dy) says how far the pixel AT each place moves (forward field); it is inverted by one
                  fixed-point step, which is accurate for the small, smooth fields of a rig.
    refine=False: (dx, dy) is already a backward field: out(q) = in(q - D(q))."""
    h, w = rgba.shape[:2]
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    sx, sy = xx - dx, yy - dy
    if refine:
        dx2 = map_coordinates(dx, [sy, sx], order=1, mode="nearest")
        dy2 = map_coordinates(dy, [sy, sx], order=1, mode="nearest")
        sx, sy = xx - dx2, yy - dy2
    f = rgba.astype(np.float32)
    a = f[..., 3:4] / 255.0
    pm = np.concatenate([f[..., :3] * a, f[..., 3:4]], axis=2)
    out = np.empty_like(pm)
    for c in range(4):
        out[..., c] = map_coordinates(pm[..., c], [sy, sx], order=1, mode="constant", cval=0.0)
    al = out[..., 3:4]
    rgb = np.where(al > 0.5, out[..., :3] / np.maximum(al, 1e-3) * 255.0, 0.0)
    res = np.concatenate([np.clip(rgb, 0, 255), np.clip(al, 0, 255)], axis=2)
    return (res + 0.5).astype(np.uint8)
