#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Mark Lucovsky
"""Draw the pictures a kit review asked for (docs/design-malawi-launch.md, "Redraws").

A review round is a work order. Reviewers flag pictures (one look or all of
them), or fix a line of the look's description or a tile's instruction, which
marks the pictures drawn under it for redraw. This tool reads where the round
stands and:

    --plan      prints the work order: which pictures, why, the reviewers' notes,
                and what drawing them would cost and take (Markdown, for the PR)
    (default)   draws them, after asking, and writes them into the kit

The kit repo's `redraw.yml` runs it when Mark adds the label `redraw` to a review
pull request: it spends the kit's own OpenAI key, so the kit's limit is a hard stop.

    python3 tools/redraw_kit.py --kits ~/src/blasterai-kits --kit ny-MW --built ny-MW.blasterkit --plan
    python3 tools/redraw_kit.py --kits K --kit ny-MW --built B --dry-run
    python3 tools/redraw_kit.py --kits K --kit ny-MW --built B --yes
    python3 tools/redraw_kit.py --kits K --kit ny-MW --make-packs     # rebuild looks/<id>/packs/
    python3 tools/redraw_kit.py --self-test

A picture is drawn the way the look's rounds were (tools/generate_by_reference.py):
its PROMPT, with the instruction for the tile (the look's `subjects.json`, else
the base style's default) and the style text sent before (the look's description
for that base, then the base's own style, `kit_review.style_text`), shown the
base's reference pack, `looks/<id>/packs/<base>/`. A reviewer's notes on the
picture are added to the instruction. The result replaces the picture in the
kit, as a 512 px HEIC; its new hash opens it for review again.

Each run leaves a round, `looks/<id>/rounds/round-N/run.json` (every prompt,
the notes, the pack, tokens and cost), and a change manifest,
`changes/<slug>.json`, so the run reads like any other change.
"""
from __future__ import annotations

import argparse
import base64
import contextlib
import io
import json
import math
import os
import shutil
import subprocess
import sys
import tempfile
import threading
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path

TOOLS = Path(__file__).resolve().parent
APP = TOOLS.parent
sys.path.insert(0, str(TOOLS))
import apply_labels  # noqa: E402
import kit_review  # noqa: E402

DRAW_SETS = ("playful_3d", "classic")   # the looks a word drawn new gets
PRIMARY_SET = "playful_3d"       # a labels.csv row's `art` column; other sets are `moreArt` folders
QUALITY = "medium"               # what the look's rounds were drawn at
WORKERS = 6
SECONDS_PER_TILE = 15            # Sunburst p50, docs/eval/image-model-switch.md
# Per 1M tokens: claudeBlast/Services/OpenAI/ModelPricing.swift.
RATES = {"text_in": 5.00, "image_in": 8.00, "image_out": 30.00}
PACK_SIZE = 256
TILE_SIZE = 512


def drawing():
    """generate_by_reference's prompt, model, prices and subject loader. Imported
    on use: it brings numpy and Pillow, which --plan does not need."""
    with contextlib.chdir(APP):   # generate_sets reads the app's style files by relative path
        import generate_by_reference as g
        from build_tone_variants import post_multipart, with_retry
        from generate_sets import strip_clay_words
    return g, post_multipart, with_retry, strip_clay_words


def cost_per_tile():
    try:
        return drawing()[0].COST_PER_TILE[QUALITY]
    except Exception:
        return 0.054     # medium, measured 2026-11-30 (the same figure as generate_by_reference)


# ---- Where a word's pictures live ----

def sources(kit):
    return [{"csv": s, "moreArt": kit.get("moreArt") or {}} if isinstance(s, str) else s
            for s in (kit.get("labels") if isinstance(kit.get("labels"), list) else [kit.get("labels")]) if s]


def art_paths(kit, base, key):
    """{imageSet: path} of a word's pictures in the kit's folders: the first
    labels.csv row that holds the word and names a picture."""
    for src in sources(kit):
        csv_path = base / src["csv"]
        if not csv_path.exists():
            continue
        for _, _, row in kit_review.csv_rows(csv_path):
            row_key = (row.get("key") or "").strip()
            if not row_key or row_key.startswith(("page:", "#")) or not (row.get("art") or "").strip():
                continue
            if apply_labels.target_key(kit.get("language", ""), row_key, (row.get("as") or "").strip(), None) != key:
                continue
            art = csv_path.parent / row["art"].strip()
            out = {PRIMARY_SET: art}
            for image_set, folder in (src.get("moreArt") or {}).items():
                out[image_set] = csv_path.parent / folder / art.name
            return {s: p.resolve() for s, p in out.items()}
    return {}


