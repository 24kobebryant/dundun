# Look at the image

Open the image at full size and zoom into paws, tail, face and edges. Answer every line for every image, in your log, with
yes or no and what you saw. **Search enlarged, decide at the real size**: `check_grid.py --edges` also writes `...-real.jpg`, the image as small as the pet is on
the desktop, on light and on dark.
- **You see it there without looking for it: a no.** Draw the image again (`scripts/redraw.py`, `--fix` with the name given, `--feedback` in your words).
- **Only enlarged, or only with a ruler: a tiny fault.** Write it into your log and go on. Drawing again costs an image, and the next one has its own faults.
- What must be right however small it looks, because a count does not depend on the size: legs, paws, ears, eyes, tails, and markings on the wrong side.
- The new image is worse than the old one: take the old one back (`redraw.py ... --use`). The limit is reached: go on with the best, not with the last.

## Part A: the two base images
1. Is the edge clean on **both** columns of the edges sheet: no pale rim, no glow, no coloured fringe, no haze? In the third column only
   the edge of the fur and the whiskers may be white; on a short coat that is a thin line.  `halo`, `background`
   *Allowed*: a light or soft line of up to 3 px in the image, a speck of haze that `no_haze` calls "ok". Not allowed: a rim or a glow you see on the real size, light or dark.
   The check's `soft_edge` warning is normal for long fur and a fault on a short coat: decide here, in words.
2. Four legs, one tail, two ears, two eyes?  `extra-limb`, `double-part`
3. Every marking on the side where the photos show it?  `mirrored`  *Allowed*: a stripe or patch a little longer, shorter or shifted by its own width. Not allowed: one that is missing, new, or on the other side.
4. Same face, eye colour, coat length and build as in the photos, not fatter, head not larger?  `identity`, `too-fat`  *Allowed*: up to about 5 % in width or head size; the owner decides about the likeness.
5. Is the whole animal inside the picture, and do the standing paws stand on the ground?  `clipped`, `ground`  *Right, not only allowed*: in the side view the two **far** paws stand
   a little higher than the near ones, up to 4 % of the pet's height (40 px when the pet is 1000 px high): they are further away. *Allowed*: 2 % between the two near paws, or between the two front paws of the sitting pet.
   Not allowed: a paw that hangs in the air at the real size.
6. No object, ground, shadow, text, border, collar (unless the user wants it)?

Whether it looks like *their* pet only the user can say. Do not answer that for them.

## Part B: every grid, walk grids too
What is allowed here, unless a line says otherwise: sizes and builds that differ by up to 5 % between frames, feet of one row up to 3 % of the height apart (`same_ground_line` ok or warn; far paws higher as in part A),
a marking shifted by its own width, a soft or pale line of up to 3 px, one blurred toe. The programs even out size, height and colour.

**Walk grids: draw all eight before you judge the stride.** A grid of the walk that skips half a step, stands still for two frames or shows a phase twice is normal and no reason to draw it again: the
program picks the 24 best of all 64 drawings, and it alone sees which part of the stride is still missing; it asks for that part. So question 6 does not count for walk grids. What does: 1, 2, 4, 5, 7 to 11. One bad drawing of eight is no
reason either: leave it out (`walk.md`, part 4). A grid that is still useless after its redraws is put aside with `walk_step.py work --without <letter>`, and you go on with the next one; one bad grid never ends the walk.

1. Exactly one pet with four legs in every frame? Count the paws on the ground and in the air.  `extra-limb`
2. Two eyes, two ears, one tail in every frame, no second or ghost tail?  `double-part`
3. A sitting pet with a raised paw: is the place where that paw stood empty?  `extra-limb`
4. Markings on the same side of the body as in the base, in every frame?  `mirrored`
5. The same animal as the base in every frame: face, eye colour, coat pattern?  `identity`
6. (not for walk grids) Do the 8 frames show one movement, in order, in even steps: none out of sequence, none twice? In `turn8` the body comes round in steps
   (front, half, three-quarter, side), with both front legs to be seen; front to side in one step is a missing pose. Follow the tail through all 8 frames: a tail that lies on the side the
   pet turns away from stays there, in view, in every frame. One frame in which it lies at the front paws, on the other side, or is gone is a no: `sequence`, and say it in `--feedback`. (Only a tail that lies on the side the pet
   turns to passes behind the body.)
   Steps that are too large cannot be filled: a muzzle that turns from the left to the right, or a paw that is in front of the leg in one frame and
   far outside in the next, becomes a double nose or a leg without a paw between the drawings. Between two frames a nose or a paw moves by
   one or two of its own lengths and stays in view.  `sequence`
   `idle8` has a slow blink: half shut in frame 2, both eyes completely shut in frame 3, half shut in frame 4.  `no-blink`
