#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Mark Lucovsky
"""Open a review round for a kit: write the page's data for one kit version.

    python3 tools/publish_review.py ~/src/blasterai-kits/kits/ny-MW/kit.json \\
        --built build/ny-MW.blasterkit

    python3 tools/publish_review.py --self-test

Writes `review/rounds/<kit>/<version>/` in the kit repo (beside `kits/`):
`round.json`, and the pictures (JPEG, browsers do not all show HEIC) and
clips it names. Each word carries its parts' hashes and where each stands
(`kit_review.status`), so the page can show what is still open and what
changed since the last round. Rounds are not committed; they are deployed
with the page:

    cd ~/src/blasterai-kits/review && npx --yes wrangler@4.131.1 pages deploy . \\
        --project-name blasterai-review      # from inside review/: wrangler finds functions/ there

A reviewer opens `https://review.blasterai.app/?round=<kit>/<version>&t=<token>`.
docs/design-malawi-launch.md, "The review loop".
"""
from __future__ import annotations

import argparse
import base64
import json
import re
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit_review  # noqa: E402
import redraw_kit  # noqa: E402

SET_TAG = {"playful_3d": "p3d", "classic": "classic"}


def to_jpeg(data, out, size):
    """Picture bytes (HEIC or PNG) → a JPEG at most `size` px: with sips on a
    Mac, else with Pillow and pillow-heif (the kit repo's CI, on Linux).
    An `out` ending .webp keeps the picture's transparency instead (the
    Classic set's cut-outs, drawn straight onto a tile's colour)."""
    if str(out).endswith(".webp"):
        return to_webp(data, out, size)
    if not shutil.which("sips"):
        import io
        from PIL import Image
        import pillow_heif
        pillow_heif.register_heif_opener()
        img = Image.open(io.BytesIO(data))
        img.thumbnail((size, size))
        if img.mode in ("RGBA", "LA", "P"):
            img = img.convert("RGBA")
            flat = Image.new("RGB", img.size, "white")
            flat.paste(img, mask=img.split()[-1])
            img = flat
        img.convert("RGB").save(out, "JPEG", quality=82)
        return
    with tempfile.NamedTemporaryFile(suffix=".img", delete=False) as tmp:
        tmp.write(data)
    try:
        subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "82", "-Z", str(size),
                        tmp.name, "--out", str(out)], check=True, capture_output=True)
    finally:
        Path(tmp.name).unlink(missing_ok=True)


def to_webp(data, out, size):
    """Picture bytes → a WebP at most `size` px, its alpha kept: a fifth of a
    PNG's size. Pillow writes it; on a Mac sips decodes the HEIC first."""
    import io
    from PIL import Image
    if shutil.which("sips"):
        with tempfile.TemporaryDirectory() as d:
            src, png = Path(d) / "in.img", Path(d) / "out.png"
            src.write_bytes(data)
            subprocess.run(["sips", "-s", "format", "png", "-Z", str(size), str(src), "--out", str(png)],
                           check=True, capture_output=True)
            img = Image.open(png)
            img.load()
    else:
        import pillow_heif
        pillow_heif.register_heif_opener()
        img = Image.open(io.BytesIO(data))
        img.thumbnail((size, size))
    img.save(out, "WEBP", quality=82, method=6)


