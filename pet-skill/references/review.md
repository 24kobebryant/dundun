# The last look, by eyes that did not make it

Whoever draws and builds a pet stops seeing its faults. So a **new agent** does this review: one that has not seen the conversation, the log,
the prompts or anybody's opinion. It finds everything, and it says of every fault whether an owner would see it.

## What stops a pack
| | what it is | what happens |
|---|---|---|
| **plain** | an owner who is **not** looking for faults sees it: at the size the pet has on the desktop, at normal speed | that action is not handed over: mend it, or leave it out |
| **always plain** | however small and short: a leg too many, missing, broken or not joined to the body; a doubled face; the whole pet changing colour | the same |
| **tiny** | only to be found in an enlarged picture or by going through single frames | stops nothing; the owner is told |
| **unsure** | the reviewer cannot place it | a second new agent decides, from real-size pictures only |

## For the agent that made the pet
1. `python3 scripts/review.py sheets out/<id> review` writes the sheets, a light and a dark video at normal speed, and `review/form.json`.
2. Start a new agent (a sub-agent, or a fresh session of the same program; in a job folder under Claude Code the sub-agent type `reviewer`) with exactly this request, paths filled in:
   > Review a finished desktop pet. Read `<skill>/references/review.md`, "For the reviewer", and do what it says. Your
   > material: the folder `<review>`, the approved pictures `<work>/base-front.png` and `<work>/base-side.png`, and `<skill>/references/examples.md`.
   > Fill in `<review>/form.json`. Do not read anything else in this project.

   Add nothing: not what you are proud of, not what you worry about, not "it already passed", not what another form is for. Copy the text; do not put it into your own words.
3. `python3 scripts/review.py record out/<id> review/form.json`. Exit code 0: passed. 1: plain faults. 2: the form is not complete, give it back. 3: something is marked
   "unsure": start **another** new agent, not the first one, with exactly this request:
   > Take a second look at a finished desktop pet. Read `<skill>/references/review.md`, "For the second look", and do what it says. Your material: the
   > folder `<review>/second`, nothing else in this project. Fill in `form.json` there, and only then open `items.json` and answer it.

   Then `python3 scripts/review.py record out/<id> review/second/form.json`. What the second agent answers is final.
4. Plain faults stop the **action** they are in, not the pet. `record` names these actions, the drawings the bad frames lie between and what to do. Mend them first:
   - a fault in frames the program made between two drawings (a second nose, a paw too many, a part that fades): **build again, nothing else**. The build reads what the review found, leaves these frames out from now on and
     writes them into `work/pet.json` (`cuts`) itself;
   - a step that is too big, a posture that changes in one frame: fewer frames do not mend that. Draw the grid again (`--fix sequence`) and say in `--feedback` which pose is missing;
   - a bad drawing that can be done without: `skip` in `work/pet.json`, no image; else draw the grid again;
   - the walk: `references/walk.md`, "You see something the program does not name".

   An action that cannot be mended (it needs a drawing and the allowed redraws are used up, or no image can be made at all: `--no-images`) is left out with `--leave-out <action>="..."`; the program refuses that while
   something is left to try. **One build does both**: it mends what building again mends and leaves out what is named, so name them in the build you make anyway. `--leave-out` is not remembered: every later build has to name
   the same actions again, or they come back, fault and all.

   Then `check_pack.py` (exit 0), new sheets in a folder of their **own** (`review.py sheets out/<id> review/2`, then `review/3`: the next reviewer gets that folder alone and so does not find the notes of the first) and **another** new agent. Only the actions that came out
   differently are on the new sheets and on the new form; an action that the build made exactly as it was keeps what the last review said about it, and `record` puts both together. A build that only left actions out
   changed none of the others: `sheets` then says that there is nothing to look at, and you record the **same** form again (the last one: `review/2/form.json`, or `.../second/form.json` after a second look); the pet is
   handed over without the bad ones.
   Only sitting (`idle`) and waiting (`waiting`) cannot be left out: a fault there has to be mended, else there is no pet. A walk that is left out leaves a pet that stays where it is; `turn` takes the walk, stretch, roll, failed and jump with it. Do not
   argue with the reviewer in the form, do not change a mark, and do not ask the user to overrule it. The result
   holds for exactly these pictures: an action that came out differently needs a new review.
