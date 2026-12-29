#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Mark Lucovsky
"""Shared by the kit review loop (docs/design-malawi-launch.md, "The review loop").

A kit is reviewed word by word, in three parts: its **picture**, its
**label** (with what it says), and its **sound**. An approval is bound to
what was approved — a hash of the picture's bytes, the label text, the clip's
bytes — so a part that changes after it was approved is open again.

The state of every part lives beside the kit's source, in
`kits/<id>/review-state.json`:

    {"dress": {"label":   {"status": "approved", "value": "<hash>", "round": "2026.12.1"},
               "picture": {"status": "rejected", "value": "<hash>", "round": "2026.12.1",
                           "notes": ["Amara: this dress reads Nigerian"]},
               "sound":   {"status": "fixed", ...}}}

`status` is `approved`, `rejected` (needs new work), or `fixed` (a reviewer
gave the correction; it is in the source and waits for an approval).

**The look is reviewed too**, ahead of the words: each dimension of its
description (`looks/<id>/look.json`, people, hair, dress, homes, food…) and
each tile's subject line (`looks/<id>/subjects.json`) is an item with one
part, `text`, keyed `look:<dimension>` or `subject:<tile>`. Their state is
`looks/<id>/review-state.json`. A fixed description means pictures drawn
under the old one need redrawing: `looks/<id>/redraw.json` holds key →
the picture hash at the time, and a picture reads `redraw` until its art
changes (then it is open again, for a fresh look).

Standard library only.
"""
from __future__ import annotations

import csv
import hashlib
import io
import json
from pathlib import Path

PARTS = ("picture", "label", "sound")   # the first format; now picture:<imageSet>, see parts()
LOOK_PARTS = ("text",)
REDRAW_FILE = "redraw.json"
STATE_FILE = "review-state.json"
PICTURE_SETS = ("playful_3d", "classic")


def digest(*parts):
    h = hashlib.sha256()
    for p in parts:
        h.update(p.encode("utf-8") if isinstance(p, str) else p)
        h.update(b"\x00")
    return h.hexdigest()[:16]


def label_sources(kit, base):
    """The kit's labels.csv files, in order, as paths."""
    sources = kit["labels"] if isinstance(kit.get("labels"), list) else [kit.get("labels")]
    return [base / (s if isinstance(s, str) else s["csv"]) for s in sources if s]


def csv_rows(path):
    """`[(line_index, header, row)]` for the data rows of a labels.csv, keeping
    where each sits so a fix rewrites only its own line."""
    lines = path.read_text().splitlines()
    header, out = None, []
    for i, line in enumerate(lines):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        row = next(csv.reader([line]))
        if header is None:
            header = row
            continue
        out.append((i, header, dict(zip(header, row + [""] * (len(header) - len(row))))))
    return out


def english_names(kit, base):
    """key → the English word, from the `english` column."""
    names = {}
    for path in label_sources(kit, base):
        for _, _, row in csv_rows(path):
            key = row.get("key", "").strip()
            if key and not key.startswith("page:") and row.get("english"):
                names.setdefault(key, row["english"].strip())
    return names


