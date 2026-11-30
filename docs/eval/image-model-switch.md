<!-- SPDX-License-Identifier: Apache-2.0 -->
# Image model switch: gpt-image-2 → GPT-Image-2.6

Session 21, 2026-11-30. gpt-image-2 shuts off **2027-02-10**; OpenAI names
`gpt-image-2.6-sunburst` and `gpt-image-2.6-flare` as its replacements. This is
the bake-off behind the choice. Run archive:
`docs/eval/runs/2026-11-30-image-models/` (`summary.md`, contact sheets,
`results.jsonl`, `judge.jsonl`). Tool: `tools/eval/probe_image_models.py`.

## What was run

The app's own path for every model: the style's reference pack sent to
`/v1/images/edits`, the reference prompt from `generate_by_reference.py`,
medium quality, 1024². One drawing per cell.

- **Draw:** 12 words × 3 styles (Classic, Playful 3D, High Contrast) × 3 models.
  Nine shipped words, picked for how tiles fail (mom, doctor, eat, jump,
  scissors, pizza, help, family, brush_teeth). Three new words (calculator,
  anxious, what_happened).
- **Tone step:** the shipped Classic tile edited to Medium (`chain_prompt`) on 7
  person tiles × 3 models.
- **Judge:** gpt-6.1-sol, in two passes. First it sees a tile blind and picks its
  word from 35 (the bench plus near misses). Then it is told the word, and rates
  clarity and style match against the pack (1–5). The shipped masters are judged
  the same way as the bar to beat.
- **Pixels:** the background at the border, anything touching the edge, outline
  weight, and the colour histogram against the shipped master. For tone: the
  skin's distance from the target, and whether the lines and background moved.

Spend: **$10.13** ($7.70 main run, $0.86 opaque check, $1.40 transparency checks, $0.17 smoke, judging
included).

## Results

### Performance (40 requests per model, no refusals)

| model | latency p50 | p90 | output tokens | $/tile |
|---|---|---|---|---|
| gpt-image-2 | 26.3 s | 29.0 s | 1,756 | $0.063 |
| **Sunburst** | 14.9 s | 17.4 s | 1,449 | $0.054 |
| **Flare** | **6.8 s** | **7.8 s** | 1,449 | $0.054 |

All three charge the same per token (text $5, image input $8, image output
$30 per 1M). Both 2.6 models are cheaper per tile because each image comes back
in 1,449 output tokens instead of 1,756. Flare is about **4× faster** than
gpt-image-2, and Sunburst about 2× faster. One gpt-image-2 tone call took 92 s.

### Accuracy and style (drawing)

| style | model | blind ID | clarity | style |
|---|---|---|---|---|
| Classic | shipped | 8/9 | 4.78 | 4.11 |
| | gpt-image-2 | 11/12 | 4.33 | 4.17 |
| | Sunburst | 10/12 | 4.50 | 4.25 |
| | Flare | 10/12 | 4.50 | 4.25 |
| Playful 3D | shipped | 8/9 | 4.67 | 5.00 |
| | gpt-image-2 | 10/12 | 4.58 | 5.00 |
| | Sunburst | 10/12 | 4.58 | 4.92 |
| | Flare | 11/12 | 4.58 | 4.92 |
| High Contrast | shipped | 8/9 | 4.56 | 3.78 |
| | gpt-image-2 | 10/12 | 4.58 | 4.67 |
| | Sunburst | 11/12 | 4.50 | 4.50 |
| | Flare | 10/12 | 4.50 | 4.58 |

**The judge can't separate the three.** Every blind miss is shared across the
models, and the shipped tiles miss the same way:

- `eat` read as "pizza": each draws a child biting pizza, as the shipped tile does.
- `what_happened` read as "what" or "confused": a shrug with a puzzled face. This
  is a subject problem, not a model problem.

By eye (`sheet_classic.jpg`):

- **Classic:** the 2.6 models draw a bolder outline and a bigger subject. That is
  closer to the shipped Classic than gpt-image-2, whose figures come out
  thin-lined and small (family, doctor).
- **Colours are more saturated on 2.6** (pure red shirts). That accounts for the
  larger histogram distance to the master: 0.49–0.52, against 0.38 for
  gpt-image-2.
- **Playful 3D:** all three hold the clay style. Sunburst added a baby to `mom`
  and drew `doctor` as a woman. Both are fine, but it takes more liberties with
  the subject.
- Sunburst put a `?` speech bubble on `what_happened`, and the judge flagged it
  as text.

### The background: 2.6 goes transparent unless told otherwise

> **Superseded by the build-14 preview below.** At 20 words, Sunburst's
> transparency also removed white parts of pictures, so the switch asks for
> `opaque` everywhere and keeps `TileCutout`.

Left at its default (`background: auto`), **both 2.6 models return RGBA with a
transparent background** for the flat styles. In Classic and HC, 41–76% of each
tile is transparent. HC loses its black plate. Playful 3D and the tone edits
come back opaque.

