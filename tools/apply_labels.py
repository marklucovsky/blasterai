#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Mark Lucovsky
"""Label a board in another language: a .blasterboard plus a labels.csv in,
a new .blasterboard out.

    python3 tools/apply_labels.py \\
        --board BlasterAI60.blasterboard \\
        --labels tools/localization/es-demo/labels.csv \\
        --language es --name "BlasterAI 60 — Español" \\
        -o tools/localization/es-demo/BlasterAI60-es.blasterboard

    python3 tools/apply_labels.py --self-test

WHAT IT DOES
------------
A board in another language is an ordinary board whose placements carry a
**label** (`TileEntry.label`, #167): the name shown on that tile, and spoken
while the word's Says follows its name. Nothing about the word itself changes,
so the board keeps BlasterAI 60's art, colours, links and levels, and the word
ids stay language-neutral concepts (`docs/localization-impact.md` §2).

The tool:

- writes `label` onto every placement whose key has a row in the CSV;
- sets each page's title from `page:<key>` rows;
- gives the board its **own navigation bar** (row 1), built from
  `claudeBlast/Resources/page_templates.json` and labelled like everything
  else. Row 1 is otherwise inherited from BlasterAI 60 and never stored, so it
  could not carry a label, and its folders would open BlasterAI 60's English
  pages rather than this board's;
- sets the board's `language`, name and a fresh id, so importing it never
  updates BlasterAI 60 or another language's board;
- lists every word left in English, because a placeholder file should say how
  much of the board it covers.

THE CSV
-------
A header row names the columns. `key` and `label` are required; `says` is
reserved for stage 5 (what the voice says, when it differs from the label;
recorded audio is where that lands) and must be empty for now; any other
column (`english`, `note`) is for the people reviewing the file and is ignored.
Lines starting with `#` are comments. A blank label leaves that word alone.

    key,label,says,english
    page:food,Comida,,Food
    eat,comer,,eat
    i,yo,,I

An optional `art` column swaps a word's picture **on this board only**: a
path, relative to the CSV, to a HEIC or PNG of at most 512 px and 600 KB. The
board's placements of that word move to a word of its own, `<language>-<key>`
(`ny-mom`, typed `ny:mom`; `ConceptKey`), which the file carries with that
picture as Playful 3D art, so BlasterAI 60 and every other board keep theirs.
It is how the Malawi demo shows its redrawn people, homes and food before a
Malawi image set exists (`docs/imageset-malawi-log.md`); it is a demo device,
not how a localized set ships (`docs/design-localized-image-sets.md`).

`--more-art SET=DIR` (repeatable) carries a second drawing of every art row's
picture for another image set: `DIR/<the art file's name>`, DIR relative to the
CSV. `--more-art classic=art-classic` gives each `ny-` word Classic art beside
its Playful 3D art. One Classic entry serves all three Classic tones: the app
looks for a word's art in the active set, then in Classic
(`ImageSetID.universalBackfill`), so Medium and Dark find it there, and a
picture that draws its own skin tones should not be repeated per tone.

With art, an optional `as` column puts a local word in the English word's cells
instead: `pizza,nsima,,pizza,art/nsima.heic,nsima` moves this board's pizza
placements to `ny-nsima`, named "nsima", with that picture. The board then
offers nsima where BlasterAI 60 offers pizza; every other board keeps pizza.
An art row may leave the label blank: the picture changes and the word keeps
its English name, counted with the words that stay English.

THE SOURCE BOARD
----------------
`BlasterAI60.blasterboard` is the shipping board exported whole. Rebuild it from
the app's own bundle with the test that checks it exports whole:

    TEST_RUNNER_BLASTER_EXPORT_DIR=/some/dir xcodebuild ... \\
      -only-testing:claudeBlastTests/SerialTests/BoardLanguageTests test
"""
import argparse
import base64
import copy
import csv
import io
import json
import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TEMPLATES = ROOT / "claudeBlast" / "Resources" / "page_templates.json"
VOCABULARY = ROOT / "claudeBlast" / "Resources" / "vocabulary.json"
PARTS_OF_SPEECH = ROOT / "claudeBlast" / "Resources" / "parts_of_speech.json"
ART_SET = "playful_3d"          # ImageSetID.playful3D: the set the demo art was drawn from
MAX_ART_BYTES = 600 * 1024      # BlasterSceneFormat.maxImageDataSize
ROW_PAGE_KEY = "<row>"
ID_AUTHORITY = "localization-kit"
SYSTEM_SUFFIX = " - System Supplied"
SPACER_PREFIX = "<spacer>"  # TileToken.spacerPrefix is "<spacer>#"