def round_data(built, english, state, convert=True, out=None, size=320, look=None, boards=(),
               changes=(), history=None, base_art=None, extra=None, people=(), base_size=256, classes=None, machine=None,
               alpha_sets=()):
    """`round.json` as a dict, writing assets under `out` when given.

    `look` is `{"path", "look", "subjects", "state", "redraw"}` for the kit's
    look (kit_review.look_dir), `boards` are board outlines
    (kit_review.board_outline) and `changes` the kit repo's change manifests.
    Pictures in `alpha_sets` are written as WebPs, their transparency kept;
    the rest as JPEGs."""
    ext = lambda set_name: "webp" if convert and set_name in alpha_sets else "jpg"
    kit = built["kit"]
    redraw = (look or {}).get("redraw") or {}
    subjects = (look or {}).get("subjects") or {}
    words = []
    jobs = []           # (bytes, path, size): pictures to convert, in parallel at the end
    on_boards = board_keys(boards)
    with_art = {i["key"] for i in kit_review.items(built) if i.get("hasLook")}
    spec = kit.get("pictureScope")
    # No scope written yet: the words already drawn are the scope.
    scope = kit_review.picture_scope(kit, on_boards, people) if spec else with_art
    added, removed = set((spec or {}).get("add") or []), set((spec or {}).get("remove") or [])

    def why(key):
        """Why a word is in the picture scope, or why not."""
        if key in removed:
            return "removed"
        if key in added or (not spec and key in scope):
            return "added"
        if key in scope:
            return "people"
        return "none"
    for item in kit_review.items(built, english, extra_keys=on_boards):
        key = item["key"]
        pictures = []
        for art in item["art"]:
            name = f"pictures/{key}-{SET_TAG.get(art['imageSet'], art['imageSet'])}.{ext(art['imageSet'])}"
            if out is not None:
                (out / "pictures").mkdir(parents=True, exist_ok=True)
                data = base64.b64decode(art["imageData"])
                if convert:
                    jobs.append((data, out / name, size))
                else:
                    (out / name).write_bytes(data)
            pictures.append({"set": art["imageSet"], "url": name})
        sound = None
        if item["clip"]:
            sound = f"sounds/{key}.m4a"
            if out is not None:
                (out / "sounds").mkdir(parents=True, exist_ok=True)
                (out / sound).write_bytes(base64.b64decode(item["clip"]["audioData"]))
        base = []
        for set_name, src in (base_art or {}).get(key, []):
            name = f"pictures/{key}-base-{SET_TAG.get(set_name, set_name)}.{ext(set_name)}"
            if out is not None:
                (out / "pictures").mkdir(parents=True, exist_ok=True)
                jobs.append((src.read_bytes(), out / name, base_size)) if convert else shutil.copy2(src, out / name)
            base.append({"set": set_name, "url": name})
        events = (history or {}).get(key, [])
        held = state.get(key, {})
        words.append({
            "key": key, "english": item["english"], "label": item["label"], "says": item["says"],
            "pictures": pictures, "sound": sound,
            "hash": {p: h for p, h in item["hash"].items() if h},
            "parts": kit_review.parts(item), "hasLook": item.get("hasLook", False),
            "inScope": key in scope, "people": key in people, "onBoard": key in on_boards, "why": why(key),
            "cls": (classes or {}).get(key, ("kit", ""))[0] or "kit", "pos": (classes or {}).get(key, ("", ""))[1],
            # The label came from the machine table (a starting point) only when
            # the kit shows the machine's text: a person's word anywhere wins.
            **({"labelSource": "machine", "confidence": (machine or {})[key].get("confidence") or "sure"}
               if (machine or {}).get(key) and item["label"] and (machine or {})[key]["label"] == item["label"] else {}),
            "status": {p: kit_review.status(state, item, p, redraw) for p in kit_review.parts(item)},
            "notes": {p: held[p].get("notes", []) for p in kit_review.parts(item) if held.get(p, {}).get("notes")},
            **({"subject": subjects[key]} if key in subjects else {}),
            **({"base": base} if base else {}),
            **({"history": events} if events else {}),
            "revisions": revisions(events),
        })
    if jobs:
        from concurrent.futures import ThreadPoolExecutor
        with ThreadPoolExecutor(8) as pool:
            list(pool.map(lambda j: to_jpeg(*j), jobs))
    data = {"kit": kit["id"], "version": kit["version"], "name": kit["name"],
            "language": kit.get("language", ""), "look": kit.get("look", ""), "voice": kit.get("voice", ""),
            "published": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"), "words": words,
            "boards": list(boards),
            "pictureScope": spec or {"rule": None, "add": sorted(with_art)},
            "speech": {**SPEECH_DEFAULT, **(kit.get("speech") or {})},
            **(extra or {}),
            "changes": sorted(({k: c.get(k) for k in ("slug", "kind", "title", "summary", "date", "cost",
                                                      "tiles", "lessons", "missing", "pr") if c.get(k) is not None}
                               for c in changes), key=lambda c: c.get("date", ""), reverse=True)}
    if look:
        data["lookReview"] = look_data(look, words, out, size, convert)
    return data


# How a kit speaks, until its kit.json says (docs/design-malawi-launch.md):
# no device voice, silent when a word has no clip, every word wanted, no gate.
SPEECH_DEFAULT = {"runtimeTTS": "none", "fallback": "silent", "required": "all", "gate": False}


def board_keys(boards):
    """Every word on the boards (outlines), system row included; no spacers."""
    keys = set()
    for b in boards:
        cells = [c for p in b.get("pages", []) for c in p.get("cells", [])] + list((b.get("row") or {}).get("cells", []))
        keys |= {c["key"] for c in cells if c.get("key") and not c["key"].startswith("<")}
    return keys


