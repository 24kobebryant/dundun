# Examples: what passes, what does not, and why the limits are where they are

Look at the pictures at full size. Each pair says how to see the fault and what to do about it.

## A whole case: Dora, a long-haired white dog
Input: 3 photos (none from the front), style `realistic`. Two base images; 12 action grids and 13 walk grids kept, plus those drawn again.

![the finished walk](examples/walk-pass.jpg)

Her walk needed five versions. This is the order in which the faults were found, and by whom:

| version | verdict | found by |
|---|---|---|
| first: near and far legs sharing drawings | "looks strange, the way it walks" | the person it was shown to, at normal speed. Cause: 24 frames that were 12 frames played twice, a frozen body, sliding paws |
| 1: full stride, all four legs drawn | a leg that turns dark, a paw that waits and jumps | every frame enlarged |
| 2: one-leg grids of both hind legs | a paw that turns one way and back, a leg that is suddenly larger | every frame enlarged |
| 3: one-leg grids of both front legs | four more faults of that kind | an independent reviewer; the makers had missed them |
| 4: other drawings at those frames | the tail is 12% greyer than it was drawn | an independent reviewer who held it next to the base picture. The check, the makers and a second person had passed it: in all 24 frames the tail was equally grey, so nothing flickered |
| 5: the tail keeps its drawn colour | passed by the check, the makers and a second person | |

What to learn from it: draw the full stride and the one-leg grids from the start, look at every frame, hold the walk next to the base picture (a fault that is
the same in every frame does not show between frames), and let somebody else look.

## Base images
**Glow** ![](examples/base-glow.jpg)
*See it*: third column of the edges sheet: a band along the back instead of a thin line. On a white page it is invisible; `soft_edge` warns. Long fur gives the
same warning rightly. *Do*: `redraw.py ... --fix halo`.

**Pale rim** ![](examples/base-pale-rim.jpg)
*See it*: a light line around the ears on the dark column; `pale_rim` fails. *Do*: `--fix halo`. The build repairs the see-through part of a rim, not a solid one, and the image model copies both.

## Grids
**Haze** ![](examples/grid-haze.jpg)
*See it*: on a grey page it looks like nothing much. `pose_count` finds one pose instead of eight, because the haze joins them; the see-through map is white. *Do*: `--fix background`.

**Faint haze** ![](examples/grid-faint-haze.jpg)
*See it*: only on the map; `no_haze` warns. In a grid the build wipes what is this faint: look whether the fur edges are good, then keep it. In a **base** the same haze is a fault, because
the image model copies it into everything it draws from that base.

## Actions
**A pose is missing** ![](examples/action-missing-pose.jpg)
*See it*: `check_pack.py`: "from frame 46 to 47 the pet changes size at once (-36% high)"; at normal speed the head snaps down. *Do*: draw the grid that holds this moment again with
`--fix sequence`; if it stays, leave the action out.

**Two poses in one frame** ![](examples/action-ghost.jpg)
*See it*: a see-through second pet, most often only a pair of see-through paws. `check_pack.py` names the frame ("see-through"). It comes from an in-between frame of two
drawings that are too far apart. *Do*: as above. A second nose or one paw too many in a single such frame, which only the review finds: build again, the program leaves that frame out by itself.

**The steps are not even** ![](examples/action-even-steps.jpg)
*See it*: above, from frame 3 to frame 4 the whole rear drops, and frames 6 to 8 are the same picture; no in-between can fill that. Below, drawn again: chest, rear and head come down
by a third or a half at a time. *Do*: `redraw.py ... --fix sequence`. A grid that goes on from another one (`roll8` after `lie8`) gets that grid as its last reference.

## Walk
**Half a stride twice** ![](examples/walk-half-repeated.jpg)
*See it*: compare frame `i` with `i + 12`. `full_cycle` near 0. *Do*: the missing half has to be drawn. No choice of frames can mend it.

**A fifth leg** ![](examples/walk-fifth-leg.jpg)
*See it*: count the legs in every frame; here it hangs under the tail. `left_behind`. *Do*: a program fault, not a drawing fault (this one is mended). Report it; do not pack.

**A torn leg** ![](examples/walk-torn-leg.jpg)
*See it*: one frame only, a paw on a thread. `torn_leg`. All other numbers of this walk were good. *Do*: another drawing in that place (`walk_step.py` tries by itself), else check
the paw marks of the drawing for near and far mixed up.

**A leg that is not joined to the body** ![](examples/walk-leg-stub.jpg)
*See it*: upper row, the far hind leg behind the standing one: in 4 a straight stick with a round top beside the thigh, no hock; in 5 a lump. Lower row: the same moments with other drawings of the same grids. **No check finds it**:
the outline, how much of the leg's shape stays from one frame to the next, its width and its slant were measured on this walk and on accepted ones, and accepted walks have the same or worse numbers. The maker
had passed over it with every frame enlarged. *Do*: go leg by leg, not frame by frame (`legs-*.jpg`); put the drawings into `not_hind` and let others take their place (`walk.md`, 4).

**A leg changes shade** ![](examples/walk-shade.jpg)
*See it*: go through the frames looking only at the far leg. `tone`. At speed it flickers. *Do*: another drawing; if all drawings of that leg differ, draw its one-leg grid again.

**The tail has another colour than the body** ![](examples/walk-tail-shade.jpg)
*See it*: hold a frame next to the base picture. `tail_shade`, for long-haired tails. *Do*: a program fault (evening out the shade of the far legs had taken the tail along;
mended). Report it; do not pack.

