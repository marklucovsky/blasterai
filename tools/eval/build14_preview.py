#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Mark Lucovsky
"""Today's tiles beside the same words drawn the build-14 way, as the board draws them.

The question (Mark, 2026-11-30): can the app move to gpt-image-2.6-sunburst
without re-shooting the shipped sets? A word added after the switch sits on a
board of words drawn by gpt-image-2, so it has to look like it belongs there.

For each word this draws two rows of five tiles — Classic Light, Medium and
Dark, Playful 3D, High Contrast:

* **now** — the shipped HEIC from `claudeBlast/TileImageSets`.
* **build 14** — the word added in the app after the switch, following
  `docs/eval/image-model-switch.md`: Sunburst draws from the set's reference
  pack with the app's own prompt (`TileImageGenerator.referencePrompt`, plus
  the margin paragraph build 14 ports from `generate_by_reference.py`), every
  request `background: opaque`. The two tone steps (Light → Medium → Dark, the
  app's `toneStepPrompt`) edit the previous step and are clamped to white
  (`clampWhite`). Classic and its tones are then cut as
  `TilePhotoProcessor.processArt` cuts them: `TileCutout`, unless its edge
  guard says the cut would take part of the picture, in which case the tile
  stays whole and draws on the card. Words without a person are copied across the
  tones, as the app does after its skin check. Art is stored at 512px, as
  `TilePhotoProcessor` stores it.

Tiles are rendered the way `TileFace` draws a square tile: the Fitzgerald
colour's 55% tint, the art cut out on it (Classic and tones), on a white card
(P3D) or on a black plate on the full colour (HC), the word in a band below.

    python3 tools/eval/build14_preview.py draw --dry-run
    python3 tools/eval/build14_preview.py draw
    python3 tools/eval/build14_preview.py render
"""

import argparse
import base64
import io
import json
import os
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parent.parent.parent
sys.path.insert(0, str(ROOT / "tools"))
from build_tone_variants import post_multipart  # noqa: E402

MODEL = "gpt-image-2.6-sunburst"
EDITS_URL = "https://api.openai.com/v1/images/edits"
# First pass asked Classic for `transparent` and lost white parts of pictures;
# the plan is now opaque everywhere, cut by TileCutout. P3D and HC were drawn
# opaque in the first pass, so they are reused from it.
FIRST_PASS = ROOT / "tools/tile_sets/bakeoff/build14-preview"
OUT = ROOT / "tools/tile_sets/bakeoff/build14-preview-opaque"
CUTOUT = ROOT / "tools/cutout/.build/cutout"
EDGE_GUARD = 0.002  # TileCutout.edgeGuard
RUN_DIR = ROOT / "docs/eval/runs/2026-11-30-build14-preview-opaque"
SHIPPED = ROOT / "claudeBlast/TileImageSets"
PACKS = ROOT / "claudeBlast/Resources/ReferencePacks"
STYLES = json.loads((ROOT / "claudeBlast/Resources/image_styles.json").read_text())

# People and actions (the skin cases), plus objects that must stay untouched.
WORDS = ["mom", "dad", "baby", "teacher", "doctor", "eat", "drink", "jump", "sleep", "help",
         "happy", "sad", "brush_teeth", "read", "play", "apple", "ball", "dog", "car", "house"]
NO_SKIN = {"apple", "ball", "dog", "car", "house"}  # what the app's skin check would say

# (column label, shipped prefix, generation style, tone step or None, layout)
COLUMNS = [
    ("Classic Light", "cls", "classic", None, "cutOut"),
    ("Classic Medium", "clsm", "classic", "medium", "cutOut"),
    ("Classic Dark", "clsmd", "classic", "dark", "cutOut"),
    ("Playful 3D", "p3d", "playful_3d", None, "card"),
    ("High Contrast", "hc", "high_contrast_v2", None, "plate"),
]
# ImageSetCatalog's ToneTarget values (not build_tone_variants.TONES: the app's
# Dark is Fitzpatrick V, 155/100/61).
TONE = {
    "light": ("Light", "Fitzpatrick II–III", "🏻", "light, warm", (240, 180, 130)),
    "medium": ("Medium", "Fitzpatrick IV", "🏽", "moderate Mediterranean or East Asian brown", (191, 143, 104)),
    "dark": ("Dark", "Fitzpatrick V", "🏾", "dark brown, South Asian or Middle Eastern", (155, 100, 61)),
}
PREVIOUS = {"medium": "light", "dark": "medium"}

