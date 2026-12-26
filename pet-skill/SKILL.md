---
name: photo-to-pet
description: Turn a few photos of a real cat or dog into a full set of desktop-pet animations (idle, waiting, working, waving, walking and more) for the DunDun desktop-pet app. Use when the user wants to make a desktop pet from their own pet's photos.
license: MIT
---

# Photo to desktop pet

Status: DRAFT, not released. What has been tried and what has not: `references/known-limits.md`.

You (the agent) run this flow. Scripts do what must be exact: cutting, aligning, checking, packing. You talk to the
user, call the image model, and look at pictures. **If the current folder contains `request.json`, the DunDun app
started you: read `references/job-folder.md` first; it replaces everything here that talks to the user.**

## What a finished pet must reach
A pet that misses one of these is not finished. "Almost", "only one frame" and "the build will clean it" are no answers.

1. It is this animal: the user said yes to the two base images, and every frame matches them.
2. Every frame has four legs, one tail, two ears, two eyes; nothing doubled, torn, see-through or cut off.
3. Edges are clean on a light and on a dark background, **from the base image on**.
4. The walk is a full stride: near and far legs have drawings of their own, paws on the ground do not slide, the body
   moves with the steps, and no leg changes width or shade from frame to frame.
5. The program says so: `check_pack.py --final` prints `"deliver": true` and exits with 0.
6. Eyes say so: every frame was looked at enlarged, and every action at normal speed, by an agent that did not make
   it. Where that is impossible, the report says that nobody independent has looked.
7. What is missing is named, with the reason, in the pack and to the user.

A command that exits with another code than 0 has told you to stop: do what it says. Never go on with a failed
image, never change a limit in a script, never edit a frame by hand, never answer a checklist from a thumbnail.

## What you need
- Python 3 with Pillow, numpy, scipy. `sh scripts/setup.sh` installs them, a copy of ffmpeg for the previews, and the
  frame-interpolation tool (realistic style only; about 430 MB to download: tell the user before you start it). To
  keep their Python untouched use a virtual environment or `--env <folder>`.