**A paw turns and turns back** ![](examples/walk-paw-flips.jpg)
*See it*: the paw of the lifted far leg: down, flat, down. `paw_turn`, `shank_turn`. *Do*: the two drawings are in the wrong order or one does not belong; leave it out.

**A paw waits and jumps** ![](examples/walk-swing.jpg)
*See it*: follow one lifted paw: 16 and 17 nearly the same place, then far ahead. `swing`. *Do*: the passing pose is missing: `walk_step.py work --more "near hind"`.

**Joint and width jump** ![](examples/walk-heel-width.jpg)
*See it*: the hind leg is thin in 18, thick in 19, the joint sits elsewhere. `heel`, `leg_width`. *Do*: leave one of the drawings out, or draw the grid again.

## Where the limits come from
Between what people accepted and what they refused. "Accepted": the walk of one tabby cat, and Dora's version 5. "Refused": 14 walks of 8 pets. Two accepted walks are few: when you
have an accepted walk that the check refuses, tell the makers, with the numbers. `left_behind`, `stretched` and `paw_shade` were measured later, on 204 results of earlier walks and on six walks of six pets that
people or reviewers had accepted: "accepted" is the highest number among those that pass.

| `check_walk.py` | accepted | limit | refused, up to |
|---|---|---|---|
| `full_cycle` (more is better) | 0.70 to 0.80 | at least 0.45 | 0 to 0.15 |
| `even_max` / `even_spread` | 1.42 / 0.17 | 1.60 / 0.27 | 1.79 / 0.35 |
| `slide_rms` / `slide_max` | 0.10 / 0.42 | 0.20 / 0.60 | 0.56 / 1.44 |
| `ground` (pixels) | 2 | 2.5 | 5 |
| `left_behind` | 0.59 | 0.78 | 0.89 to 0.93 |
| `paw_width` / `leg_width` | 1.23 / 1.41 | 1.35 / 1.50 | 1.89 / 2.23 |
| `flat_paw` | 1.22 | 1.40 | 1.58 |
| `tone` | 0.87 | 1.15 | 1.91 |
| `tail_shade` | 0 to 0.02 | 0.06 | 0.12 |
| `heel` | 3.2 | 4.5 | 14.9 |
| `swing` | 1.45 | 1.9 | 10.5 |
| `lifted_size` | 1.20 | 1.22 | 1.35 |
| `paw_turn` / `shank_turn` (degrees) | 19 / 36 | 22 / 42 | 42 / 48 |
| `torn_leg` | 0.42 | 1.5 | 6.3 |
| `stretched` | 38 | 66 | 71 to 170 |
| `paw_shade` (white paws only) | 14.2 | 15.5 | 16.4 to 41 |
| `no_paw` | 0.75 | 0.8 | 0.92 |

| other checks | accepted | limit | refused |
|---|---|---|---|
| `no_haze` (99 accepted images, 4 refused) | 0.8 | 3 | 66 and more |
| `pale_rim`, steps lighter / share | 18 / 0.08 | 24 / 0.15 | 34 / 0.27 |
| see-through double, % of the pet | 1.5 | 1.6 | 2.4 |
| height, one frame to the next | 19% | 22% | 36% and more |

**A leg that comes out from behind the other is not a leg grown wide.** Where the two legs of a pair lie against each other in one frame and stand apart in the next, the width that is read is that of both: `leg_width` is not judged for that step (a Shiba Inu: 1.72 at the frame where the far hind leg comes out from behind the near one; the walk was good at real size, and 65 other casts were tried in vain to lower the number). The frames are named in `look_at` ("leg width not read") and the reviewer looks at them at real size.

**A little over a limit is not a refusal.** The numbers that look at one leg at a time (`paw_width`, `leg_width`, `tone`, `heel`, `swing`, `lifted_size`, `paw_turn`, `shank_turn`) may be up to 10 % over their
limit in at most 3 frames of the 24: the check then says `must_look` instead of naming a fault, nothing is drawn again, and the reviewer decides with their eyes at the real size. A cat's walk was once
drawn again and again because one paw was 1.37 wide in one frame and the limit 1.35: 18 images, almost four hours, every new version worse, and in the end no walk. The 10 % come from 204 earlier walks: ten fall
between limit and limit + 10 %, and no eye finds a fault in them at the real size; the smallest one a reviewer did refuse there was 30 % over. The other numbers (half a stride repeated, sliding feet, the ground line, a torn leg,
uneven steps) have no such margin: people see those at once.

## Credits
The pictures on this page were drawn by an image model from these photographs, then cut, animated and labelled. All photographs: [CC BY 2.0](https://creativecommons.org/licenses/by/2.0/),
checked on their pages on 2026-12-23. The photographers have nothing to do with this project and do not endorse it.

- Dora: "Dora the Silken Windhound" ([1](https://www.flickr.com/photos/7326810@N08/4757665195), [2](https://www.flickr.com/photos/7326810@N08/4757668857)) and
  "Silken Windhound" ([3](https://www.flickr.com/photos/7326810@N08/3465905852)) by Jean Ogden Just Chaos Photography
- Tabby cat: "Carlos" ([1](https://www.flickr.com/photos/barockschloss/7142466787), [2](https://www.flickr.com/photos/barockschloss/6180200475)) and "Indignant Charly"
  ([3](https://www.flickr.com/photos/barockschloss/6180202397)) by barockschloss