5. Tiny faults: `record` prints them. Tell the user, in their language and in a few plain sentences: which action, what may be seen. Do not hide them and do not spend images on them
   unless the user asks.
   A fault that the review before called tiny stays tiny when a later review calls the same place plain, as long as those frames are the very same pictures (not one pixel changed) and it is the same part of the pet in the same action: otherwise a pet would pass or fail by who happens to look. `record` prints these first ("called plain now, but tiny by the review before") and keeps them in `quality.json` (`review.raised`): name them first when you tell the user. A fault nobody had listed, or one on frames that were made again, is judged as always.
6. You cannot start another agent here: do both looks yourself, the second one at least from the real-size pictures only, write `"reviewer": "self"`, and tell the user in the
   report: "nobody independent has looked at this pet".

## For the reviewer
Pictures you cut out for yourself go into a new folder `scratch` inside the review folder, nowhere else.
You did not make this pet and owe it nothing. Your job is to find what its owner would find in the first week. A review that finds nothing
is a claim that you looked at every frame.

1. Look at the two base pictures and the examples first.
2. For every action in `form.json`: open **every** enlarged sheet, look at **every** frame on it at full size, and only then answer.
   - `seen`: one sentence on what the pet does, in your words. It shows that you looked.
   - each question: `"answer": "clean"`, or `"answer": "faults"` and the faults in the list `faults`, **one entry for each separate fault**, written as
     `how_to_write_a_fault` shows: `frames` (numbers and ranges: `[3, "9-15"]`, or `["all"]`), `what` (which part, what is wrong), `always`, `mark`, `why`.
   - Write each fault once, under the question that fits best. The same fault in other actions (the turn is part of several): add `"also_in": ["stretch", "jumping"]`.
   - `on_the_sheets` says whether you have every frame or, for a quiet action, only those where something changes. Stretch, roll, jump and the fall begin with the turn to the side and end with the turn back: these
     frames are the pictures of `turn-to-side`, they are on its sheets and are not shown a second time. What is wrong in them is written once, under `turn-to-side`, with `also_in`. How the turn joins the rest of the action
     you see on the `real_size` and `in_time` sheets of the action, which have every frame.
   - `not_again`, if it is there, names actions that are not on this form: they were built exactly as they were at the last review, and what was found then stands. Do not look at them.
   - The two questions about the edge are answered from the sheets `edge_dark` and `edge_light` of the action, one after the other. The other sheets are grey blue, and a pale rim does not show on them: two reviewers passed
     a pet with a white line on its head for that reason.
3. In the walk follow each paw on its own through all 24 frames: near front, far front, near hind, far hind. Compare frame `i` with `i+1`, the last with the first, and
   frame `i` with `i+12`. In every action, not only the walk, count four paws with toes in every frame: a leg that ends in nothing for one frame is a fault the program cannot see. A paw may pass behind another leg; it is a fault when it goes in or comes out at a place it cannot have reached.
   `leg_by_leg` asks for one answer for **each leg in each frame**; give it from the sheets `legs`, one leg at a time through all frames, not one frame at a time, and read under `ask` what `wrong` means. The program
   cannot tell a leg that is badly drawn for a frame or two from a good one, and the maker of one walk passed over a hind leg that was a stick in one frame and a lump in the next: this question is there because of that.
   Then hold a frame next to `base-side.png`: a part with the wrong colour in all 24 frames is easy to miss.
4. Watch both videos at normal speed. If you cannot play a video, go through the `in_time` sheets of every action: the same pose for as many pictures as it is
   held, evenly spaced in time. Look for a picture that jumps out of the row, a stop, a part that never moves. Write in `by` that you saw frames and not motion.
