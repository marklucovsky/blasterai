#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Mark Lucovsky
"""Build a `.blasterkit` from a kit's source folder.

    python3 tools/build_kit.py tools/localization/kits/ny-MW/kit.json \\
        --board BlasterAI60.blasterboard -o build/ny-MW.blasterkit

    python3 tools/build_kit.py --self-test

A kit is installed as a unit (docs/design-localization-packs.md): its
manifest, its label table, the pictures and sounds it brings, words unique to
its language, and its own boards. The app keeps the labels in the kit and
reads them on every board that lists the kit, so the kit's boards carry no
labels of their own.

THE MANIFEST (kit.json)
-----------------------
    {
      "id": "ny-MW", "kind": "language", "version": "2026.12.1",
      "name": "Chichewa — Malawi", "language": "ny-MW", "look": "MW",
      "reviewed": false, "authorName": "BlasterAI", "voice": "ny:mms-1",
      "labels": "../../ny-demo/labels.csv",
      "moreArt": {"classic": "art-classic"},
      "audio": ["../../ny-demo/audio/ny-mms-1"],
      "boards": [{"key": "core_first", "name": "BlasterAI 60 — Chichewa",
                  "description": "…", "voice": "ny:mms-1"}]
    }

`labels` may also be a list. The first source builds the boards (its swaps
apply to them); each later one, `{"csv": …, "moreArt": {…}}`, only adds
labels and pictures for words the earlier ones left out, so a board's own
spreadsheet can grow the kit. Its swaps stay its board's. Clip folders
likewise add only words the earlier folders lack in that voice.

`goal` says what the kit is for and `notice` gives the credits and terms that
travel with it (its sounds' licence); the app and the kit directory show both.
A build for people also says which it is: `--channel release --released
2026-12-30`, or `--channel test`. Those are the build's, not kit.json's.

`voice` names the recorded voice the kit's sounds are in: a board on the
kit that names no voice of its own speaks in it.

Paths are relative to kit.json. `labels` is the labels.csv format
(`tools/apply_labels.py`): its `art` column names each word's picture
(relative to the CSV) in the kit's look, `moreArt` gives other image sets'
drawings by folder (relative to the CSV), its `as` column swaps words, and its
`says` column is what a label speaks when that differs.

Each `boards` entry is built from `--board` (BlasterAI 60 exported whole: see
`tools/apply_labels.py`, THE SOURCE BOARD) by `apply_labels.apply`, so it gets
the same swaps and its own navigation bar; then its labels and page titles
are taken off (the kit holds them), and the pictures it carried move to the
kit. Rebuilding from the current export each release keeps the kit's board
in step with BlasterAI 60.

A **look** kit (`"kind": "look"`) brings pictures only:

    {"id": "ja-modern", "kind": "look", "version": "1", "name": "Japan, modern",
     "look": "JP-modern", "extends": "ja",
     "pictures": {"playful_3d": "p3d", "classic": "classic"}}

`pictures` maps an image set to a folder of `<word key>.heic` (or .png).

Standard library only. Format: SceneTransferModels.swift, ExportableKit.
"""
from __future__ import annotations

import argparse
import base64
import datetime
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parent / "audio"))
import apply_labels  # noqa: E402
import attach_clips  # noqa: E402
import kit_review  # noqa: E402

KIT_MEDIA_TYPE = "application/vnd.claudeblast.kit+json"   # BlasterKitFormat.mediaType
FORMAT_VERSION = "1.0.0"
BOARD_AUTHORITY = "kits.blasterai.app"
KINDS = ("language", "look")


def manifest_of(kit):
    out = {"id": kit["id"], "kind": kit["kind"], "version": str(kit["version"]), "name": kit["name"]}
    for field in ("language", "look", "extends", "reviewed", "authorName", "voice", "goal", "notice"):
        if kit.get(field) not in (None, ""):
            out[field] = kit[field]
    return out


def stamp(out, channel, released=None):
    """Say in the file what this build is. A test build has no release date."""
    if released and channel != "release":
        raise SystemExit("kit: --released goes with --channel release")
    if channel:
        out["kit"]["channel"] = channel
    if released:
        out["kit"]["released"] = datetime.date.fromisoformat(released).isoformat()
    return out


def kit_labels(words, language, known):
    """`labels.csv` rows as the kit's table, keyed by the word each row's
    cells hold (`apply_labels.target_key`)."""
    table = {}
    for key, row in words.items():
        if not row["label"]:
            continue
        own = apply_labels.target_key(language, key, row.get("as", ""), known)
        entry = {"label": row["label"]}
        if row.get("says"):
            entry["says"] = row["says"]
        if key == own or own not in table:
            table[own] = entry
    return table