# ---- The work order ----

def work_order(kits, kit_id, built):
    """`(order, waiting)`: the pictures to draw, `[{key, imageSet, reason,
    notes}]`, and the look items that need a rewritten text before anything
    can be drawn (an instruction or description flagged but not rewritten)."""
    base = kits / "kits" / kit_id
    kit = json.loads((base / "kit.json").read_text())
    state = kit_review.load_state(base)
    look_path = kit_review.look_dir(kits, kit)
    redraw = kit_review.load_redraw(look_path)
    lstate = kit_review.load_state(look_path) if look_path else {}
    order = []
    for item in kit_review.items(built):
        for part in kit_review.parts(item):
            if not part.startswith("picture:"):
                continue
            st = kit_review.status(state, item, part, redraw)
            if st not in ("rejected", "redraw"):
                continue
            held = state.get(item["key"], {}).get(part, {})
            notes = [n.split(": ", 1)[-1] for n in held.get("notes", [])] if st == "rejected" else []
            order.append({"key": item["key"], "imageSet": part.split(":", 1)[1],
                          "reason": "flagged" if st == "rejected" else "description changed", "notes": notes})
    # Words queued to draw from the Scope page (kit:scope draw:<word>): each
    # look the word has no picture in yet, drawn new from BlasterAI's subject.
    has = {i["key"]: {p.split(":", 1)[1] for p in kit_review.parts(i) if p.startswith("picture:")}
           for i in kit_review.items(built)}
    for part, held in sorted((state.get("kit:scope") or {}).items()):
        verb, word = kit_review.scope_part(part) or (None, None)
        if verb != "draw" or held.get("status") != "approved":
            continue
        for image_set in DRAW_SETS:
            if image_set not in has.get(word, set()):
                order.append({"key": word, "imageSet": image_set, "reason": "new", "notes": []})
    # A look nobody has described yet has nothing to draw from.
    undrawable = []
    if order and look_path and not kit_review.described(json.loads((look_path / "look.json").read_text())):
        undrawable = [{"key": f"{kit['look']} description", "notes": [f"{len(order)} pictures wait for it: write it on the Look tab"]}]
        order = []
    waiting = undrawable + [{"key": k, "notes": v["text"].get("notes", [])} for k, v in sorted(lstate.items())
               if v.get("text", {}).get("status") == "rejected"]
    return order, waiting


def new_art_paths(kit, base, key):
    """{imageSet: path} for a word drawn new: the kit's own art folders, the
    Playful 3D file as the words.csv row's `art`, the others in `moreArt`."""
    more = kit.get("moreArt") or {}
    out = {PRIMARY_SET: base / "art" / f"{key}.heic"}
    for image_set, folder in more.items():
        out[image_set] = base / folder / f"{key}.heic"
    return out


def estimate(order):
    tiles = len(order)
    return {"tiles": tiles, "usd": round(tiles * cost_per_tile(), 2),
            "minutes": max(1, math.ceil(math.ceil(tiles / WORKERS) * SECONDS_PER_TILE / 60) + 1) if tiles else 0}


def plan_markdown(order, waiting, est, max_usd, warn_tiles=None, kit_id="<kit>"):
    lines = ["### Work order", ""]
    if warn_tiles is not None and est["tiles"] > warn_tiles:
        pages = {}
        for o in order:
            pages[o["reason"]] = pages.get(o["reason"], 0) + 1
        why = ", ".join(f"{n} {r}" for r, n in sorted(pages.items()))
        lines += [f"> [!WARNING]", f"> ⚠️ **This draws {est['tiles']} images** (more than {warn_tiles}): "
                  f"≈ ${est['usd']:.2f}, about {est['minutes']} min ({why}).",
                  "> To draw them, add **both** labels: `large-draw-ok` and `redraw`.", ""]
    if not order:
        lines.append("Nothing to draw: no picture is flagged or marked for redraw.")
    else:
        by_set = {}
        for o in order:
            by_set.setdefault(o["imageSet"], []).append(o)
        sets = ", ".join(f"{len(v)} {s.replace('_', ' ')}" for s, v in sorted(by_set.items()))
        verb = "to draw" if any(o["reason"] == "new" for o in order) else "to redraw"
        lines += [f"**{est['tiles']} picture{'s' if est['tiles'] != 1 else ''} {verb}** ({sets}): "
                  f"≈ **${est['usd']:.2f}**, about {est['minutes']} min.", "",
                  "| word | look | why | notes |", "|---|---|---|---|"]
        for o in order:
            notes = "; ".join(o["notes"]).replace("|", "/") or "—"
            lines.append(f"| {o['key']} | {o['imageSet'].replace('_', ' ')} | {o['reason']} | {notes} |")
        lines.append("")
        if est["usd"] > max_usd:
            lines.append(f"⚠️ Over the ${max_usd:.2f} cap (`maxUsd.redraw` in `kits/{kit_id}/kit.json`): raise it to draw these.")
        elif warn_tiles is not None and est["tiles"] > warn_tiles:
            lines.append("Add the labels **`large-draw-ok`** and **`redraw`** to draw them.")
        else:
            lines.append("Add the label **`redraw`** to this pull request to draw them. The new pictures are "
                         "committed here, with a fresh preview and what they actually cost.")
    if waiting:
        lines += ["", "**Waiting for a rewritten text** (flagged, but nothing to draw from yet):"]
        lines += [f"- `{w['key']}`" + (f": {'; '.join(w['notes'])}" if w["notes"] else "") for w in waiting]
    return "\n".join(lines) + "\n"


