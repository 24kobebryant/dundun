#!/usr/bin/env python3
"""Build the image prompt for one action grid.

  python3 make_prompt.py <pet.json> <action> [--poses 8|4] [--fix NAME ...] [--feedback "what was wrong"] [--actions actions-cat.json]
  python3 make_prompt.py <pet.json> base-front | base-side [--fix NAME ...] [--feedback "one sentence from the user"]

pet.json (written in step 1 and 4 of SKILL.md):
  {"name": "Mochi", "species": "cat", "style": "realistic" | "chibi",
   "identity": "an adult short-haired orange tabby of normal slim build; white chin; amber eyes; ...",
   "sit_pose": "body angled slightly to the left, head facing the viewer, tail wrapped around the right side",
   "notes": "optional extra rules for this pet, e.g. a black pet must hold a raised paw to the side of the body",
   "side_identity": "optional: what is seen from the side (markings on the visible flank, tail)",
   "side_facing": "left" | "right",   # which way the side base faces; pick the side with the pet's marks, default left
   "sit_tail": "right",               # where the tail lies on the front base: "left", "right" (of the picture) or "behind"
   "paws": "all four paws white up to the ankle",   # optional: the colour of the paws, when it differs from the legs
   "photos": 2}                       # how many identity photos are attached to the two bases
Prints the prompt to stdout. Images to attach, in this order:
  base-front:      the photos
  base-side:       the approved front base, then the photos
  sitting action:  front base, layout guide (make_layout.py); no photos: they are in the approved base already, and with them the background often comes back opaque
  side action:     side base, front base, layout guide
With --out FILE it also prints which images to attach, where to save the result and how to check it, and it makes the
layout guide next to pet.json when it is missing.
  blink2:          work/rest.png only (written by `build.py --rest-only`); save the result as work/grids/blink2.png
"""
import argparse, json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
REF = os.path.join(HERE, "..", "references")

STYLE = {
 "realistic": "Style: photorealistic photograph of a real {species}, exactly like image 1: real fur with individual hairs, "
              "soft even frontal light. Not cartoon, not chibi, not illustration, not pixel art, not a 3D render, no outlines.",
 "chibi": "Style: exactly the drawing style of image 1: a Q-version / chibi mascot {species} with a very large head, a small "
          "body, flat cel colours and a clean dark outline. Same line weight, same flat colours and same head-to-body "
          "proportion as image 1 in every frame. No fur texture, no gradients. Not a photograph, not realistic, not 3D, not pixel art.",
}
FIX = {
 "extra-limb": "The previous attempt showed too many legs. Count them: the {species} has exactly four legs. When a front paw is raised, exactly ONE front paw stands on the ground and the spot where the raised paw stood is empty.",
 "double-part": "The previous attempt showed a duplicated body part. Exactly one tail, two ears and two eyes in every frame; no second tail lying on the ground.",
 "mirrored": "The previous attempt mirrored the {species} in some frames. The markings are on the same side of the picture as in image 1 in every frame.",
 "identity": "The previous attempt drifted away from image 1. Every frame must be the very same animal as image 1: same face shape, eye colour, coat pattern and build.",
 "sequence": "The previous attempt was not one continuous movement. Each frame must differ from the one before by one small step in the same direction, in the order given.",
 "leg-swap": "The previous attempt swapped the near and far legs. The legs on the viewer's side are drawn in front of the legs on the far side in every frame.",
 "too-fat": "The previous attempt made the {species} fatter than image 1. Keep exactly the build of image 1: not fat, not round, head not enlarged.",
 "size": "The previous attempt changed the size of the {species} between frames. Same size and same place in every cell.",
 "ground": "The previous attempt put the paws at different heights. All paws that touch the ground stand on one horizontal line at the same height in every cell.",
 "background": "The previous attempt had a faint haze over the whole canvas instead of a transparent background. Every pixel outside the animal must have alpha exactly 0: no haze, no fog, no soft backdrop.",
 "halo": "The previous attempt had a pale halo around the silhouette. Fur edges are fine natural hairs directly against transparency.",
 "no-blink": "The previous attempt left the eyes open or only narrowed. In frame 3 both eyes are completely shut: the upper lid lies on the lower lid as one soft, slightly curved dark line, no eyeball to be seen. In frames 2 and 4 the lids cover half of each eye. The head and everything else stay as in frame 1.",
 "cut-paw": "The previous attempt drew a lifted paw short and flat at the end, as if it had been cut off. A lifted paw is complete: as large as the paw that stands on the ground, rounded, with all four toes and their claws visible.",
       "clipped": "The previous attempt cut off part of a frame or let frames touch. Leave a clearly visible empty band between all frames and to every canvas edge.",
}