def items(built, english=None, extra_keys=()):
    """The words a kit asks a reviewer about, from the built `.blasterkit`:
    every word it labels, pictures or voices, and every word on its boards
    (`extra_keys`): a language kit translates its whole library, whether or not
    a word has a picture of the look. Each carries its parts' current values
    and their hashes."""
    english = english or {}
    labels = built.get("labels") or {}
    look = built["kit"].get("look") or ""
    tiles = {t["key"]: t for t in built.get("tiles") or []}
    out = []
    for key in sorted(set(labels) | set(tiles) | set(extra_keys)):
        tile = tiles.get(key, {})
        art = [a for a in tile.get("art", []) if (a.get("look") or "") in (look, "")]
        art.sort(key=lambda a: PICTURE_SETS.index(a["imageSet"]) if a["imageSet"] in PICTURE_SETS else 9)
        voice = built["kit"].get("voice") or None
        clips = [c for c in tile.get("audio", []) if voice is None or c.get("voiceKey") == voice]
        entry = labels.get(key) or {}
        item = {"key": key, "english": english.get(key) or tile.get("displayName") or key.replace("_", " "),
                "label": entry.get("label", ""), "says": entry.get("says", ""),
                "art": art, "clip": clips[0] if clips else None}
        has_look = any((a.get("look") or "") == look for a in art) if look else bool(art)
        item["hash"] = {
            # Each look's picture is its own part: looks are drawn and judged
            # separately (Classic first, then Playful 3D, say).
            **{f"picture:{a['imageSet']}": digest(a["imageData"]) for a in art},
            # A language kit asks about every word's label, an empty one
            # included: the team supplies it with Fix. A look kit has none.
            "label": digest(item["label"], item["says"]) if "labels" in built else None,
            "sound": digest(item["clip"]["audioData"]) if item["clip"] else None,
            # Whether a word gets the look's picture is the kit's picture
            # scope (picture_scope), decided on the Scope page, not a part.
        }
        item["hasLook"] = has_look
        out.append(item)
    return out


def load_state(base):
    path = base / STATE_FILE
    return json.loads(path.read_text()) if path.exists() else {}


def save_state(base, state):
    (base / STATE_FILE).write_text(json.dumps(state, indent=1, sort_keys=True, ensure_ascii=False) + "\n")


def parts(item):
    """The parts a word has, in card order: each look's picture, then label,
    sound, and whether it needs the look."""
    return [p for p, h in item["hash"].items() if h is not None]


def is_word_part(part):
    return part in ("label", "sound", "needs-look", "picture") or part.startswith("picture:")


def redraw_hash(redraw, key, part):
    """The picture hash `redraw.json` marked for redraw, or None. The file is
    key → {imageSet: hash}; a bare hash (the first format) is ignored."""
    entry = (redraw or {}).get(key)
    return entry.get(part.split(":", 1)[1]) if isinstance(entry, dict) and part.startswith("picture:") else None


def status(state, item, part, redraw=None):
    """`approved`, `rejected`, `fixed`, `redraw` or `open` for one part, as it
    stands now: an approval of something since changed is `open` again, and so
    is a rejected picture that has been drawn again."""
    if item["hash"].get(part) is None:
        return None
    if redraw_hash(redraw, item["key"], part) == item["hash"][part]:
        return "redraw"
    held = state.get(item["key"], {}).get(part)
    if held and held["status"] == "rejected" and part.startswith("picture:") \
            and held.get("value") and held["value"] != item["hash"][part]:
        return "open"
    if not held:
        return "open"
    if held["status"] == "approved" and held.get("value") != item["hash"][part]:
        return "open"
    return held["status"]


def all_approved(built, state):
    """True when every part of every word is approved as it stands."""
    return all(status(state, item, part) in (None, "approved") for item in items(built) for part in parts(item)
               if part != "needs-look")


# ---- The kit's own words.csv: words no other table of the kit holds ----

# The most one run may spend on a kit's key, unless its kit.json says otherwise
# (`"maxUsd": {"redraw": 10}`). Whoever pays for the kit sets it.
MAX_USD = {"redraw": 5.0, "translate": 2.0}


def max_usd(kit, what):
    return float((kit.get("maxUsd") or {}).get(what, MAX_USD[what]))


WORDS_CSV = "words.csv"
WORDS_HEADER = ("# Words this kit adds in review: their labels, written on the review site, and\n"
                "# the pictures drawn for them when they join the picture scope. A word another\n"
                "# table holds is corrected there; only its new picture may land here.\n"
                "key,label,says,art\n")