def strip_labels(board, labels, titles):
    """Take off the labels and page titles the kit now holds. A cell whose
    label differs from the kit's keeps it: the board means it."""
    for page in board["pages"]:
        if page.get("displayName") and titles.get(page["key"]) == page["displayName"]:
            del page["displayName"]
        for tile in page["tiles"]:
            label = tile.get("label")
            if label is not None and labels.get(tile.get("key"), {}).get("label") == label:
                del tile["label"]
    return board


def merge_tiles(into, tiles):
    """Fold board-carried `tiles` into the kit's, one entry per word."""
    by_key = {t["key"]: t for t in into}
    for tile in tiles:
        held = by_key.get(tile["key"])
        if held is None:
            into.append(tile)
            by_key[tile["key"]] = tile
            continue
        seen = {(a["imageSet"], a.get("look")) for a in held.get("art", [])}
        held.setdefault("art", []).extend(a for a in tile.get("art", []) if (a["imageSet"], a.get("look")) not in seen)
        clips = {(c["language"], c["voiceKey"]) for c in held.get("audio", [])}
        held.setdefault("audio", []).extend(c for c in tile.get("audio", []) if (c["language"], c["voiceKey"]) not in clips)
        for field in ("partOfSpeech", "bundleImage"):
            if field in tile and field not in held:
                held[field] = tile[field]
    for t in into:
        if not t.get("art"):
            t.pop("art", None)
        if not t.get("audio"):
            t.pop("audio", None)
    return into


def build_board(spec, source, words, pages, kit, art, more_art, context):
    """One of the kit's boards, from the source board."""
    board, unlabelled = apply_labels.apply(
        source, words, pages, kit["language"], spec["name"], context["templates"],
        spec.get("description"), art, context["word_classes"], context["names"],
        context["parts"], more_art, context["known"])
    key = spec["key"]
    board["slug"] = key
    board["id"] = f"{BOARD_AUTHORITY}/{kit['id']}/{key}"
    board["kits"] = [kit["id"]]
    board["isTemplate"] = False
    board.pop("templateID", None)
    if spec.get("voice"):
        board["voice"] = spec["voice"]
    carried = board.pop("tiles", None) or []
    return board, carried, unlabelled