# ---- Pictures ----

def to_image(data, out, size, fmt):
    """Picture bytes → `fmt` (heic or png) at most `size` px: sips on a Mac,
    Pillow and pillow-heif elsewhere (the kit repo's CI)."""
    out.parent.mkdir(parents=True, exist_ok=True)
    if shutil.which("sips"):
        with tempfile.NamedTemporaryFile(suffix=".img", delete=False) as tmp:
            tmp.write(data)
        try:
            subprocess.run(["sips", "-s", "format", fmt, "-Z", str(size), tmp.name, "--out", str(out)],
                           check=True, capture_output=True)
        finally:
            Path(tmp.name).unlink(missing_ok=True)
        return
    from PIL import Image
    import pillow_heif
    pillow_heif.register_heif_opener()
    img = Image.open(io.BytesIO(data))
    img = img.convert("RGBA" if "A" in img.getbands() else "RGB")
    img.thumbnail((size, size))
    img.save(out, "HEIF" if fmt == "heic" else "PNG", **({"quality": 80} if fmt == "heic" else {}))


# Classic pictures ship cut out: the paper around the drawing is transparent, so
# the app lays them on the tile's tint (tools/optimize_tiles.py, CUT_SETS). Playful
# 3D ships on its white plate. Round 6 forgot this and Classic corn came back white.
CUT_SETS = ("classic",)          # and its tones, classic_*
CUTTER = APP / "tools" / "cutout" / ".build" / "cutout"
PAPER = 232                      # a channel at or above this is paper, as optimize_tiles reads it


def is_cut(image_set):
    return any(image_set == s or image_set.startswith(s + "_") for s in CUT_SETS)


