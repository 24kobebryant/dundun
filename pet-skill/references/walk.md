# The walk (realistic style)

`scripts/walk_step.py work` drives all of this: run it, do what it prints, run it again. A walk is one full stride of 24 frames,
and all four legs are drawn. There is no short cut for a pet whose legs all look alike: using the drawings of one leg for the other gives
half a stride played twice, with near and far legs trading places in the middle. People see it at once, and `check_walk.py`
refuses it.

## 1. Eight grids
| grids | show |
|---|---|
| A, B, C, D | the four quarters of the stride, 8 slow-motion frames each |
| E, F | the near hind leg, the far hind leg, passing the standing one |
| G, H | the near front leg, the far front leg, passing the standing one |

A to D rarely hold the moment when a lifted leg passes the standing one: image models skip it. Without it a paw stops in the air and then
shoots forward, so E to H are part of the set. Attach, in this order: the side base, the front base, the 4x2 layout guide. Part B
of the checklist for each, without question 6 (order and even steps): **all eight are drawn first, then the program says what is missing**. Look hard at legs of even thickness, a far leg as bright as the near one, and haze between the legs.

## 2. Paw marks: the one step that needs your eyes
The program cuts the grids and proposes paw marks. Open every `work/walk/review/sheet_N.jpg`: the lower body of each frame, 3 times
enlarged, with a ruler, each proposed paw a cross with its coordinates. Start from `work/walk/paws.draft.json` and save
`work/walk/paws.json` with the four paws of every frame:
`{"A0": {"fore": [[x, y, "p"], [x, y, "a"]], "hind": [[x, y, "p"], [x, y, "p"]], "ground": 283}, ...}`

The draft holds every proposed mark, put into front and hind by its place alone. As a rule nine of ten paws are in it, and one mark in four is no paw. So go frame by frame:
- **Take out what is no paw**: hock, elbow, wrist, tail tip, tail fringe, dewclaw. A pair has two marks or none, never one or three.
- **Front or hind**: follow each leg up to the body. The draft is wrong where a front and a hind paw stand close together.
- **Add the paw that is missing**, mostly one behind another leg. Can you see any strip of that leg, mark it: its toes are where the leg would reach the ground, or a little above. The drawing in which one leg passes behind the
  other matters most: without it the paw stops and then jumps. Only when nothing at all of the second leg can be seen, leave the pair empty (`[]`); the frame is then not used for that pair (the program asks once more, `pairs_without_marks`).
- **`"p"` or `"a"`**: does the paw carry weight?

  | the paw | mark |
  |---|---|
  | whole sole on the line | `"p"` |
  | whole sole flat, but drawn a few pixels above the line: a far paw | `"p"` |
  | toes still on the line, the back of the paw has come up (about to leave) | `"a"` |
  | toes down, tilted, not quite on the line (a front paw about to land) | `"a"` |
  | anywhere in the air | `"a"` |

  A hind leg always has its hock up; what counts is the paw itself. A paw marked `"p"` too long slides over the ground in the finished walk.
- The point is the lowest point of the toes, in the pixels the ruler shows. A distance of 30 on the sheet is 10 here.
- A drawing that is itself broken (a leg that ends without a paw, a fifth leg, a leg half dissolved): leave that pair empty, and it is not used.
- The order inside a pair does not matter.

**Which leg is near** is taken from the prompt of the grid, and image models often swap it, all through a grid or from one drawing on. On a striped cat the walk then has a front leg without stripes for six frames. How to tell: go up
from the paw. The near leg lies **on top of** the body: the markings of the flank run on into its shoulder or thigh. The far leg comes out **from behind**: the lower edge of the belly runs across its top. Go by that, not by which leg is
darker. When it is the other way round than the prompt says, write `"near": {"fore": "front"}` into the marks of that drawing: the near leg is the one further to the head (`"back"`: the other one; `"hind"` for the hind pair; `"air"`
and `"ground"` need exactly one paw of the pair on the ground). You may leave this out at first: the program shows pictures of the drawings it doubts (`which_leg_is_near`). It finds most of them, not all. When it has named drawings of
two grids or more, look through all grids once, not only the ones it named.

Marks that cannot be used come back as a list (`marks_to_correct`: which drawing, which pair, what to write); correct all of them at once. Correct the marks that are drawn; do not write down coordinates from nothing.

## 3. Building and judging
`walk.py` measures the pet itself (leg roots, seam between front and hind half, head, tail, length of the stride) and builds 24
frames. `check_walk.py` judges them; what it measures is in its own help text, the limits and where they come from in `examples.md`.
- Too few drawings fit closely: it lets them be bent further, and it tries steps of 0.85 and 0.7 of the measured length (one paw drawn too far out makes the measured step too long, and then no other drawing fits), and keeps the walk the check likes best. Only when a fault stays and more than 0.2 of the stride has no usable drawing does it ask for one more grid of that stretch.
- One drawing does not fit in its place: `walk_tune.py` tries others there, one to two minutes per try, up to 24 tries or 25 minutes, no image needed. It does so in slices: after 8 minutes or so, before the usual limit
  of 10 for one command, `walk_step.py` ends with `"again": true` and exit code 2. Nothing is wrong and nothing has to be done: run the same command again until it says something else. Every try is kept in `tries.json`, so a run that was killed loses one try at most.
