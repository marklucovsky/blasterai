#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Mark Lucovsky
"""Bake-off: the same tiles drawn by each image model, measured three ways.

gpt-image-2 shuts off 2027-02-10; OpenAI names gpt-image-2.6-sunburst and
gpt-image-2.6-flare as replacements. This draws one bench of words per style on
every model through the app's own path (the set's reference pack sent to
/v1/images/edits at medium quality), plus a skin-tone step, then measures:

* **Performance** — wall-clock latency of each successful request, retries,
  safety refusals, and tokens → dollars from the response's `usage`.
* **Accuracy** — a vision judge (gpt-6.1-sol) is shown each tile *blind* and
  picks the word it shows from the bench plus distractors; a second call is told
  the intended word and rates how clearly the tile shows it (1–5) and how well it
  matches the reference pack's style (1–5). The shipped masters are judged too,
  as the calibration line: a model is "as good as what ships", not "4.2".
* **Style and cutout, by pixel** — white ground at the border (TileCutout cuts
  the tile off it), margin to the edge, outline weight, saturation, and colour-
  histogram distance to the shipped master, where one exists.

Images land in tools/tile_sets/bakeoff/<run>/ (gitignored); results.jsonl and
summary.md in docs/eval/runs/<run>/.

    python3 tools/eval/probe_image_models.py draw  --run 2026-11-30-image-models --dry-run
    python3 tools/eval/probe_image_models.py draw  --run 2026-11-30-image-models --smoke
    python3 tools/eval/probe_image_models.py draw  --run 2026-11-30-image-models
    python3 tools/eval/probe_image_models.py judge --run 2026-11-30-image-models
    python3 tools/eval/probe_image_models.py report --run 2026-11-30-image-models
    python3 tools/eval/probe_image_models.py sheets --run 2026-11-30-image-models
"""

import argparse
import base64
import io
import json
import os
import random
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from urllib.error import HTTPError

import numpy as np
from PIL import Image

TOOLS = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(TOOLS))
sys.path.insert(0, str(TOOLS / "eval"))
from build_tone_variants import TONES, QuotaExhausted, chain_prompt, post_multipart  # noqa: E402
from generate_by_reference import (EDITS_URL, PACKS, PROMPT, STYLES_FILE,  # noqa: E402
                                   load_subjects, provenance_file)
from generate_sets import strip_clay_words  # noqa: E402
import client  # noqa: E402
import models as chat_models  # noqa: E402

MODELS = ["gpt-image-2", "gpt-image-2.6-sunburst", "gpt-image-2.6-flare"]
STYLES = ["classic", "playful_3d", "high_contrast_v2"]
QUALITY = "medium"          # what the app sends (TileImageGenerator.quality)

# $/1M tokens: text input, image input, image output. All three priced alike on
# developers.openai.com/api/docs/pricing (2026-11-30), so cost differences are
# token counts — which is why they are measured, not assumed.
RATES = {m: (5.00, 8.00, 30.00) for m in MODELS}

# Shipped words, chosen for the ways tiles fail: a person, a white coat (the
# cutout eats unclosed white), an action with food, motion, a metal object, fine
# food detail, an abstract two-person idea, a group (small faces), fine teeth.
EXISTING = ["mom", "doctor", "eat", "jump", "scissors", "pizza", "help", "family", "brush_teeth"]
# Words session 21 has to draw anyway; no master, so accuracy only.
NEW = {
    "calculator": "a simple pocket calculator with a display and number buttons",
    "anxious": "a child looking anxious and worried, hands together, eyebrows raised",
    "what_happened": "a child with a puzzled face and palms turned up, asking what happened",
}
BENCH = EXISTING + list(NEW)
# Tone step on the shipped Classic tile: same input for every model.
TONE_KEYS = ["mom", "family", "eat", "doctor", "help", "jump", "brush_teeth"]
TONE_TARGET = "medium"
# Blind-ID distractors: near neighbours of the bench words, so a vague tile has
# somewhere wrong to go.
DISTRACTORS = ["dad", "nurse", "friends", "drink", "run", "dance", "cut", "cake", "sandwich",
               "hug", "give", "toothbrush", "smile", "phone", "computer", "numbers", "sad",
               "scared", "confused", "what", "where", "sick", "tired"]
