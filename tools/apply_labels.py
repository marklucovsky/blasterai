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

THE SOURCE BOARD
----------------
`BlasterAI60.blasterboard` is the shipping board exported whole. Rebuild it from
the app's own bundle with the test that checks it exports whole:

    TEST_RUNNER_BLASTER_EXPORT_DIR=/some/dir xcodebuild ... \\
      -only-testing:claudeBlastTests/SerialTests/BoardLanguageTests test
"""
import argparse
import copy
import csv
import io
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TEMPLATES = ROOT / "claudeBlast" / "Resources" / "page_templates.json"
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
        if not key or not label:
            continue
        if key.startswith("page:"):
            pages[key[len("page:"):]] = label
            continue
        if key in words:
            raise SystemExit(f"labels: {key} appears twice")
        says = (row.get("says") or "").strip()
        words[key] = {"label": label, "says": says}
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


def apply(board, words, pages, language, name=None, templates=None, description=None):
    """A labelled copy of `board`, and the keys left in English."""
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
            if row is None:
                unlabelled.add(key)
                continue
            tile["label"] = row["label"]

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
    out, unlabelled = apply(board, words, pages, args.language, args.name, templates, args.description)

    used = {t.get("key") for p in out["pages"] for t in p["tiles"]}
    unused = sorted(set(words) - used)
    Path(args.out).write_text(json.dumps(out, indent=2, sort_keys=True, ensure_ascii=False) + "\n")
    placements = sum(1 for p in out["pages"] for t in p["tiles"] if "label" in t)
    print(f"{args.out}: {placements} placements labelled, {len(words)} words, {len(pages)} page titles")
    if unused:
        print(f"  {len(unused)} labelled words are not on the board: {' '.join(unused)}")
    print(f"  {len(unlabelled)} words stay in English")
    return 0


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
    try:
        read_labels("key,english\neat,eat\n")
        raise AssertionError("a file without a label column is refused")
    except SystemExit:
        pass
    print("apply_labels self-test: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
