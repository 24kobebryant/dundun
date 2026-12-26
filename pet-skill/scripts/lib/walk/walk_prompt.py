"""Frame-by-frame text for a slow-motion walk grid covering any part of the stride.

Gait time t in [0, 1): near hind lands at 0, near fore at 0.25, far hind at 0.5, far fore at 0.75 (the walk of
gait.py).  A leg's own phase q = t - its landing time; it is on the ground while q < DUTY.
"near" = the legs on the viewer's side.  Every walk is drawn as one full stride: near and far legs have their own drawings,
and no drawing is used for both.  Eight standard grids: A to D are the four quarters of the stride, E to H show one leg
each swinging past the standing one while the other three legs stand still (an image model draws that passing moment
poorly when all four legs move).  A fill grid covers the part the builder reports as not drawn.
"""
DUTY = 0.60
LAND = {"near hind": 0.0, "near front": 0.25, "far hind": 0.5, "far front": 0.75}
PARTS = {"A": (0.0, 0.25), "B": (0.25, 0.5), "C": (0.5, 0.75), "D": (0.75, 1.0)}
ONE_LEG = {"E": "near hind", "F": "far hind", "G": "near front", "H": "far front"}
STANDARD = "ABCDEFGH"
PASSING = (-1.5, -1.0, -0.5, 0.0, 0.4, 0.8, 1.3, 1.8)      # the swinging paw against the standing one, in paw-lengths


def leg_phase(t, leg):
    return (t - LAND[leg]) % 1.0


def describe(q, hind):
    joint, top, ahead = ("hock", "hip", "under the rear half of the belly") if hind else ("wrist", "shoulder", "below the chin")
    if q < 0.07:
        return f"has just landed: paw flat on the ground far forward, {ahead}", True
    if q < 0.22:
        return f"paw flat on the ground ahead of the {top}, the leg sloping forward", True
    if q < 0.38:
        return f"paw flat on the ground straight under the {top}, the leg vertical, carrying the weight", True
    if q < 0.52:
        return f"paw flat on the ground behind the {top}, the leg sloping back", True
    if q < DUTY:
        return "stretched far back, heel raised, only the toes still touching the ground", True
    u = (q - DUTY) / (1 - DUTY)
    if u < 0.2:
        return f"has just left the ground: paw hanging a little above the ground far behind, toes pointing down and back, {joint} rising", False
    if u < 0.42:
        return f"in the air, {joint} folded, swinging forward, the paw still clearly BEHIND the other {'hind' if hind else 'front'} leg", False
    if u < 0.6:
        return f"in the air, {joint} folded, passing the other {'hind' if hind else 'front'} leg: the two legs cross", False
    if u < 0.85:
        return f"in the air AHEAD of the other {'hind' if hind else 'front'} leg, reaching forward, about one paw-height above the ground", False
    return "stretched forward, the paw just above the ground, about to touch down", False


def near_rule(t):
    """paws.json "near" for the two pairs at time t, or None for a pair with both paws down (or both up)."""
    out = {}
    for pair, w in (("hind", "hind"), ("fore", "front")):
        n = leg_phase(t, f"near {w}") >= DUTY
        f = leg_phase(t, f"far {w}") >= DUTY
        if n != f:
            out[pair] = "air" if n else "ground"
        elif not n:                                  # both down: the one that landed last stands in front
            out[pair] = "front" if leg_phase(t, f"near {w}") < leg_phase(t, f"far {w}") else "back"
        else:
            out[pair] = None
    return out


DEPTH = ("Depth order in every frame: the two NEAR legs are complete and on top (thigh or shoulder on the visible "
         "flank, nothing of them hidden). The two FAR legs are on the other side of the body: they come down from behind "
         "the belly or chest and stand in the soft shadow under the body: over their whole length they are clearly darker and "
         "a little greyer than the near legs, also when the coat is white or black, so that one can tell near from far at a "
         "glance in every single frame. Wherever a near leg and a far leg overlap, the near leg covers the "
         "far one. A far leg is never drawn in front of a near leg, and near and far never change places between frames.")