JUDGE = "gpt-6.1-sol"

IMAGES = TOOLS / "tile_sets" / "bakeoff"
RUNS = TOOLS.parent / "docs" / "eval" / "runs"


# ---------------------------------------------------------------- drawing

def jobs(args) -> list[dict]:
    out = []
    styles = ["classic"] if args.smoke else (args.styles or STYLES)
    words = ["doctor"] if args.smoke else (args.words or BENCH)
    models = args.models or MODELS
    for style in [] if getattr(args, "no_draw", False) else styles:
        for key in words:
            for model in models:
                out.append({"kind": "draw", "style": style, "key": key, "model": model})
    if not args.smoke and not args.no_tone:
        for key in [k for k in TONE_KEYS if not args.words or k in args.words]:
            for model in models:
                out.append({"kind": "tone", "style": "classic", "key": key, "model": model})
    return out


def image_path(run: str, j: dict) -> Path:
    tag = j["style"] if j["kind"] == "draw" else f"tone_{TONE_TARGET}"
    return IMAGES / run / j["model"] / tag / f"{j['key']}.png"


def subject_for(style: str, key: str, cache: dict) -> str:
    if key in NEW:
        return NEW[key]
    if style not in cache:
        cache[style] = load_subjects(provenance_file(style), None)
    s = cache[style][key]
    return s if style == "playful_3d" else strip_clay_words(s)


def request(j: dict, api_key: str, cache: dict, background: str | None = None,
            tone_source: Path | None = None) -> tuple[dict, float]:
    """One attempt. Returns (response, seconds)."""
    if j["kind"] == "draw":
        style = json.loads(STYLES_FILE.read_text())[j["style"]]
        prompt = PROMPT.format(subject=subject_for(j["style"], j["key"], cache), style=style)
        refs = [(p.name, p.read_bytes()) for p in sorted(PACKS.glob(f"refpack_{j['style']}__*.png"))]
        files, multi = {}, refs
    else:
        prompt = chain_prompt(None, TONE_TARGET)
        # The shipped (opaque) Classic tile, or `--tone-source`: e.g. a 2.6 run's
        # transparent Classic tiles, to see whether a tone edit keeps the alpha.
        src = (tone_source or TOOLS / "tile_sets" / "classic") / f"{j['key']}.png"
        files, multi = {"image": (src.name, src.read_bytes())}, None
    fields = {"model": j["model"], "prompt": prompt, "size": "1024x1024",
              "quality": QUALITY, "n": "1"}
    if background:  # transparent | opaque | auto; unset = the model's default
        fields["background"] = background
    t = time.monotonic()
    r = post_multipart(EDITS_URL, fields, files, api_key, timeout=300,
                       multi_field="image[]" if multi else None, multi=multi)
    return r, time.monotonic() - t


def cost(model: str, usage: dict) -> float:
    text_in, image_in, out = RATES[model]
    d = usage.get("input_tokens_details") or {}
    return (d.get("text_tokens", 0) * text_in + d.get("image_tokens", 0) * image_in
            + usage.get("output_tokens", 0) * out) / 1e6


