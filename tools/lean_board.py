#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Mark Lucovsky
"""Make a board depend on a kit: take off everything the kit already brings.

    python3 tools/lean_board.py --board tools/localization/brandis-board/brandis-board.blasterboard \\
        --kit build/ny-MW.blasterkit -o build/brandis-board-lean.blasterboard

    python3 tools/lean_board.py --self-test

A board built before kits carries its own labels, pictures and sounds. Once
the kit it was built from exists, most of that is a copy of the kit's. This
tool writes the board as it is on top of the kit (docs/design-localization-packs.md):

- `kits` names the kit first, so the app reads the kit's labels and pictures;
- a cell label or page title the same as the kit's is taken off: the kit
  supplies it, and a fix in the kit then reaches this board;
- a picture the kit has for the same word, set and look, and a sound the kit
  has for the same word, language and voice, are taken off;
- a `tiles` entry left with nothing of its own is taken off, unless the word
  is one neither the kit nor the vocabulary has.

What stays is the board's own: labels that differ from the kit's, pictures
and sounds the kit lacks, and its words. The report lists them, since that
is what the kit could take on next.

Standard library only.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
VOCABULARY = ROOT / "claudeBlast" / "Resources" / "vocabulary.json"


def lean(board, kit, system_keys):
    """`(board, report)`: `board` without what `kit` brings."""
    out = json.loads(json.dumps(board))
    kit_id = kit["kit"]["id"]
    labels = kit.get("labels") or {}
    titles = kit.get("pageTitles") or {}
    kit_tiles = {t["key"]: t for t in kit.get("tiles") or []}
    kit_art = {(t["key"], a["imageSet"], a.get("look") or "") for t in kit_tiles.values() for a in t.get("art", [])}
    kit_clips = {(t["key"], c["language"], c["voiceKey"]) for t in kit_tiles.values() for c in t.get("audio", [])}
    report = {"labels": 0, "titles": 0, "pictures": 0, "sounds": 0, "words": 0,
              "own_labels": [], "own_pictures": [], "own_sounds": [], "own_words": []}

    for page in out["pages"]:
        if page.get("displayName") and titles.get(page["key"]) == page["displayName"]:
            del page["displayName"]
            report["titles"] += 1
        for cell in page["tiles"]:
            label = cell.get("label")
            if label is None:
                continue
            if labels.get(cell.get("key"), {}).get("label") == label:
                del cell["label"]
                report["labels"] += 1
            else:
                report["own_labels"].append(f"{cell['key']}={label}")

    kept = []
    for tile in out.get("tiles") or []:
        key = tile["key"]
        art = [a for a in tile.get("art", []) if (key, a["imageSet"], a.get("look") or "") not in kit_art]
        report["pictures"] += len(tile.get("art", [])) - len(art)
        audio = [c for c in tile.get("audio", []) if (key, c["language"], c["voiceKey"]) not in kit_clips]
        report["sounds"] += len(tile.get("audio", [])) - len(audio)
        if art:
            tile["art"] = art
            report["own_pictures"].append(key)
        else:
            tile.pop("art", None)
        if audio:
            tile["audio"] = audio
            report["own_sounds"].append(key)
        else:
            tile.pop("audio", None)
        known = key in kit_tiles or key in system_keys
        if art or audio or tile.get("imageData") or not known:
            kept.append(tile)
            if not known:
                report["own_words"].append(key)
        else:
            report["words"] += 1
    if kept:
        out["tiles"] = kept
    else:
        out.pop("tiles", None)

    out["kits"] = [kit_id] + [k for k in out.get("kits") or [] if k != kit_id]
    if not out.get("language") and kit["kit"].get("language"):
        out["language"] = kit["kit"]["language"]
    return out, report


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--board")
    ap.add_argument("--kit")
    ap.add_argument("--name", help="a new name for the lean board")
    ap.add_argument("--id", help="a new id, so it installs beside the original rather than over it")
    ap.add_argument("-o", "--out")
    ap.add_argument("--self-test", action="store_true")
    args = ap.parse_args(argv)
    if args.self_test:
        return self_test()
    if not (args.board and args.kit and args.out):
        ap.error("--board, --kit and -o are required")
    board = json.loads(Path(args.board).read_text())
    kit = json.loads(Path(args.kit).read_text())
    system_keys = {t["key"] for t in json.loads(VOCABULARY.read_text())}
    out, r = lean(board, kit, system_keys)
    if args.name:
        out["name"] = args.name
    if args.id:
        out["id"] = args.id
        out["slug"] = args.id.rsplit("/", 1)[-1]
    Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    Path(args.out).write_text(json.dumps(out, indent=2, sort_keys=True, ensure_ascii=False) + "\n")
    before, after = Path(args.board).stat().st_size, Path(args.out).stat().st_size
    print(f"{args.out}: {after / 1024:.0f} KB (was {before / 1024:.0f} KB), depends on kit {kit['kit']['id']}")
    print(f"  taken off: {r['labels']} labels, {r['titles']} page titles, {r['pictures']} pictures, "
          f"{r['sounds']} sounds, {r['words']} word entries")
    for what in ("own_labels", "own_pictures", "own_sounds", "own_words"):
        if r[what]:
            print(f"  its own {what[4:]} ({len(r[what])}): {' '.join(sorted(set(r[what])))}")
    return 0


def self_test():
    kit = {"kit": {"id": "ny-MW", "language": "ny-MW"},
           "labels": {"hello": {"label": "moni"}, "yes": {"label": "inde"}},
           "pageTitles": {"food": "Chakudya"},
           "tiles": [{"key": "hello", "art": [{"imageSet": "classic", "imageData": "A", "look": "MW"}],
                      "audio": [{"language": "ny", "voiceKey": "ny:mms-1", "audioData": "S"}]}]}
    board = {"name": "b", "language": "ny-MW", "pages": [
        {"key": "food", "displayName": "Chakudya", "tiles": [{"key": "hello", "label": "moni"},
                                                              {"key": "yes", "label": "eya"}]},
        {"key": "people", "displayName": "Anthu", "tiles": []}],
        "tiles": [{"key": "hello", "art": [{"imageSet": "classic", "imageData": "A", "look": "MW"},
                                           {"imageSet": "playful_3d", "imageData": "B", "look": "MW"}],
                   "audio": [{"language": "ny", "voiceKey": "ny:mms-1", "audioData": "S"}]},
                  {"key": "yes", "audio": [{"language": "ny", "voiceKey": "ny:mms-1", "audioData": "T"}]},
                  {"key": "dog"},
                  {"key": "ny-chambo", "wordClass": "food"}]}
    out, r = lean(board, kit, {"hello", "yes", "dog"})
    food, people = out["pages"]
    assert "displayName" not in food and people["displayName"] == "Anthu"
    assert food["tiles"] == [{"key": "hello"}, {"key": "yes", "label": "eya"}], "a differing label stays"
    tiles = {t["key"]: t for t in out["tiles"]}
    assert tiles["hello"]["art"] == [{"imageSet": "playful_3d", "imageData": "B", "look": "MW"}]
    assert "audio" not in tiles["hello"], "the kit's sound goes"
    assert tiles["yes"]["audio"][0]["audioData"] == "T", "a sound the kit lacks stays"
    assert "dog" not in tiles, "nothing of its own: taken off"
    assert "ny-chambo" in tiles, "a word nobody else has stays"
    assert out["kits"] == ["ny-MW"]
    assert r["labels"] == 1 and r["titles"] == 1 and r["pictures"] == 1 and r["sounds"] == 1
    print("lean_board self-test: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