AVOID = ("Avoid: floor, ground line, shadows, scenery, props, collar, text, labels, borders, grid lines, checkerboard "
         "transparency pattern, glows, halos, motion blur, a second animal.")

def avoid(pet):
    """The owner wants the collar (or whatever the pet wears) kept, and says so in pet.json: then it is not among what to avoid."""
    told = " ".join(str(pet.get(k, "")) for k in ("notes", "identity", "side_identity")).lower()
    keeps = re.search(r"\b(collar|harness|bandana|bow tie|tag)\b", told) and not re.search(r"\b(no|without|remove[sd]?|drop(?:ped)?|omit(?:ted)?)\b[^.;]{0,24}\b(collar|harness|bandana|bow tie|tag)\b", told)
    return AVOID.replace(" collar,", "") if keeps else AVOID


def wrong_before(text):
    return "What was wrong in the previous attempt, in the words of somebody who looked at it (important; where this goes against the description of the frames, this is what counts): " + text.strip()


# How this animal's body differs from the wording of the action texts.  pet.json:
#   "tail": "long" (default) | "short" | "curled" | "none"     "ears": "upright" (default) | "dropped"
#   "build": free text, e.g. "short legs and a long body", "long narrow muzzle", "flat short muzzle"
SIT_POSE = {
    "cat": "haunches on the ground, front legs straight with the paws together, head facing the viewer, the whole tail visible on the ground beside the body",
    "dog": "haunches on the ground, front legs straight and side by side, chest up, head facing the viewer, mouth closed, the tail on the ground beside or behind the body where it can be seen",
}


# Where the tail is while the pet turns from sitting to the side view.  A tail that lies on the side the pet turns away from has
# nowhere to go: it simply stays there.  Only a tail on the other side has to pass behind the body.
TURN_TAIL = {
    "back": dict(TAIL3="The tail lies on the ground beside the haunch at the {back} of the picture, as in frame 1.",
                 TAIL4="The tail still lies on the ground at the {back}, behind the haunch; it can be seen.",
                 TAIL5="the tail lies on the ground behind the haunches, at the {back}.",
                 TAILRULE="The tail is at the {back} of the picture in all 8 frames and can be seen in every one of them. Nothing of it ever shows to the {fwd} of the front "
                          "paws, and it never disappears behind the body: it stays where it lies, and from frame 6 on it lifts off the ground."),
    "fwd": dict(TAIL3="The tail has slipped behind the body: only its tip still shows beside the haunch, on the {fwd} side.",
                TAIL4="The tail is completely hidden behind the body: no part of it can be seen on either side.",
                TAIL5="the tail tip comes out behind the haunches, at the {back}.",
                TAILRULE="The tail never changes from one side of the picture to the other between two frames: it disappears behind the body first."),
    "behind": dict(TAIL3="The tail is hidden behind the body.", TAIL4="The tail begins to show behind the haunch, at the {back}.", TAIL5="the tail comes out behind the haunches, at the {back}.",
                   TAILRULE="The tail never shows at the {fwd}; once it has come out at the {back} it stays in view."),
}


# On the way up a hanging tail stays low; one that is carried high in the side view has to get there little by little, else it jumps up in one frame.
TAIL_UP = {
    "low": dict(TAIL6="the tail behind the body at the {back}", TAIL7="tail low behind the body"),
    "high": dict(TAIL6="the tail off the ground at the {back}, its base raised a third of the way to where it is in image 1, still pointing back more than up",
                 TAIL7="the tail raised two thirds of the way to where it is in image 1, its curl beginning to close"),
}


def tail_side(pet):
    """Which side of the picture the tail of the sitting pet is on, as "back" (away from where the side view faces), "fwd" or "behind"."""
    f = pet.get("side_facing", "left"); t = pet.get("sit_tail")
    if not t:                                           # an older pet.json: read it from the description of the pose
        m = re.search(r"tail[^.;]*?\b(left|right)\b", pet.get("sit_pose", "")); t = m.group(1) if m else ("right" if f == "left" else "left")
    return "behind" if t == "behind" else "fwd" if t == f else "back"