def look_data(look, words, out, size, convert):
    """The look section: its dimensions and subjects to review, its anchors
    and its probe rounds (read-only history)."""
    spec, state, path = look["look"], look.get("state") or {}, look.get("path")
    pictures = {w["key"]: w["pictures"] for w in words}
    items = []
    for item in kit_review.look_items(spec, look.get("subjects") or {}):
        held = state.get(item["key"], {})
        entry = {k: item[k] for k in ("key", "kind", "title", "base", "text", "tile", "empty", "prompt") if k in item}
        entry["hash"] = item["hash"]
        entry["status"] = {"text": kit_review.status(state, item, "text")}
        if held.get("text", {}).get("notes"):
            entry["notes"] = {"text": held["text"]["notes"]}
        if item["kind"] == "subject":
            entry["pictures"] = pictures.get(item["tile"], [])
        items.append(entry)
    anchors = {}
    for base, conf in (spec.get("bases") or {}).items():
        a = conf.get("anchors") or {}
        a = {"keys": a} if isinstance(a, list) else a
        if a.get("keys"):
            anchors[base] = {"note": a.get("note", ""), "list": [
                {"key": k, "pictures": [p for p in pictures.get(k, []) if p["set"] == base] if a.get("kept") else []}
                for k in a["keys"]]}
    rounds = []
    for folder in sorted((path / "rounds").glob("round-*"), key=lambda f: f.name) if path else []:
        notes = folder / "notes.md"
        entry = {"round": folder.name, "notes": notes.read_text() if notes.exists() else "", "images": []}
        for img in sorted(folder.glob("*.jpg")):
            name = f"rounds/{folder.name}-{img.name}"
            entry["images"].append(name)
            if out is not None:
                (out / "rounds").mkdir(parents=True, exist_ok=True)
                if convert:
                    to_jpeg(img.read_bytes(), out / name, 1400)
                else:
                    shutil.copy2(img, out / name)
        rounds.append(entry)
    return {"id": spec.get("id", ""), "name": spec.get("name", ""), "version": spec.get("version"),
            "items": items, "anchors": anchors, "history": spec.get("history", []), "rounds": rounds}


# ---- The workbench: what each word has been through ----

APP = Path(__file__).resolve().parent.parent
BASE_PREFIX = {"classic": "cls", "playful_3d": "p3d"}   # the app's own pictures, before any look


def base_pictures(keys, app=APP):
    """key → [(imageSet, path)]: BlasterAI's shipped picture of each word in the
    two base sets (claudeBlast/TileImageSets), the starting point of a look."""
    out = {}
    for key in keys:
        found = [(s, app / "claudeBlast" / "TileImageSets" / f"{p}_{key}.heic") for s, p in BASE_PREFIX.items()]
        found = [(s, f) for s, f in found if f.exists()]
        if found:
            out[key] = found
    return out


def revisions(events):
    """imageSet → how many times this word was drawn in it."""
    out = {}
    for e in events:
        if e["kind"] == "drawn":
            out[e["set"]] = out.get(e["set"], 0) + 1
    return out


def load_prs(path):
    """branch → PR number, from `gh pr list --state all --json number,headRefName`."""
    if not path or not Path(path).exists():
        return {}
    return {p["headRefName"]: p["number"] for p in json.loads(Path(path).read_text())}


def word_classes(app=APP):
    """key → (word class, part of speech), from the app's vocabulary and its
    word_classes.json (the app's own source of truth for both)."""
    res = Path(app) / "claudeBlast" / "Resources"
    try:
        vocab = json.loads((res / "vocabulary.json").read_text())
        pos = {c["name"]: c.get("partOfSpeech", "") for c in json.loads((res / "word_classes.json").read_text())["classes"]}
    except (OSError, ValueError, KeyError):
        return {}
    # A word's own part of speech (parts_of_speech.json) wins over its class's.
    try:
        own = {k: part for part, keys in json.loads((res / "parts_of_speech.json").read_text()).items()
               if isinstance(keys, list) for k in keys}
    except (OSError, ValueError):
        own = {}
    return {v["key"]: (v.get("wordClass", ""), own.get(v["key"]) or pos.get(v.get("wordClass", ""), "")) for v in vocab}