def draw(args) -> None:
    todo = jobs(args)
    results = RUNS / args.run / "results.jsonl"
    done = set()
    if results.exists():
        for line in results.read_text().splitlines():
            r = json.loads(line)
            if r.get("ok"):
                done.add((r["kind"], r["style"], r["key"], r["model"]))
    todo = [j for j in todo if (j["kind"], j["style"], j["key"], j["model"]) not in done]
    print(f"{len(todo)} requests ({len(done)} already done), ≈ ${len(todo) * 0.07:.2f}")
    if args.dry_run or not todo:
        return
    api_key = os.environ.get("OPENAI_API_KEY", "").strip() or sys.exit("OPENAI_API_KEY not set")
    results.parent.mkdir(parents=True, exist_ok=True)
    # Interleave models so time-of-day load and rate limits fall on all three alike.
    random.Random(21).shuffle(todo)
    lock, cache, stop = threading.Lock(), {}, threading.Event()

    def one(j: dict) -> None:
        rec = dict(j, attempts=0, refusals=0, ok=False)
        for attempt in range(4):
            if stop.is_set():
                return
            rec["attempts"] = attempt + 1
            try:
                r, secs = request(j, api_key, cache, args.background, args.tone_source)
            except QuotaExhausted:
                stop.set()
                print("out of credits — stopping")
                return
            except HTTPError as e:
                body = e.read().decode(errors="replace") if hasattr(e, "read") else str(e)
                body = body or str(e.reason)
                safety = e.code == 400 and "safety" in body.lower()
                rec["refusals"] += safety
                rec["error"] = f"HTTP {e.code}: {body[:300]}"
                if e.code in (429, 500, 502, 503, 504) or safety:
                    time.sleep(2 ** attempt * 3)
                    continue
                break
            except Exception as e:  # network, timeout
                rec["error"] = f"{type(e).__name__}: {e}"
                time.sleep(2 ** attempt * 3)
                continue
            data = (r.get("data") or [{}])[0].get("b64_json")
            if not data:
                rec["error"] = f"no image: {json.dumps(r)[:300]}"
                break
            p = image_path(args.run, j)
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_bytes(base64.b64decode(data))
            usage = r.get("usage") or {}
            rec.update(ok=True, error=None, latency_s=round(secs, 2), usage=usage,
                       cost=round(cost(j["model"], usage), 5), path=str(p.relative_to(TOOLS.parent)))
            break
        with lock:
            with results.open("a") as f:
                f.write(json.dumps(rec) + "\n")
            tag = f"{rec.get('latency_s', '-')}s ${rec.get('cost', 0):.3f}" if rec["ok"] else rec.get("error", "")[:120]
            print(f"  {j['model']:24s} {j['kind']:4s} {j['style']:16s} {j['key']:14s} {tag}", flush=True)

    with ThreadPoolExecutor(args.workers) as pool:
        list(pool.map(one, todo))


# ---------------------------------------------------------------- pixels

# The ground each style's tiles sit on. The 2.6 models return a transparent
# background for the flat styles (Classic and HC) unasked — `background` defaults
# to "auto" — so a tile is flattened onto its style's ground before it is measured
# or judged; converting RGBA straight to RGB would put every one of them on black.
GROUND = {"classic": (255, 255, 255), "playful_3d": (255, 255, 255), "high_contrast_v2": (0, 0, 0)}


def style_of(path: Path) -> str:
    return next((s for s in GROUND if s in path.parts), "classic")


def flatten(path: Path) -> Image.Image:
    im = Image.open(path)
    if im.mode in ("RGBA", "LA", "P"):
        im = im.convert("RGBA")
        ground = Image.new("RGBA", im.size, GROUND[style_of(path)] + (255,))
        im = Image.alpha_composite(ground, im)
    return im.convert("RGB")


def transparent_frac(path: Path) -> float:
    im = Image.open(path)
    if im.mode != "RGBA":
        return 0.0
    return round(float((np.asarray(im)[..., 3] < 128).mean()), 3)


def load_rgb(path: Path, size: int = 256) -> np.ndarray:
    return np.asarray(flatten(path).resize((size, size), Image.LANCZOS)).astype(float)


def pixel_stats(path: Path) -> dict:
    a = load_rgb(path)
    n = a.shape[0]
    white = (a.max(axis=2) <= 20) if GROUND[style_of(path)] == (0, 0, 0) else (a.min(axis=2) >= 235)
    ring = np.zeros_like(white)
    ring[:8, :], ring[-8:, :], ring[:, :8], ring[:, -8:] = True, True, True, True
    edge = np.zeros_like(white)
    edge[:2, :], edge[-2:, :], edge[:, :2], edge[:, -2:] = True, True, True, True
    content = ~white
    ys, xs = np.nonzero(content)
    margin = min(ys.min(), xs.min(), n - 1 - ys.max(), n - 1 - xs.max()) / n if len(ys) else 0.5
    luma = a @ [0.299, 0.587, 0.114]
    mx, mn = a.max(axis=2), a.min(axis=2)
    sat = np.where(mx > 0, (mx - mn) / np.maximum(mx, 1), 0)
    c = content
    return {
        "transparent": transparent_frac(path),
        "border_white": round(float(white[ring].mean()), 4),
        "edge_touch": round(float(content[edge].mean()), 4),
        "margin": round(float(margin), 4),
        "coverage": round(float(c.mean()), 4),
        # Outline weight: dark pixels in the picture (HC's lines are the plate, so
        # there it measures how much of the picture is black-on-black detail).
        "dark_frac": round(float((luma[c] < 70).mean()) if c.any() else 0, 4),
        "saturation": round(float(sat[c].mean()) if c.any() else 0, 4),
    }


