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
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit_review  # noqa: E402

SET_TAG = {"playful_3d": "p3d", "classic": "classic"}


def to_jpeg(data, out, size):
    """Picture bytes (HEIC or PNG) → a JPEG at most `size` px: with sips on a
    Mac, else with Pillow and pillow-heif (the kit repo's CI, on Linux)."""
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


def round_data(built, english, state, convert=True, out=None, size=320, look=None, boards=(),
               changes=()):
    """`round.json` as a dict, writing assets under `out` when given.

    `look` is `{"path", "look", "subjects", "state", "redraw"}` for the kit's
    look (kit_review.look_dir), `boards` are board outlines
    (kit_review.board_outline) and `changes` the kit repo's change manifests."""
    kit = built["kit"]
    redraw = (look or {}).get("redraw") or {}
    subjects = (look or {}).get("subjects") or {}
    words = []
    for item in kit_review.items(built, english):
        key = item["key"]
        pictures = []
        for art in item["art"]:
            name = f"pictures/{key}-{SET_TAG.get(art['imageSet'], art['imageSet'])}.jpg"
            if out is not None:
                (out / "pictures").mkdir(parents=True, exist_ok=True)
                data = base64.b64decode(art["imageData"])
                if convert:
                    to_jpeg(data, out / name, size)
                else:
                    (out / name).write_bytes(data)
            pictures.append({"set": art["imageSet"], "url": name})
        sound = None
        if item["clip"]:
            sound = f"sounds/{key}.m4a"
            if out is not None:
                (out / "sounds").mkdir(parents=True, exist_ok=True)
                (out / sound).write_bytes(base64.b64decode(item["clip"]["audioData"]))
        held = state.get(key, {})
        words.append({
            "key": key, "english": item["english"], "label": item["label"], "says": item["says"],
            "pictures": pictures, "sound": sound,
            "hash": {p: h for p, h in item["hash"].items() if h},
            "parts": kit_review.parts(item), "hasLook": item.get("hasLook", False),
            "status": {p: kit_review.status(state, item, p, redraw) for p in kit_review.parts(item)},
            "notes": {p: held[p].get("notes", []) for p in kit_review.parts(item) if held.get(p, {}).get("notes")},
            **({"subject": subjects[key]} if key in subjects else {}),
        })
    data = {"kit": kit["id"], "version": kit["version"], "name": kit["name"],
            "language": kit.get("language", ""), "look": kit.get("look", ""), "voice": kit.get("voice", ""),
            "published": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"), "words": words,
            "boards": list(boards),
            "changes": sorted(({k: c.get(k) for k in ("slug", "kind", "title", "summary", "date", "cost",
                                                      "tiles", "lessons", "missing") if c.get(k) is not None}
                               for c in changes), key=lambda c: c.get("date", ""), reverse=True)}
    if look:
        data["lookReview"] = look_data(look, words, out, size, convert)
    return data


def look_data(look, words, out, size, convert):
    """The look section: its dimensions and subjects to review, its anchors
    and its probe rounds (read-only history)."""
    spec, state, path = look["look"], look.get("state") or {}, look.get("path")
    pictures = {w["key"]: w["pictures"] for w in words}
    items = []
    for item in kit_review.look_items(spec, look.get("subjects") or {}):
        held = state.get(item["key"], {})
        entry = {k: item[k] for k in ("key", "kind", "title", "base", "text", "tile") if k in item}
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


SYSTEM_ROW = Path(__file__).resolve().parent.parent / "claudeBlast" / "Resources" / "page_templates.json"


def load_board(path):
    """An outline (kit_review.board_outline) as is, or one made from a board."""
    data = json.loads(Path(path).read_text())
    if "pages" in data and data["pages"] and "cells" in data["pages"][0]:
        return data
    row = json.loads(SYSTEM_ROW.read_text()).get("systemRow") if SYSTEM_ROW.exists() else None
    return kit_review.board_outline(data, row)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("kit", nargs="?", help="the kit's kit.json, in the kit repo")
    ap.add_argument("--built", help="the .blasterkit built from it (tools/build_kit.py)")
    ap.add_argument("--site", help="the review site folder (default: <kit repo>/review)")
    ap.add_argument("--size", type=int, default=320)
    ap.add_argument("--board", action="append", default=[],
                    help="a board to navigate by: an outline JSON or a .blasterboard "
                         "(default: every boards/*.json in the kit repo)")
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
    board_files = [Path(b) for b in args.board] or sorted((kits / "boards").glob("*.json"))
    boards = [load_board(f) for f in board_files]
    changes = [json.loads(f.read_text()) for f in sorted((kits / "changes").glob("*.json"))]
    data = round_data(built, kit_review.english_names(kit, base), kit_review.load_state(base), out=out,
                      size=args.size, look=look, boards=boards, changes=changes)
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
    assert words["eat"]["status"] == {"label": "open", "needs-look": "open"} and words["eat"]["pictures"] == []
    built["tiles"].append({"key": "cow", "art": [{"imageSet": "classic", "imageData": pic, "look": "MW"}]})
    cow = {w["key"]: w for w in round_data(built, {}, {})["words"]}["cow"]
    assert cow["label"] == "" and cow["status"]["label"] == "open", "a word with no label yet can be given one"
    assert (tmp / d["sound"]).read_bytes() == b"clip-bytes"
    assert (tmp / d["pictures"][0]["url"]).exists()
    assert not kit_review.all_approved(built, state)
    print("publish_review self-test: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