# ------------------------------------------------------------ prompts (app ports)


def reference_prompt(word: str, word_class: str, style_key: str) -> str:
    """TileImageGenerator.referencePrompt, verbatim."""
    subject = f"{word.replace('_', ' ')} ({word_class})"
    return (
        "The reference images are tiles from one AAC pictogram symbol set. Draw ONE new tile "
        f"for this set showing: {subject}.\n\n"
        "Match the references' drawing style exactly: the same outline weight, the same flat "
        "colors, the same level of simplicity, and people drawn the same way the references draw "
        "them. Keep only what is needed to read the subject — drop small decorative details. "
        "Do not copy any reference's subject into the new tile.\n\n"
        # Build 14 ports this paragraph from generate_by_reference.py:PROMPT.
        "Draw the whole subject inside the frame with a margin of empty background on every "
        "side; nothing is cropped by the edge. Close every shape with its outline, white "
        "shapes (coats, paper, clouds) especially.\n\n"
        f"The set's style, for reference: {STYLES[style_key]}"
    )


def tone_prompt(step: str) -> str:
    """TileImageGenerator.toneStepPrompt, verbatim."""
    label, fitz, emoji, summary, (r, g, b) = TONE[step]
    pl, *_, (pr, pg, pb) = TONE[PREVIOUS[step]]
    origin = f"{pl.lower()} skin (#{pr:02X}{pg:02X}{pb:02X})"
    hexv = f"#{r:02X}{g:02X}{b:02X}"
    return (
        f"The figure currently has {origin}. Darken the skin ONE STEP to {hexv} — RGB red {r}, "
        f"green {g}, blue {b} — a {summary} tone ({label}, {fitz}, the {emoji} emoji modifier).\n\n"
        f"This is a small, controlled step along a skin-tone scale, not a jump. The result must be "
        f"clearly darker than {origin}. Land on {hexv}: blue should be about {round(b / r * 100)}% "
        f"of red and green about {round(g / r * 100)}% of red. A tone with too little blue reads as "
        "orange, rust or terracotta, which is wrong. Keep it soft and slightly desaturated — a "
        f"natural skin tone, not a saturated color. Do not go darker than {hexv}; err lighter if "
        "anything.\n\n"
        "HAIR: if the hair is blond, yellow, golden, light brown, or any pale color, you MUST change "
        "it to dark brown. Pale hair on brown skin is wrong and is the most common mistake made on "
        "this task. Hair that is already dark stays exactly as it is. Keep strong value contrast at "
        "the hairline so it reads clearly against the skin, and never tint hair with the skin color. "
        "This contrast instruction applies to HAIR ONLY.\n\n"
        "Do NOT adjust the contrast, brightness or value of anything else to suit the new skin "
        "tone, and never invert or swap black and white anywhere in the picture. White paper stays "
        "white with black print on it. A black shirt stays black; a white shirt stays white. "
        "Elements next to skin — sleeves, collars, a held object — are the ones most often wrongly "
        "flipped; they must come through untouched.\n\n"
        "Change NOTHING else. Same person, same pose, same facial expression, same hairstyle, same "
        "clothing and identical clothing colors, same objects, same background, same black outlines "
        "at the same weight, same composition. Do not redraw or restyle. Do not recolor clothing, "
        "paper, print, food, bread, wood, sand, or any object — only skin. No text anywhere."
    )

# ------------------------------------------------------------ image helpers


def png_bytes(im: Image.Image) -> bytes:
    buf = io.BytesIO()
    im.save(buf, "PNG")
    return buf.getvalue()


def on_white(im: Image.Image) -> Image.Image:
    im = im.convert("RGBA")
    return Image.alpha_composite(Image.new("RGBA", im.size, (255, 255, 255, 255)), im).convert("RGB")


def clamp_white(im: Image.Image, threshold: int = 244) -> Image.Image:
    a = np.asarray(im.convert("RGB")).copy()
    a[(a >= threshold).all(axis=2)] = 255
    return Image.fromarray(a)


def store(im: Image.Image) -> Image.Image:
    """TilePhotoProcessor keeps art at 512px."""
    return im.resize((512, 512), Image.LANCZOS)


def load_heic(path: Path) -> Image.Image:
    with tempfile.TemporaryDirectory() as d:
        out = Path(d) / "x.png"
        subprocess.run(["sips", "-s", "format", "png", str(path), "--out", str(out)],
                       check=True, capture_output=True)
        return Image.open(out).copy()