def cut_paper(data):
    """PNG bytes with the paper joined to the edge made transparent. The app's own
    cutter (TileCutout.swift via tools/cutout, macOS) when it is built; elsewhere
    the same edge cut in Pillow: near-white reached from the border is cleared,
    and the light rim next to it fades, so no white halo is left. Neither cuts
    holes (paper enclosed by the drawing): those are reviewed per tile."""
    if CUTTER.exists():
        with tempfile.TemporaryDirectory() as d:
            src, out = Path(d) / "in.png", Path(d) / "out.png"
            src.write_bytes(data)
            subprocess.run([str(CUTTER), str(src), str(out)], check=True, capture_output=True)
            return out.read_bytes()
    from PIL import Image, ImageChops, ImageDraw, ImageFilter
    img = Image.open(io.BytesIO(data)).convert("RGB")
    w, h = img.size
    r, g_, b = img.split()
    light = ImageChops.darker(ImageChops.darker(r, g_), b)          # min channel
    mask = light.point(lambda v: 255 if v >= PAPER else 0)
    for x, y in [(x, 0) for x in range(w)] + [(x, h - 1) for x in range(w)] + \
                [(0, y) for y in range(h)] + [(w - 1, y) for y in range(h)]:
        if mask.getpixel((x, y)) == 255:
            ImageDraw.floodfill(mask, (x, y), 128)
    cleared = mask.point(lambda v: 255 if v == 128 else 0)
    rim = ImageChops.subtract(cleared.filter(ImageFilter.MaxFilter(5)), cleared)
    fade = light.point(lambda v: 255 - max(0, min(255, (v - 160) * 255 // (PAPER - 160))))
    alpha = ImageChops.subtract(Image.new("L", img.size, 255), cleared)
    alpha.paste(fade, mask=rim)
    img.putalpha(alpha)
    out = io.BytesIO()
    img.save(out, "PNG")
    return out.getvalue()


def make_packs(kits, kit_id, convert=to_image):
    """`looks/<id>/packs/<base>/<key>.png`: each base's reference pack, from the
    kit's own pictures of the look's anchor words, at 256 px."""
    base = kits / "kits" / kit_id
    kit = json.loads((base / "kit.json").read_text())
    look_path = kit_review.look_dir(kits, kit)
    look = json.loads((look_path / "look.json").read_text())
    made = []
    for image_set, spec in look.get("bases", {}).items():
        for key in spec.get("anchors", {}).get("keys", []):
            src = art_paths(kit, base, key).get(image_set)
            if not src or not src.exists():
                raise SystemExit(f"pack {image_set}: no picture for {key}")
            out = look_path / "packs" / image_set / f"{key}.png"
            convert(src.read_bytes(), out, PACK_SIZE, "png")
            made.append(out)
    return made


def usage_cost(usage):
    """Dollars for one response's `usage`, at the per-token rates."""
    if not usage:
        return None
    details = usage.get("input_tokens_details") or {}
    image_in = details.get("image_tokens", 0)
    text_in = details.get("text_tokens", max(0, usage.get("input_tokens", 0) - image_in))
    return round((text_in * RATES["text_in"] + image_in * RATES["image_in"]
                  + usage.get("output_tokens", 0) * RATES["image_out"]) / 1e6, 4)


def prompts_for(kits, kit, order, subjects_default=None):
    """The exact prompt for each tile of the order."""
    g, _, _, strip_clay_words = drawing()
    look_path = kit_review.look_dir(kits, kit)
    look = json.loads((look_path / "look.json").read_text())
    subjects_file = look_path / "subjects.json"
    subjects = json.loads(subjects_file.read_text()) if subjects_file.exists() else {}
    defaults = {}
    out = []
    for o in order:
        image_set = o["imageSet"]
        if image_set not in defaults:
            if subjects_default is not None:
                defaults[image_set] = subjects_default
            else:
                with contextlib.chdir(APP):   # its files are relative to the app repo
                    defaults[image_set] = g.load_subjects(Path("/nonexistent"), None, image_set)
        subject = subjects.get(o["key"]) or defaults[image_set].get(o["key"])
        if not subject:
            raise SystemExit(f"{o['key']}: no instruction in subjects.json or the {image_set} defaults")
        if image_set != "playful_3d":
            subject = strip_clay_words(subject)
        if o["notes"]:
            subject = f"{subject.rstrip('. ')}. A reviewer asked for this change: {'; '.join(o['notes'])}"
        style = " ".join(t for t in (kit_review.style_text(look, image_set),
                                     look.get("bases", {}).get(image_set, {}).get("style", "")) if t)
        out.append(g.PROMPT.format(subject=subject, style=style))
    return out


def next_round(look_path):
    rounds = look_path / "rounds"
    nums = [int(p.name.split("-")[1]) for p in rounds.glob("round-*") if p.name.split("-")[1].isdigit()]
    return max(nums, default=0) + 1


def draw(kits, kit_id, built, order, *, api_key, max_usd, dry_run=False, now=None,
         post=None, convert=to_image, cut=cut_paper, subjects_default=None, log=print):
    """Draw the order into the kit. Returns the run record."""
    base = kits / "kits" / kit_id
    kit = json.loads((base / "kit.json").read_text())
    look_path = kit_review.look_dir(kits, kit)
    est = estimate(order)
    if est["usd"] > max_usd:
        raise SystemExit(f"{est['tiles']} pictures ≈ ${est['usd']:.2f}: over the ${max_usd:.2f} cap; nothing drawn")
    g, post_multipart, with_retry, _ = drawing()
    prompts = prompts_for(kits, kit, order, subjects_default)
    packs = {}
    for image_set in sorted({o["imageSet"] for o in order}):
        files = sorted((look_path / "packs" / image_set).glob("*.png"))
        if not files:
            raise SystemExit(f"no reference pack for {image_set} in {look_path / 'packs' / image_set} "
                             f"(make it with --make-packs)")
        packs[image_set] = [(p.name, p.read_bytes()) for p in files]
    targets = []
    for o in order:
        if o["reason"] == "new":
            path = new_art_paths(kit, base, o["key"])[o["imageSet"]]
        else:
            path = art_paths(kit, base, o["key"]).get(o["imageSet"])
        if path is None:
            raise SystemExit(f"{o['key']}: no {o['imageSet']} picture in the kit's labels.csv to replace")
        targets.append(path)
    if dry_run:
        for o, prompt in zip(order, prompts):
            log(f"--- {o['key']} ({o['imageSet']})\n{prompt}\n")
        log(f"dry run: {est['tiles']} pictures, ≈ ${est['usd']:.2f}; nothing drawn")
        return None

    post = post or (lambda fields, refs: with_retry(lambda: post_multipart(
        g.EDITS_URL, fields, {}, api_key, multi_field="image[]", multi=refs), label=fields.get("_key", "")))
    lock, tiles = threading.Lock(), []

    def one(i):
        o, prompt, path = order[i], prompts[i], targets[i]
        fields = {"model": g.MODEL, "prompt": prompt, "size": "1024x1024", "quality": QUALITY, "n": "1",
                  "background": "opaque"}
        try:
            r = post(fields, packs[o["imageSet"]])
        except Exception as e:   # one failure does not lose the others
            r = {"error": str(e)[:300]}
        ok = bool(r and r.get("data") and r["data"][0].get("b64_json"))
        if ok:
            picture = base64.b64decode(r["data"][0]["b64_json"])
            if is_cut(o["imageSet"]):
                picture = cut(picture)
            path.parent.mkdir(parents=True, exist_ok=True)
            convert(picture, path, TILE_SIZE, "heic")
        entry = {**o, "prompt": prompt, "file": str(path.relative_to(kits.resolve())), "ok": ok,
                 "usage": (r or {}).get("usage"), "cost": usage_cost((r or {}).get("usage"))}
        if not ok:
            entry["error"] = (r or {}).get("error", "no picture in the response")
        with lock:
            tiles.append(entry)
            log(f"  {'drew' if ok else 'FAILED'} {o['key']} ({o['imageSet']})")

    with ThreadPoolExecutor(WORKERS) as pool:
        list(pool.map(one, range(len(order))))
    tiles.sort(key=lambda t: (t["key"], t["imageSet"]))
    drawn = [t for t in tiles if t["ok"]]
    # A word drawn new is in the kit once every look it needs is drawn: its
    # row in words.csv names the Playful 3D file (moreArt finds the others).
    new_words = {t["key"] for t in tiles if t["reason"] == "new"}
    done = {k for k in new_words if all(t["ok"] for t in tiles if t["key"] == k)}
    for key in sorted(done):
        kit_review.words_row(kit, base, key, art=f"art/{key}.heic")
    if done:
        (base / "kit.json").write_text(json.dumps(kit, indent=2, ensure_ascii=False) + "\n")
    measured = [t["cost"] for t in drawn if t["cost"] is not None]
    cost = round(sum(measured) + (len(drawn) - len(measured)) * cost_per_tile(), 2)
    now = now or datetime.now(timezone.utc).astimezone()
    n = next_round(look_path)
    run = {"round": n, "kit": kit_id, "version": kit["version"], "date": now.isoformat(timespec="seconds"),
           "model": g.MODEL, "quality": QUALITY, "pack": {s: [f for f, _ in p] for s, p in packs.items()},
           "drawn": len(drawn), "failed": [f"{t['key']}:{t['imageSet']}" for t in tiles if not t["ok"]],
           "cost": cost, "costMeasured": len(measured) == len(drawn), "tiles": tiles}
    round_dir = look_path / "rounds" / f"round-{n}"
    round_dir.mkdir(parents=True, exist_ok=True)
    (round_dir / "run.json").write_text(json.dumps(run, indent=1, ensure_ascii=False) + "\n")
    # The drawn pictures leave the redraw list; their new hashes open them for review.
    redraw_file = look_path / kit_review.REDRAW_FILE
    redraw = kit_review.load_redraw(look_path)
    for t in drawn:
        entry = redraw.get(t["key"])
        if isinstance(entry, dict):
            entry.pop(t["imageSet"], None)
            if not entry:
                redraw.pop(t["key"])
    if redraw_file.exists():
        redraw_file.write_text(json.dumps(redraw, indent=1, sort_keys=True) + "\n")
    names = ", ".join(f"{t['key']} ({t['imageSet'].replace('_', ' ')})" for t in drawn[:6]) + \
        (f" and {len(drawn) - 6} more" if len(drawn) > 6 else "")
    slug = f"{now:%Y-%m-%d}-redraw-{kit_id}-round-{n}"
    manifest = {"slug": slug, "kind": "round", "title": f"Redraw round {n}: {names or 'nothing drawn'}",
                "summary": f"Drawn for review round {kit['version']}: {len(drawn)} of {len(tiles)} pictures "
                           f"the reviewers flagged, a changed description marked, or the picture scope queued.",
                "date": run["date"], "model": g.MODEL, "cost": cost, "tiles": len(drawn),
                "files": sorted({t["file"] for t in drawn} | {str(round_dir.relative_to(kits.resolve()))}
                                | ({str((base / kit_review.WORDS_CSV).resolve().relative_to(kits.resolve())),
                                    str((base / "kit.json").resolve().relative_to(kits.resolve()))} if done else set())),
                "affects": [f"picture:{t['key']}:{t['imageSet']}" for t in drawn],
                **({"missing": run["failed"]} if run["failed"] else {})}
    (kits / "changes").mkdir(exist_ok=True)
    (kits / "changes" / f"{slug}.json").write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n")
    run["slug"] = slug
    return run


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--kits", type=Path, help="the kit repo checkout")
    ap.add_argument("--kit", help="the kit id (ny-MW)")
    ap.add_argument("--built", type=Path, help="the kit as built now (.blasterkit)")
    ap.add_argument("--plan", action="store_true", help="print the work order (Markdown) and stop")
    ap.add_argument("--json", action="store_true", help="with --plan: JSON instead of Markdown")
    ap.add_argument("--dry-run", action="store_true", help="print every prompt; draw nothing")
    ap.add_argument("--max-usd", type=float,
                    help="refuse a run estimated above this (default: the kit's own maxUsd.redraw)")
    ap.add_argument("--warn-tiles", type=int, default=int(os.environ.get("WARN_DRAW_TILES") or 20),
                    help="a work order drawing more images than this is large: it warns, and drawing "
                         "it needs the large-draw-ok label too (repo variable WARN_DRAW_TILES)")
    ap.add_argument("--yes", action="store_true", help="draw without asking")
    ap.add_argument("--make-packs", action="store_true", help="rebuild looks/<id>/packs/ from the kit's pictures")
    ap.add_argument("--self-test", action="store_true")
    args = ap.parse_args(argv)
    if args.self_test:
        return self_test()
    if not (args.kits and args.kit):
        ap.error("--kits and --kit are required")
    kits = args.kits.expanduser().resolve()
    if args.make_packs:
        for p in make_packs(kits, args.kit):
            print(p.relative_to(kits))
        return 0
    if not args.built:
        ap.error("--built is required")
    built = json.loads(args.built.read_text())
    order, waiting = work_order(kits, args.kit, built)
    est = estimate(order)
    max_usd = args.max_usd
    if max_usd is None:
        max_usd = kit_review.max_usd(json.loads((kits / "kits" / args.kit / "kit.json").read_text()), "redraw")
    if args.plan:
        large = est["tiles"] > args.warn_tiles
        print(json.dumps({"order": order, "waiting": waiting, "estimate": est, "large": large}, indent=1) if args.json
              else plan_markdown(order, waiting, est, max_usd, args.warn_tiles, args.kit), end="")
        return 0
    if not order:
        print("nothing to draw")
        return 0
    print(f"{est['tiles']} pictures, ≈ ${est['usd']:.2f}, about {est['minutes']} min")
    if not (args.dry_run or args.yes) and input("Draw them? [y/N] ").strip().lower() != "y":
        print("not drawn")
        return 1
    api_key = "" if args.dry_run else (os.environ.get("OPENAI_API_KEY", "").strip()
                                      or sys.exit("OPENAI_API_KEY is not set"))
    run = draw(kits, args.kit, built, order, api_key=api_key, max_usd=max_usd, dry_run=args.dry_run)
    if run:
        print(f"drew {run['drawn']} of {len(run['tiles'])}, ${run['cost']:.2f}"
              f"{'' if run['costMeasured'] else ' (partly estimated)'}; round {run['round']}, change {run['slug']}")
        if run["failed"]:
            print(f"  failed: {' '.join(run['failed'])}")
            return 2
    return 0


def self_test():
    kits = Path(tempfile.mkdtemp()).resolve()
    base = kits / "kits" / "ny-MW"
    (base / "ny-demo" / "art").mkdir(parents=True)
    (base / "ny-demo" / "art-classic").mkdir()
    for k in ("corn", "boy"):
        (base / "ny-demo" / "art" / f"{k}.heic").write_bytes(b"p3d-" + k.encode())
        (base / "ny-demo" / "art-classic" / f"{k}.heic").write_bytes(b"cls-" + k.encode())
    (base / "ny-demo" / "labels.csv").write_text("key,label,says,english,art,as\n"
                                                 "corn,chimanga,,corn,art/corn.heic,\nboy,mnyamata,,boy,art/boy.heic,\n")
    (base / "kit.json").write_text(json.dumps({"id": "ny-MW", "version": "2026.12.2", "language": "ny-MW",
                                               "look": "MW", "labels": ["ny-demo/labels.csv"],
                                               "moreArt": {"classic": "art-classic"}}))
    look = kits / "looks" / "MW"
    look.mkdir(parents=True)
    (look / "look.json").write_text(json.dumps({"id": "MW", "dimensions": [
        {"key": "people", "text": "Malawian people."}, {"key": "classic_people", "base": "classic", "text": "Bold."}],
        "bases": {"classic": {"style": "Flat pictogram.", "anchors": {"keys": ["boy"]}},
                  "playful_3d": {"style": "Clay.", "anchors": {"keys": ["boy"]}}}}))
    (look / "subjects.json").write_text(json.dumps({"corn": "a fresh ear of white maize"}))
    assert art_paths(json.loads((base / "kit.json").read_text()), base, "corn")["classic"] \
        == (base / "ny-demo" / "art-classic" / "corn.heic").resolve()

    def b64(s):
        return base64.b64encode(s).decode()
    built = {"kit": {"id": "ny-MW", "version": "2026.12.2", "look": "MW"}, "labels": {},
             "tiles": [{"key": k, "art": [{"imageSet": "playful_3d", "imageData": b64(b"p3d-" + k.encode()), "look": "MW"},
                                          {"imageSet": "classic", "imageData": b64(b"cls-" + k.encode()), "look": "MW"}]}
                       for k in ("corn", "boy")]}
    items = {i["key"]: i for i in kit_review.items(built)}
    kit_review.save_state(base, {"corn": {"picture:classic": {
        "status": "rejected", "value": items["corn"]["hash"]["picture:classic"],
        "notes": ["Mark Lucovsky: the white is too strong"]}}})
    kit_review.save_state(look, {"subject:boy": {"text": {"status": "rejected", "notes": ["A: older boy"]}}})
    order, waiting = work_order(kits, "ny-MW", built)
    assert order == [{"key": "corn", "imageSet": "classic", "reason": "flagged",
                      "notes": ["the white is too strong"]}], order
    assert waiting == [{"key": "subject:boy", "notes": ["A: older boy"]}], "a flagged instruction waits for a rewrite"
    est = estimate(order)
    assert est["tiles"] == 1 and 0.03 < est["usd"] < 0.1 and est["minutes"] >= 1
    md = plan_markdown(order, waiting, est, 5)
    assert "| corn | classic | flagged | the white is too strong |" in md and "`redraw`" in md
    assert "over the" in plan_markdown(order, [], {**est, "usd": 9.0}, 5).lower()
    big = plan_markdown(order * 25, [], estimate(order * 25), 50, warn_tiles=20)
    assert "This draws 25 images" in big and "`large-draw-ok`" in big, big
    assert "large-draw-ok" not in plan_markdown(order, [], est, 5, warn_tiles=20)

    def fake_convert(data, out, size, fmt):
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_bytes(b"%s:%d:" % (fmt.encode(), size) + data)
    assert make_packs(kits, "ny-MW", convert=fake_convert)
    assert (look / "packs" / "classic" / "boy.png").read_bytes() == b"png:256:cls-boy"

    try:
        draw(kits, "ny-MW", built, order * 200, api_key="k", max_usd=1, convert=fake_convert, subjects_default={})
        raise AssertionError("over the cap must refuse")
    except SystemExit as e:
        assert "cap" in str(e)

    sent = []

    def fake_post(fields, refs):
        sent.append((fields, [n for n, _ in refs]))
        return {"data": [{"b64_json": b64(b"NEW")}],
                "usage": {"input_tokens": 1100, "input_tokens_details": {"text_tokens": 100, "image_tokens": 1000},
                          "output_tokens": 1449}}
    when = datetime(2026, 12, 18, 9, 0, tzinfo=timezone.utc)
    run = draw(kits, "ny-MW", built, order, api_key="k", max_usd=5, now=when, post=fake_post,
               convert=fake_convert, cut=lambda d: b"CUT" + d, subjects_default={}, log=lambda *_: None)
    fields, refs = sent[0]
    g = drawing()[0]
    style = "Malawian people. Bold. Flat pictogram."
    subject = "a fresh ear of white maize. A reviewer asked for this change: the white is too strong"
    assert fields["prompt"] == g.PROMPT.format(subject=subject, style=style), fields["prompt"]
    assert fields["model"] == g.MODEL and fields["quality"] == "medium" and refs == ["boy.png"]
    assert (base / "ny-demo" / "art-classic" / "corn.heic").read_bytes() == b"heic:512:CUTNEW", "Classic is cut out"
    assert (base / "ny-demo" / "art" / "corn.heic").read_bytes() == b"p3d-corn", "only the flagged look is drawn"
    # A word queued from the Scope page is drawn new in both looks, into the
    # kit's own folders, and joins words.csv once both are drawn.
    state = kit_review.load_state(base)
    saved = json.loads(json.dumps(state))
    state.pop("corn", None)
    state["kit:scope"] = {"draw:mom": {"status": "approved"}, "draw:boy": {"status": "approved"},
                          "add:dad": {"status": "approved"}}
    kit_review.save_state(base, state)
    new, _ = work_order(kits, "ny-MW", built)
    assert new == [{"key": "mom", "imageSet": s, "reason": "new", "notes": []} for s in DRAW_SETS], new
    assert "to draw" in plan_markdown(new, [], estimate(new), 5)
    extra = draw(kits, "ny-MW", built, new, api_key="k", max_usd=5, now=when, post=fake_post, convert=fake_convert,
         cut=lambda d: b"CUT" + d, subjects_default={"mom": "a mother"}, log=lambda *_: None)
    assert (base / "art" / "mom.heic").read_bytes() == b"heic:512:NEW"
    assert (base / "art-classic" / "mom.heic").read_bytes() == b"heic:512:CUTNEW"
    k2 = json.loads((base / "kit.json").read_text())
    assert k2["labels"][-1] == "words.csv" and (base / "words.csv").read_text().splitlines()[-1] == "mom,,,art/mom.heic"
    kit_review.save_state(base, saved)
    shutil.rmtree(look / "rounds" / f"round-{extra['round']}")          # keep the round numbers below as they were
    (kits / "changes" / f"{extra['slug']}.json").unlink()
    # The Pillow cut (CI has no macOS cutter): paper reached from the edge is
    # cleared, paper inside the drawing stays, the ink stays.
    from PIL import Image, ImageDraw
    pic = Image.new("RGB", (64, 64), "white")
    ImageDraw.Draw(pic).ellipse((12, 12, 52, 52), outline="black", width=4)
    buf = io.BytesIO(); pic.save(buf, "PNG")
    global CUTTER
    saved, CUTTER = CUTTER, Path("/nonexistent")
    try:
        cutpic = Image.open(io.BytesIO(cut_paper(buf.getvalue())))
    finally:
        CUTTER = saved
    assert cutpic.mode == "RGBA" and cutpic.getpixel((2, 2))[3] == 0, "outside paper cleared"
    assert cutpic.getpixel((32, 32))[3] == 255, "paper inside the drawing kept"
    assert cutpic.getpixel((32, 13))[3] == 255, "ink kept"
    assert is_cut("classic") and is_cut("classic_chain_medium") and not is_cut("playful_3d")
    assert run["cost"] == round((100 * 5 + 1000 * 8 + 1449 * 30) / 1e6, 2) and run["costMeasured"]
    saved = json.loads((look / "rounds" / "round-1" / "run.json").read_text())
    assert saved["tiles"][0]["notes"] == ["the white is too strong"] and saved["drawn"] == 1
    manifest = json.loads((kits / "changes" / "2026-12-18-redraw-ny-MW-round-1.json").read_text())
    import send_kit_change
    assert not send_kit_change.validate(manifest), send_kit_change.validate(manifest)
    assert manifest["affects"] == ["picture:corn:classic"]
    # The new picture's hash differs from the rejected one: open again, and off the work order.
    built["tiles"][0]["art"][1]["imageData"] = b64((base / "ny-demo" / "art-classic" / "corn.heic").read_bytes())
    assert work_order(kits, "ny-MW", built)[0] == [], "a redrawn picture is open, not still flagged"
    assert next_round(look) == 2
    print("redraw_kit self-test: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