def body_block(pet, state=""):
    sp = pet.get("species", "pet"); out = []
    tail = pet.get("tail", "long")
    if tail == "curled" and state == "turn":
        out.append(f"Tail: this {sp} sits with its tail as in image 2 and stands with it curled up as in image 1. In frames 1 to 5 the tail keeps "
                   f"the shape and the place it has in image 2; from frame 5 to frame 8 it rises in three equal steps. It is the same tail, equally long and "
                   f"thick, in every frame in which it shows.")
    elif tail == "curled":
        out.append(f"Tail: this {sp} carries its tail curled over its back, exactly as in image 1. It stays curled in every "
                   f"frame; where the frame list says the tail hangs, lies on the ground, lifts, curves or swings, the curled "
                   f"tail only wags a little from its base and keeps its shape. Never draw a long straight or hanging tail.")
    elif tail == "short":
        out.append(f"Tail: this {sp} has a short tail, exactly as long as in image 1. Where the frame list describes the tail "
                   f"hanging in a curve, lying along the ground or its tip lifting, the short tail only moves from its base. "
                   f"Never lengthen it.")
    elif tail == "none":
        out.append(f"Tail: this {sp} has no visible tail (at most a small stub, exactly as in image 1). Ignore every sentence "
                   f"of the frame list about the tail; never draw a tail.")
    if pet.get("ears") == "dropped":
        out.append(f"Ears: this {sp}'s ears hang down beside the head, exactly as in image 1, in every frame. Where the frame "
                   f"list says an ear turns, twitches, pricks or flattens, the hanging ear only lifts or shifts slightly at its "
                   f"base. Never draw upright ears.")
    if pet.get("build"):
        out.append(f"Build: {pet['build']}, exactly as in image 1, in every frame: same leg length, same body length, same "
                   f"muzzle length. Do not normalise it toward an average {sp}.")
    return "\n".join(out)


def fixes_block(fixes, sp):
    return ("Corrections from the previous attempt (important):\n" +
            "\n".join("- " + FIX[f].replace("{species}", sp) for f in fixes)) if fixes else ""

def style_of(pet, first):
    sp = pet.get("species", "pet")
    if pet.get("style", "realistic") == "chibi" and first:
        return (f"Style (most important): a Q-version / chibi / super-deformed mascot drawing of this {sp}, like a cute "
                f"sticker or emoji character. Body proportions are deliberately NOT realistic: the head is very large, as "
                f"tall as the whole rest of the body (two heads tall in total); short stubby legs, tiny paws, a small round "
                f"body, big round shiny eyes. Flat cel colouring: each area is one flat colour with at most one flat shadow "
                f"tone; NO fur texture, NO individual hairs, NO gradients, NO realistic lighting. A clean dark outline of even "
                f"weight around every shape. The real {sp}'s coat colours and markings are kept in their true places but "
                f"simplified to a few bold shapes. Not a photograph, not realistic, not semi-realistic, not painterly, not 3D, "
                f"not pixel art, no text.")
    if first:
        return (f"Style: realistic photograph. It must look like a real photo of this specific {sp} cut out of its "
                f"background: real fur with individual hairs, soft even light, true-to-life anatomy and proportions, "
                f"sharp focus. Not cartoon, not illustration, not 3D, no outlines.")
    return STYLE[pet.get("style", "realistic")].replace("{species}", sp)