def read_labels(text):
    """`(words, pages)`: key → {label, says}, page key → title."""
    lines = [l for l in text.splitlines() if l.strip() and not l.lstrip().startswith("#")]
    reader = csv.DictReader(io.StringIO("\n".join(lines)))
    missing = {"key", "label"} - set(reader.fieldnames or [])
    if missing:
        raise SystemExit(f"labels: missing column(s) {', '.join(sorted(missing))}")
    words, pages = {}, {}
    for row in reader:
        key = (row.get("key") or "").strip()
        label = (row.get("label") or "").strip()
        art = (row.get("art") or "").strip()
        if key.startswith("page:"):
            if label:
                pages[key[len("page:"):]] = label
            continue
        if not key or not (label or art):
            continue
        if key in words:
            raise SystemExit(f"labels: {key} appears twice")
        says = (row.get("says") or "").strip()
        local = (row.get("as") or "").strip()
        if local and not art:
            raise SystemExit(f"labels: {key} names a local word ({local}) but no art for it")
        words[key] = {"label": label, "says": says, "art": art, "as": local}
    return words, pages


def own_row(templates):
    """BlasterAI 60's row 1, as the board's own, opening the board's pages."""
    tiles = []
    for cell in templates["systemRow"]:
        tile = {"key": cell["key"], "link": cell["page"], "isAudible": False}
        if cell.get("linkColor"):
            tile["linkColor"] = cell["linkColor"]
        if cell.get("level"):
            tile["revealLevel"] = cell["level"]
        tiles.append(tile)
    return {"key": ROW_PAGE_KEY, "displayName": "Navigation Bar", "tiles": tiles}


def slugify(name):
    out, dash = [], False
    for ch in name.lower():
        if ch.isalnum():
            if dash and out:
                out.append("-")
            out.append(ch)
            dash = False
        else:
            dash = True
    return "".join(out) or "board"


def art_key(language, key, local=""):
    """The board's own word for a key whose picture it swaps: `ny-mom`, or
    `ny-nsima` when the row puts a local word (`as`) in its cells."""
    return f"{language}-{local or key}"