def drawing_costs(look_path):
    """What drawing the look's pictures has cost, per style: {set: {"measured",
    "estimated", "pictures", "rounds": [{"round", "usd", "how", "pictures"}],
    "unrecorded": [round]}}. redraw_kit's rounds measure each picture; the
    earlier, backfilled rounds kept only an estimate string ("≈ $0.86 …", or a
    round total on its last run), and some kept nothing."""
    out = {}
    def entry(s):
        return out.setdefault(s, {"measured": 0.0, "estimated": 0.0, "pictures": 0, "rounds": [], "unrecorded": []})
    for run_file in sorted((look_path / "rounds").glob("round-*/run.json"), key=lambda f: int(f.parent.name.split("-")[-1]))\
            if look_path else []:
        rnd = run_file.parent.name
        runs = (lambda d: d if isinstance(d, list) else [d])(json.loads(run_file.read_text()))
        per = {}       # set → [usd, how, pictures]
        for run in runs:
            if run.get("tiles"):          # redraw_kit: measured per picture
                for t in run["tiles"]:
                    if t.get("ok", True):
                        r = per.setdefault(t["imageSet"], [0.0, "measured" if run.get("costMeasured") else "estimated", 0])
                        r[0] += float(t.get("cost") or 0)
                        r[2] += 1
                continue
            s = "classic" if str(run.get("base", "")).startswith("classic") else "playful_3d"
            r = per.setdefault(s, [0.0, None, 0])
            r[2] += len(run.get("keys") or [])
            m = re.search(r"\$\s*([0-9]+(?:\.[0-9]+)?)", str(run.get("cost") or ""))
            if m:
                usd = float(m.group(1))
                if "total" in str(run["cost"]):     # the round's total, given once
                    r[0] = usd
                else:
                    r[0] += usd
                r[1] = "estimated"
        for s, (usd, how, n) in per.items():
            e = entry(s)
            e["pictures"] += n
            if how is None:
                e["unrecorded"].append(rnd)
                continue
            e[how] += usd
            e["rounds"].append({"round": rnd, "usd": round(usd, 2), "how": how, "pictures": n})
    for e in out.values():
        e["measured"], e["estimated"] = round(e["measured"], 2), round(e["estimated"], 2)
    return out


def word_history(kits, kit, look_path, changes, prs):
    """key → events, newest first: each drawing round that drew it (from the
    rounds' run.json, both the backfilled and redraw_kit's form), each
    reviewer's answer on it (reviews/), and each change that names it, with
    the pull request it came in by when known."""
    events = {}
    add = lambda key, e: events.setdefault(key, []).append(e)
    for run_file in sorted((look_path / "rounds").glob("round-*/run.json")) if look_path else []:
        rnd = run_file.parent.name
        for run in (lambda d: d if isinstance(d, list) else [d])(json.loads(run_file.read_text())):
            if run.get("tiles"):            # redraw_kit
                for t in run["tiles"]:
                    if t.get("ok", True):
                        add(t["key"], {"kind": "drawn", "date": run.get("date", ""), "set": t["imageSet"],
                                       "round": rnd, "why": t.get("reason", ""), "notes": t.get("notes", [])})
            else:                           # the backfilled rounds
                date = (run.get("timestamps") or [""])[0]
                for k in run.get("keys") or []:
                    add(k, {"kind": "drawn", "date": date, "set": run.get("base", ""), "round": rnd})
    for f in sorted((kits / "reviews" / kit["id"]).glob("*/*.json")):
        r = json.loads(f.read_text())
        pr = prs.get(f"review/{r['kit']}-{r['version']}")
        for key, parts in r.get("items", {}).items():
            word = key.split(":", 1)[1] if key.startswith("subject:") else key
            if ":" in word:
                continue
            for part, a in parts.items():
                add(word, {"kind": "review", "date": r.get("submitted", ""), "who": r.get("reviewer", ""),
                           "part": "instruction" if key.startswith("subject:") else part,
                           "verdict": a.get("verdict"), **({"note": a["note"]} if a.get("note") else {}),
                           **({"pr": pr} if pr else {})})
    for c in changes:
        pr = c.get("pr") or prs.get(f"change/{c.get('slug', '')}")
        tiles = c.get("tiles")
        for k in tiles if isinstance(tiles, list) else []:     # some manifests give only a count
            add(k, {"kind": "change", "date": c.get("date", ""), "title": c.get("title", ""),
                    "slug": c.get("slug", ""), **({"pr": pr} if pr else {})})
    def when(e):   # dates come as Z and as local offsets; compare them as instants
        try:
            return datetime.fromisoformat(e["date"].replace("Z", "+00:00")).astimezone(timezone.utc).isoformat()
        except ValueError:
            return e["date"]
    for v in events.values():
        for e in v:
            e["date"] = when(e) if e["date"] else ""
    return {k: sorted(v, key=lambda e: e["date"], reverse=True) for k, v in events.items()}


SYSTEM_ROW = Path(__file__).resolve().parent.parent / "claudeBlast" / "Resources" / "page_templates.json"


