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

An optional `art` column gives a word **this board's local picture**: a path,
relative to the CSV, to a HEIC or PNG of at most 512 px and 600 KB. The word
keeps its key — `mom` stays `mom` — and the file carries the picture as that
word's art with `look` set to the region of `--language` (`ny-MW` → `MW`), as
Playful 3D art. The app shows it on any board with that look (`ny-MW`, `en-MW`),
ahead of the bundled picture, and never on another board
(`docs/design-language-art.md`). Art rows need a region in `--language`. A word
is never forked to carry a picture: the key is the concept, spelled in
English, whatever the language.

`--more-art SET=DIR` (repeatable) carries a second drawing of every art row's
picture for another image set: `DIR/<the art file's name>`, DIR relative to the
CSV. `--more-art classic=art-classic` gives each word Classic art beside its
Playful 3D art. One Classic entry serves all three Classic tones: the app
looks for the look's picture in the active set, then in Classic
(`ImageSetID.universalBackfill`).

An optional `as` column puts another word in this word's cells:

- a plain key — `strawberry,mango,,strawberry,art/mango.heic,mango` — names a
  word in the base vocabulary (or one the board brings). A fruit or a drink the
  vocabulary lacks is **added to the vocabulary** (tools/apply_word_pass.py),
  never minted for one language;
- `<language>:<word>` — `pizza,nsima,,pizza,art/nsima.heic,ny:nsima` — makes a
  word that exists only in this language (the language part of `--language`),
  `ny-nsima` (`ConceptKey`), named by
  its label. Only for a word with no English concept: nsima, not mango.

The row's label and picture go with the word, to all of its cells. When the
word is already on a page that receives it, the moved cell keeps the place
(it lines up with the parent page) and the other becomes a gap, so no page
shows a word twice. An art row may leave the label blank: the picture changes
and the word keeps its English name, counted with the words that stay English.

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
import hashlib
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


def base_language(tag):
    """The language part of a BCP 47 tag: `ny-MW` → `ny` (`BoardLanguage.base`)."""
    return tag.replace("_", "-").split("-")[0].lower()


def look(tag):
    """The picture look a tag asks for: its region, uppercased (`ny-MW` → `MW`),
    or "" (`BoardLanguage.look`)."""
    for part in tag.replace("_", "-").split("-")[1:]:
        if (len(part) == 2 and part.isalpha()) or (len(part) == 3 and part.isdigit()):
            return part.upper()
    return ""


def target_key(language, key, local, known):
    """The word a row's cells hold: the row's own key, the plain key its `as`
    names, or `<language>-<word>` for `as <language>:<word>`."""
    language = base_language(language)
    if not local:
        return key
    if ":" in local:
        tag, _, word = local.partition(":")
        if tag != language or not word:
            raise SystemExit(f"labels: {key} as {local}: a local word is {language}:<word>")
        return f"{language}-{word.strip().lower().replace(' ', '_')}"
    if known is not None and local not in known:
        raise SystemExit(f"labels: {key} as {local}: no such word. Add it to the base vocabulary "
                         f"(tools/apply_word_pass.py), or write {language}:{local} if it exists "
                         f"only in this language")
    return local


def spacer(page_key, key, index):
    """A gap's key, stable from run to run (`TileToken.spacerPrefix`)."""
    return SPACER_PREFIX + "#" + hashlib.sha1(f"{page_key}/{key}/{index}".encode()).hexdigest()[:8]