Sending **`background: "opaque"`** gives back exactly what we have today: a
white ground for Classic and a black plate for HC (checked on 16 tiles). So the
switch can keep `TileCutout` and the rest of the pipeline as they are.

#### Native transparency vs `TileCutout` (Classic, 24 tiles, no spend)

Each transparent 2.6 tile was flattened onto white, then cut with the app's own
`TileCutout` (`tools/cutout`), and the two masks were compared
(`sheet_alpha_vs_cutout.jpg`):

- **The ground at the edge matches.** Native alpha and our edge cut agree to
  within 0.15% of pixels on every tile.
- **There is no white fringe.** None of the native semi-transparent edge
  pixels are light, so nothing halos on a tint.
- **Native alpha also clears the enclosed holes, and only the holes.** The
  scissor loops (3.4% of the tile), the gap between the arms in `help` (5.5%),
  and the white between arm and body in `eat`, `brush_teeth` and `family` are
  all cleared. The white parts of the pictures stay: coats, teeth, eye whites,
  toothpaste.

Our cut can't clear those holes on its own. In pixels, enclosed white looks
the same as a white pillow, so `TileCutout` cuts a hole only at a point a
person has listed. Art made in the app has no reviewer, so today it ships with
white patches inside it on a coloured tile. `processArt` also stores a tile
uncut and framed when the edge cut would take part of the picture, such as a
white coat with an open outline. Native alpha removes that failure as well.

So for **Classic and its tone sets** (the sets `cutsArt` covers), 2.6 does the
cutout better than we can afterwards, and automatically.

#### Follow-up checks ($1.40; runs `2026-11-30-transparent`, `-tone-alpha-*`)

- **Asking for `background: "transparent"` explicitly is reliable.** Flare
  returned 12 of 12 Classic tiles transparent. The extra holes cleared match
  the `auto` run (scissors 3.9%, help 5.2%), and there is no white fringe. On
  `jump` a few light semi-transparent edge pixels show up; they belong to its
  white shoes.
- **Toning a transparent tile breaks it** (`sheet_tone_on_transparent.jpg`).
  The edit sees the black hidden under the transparent pixels:
  - asked for `transparent`, it returns a dark, noisy halo around the figure
    (mom, eat, doctor), with partial alpha;
  - on `auto`, it returns an opaque tile with a dark background.

  Either way, a tone edit must never be sent a transparent image.
- **Reusing the base tile's mask works instead.** Flatten the Classic tile onto
  white, tone it opaque (as today), then give the toned tile the base tile's
  alpha. This holds because a tone edit doesn't move the drawing: on every
  Sunburst edit, 98.8–100% of the base outlines sit within 2 px (at 1024 px) of
  an outline in the toned tile. The mask is free, it keeps the holes, and it
  needs neither Vision nor a cut.

**Playful 3D** comes back opaque on `auto`, and it ships uncut on its white
card. **High Contrast** is deliberately not cut: its white figures sit on
black. Both should stay opaque.

### Tone step (Classic → Medium, target #BF8F68), 7 tiles

| model | skin error mean | max | lines moved (max) | latency p50 |
|---|---|---|---|---|
| gpt-image-2 | 14.4 | 22.7 | 4.5 | 28.1 s |
| **Sunburst** | **10.1** | **14.2** | 2.8 | 15.6 s |
| Flare | 22.4 | 29.6 | 1.6 | 6.7 s |

Skin error is the RGB distance from the target. Sunburst lands closest to the
target on every tile but one (help). Flare undershoots: its skin is lighter and
more orange (`sheet_tone_medium.jpg`). All three leave the composition, the
hair and the black lines alone. gpt-image-2 also greys the background
slightly, which is why the app clamps it to white.

## Decision (Mark, 2026-11-30)

**One model for every image job: `gpt-image-2.6-sunburst`.**

Flare draws about twice as fast (7 s against 15 s). Sunburst gets skin tones
much closer to the target (mean error 10 against 22), and they are equal on
everything else. Splitting the jobs would have saved about 8 s per new word.

One model was chosen because two models can be deprecated on different dates.
Each deprecation means another bake-off and another switch, and every gifted
key's allow-list has to change with it. With one model there is one date, one
evaluation and one line in `ModelID`.

