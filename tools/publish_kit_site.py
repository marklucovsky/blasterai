#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Mark Lucovsky
"""Publish a released kit to its web site, kits.blasterai.app/<kit>/.

    python3 tools/publish_kit_site.py build/ny-MW.blasterkit \\
        --kit-json kits/kits/ny-MW/kit.json --released 2026-12-19 \\
        --site ~/src/blasterai-kits/review [--kits ~/src/blasterai-kits]
    python3 tools/publish_kit_site.py --self-test

The kit site is a view of a *release*, as the review site is a view of a round:
the kit's home page, Talk (the app's Talk mode in a browser) and Print. This
writes what they read, under <site>/kits/<kit>/data/:

    site.json   the kit (name, language, version, release date, goal, author),
                its boards (pages of cells: key, link, audible, link colour,
                level; row 1; the grid it was designed for; page titles in the
                kit's language), and every word on them (label, part of speech,
                the look's pictures, BlasterAI's own, the recorded sound)
    pictures/   the look's and BlasterAI's base pictures: Playful 3D as JPEGs,
                Classic as WebPs with their transparency (a cut-out on the tint)
    sounds/     the kit's recorded clips

and <site>/kits/index.json, the kits the site shows. Nothing about review
(status, hashes, notes, history) is written: a release is what it is.

Pictures, base pictures and sounds come from publish_review.round_data, so
the kit site and the review site make them the same way. The part-of-speech
colours are the app's (Services/VocabularyClasses.swift); FITZGERALD below is
that table, and the self-test holds the two together by hand-copied values.
"""

from __future__ import annotations

import argparse
import json
import shutil
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit_review  # noqa: E402
import publish_review  # noqa: E402

APP = Path(__file__).resolve().parent.parent
TEMPLATES = APP / "claudeBlast" / "Resources" / "page_templates.json"

# The Modified Fitzgerald Key, as the app draws it: (full colour, the tile's
# ground: the full colour mixed 55% toward white). VocabularyClasses.swift.
FITZGERALD = {
    "pronoun": ("#FACC33", "#FDE8A3"), "verb": ("#4DB859", "#AFDFB4"),
    "adjective": ("#5CB3F5", "#B6DCFA"), "adverb": ("#5CB3F5", "#B6DCFA"),
    "noun": ("#F59929", "#FAD19F"), "question": ("#9E66D1", "#D3BAEA"),
    "negation": ("#E64A45", "#F4ADAB"), "social": ("#F28CB8", "#F9CBDF"),
    "interjection": ("#F28CB8", "#F9CBDF"), "preposition": ("#9EA3AB", "#D3D6D9"),
    "determiner": ("#9EA3AB", "#D3D6D9"), "conjunction": ("#9EA3AB", "#D3D6D9"),
}
NONE_COLOR = ("#F7F7F7", "#F7F7F7")         # a word with no part of speech
FOLDER = ("#2942AD", "#9FAADA")              # a silent folder (LinkColorMode navy)
# Words the app draws as their (translated) label rather than a picture.
TEXT_TILE_WORDS = {"a", "the", "and", "is", "at", "am", "are", "was", "an"}


def board_data(board, labels, titles, system_row):
    """A board as Talk and Print draw it: every page's cells as the app holds
    them, row 1, and the page titles in the kit's language."""
    pages, row = [], None
    for page in board.get("pages", []):
        # A spacer ("<spacer>#id", PageSpec.spacerPrefix) keeps its cell and draws nothing.
        cells = [{"key": "" if t.get("key", "").startswith("<spacer>") else t.get("key", ""),
                  **({"link": t["link"]} if t.get("link") else {}),
                  **({"audible": True} if t.get("isAudible") else {}),
                  **({"linkColor": t["linkColor"]} if t.get("linkColor") else {}),
                  **({"level": t["revealLevel"]} if t.get("revealLevel") else {})}
                 for t in page.get("tiles", [])]
        if page["key"] == "<row>":
            row = {"cells": cells, "placement": page.get("barPlacement", "top")}
            continue
        name = titles.get(page["key"]) or page.get("displayName") or page["key"].replace("_", " ").capitalize()
        pages.append({"key": page["key"], "name": name, "cells": cells})
    if row is None and system_row:     # the app's inherited row 1 (BoardChrome)
        row = {"cells": [{"key": c["key"], "link": c.get("page", ""), "linkColor": c.get("linkColor", ""),
                          "level": c.get("level", 3)} for c in system_row], "placement": "top"}
    designed = board.get("designedFor", "ipad-10x6")
    cols, rows = (int(x) for x in designed.rsplit("-", 1)[-1].split("x")) if "x" in designed else (10, 6)
    return {"slug": board.get("slug") or board.get("id", ""), "name": board.get("name", ""),
            "description": board.get("description", ""), "designedFor": designed, "cols": cols, "rows": rows,
            "home": board.get("homePageKey", "home"), "level": board.get("revealLevel"),
            "row": row, "pages": pages}