def build(kit, base, source=None, context=None):
    """The kit file as a dict, and a report."""
    if kit.get("kind") not in KINDS:
        raise SystemExit(f"kit: kind must be one of {', '.join(KINDS)}")
    for field in ("id", "version", "name"):
        if not str(kit.get(field) or "").strip():
            raise SystemExit(f"kit: {field} is required")
    out = {"@type": KIT_MEDIA_TYPE, "version": FORMAT_VERSION, "kit": manifest_of(kit)}
    report = []
    tiles = []

    if kit["kind"] == "look":
        for forbidden in ("labels", "audio", "boards", "voice"):
            if kit.get(forbidden):
                raise SystemExit(f"kit: a look kit carries pictures only, not {forbidden}")
        if not kit.get("look"):
            raise SystemExit("kit: a look kit names its look")
        for image_set, folder in sorted((kit.get("pictures") or {}).items()):
            for pic in sorted((base / folder).iterdir()):
                if pic.suffix.lower() not in (".heic", ".png"):
                    continue
                data = apply_labels.read_art(pic)
                entry = {"imageSet": image_set, "imageData": base64.b64encode(data).decode("ascii"),
                         "look": kit["look"]}
                merge_tiles(tiles, [{"key": pic.stem, "wordClass": "unspecified",
                                     "displayName": pic.stem.replace("_", " "), "art": [entry]}])
        out["tiles"] = sorted(tiles, key=lambda t: t["key"])
        report.append(f"{len(tiles)} words with {kit['look']} pictures")
        return out, report

    language = kit.get("language") or ""
    if not language:
        raise SystemExit("kit: a language kit names its language")
    if not kit.get("labels"):
        raise SystemExit("kit: a language kit carries its labels")
    sources = kit["labels"] if isinstance(kit["labels"], list) else [kit["labels"]]
    sources = [{"csv": src, "moreArt": kit.get("moreArt") or {}} if isinstance(src, str) else src
               for src in sources]
    context = context or {}
    known = context.get("known") or set()

    def read_source(src):
        csv_path = base / src["csv"]
        rows, titles = apply_labels.read_labels(csv_path.read_text())
        pics = {k: apply_labels.read_art(csv_path.parent / w["art"]) for k, w in rows.items() if w["art"]}
        more = {}
        for image_set, folder in (src.get("moreArt") or {}).items():
            for k, w in rows.items():
                if w["art"]:
                    pic = csv_path.parent / folder / Path(w["art"]).name
                    if not pic.exists():
                        raise SystemExit(f"art: {k} has no {image_set} drawing at {pic}")
                    more.setdefault(k, []).append((image_set, apply_labels.read_art(pic)))
        return rows, titles, pics, more

    words, pages, art, more_art = read_source(sources[0])
    labels = kit_labels(words, language, known or None)
    added = 0
    for src in sources[1:]:
        rows, titles, pics, more = read_source(src)
        # A later source adds; it never overrides, and its swaps are its board's.
        own = {k: w for k, w in rows.items() if not w.get("as")}
        for key, entry in kit_labels(own, language, known or None).items():
            if key not in labels:
                labels[key] = entry
                added += 1
        for key, title in titles.items():
            pages.setdefault(key, title)
        for key, pic in pics.items():
            if key in own and key not in art:
                art[key] = pic
                more_art[key] = more.get(key, [])
                words.setdefault(key, {**own[key], "label": ""})
    # The picture scope's `remove`: words the team keeps as BlasterAI's. Their
    # drawings stay in the repo (and its history); the kit doesn't carry them.
    for key in (kit.get("pictureScope") or {}).get("remove") or []:
        art.pop(key, None)
        more_art.pop(key, None)
    out["labels"] = labels
    if pages:
        out["pageTitles"] = pages
    report.append(f"{len(labels)} labels ({added} from later sources), {len(pages)} page titles")

    boards = []
    for spec in kit.get("boards") or []:
        if source is None:
            raise SystemExit("kit: its boards are built from --board (BlasterAI 60 exported whole)")
        board, carried, unlabelled = build_board(spec, source, words, pages, kit, art, more_art, context)
        strip_labels(board, labels, pages)
        merge_tiles(tiles, carried)
        boards.append(board)
        report.append(f"board {spec['key']}: {len(board['pages'])} pages, {len(unlabelled)} words stay English")
    if not boards and art:
        # No board to carry the pictures through apply: put them on the kit directly.
        board, carried, _ = build_board({"key": "_", "name": "_"},
                                        {"name": "_", "homePageKey": "home", "pages": []},
                                        words, {}, kit, art, more_art, context)
        merge_tiles(tiles, carried)
    if boards:
        out["boards"] = boards

    sounds = 0
    for folder in kit.get("audio") or []:
        # Each folder into its own holder, then folded in: a word an earlier
        # folder already has in this voice keeps that clip.
        # Seeded with the kit's own words, so a word only this language has
        # (ny-nsima: not a system word) still takes its clip.
        holder = {"tiles": [{k: t[k] for k in ("key", "wordClass", "displayName") if k in t} for t in tiles]}
        attach_clips.attach(holder, base / folder, set_voice=False)
        holder["tiles"] = [t for t in holder["tiles"] if t.get("audio")]
        before = sum(len(t.get("audio", [])) for t in tiles)
        merge_tiles(tiles, holder["tiles"])
        sounds += sum(len(t.get("audio", [])) for t in tiles) - before
    report.append(f"{sum(len(t.get('art', [])) for t in tiles)} pictures, {sounds} sounds, "
                  f"{sum(1 for t in tiles if t['key'].startswith(apply_labels.base_language(language) + '-'))} "
                  f"words unique to {apply_labels.base_language(language)}")
    if tiles:
        out["tiles"] = sorted(merge_tiles([], tiles), key=lambda t: t["key"])
    # Reviewed once the in-country team has approved every part as it stands
    # (docs/design-malawi-launch.md, "The review loop").
    state = kit_review.load_state(base)
    if state:
        if kit_review.all_approved(out, state):
            out["kit"]["reviewed"] = True
            report.append("reviewed: every picture, label and sound approved")
        else:
            report.append("not yet reviewed: open parts remain (tools/publish_review.py lists them)")
    return out, report