SAME = ("\n- Exactly four legs in every frame: two front, two hind. Never a fifth leg, never a paw left behind on the "
        "ground when its leg has moved on. At least two paws are flat on the ground in every frame. A paw in the air "
        "is clearly above the baseline (about one paw-height), never higher than its own wrist or hock."
        "\n- Leg thickness and paw size never change: every shank and every paw is as wide in frame 1 as in frame 8."
        "\n- The far legs have one constant tone, the same in all 8 frames: not dark in some frames and light in others."
        "\n- Fur on the backs of the legs is as long in every frame as in image 1, with the same even outline: no tuft that "
        "appears in some frames only, also not between the tail and the thigh.\n{PROFILE}")
SIZE = ("Size: each {species}'s full length from nose to tail tip is about 80% of the width of its cell; the whole "
        "animal, including ear tips, tail tip and every paw, stays inside its own cell.")


def one_leg(leg, n=8):
    """(act, plan) of a grid in which only `leg` moves: its paw passes the standing leg of the same pair."""
    t = (LAND[leg] + DUTY + 0.5 * (1 - DUTY)) % 1.0; side, end = leg.split()
    partner = ("far " if side == "near" else "near ") + end; hind = end == "hind"
    joint, knee, top = ("hock", "knee", "hip") if hind else ("wrist", "elbow", "shoulder")
    rest = [f"the {partner.upper()} leg stands vertically under the {top}, its paw flat on the ground"]
    rest += [f"the {q.upper()} leg: {describe(leg_phase(t, q), 'hind' in q)[0]}" for q in LAND if q not in (leg, partner)]
    where = lambda d: "exactly level with the standing paw: seen from the side the two lower legs cross" if d == 0 else \
        f"{abs(d)} paw-lengths {'BEHIND' if d < 0 else 'AHEAD OF'} the standing paw"
    lines = [f"- Frame {i + 1}: the {leg.upper()} paw is in the air, {where(d)}; the {partner.upper()} leg stands vertically, paw flat on the ground."
             for i, d in enumerate(PASSING)]
    over = (f"The swinging {leg.upper()} leg is in front: where the two cross, it covers the standing far leg." if side == "near" else
            f"The swinging {leg.upper()} leg is behind: where the two cross, the standing near leg covers it.")
    act = dict(
        state="walk", view="side", cols=4, rows=2, canvas="Landscape canvas (3:2).",
        intro=("the same {species} shown 8 times in a grid, walking calmly in exact side view facing {fwd}, in extra slow motion. The 8 "
               "frames are 8 consecutive moments, at equal short time intervals, of only about 12% of ONE walking stride, like a Muybridge "
               "animal-locomotion photo series."),
        consistency=("Consistency across the grid: the torso, neck, head, ears and tail are the SAME in all 8 frames, as if copied and "
                     "pasted: same size, same shape, same height above the ground, same place in the cell; the back stays level, the head "
                     "looks straight ahead and the tail is held exactly as in image 1. Only one leg changes from frame to frame. The {species} "
                     "walks in place as on a treadmill: it does not travel across its cell. Every paw that touches the ground stands on one "
                     "horizontal baseline at the same height in every cell. Do not redraw the {species} larger or smaller from frame to frame."),
        frames=(f"State action: a calm four-beat walk to the {{FWD_UP}} in pure side view, stopped at one single moment and shown in extreme "
                f"slow motion: the {leg.upper()} paw swings forward past the standing {partner.upper()} leg. \"Near\" legs are the two legs on the side "
                f"of the body facing the camera; \"far\" legs are the two on the other side. The three other legs stand on the ground and are the "
                f"same in all 8 frames: {'; '.join(rest)}. Only the {leg.upper()} leg moves: {'thigh' if hind else 'upper arm'} lifted, {knee} bent, {joint} "
                f"folded, the paw in the air about one paw-height above the baseline, toes pointing down and {'forward' if hind else 'back'}. Its paw travels "
                f"forward by the same small distance from every frame to the next. Follow the frame list exactly (a paw-length is the "
                f"length of one paw on the ground):\n" + "\n".join(lines) + "\n- " + over + "\n- " + DEPTH + SAME),
        size=SIZE)
    return act, dict(t=[round(t, 4)] * n, near=[near_rule(t)] * n)