- A way to make images. Use the first that works, and tell the user which one you are using:
  1. an image tool built into this agent (for example Codex's `image_gen`);
  2. `scripts/gen_image.py`: the Codex command on this machine with the user's own login (the way for Claude Code), or
     an image service set up in `pet-config.json`. `gen_image.py --which` says what it found. Give each call 10 minutes;
  3. by hand: `gen_image.py` writes the prompt and the numbered reference images to a folder; the user makes the image in
     any chat app, and `gen_image.py --take <file> --out <name>` brings it in.
- The image model must accept at least 3 reference images and keep the pet's identity. If it cannot draw 8 separate
  poses in one image, use `--poses 4` for every grid and say so in the report.

## Flow
1. **Ask once**: the pet's name, the style (`realistic` or `chibi`) and 3 to 5 photos: front sitting, whole body, at
   eye level (best for likeness); side, standing or walking; the tail; the face. No whole-body front photo: go on, say
   that the likeness may be weaker, set `"front_photo": false`. No photo with the whole body: stop. If the markings
   differ left and right, see from the photos which side is which: a pet whose head points to the left in the picture shows its left flank. Photos of one flank only: draw that side, and tell the user at
   the end that the other one is its mirror image. Crop every photo to this one pet; never send people or other
   animals to the image model. Write `work/pet.json` (fields: `references/pet-json.md`); the prompts are made from it. Set `side_facing` now: the way the pet
   faces in the side view, `left` unless the photos show only its other flank. The front base then puts the tail on the opposite side, where it can stay while the pet turns.
2. **Two base images.** `python3 scripts/make_prompt.py work/pet.json base-front --out work/prompts/base-front.txt`
   writes the prompt and prints which images to attach, in which order, where to save the result and how to check it; it
   does the same for every image below. Then `base-side`. For each: run the check it printed, open the edges sheet,
   answer **part A** of `references/checklist.md`. A haze, a glow or a pale rim that shows at the real size is drawn again **now**: every
   later image copies it. At most two redraws each, then go on with the best one (`redraw.py --use`): the next step is the user's eye, not another redraw.
3. **Ask the user "does this look like your pet?"**, bases next to photos:
   `python3 scripts/show.py work/bases.jpg work/base-front.png work/base-side.png <photos>`. No: draw again (below) with
   the user's words: `--owner --feedback "..."`. Do not go on without a yes; after three rounds without one, stop and say so.
4. **Complete `work/pet.json`** from the approved bases: `side_facing`, `sit_pose`, `side_identity`, `paws` (their colour, when it is not that of the legs), and `sit_tail`: on which side of the
   picture the tail lies. The prompt of the turn is wrong for this pet when `sit_tail` is wrong.
5. **The three key grids first**: `idle8`, `wait8`, `turn8`. Without the first two there is no pet; without the turn the walk, stretch, roll, "failed" and
   "done" are lost with it. Draw them, then see them move **before anything else is drawn**:
   `python3 scripts/build.py work out-key --only idle,waiting,turn`, `python3 scripts/check_pack.py out-key/<pet-id>`, and the sheets of `review.py sheets out-key/<pet-id> review-key` with your own eyes,
   at the real size too. Mend now what you would not hand over, while there are images for it. Still not right after the redraws: the way out that costs no image, see "When a grid stays bad".
   **Then the other action grids**, in the order of `order` in `references/actions-<species>.json`; `make_prompt.py` refuses the ones the style does not use. Each grid is one image with 8 poses. Leave 40 seconds between generations. As soon as a
   grid arrives: run the printed `check_grid.py` command, open the image at full size, answer **part B** of the checklist. One FAIL
   means the grid is drawn again.
6. **Walk, last** (realistic only; 8 grids, and at most 4 more, extra and redrawn ones together): run `python3 scripts/walk_step.py work`, do what it prints, run it again,
   until it prints `"done"`. In between you draw the grids it asks for, all of them, before you judge the stride (part B each, without question 6; a half step that is missing is what the later grids are for), and check the paw marks:
   `references/walk.md`. It builds the walk, judges it, tries other drawings where one does not fit (this
   takes up to 40 minutes, in slices that end before 10: `"again": true` means nothing but run it again at once) and asks for exactly the leg that is still wrong. It keeps the best walk so far and goes back to it when a new grid makes
   it worse; after 4 more images or 90 to 120 minutes it stops asking. Do not redraw a walk grid on your own because a number is a little over its limit. `"passed": true`:
   answer **part C** for every frame on its sheet; frames under `must_look` are for the reviewer to decide. `"last_look"`: go through its pictures one by one before the walk is given up, swapped legs cost no image. `"passed": false`: the walk is not packed and the user is told.
   Markings that differ by side (`"mirror": false`): repeat with `--facing <other side>`; otherwise the app mirrors the walk.
7. **Build**: `python3 scripts/build.py work out` (no generation; 5 to 40 minutes, a second run is quicker). It judges the walk once
   more and leaves out one that fails. Then `python3 scripts/check_pack.py out/<pet-id>` must exit with 0. A fault names the
   action, the frames and what a person would see: draw that grid again, build again. If the fault stays after
   the allowed redraws: `build.py work out --leave-out roll="what is wrong"`. A missing action is better than a bad one, but it is the last resort: the program refuses it while
   the fault is one it mends itself at the next build, or the grid may still be drawn again (`--no-images` when no image can be made any more).
   Only the frames *between* two good drawings are bad (a double nose, a fading paw): once the review has found them (step 8), the next build leaves them out by itself and
   writes them into `work/pet.json` (`"cuts": {"review8": ["3-4@0.5"]}`: only that one frame between drawing 3 and drawing 4). You see such frames before the review: write
   `"cuts": {"review8": ["3-4"]}` there yourself, nothing is put between the two drawings then, and build again. A few of these in a quick movement are not noticed; in a slow
   one, redraw the grid with smaller steps.
8. **Review**: `python3 scripts/review.py sheets out/<pet-id> review`, then `references/review.md`: a new agent that has not
   seen this conversation looks at every frame and fills in the form; `review.py record` keeps the result. Faults an owner sees at
   the normal size and speed stop the action they are in. `record` prints for each one between which drawings it lies and how to mend it. Often that is only "build again":
   frames the program made between two drawings, with a second nose or a paw too many, are left out by the next build without your doing anything. Do what it says, build, check, make
   new sheets in a folder of their own (`review/2`) and have them reviewed by another new agent: only the actions that came out differently are on the new sheets, the others keep their result.
   What cannot be mended is left out (`--leave-out`, in the same build, and named again in every later build; a build that only left actions out needs no new look: record the last form again);
   the rest of the pet is handed over. Tiny ones stop nothing; the user is told.
   Exit code 3: the reviewer was unsure about something, a second new agent decides it. Allow 10 to 20 minutes for the whole last look.
9. **Hand over** only after `python3 scripts/check_pack.py out/<pet-id> --final` exits with 0. Give the user the light and
   the dark video, and a short report: images used, every redraw and why, every missing action and why (`missing` in
   `out/<pet-id>/pet.json`), who reviewed, the tiny faults it left (`review` in the output of `check_pack.py`), what the known limits are. Copy `out/<pet-id>/` into the app's `pets/`
   folder and choose "reload". Ask which actions look odd; redo only those.

**Drawing an image again** always goes through
`python3 scripts/redraw.py work <image> --why "..." [--fix <correction>] [--feedback "<what was wrong, what it should be>"]`: it keeps the
old image, writes the corrected prompt and counts. `--why` is only for the log; what the image model has to know goes into `--feedback`. Attach the images it prints, in that order. At most
two redraws per grid, and per base before the user is asked and after each answer. `--use <file from the archive>` takes an earlier picture back when the new one is worse. The same fault twice in a row: the prompt is at fault, not chance; read it, and say in `--feedback` where the thing has to be in each frame.
A new base also retires the images drawn from the old one, so settle the bases first.
An image that got lost, for example when the work was interrupted, is drawn again. Look for it in the work folder only, never in the user's other folders.

**When a grid stays bad** after its redraws, take the smallest step back that is without a fault (all in `work/pet.json`, `references/pet-json.md`):
1. only the frames between two drawings are bad: `cuts` (after a review the build writes them itself);
2. one or two drawings in the middle are bad: `"skip": {"turn8": [3]}`, the program passes over them. Leave out as few as you can: with two in a row out, the pet comes round in one step. In the turn a
   drawing with the tail on the wrong side has to go; one in which the body only hides the tail may stay;
3. only the ear or the tail of `idle8` is bad: `"idle_parts": ["blink"]`, the pet still blinks with drawn eyes. Eyelids painted by the program are for the chibi style only;
4. nothing of this helps: leave the action out.

## Images it takes
| | realistic | chibi |
|---|---|---|
| bases | 2 | 2 |
| action grids | 12 | 12 |
| walk | 8 | none yet |
| usual total, with redraws | about 30 | about 17 |
| **stop at** | **40** | **22** |

Count every generation, failed ones too, and tell the user the count. The last 3 images are kept for what the review finds in the key actions. So start the walk
only with 15 or more left (8, 4 more, 3 kept); with 11 to 14 left start it with `--max-extra` smaller by what is missing; with fewer leave it out and say so. The user may set a lower limit; tell them before the first image what it will cost them:
under 34, probably the walk. Time for a realistic pet: several hours, best over night (one real run took six); most of it is the building of the walk.

## Rules
- Never make the pet fatter, rounder or bigger-headed than the base. In chibi style the base is the reference for
  proportions; the photos are only for markings and colours.
- Every sitting action starts and ends in the rest pose, plays once and returns to quiet sitting.
- Every pet blinks while it sits: `idle8` has the eyes completely shut in frame 3. `check_pack.py` refuses a pet that only stares.
- The user's photos and the generated images stay on the user's machine. They go to the image service the user chose
  and nowhere else.
- Examples of good and refused results, with the measured numbers: `references/examples.md`. Look at them before you judge your
  first grid and your first walk.