def context_for(source):
    """What apply_labels needs to know about the vocabulary and the source board."""
    vocabulary = json.loads(apply_labels.VOCABULARY.read_text())
    tiles = (source or {}).get("tiles") or []
    word_classes = {t["key"]: t["wordClass"] for t in tiles if t.get("wordClass") not in (None, "", "unspecified")}
    word_classes.update({t["key"]: t["wordClass"] for t in vocabulary})
    names = {t["key"]: t.get("label") or t["key"].replace("_", " ").strip() for t in vocabulary}
    parts = {key: pos for pos, keys in json.loads(apply_labels.PARTS_OF_SPEECH.read_text()).items() for key in keys}
    parts.update({t["key"]: t["partOfSpeech"] for t in tiles if t.get("partOfSpeech")})
    known = ({t["key"] for t in vocabulary} | {t["key"] for t in tiles}
             | {t.get("key") for p in (source or {}).get("pages", []) for t in p["tiles"]})
    return {"templates": json.loads(apply_labels.TEMPLATES.read_text()), "word_classes": word_classes,
            "names": names, "parts": parts, "known": known}


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("kit", nargs="?", help="the kit's kit.json, or its id with --kits")
    ap.add_argument("--kits", help="the kit repo checkout (~/src/blasterai-kits): KIT is then an id")
    ap.add_argument("--board", help="BlasterAI 60 exported whole, for the kit's boards")
    ap.add_argument("-o", "--out")
    ap.add_argument("--channel", choices=("release", "test"), help="stamp what this build is")
    ap.add_argument("--released", help="the release's date, YYYY-MM-DD (with --channel release)")
    ap.add_argument("--self-test", action="store_true")
    args = ap.parse_args(argv)
    if args.self_test:
        return self_test()
    if not (args.kit and args.out):
        ap.error("kit.json and -o are required")
    kit_path = Path(args.kits).expanduser() / "kits" / args.kit / "kit.json" if args.kits else Path(args.kit)
    kit = json.loads(kit_path.read_text())
    source = json.loads(Path(args.board).read_text()) if args.board else None
    out, report = build(kit, kit_path.parent, source, context_for(source))
    stamp(out, args.channel, args.released)
    Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    Path(args.out).write_text(json.dumps(out, indent=1, sort_keys=True, ensure_ascii=False) + "\n")
    size = Path(args.out).stat().st_size
    print(f"{args.out}: kit {kit['id']} {kit['version']} ({kit['kind']}), {size / 1_048_576:.1f} MB")
    for line in report:
        print(f"  {line}")
    return 0