def apply(board, words, pages, language, name=None, templates=None, description=None,
          art=None, word_classes=None, names=None, parts=None, more_art=None):
    """A labelled copy of `board`, and the keys left in English.

    `art` maps a key to its picture's bytes; those placements move to the
    board's own word (`art_key`), carried in the file's `tiles`, named by its
    label or, for a picture-only row, by `names` (the English word), and
    keeping the English word's part of speech (`parts`) so its colour holds.
    `more_art` maps a key to further `(imageSet, bytes)` drawings of it."""
    art = art or {}
    more_art = more_art or {}
    names = names or {}
    parts = parts or {}
    word_classes = word_classes or {}
    out = copy.deepcopy(board)
    if templates is not None and not any(p["key"] == ROW_PAGE_KEY for p in out["pages"]):
        out["pages"].append(own_row(templates))

    unlabelled = set()
    for page in out["pages"]:
        if page["key"] in pages:
            page["displayName"] = pages[page["key"]]
        for tile in page["tiles"]:
            key = tile.get("key", "")
            if not key or key.startswith(SPACER_PREFIX):
                continue
            row = words.get(key)
            if row is None or not row["label"]:
                unlabelled.add(key)
            if row is None:
                continue
            if row["label"]:
                tile["label"] = row["label"]
            if key in art:
                tile["key"] = art_key(language, key, row.get("as", ""))

    if art:
        carried = {t["key"]: t for t in out.get("tiles") or []}
        for key, data in sorted(art.items()):
            own = art_key(language, key, words[key].get("as", ""))
            carried[own] = {
                "key": own,
                "wordClass": word_classes.get(key, "unspecified"),
                "displayName": words[key]["label"] or names.get(key, key.replace("_", " ").strip()),
                "art": [{"imageSet": image_set, "imageData": base64.b64encode(pic).decode("ascii")}
                        for image_set, pic in [(ART_SET, data), *more_art.get(key, [])]],
            }
            if key in parts:
                carried[own]["partOfSpeech"] = parts[key]
        out["tiles"] = [carried[k] for k in sorted(carried)]

    name = name or board["name"].removesuffix(SYSTEM_SUFFIX)
    slug = slugify(name)
    out["name"] = name
    out["slug"] = slug
    out["id"] = f"{ID_AUTHORITY}/{slug}"
    out["language"] = language
    if description:
        out["description"] = description
    out.pop("modified", None)
    return out, sorted(unlabelled)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--board")
    ap.add_argument("--labels")
    ap.add_argument("--language", help="BCP 47 tag, e.g. es, ny")
    ap.add_argument("--name")
    ap.add_argument("--description")
    ap.add_argument("--no-row", action="store_true", help="do not give the board its own navigation bar")
    ap.add_argument("--not-template", action="store_true",
                    help="import as a board you can use, even if the source was a template")
    ap.add_argument("--more-art", action="append", default=[], metavar="SET=DIR",
                    help="also carry DIR/<art file name> as SET's art for every art row "
                         "(DIR relative to the CSV), e.g. classic=art-classic")
    ap.add_argument("-o", "--out")
    ap.add_argument("--self-test", action="store_true")
    args = ap.parse_args(argv)
    if args.self_test:
        return self_test()
    if not (args.board and args.labels and args.language and args.out):
        ap.error("--board, --labels, --language and -o are required")

    board = json.loads(Path(args.board).read_text())
    words, pages = read_labels(Path(args.labels).read_text())
    # Says belongs to the word, not the placement, and a board file has no
    # per-word override yet; recorded audio (stage 5) is where it lands.
    if any(w["says"] for w in words.values()):
        raise SystemExit("labels: the says column is reserved for stage 5; leave it empty")
    templates = None if args.no_row else json.loads(TEMPLATES.read_text())
    art = {k: read_art(Path(args.labels).parent / w["art"]) for k, w in words.items() if w["art"]}
    more_art = {}
    for spec in args.more_art:
        image_set, _, folder = spec.partition("=")
        if not (image_set and folder) or image_set == ART_SET:
            ap.error(f"--more-art {spec}: expected SET=DIR, SET not {ART_SET}")
        for k, w in words.items():
            if w["art"]:
                pic = Path(args.labels).parent / folder / Path(w["art"]).name
                if not pic.exists():
                    raise SystemExit(f"art: {k} has no {image_set} drawing at {pic}")
                more_art.setdefault(k, []).append((image_set, read_art(pic)))
    vocabulary = json.loads(VOCABULARY.read_text()) if art else []
    # A word the board brought with it (a spreadsheet's `finished, actions`)
    # keeps the class it came with; the bundled vocabulary covers the rest.
    word_classes = {t["key"]: t["wordClass"] for t in board.get("tiles") or []
                    if t.get("wordClass") not in (None, "", "unspecified")}
    word_classes.update({t["key"]: t["wordClass"] for t in vocabulary})
    # TileModelCodable.resolvedLabel: the label, else the key with spaces.
    names = {t["key"]: t.get("label") or t["key"].replace("_", " ").strip() for t in vocabulary}
    parts = ({key: pos for pos, keys in json.loads(PARTS_OF_SPEECH.read_text()).items() for key in keys}
             if art else {})
    out, unlabelled = apply(board, words, pages, args.language, args.name, templates, args.description,
                            art, word_classes, names, parts, more_art)
    if args.not_template:
        out["isTemplate"] = False

    used = {t.get("key") for p in out["pages"] for t in p["tiles"]} | set(art)
    unused = sorted(set(words) - used)
    Path(args.out).write_text(json.dumps(out, indent=2, sort_keys=True, ensure_ascii=False) + "\n")
    placements = sum(1 for p in out["pages"] for t in p["tiles"] if "label" in t)
    print(f"{args.out}: {placements} placements labelled, {len(words)} words, {len(pages)} page titles")
    if unused:
        print(f"  {len(unused)} labelled words are not on the board: {' '.join(unused)}")
    if art:
        print(f"  {len(art)} pictures swapped on this board: {' '.join(sorted(art))}")
    for spec in args.more_art:
        print(f"  each also drawn for {spec.partition('=')[0]}")
    print(f"  {len(unlabelled)} words stay in English")
    return 0


def read_art(path):
    """A picture's bytes, refused when the app would refuse it on import."""
    data = path.read_bytes()
    if len(data) > MAX_ART_BYTES:
        raise SystemExit(f"art: {path} is {len(data) // 1024} KB; the limit is {MAX_ART_BYTES // 1024} KB")
    if data[:8] == b"\x89PNG\r\n\x1a\n":
        width, height = struct.unpack(">II", data[16:24])
        if max(width, height) > 512:
            raise SystemExit(f"art: {path} is {width}x{height}; scale it to 512 px "
                             f"(sips -Z 512 -s format heic IN --out OUT.heic)")
    elif data[4:12] not in (b"ftypheic", b"ftypmif1", b"ftypheix"):
        raise SystemExit(f"art: {path} is neither PNG nor HEIC")
    return data