5. **Now the mark of every fault.** Close the enlarged sheets. Open the `real_size` sheets of the action, light and dark: each picture is as large as on the desktop, with the time it stays there. Do not enlarge them. Ask: would somebody
   see this who works at the computer and does not know that there is something to look for?
   - First: is it of a kind in `always_plain`? Then write that kind in `always` and mark it `plain`; if you doubt that it is really there, `unsure`. Read what does **not** belong to the kind.
   - `plain`: you see it at the real size without help, in the picture itself. Anything wrong with a whole walk is plain too, although no single frame shows it: half a stride played twice, legs that change places, a stiff body,
     sliding or limping legs.
   - A **quick step** between two pictures that are both right (a paw is up at once, the head turns at once, the landing is short) is how animals move, and stills make it look worse than it is. When it goes on in the direction the
     movement has anyway, mark it `unsure`, never `plain`. When it goes back on itself, or the pet is at once somewhere else, in another posture (sitting, then standing; from the front, then from the side; on its side, then on its back) or another
     size, it is `plain`. Judge with your eyes; pixels that you measured are no reason.
   - A difference that shows only when you **hold two pictures next to each other** (a small spot sits a little elsewhere after getting up, the body is a little longer in the walk than after the turn) is `tiny`: nobody compares them on a
     desktop. The whole pet, its head or a leg changing colour or size before one's eyes is not of this kind.
   - `tiny`: at the real size you cannot make it out, or it is there for one or two frames (up to about 80 ms) in the middle of a movement and changes neither the outline of the pet nor its face.
   - `unsure`: neither of the two is clearly true. Do not choose the stricter or the milder one to be safe; somebody else decides these.
6. `must_look`, if it is there, names frames of the walk that are a little over a limit of the program. **Your answer decides whether the walk is handed over.** Find the frames on the `real_size` sheets, light and dark, look at them with
   their neighbours and at that leg in the video, and write `answer`: `plain`, `tiny`, `unsure` (as above) or `not there`, and `why`. Do not list the same thing a second time under a question.
   `look_closely_at` names what the program noticed but does not judge. Answer each of them in `what` or `seen` of the action it belongs to.
7. `reviewer`: `"independent"`. `by`: which agent and model you are.

Do not weigh the work a fault would cost, and do not repair anything. When you are not sure what you see, enlarge the frame and its two neighbours.

## For the second look
Somebody found faults on this pet and could not say whether an owner would notice them. You decide. You have not seen the pet before.

1. Open `form.json`, not `items.json`. For every action under `noticed`, look at its `sheets`: the pictures are as large as on the desktop, in order, with the time each one stays. **Do not enlarge them.** Write
   into `faults` what strikes you, with the frames; nothing is a good answer too. Fill in `by` and `reviewer` (`"independent"`), and save.
2. Only then open `items.json`. For each item answer `plain`, `tiny` or `not there`, and `why` in one sentence:
   - `always` is `legs` or `face`: here alone you may enlarge; `enlarged` shows the frames with their neighbours. Is it really such a fault (a leg or paw torn, cut short, missing, not joined to the body or too many; a face
     mixed out of two)? Yes: `plain`, however short it is. A part that is only hidden behind another, in the shade or soft: go on with the next lines.
   - It is a step between two pictures that are both right: `plain` if it goes back on itself, or if the pet is at once somewhere else, in another posture (sitting, then standing; from the front, then from the side; on its side, then
     on its back) or another size. A quick step on in the direction of the movement, a landing too, is `tiny`, also when you had noticed it.
   - It shows only when two pictures are held next to each other (a small spot sits a little elsewhere, the body is a little longer in another action): `tiny`, also when you had noticed it. Not of this kind: the whole pet, its head or a leg
     changing colour or size before one's eyes.
   - Anything else that you had noticed yourself in step 1: `plain`.
   - Anything else that you had not: look at the place again, still at the real size. `plain` only if it is there for more than about 80 ms **and** you see it at once now that you know where. Otherwise `tiny`.
   - You cannot find it at all: `not there`.
   - `always` is `colour`: is it the whole pet, and do you see it between two pictures side by side? Yes: `plain`.
3. Do not change `noticed` after opening `items.json`.