def histogram(path: Path) -> np.ndarray:
    a = load_rgb(path, 128)
    c = (a.max(axis=2) > 20) if GROUND[style_of(path)] == (0, 0, 0) else (a.min(axis=2) < 235)
    q = (a[c] // 32).astype(int)  # 8 bins per channel
    h = np.bincount(q[:, 0] * 64 + q[:, 1] * 8 + q[:, 2], minlength=512).astype(float)
    return h / max(h.sum(), 1)


def hist_distance(a: Path, b: Path) -> float:
    """Hellinger distance between content-colour histograms: 0 same palette, 1 disjoint."""
    return round(float(np.sqrt(max(0.0, 1 - np.sqrt(histogram(a) * histogram(b)).sum()))), 4)


def tone_stats(src: Path, out: Path) -> dict:
    """Skin landing and linework preservation for a Classic → medium step."""
    a, b = load_rgb(src), load_rgb(out)
    la, lb = a @ [0.299, 0.587, 0.114], b @ [0.299, 0.587, 0.114]
    # Skin in the light Classic tile: warm, mid-light, red > green > blue.
    r, g, bl = a[..., 0], a[..., 1], a[..., 2]
    skin = (r > 200) & (g > 140) & (g < 215) & (bl > 90) & (bl < 190) & (r - bl > 40)
    dark = la < 70
    corners = np.concatenate([b[:12, :12].reshape(-1, 3), b[-12:, -12:].reshape(-1, 3)])
    hex_target = TONES[TONE_TARGET][3]
    target = np.array([int(hex_target[i:i + 2], 16) for i in (1, 3, 5)], float)
    res = {"bg_corner_min": round(float(corners.min()), 1),
           "lines_lightened": round(float((lb[dark] - la[dark]).mean()) if dark.any() else 0, 2)}
    if skin.sum() > 50:
        got = b[skin].mean(axis=0)
        res.update(skin_px=int(skin.sum()), skin_rgb=[round(x) for x in got],
                   skin_err=round(float(np.linalg.norm(got - target)), 1))
    return res


# ---------------------------------------------------------------- judge

def data_url(path: Path, size: int = 512) -> str:
    img = flatten(path).resize((size, size), Image.LANCZOS)
    buf = io.BytesIO()
    img.save(buf, "PNG")
    return "data:image/png;base64," + base64.b64encode(buf.getvalue()).decode()


def label(key: str) -> str:
    return key.replace("_", " ")


BLIND = ("This picture is one tile from an AAC (picture communication) board for young children. "
         "Which ONE word or phrase from this list does it show? List: {words}.\n"
         'Reply with JSON only: {{"word": "<from the list>", "confidence": <1-5>}}')
RATE = ("The first images are reference tiles from one AAC symbol set. The LAST image is a new tile "
        "meant to show \"{word}\" in that set.\nRate the last image, 1 (poor) to 5 (excellent):\n"
        "- clarity: a 4-year-old would understand it means \"{word}\"\n"
        "- style: it matches the references' drawing style (outline weight, colour, shading, how "
        "people are drawn, simplicity)\n"
        "List any flaws from: text_or_letters, cropped, cluttered, wrong_subject, frame_or_border, "
        "background_not_white, scary_or_inappropriate, anatomy_error.\n"
        'Reply with JSON only: {{"clarity": n, "style": n, "flaws": [..]}}')


def ask(content: list) -> tuple[dict | None, float, str | None]:
    body, _ = chat_models.adapt({"model": JUDGE, "max_tokens": 120, "messages": [
        {"role": "user", "content": content}]}, JUDGE, "low")
    r = client.call(body)
    if r["error"]:
        return None, 0.0, r["error"]
    t = r["text"].strip().strip("`").removeprefix("json").strip()
    try:
        return json.loads(t), r["cost"], None
    except json.JSONDecodeError:
        return None, r["cost"], f"unparsed: {t[:120]}"


def judge(args) -> None:
    run_dir = RUNS / args.run
    recs = [json.loads(l) for l in (run_dir / "results.jsonl").read_text().splitlines()]
    tiles = [(r["model"], r["style"], r["key"], TOOLS.parent / r["path"])
             for r in recs if r["ok"] and r["kind"] == "draw"]
    for style in {t[1] for t in tiles}:  # the shipped masters, as calibration
        for key in EXISTING:
            p = TOOLS / "tile_sets" / style / f"{key}.png"
            if p.exists():
                tiles.append(("shipped", style, key, p))
    out = run_dir / "judge.jsonl"
    seen = set()
    if out.exists():
        seen = {(j["model"], j["style"], j["key"]) for j in map(json.loads, out.read_text().splitlines())}
    tiles = [t for t in tiles if t[:3] not in seen]
    print(f"judging {len(tiles)} tiles with {JUDGE}")
    lock = threading.Lock()

    def one(t) -> None:
        model, style, key, path = t
        words = [label(w) for w in BENCH + DISTRACTORS]
        random.Random(f"{style}{key}{model}").shuffle(words)
        img = {"type": "image_url", "image_url": {"url": data_url(path), "detail": "low"}}
        blind, c1, e1 = ask([{"type": "text", "text": BLIND.format(words=", ".join(words))}, img])
        refs = [{"type": "image_url", "image_url": {"url": data_url(p, 256), "detail": "low"}}
                for p in sorted(PACKS.glob(f"refpack_{style}__*.png"))]
        rate, c2, e2 = ask([{"type": "text", "text": RATE.format(word=label(key))}, *refs, img])
        rec = {"model": model, "style": style, "key": key, "blind": blind, "rate": rate,
               "judge_cost": round(c1 + c2, 5), "error": e1 or e2}
        with lock:
            with out.open("a") as f:
                f.write(json.dumps(rec) + "\n")
            print(f"  {model:24s} {style:16s} {key:14s} "
                  f"{(blind or {}).get('word')!s:14s} {rate}", flush=True)

    with ThreadPoolExecutor(args.workers) as pool:
        list(pool.map(one, tiles))


# ---------------------------------------------------------------- report

def pct(xs, q):
    return round(float(np.percentile(xs, q)), 1) if xs else None


def report(args) -> None:
    run_dir = RUNS / args.run
    log = [json.loads(l) for l in (run_dir / "results.jsonl").read_text().splitlines()]
    # A job reruns after a failure; its last record is its result. Earlier failures
    # are kept only as a count (the 403s while a new model's allow-list settles).
    final = {}
    for r in log:
        final[(r["kind"], r["style"], r["key"], r["model"])] = r
    recs = list(final.values())
    superseded = len(log) - len(recs)
    judged = {}
    if (run_dir / "judge.jsonl").exists():
        for j in map(json.loads, (run_dir / "judge.jsonl").read_text().splitlines()):
            judged[(j["model"], j["style"], j["key"])] = j
    rows = []
    for r in recs:
        if r["kind"] != "draw" or not r["ok"]:
            continue
        p = TOOLS.parent / r["path"]
        master = TOOLS / "tile_sets" / r["style"] / f"{r['key']}.png"
        row = dict(r, **pixel_stats(p))
        if master.exists():
            ms = pixel_stats(master)
            row["hist_to_master"] = hist_distance(p, master)
            row["dark_delta"] = round(abs(row["dark_frac"] - ms["dark_frac"]), 4)
            row["sat_delta"] = round(abs(row["saturation"] - ms["saturation"]), 4)
        j = judged.get((r["model"], r["style"], r["key"]))
        if j:
            row["blind_ok"] = (j["blind"] or {}).get("word", "").lower() == label(r["key"])
            row["clarity"] = (j["rate"] or {}).get("clarity")
            row["style_score"] = (j["rate"] or {}).get("style")
            row["flaws"] = (j["rate"] or {}).get("flaws") or []
        rows.append(row)
    (run_dir / "tiles.json").write_text(json.dumps(rows, indent=1))

    L = [f"# Image model bake-off — {args.run}\n",
         f"Models: {', '.join(MODELS)}. Quality {QUALITY}, 1024², reference pack via /images/edits "
         f"(the app's path). Bench: {len(EXISTING)} shipped words + {len(NEW)} new, × {len(STYLES)} "
         f"styles; tone step Classic → {TONE_TARGET} on {len(TONE_KEYS)} tiles. Judge: {JUDGE} "
         "(blind ID from bench + distractors, then clarity and style 1–5 against the pack). "
         "Built by `tools/eval/probe_image_models.py`.\n"]

    def by(model, style=None, kind="draw"):
        return [r for r in recs if r["model"] == model and r["kind"] == kind
                and (style is None or r["style"] == style)]

    L += ["## Performance\n",
          "| model | ok / asked | refusals | latency p50 | p90 | max | output tok (mean) | $/tile mean |",
          "|---|---|---|---|---|---|---|---|"]
    for m in MODELS:
        rs = [r for r in recs if r["model"] == m]
        ok = [r for r in rs if r["ok"]]
        lat = [r["latency_s"] for r in ok]
        out_tok = [r["usage"].get("output_tokens", 0) for r in ok]
        L.append(f"| {m} | {len(ok)}/{len(rs)} | {sum(r['refusals'] for r in rs)} | {pct(lat, 50)} s | "
                 f"{pct(lat, 90)} s | {pct(lat, 100)} s | {round(np.mean(out_tok)) if out_tok else '-'} | "
                 f"${np.mean([r['cost'] for r in ok]):.4f} |" if ok else f"| {m} | 0/{len(rs)} | | | | | | |")
    L.append("")

    def mean(xs):
        xs = [x for x in xs if x is not None]
        return f"{np.mean(xs):.2f}" if xs else "-"

    L += ["## Accuracy and style, by style\n",
          "Blind ID = the judge named the intended word unprompted. `shipped` is today's master "
          "(existing words only) — the line to beat. Hist = colour-histogram distance to the "
          "shipped master (0 = same palette). Edge = share of the outermost pixels that are "
          "not white (cutout risk).\n"]
    for style in STYLES:
        L += [f"### {style}\n", "| model | blind ID | clarity | style | hist→master | dark Δ | border = ground | edge touch | transparent | flaws |",
              "|---|---|---|---|---|---|---|---|---|---|"]
        for m in ["shipped"] + MODELS:
            if m == "shipped":
                js = [judged.get(("shipped", style, k)) for k in EXISTING]
                js = [j for j in js if j]
                if not js:
                    continue
                blind = sum((j["blind"] or {}).get("word", "").lower() == label(j["key"]) for j in js)
                flaws = sum(len((j["rate"] or {}).get("flaws") or []) for j in js)
                L.append(f"| shipped | {blind}/{len(js)} | {mean([(j['rate'] or {}).get('clarity') for j in js])} | "
                         f"{mean([(j['rate'] or {}).get('style') for j in js])} | 0 | 0 | | | | {flaws} |")
                continue
            rs = [r for r in rows if r["model"] == m and r["style"] == style]
            if not rs:
                continue
            blind = sum(1 for r in rs if r.get("blind_ok"))
            nj = sum(1 for r in rs if "blind_ok" in r)
            L.append(f"| {m} | {blind}/{nj} | {mean([r.get('clarity') for r in rs])} | "
                     f"{mean([r.get('style_score') for r in rs])} | {mean([r.get('hist_to_master') for r in rs])} | "
                     f"{mean([r.get('dark_delta') for r in rs])} | {mean([r['border_white'] for r in rs])} | "
                     f"{mean([r['edge_touch'] for r in rs])} | {mean([r['transparent'] for r in rs])} | "
                     f"{sum(len(r.get('flaws', [])) for r in rs)} |")
        L.append("")

    misses = [r for r in rows if r.get("blind_ok") is False or (r.get("clarity") or 5) <= 2 or r.get("flaws")]
    if misses:
        L += ["### Misses and flaws\n", "| model | style | word | judge said | clarity | flaws |", "|---|---|---|---|---|---|"]
        for r in sorted(misses, key=lambda r: (r["style"], r["key"], r["model"])):
            j = judged.get((r["model"], r["style"], r["key"])) or {}
            L.append(f"| {r['model']} | {r['style']} | {r['key']} | {(j.get('blind') or {}).get('word')} | "
                     f"{r.get('clarity')} | {', '.join(r.get('flaws', []))} |")
        L.append("")

    tone = [r for r in recs if r["kind"] == "tone" and r["ok"]]
    if tone:
        L += [f"## Tone step (Classic → {TONE_TARGET}, target {TONES[TONE_TARGET][3]})\n",
              "Skin err = RGB distance of the new skin from the target. Lines = how much lighter the "
              "black linework got (0 = untouched). Corner min = darkest background corner pixel "
              "(255 = still white).\n",
              "| model | word | skin RGB | skin err | lines lightened | corner min | latency |",
              "|---|---|---|---|---|---|---|"]
        for r in sorted(tone, key=lambda r: (r["key"], r["model"])):
            t = tone_stats(TOOLS / "tile_sets" / "classic" / f"{r['key']}.png", TOOLS.parent / r["path"])
            L.append(f"| {r['model']} | {r['key']} | {t.get('skin_rgb', '-')} | {t.get('skin_err', '-')} | "
                     f"{t['lines_lightened']} | {t['bg_corner_min']} | {r['latency_s']} s |")
        L.append("")

    fails = [r for r in recs if not r["ok"]]
    if fails:
        L += ["## Failures\n"] + [f"- {r['model']} {r['kind']} {r['style']} {r['key']}: {r.get('error')}"
                                  for r in fails] + [""]
    if superseded:
        L.append(f"{superseded} earlier failed attempts were redrawn on a later pass and are not counted above.\n")
    spend = sum(r.get("cost", 0) for r in recs) + sum(j.get("judge_cost", 0) for j in judged.values())
    L.append(f"Spend: ${spend:.2f} (drawing + judging), from response usage.\n")
    (run_dir / "summary.md").write_text("\n".join(L))
    print("\n".join(L))


def sheets(args) -> None:
    """Contact sheets per style: shipped master beside each model, flattened onto
    the style's ground. JPEG, so they can sit in the run folder in git."""
    from PIL import ImageDraw
    run_dir, root, t = RUNS / args.run, IMAGES / args.run, 150
    cols = [("shipped", None)] + [(m.replace("gpt-image-2.6-", ""), m) for m in MODELS]
    rows_by = {s: BENCH for s in STYLES}
    rows_by[f"tone_{TONE_TARGET}"] = TONE_KEYS
    for tag, words in rows_by.items():
        sheet = Image.new("RGB", (100 + t * len(cols), 20 + t * len(words)), "white")
        d = ImageDraw.Draw(sheet)
        for c, (name, _) in enumerate(cols):
            d.text((100 + c * t + 5, 4), name if tag in STYLES else ("source" if c == 0 else name), fill="black")
        for r, key in enumerate(words):
            d.text((4, 20 + r * t + t // 2), key, fill="black")
            for c, (_, m) in enumerate(cols):
                src = "classic" if tag not in STYLES else tag
                p = TOOLS / "tile_sets" / src / f"{key}.png" if m is None else root / m / tag / f"{key}.png"
                if p.exists():
                    sheet.paste(flatten(p).resize((t - 6, t - 6), Image.LANCZOS), (100 + c * t + 3, 20 + r * t + 3))
        out = run_dir / f"sheet_{tag}.jpg"
        sheet.save(out, quality=82)
        print(out)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("step", choices=["draw", "judge", "report", "sheets"])
    ap.add_argument("--run", required=True)
    ap.add_argument("--smoke", action="store_true", help="one word, Classic, every model")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--workers", type=int, default=6)
    ap.add_argument("--models", nargs="+", help="draw only these models")
    ap.add_argument("--styles", nargs="+", help="draw only these styles")
    ap.add_argument("--words", nargs="+", help="draw only these words (and their tone steps)")
    ap.add_argument("--no-tone", action="store_true", help="skip the tone step")
    ap.add_argument("--background", choices=["opaque", "transparent", "auto"],
                    help="send `background`; unset leaves the model's default")
    ap.add_argument("--tone-source", type=Path,
                    help="folder of Classic tiles to tone instead of the shipped masters")
    ap.add_argument("--no-draw", action="store_true", help="tone steps only")
    args = ap.parse_args()
    {"draw": draw, "judge": judge, "report": report, "sheets": sheets}[args.step](args)


if __name__ == "__main__":
    main()
