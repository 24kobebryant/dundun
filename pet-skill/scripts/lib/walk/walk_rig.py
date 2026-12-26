"""The walk's secondary motion (canvas of walk8: 502x271, ground 265).  t = gait time: near hind lands at 0,
near fore at 0.25, far hind at 0.5, far fore at 0.75."""
import numpy as np
from scipy.ndimage import gaussian_filter1d

from rig import Rig, Sine, smoothstep


def leaning(model, which, n=96):
    """Where the paw of the NEAR leg of a pair is, -1 (furthest back) .. 1 (furthest forward), as a smooth function of
    gait time: the shoulder blade and the thigh turn with it."""
    x = np.array([model.leg(i / n - (0.25 if which == "fore" else 0.0), which)[0] for i in range(n)])
    x = gaussian_filter1d(x, n / 24.0, mode="wrap")
    x = 2 * (x - x.min()) / (x.max() - x.min()) - 1
    return lambda t: float(np.interp((t % 1.0) * n, np.arange(n + 1), np.append(x, x[0])))


def make(size=(502, 271), ground=265, k=1.0, dx=0, dy=0, tail=None, head_back=2.3, nod=0.9, X=None, Y=None,
         sway=True, lean=None):
    """dx, dy: shift of the canvas against the reference canvas (see gait.Geom).
    tail: centre line of the tail from base to tip in canvas pixels (default: the first walk sheet's).
    head_back: how much of the shoulders' bob (3.6) the head takes back out; nod: degrees of nodding."""
    r = Rig(size, ground)
    # X, Y: maps from the reference canvas to this pet's (measure.measure); default: a plain shift
    X = X or (lambda x: x + dx)
    Y = Y or (lambda y: y + dy)
    # shoulders highest when a fore leg is vertical under them (0.35 after its landing), hips likewise
    r.seesaw(x_front=X(355), x_rear=X(135), front=Sine(-3.6 * k, 2, 0.10), rear=Sine(-3.0 * k, 2, 0.27), fade_top=Y(178))
    # shoulder blade pushing up under the skin
    r.bump((X(345), Y(66)), (26, 20), dy=Sine(-1.6 * k, 2, 0.10))
    # a cat holds its head much steadier than its shoulders: part of the shoulders' bob (head_back of 3.6) is taken back
    # out, and it nods a little as a fore paw lands
    r.head(pivot=(X(352), Y(96)), x0=X(352), x1=X(412), angle=Sine(nod * k, 2, 0.30), dy=Sine(head_back * k, 2, 0.11),
           y_fade=(Y(142), Y(188)))                 # a front paw reaching forward passes under the head
    if lean:
        # What tells the left step from the right one: only the near leg's shoulder blade and thigh lie under the coat we
        # look at.  They turn about their upper ends as the leg goes forward and back, once per stride.
        ux, uy = X(1) - X(0), Y(1) - Y(0)
        fore, hind = lean["fore"], lean["hind"]
        w = r.blob(X(350), Y(104), 32 * ux, 32 * uy) * smoothstep((Y(165) - r.yy) / (45 * uy)) * smoothstep((r.yy - Y(58)) / (22 * uy))
        r.turn((X(346), Y(66)), w, angle=lambda t: -5.0 * k * fore(t - 0.02), dy=lambda t: -1.0 * k * fore(t + 0.08))
        w = r.blob(X(150), Y(108), 36 * ux, 30 * uy) * smoothstep((Y(170) - r.yy) / (50 * uy)) * smoothstep((r.yy - Y(62)) / (22 * uy))
        r.turn((X(148), Y(84)), w, angle=lambda t: -4.5 * k * hind(t - 0.02))
        # the chest on the other side comes forward with the far leg; the trunk sways a little between the two halves
        r.bump((X(392), Y(116)), (20 * ux, 22 * uy), dx=lambda t: 1.4 * k * fore(t + 0.5), fade_top=Y(178))
        r.seesaw(x_front=X(355), x_rear=X(135), front=Sine(0.9 * k, 1, 0.40), rear=Sine(1.0 * k, 1, 0.12), fade_top=Y(178))
        r.head(pivot=(X(352), Y(96)), x0=X(352), x1=X(412), angle=Sine(0.8 * k, 1, 0.52), dx=Sine(1.3 * k, 1, 0.36), dy=Sine(0.6 * k, 1, 0.05),
               y_fade=(Y(142), Y(188)))
    # tail: slow sway travelling to the tip, plus the bounce of the hips
    line = tail or [(X(x), Y(y)) for x, y in [(113, 100), (100, 135), (80, 160), (52, 180), (12, 193)]]
    if sway:
        r.tail(line, amp=Sine(6.5 * k, 1, 0.05).plus(2.0 * k, 2, 0.40), lag=0.30)
    return r