def site_data(built, kit_json, released, out, english=None, classes=None, base_art=None, convert=True):
    """site.json as a dict, writing pictures and sounds under `out`."""
    kit = built["kit"]
    labels = {k: v.get("label", "") for k, v in (built.get("labels") or {}).items()}
    titles = built.get("pageTitles") or {}
    system_row = json.loads(TEMPLATES.read_text()).get("systemRow") if TEMPLATES.exists() else None
    boards = [board_data(b, labels, titles, system_row) for b in built.get("boards", [])]
    outlines = [{"pages": [{"cells": p["cells"]} for p in b["pages"]], "row": b["row"]} for b in boards]
    keys = publish_review.board_keys(outlines)
    if base_art is None:
        base_art = publish_review.base_pictures(sorted(keys | {t["key"] for t in built.get("tiles", [])}))
    rd = publish_review.round_data(built, english or {}, {}, convert=convert, out=out, boards=outlines,
                                   base_art=base_art, classes=classes or {},
                                   # Classic is a cut-out drawn onto the tile's colour (TileFace): keep its alpha.
                                   alpha_sets=("classic",))
    words = {}
    for w in rd["words"]:
        if w["key"] not in keys:
            continue
        label = w["label"] or labels.get(w["key"], "")
        words[w["key"]] = {
            "label": label, **({"says": w["says"]} if w.get("says") and w["says"] != label else {}), "english": w["english"], "pos": w.get("pos", ""),
            "pictures": w["pictures"], "base": w.get("base", []), "sound": w["sound"],
            **({"glyph": True} if w["key"] in TEXT_TILE_WORDS or not (w["pictures"] or w.get("base")) else {}),
        }
    return {
        "kit": {"id": kit["id"], "name": kit_json.get("name") or kit["name"], "language": kit.get("language", ""),
                "version": kit["version"], "released": released, "goal": kit_json.get("goal", ""),
                "authorName": kit.get("authorName", ""), "voice": kit.get("voice", ""), "look": kit.get("look", ""),
                "languageName": kit_json.get("languageName") or kit.get("language", ""),
                "nativeName": kit_json.get("nativeName") or kit_json.get("languageName") or kit.get("language", ""),
                "speech": {**publish_review.SPEECH_DEFAULT, **(kit_json.get("speech") or {})}},
        "colors": {**{p: list(c) for p, c in FITZGERALD.items()}, "none": list(NONE_COLOR), "folder": list(FOLDER)},
        "boards": boards,
        "words": words,
    }


def publish(built_path, kit_json_path, released, site, kits=None):
    built = json.loads(Path(built_path).read_text())
    kit_json = json.loads(Path(kit_json_path).read_text()) if kit_json_path else {}
    kid = built["kit"]["id"]
    out = Path(site) / "kits" / kid / "data"
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)
    english = kit_review.english_names(kit_json, Path(kit_json_path).parent) if kit_json_path and kits else {}
    data = site_data(built, kit_json, released, out, english=english, classes=publish_review.word_classes())
    (out / "site.json").write_text(json.dumps(data, ensure_ascii=False, separators=(",", ":")) + "\n")
    index_path = Path(site) / "kits" / "index.json"
    index = json.loads(index_path.read_text()) if index_path.exists() else {"kits": {}}
    index["kits"][kid] = {"name": data["kit"]["name"], "version": data["kit"]["version"], "released": released,
                          "boards": [{"slug": b["slug"], "name": b["name"]} for b in data["boards"]]}
    index_path.write_text(json.dumps(index, indent=1, ensure_ascii=False) + "\n")
    cells = sum(len(p["cells"]) for b in data["boards"] for p in b["pages"])
    pics = sum(1 for w in data["words"].values() if w["pictures"])
    sounds = sum(1 for w in data["words"].values() if w["sound"])
    print(f"{out}: {kid} {data['kit']['version']}, {len(data['boards'])} board(s), {cells} cells, "
          f"{len(data['words'])} words ({pics} with the look's pictures, {sounds} with sounds)")
    return data


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("built", nargs="?", help="the release's .blasterkit")
    ap.add_argument("--kit-json", help="the kit.json the release was built from (goal, name, speech)")
    ap.add_argument("--kits", help="the kit repo checkout (for English names)")
    ap.add_argument("--released", default="", help="the release date (YYYY-MM-DD)")
    ap.add_argument("--site", help="the review site folder (writes <site>/kits/)")
    ap.add_argument("--self-test", action="store_true")
    args = ap.parse_args(argv)
    if args.self_test:
        return self_test()
    if not (args.built and args.site):
        ap.error("a .blasterkit and --site are required")
    publish(args.built, args.kit_json, args.released, args.site, args.kits)
    return 0