def load_board(path):
    """An outline (kit_review.board_outline) as is, or one made from a board."""
    data = json.loads(Path(path).read_text())
    if "pages" in data and data["pages"] and "cells" in data["pages"][0]:
        return data
    row = json.loads(SYSTEM_ROW.read_text()).get("systemRow") if SYSTEM_ROW.exists() else None
    return kit_review.board_outline(data, row)


def kit_boards(kits, kit, built):
    """The boards a kit's round shows. `reviewBoards` in kit.json names outlines
    in boards/ by slug; an empty list means the kit's own boards, as built; a
    kit without the field shows every outline there."""
    named = kit.get("reviewBoards")
    if named is None:
        return [load_board(f) for f in sorted((kits / "boards").glob("*.json"))]
    if named:
        return [load_board(kits / "boards" / f"{slug}.json") for slug in named]
    return [kit_review.board_outline(b) for b in built.get("boards") or []]


def kit_changes(changes, kit):
    """The changes that concern this kit: those to its folder or its look's,
    and changes to the site made since the first of them."""
    look = kit.get("look")
    mine = (f"kits/{kit['id']}/", *([f"looks/{look}/"] if look else []))
    others = lambda f: f.startswith(("kits/", "looks/")) and not f.startswith(mine)
    own = [c for c in changes if any(f.startswith(mine) for f in c.get("files") or [])]
    if not own:
        return []
    instant = lambda c: datetime.fromisoformat(c["date"].replace("Z", "+00:00")).timestamp()
    born = min(instant(c) for c in own)
    return [c for c in changes if c in own
            or (instant(c) >= born and not any(others(f) for f in c.get("files") or []))]


def names_of(kit, look):
    """What the pages call the kit's language and look."""
    language = kit.get("languageName") or kit.get("language", "")
    return {"languageName": language, "nativeName": kit.get("nativeName") or language,
            "lookName": ((look or {}).get("look") or {}).get("name") or kit.get("look", "")}


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("kit", nargs="?", help="the kit's kit.json, in the kit repo")
    ap.add_argument("--built", help="the .blasterkit built from it (tools/build_kit.py)")
    ap.add_argument("--site", help="the review site folder (default: <kit repo>/review)")
    ap.add_argument("--size", type=int, default=320)
    ap.add_argument("--board", action="append", default=[],
                    help="a board to navigate by: an outline JSON or a .blasterboard "
                         "(default: the kit's reviewBoards, or every boards/*.json in the kit repo)")
    ap.add_argument("--prs", help="gh pr list --state all --json number,headRefName output, to link history to PRs")
    ap.add_argument("--self-test", action="store_true")
    args = ap.parse_args(argv)
    if args.self_test:
        return self_test()
    if not (args.kit and args.built):
        ap.error("kit.json and --built are required")
    kit_path = Path(args.kit).resolve()
    base = kit_path.parent
    kit = json.loads(kit_path.read_text())
    built = json.loads(Path(args.built).read_text())
    if built["kit"]["id"] != kit["id"] or built["kit"]["version"] != str(kit["version"]):
        raise SystemExit(f"--built is {built['kit']['id']} {built['kit']['version']}, "
                         f"kit.json is {kit['id']} {kit['version']}: rebuild first")
    site = Path(args.site) if args.site else base.parent.parent / "review"
    out = site / "rounds" / kit["id"] / str(kit["version"])
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)
    kits = base.parent.parent
    look = None
    look_path = kit_review.look_dir(kits, kit)
    if look_path:
        subjects_file = look_path / "subjects.json"
        look = {"path": look_path, "look": json.loads((look_path / "look.json").read_text()),
                "subjects": json.loads(subjects_file.read_text()) if subjects_file.exists() else {},
                "state": kit_review.load_state(look_path), "redraw": kit_review.load_redraw(look_path)}
    boards = [load_board(Path(b)) for b in args.board] or kit_boards(kits, kit, built)
    prs = load_prs(args.prs)
    changes = [json.loads(f.read_text()) for f in sorted((kits / "changes").glob("*.json"))]
    for c in changes:
        if prs.get(f"change/{c.get('slug', '')}"):
            c["pr"] = prs[f"change/{c['slug']}"]
    changes = kit_changes(changes, kit)
    history = word_history(kits, kit, look_path, changes, prs)
    state = kit_review.load_state(base)
    kit_items = []
    for item in kit_review.kit_items(kit):
        held = state.get(item["key"], {}).get("text", {})
        kit_items.append({**item, "status": {"text": kit_review.status(state, item, "text")},
                          **({"notes": {"text": held["notes"]}} if held.get("notes") else {})})
    extra = {"goal": kit.get("goal", ""), "kitItems": kit_items, "repo": "marklucovsky/blasterai-kits", **names_of(kit, look),
             # The scope answers already loaded: draw:<word> queued for the next drawing.
             "scopeState": {p: v.get("status") for p, v in (state.get("kit:scope") or {}).items()},
             # Controls: the app's own screens in this language. None yet for any kit.
             "controls": kit.get("controls") or {"status": "not started",
                                                 "note": "The app's caregiver screens in this language."}}
    for hero in [p / "hero.jpg" for p in (look_path, base) if p]:
        if hero.exists():
            shutil.copy2(hero, out / "hero.jpg")
            extra["hero"] = "hero.jpg"
            break
    # The scope and speech rules are kit.json's (the built kit's manifest carries neither).
    for field in ("pictureScope", "speech"):
        if kit.get(field):
            built["kit"][field] = kit[field]
    data = round_data(built, kit_review.english_names(kit, base), kit_review.load_state(base), out=out,
                      size=args.size, look=look, boards=boards, changes=changes, history=history,
                      base_art=base_pictures(sorted({t["key"] for t in built.get("tiles") or []} | board_keys(boards))),
                      extra=extra, people=kit_review.people_keys(APP), classes=word_classes(),
                      machine=kit_review.machine_rows(kit, base))
    # What the look's pictures cost so far, and what finishing the scope would.
    costs = drawing_costs(look_path)
    per_tile = redraw_kit.cost_per_tile()
    to_draw = sum(1 for w in data["words"] if w["inScope"] and not w["pictures"])
    data["cost"] = {"perTile": per_tile, "secondsPerTile": redraw_kit.SECONDS_PER_TILE,
                    "sets": {s: {**costs.get(s, {"measured": 0, "estimated": 0, "pictures": 0, "rounds": [], "unrecorded": []}),
                                 "toDraw": to_draw, "projected": round(to_draw * per_tile, 2)}
                             for s in redraw_kit.DRAW_SETS}}
    (out / "round.json").write_text(json.dumps(data, indent=1, ensure_ascii=False) + "\n")
    counts = {}
    for w in data["words"]:
        for s in w["status"].values():
            counts[s] = counts.get(s, 0) + 1
    print(f"{out}: {len(data['words'])} words; parts " + ", ".join(f"{n} {s}" for s, n in sorted(counts.items())))
    print(f"  deploy: cd {site} && npx --yes wrangler@4.131.1 pages deploy . "
          f"--project-name blasterai-review")
    print(f"  link:   https://review.blasterai.app/?round={kit['id']}/{kit['version']}&t=<reviewer token>")
    return 0