def self_test():
    import tempfile
    tmp = Path(tempfile.mkdtemp())
    png = (b"\x89PNG\r\n\x1a\n" + b"\x00\x00\x00\rIHDR" + (64).to_bytes(4, "big") + (64).to_bytes(4, "big")
           + b"\x08\x02\x00\x00\x00" + b"\x00" * 8)
    (tmp / "art").mkdir()
    (tmp / "art" / "dress.png").write_bytes(png)
    (tmp / "art" / "nsima.png").write_bytes(png)
    (tmp / "labels.csv").write_text(
        "key,label,says,english,art,as\n"
        "page:food,Chakudya,,Food,,\n"
        "eat,kudya,,eat,,\n"
        "dress,diresi,dilesi,dress,art/dress.png,\n"
        "pizza,nsima,,pizza,art/nsima.png,ny:nsima\n")
    (tmp / "audio").mkdir()
    (tmp / "audio" / "manifest.json").write_text(json.dumps({"voice": "ny:test-1", "language": "ny"}))
    (tmp / "audio" / "eat.m4a").write_bytes(b"clip")
    source = {"@type": "application/vnd.claudeblast.scene+json", "version": "1.0.0",
              "name": "BlasterAI 60 - System Supplied", "description": "", "homePageKey": "home",
              "id": "scenes.blasterai.app/core_first", "isTemplate": True,
              "pages": [
                  {"key": "home", "tiles": [{"key": "eat", "link": "", "isAudible": True},
                                            {"key": "dress", "link": "", "isAudible": True}]},
                  {"key": "food", "displayName": "Food",
                   "tiles": [{"key": "pizza", "link": "", "isAudible": True},
                             {"key": "eat", "link": "", "isAudible": True, "label": "chew"}]}]}
    kit = {"id": "ny-MW", "kind": "language", "version": "2026.12.1", "name": "Chichewa — Malawi",
           "language": "ny-MW", "look": "MW", "voice": "ny:test-1", "labels": "labels.csv", "audio": ["audio"],
           "boards": [{"key": "core_first", "name": "BlasterAI 60 — Chichewa", "voice": "ny:test-1"}]}
    context = {"templates": {"systemRow": []}, "word_classes": {"eat": "actions", "dress": "clothing"},
               "names": {"eat": "eat", "dress": "dress"}, "parts": {}, "known": {"eat", "dress", "pizza"}}
    out, _ = build({**kit, "goal": "Talkers.", "notice": "Credit."}, tmp, source, context)

    assert (out["kit"]["goal"], out["kit"]["notice"]) == ("Talkers.", "Credit.")
    assert "channel" not in out["kit"], "an unstamped build doesn't claim to be a release"
    assert stamp({"kit": {}}, "release", "2026-12-30")["kit"] == {"channel": "release", "released": "2026-12-30"}
    assert stamp({"kit": {}}, "test")["kit"] == {"channel": "test"}
    try:
        stamp({"kit": {}}, "test", "2026-12-30")
        raise AssertionError("a test build has no release date")
    except SystemExit:
        pass
    assert out["@type"] == KIT_MEDIA_TYPE and out["kit"]["id"] == "ny-MW"
    assert out["kit"]["voice"] == "ny:test-1", "the kit names its voice"
    assert out["labels"]["eat"] == {"label": "kudya"}
    assert out["labels"]["dress"] == {"label": "diresi", "says": "dilesi"}, "says travels"
    assert out["labels"]["ny-nsima"] == {"label": "nsima"}, "a swapped row labels the word its cells hold"
    assert out["pageTitles"] == {"food": "Chakudya"}
    board = out["boards"][0]
    assert board["id"] == "kits.blasterai.app/ny-MW/core_first" and board["slug"] == "core_first"
    assert board["kits"] == ["ny-MW"] and board["language"] == "ny-MW" and board["voice"] == "ny:test-1"
    assert board["isTemplate"] is False
    assert "tiles" not in board, "the kit carries the words, not its board"
    home = next(p for p in board["pages"] if p["key"] == "home")
    food = next(p for p in board["pages"] if p["key"] == "food")
    assert all("label" not in t for t in home["tiles"]), "labels live in the kit"
    assert "displayName" not in food, "page titles live in the kit"
    assert food["tiles"][0]["key"] == "ny-nsima", "swaps still apply"
    kept = strip_labels({"pages": [{"key": "p", "tiles": [{"key": "eat", "label": "chew"},
                                                          {"key": "eat", "label": "kudya"}]}]},
                        out["labels"], {})
    assert kept["pages"][0]["tiles"] == [{"key": "eat", "label": "chew"}, {"key": "eat"}], \
        "a cell's own different label stays"
    by_key = {t["key"]: t for t in out["tiles"]}
    assert by_key["dress"]["art"][0]["look"] == "MW"
    assert "look" not in by_key["ny-nsima"]["art"][0], "a word only this language has: universal picture"
    assert by_key["eat"]["audio"][0]["voiceKey"] == "ny:test-1"
    kept = build({**kit, "pictureScope": {"rule": "people", "remove": ["dress"]}}, tmp, source, context)[0]
    assert not any(a.get("look") for t in kept["tiles"] if t["key"] == "dress" for a in t.get("art", [])), \
        "a word taken out of the picture scope keeps BlasterAI's picture"

    built = out
    state = {i["key"]: {p: {"status": "approved", "value": i["hash"][p]} for p in kit_review.parts(i)}
             for i in kit_review.items(built)}
    kit_review.save_state(tmp, state)
    assert build(kit, tmp, source, context)[0]["kit"]["reviewed"] is True, "every part approved: reviewed"
    state["eat"]["label"]["value"] = "older"
    kit_review.save_state(tmp, state)
    assert "reviewed" not in build(kit, tmp, source, context)[0]["kit"], "a changed label reopens the kit"
    (tmp / kit_review.STATE_FILE).unlink()

    look = {"id": "ja-modern", "kind": "look", "version": "1", "name": "Japan, modern",
            "look": "JP-modern", "extends": "ja", "pictures": {"playful_3d": "art"}}
    out, _ = build(look, tmp)
    assert out["kit"]["kind"] == "look" and "labels" not in out and "boards" not in out
    assert {t["key"] for t in out["tiles"]} == {"dress", "nsima"}
    assert out["tiles"][0]["art"][0]["look"] == "JP-modern"
    try:
        build({**look, "labels": "labels.csv"}, tmp)
        raise AssertionError("a look kit with labels is refused")
    except SystemExit as e:
        assert "pictures only" in str(e)
    print("build_kit self-test: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