# ------------------------------------------------------------ drawing


def word_classes() -> dict[str, str]:
    return {t["key"]: t["wordClass"] for t in json.loads((ROOT / "claudeBlast/Resources/vocabulary.json").read_text())}


def call(fields: dict, files: dict, multi: list | None, key: str, log: list) -> Image.Image:
    for attempt in range(4):
        t = time.monotonic()
        try:
            r = post_multipart(EDITS_URL, {"model": MODEL, "size": "1024x1024", "quality": "medium",
                                           "n": "1", **fields}, files, key, timeout=300,
                               multi_field="image[]" if multi else None, multi=multi)
        except Exception as e:  # retry rate limits, safety flukes, timeouts alike
            print(f"    retry {attempt + 1}: {e}", flush=True)
            time.sleep(3 * 2 ** attempt)
            continue
        u = r.get("usage") or {}
        d = u.get("input_tokens_details") or {}
        log.append({"latency_s": round(time.monotonic() - t, 2), "usage": u,
                    "cost": (d.get("text_tokens", 0) * 5 + d.get("image_tokens", 0) * 8
                             + u.get("output_tokens", 0) * 30) / 1e6})
        return Image.open(io.BytesIO(base64.b64decode(r["data"][0]["b64_json"])))
    raise RuntimeError("gave up after 4 attempts")


def draw_word(word: str, word_class: str, key: str) -> list:
    log: list = []
    for style in ("classic", "playful_3d", "high_contrast_v2"):
        out = OUT / style / f"{word}.png"
        first = FIRST_PASS / style / f"{word}.png"
        if not out.exists() and style != "classic" and first.exists():
            out.parent.mkdir(parents=True, exist_ok=True)
            out.write_bytes(first.read_bytes())
        if out.exists():
            continue
        background = "opaque"
        refs = [(p.name, p.read_bytes()) for p in sorted(PACKS.glob(f"refpack_{style}__*.png"))]
        im = call({"prompt": reference_prompt(word, word_class, style), "background": background},
                  {}, refs, key, log)
        out.parent.mkdir(parents=True, exist_ok=True)
        (im if style == "classic" else im.convert("RGB")).save(out)
        print(f"  {word:12s} {style:17s} {log[-1]['latency_s']}s  mode {im.mode}", flush=True)

    base = Image.open(OUT / "classic" / f"{word}.png")
    previous = base
    for step in ("medium", "dark"):
        out = OUT / f"classic_{step}" / f"{word}.png"
        out.parent.mkdir(parents=True, exist_ok=True)
        if out.exists():
            previous = Image.open(out)
            continue
        if word in NO_SKIN:
            base.save(out)  # the app copies a picture with no person across the tones
            previous = base
            continue
        src = on_white(previous)  # opaque already; on_white just guarantees it
        toned = call({"prompt": tone_prompt(step), "background": "opaque"},
                     {"image": ("image.png", png_bytes(src))}, None, key, log)
        result = clamp_white(toned)  # TileImageGenerator.transform
        result.save(out)
        previous = result
        print(f"  {word:12s} tone {step:12s} {log[-1]['latency_s']}s", flush=True)
    return log


def draw(args) -> None:
    classes = word_classes()
    calls = sum(1 + (0 if w in NO_SKIN else 2) for w in WORDS)  # P3D/HC reused
    print(f"{len(WORDS)} words, {calls} requests on {MODEL}, ≈ ${calls * 0.054:.2f}")
    if args.dry_run:
        print(reference_prompt("mom", classes["mom"], "classic")[:300])
        print(tone_prompt("dark")[:300])
        return
    key = os.environ.get("OPENAI_API_KEY", "").strip() or sys.exit("OPENAI_API_KEY not set")
    RUN_DIR.mkdir(parents=True, exist_ok=True)
    with ThreadPoolExecutor(args.workers) as pool:
        logs = list(pool.map(lambda w: (w, draw_word(w, classes[w], key)), WORDS))
    with (RUN_DIR / "calls.jsonl").open("a") as f:
        for w, log in logs:
            for rec in log:
                f.write(json.dumps({"word": w, **rec}) + "\n")
    spent = sum(r["cost"] for _, log in logs for r in log)
    lat = [r["latency_s"] for _, log in logs for r in log]
    print(f"done: {len(lat)} calls, ${spent:.2f}, latency p50 {np.median(lat) if lat else 0:.1f}s")

# ------------------------------------------------------------ rendering (TileFace, square)

