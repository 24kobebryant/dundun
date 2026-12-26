# Known limits

## Tried
- Realistic: three cats (orange tabby, calico, long-haired black) and two tabbies from public photos; four dogs (a long-haired sighthound as a full set, a boxer, a
  basset and a basenji as bases and walk). Chibi: one cat, a few images.
- Image model: Codex's image tool on one Mac, well over 100 images through `gen_image.py`.
- **Walks that pass today's check: the three cats, two tabbies from public photos, the sighthound and a short-legged terrier.** The older walks of the other pets were built with looser rules and are refused now.

- One full run by an agent alone, with an earlier version: a tabby cat, Claude Code on a Mac. Six hours, all 40 images, and in the end sitting, waiting and four more actions, but no walk and none of
  the actions that need the turn. What went wrong there (redrawing for a hair's breadth, no way back to a better version, a wrong sentence in the prompt of the turn) is mended;
  the mended version was tried with the images of that run: with three more grids the walk passes. A second full run by an agent alone, a terrier, took 76 minutes and 23 images and kept eleven actions, but no walk:
  it judged the first of the eight grids by itself and gave up, against a rule that said two things. And in the turn the tail jumped up. With the prompts as they are now its eight walk grids and its turn were right at the first drawing, and the program found the walk without help.
- A third full run by an agent alone, a tabby with white paws: 3 hours 26 minutes, 34 images, a very good likeness, but six of eleven actions and no walk. The image model had swapped the near and the far leg in more than thirty of the 80 walk
  drawings, the program had asked about too few of them, and three actions were left out although a setting would have mended them. Now it asks about whole grids, and it refuses to leave out what has not been mended. With the same images an
  agent that knew nothing of that run marked the paws and reached a walk that passes the check in 37 minutes, and all eleven actions and the walk are now built from those images and pass the program's checks.
  Two reviewers who had not made it then found six plain faults in that pack: three doubles between two drawings, a roll and a jump that change posture in one frame, and in the walk front legs that have
  bold bars in the drawings of some grids and faint stripes in those of others. What the program does about these since then, tried with the same images: the build leaves out the doubled frames by itself once a review has named
  them (four frames went, no other frame changed); where an in-between comes out smeared it puts one nearer to a drawing in its place (the cat now rises from its crouch in two steps; the roll still turns onto its back in one,
  it needs another drawing or is left out); and it evens the markings of the legs between the walk grids (the bars change less than half as much from frame to frame; rings on the far front leg are still to be seen in three
  frames). Then the whole pack, built anew from the same images, went through the review as a stranger's agents do it (three rounds, new agents each time, no image to be had): the doubles were gone after one more build
  and did not come back, the jump was left out (its poses are too far apart), and the walk was left out too: nobody called its bars a plain fault any more, but each round a new reviewer found another leg plainly wrong in two
  or three frames (a paw put down twice, a leg that changes shade, a leg badly joined at the top), faults the round before had called tiny. Eleven actions were handed over. A whole run from the photos has not been made with this version.

## Expect
- Several hours for a realistic pet.
- The walk needs the most images and the most looking. For the sighthound it took 13 grids and hand-picked drawings to a result that also passed
  a second pair of eyes; the program alone reaches one that passes the check with two or three small blemishes left.
- The eight-grid set as it is now (four quarters plus one grid per leg) has been tried as a whole from the start on one pet, the terrier. The tabby needed 11 grids,
  and for three frames the maker had to name the drawings (`set_hind`): the program had chosen a far hind leg that was a stick, and after that was ruled out, one no better.
- A roll is the hardest action: between lying and rolling the head turns from the side to the front, and two drawings seldom meet there. The check or the
  review then refuses it, and it is left out if the redraws do not help. The sighthound has no roll for this reason.
- Two grids that both show the pet standing may give it legs of a different length. It then shrinks while it only stands there. It happened to the sighthound: the review
  found it, nothing measures it yet. The turn was at fault, and other drawings of it mended the stretch and the jump.
- An image model that repeats a pose, swaps the legs or adds a haze costs a redraw. About one image in six did.
- Nobody but the makers and one owner has judged a likeness.

## Not tried
- The OpenAI and Gemini services in `gen_image.py`: written from their documentation, never called.
- Agents other than Claude Code and Codex; Windows.
- A pet with different sides, drawn walking both ways (`--facing`); folded or rose ears; four poses per image (`--poses 4`).

## Does not exist
- A chibi walk. Animals other than cats and dogs.

## What the program cannot see
Whether it is *your* pet. A walking leg that is badly drawn for a frame or two: a stick or a lump that is not joined to the body (the reviewer answers for each leg in each frame instead). Legs of a striped pet that are drawn with bold bars in one grid and with faint stripes in another: the program evens them out when it builds the walk, but it does not measure what is left, so markings that still change while one looks are for the reviewer to find. A second tail in the walk, when a drawing has its tail lying on the hind leg, far from where the reference drawing has it. An extra leg or a second tail in a sitting action. A paw that fades away for one frame in an action other than the walk
(four ways of measuring it were tried: soft fur, or a body that turns, gives the same numbers). A nose or a paw that is doubled between two drawings (once a review has named the frames, the next build leaves them out). A pet that goes from front view to side view in one frame. A program that leaves out too many in-between frames of a long coat because they look like doubles (the limit rests on one short-haired and one long-haired pet): the pet then goes from pose to pose in one frame. A tuft of fur that comes and goes. A coat marking that changes shape on a striped animal. For these
there are only the checklist and the review.

## Since 25 December, evening
- **A leg coming out from behind the other one** is no longer taken for a leg grown wide (`leg_width`); the frames are named in `look_at` and the reviewer looks at them at real size. The 204 old walks judged again: none changed its verdict, the walks with five legs are refused as before. A Shiba Inu whose walk had failed on this alone (65 casts tried) passes with its old drawings.
- **A standing paw drawn out into a flat flipper** where the other paw passes right beside it: the program did that, not the drawing (the Shiba's far front paw, frame 1). The two legs are now moved together first, and only the lifted one gets the little that is missing; this is used only where neither the standing leg nor the lifted paw comes out worse. `flat_paw` in `check_walk.py` measures the toes against the other frames of the same step (limit 1.4; paws that are really flat read 1.47 to 1.58, walks that passed at most 1.22) and refuses what is left.
- **A far leg that glows orange for a frame**: the program did it. A leg drawn a little more orange than the others was taken for a darker one and made lighter. Now a far leg on a coat of two colours is made lighter only as far as both its average and its strongest colour call for, and its paw by its own measure (the Shiba, frames 2 and 9 to 12). `tone` does not see such a colour change, so the reviewer still has to look for a leg that changes colour in one frame.
- **A big, fat paw in the frame where the heel comes up**: the program did that too. It took a paw that is short because only the toes still touch the ground for one drawn too small and made it longer. Now only a paw that reaches out in front of its shank is made longer. A paw that gets shorter for good at the end of a step no longer counts as `paw_width`. No check measures the thickness of a leg in the last two frames before it lifts: look at them.
- **A rest picture taller than the drawn poses** (head down at work) had its feet cut off by the build; the canvas grows now, and `check_pack.py` refuses a pet that ends below in a straight line.
- **Pinholes** in the coat of single frames are closed by the build. **A grid drawn again for its background** does not use up the walk's allowance. **Two sets of choices that give the same drawings in the same frames** are built once.
- **Tiny stays tiny**: what one review called tiny, the next does not call plain while those frames are the very same pictures; it is written down (`review.raised`). In the rehearsal the walk failed three rounds on three different places, two of which an earlier reviewer had called tiny; this rule would only have kept those where the frames had not been made again.
- Not tried: a whole run from photos with this version; a tabby from photos.