def build_base(pet, which, fixes=(), feedback=""):
    sp = pet.get("species", "pet"); n = int(pet.get("photos", 0))
    chibi = pet.get("style", "realistic") == "chibi"
    p = []
    if which == "base-front":
        who = (f"a chibi cartoon character of the {sp} shown in the {n} attached photos" if chibi
               else f"the exact {sp} shown in the {n} attached photos")
        p.append(f"Create the base image for an animated desktop pet: {who}, whole "
                 f"body, sitting upright in a calm pose: {pet.get('sit_pose', SIT_POSE.get(sp, SIT_POSE['cat']))}.")
        if "sit_pose" not in pet and not chibi and pet.get("tail", "long") == "long":
            back = "right" if pet.get("side_facing", "left") == "left" else "left"
            p[-1] += (f" The tail lies on the ground at the {back.upper()} side of the picture, close along the body, its tip beside the front paws and not in "
                      f"front of them; nothing of it shows at the other side.")
        p.append(f"Input images: all {n} photos show the same {sp}. Use them for its identity: coat pattern, colours, "
                 f"face, build. Ignore their backgrounds, objects, people and other animals.")
        if pet.get("front_photo") is False:
            p[-1] += (" No photo shows it from the front: work out the front view from the angles there are, keep every marking on the "
                      "body side where the photos show it, and leave parts no photo shows plain instead of inventing markings.")
        if chibi:
            p[-1] += " Take only the colours and markings from the photos; do NOT copy their realistic proportions, fur or lighting."
            p.insert(1, p.pop())  # nothing to reorder, keeps the list explicit
            p.insert(1, style_of(pet, True))
        if not chibi:
            p.append(style_of(pet, True))
        p.append(f"Identity: {pet['identity']}. Markings are fixed to the body: follow the photos exactly and do not mirror them. "
                 + ("" if chibi else f"Natural head-to-body proportions exactly as in the photos: head and eyes not enlarged, not fat, not round."))
        p.append(f"Composition: only this one {sp}, centred, portrait canvas (about 12:13), all paws and the complete tail "
                 f"(if it has one) visible, nothing cropped, even empty margin on all sides. The floor is one flat horizontal line: the lowest "
                 f"point of the tail is at the same height as the bottom of the front paws.")
    else:
        f = pet.get("side_facing", "left"); b = "right" if f == "left" else "left"
        p.append(f"Create the side-view reference for an animated desktop pet: the very same {sp} as in image 1, now STANDING on "
                 f"all four legs, seen exactly from the side (pure profile), facing {f.upper()}: the head is at the {f} end of the "
                 f"picture and looks straight ahead, the tail is at the {b} end. Calm neutral stance: four straight legs, all four "
                 f"paws on one horizontal ground line, back level, " +
                 ("tail in a relaxed low curve behind the body." if pet.get("tail", "long") == "long" and sp == "cat"
                  else "the tail held the way this animal naturally carries it when it stands relaxed."))
        p.append(f"Input images: Image 1 is the approved base of this {sp} (sitting) and the single source of truth for its look, "
                 f"rendering style, colours and exposure." + ((f" Images 2 to {1 + n} are real photos" if n > 1 else " Image 2 is a real photo") + f" of the same {sp}, for identity only." if n else ""))
        p.append(style_of(pet, False))
        p.append(f"Identity: {pet['identity']}. " + (pet.get("side_identity", "") + " " if pet.get("side_identity") else "") +
                 f"Same head size, face shape and build as image 1; do not invent markings.")
        p.append(f"Composition: landscape canvas (about 3:2). Only this one {sp}, whole body in profile, centred, from nose to "
                 f"tail tip about 80% of the canvas width, all four paws and the complete tail inside the canvas.")
    p.append("Background: transparent with real alpha transparency; every pixel outside the animal is alpha 0; the animal itself "
             "is fully opaque; clean edges with no halo, glow or haze.")
    if body_block(pet) and which != "base-front": p.append(body_block(pet))
    if which == "base-front" and (pet.get("build") or pet.get("tail") or pet.get("ears")):
        p.append("Body, as the photos show it: " + "; ".join(x for x in (pet.get("build"), ("tail: " + pet["tail"]) if pet.get("tail") else "",
                                                                         ("ears: " + pet["ears"]) if pet.get("ears") else "") if x) + ". Keep exactly that.")
    if pet.get("notes"): p.append("For this pet: " + pet["notes"])
    if feedback: p.append("The owner said about the previous attempt: " + feedback.strip() + " Change that and keep everything else.")
    if fixes: p.append(fixes_block(fixes, sp))
    p.append(avoid(pet))
    return "\n\n".join(p)