FITZGERALD = {  # TileColorResolver.fitzgerald
    "pronoun": (0.98, 0.80, 0.20), "verb": (0.30, 0.72, 0.35), "adjective": (0.36, 0.70, 0.96),
    "noun": (0.96, 0.60, 0.16), "question": (0.62, 0.40, 0.82), "negation": (0.90, 0.29, 0.27),
    "social": (0.95, 0.55, 0.72), "interjection": (0.95, 0.55, 0.72),
}


def part_of_speech() -> dict[str, str]:
    by_word = {}
    for pos, words in json.loads((ROOT / "claudeBlast/Resources/parts_of_speech.json").read_text()).items():
        if isinstance(words, list):
            for w in words:
                by_word[w] = pos
    classes = {c["name"]: c.get("partOfSpeech")
               for c in json.loads((ROOT / "claudeBlast/Resources/word_classes.json").read_text())["classes"]}
    wc = word_classes()
    return {w: by_word.get(w) or classes.get(wc[w]) or "noun" for w in WORDS}


def rgb(c) -> tuple:
    return tuple(round(x * 255) for x in c)


def tint(c, mix=0.55) -> tuple:
    return rgb(tuple(x + (1 - x) * mix for x in c))


def label_ink(c) -> tuple:
    return (0, 0, 0) if 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2] >= 0.5 else (255, 255, 255)


def font(size: int) -> ImageFont.FreeTypeFont:
    for f in ("/System/Library/Fonts/SFNS.ttf", "/System/Library/Fonts/HelveticaNeue.ttc"):
        if Path(f).exists():
            return ImageFont.truetype(f, size)
    return ImageFont.load_default()


S = 2                      # pixels per point
SIDE = 104 * S             # a 10×6 iPad tile is about 104pt
BAND = 16 * S              # squareLabelHeight(11): ceil(13.1) + 2
MARGIN = 4 * S
ART = SIDE - BAND - MARGIN


def tile(art: Image.Image | None, word: str, accent, layout: str) -> Image.Image:
    ground = rgb(accent) if layout == "plate" else tint(accent)
    t = Image.new("RGBA", (SIDE, SIDE), ground + (255,))
    x0 = (SIDE - ART) // 2
    if art is not None:
        a = art.convert("RGBA").resize((ART, ART), Image.LANCZOS)
        if layout == "cutOut" and a.getchannel("A").getextrema()[0] < 250:
            t.alpha_composite(a, (x0, MARGIN))
        elif layout in ("card", "cutOut"):  # an uncut Classic picture falls back to the card
            shadow = Image.new("RGBA", t.size, (0, 0, 0, 0))
            ImageDraw.Draw(shadow).rectangle([x0, MARGIN + 3 * S, x0 + ART, MARGIN + ART + 3 * S],
                                             fill=(0, 0, 0, 70))
            t.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(3.5 * S)))
            card = Image.new("RGBA", (ART, ART), (255, 255, 255, 255))
            card.alpha_composite(a)
            t.alpha_composite(card, (x0, MARGIN))
        else:  # plate: black, 1.5pt white frame
            p = Image.new("RGBA", (ART, ART), (255, 255, 255, 255))
            inner = round(1.5 * S)
            black = Image.new("RGBA", (ART - 2 * inner, ART - 2 * inner), (0, 0, 0, 255))
            pic = a.resize(black.size, Image.LANCZOS)
            black.alpha_composite(pic)
            p.paste(black, (inner, inner))
            t.alpha_composite(p, (x0, MARGIN))
    d = ImageDraw.Draw(t)
    ink = label_ink(accent) if layout == "plate" else (26, 26, 26)
    f = font(11 * S)
    text = word.replace("_", " ")
    w = d.textlength(text, font=f)
    d.text(((SIDE - w) / 2, MARGIN + ART + (BAND - 11 * S) / 2 - S), text, font=f, fill=ink)
    mask = Image.new("L", t.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, SIDE - 1, SIDE - 1], radius=6 * S, fill=255)
    out = Image.new("RGBA", t.size, (0, 0, 0, 0))
    out.paste(t, (0, 0), mask)
    return out


# Fit to frame: the margin paragraph keeps the model from cropping, at the cost
# of a picture a little smaller than the shipped Classic (85% of the tile against
# 87%). Cropping to the picture's own bounds and scaling it back up gets the size
# back with no model involved, and cannot cut anything off: the box holds every
# non-white pixel. FIT is the picture's longer side as a share of the tile.
FIT = 0.90
INK = 235  # a pixel whose darkest channel is below this is picture, not ground