- **The best walk is kept** in `work/walk/best/`: drawings, marks, choices, frames. Every new result is held against it. Worse: everything goes back to the best one and the new grid goes into the archive
  (`back_to_the_best` in the output says so). So a redraw can never cost you a walk you already had.
- For a stretch without drawings it also writes `guide_<letter>.png`: the drawings just before and just after it, side by side. Attach it as image 4. Without it the image model likes to draw the other half
  of the stride, with the near leg in front (1 of 2 did; with it 2 of 2 were right).
- A fault stays: it asks for one more grid of the leg that is most at fault, never twice for a leg where one more did not help. Extra grids and redrawn ones share an allowance of 4 images (a grid drawn again only with `--fix background`, `halo` or `clipped` is not counted: it brings no new pose), and after 90 minutes of
  work no more are asked for (120 when near and far legs had been mixed up in the walks built before).
- **Clearly over a limit** is a fault. **A little over**, for one leg in three frames at most, is `must_look`: the walk passes, nothing is drawn again, and the reviewer has to answer for exactly these frames whether an owner sees it.
  More than four legs, a torn leg, a leg smeared into streaks (`stretched`: a drawing was bent too far), a paw that is not there (`no_paw`), half a stride repeated, sliding paws are never "a little".
- `left_behind` (something near the ground that never moves) does not count the tail that hangs behind the pet, however low it hangs.
- White paws on a striped coat are kept apart from the coat: the legs of all grids are brought to one tint and shade, the paws to one white for the near legs and one for the far legs. A paw that is still yellow, blue or
  grey in single frames is caught as `paw_shade`, as a rule because one grid was drawn with that paw in the shade: another drawing for that frame, or that grid again.
- `stretched` looks for streaks as fine as hair. The bars on a tabby's leg and the edge between a white belly and a dark leg do not count.
- **Before a walk is left out** it answers once with `last_look`: pictures of every drawing used in the frames with a fault, a ring around the paw that counts as the near leg. Take the time for each: one cat's walk was given up with
  two pairs of swapped legs in it, found by eye in a minute afterwards, and no image would have been needed. Look also at `legs-walk-*.jpg`: a leg with the stripes of the other one in a frame or two is a swapped pair, a paw with
  its heel up that is marked `"p"` slides. Correct `paws.json`, or change nothing, and run it again.
- Then it says `"passed": false` and why. That walk is not packed: build with `--no-walk`. `build.py` refuses that as long as `walk_step.py` still wants something.
- A grid that fails its own check after its redraws: `walk_step.py work --without F`. No images left: `walk_step.py work --no-more`.

## 4. Looking: passing the check is not enough
The program passed a walk of ours in which one hind leg was only a scrap with a paw for one frame. A person saw it on the first look; the check
that finds it was added afterwards. There will be others. So part C of the checklist, for every frame on `work/walk/every-frame.jpg`, and for each leg in every frame
on `work/walk/legs-*.jpg`: a leg that is drawn as a stick or a lump for a frame or two is the fault the program misses most easily (examples.md, "A leg that is not joined to the body").

Hair that hangs below the belly is one layer taken from one drawing and laid behind every frame, so it keeps its shape. Compare it with the base picture: a belly that ends in a clean line on a long-haired pet is a fault.

The program evens out what differs between the grids: how light the far legs are, and on striped or spotted coats also their tint (one grid draws them reddish, the next grey) and how bold the markings on the legs
are (one grid draws them as thick black bars, the next as thin brown lines: every drawing gets the contrast and the lightness of its dark, middle and light hairs that most drawings have). Where near and far leg are really of two colours it leaves
the tint alone. It changes how strong a marking is, never where it is: a ring that one grid draws and the others do not is still there, fainter. A leg that still blinks between light and dark while it stands, or whose bars come
and go, is a fault: let another drawing take its place.

You see something the program does not name, also when it said `"passed": true`: that is no answer yet. Do one of these and run `walk_step.py` again; what you chose by eye is kept as long as the program finds no fault in it.
After a change by hand it may print `"again": true` two or three times before it is through (about ten minutes in all): it holds your choice against what it finds without it. No image can be made any more: add `--no-more`.
- one drawing is bad: do not draw the grid again, let another drawing take its place. Its name is in `work/walk/report.json`: `"hind": {"frames": [...]}` has one entry for each of the 24 frames, `"A3"` or `"A3+A4"` (a picture between
  the two); `"fore": {"frames": [...]}` runs a quarter stride behind: entry `j` is shown in frame `(j + 6) % 24`. Add the name to `not_fore` or `not_hind` in `work/walk/choices.json`;
- what the program puts there instead is no better: choose yourself. Look through the grids for a complete leg at the same moment of the step, a few neighbouring poses of **one** grid rather than one from here and one from there, and
  name them for the frames in `set_hind` (or `set_fore`): `{"4": "F0", "5": "F1", "6": "F2"}` puts pose 0 of grid F into frame 4. Pose numbers count from 0. Run again and look at `legs-walk-*.jpg` again;
- a leg has no good drawing for that moment: `walk_step.py work --more "far hind"` asks for one more grid of it;
- a grid is bad as a whole: `redraw.py work walkF --why ... --fix ...`.

Chibi style has no walk yet; the pack says so.