Sunburst is still twice as fast as gpt-image-2, and 14% cheaper per tile. A new
word with two skin tones takes about 45 s, against about 80 s today. It does
take more liberties with a subject (a baby added to Playful 3D's `mom`), so
watch for that in review.

### Build-14 preview: does new art sit beside the shipped sets? (2026-11-30, $4.82)

Twenty words, each in two rows of tiles drawn as the board draws them: today's
shipped art, then the same word added the build-14 way on Sunburst, in Classic
Light, Medium and Dark, Playful 3D and High Contrast. The pages are
`runs/2026-11-30-build14-preview/preview_*.jpg`, made with
`tools/eval/build14_preview.py`.

- **Style continuity holds in all five columns.** Classic outline weight, flat
  colour, faces and proportions match the shipped tiles. The tone chain lands on
  the same Medium and Dark as the shipped tones. Playful 3D's clay children and
  High Contrast's white-on-black read as the same sets. **No re-shoot is
  needed:** a word added after the switch belongs on today's board.
- **Subjects drift, but the style doesn't.** `ball` became a soccer ball, `dog`
  stands side-on, `eat` uses a spoon and High Contrast's `apple` lost its red.
  That only matters for new words; shipped art is untouched.
- Reds are a little more saturated than the shipped Classic.
- **Classic is sometimes cropped at the bottom.** `doctor`'s open coat runs off
  the frame, as do `sleep`'s blanket and the busts. The app's
  `referencePrompt` lacks the margin and closed-outline paragraph that
  `generate_by_reference.py`'s `PROMPT` has. Port it.

**Asking for transparency damaged 5 of 20 Classic tiles**
(`model_alpha_vs_our_cut.jpg`). Sunburst cleared white parts of the picture,
not just holes:

- the doctor's coat;
- the ball's white panels (26% of the tile);
- the happy child's teeth;
- the top of the water glass;
- the apple's shine, which came back as a semi-transparent red smudge whose
  colour underneath is garbage, so no later cut can repair it.

The Flare check (12 tiles) and the `auto` runs showed only real holes being
cleared. At 20 words on Sunburst the failure is common, and it changes what the
picture says. Our edge cut never removes a white part of a picture. Its worst
case is a white patch inside a hole, which still reads as part of the picture.

### Build-14 preview, corrected pipeline ($2.68)

Classic and its tones were redrawn the way build 14 will draw them:
- `opaque` on every request;
- the margin paragraph added to the app's prompt;
- each tone step an edit of the step before it, clamped to white;
- each tile cut as `processArt` cuts it, with `TileCutout` and its edge guard.

Playful 3D and High Contrast were reused from the first pass, which already
drew them opaque. The pages are `runs/2026-11-30-build14-preview-opaque/`.

- **Every white part survives.** That covers the doctor's coat, the ball's
  panels, the teeth and the glass, and the apple has its shine back.
- **All 60 Classic-family tiles cut cleanly.** None tripped the edge guard and
  fell back to the card.
- **Nothing is cropped at the edge any more.** The cost is that subjects sit a
  little smaller than in the shipped Classic (`sad`, `brush_teeth`, `doctor`).
- **Tones step evenly from Light to Medium to Dark,** like the shipped tones.
- **Still true:** subjects drift for new words (`ball` is a soccer ball, `play`
  kicks it), reds are a little brighter, and High Contrast's `apple` is all
  white. A white patch stays inside the held glass in `drink`, the known
  limit of an edge-only cut.

### The switch (revised after the preview)

- **Model:** `ModelID.image` → `gpt-image-2.6-sunburst`. This covers drawing,
  tone and refine. Add its rates to `ModelPricing`: the same per-token prices as
  gpt-image-2.
- **`background: "opaque"` on every request, every set.** Keep `TileCutout` and
  the tone chain exactly as they are today. Native transparency is not adopted.
  It could be reconsidered as a reviewed, tools-only aid (offered holes for a
  person to accept), never as unreviewed in-app art.
- **Fit to frame at 90%** (Mark, 2026-11-30), for Classic and its tones,
  before the cut. Crop to the picture's own bounds (every pixel darker than 235
  in some channel), scale up until the longer side is 90% of the tile, and
  centre it. Never shrink. On the preview the subject span went from 85% to 90%
  (shipped Classic averages 87%), and all 60 tiles still cut cleanly. Pages:
  `runs/2026-11-30-build14-preview-opaque/fit90_*.jpg`.

  Head-and-shoulders words still read smaller than the shipped close-ups,
  which run off the bottom edge. That is composition, not size, and it is
  accepted.
- **Prompt:** port the margin and closed-outline paragraph from
  `generate_by_reference.py:PROMPT` into `TileImageGenerator.referencePrompt`,
  so the two match again.
- **Refine** (`TileImageGenerator.edit`) wasn't measured. Spot-check it on a
  device.
- **Tools:** `generate_by_reference.py`, `build_tone_variants.py` and the
  renderers move to Sunburst, opaque.

## Limits

- **One drawing per cell, 12 words per style.** Small differences like 10/12 vs
  11/12 are noise.
- **The judge rates almost everything 4–5**, shipped tiles included. It catches
  real misses (wrong word, text in the tile, cropping) but can't rank style. The
  contact sheets are the style evidence, and Mark is the style judge.
- **Latency was measured on one afternoon,** with 6 requests in flight and the
  models interleaved.
- **Only the Medium tone step was measured.** Medium-Dark and Dark weren't.