def self_test():
    import base64
    pixel = base64.b64encode(b"\x89PNG fake").decode()
    built = {
        "kit": {"id": "xx-YY", "name": "Test", "version": "1.2", "language": "xx-YY", "voice": "xx:a",
                "authorName": "Team", "look": "YY"},
        "labels": {"eat": {"label": "kudya"}, "a": {"label": "ka", "says": "kha"}, "food": {"label": "chakudya"}},
        "pageTitles": {"food": "Chakudya"},
        "tiles": [{"key": "eat", "art": [{"imageSet": "playful_3d", "imageData": pixel}]}],
        "boards": [{"slug": "core", "name": "Core", "homePageKey": "home", "designedFor": "ipad-10x6", "revealLevel": 4,
                    "pages": [{"key": "home", "tiles": [{"key": "eat", "isAudible": True, "link": "food", "revealLevel": 1},
                                                        {"key": "<spacer>#ab12", "isAudible": False, "link": ""},
                                                        {"key": "a", "isAudible": True, "link": ""}]},
                              {"key": "food", "tiles": [{"key": "eat", "isAudible": True, "link": ""}]},
                              {"key": "<row>", "tiles": [{"key": "food", "isAudible": False, "link": "food",
                                                          "linkColor": "noun"}]}]}],
    }
    # The round_data item reader needs the kit's tiles shaped as items; use the real reader.
    with tempfile.TemporaryDirectory() as d:
        out = Path(d) / "data"
        data = site_data(built, {"goal": "Talkers.", "name": "Test kit", "languageName": "Testish"}, "2026-12-19", out,
                         classes={"eat": ("actions", "verb"), "a": ("small", "determiner")},
                         base_art={}, convert=False)
        assert data["kit"]["goal"] == "Talkers." and data["kit"]["name"] == "Test kit" and data["kit"]["released"] == "2026-12-19"
        assert data["kit"]["languageName"] == data["kit"]["nativeName"] == "Testish"
        assert data["words"]["a"]["says"] == "kha" and "says" not in data["words"]["eat"]
        b = data["boards"][0]
        assert (b["cols"], b["rows"], b["home"]) == (10, 6, "home")
        assert b["row"]["cells"][0] == {"key": "food", "link": "food", "linkColor": "noun"}, b["row"]
        assert [p["key"] for p in b["pages"]] == ["home", "food"] and b["pages"][1]["name"] == "Chakudya"
        home = b["pages"][0]["cells"]
        assert home[0] == {"key": "eat", "link": "food", "audible": True, "level": 1} and home[1] == {"key": ""}
        w = data["words"]
        assert w["eat"]["label"] == "kudya" and w["eat"]["pos"] == "verb" and w["eat"]["pictures"]
        assert w["a"].get("glyph") and w["a"]["label"] == "ka", "a function word is drawn as its label"
        assert all(k not in w["eat"] for k in ("status", "hash", "notes", "history", "parts")), "no review fields"
        for page in b["pages"] + [b["row"]]:
            for c in page["cells"]:
                assert not c["key"] or c["key"] in w or c.get("link"), f"cell {c} resolves"
        assert data["colors"]["verb"] == ["#4DB859", "#AFDFB4"] and data["colors"]["folder"] == ["#2942AD", "#9FAADA"]
        # The app's table, by hand (VocabularyClasses.swift fitzgerald), so a drift shows here.
        assert {p: c[0] for p, c in FITZGERALD.items() if p in ("pronoun", "noun", "question", "negation")} == \
            {"pronoun": "#FACC33", "noun": "#F59929", "question": "#9E66D1", "negation": "#E64A45"}
        # Without its own <row>, a board gets the app's inherited system row.
        plain = board_data({"pages": [{"key": "home", "tiles": []}]}, {}, {},
                           [{"key": "people", "page": "people", "level": 3, "linkColor": "pronoun"}])
        assert plain["row"]["cells"] == [{"key": "people", "link": "people", "linkColor": "pronoun", "level": 3}]
    print("publish_kit_site self-test: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