7. Side view: is the near leg in front of the far leg in every frame, never swapped?  `leg-swap`  In a walk grid a swap is cured without an image when it is the same in the whole drawing: `"near"` in the paw marks (`walk.md`, part 2).
8. Does the part of the body that should rest stay the same size and in the same place?  `size`
9. The build of the base: not fatter, head not larger?  `too-fat`
10. On the **dark** column of `check_grid.py --edges`: no pale line along the outline, no glow, no haze between the legs? In every frame, over the head and between the ears first; a lowered head is where it happens.  `halo`, `background`
    Then on the **light** column: no dark or coloured line, no dirty haze?  Two answers, one for each.
11. No object, shadow, ground, text or border?  `background`

One exception: the other paw is raised than the prompt asked for. Accept it, unless the markings differ by side.
`roll8` goes on from frame 7 of `lie8` (frame 8 there is not used): draw `lie8` first and compare the two poses.
Its frame 8 is not used (the head often turns over in one step there): a fault in frame 8 alone needs no redraw.
When `check_grid.py` prints a "warn", look at exactly that and write down why it is right, or draw again. Expected: the size
in an action that stands up, lies down or lowers its head.

## Part C: finished frames
Do this twice: **every frame enlarged** (`work/walk/every-frame.jpg`, the sheets of `review.py`), then **the whole action at
normal speed**, at least three rounds, on light and on dark. Never pass an action from a selection of its frames, and never from
the video alone: at 25 frames a second a torn leg is a flicker you cannot name.

1. Part B, 1 to 5, holds in every frame, also in those the program added between the drawings.
2. Nothing is see-through, doubled, torn off, or left behind in the air or on the ground.
   Count the paws of every standing or jumping pet, frame by frame: four, each with toes. A leg that fades out above the ground for one frame has lost its paw.
   It happens in the frames the program added, most often just before a crouch or a leap, and **no script finds it**.
3. Hold one frame next to the base picture: tail, ears, belly and all four legs have the shade they have there. A part that is wrong in every frame never flickers.
   Then, from each frame to the next, no leg, paw or tail gets wider, narrower, lighter or darker; no tuft of fur or marking comes or goes.
4. When one action ends and the next begins, the pet keeps its size and its place. Between sitting and side view it stands up
   and sits down; it never just changes the view, not even for one frame inside the turn.
   In the walk go through `work/walk/legs-*.jpg` four times, once for each leg: from the paw up into the body it is one leg, with its joints, in every frame. A stick, a stub with a round top or a lump behind the near leg is a broken leg, also
   in one frame, and **no script finds it**.
5. Sitting and standing pet side by side: the same animal, heads of the same size. If not, look at `turn8` first: it sets the
   standing size. For one other action, set `units` in pet.json.
   Where a turn goes over into a stretch or a jump, compare the two standing drawings: legs as long, back as high. If not, draw the second one again with the last grid attached.
6. The movement is even: no jerk, no stop in the middle, no part that is frozen while the rest moves.
   In quiet sitting the pet blinks: both eyes go shut and open again. `check_pack.py` measures it; look that both lids look natural.
7. Walk: half a stride later the *other* legs are in front, and it is not the same picture again.
8. Walk: every paw on the ground stays on one line and moves back evenly; every lifted paw swings forward in one go. Follow
   each of the four paws on its own through all frames, near front, far front, near hind, far hind.
9. Walk: no paw and no shank turns one way and back.
10. Walk: withers, croup and head move with the steps.

A "no" in part C: find the grid the frame comes from (`work/walk/report.json`, `out/<id>/build-report.json`), look at that
drawing, and draw it again or, in the walk, let another drawing take its place (`walk.md`).