# Machine translation: a starting point, in its own table, listed last so any
# person's label (another table, words.csv) wins. tools/translate_kit.py writes
# it; a word a person fixes or approves leaves it for words.csv.
MACHINE_CSV = "machine/labels.csv"
MACHINE_HEADER = ("# Machine-translated labels: a STARTING POINT, not reviewed by a speaker.\n"
                  "# Written by tools/translate_kit.py; a word leaves this table when a person\n"
                  "# approves or fixes it (it moves to words.csv). Listed last in kit.json labels.\n"
                  "key,label,says,english,source,confidence\n")


def is_machine(path):
    return Path(path).as_posix().endswith(MACHINE_CSV)


def machine_rows(kit, base):
    """key → {label, says, source, confidence} from the kit's machine table."""
    path = Path(base) / MACHINE_CSV
    if not path.exists():
        return {}
    return {r["key"].strip(): {k: (r.get(k) or "").strip() for k in ("label", "says", "source", "confidence")}
            for _, _, r in csv_rows(path) if (r.get("key") or "").strip() and (r.get("label") or "").strip()}


def drop_machine_row(base, key):
    """Take `key` out of the machine table (a person has the word now)."""
    path = Path(base) / MACHINE_CSV
    if not path.exists():
        return False
    lines = path.read_text().splitlines()
    hit = [i for i, _, r in csv_rows(path) if (r.get("key") or "").strip() == key]
    for i in reversed(hit):
        del lines[i]
    if hit:
        path.write_text("\n".join(lines) + "\n")
    return bool(hit)


def words_row(kit, base, key, **fields):
    """Set `fields` (label, says, art) on `key`'s row of the kit's words.csv,
    adding the row, the file, and its place (last) in kit.json `labels` as
    needed. Changes `kit` in memory; the caller writes kit.json. Returns the path."""
    import csv as _csv, io as _io
    path = Path(base) / WORDS_CSV
    if not path.exists():
        path.write_text(WORDS_HEADER)
    listed = kit.get("labels")
    listed = listed if isinstance(listed, list) else ([listed] if listed else [])
    if not any((s if isinstance(s, str) else s.get("csv")) == WORDS_CSV for s in listed):
        # Before the machine table, so a person's word wins over the machine's.
        at = next((i for i, s in enumerate(listed) if (s if isinstance(s, str) else s.get("csv")) == MACHINE_CSV), len(listed))
        kit["labels"] = listed[:at] + [WORDS_CSV] + listed[at:]
    lines = path.read_text().splitlines()
    header = next(l for l in lines if l and not l.startswith("#")).split(",")
    rows = {i: r for i, _, r in csv_rows(path)}
    at = next((i for i, r in rows.items() if (r.get("key") or "").strip() == key), None)
    row = dict(rows[at]) if at is not None else {"key": key}
    row.update({k: v for k, v in fields.items() if v is not None})
    buf = _io.StringIO()
    _csv.writer(buf, lineterminator="").writerow([row.get(h, "") for h in header])
    if at is None:
        lines.append(buf.getvalue())
    else:
        lines[at] = buf.getvalue()
    path.write_text("\n".join(lines) + "\n")
    return path


# ---- Picture scope: which words get the look's pictures ----

def people_keys(app):
    """The words whose BlasterAI picture shows people: the Classic tiles whose
    dark-skin variant differs from the light one (the tone variants recolour
    skin and nothing else), from the app's claudeBlast/TileImageSets."""
    tiles = Path(app) / "claudeBlast" / "TileImageSets"
    out = set()
    for dark in tiles.glob("clsmd_*.heic"):
        key = dark.name[len("clsmd_"):-len(".heic")]
        light = tiles / f"cls_{key}.heic"
        if light.exists() and (light.stat().st_size != dark.stat().st_size or light.read_bytes() != dark.read_bytes()):
            out.add(key)
    return out