def fit_to_frame(im: Image.Image, fit: float = FIT) -> Image.Image:
    rgb = im.convert("RGB")
    a = np.asarray(rgb)
    ys, xs = np.nonzero(a.min(axis=2) < INK)
    if len(ys) == 0:
        return rgb
    box = (xs.min(), ys.min(), xs.max() + 1, ys.max() + 1)
    w, h = box[2] - box[0], box[3] - box[1]
    side = rgb.width
    scale = fit * side / max(w, h)
    if scale <= 1.0:  # already this big; never shrink a picture
        return rgb
    pic = rgb.crop(box).resize((round(w * scale), round(h * scale)), Image.LANCZOS)
    out = Image.new("RGB", (side, side), (255, 255, 255))
    out.paste(pic, ((side - pic.width) // 2, (side - pic.height) // 2))
    return out


def process_art(im: Image.Image) -> tuple[Image.Image, bool]:
    """TilePhotoProcessor.processArt for a cut set: propose, and cut only when the
    edge cut stays off the picture; otherwise keep it whole (it draws on the card)."""
    with tempfile.TemporaryDirectory() as d:
        src, dst = Path(d) / "in.png", Path(d) / "out.png"
        im.convert("RGB").save(src)
        found = json.loads(subprocess.run([str(CUTOUT), "--propose", str(src)], check=True,
                                          capture_output=True, text=True).stdout)
        if found["edgeOnSubject"] > EDGE_GUARD:
            return im.convert("RGB"), False
        subprocess.run([str(CUTOUT), str(src), str(dst)], check=True, capture_output=True)
        return Image.open(dst).copy(), True


def render(args) -> None:
    pos = part_of_speech()
    gap, left, head = 2 * S, 150, 40
    pages = [WORDS[i:i + args.per_page] for i in range(0, len(WORDS), args.per_page)]
    uncut: list[str] = []
    RUN_DIR.mkdir(parents=True, exist_ok=True)
    for n, words in enumerate(pages, 1):
        row_h = SIDE + gap
        word_h = 2 * row_h + 14
        sheet = Image.new("RGB", (left + len(COLUMNS) * (SIDE + gap), head + len(words) * word_h),
                          (245, 245, 247))
        d = ImageDraw.Draw(sheet)
        for c, (title, *_rest) in enumerate(COLUMNS):
            d.text((left + c * (SIDE + gap) + 6, 12), title, font=font(20), fill=(40, 40, 40))
        for r, word in enumerate(words):
            accent = FITZGERALD.get(pos[word], FITZGERALD["noun"])
            y = head + r * word_h
            d.text((8, y + SIDE // 2 - 20), word.replace("_", " "), font=font(22), fill=(0, 0, 0))
            d.text((8, y + SIDE // 2 + 8), "now", font=font(18), fill=(110, 110, 110))
            d.text((8, y + row_h + SIDE // 2 - 6), "build 14", font=font(18), fill=(0, 90, 200))
            for c, (_, prefix, style, step, layout) in enumerate(COLUMNS):
                x = left + c * (SIDE + gap)
                now = SHIPPED / f"{prefix}_{word}.heic"
                t = tile(load_heic(now) if now.exists() else None, word, accent, layout)
                sheet.paste(t, (x, y), t)
                new = OUT / (style if step is None else f"classic_{step}") / f"{word}.png"
                im = store(Image.open(new)) if new.exists() else None
                if im is not None and layout == "cutOut":
                    if args.fit:
                        im = fit_to_frame(im, args.fit)
                    im, cut = process_art(im)
                    if not cut:
                        uncut.append(f"{word} {prefix}")
                t = tile(im, word, accent, layout)
                sheet.paste(t, (x, y + row_h), t)
        out = RUN_DIR / f"{args.out_name}_{n}.jpg"
        sheet.save(out, quality=88)
        print(out)
    print(f"left uncut by the edge guard (drawn on the card): {uncut or 'none'}")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("step", choices=["draw", "render"])
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--workers", type=int, default=5)
    ap.add_argument("--per-page", type=int, default=7)
    ap.add_argument("--fit", type=float, default=0,
                    help="fit Classic-family art to this share of the tile before cutting (0 = off)")
    ap.add_argument("--out-name", default="preview", help="page file prefix")
    args = ap.parse_args()
    {"draw": draw, "render": render}[args.step](args)


if __name__ == "__main__":
    main()