def build_blink(pet):
    sp = pet.get("species", "pet")
    return "\n\n".join([
        f"Create one image for a blink animation of a desktop pet: the {sp} of image 1 shown exactly 2 times side by side "
        f"(left and right), on a transparent background with real alpha transparency, with a clear empty gap between the two.",
        f"Image 1 is the rest picture and the single source of truth. Both {sp}s are copies of image 1: same pose, same "
        f"size, same drawing style, same colours, same markings, same outline. ONLY the eyes differ.",
        f"- Left: eyes half closed. The upper eyelid has come halfway down over each eye; its lower edge is a soft curve "
        f"that follows the round shape of the eye (an arc, not a straight horizontal cut). The lower half of the iris and "
        f"pupil is still visible. Calm, sleepy, content expression: not angry, not frowning, eyebrows unchanged.\n"
        f"- Right: eyes fully closed. Each eye is one gentle curved line where the lids meet, with the eyelid in the "
        f"colour of the surrounding face.",
        f"The markings, stripes and colours around the eyes stay exactly as in image 1 in both; nothing around the eyes "
        f"is wiped out or simplified. Head, ears, whiskers, mouth, body, paws and tail do not change at all.",
        style_of(pet, False),
        avoid(pet).replace(", a second animal", "")])


def build_side(pet, act, fixes=(), feedback=""):
    sp = pet.get("species", "pet")
    f = pet.get("side_facing", "left"); b = "right" if f == "left" else "left"
    k = act["cols"] * act["rows"]
    profile = (f"- Strict side view (profile) in every frame: the head is at the {f.upper()} end of the body and faces {f}, not the "
               f"camera; the tail is at the {b.upper()} end. No frame faces {b} or is mirrored.")
    high = pet.get("tail", "long") == "curled"
    tails = dict(TURN_TAIL[tail_side(pet)], **TAIL_UP["high" if high else "low"])
    def fill(t):
        for k_, v in tails.items():
            t = t.replace("{" + k_ + "}", v)
        return (t.replace("{PROFILE}", profile).replace("{FWD_UP}", f.upper()).replace("{BACK_UP}", b.upper())
                 .replace("{fwd}", f).replace("{back}", b).replace("{species}", sp))
    gap = (f"Between neighbouring frames in a row, and between each row and the next, there is a clearly visible band of "
           f"completely empty transparent space: nothing touches or overlaps, not even whiskers, tail tip or paws.")
    p = [f"Create one animation frame grid for a desktop pet, state `{act['state']}`: " + fill(act["intro"])]
    p.append(f"Input images: Image 1 is the approved side view of this {sp} and the single source of truth for its build, "
             f"proportions, leg length, head size, tail, markings seen from the side, rendering style, lighting and colour. Do not "
             f"copy its standing pose where the action asks for another pose. Image 2 is the same {sp} sitting: use it for the "
             f"face and the markings seen from the front. Image 3 is the layout guide: use it only for the number of cells, "
             f"arrangement and spacing; it is never drawn." +
             (fill(f" Image 4 is another grid of this same {{species}}, drawn before this one, for the movement that comes just before: frame 1 "
                   f"here is the same pose as frame {act['after']['frame']} there (count row by row), and this grid goes on from it. "
                   f"Take only that pose from image 4, do not copy its other frames.") if act.get("after") else "") + (fill(act["between"]) if act.get("between") else ""))
    p.append(f"Layout: exactly {k} full-body frames in a grid of {act['cols']} columns and {act['rows']} rows, like the cells of "
             f"image 3, on a transparent background with real alpha transparency. {act['canvas']} One complete {sp} per cell. {gap} "
             f"No clipping at the canvas edges, no labels, no borders. Reading order is row by row, left to right.")
    p.append(style_of(pet, False))
    p.append(f"Identity: every frame is the very same {sp} as image 1: {pet['identity']}. " +
             (pet.get("side_identity", "") + " " if pet.get("side_identity") else "") +
             f"Markings sit on the same body parts in every frame. Exactly one tail in every frame." + paws_line(pet))
    p.append(fill(act["consistency"]))
    p.append(fill(act["frames"]))
    p.append("Important details:\n- " + fill(act["size"]) +
             f"\n- Same scale in every cell, as if photographed by a fixed camera. Never enlarge a frame to fill its cell."
             f"\n- Neighbouring frames differ by one small step only; no frame repeats another and none jumps ahead."
             f"\n- Exactly four legs in every frame."
             f"\n- Every pixel that is not the {sp} is fully transparent, including under the belly and between the legs. No halo.")
    if body_block(pet): p.append(body_block(pet, act["state"]))
    if pet.get("notes"): p.append("For this pet: " + pet["notes"])
    if fixes: p.append(fixes_block(fixes, sp))
    if feedback: p.append(wrong_before(feedback))
    p.append(avoid(pet) + " No mirrored frames.")
    return "\n\n".join(p)