def standard(letter):
    """(act, plan) of one of the eight standard grids."""
    return grid(*PARTS[letter]) if letter in PARTS else one_leg(ONE_LEG[letter])


def grid(t0, t1, focus=None, n=8):
    """Returns (act, plan): act is an action entry for make_prompt.build_side; plan = dict(t=[...], near=[...])."""
    ts = [(t0 + (t1 - t0) * i / (n - 1)) % 1.0 for i in range(n)]
    lines, swing, last = [], set(), {}
    for i, t in enumerate(ts):
        parts = []
        for leg in ("near hind", "far hind", "near front", "far front"):
            text, down = describe(leg_phase(t, leg), "hind" in leg)
            if not down:
                swing.add(leg)
            if last.get(leg) == text:
                text += " (the same stage as the frame before, a small step further along)"
            else:
                last[leg] = text
            parts.append(f"the {leg.upper()} leg: {text}")
        lines.append(f"- Frame {i + 1}: " + "; ".join(parts) + ".")
    sw = sorted(swing, key=lambda s: ("hind" not in s, s))
    if focus:
        sw = [s for s in sw if (focus == "hind") == ("hind" in s)] or sw
    subject = " and ".join("the " + s.upper() + " leg" for s in sw) or "the weight moving over the standing legs"
    share = int(round(100 * ((t1 - t0) % 1.0 or 1.0)))
    act = dict(
        state="walk", view="side", cols=4, rows=2, canvas="Landscape canvas (3:2).",
        intro=("the same {species} shown 8 times in a grid, walking calmly in exact side view facing {fwd}, in extra slow "
               f"motion. The 8 frames are 8 consecutive moments, at equal short time intervals, of only about {share}% of "
               "ONE walking stride, like a Muybridge animal-locomotion photo series."),
        consistency=("Consistency across the grid: the torso, neck, head, ears and tail are the SAME in all 8 frames, as if "
                     "copied and pasted: same size, same shape, same height above the ground, same place in the cell; the back "
                     "stays level, the head looks straight ahead and the tail is held exactly as in image 1. Only the four "
                     "legs change from frame to frame. The {species} walks in place as on a treadmill: it does not travel "
                     "across its cell. Every paw that touches the ground stands on one horizontal baseline at the same height "
                     "in every cell. Do not redraw the {species} larger or smaller from frame to frame."),
        frames=("State action: a calm four-beat walk to the {FWD_UP} in pure side view. \"Near\" legs are the two legs on the "
                "side of the body facing the camera; \"far\" legs are the two on the other side. While a paw is on the ground "
                "it stays flat on the baseline and slides steadily backward under the body; a paw in the air swings forward. "
                f"The subject of this image is {subject}: every leg moves only a little from one frame to the next, always "
                "in the same direction, never back. Follow the frame list exactly:\n" + "\n".join(lines) + "\n- " + DEPTH + SAME),
        size=SIZE,
    )
    return act, dict(t=[round(t, 4) for t in ts], near=[near_rule(t) for t in ts])


def between(w, p0, p1):
    """Text for a guide picture of two drawings that exist already: the pair `w` just before (pair phase p0) and just after (p1) the part to draw."""
    end = "hind" if w == "hind" else "front"; off = LAND["near " + end]; body = "thigh and flank" if w == "hind" else "shoulder"
    legs = lambda p: "; ".join(f"the {s} {end.upper()} leg {describe(leg_phase(p + off, f'{s.lower()} {end}'), w == 'hind')[0]}" for s in ("NEAR", "FAR"))
    return (f" Image 4 shows two drawings of this same {{species}} from the same walk, already approved: on the LEFT the moment just BEFORE frame 1, on the RIGHT the moment "
            f"just AFTER frame 8. Look there at the two {end} legs only and at which of them is which. Left: {legs(p0)}. Right: {legs(p1)}. The near {end} leg is the one whose {body} lies on top of the body. "
            f"The 8 frames of this grid lead from the left picture to the right one in 8 equal small steps: the leg that is near there is near in all 8 frames, the leg that is behind the other one "
            f"there starts behind it here too, and the two never trade places. The other two legs follow the frame list. Do not copy the two drawings themselves into the grid.")
