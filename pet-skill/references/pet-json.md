# work/pet.json

A full example; leave out what does not apply.
```json
{"name": "Mochi", "id": "mochi", "species": "cat", "style": "realistic", "photos": 3,
 "identity": "an adult short-haired orange tabby of normal slim build; darker stripes on body, legs and tail; white chin; amber eyes",
 "side_facing": "left", "front_photo": false, "mirror": false, "dark_coat": true,
 "tail": "short", "ears": "dropped", "build": "short legs and a long body",
 "sit_pose": "seen from the front, front paws together, the tail curled on the ground at the right side of the picture",
 "side_identity": "vertical stripes down the flank, rings on the legs", "notes": "no collar"}
```

| field | meaning |
|---|---|
| `species` | `cat` or `dog`; picks `actions-<species>.json` |
| `photos` | a number: how many photos you attach to the two base images (no action grid gets photos) (not the list of files that stands in a job's `request.json`) |
| `identity` | one sentence you write from the photos: age, coat, colours, markings and where they are, eyes, build. Do not guess parts no photo shows; say so to the user |
| `side_facing` | which way the head points in the side base. Set it before the front base is drawn (`left`, unless the photos show only the other flank): the tail is then put on the other side. Correct it once the base exists |
| `sit_tail` | on which side of the picture the tail lies on the approved front base: `left`, `right`, or `behind` when it cannot be seen. The turn is drawn after it |
| `front_photo` | `false` when no photo shows the whole body from the front |
| `mirror` | `false` when the two sides of the body are marked differently |
| `dark_coat` | `true` for a black or very dark pet |
| `cuts` | optional: `{"review8": ["3-4"]}`, no added frames between drawing 3 and drawing 4 of that grid, because they come out doubled or see-through; `"7~8"` leaves out only the ones half way; `"3-4@0.5"` only the one at half of the way from 3 to 4, as `build-report.json` names it. After a review `build.py` writes that last form itself for every frame between two drawings in which the review found a plain fault |
| `skip` | optional: `{"turn8": [3, 4]}`, drawings 3 and 4 of that grid are not used, because something in them is wrong. The program passes from drawing 2 to drawing 5 in about a third of a second. It works when the two drawings on either side show the same parts (tail on the same side, both front legs); one or two drawings in a row, not the first or the last. Look at every frame there afterwards |
| `idle_parts` | optional: `["blink"]` or `["blink", "ear"]` when the tail (or the ear too) of `idle8` was drawn badly: these parts are left out, the drawn blink stays |
| `tail`, `ears`, `build` | only what differs from an ordinary long tail, upright ears and average body: `short`/`curled`/`none`, `dropped`, a few words |
| `paws` | the colour of the paws whenever it is not that of the legs: `"all four paws white up to the ankle"`, `"front paws white, hind paws tabby"`. It goes into every action prompt; without it far or lifted paws come out grey in single drawings |
| `sit_pose`, `side_identity` | describe the approved bases, so every grid repeats them |
| `interpolate` | chibi only: `true` adds in-between frames; look at every frame for doubled lines |
| `units` | only to correct a size after the build (checklist, part C): `{"stretch8": 380}` = sitting height in that grid's pixels |
| `eyes`, `blink`, `blink_half` | only for a blink without an `idle8` grid, see below |

## The quiet picture and the blink
The rest picture comes from the same drawings as the actions: the first pose of `idle8`, or of the first sitting grid if there is no
`idle8`. The build writes it to `work/rest.png` and lets every sitting action start from it and return to it. Do not use the
base for this (`"rest": "base"` would force it): a base drawn on its own never has quite the same head as the grids, and the
join shows as a change of shape.
Every pet has to blink here: `idle8` brings the blink in frames 2 to 4, a pet without it needs `blink2` (below). `check_pack.py` refuses a pack in which
the eyes are never shut.

Without `idle8` the rest picture is a single frame and the app adds the breathing. To add a blink: run
`build.py work out --rest-only`, generate `blink2` (`make_prompt.py work/pet.json blink2`, attach only `work/rest.png`), save it as
`work/grids/blink2.png`, and write `"eyes": [[cx, cy, rx, ry], [cx, cy, rx, ry]]` (centre and half size of each eye in the
pixels of rest.png) into pet.json. Only those two patches are pasted onto the rest picture. `"blink_half": true` also uses the
half-closed eyes, after you have looked at them: a flat lid looks angry. `"blink": "painted"` lets the program paint the
lids, in the chibi style only: on real fur they are two flat patches that everybody sees at the normal size, and `build.py` refuses it.

The blink of `idle8` is good and only its tail or ear is not: do **not** go back to the single picture, use `idle_parts`.

## `missing` in the finished pack
The file above is the one you write in the work folder. `build.py` writes another `pet.json` into the pack; the app reads that one. Its list `missing` names every
action the pet does not have, so that the owner is told. An empty list: nothing is missing.

`{"state": "roll", "why": "not_passed", "detail": "the head goes down in one frame: a drawing is missing"}`

| `why` | meaning |
|---|---|
| `not_passed` | drawn, but it did not pass: the walk check refused it, or it was left out with `--leave-out` |
| `not_drawn` | there is no picture for it in the work folder |
| `build_failed` | the pictures are there, the build could not make the action from them |
| `not_supported` | this style cannot do it yet (the walk of a chibi pet) |

`state` is the name the build uses (`walk`, not `running-left`). `detail` is one English sentence for people, not for programs. A program that
meets another `why` shows `detail`. `status.json` of a job folder lists only the names; the reasons are in the pack.