def paws_line(pet):
    """The model likes to draw far or lifted paws in the shade: a white paw that is grey in one drawing blinks in the animation."""
    return (f" Paws: {pet['paws']}. Every one of the four paws has that colour in every frame, near and far, on the ground and lifted; a far leg may be a little darker, its paw is not grey."
            if pet.get("paws") else "")

def build(pet, act, poses=8, fixes=(), feedback=""):
    sp = pet.get("species", "pet")
    if act.get("view") == "side":
        return build_side(pet, act, fixes, feedback)
    cols, rows = (4, 2) if poses == 8 else (2, 2)
    guide = 2
    frames = act["frames"].replace("{species}", sp)
    if poses == 4:   # keep frames 1, 3, 5, 7
        keep, n = [], 0
        for line in frames.splitlines():
            if line.startswith("- Frame "):
                n += 1
                if n % 2 == 1:
                    keep.append("- Frame %d:%s" % ((n + 1) // 2, line.split(":", 1)[1]))
            else:
                keep.append(line.replace("all 8 frames", "all frames").replace("7 equal", "3 equal"))
        frames = "\n".join(keep)
    loop = ("the animation is later played forward and then backward." if act.get("slow_motion")
            else "after the last frame the animation goes straight back to frame 1.")
    p = []
    p.append(f"Create one animation frame grid for a desktop pet, state `{act['state']}`: the same {sp} shown {poses} times "
             f"in a grid, {act['what']}. The {poses} frames are consecutive moments of ONE smooth, continuous movement taken "
             f"at equal time intervals from a video; {loop}")
    p.append(f"Input images: Image 1 is the approved base and the single source of truth for the {sp}'s look, build, posture, "
             f"tail position, rendering style, lighting and exposure. Image {guide} is the layout guide: use it only for "
             f"the number of cells, arrangement and spacing; it is never drawn.")
    p.append(f"Layout: exactly {poses} full-body frames in a grid of {cols} columns and {rows} rows, like the cells of image "
             f"{guide}, on a transparent background with real alpha transparency. Landscape canvas (3:2). One complete {sp} per "
             f"cell, evenly spaced, with a clearly visible band of empty transparent space between neighbours both ways: nothing "
             f"touches or overlaps, not even whiskers, fur tips, a raised paw or the tail. No clipping at the canvas edges, no "
             f"labels, no borders, no ground, no shadows. Reading order is row by row, left to right.")
    p.append(style_of(pet, False))
    p.append(f"Identity: every frame is the very same {sp} as image 1: {pet['identity']}. " +
             ("Same proportions as image 1 in every frame." if pet.get("style") == "chibi" else
              "Normal build exactly as in image 1 (not fat, not round, head not enlarged).") + paws_line(pet))
    if act.get("view", "sit") == "sit":
        p.append(f"Posture and tail: the {sp} sits exactly as in image 1: {pet.get('sit_pose', 'same posture and tail position as image 1')}. "
                 f"The floor is one flat horizontal line: the lowest point of the tail is at the same height as the bottom of "
                 f"the front paws.")
    p.append(f"Consistency: the {sp} is in the same place in its cell at the same size in all frames. Every part the action "
             f"does not move is the SAME in all frames, as if copied and pasted. Paws on the ground stand on one horizontal "
             f"baseline at the same height in every cell.")
    p.append("Action:\n" + frames)
    if body_block(pet):
        p.append(body_block(pet))
    if pet.get("notes"):
        p.append("For this pet: " + pet["notes"])
    p.append(f"Size: each {sp} (including its tail) is about 78% of the height of its cell and at most 72% of its width, centred. "
             f"Edges are clean with no white, gray or coloured halo around the silhouette.")
    if fixes:
        p.append("Corrections from the previous attempt (important):\n" +
                 "\n".join("- " + FIX[f].replace("{species}", sp) for f in fixes))
    if feedback:
        p.append(wrong_before(feedback))
    return "\n\n".join(p)

def hints(petfile, pet, action, act):
    """What to do with this prompt: images to attach, in order, where the result goes, how to check it."""
    import subprocess
    w = os.path.dirname(petfile) or "."; j = lambda n: os.path.join(w, n)
    photos = f"the {int(pet.get('photos', 0))} photos of the pet"
    def base_check(which):
        return [f"then check: check_grid.py {j('base-' + which + '.png')} --action base-{which} --edges {j('edges-' + which + '.jpg')}, look at the edges image and answer part A of references/checklist.md"]
    if action == "base-front": return [f"attach, in order: {photos}", "save as " + j("base-front.png")] + base_check("front")
    if action == "base-side": return [f"attach, in order: {j('base-front.png')}, {photos}", "save as " + j("base-side.png")] + base_check("side")
    if action == "blink2": return ["attach: " + j("rest.png"), "save as " + j("grids/blink2.png")]
    side = action == "walk" or act.get("view") == "side"
    c, r = (act.get("cols", 4), act.get("rows", 2)) if side else (4, 2)
    lay = j(f"layout-{c}x{r}{'-square' if (c, r) == (2, 4) else ''}.png")
    if not os.path.exists(lay):
        subprocess.run([sys.executable, "-B", os.path.join(HERE, "make_layout.py"), str(c), str(r), lay]
                       + (["--square"] if (c, r) == (2, 4) else []), check=True, capture_output=True)
    first = [j("base-side.png"), j("base-front.png")] if side else [j("base-front.png")]
    before = [j(f"grids/{act['after']['grid']}.png")] if act.get("after") else []
    out = ["attach, in order: " + ", ".join(first + [lay] + before)]
    if before and not os.path.exists(before[0]):
        out.insert(0, f"draw {before[0]} first: this grid goes on from it")
    if action != "walk":
        g = j(f"grids/{action}.png")
        out += ["save as " + g, f"then check: check_grid.py {g} --action {action} --base {first[0]}"]
    return out


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("pet"); ap.add_argument("action")
    ap.add_argument("--poses", type=int, default=8, choices=[4, 8])
    ap.add_argument("--fix", nargs="*", default=[], choices=sorted(FIX))
    ap.add_argument("--actions"); ap.add_argument("--feedback", default="")
    # walk: one of the four quarter-stride grids (--part A..D) or any stretch of the stride (--t0 --t1, 0..1)
    ap.add_argument("--part", choices=list("ABCD")); ap.add_argument("--t0", type=float); ap.add_argument("--t1", type=float)
    ap.add_argument("--focus", choices=["fore", "hind"]); ap.add_argument("--plan-out")
    ap.add_argument("--out", help="write the prompt to this file instead of printing it")
    a = ap.parse_args()
    pet = json.load(open(a.pet, encoding="utf-8"))
    if isinstance(pet.get("photos"), list):          # the list of request.json, copied as it is: the prompts need the number
        pet["photos"] = len(pet["photos"])

    def show_hints(act=None):
        """Called once the request is known to be good: from here on the prompt goes to --out."""
        if a.out:
            os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
            sys.stdout = open(a.out, "w", encoding="utf-8")
            print("\n".join(hints(a.pet, pet, a.action, act or {})), file=sys.stderr)
    if a.action in ("base-front", "base-side", "blink2", "walk"):
        show_hints()
    if a.action == "blink2":
        print(build_blink(pet)); sys.exit()
    if a.action in ("base-front", "base-side"):
        print(build_base(pet, a.action, a.fix, a.feedback)); sys.exit()
    if a.action == "walk":
        sys.path.insert(0, os.path.join(HERE, "lib", "walk"))
        import walk_prompt
        t0, t1 = walk_prompt.PARTS[a.part] if a.part else (a.t0, a.t1)
        act, plan = walk_prompt.grid(t0, t1, a.focus)
        if a.plan_out:
            json.dump(plan, open(a.plan_out, "w"))
        print(build_side(pet, act, a.fix)); sys.exit()
    acts = json.load(open(a.actions or os.path.join(REF, "actions-%s.json" % pet.get("species", "cat"))))["actions"]
    if a.action not in acts:
        sys.exit("unknown action %s; have: %s" % (a.action, ", ".join(acts)))
    if pet.get("style") == "chibi" and acts[a.action].get("realistic_only"):
        sys.exit("%s is only needed for the realistic style" % a.action)
    if pet.get("style", "realistic") == "realistic" and acts[a.action].get("chibi_only"):
        sys.exit("%s is only needed for the chibi style: %s replaces it" % (a.action, a.action.replace("8", "A8")))
    show_hints(acts[a.action])
    print(build(pet, acts[a.action], a.poses, a.fix, a.feedback))