def apply(board, words, pages, language, name=None, templates=None, description=None,
          art=None, word_classes=None, names=None, parts=None, more_art=None, known=None):
    """A labelled copy of `board`, and the keys left in English.

    `art` maps a row's key to its picture's bytes. The picture is carried in
    the file's `tiles` on the word the row's cells hold (`target_key`), tagged
    with the board's look (`look(language)`) — except a word that exists only
    in this language, whose picture is its only one and so universal. A carried system
    word is named by `names` (the English word: identity never changes on
    import); a local word by its label. `more_art` maps a key to further
    `(imageSet, bytes)` drawings. `known` is every word an `as` may name."""
    art = art or {}
    board_look = look(language)
    if art and not board_look:
        raise SystemExit(f"labels: art rows need a look: give --language a region, "
                         f"e.g. {base_language(language)}-MW")
    more_art = more_art or {}
    names = names or {}
    parts = parts or {}
    word_classes = word_classes or {}
    out = copy.deepcopy(board)
    if templates is not None and not any(p["key"] == ROW_PAGE_KEY for p in out["pages"]):
        out["pages"].append(own_row(templates))

    moves = {k: target_key(language, k, w.get("as", ""), known) for k, w in words.items() if w.get("as")}
    labels = {}
    for key, row in words.items():
        if row["label"]:
            labels.setdefault(moves.get(key, key), row["label"])
    for key, row in words.items():         # a word's own row wins over one moved onto it
        if row["label"] and key not in moves:
            labels[key] = row["label"]

    unlabelled = set()
    for page in out["pages"]:
        if page["key"] in pages:
            page["displayName"] = pages[page["key"]]
        moved_here = set()
        for tile in page["tiles"]:
            key = tile.get("key", "")
            if key in moves:
                tile["key"] = moves[key]
                moved_here.add(moves[key])
                tile["_moved"] = True
        for index, tile in enumerate(page["tiles"]):
            key = tile.get("key", "")
            if key in moved_here and not tile.pop("_moved", False):
                page["tiles"][index] = {"key": spacer(page["key"], key, index),
                                        "link": "", "isAudible": False}
                continue
            tile.pop("_moved", None)
            if not key or key.startswith(SPACER_PREFIX):
                continue
            if key in labels:
                tile["label"] = labels[key]
            else:
                unlabelled.add(key)

    used = {t.get("key") for p in out["pages"] for t in p["tiles"]}
    carried = {t["key"]: t for t in out.get("tiles") or []
               if t["key"] in used or t["key"] not in moves}
    for key, data in sorted(art.items()):
        own = moves.get(key, key)
        local = own.startswith(f"{base_language(language)}-") and ":" in words[key].get("as", "")
        drawings = [{"imageSet": image_set, "imageData": base64.b64encode(pic).decode("ascii")}
                    for image_set, pic in [(ART_SET, data), *more_art.get(key, [])]]
        if not local:
            for d in drawings:
                d["look"] = board_look
        entry = carried.get(own) or {
            "key": own,
            "wordClass": word_classes.get(own) or word_classes.get(key, "unspecified"),
            "displayName": (labels.get(own) if local else None)
                           or names.get(own, own.replace("_", " ").strip()),
        }
        entry["art"] = [a for a in entry.get("art", [])
                        if (a["imageSet"], a.get("look")) not in
                        {(d["imageSet"], d.get("look")) for d in drawings}] + drawings
        pos = parts.get(own) or (parts.get(key) if local else None)
        if pos and "partOfSpeech" not in entry:
            entry["partOfSpeech"] = pos
        carried[own] = entry
    if carried:
        out["tiles"] = [carried[k] for k in sorted(carried)]
    else:
        out.pop("tiles", None)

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
    ap.add_argument("--language", help="BCP 47 tag, e.g. es, ny-MW (the region is the picture look)")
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
    vocabulary = json.loads(VOCABULARY.read_text())
    # A word the board brought with it (a spreadsheet's `finished, actions`)
    # keeps the class it came with; the bundled vocabulary covers the rest.
    word_classes = {t["key"]: t["wordClass"] for t in board.get("tiles") or []
                    if t.get("wordClass") not in (None, "", "unspecified")}
    word_classes.update({t["key"]: t["wordClass"] for t in vocabulary})
    # TileModelCodable.resolvedLabel: the label, else the key with spaces.
    names = {t["key"]: t.get("label") or t["key"].replace("_", " ").strip() for t in vocabulary}
    parts = {key: pos for pos, keys in json.loads(PARTS_OF_SPEECH.read_text()).items() for key in keys}
    # A word the board brought (its `tiles`) carries its own part of speech.
    parts.update({t["key"]: t["partOfSpeech"] for t in board.get("tiles") or [] if t.get("partOfSpeech")})
    known = ({t["key"] for t in vocabulary} | {t["key"] for t in board.get("tiles") or []}
             | {t.get("key") for p in board["pages"] for t in p["tiles"]})
    for key, w in words.items():
        local = w.get("as", "")
        base = local.partition(":")[2].strip().lower().replace(" ", "_") if ":" in local else ""
        if base and base in known:
            print(f"  warning: {key} as {local}: `{base}` is already a word; "
                  f"use it ({base}) unless {local} means something English has no word for")
    out, unlabelled = apply(board, words, pages, args.language, args.name, templates, args.description,
                            art, word_classes, names, parts, more_art, known)
    if args.not_template:
        out["isTemplate"] = False

    used = {t.get("key") for p in out["pages"] for t in p["tiles"]} | set(art)
    unused = sorted(k for k in words if k not in used and k not in
                    {s for s, w in words.items() if w.get("as")})
    Path(args.out).write_text(json.dumps(out, indent=2, sort_keys=True, ensure_ascii=False) + "\n")
    placements = sum(1 for p in out["pages"] for t in p["tiles"] if "label" in t)
    print(f"{args.out}: {placements} placements labelled, {len(words)} words, {len(pages)} page titles")
    if unused:
        print(f"  {len(unused)} labelled words are not on the board: {' '.join(unused)}")
    if art:
        print(f"  {len(art)} words with a {look(args.language)} picture: {' '.join(sorted(art))}")
    moved = {k: w["as"] for k, w in words.items() if w.get("as")}
    if moved:
        print(f"  {len(moved)} cells hold another word: "
              + " ".join(f"{k}→{v}" for k, v in sorted(moved.items())))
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
    pictured, _ = apply(board, words, pages, "ny-MW", "B", templates, art={"eat": b"pic"},
                        word_classes={"eat": "actions"}, names={"eat": "eat"})
    home2, food2 = pictured["pages"][0], pictured["pages"][1]
    assert home2["tiles"][0]["key"] == "eat" and food2["tiles"][0]["key"] == "eat", \
        "a picture never forks the word"
    assert home2["tiles"][0]["label"] == "comer"
    assert pictured["tiles"] == [{"key": "eat", "wordClass": "actions", "displayName": "eat",
                                  "art": [{"imageSet": ART_SET, "imageData": "cGlj", "look": "MW"}]}], \
        pictured["tiles"]
    assert "tiles" not in out, "no art, no carried words"

    known = {"eat", "cat", "mango", "people"}
    local_words, _ = read_labels("key,label,says,art,as\neat,nsima,,x.heic,ny:nsima\n")
    local, _ = apply(board, local_words, {}, "ny-MW", "B", art={"eat": b"pic"},
                     word_classes={"eat": "actions"}, known=known)
    assert local["pages"][1]["tiles"][0] == {"key": "ny-nsima", "label": "nsima", "link": "",
                                             "isAudible": True}, local["pages"][1]["tiles"][0]
    assert local["tiles"] == [{"key": "ny-nsima", "wordClass": "actions", "displayName": "nsima",
                               "art": [{"imageSet": ART_SET, "imageData": "cGlj"}]}], \
        "a word only this language has: its picture is its only one, so universal"

    fruit, _ = read_labels("key,label,art,as\ncat,mango,x.heic,mango\n")
    moved, _ = apply(board, fruit, {}, "ny-MW", "B", art={"cat": b"pic"}, names={"mango": "mango"}, known=known)
    assert moved["pages"][0]["tiles"][2] == {"key": "mango", "label": "mango", "link": "",
                                             "isAudible": True}, "as names a base word"
    assert moved["tiles"][0]["key"] == "mango" and moved["tiles"][0]["art"][0]["look"] == "MW"

    twice = copy.deepcopy(board)
    twice["pages"][0]["tiles"].append({"key": "mango", "link": "", "isAudible": True})
    gap, _ = apply(twice, fruit, {}, "ny-MW", "B", known=known)
    keys = [t["key"] for t in gap["pages"][0]["tiles"]]
    assert keys[2] == "mango" and keys[3].startswith(SPACER_PREFIX) and keys.count("mango") == 1, \
        "the moved cell keeps the place; the other becomes a gap"
    again2, _ = apply(twice, fruit, {}, "ny-MW", "B", known=known)
    assert again2 == gap, "the gap's key is stable"
    try:
        apply(board, read_labels("key,label,as\neat,x,zebu\n")[0], {}, "ny-MW", known=known)
        raise AssertionError("an as naming no word was accepted")
    except SystemExit:
        pass

    pic_words, _ = read_labels("key,label,art\neat,,x.heic\n")
    pic, pic_left = apply(board, pic_words, {}, "ny-MW", "B", art={"eat": b"pic"}, names={"eat": "eat"})
    assert "label" not in pic["pages"][1]["tiles"][0] and pic["pages"][1]["tiles"][0]["key"] == "eat"
    assert pic["tiles"][0]["displayName"] == "eat" and "eat" in pic_left, "a picture-only row stays English"
    two, _ = apply(board, pic_words, {}, "ny-MW", "B", art={"eat": b"pic"},
                   more_art={"eat": [("classic", b"cls")]})
    assert two["tiles"][0]["art"] == [{"imageSet": ART_SET, "imageData": "cGlj", "look": "MW"},
                                      {"imageSet": "classic", "imageData": "Y2xz", "look": "MW"}], \
        "a second drawing rides beside the first, keyed by its set"
    try:
        apply(board, pic_words, {}, "ny", "B", art={"eat": b"pic"})
        raise AssertionError("art without a look was accepted")
    except SystemExit:
        pass
    assert pictured["language"] == "ny-MW" and look("ny-MW") == "MW" and look("ny") == "" \
        and look("es-419") == "419" and look("zh-Hant") == "" and base_language("ny-MW") == "ny"
    try:
        read_labels("key,english\neat,eat\n")
        raise AssertionError("a file without a label column is refused")
    except SystemExit:
        pass
    print("apply_labels self-test: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