def self_test():
    board = {
        "name": "BlasterAI 60 - System Supplied", "id": "scenes.blasterai.app/core_first",
        "slug": "core_first", "homePageKey": "home", "modified": 1.0,
        "pages": [
            {"key": "home", "tiles": [
                {"key": "eat", "link": "", "isAudible": True},
                {"key": "<spacer>#1a2b3c4d", "link": "", "isAudible": False},
                {"key": "cat", "link": "", "isAudible": True},
            ]},
            {"key": "food", "tiles": [{"key": "eat", "link": "", "isAudible": True}]},
        ],
    }
    words, pages = read_labels(
        "# a comment\nkey,label,says,english\npage:food,Comida,,Food\neat,comer,,eat\ndog,perro,,dog\n,,,\n")
    templates = {"systemRow": [{"key": "people", "page": "people", "level": 3, "linkColor": "pronoun"}]}
    out, left = apply(board, words, pages, "es", "BlasterAI 60 — Español", templates)

    home, food = out["pages"][0], out["pages"][1]
    assert home["tiles"][0]["label"] == "comer", "every placement of a word is labelled"
    assert food["tiles"][0]["label"] == "comer"
    assert "label" not in home["tiles"][1], "a spacer is left alone"
    assert food["displayName"] == "Comida" and "displayName" not in home
    assert left == ["cat", "people"], left
    assert out["language"] == "es"
    assert out["id"] == "localization-kit/blasterai-60-español", out["id"]
    assert "modified" not in out
    row = out["pages"][-1]
    assert row["key"] == ROW_PAGE_KEY and row["tiles"][0] == {
        "key": "people", "link": "people", "isAudible": False, "linkColor": "pronoun", "revealLevel": 3}
    assert board["pages"][0]["tiles"][0].get("label") is None, "the source board is not changed"
    again, _ = apply(out, words, pages, "es", "BlasterAI 60 — Español", templates)
    assert sum(p["key"] == ROW_PAGE_KEY for p in again["pages"]) == 1, "the row is added once"
    out2, _ = apply(board, words, pages, "es")
    assert out2["name"] == "BlasterAI 60", "the system suffix is dropped"
    swapped, _ = apply(board, words, pages, "ny", "B", templates, art={"eat": b"pic"},
                       word_classes={"eat": "actions"})
    home2, food2 = swapped["pages"][0], swapped["pages"][1]
    assert home2["tiles"][0]["key"] == "ny-eat" and food2["tiles"][0]["key"] == "ny-eat", \
        "a swapped picture moves every placement to the board's own word"
    assert home2["tiles"][0]["label"] == "comer"
    assert swapped["tiles"] == [{"key": "ny-eat", "wordClass": "actions", "displayName": "comer",
                                 "art": [{"imageSet": ART_SET, "imageData": "cGlj"}]}], swapped["tiles"]
    assert "tiles" not in out, "no art, no carried words"
    local_words, _ = read_labels("key,label,says,art,as\neat,nsima,,x.heic,nsima\n")
    local, _ = apply(board, local_words, {}, "ny", "B", art={"eat": b"pic"})
    assert local["pages"][1]["tiles"][0] == {"key": "ny-nsima", "label": "nsima", "link": "",
                                             "isAudible": True}, local["pages"][1]["tiles"][0]
    assert [t["key"] for t in local["tiles"]] == ["ny-nsima"]
    pic_words, _ = read_labels("key,label,art\neat,,x.heic\n")
    pic, pic_left = apply(board, pic_words, {}, "ny", "B", art={"eat": b"pic"}, names={"eat": "eat"})
    assert "label" not in pic["pages"][1]["tiles"][0] and pic["pages"][1]["tiles"][0]["key"] == "ny-eat"
    assert pic["tiles"][0]["displayName"] == "eat" and "eat" in pic_left, "a picture-only row stays English"
    assert "partOfSpeech" not in pic["tiles"][0]
    typed, _ = apply(board, pic_words, {}, "ny", "B", art={"eat": b"pic"}, parts={"eat": "verb"})
    assert typed["tiles"][0]["partOfSpeech"] == "verb", "the colour comes along"
    two, _ = apply(board, pic_words, {}, "ny", "B", art={"eat": b"pic"},
                   more_art={"eat": [("classic", b"cls")]})
    assert two["tiles"][0]["art"] == [{"imageSet": ART_SET, "imageData": "cGlj"},
                                      {"imageSet": "classic", "imageData": "Y2xz"}], \
        "a second drawing rides beside the first, keyed by its set"
    try:
        read_labels("key,label,as\neat,nsima,nsima\n")
        raise AssertionError("a local word with no art was accepted")
    except SystemExit:
        pass
    try:
        read_labels("key,english\neat,eat\n")
        raise AssertionError("a file without a label column is refused")
    except SystemExit:
        pass
    print("apply_labels self-test: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