def self_test():
    pic = base64.b64encode(b"picture-bytes").decode()
    clip = base64.b64encode(b"clip-bytes").decode()
    built = {"kit": {"id": "ny-MW", "version": "1", "name": "k", "look": "MW", "voice": "ny:a"},
             "labels": {"dress": {"label": "diresi", "says": "dilesi"}, "eat": {"label": "kudya"}},
             "tiles": [{"key": "dress", "art": [{"imageSet": "classic", "imageData": pic, "look": "MW"},
                                                {"imageSet": "playful_3d", "imageData": pic, "look": "MW"},
                                                {"imageSet": "playful_3d", "imageData": pic, "look": "ZM"}],
                        "audio": [{"language": "ny", "voiceKey": "ny:a", "audioData": clip},
                                  {"language": "ny", "voiceKey": "ny:b", "audioData": clip}]}]}
    items = {i["key"]: i for i in kit_review.items(built)}
    dress = items["dress"]
    state = {"dress": {"label": {"status": "approved", "value": dress["hash"]["label"]},
                       "picture:classic": {"status": "rejected", "value": dress["hash"]["picture:classic"],
                                           "notes": ["A: reads Nigerian"]},
                       "picture:playful_3d": {"status": "approved", "value": dress["hash"]["picture:playful_3d"]},
                       "sound": {"status": "approved", "value": "stale"}}}
    tmp = Path(tempfile.mkdtemp())
    data = round_data(built, {"dress": "dress"}, state, convert=False, out=tmp)
    words = {w["key"]: w for w in data["words"]}
    d = words["dress"]
    assert [p["set"] for p in d["pictures"]] == ["playful_3d", "classic"], "MW pictures, P3D first"
    assert d["status"] == {"picture:playful_3d": "approved", "picture:classic": "rejected", "label": "approved",
                           "sound": "open"}, "each look on its own; an approval of a sound since changed is open"
    assert d["notes"] == {"picture:classic": ["A: reads Nigerian"]}
    assert words["eat"]["status"] == {"label": "open"} and words["eat"]["pictures"] == []
    # Every word on the boards is reviewed, its Chichewa at least; the scope
    # is the rule (people) plus add, minus remove; no scope yet = what is drawn.
    boards = [{"pages": [{"cells": [{"key": "dress"}, {"key": "mom"}, {"key": "<spacer>#1"}, {"key": "cup"}]}],
               "row": {"cells": [{"key": "home"}]}}]
    data = round_data(built, {}, {}, boards=boards, people={"mom", "dad"})
    ws = {w["key"]: w for w in data["words"]}
    assert {"mom", "cup", "home"} <= set(ws) and "<spacer>#1" not in ws, sorted(ws)
    assert ws["cup"]["parts"] == ["label"] and ws["cup"]["onBoard"] and not ws["cup"]["inScope"]
    assert ws["dress"]["inScope"] and not ws["mom"]["inScope"], "no pictureScope yet: the drawn words"
    assert data["speech"]["gate"] is False and data["pictureScope"]["add"] == ["dress"]
    built["kit"]["pictureScope"] = {"rule": "people", "add": ["cup"], "remove": ["dad"]}
    ws = {w["key"]: w for w in round_data(built, {}, {}, boards=boards, people={"mom", "dad"})["words"]}
    assert ws["mom"]["inScope"] and ws["cup"]["inScope"] and not ws["dress"]["inScope"]
    assert (ws["mom"]["why"], ws["cup"]["why"], ws["dad"]["why"] if "dad" in ws else "removed", ws["home"]["why"]) == \
        ("people", "added", "removed", "none")
    ws = {w["key"]: w for w in round_data(built, {}, {}, boards=boards, people={"mom"},
                                          classes={"mom": ("people", "noun")})["words"]}
    assert (ws["mom"]["cls"], ws["mom"]["pos"], ws["cup"]["cls"]) == ("people", "noun", "kit")
    labelled = next(k for k, v in built["labels"].items() if v.get("label"))
    ws = {w["key"]: w for w in round_data(built, {}, {}, machine={
        labelled: {"label": built["labels"][labelled]["label"], "confidence": "unsure"},
        "cup": {"label": "something else", "confidence": "sure"}})["words"]}
    assert (ws[labelled].get("labelSource"), ws[labelled].get("confidence")) == ("machine", "unsure")
    assert "labelSource" not in ws.get("cup", {}), "a person's label wins over the machine's"
    del built["kit"]["pictureScope"]
    built["tiles"].append({"key": "cow", "art": [{"imageSet": "classic", "imageData": pic, "look": "MW"}]})
    cow = {w["key"]: w for w in round_data(built, {}, {})["words"]}["cow"]
    assert cow["label"] == "" and cow["status"]["label"] == "open", "a word with no label yet can be given one"
    assert (tmp / d["sound"]).read_bytes() == b"clip-bytes"
    assert (tmp / d["pictures"][0]["url"]).exists()
    assert not kit_review.all_approved(built, state)
    # The workbench's history: both run.json forms, review answers (an
    # instruction's answer counts for its word), changes, PRs by branch.
    with tempfile.TemporaryDirectory() as d:
        kits = Path(d)
        rounds = kits / "looks" / "MW" / "rounds"
        (rounds / "round-1").mkdir(parents=True)
        (rounds / "round-1" / "run.json").write_text(json.dumps(
            [{"base": "playful_3d", "keys": ["corn", "boy"], "timestamps": ["2026-12-01T00:00:00Z"]}]))
        (rounds / "round-6").mkdir()
        (rounds / "round-6" / "run.json").write_text(json.dumps(
            {"date": "2026-12-17T21:00:00Z", "tiles": [{"key": "corn", "imageSet": "classic", "reason": "flagged",
                                                        "notes": ["too white"], "ok": True}]}))
        (kits / "reviews" / "ny-MW" / "1").mkdir(parents=True)
        (kits / "reviews" / "ny-MW" / "1" / "a.json").write_text(json.dumps(
            {"kit": "ny-MW", "version": "1", "reviewer": "Mark", "submitted": "2026-12-17T18:00:00Z",
             "items": {"corn": {"picture:classic": {"verdict": "flag", "note": "too white"}},
                       "subject:corn": {"text": {"verdict": "approve"}}, "look:people": {"text": {"verdict": "approve"}}}}))
        changes = [{"slug": "s1", "title": "Corn cut out", "date": "2026-12-17T14:00:00-08:00", "tiles": ["corn"]}]
        prs = {"review/ny-MW-1": 12, "change/s1": 20}
        h = word_history(kits, {"id": "ny-MW"}, kits / "looks" / "MW", changes, prs)
        kinds = [(e["kind"], e.get("pr")) for e in h["corn"]]
        assert kinds == [("change", 20), ("drawn", None), ("review", 12), ("review", 12), ("drawn", None)], kinds
        assert {e["part"] for e in h["corn"] if e["kind"] == "review"} == {"picture:classic", "instruction"}
        assert "people" not in h and revisions(h["corn"]) == {"classic": 1, "playful_3d": 1}
        assert load_prs(None) == {}
        # Costs: a backfilled estimate, a round total, a measured redraw, a round that kept nothing.
        (rounds / "round-1" / "run.json").write_text(json.dumps(
            [{"base": "playful_3d", "keys": ["corn", "boy"], "cost": "≈ $0.86 (script estimate)"}]))
        (rounds / "round-5").mkdir()
        (rounds / "round-5" / "run.json").write_text(json.dumps(
            [{"base": "classic (derive)", "keys": ["a"]}, {"base": "classic", "keys": ["b", "c"], "cost": "round 5 total $11.52 for 3"}]))
        (rounds / "round-6" / "run.json").write_text(json.dumps(
            {"costMeasured": True, "tiles": [{"key": "corn", "imageSet": "classic", "ok": True, "cost": 0.0552}]}))
        (rounds / "round-7").mkdir()
        (rounds / "round-7" / "run.json").write_text(json.dumps([{"base": "playful_3d", "keys": ["x"]}]))
        c = drawing_costs(kits / "looks" / "MW")
        assert (c["playful_3d"]["estimated"], c["playful_3d"]["unrecorded"], c["playful_3d"]["pictures"]) == (0.86, ["round-7"], 3), c
        assert (c["classic"]["estimated"], c["classic"]["measured"], c["classic"]["pictures"]) == (11.52, 0.06, 4), c
    assert word_classes()["eat"][0] == "actions" and word_classes()["and"][1] == "conjunction"
    assert base_pictures(["corn"])["corn"][0][0] == "classic", "the app's own Classic corn"
    # Two kits: each shows its own boards and changes, and its own names.
    with tempfile.TemporaryDirectory() as d:
        kits = Path(d)
        (kits / "boards").mkdir()
        for slug in ("one", "two"):
            (kits / "boards" / f"{slug}.json").write_text(json.dumps({"slug": slug, "pages": [{"key": "home", "cells": []}]}))
        own = {"boards": [{"slug": "core", "pages": [{"key": "home", "tiles": [{"key": "eat"}]}]}]}
        assert [b["slug"] for b in kit_boards(kits, {}, own)] == ["one", "two"]
        assert [b["slug"] for b in kit_boards(kits, {"reviewBoards": ["two"]}, own)] == ["two"]
        assert [b["slug"] for b in kit_boards(kits, {"reviewBoards": []}, own)] == ["core"]
    log = [{"slug": "a", "date": "2026-12-01T00:00:00Z", "files": ["kits/ny-MW/kit.json"]},
           {"slug": "b", "date": "2026-12-02T00:00:00Z", "files": ["review/app.js"]},
           {"slug": "c", "date": "2026-12-24T00:00:00Z", "files": ["kits/ja-JP/kit.json", "looks/JP/look.json"]},
           {"slug": "d", "date": "2026-12-25T00:00:00Z", "files": ["review/app.js"]}]
    assert [c["slug"] for c in kit_changes(log, {"id": "ny-MW", "look": "MW"})] == ["a", "b", "d"]
    assert [c["slug"] for c in kit_changes(log, {"id": "ja-JP", "look": "JP"})] == ["c", "d"]
    assert names_of({"language": "ja-JP", "languageName": "Japanese", "nativeName": "日本語", "look": "JP"},
                    {"look": {"name": "Japan"}}) == {"languageName": "Japanese", "nativeName": "日本語", "lookName": "Japan"}
    assert names_of({"language": "xx"}, None) == {"languageName": "xx", "nativeName": "xx", "lookName": ""}
    # A look nobody has described: each part is an item, empty, with what to write.
    blank = look_data({"look": {"id": "JP", "dimensions": [{"key": "food", "title": "Food", "text": "", "prompt": "Meals."}]}}, [], None, 0, False)
    assert blank["items"][0]["empty"] and blank["items"][0]["prompt"] == "Meals." and blank["items"][0]["status"] == {"text": "open"}
    print("publish_review self-test: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