def picture_scope(kit, board_keys, people):
    """The words that get the look's pictures, as the boards are now: the
    scope's rule ("people": every board word whose picture shows people; "none":
    only the words in `add`), plus its `add`, minus its `remove`. A kit with no `pictureScope` keeps the words
    that already have the look's art (the caller passes those as `add`)."""
    spec = kit.get("pictureScope") or {}
    board_keys = set(board_keys)
    chosen = set()
    if spec.get("rule") == "people":
        chosen |= set(people) & board_keys
    chosen |= set(spec.get("add") or [])
    chosen -= set(spec.get("remove") or [])
    return chosen


def scope_part(part):
    """`add:<word>`, `remove:<word>` or `draw:<word>` → (verb, word), else None."""
    verb, _, word = part.partition(":")
    return (verb, word) if verb in ("add", "remove", "draw") and word else None


def is_look_key(key):
    return key.startswith(("look:", "subject:"))


def look_dir(kits, kit):
    """`looks/<id>/` for a kit's look, or None when it has none."""
    look = kit.get("look") or ""
    path = Path(kits) / "looks" / look
    return path if look and (path / "look.json").exists() else None


def kit_items(kit):
    """The kit's own reviewable text: its goal (kit.json `goal`), part `text`,
    key `kit:goal`. An empty goal is reviewable too: writing one is a fix."""
    text = (kit.get("goal") or "").strip()
    return [{"key": "kit:goal", "kind": "goal", "title": "Goal", "text": text, "hash": {"text": digest(text)}}]


def is_kit_key(key):
    return key in ("kit:goal", "kit:scope")


def look_items(look, subjects):
    """The look's reviewable text: each dimension of its description, then
    each tile's subject line. One part each, `text`."""
    out = []
    for dim in look.get("dimensions", []):
        out.append({"key": f"look:{dim['key']}", "kind": "dimension", "title": dim.get("title", dim["key"]),
                    "base": dim.get("base", ""), "text": dim.get("text", ""),
                    "hash": {"text": digest(dim.get("text", ""))},
                    # Not written yet: the site offers Write, with what to say in it.
                    **({} if dim.get("text") else {"empty": True, "prompt": dim.get("prompt", "")})})
    for tile in sorted(subjects):
        out.append({"key": f"subject:{tile}", "kind": "subject", "tile": tile, "text": subjects[tile],
                    "hash": {"text": digest(subjects[tile])}})
    return out


def style_text(look, base):
    """The style description a drawing round sends for one base: the
    look's dimensions (those for every base, then this base's own)."""
    dims = [d.get("text", "") for d in look.get("dimensions", []) if d.get("base", "") in ("", base)]
    return " ".join(t for t in dims if t)


def described(look):
    """True once any part of the look's description is written: nothing can be
    drawn from an empty one."""
    return any(d.get("text") for d in look.get("dimensions", []))


def load_redraw(look_path):
    path = look_path / REDRAW_FILE if look_path else None
    return json.loads(path.read_text()) if path and path.exists() else {}


def board_outline(board, system_row=None):
    """What the review page needs to draw a board: its pages as grids of
    keys, without pictures. Row 1 is the board's own `<row>` page when it has
    one, else the app's inherited system row (`system_row`, from
    page_templates.json)."""
    pages, row = [], None
    for page in board.get("pages", []):
        cells = [{"key": t.get("key", ""), **({"link": t["link"]} if t.get("link") else {})}
                 for t in page.get("tiles", [])]
        if page["key"] == "<row>":
            row = {"cells": cells, "placement": page.get("barPlacement", "top")}
            continue
        pages.append({"key": page["key"], "name": page.get("displayName") or
                      page["key"].replace("_", " ").capitalize(), "cells": cells})
    if row is None and system_row:
        row = {"cells": [{"key": c["key"], "link": c.get("page", "")} for c in system_row], "placement": "top"}
    return {"slug": board.get("slug") or board.get("id", ""), "name": board.get("name", ""),
            "designedFor": board.get("designedFor", ""), "home": board.get("homePageKey", "home"),
            "row": row, "pages": pages}
