# Commissioning a tile style

BlasterAI ships a few tile art styles. None of them will be right for everyone
who uses the app.

Someone with cortical visual impairment may need a single high-saturation shape
on a black field with no competing detail. Someone who reads photographs but not
symbols may need something else entirely. A classroom in another
country may need art that looks like their world rather than ours. We cannot
guess our way to those styles from here, and shipping one compromise for everybody
is how AAC art usually goes wrong.

So the tooling is the deliverable. Everything used to build the shipped styles is
in this repo, and this guide walks it end to end. A tile style is roughly **$12–$42 of
drawing and a few days** depending on the style, much of which is waiting.

**Who this is for.** Someone comfortable with a terminal and a git clone,
working with Claude Code, ideally in the Claude desktop app. The division of
labour that works: **you commission and you approve; Claude does the mechanical
work.** You decide what the style is for and which tiles are good enough to rely
on. You should not be hand-editing hundreds of filenames.

**What you get.** A complete tile set, one picture per word the app ships,
measured against your own style contract and reviewed tile by tile.

### Getting it to the people who'll use it: read this before you start

**The generation half is finished. The distribution half is not, and we are
being straight with you about it.**

Everything below works today, and it is the same pipeline that produced all
five shipped tile styles. What does not exist yet is a way to *install* a style into
BlasterAI from outside the app. The app is built to accept one — art styles
resolve through a catalog with an explicit slot for styles we didn't ship, and
every screen already reads through it — but there is no package format, no
installer, and no UI. The slot is empty because nothing fills it yet.

So today a finished style reaches a board by one of two routes: you build the app
yourself from your own checkout, or you send it to us and we ship it. Neither
scales, and the second one makes us a gatekeeper we don't want to be.

**This is the part we want to get wrong in public rather than guess at in
private.** The case we have in mind: a CVI specialist builds seven
high-contrast variations tuned to different presentations, and wants to
distribute them from their own site — perhaps sell them — without shipping an
app or asking our permission. We think that should work. What we don't yet know
is the shape: how a style is packaged, how a family installs one, what happens on
update, what we owe a buyer if the author disappears, and where the line sits
between "open source" and "someone's livelihood".

If you are that person, **talk to us before you start**. We would rather build
the distribution path with the first few people who actually need it than
design it alone and hand them something that doesn't fit.

---

## A new style is a localized set with every tile redrawn

Read [Localizing tile art](localizing-tile-art.md) first: it is the process, and this guide only covers what changes. A localized set starts from one of our styles and redraws the tiles that need it. A new style starts the same way and redraws **all** of them:

| Localizing step | What changes for a new style |
|---|---|
| 1. Prerequisites | Nothing. Same tools, same `check_prereqs.py` |
| 2. The spec | It is about what someone needs to *see*, not what their world looks like. [Below](#1-decide-what-the-style-is-for) |
| — | **Choose the closest base** with care: it brings the layout, the drawing quality and the subjects. [Below](#2-choose-the-closest-base) |
| 3. Make the set | Same `derive_set.py`. Then you write **the whole style prompt**, not a few lines on top of the base's. [Below](#3-write-the-style-prompt) |
| 4. Choose the tiles | **Select everything.** In the picker, clear the filters and press **Select visible** |
| 5. Probe rounds | Harder probe keys, and **measure** each round with a script, not only by eye. [Below](#4-probe-and-measure) |
| 6. The full run | Choose the drawing quality: it is the main cost lever. [Below](#5-choose-the-quality) |
| 7. Review | The same page, against the base. Every tile, so budget the time |
| 8. Run it, send it | The same. Mark it shippable only when the whole set is reviewed |

The rest of this guide is those differences, then a worked example.

## Cost

The drawing model is `gpt-image-2.6-sunburst` (since build 14, 2026-12-01). Medium is measured on
it, about 5.4¢ a tile (`docs/eval/image-model-switch.md`). **Low has not been
measured on sunburst yet**: the low figures below are gpt-image-2's, about
1.6¢ a tile. Budget for about 610 drawn tiles plus redraws of the ones review rejects.

| Style | Approach | Cost |
|---|---|---|
| Flat pictogram style (like Classic, High Contrast) | low-quality first pass, rejects redrawn at medium | **~$12** (estimate) |
| …plus two skin-tone variants (519 tiles with people × 2) | same | **+~$17** (estimate) |
| Rendered style (like Playful 3D) | medium throughout | **~$35** |

Add **$5–10 for setting up a new style** (probe rounds and choosing the
reference pack). Use it the way the localizing guide says: as your own guard rail, not a limit.

---

## 1. Decide what the style is for

Write this down before you write a prompt. It is the thing you will measure
against, and vague intent produces a vague style.

A useful spec answers:

- **Who is it for, specifically?** "Low vision" is not a spec. "Someone who
  needs one large high-contrast shape and cannot filter background detail" is.
- **What is the background?** One flat color? Which one exactly? A gradient?
- **How much of the frame does the subject fill?**
- **How much color, and where?** Is color carrying meaning, or decoration?
- **What must never appear?** Text, frames, secondary objects, fine detail.
- **How will you know a tile failed?** If you cannot say, you cannot measure.

If you are building for a specific person, this step is a conversation with the
people who know them, and with them where they can take part — a clinician, a
teacher, a parent. That conversation is worth more than anything in the rest of
this guide.

**You say:**

> Here are the notes from my session with [the vision specialist]: […]. Turn them into a style spec with those six answers, and start a log in docs/imageset-<name>-log.md. Tell me which answers a script could check and which need eyes.

## 2. Choose the closest base

`derive_set.py` copies a base, and the base decides three things before you write a word:

- **Layout.** Classic is cut out and set on a colour tint, Playful 3D sits on a white card, and High Contrast sits on a black plate. Your set is shown the way its base is.
- **Quality.** Flat styles draw at low and rendered ones at medium (step 5).
- **Subjects.** Each style has words drawn its own way. High Contrast has 34 of its own subjects, such as an `up` arrow drawn in white, because the shared one says "bright blue". A set built on High Contrast keeps them.

Pick the base whose layout and subjects are closest to what you need, even if its look is far off. For a CVI style that is **High Contrast**: black ground, one subject, and subjects already rewritten for a dark field.

## 3. Write the style prompt

After `derive_set.py`, your set's entry in `claudeBlast/Resources/image_styles.json` is a copy of the base's. For a new style, **replace the whole entry**, not just the `LOCALIZE:` line. The string is read by both the offline tools and the app's "draw with AI", so it is one string with two readers.

Four rules, each learned the expensive way:

**1. Never name the use case.** Do not write "accessibility", "AAC",
"communication aid", or "non-verbal" in a style prompt. The model
does not read those as constraints on rendering; it reads them as a *subject
domain* and starts drawing accessibility products — wheelchair symbols, wifi
arcs, medical clipboards, app UI. The old High Contrast prompt opened with
"High-contrast accessibility pictogram for non-verbal children" and its `apple`
tile came back as a 5×5 grid of twenty-five UI glyphs with an apple in the
middle.

**2. Lead with the picture you want.** Describe the image positively and
concretely first. Prohibitions come last and briefly.

**3. Keep the forbidden list short.** A sixty-word list of things not to draw
reads as a list of things to consider drawing. The rewritten High Contrast
prompt cut its prohibitions roughly in half and got dramatically cleaner
results. State the handful that actually recur.

**4. Be specific where it matters.** "Pure black background" is weaker than
"solid #000000, filling the whole square, running off all four edges and into
every corner."

**You say:**

> Write the style prompt for our set from the spec, following the four rules in the commissioning guide. Show it to me before you save it, and tell me which part of the spec each sentence comes from.

## 4. Probe and measure

**Choose probe keys to break the prompt, not to flatter it.** A probe of concrete nouns will pass
anything and teach you nothing. Fifteen or so, redrawn every round. Cover, at minimum:

| Class | Why | Examples |
|---|---|---|
| Pronouns and core words | Highest-frequency tiles, and the hardest to draw. A generic figure does not distinguish *I* from *you* — these need a directional convention | `i`, `you`, `my`, `up` |
| Abstract verbs | The worst-scoring category in every audit we have run | `want`, `need` |
| Homonyms | The model picks a sense and it may not be yours | `pool`, `right` |
| Bare glyphs | Arrows and marks attract framing and icon clutter | `next_page`, `question` |
| Contamination magnets | Anything medical, navigational, or institutional | `hurt`, `toilet`, `home` |
| A concrete control | If this breaks, something is badly wrong | `apple` |

**Measure every round.** `analyze_set.py` scores each tile against a **profile**: a machine-readable
version of your spec, in `PROFILES` at the top of the file, covering background and tolerance, edge
uniformity, subject size, contrast, clutter and centring. It finds what repeats mechanically: frames,
background contamination, clutter, washed-out contrast, small or off-centre subjects. It does **not**
know whether the picture means the right word. That needs eyes, and the rubric is in
`docs/tile-audit-p3d.md` (clarity / match / size, 1–5).

**You say:**

> Add an analyzer profile for our set from the spec. Before we trust it, run it on the base set and tell me what it flags. Then probe our set with these keys [the list], cost first, measure the probe, and open the review page beside the base.

**Claude runs:**

```bash
python3 tools/analyze_set.py --set high_contrast_v2 --profile <your_set>          # calibrate on known-good art
python3 tools/generate_by_reference.py --set <your_set> --key i --key you ... --dry-run
python3 tools/generate_by_reference.py --set <your_set> --key i --key you ...     # once you say yes
python3 tools/analyze_set.py --set <your_set>_gi2 --profile <your_set> --out tools/tile_sets/analysis/r1.json
python3 tools/build_review_page.py --set <your_set>_gi2 --compare high_contrast_v2:Base --label New
```

> **Calibrate before you trust it.** If a style you already consider good scores badly, your
> profile is wrong, not the art. This is not hypothetical: judging Playful 3D
> against a flat-background rule flagged 259 of 543 perfectly good tiles,
> because its prompt promises "clean solid-color background" while what it
> actually ships is a lit gradient with a cast shadow. **A style prompt and a
> style contract are different documents.**

Then loop: change one thing, draw the probe again, and compare.

**You say:**

> Note round 1 in the log. Change the prompt so [what's wrong], draw the probe again, and compare it with round 1: what got fixed, and what got worse?

Claude runs the analyzer with `--compare tools/tile_sets/analysis/r1.json`, which prints what got fixed and, more importantly, **what regressed**. A change that fixes four tiles and breaks three is not progress, and without the diff you will not notice.

**Two levers, and knowing which to reach for:**

- **The style prompt** fixes systemic problems — everything is framed,
  everything is too small, color is everywhere.
- **The subjects file** (`--subjects-file`, as in the localizing guide) fixes a small closed class of
  keys without disturbing the shared subjects other styles use.

Subject text and style text compete, and **subject text usually wins.** The `up` tile stayed solid blue through two
prompt revisions and an explicit "draw arrows entirely in white" instruction,
because its shared subject says *"bright blue color"*, written for
Playful 3D years earlier. No amount of style wording beat it; a one-line
subject for that key did. If a rule you stated globally is being ignored by a
handful of tiles, read their subjects before rewriting the prompt again.

**The reference pack is the style.** Once the probe tiles are ones you'd ship, freeze four of them, exactly as the localizing guide describes: unrelated to each other (a person, an action, an object, something abstract), at 256 px. For a new style all four must come from your probe; none of the base's should survive. Four small references hold a style better than one large one, which the model copies instead.

## 5. Choose the quality

**Quality is per style, and it is the main cost lever.** Output tokens are most
of a drawing's price: 1,449 at `medium` on sunburst (1,756 on gpt-image-2), and
196 at `low` on gpt-image-2. Your set starts with its base's default. Whether a style survives `low` has to be reviewed,
not assumed, and has not been re-reviewed on sunburst. On a side-by-side review
of the same words on gpt-image-2 (2026-10-10), **Classic** lost little — 3 of 47 tiles failed, all fine
detail (teeth, a pizza's edge, a metallic shine) — so flat styles draw at
`low` and the rejects are redrawn with `--quality medium`. **Playful 3D**
failed 9 of 45: skin, gradients, cloth drape and liquid are what `low` throws
away, and they are the style. It draws at `medium`. The app always draws at `medium`, because a word added there
has no reviewer.

**You say:**

> Draw twenty of the probe keys at low and at medium, side by side on one review page. I'll decide which quality the full run uses.

Then the full run, review and shipping are the localizing guide's steps 6–8, with every tile selected. Draw the **whole** style with the final prompt and pack, including tiles from the probe rounds: a style drawn across three prompt revisions is not one style.

**Variants.** A style may want variants. Classic has three skin tones, and the CVI case above wants seven presentations. Each presentation is its own set, derived from the same base, with its own prompt and pack. Skin-tone variants are built from a finished set by `build_tone_variants.py`.

---

## Worked example: a CVI style on High Contrast

*Illustrative.* The spec below shows the shape of one; the clinical content comes from the vision specialist, not from us.

1. **Spec.**
    > **You say:** Here's what [the specialist] and I agreed for one presentation: a single subject in one saturated colour, red where the word allows, on solid black. Subject fills about 70% of the square. No outlines inside the shape, no second object, no shading, no texture. A tile fails if there's more than one shape or any second colour. Write it up as our spec and start the log.
2. **Base and set.**
    > **You say:** Make a set called cvi_red from High Contrast, dry run first.

    Claude runs `derive_set.py --base high_contrast_v2 --set cvi_red`. The set keeps High Contrast's black plate and its 34 subjects for a dark field.
3. **Prompt.**
    > **You say:** Replace the whole style prompt with one written from our spec. Show me first.
4. **Every tile.**
    > **You say:** Open the tile picker.

    ✋ Clear the filters, press **Select visible**, and export.
    > **You say:** Import it and tell me the cost at low and at medium.
5. **Probe and measure.**
    > **You say:** Add an analyzer profile for cvi_red: black background, one component, one hue, subject at about 70%. Calibrate it on High Contrast, then probe `i`, `you`, `want`, `pool`, `next_page`, `hurt`, `toilet`, `home` and `apple`, and measure.

    ✋ Look with the specialist. Repeat, one change a round, until the probe passes both the script and your eyes. Freeze a pack from it.
6. **Run, review and ship,** as in the localizing guide: draw everything, review every tile, promote, sync and run it on an iPad.
7. **The next presentation.**
    > **You say:** Make cvi_yellow from High Contrast the same way, with our cvi_red log as the starting point.

---

## What transfers

The specific failures were ours. These are not:

1. **Naming the use case in a style prompt poisons it.** The model draws the
   domain, not in the style.
2. **Subject text beats style text.** A color named in a subject overrides a
   global rule about color, every time.
3. **Calibrate against known-good work first.** An analyzer that flags a style you
   already shipped is measuring the wrong contract.
4. **A probe set should be adversarial.** Hard keys, chosen to break things.
5. **Diff every round.** Count regressions, not just fixes.
6. **Prompt changes for systemic problems, per-key subjects for small closed
   classes.** Using the wrong one wastes a round.
7. **Measurement exists to protect human attention**, not replace it. Nobody
   should review hundreds of tiles that a script could have told you were broken.

## The real record

`docs/imageset-highcontrast-log.md` is the full record of rebuilding High
Contrast: the baseline evidence, four iteration rounds with what changed and
why, the two root-cause bugs, and the final numbers (3/16 clean to 16/17). Read it alongside this
guide — it is the same process with the details left in.

## If you build one

**Tell us.** Open a PR, or just say it exists. A style tuned for a real person,
with the spec that produced it, is more useful to the next family or clinician than anything
we would have guessed at from here.

And say what you need from the distribution side, because that is the half we
are still designing. Whether you want it shipped with the app, hosted on your
own site, given away, or sold, tell us which — the first few real answers will
decide what gets built, and "we merged it for you" is a stopgap rather than
the plan.
