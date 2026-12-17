#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Mark Lucovsky
"""Write the batch that replays the Malawi kit's history into the kit repo.

    python3 tools/backfill_malawi.py --history ~/src/blasterai-kit-history/recovered \\
        --scaffold ~/src/blasterai-kits -o build/backfill-malawi.json
    python3 tools/send_kit_change.py --kits <empty kit checkout> --batch build/backfill-malawi.json --local-merge
    python3 tools/backfill_malawi.py --self-test

The kit repo (docs/design-malawi-launch.md) starts at inception: the first
guess at how Malawi should look, the trial rounds, the dialed-in description,
then the pictures, labels, sounds and the kit. This tool turns what we kept of
that into change specs for tools/send_kit_change.py, one per stage, dated when
it happened and pointing at the app commit that carried it.

`--history` is what was recovered from session 22 (2026-12-03..07): every
version of the style text, every subjects file, each round's keys, and
`rounds.json` (models, reference packs, costs, commands); `gaps.md` says what
could not be recovered. The narrative comes from docs/imageset-malawi-log.md;
the pictures, labels and clips from the app repo at each commit. The
backfill is faithful in content (every description, prompt and special
subject lands in the repo) and approximate in order: stages that happened
inside one app commit are split by key lists.

`--scaffold` is the kit repo checkout holding the review site (review/,
review-tests/, README.md, .gitignore, .github/): the last stage adds it.
"""
from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit_review  # noqa: E402

APP = Path(__file__).resolve().parent.parent
LOG = "docs/imageset-malawi-log.md"
LOC = "tools/localization"
K = "kits/ny-MW"
L = "looks/MW"

# The description, split where a reviewer would want to judge it: each
# dimension starts at its first words. Text between two starts belongs to the
# first, so a dimension may hold more than one sentence (dress does).
DIMENSIONS = [
    ("place", "Where", "Everyone lives in Malawi"),
    ("people", "People and skin", "All people are"),
    ("hair", "Hair", "Hair is natural"),
    ("dress", "Clothes", "Women often wear"),
    ("homes", "Homes", "Homes are"),
    ("ground", "The ground outdoors", "When the word is about a place outdoors"),
    ("food", "Food", "Food is Malawian"),
    ("tone", "How people are shown", "Show people as"),
]
CLASSIC = ("classic_people", "People in Classic's flat style", "Skin is one flat")
BASE_START = {"playful_3d": "3D clay/plasticine", "classic": "Flat 2D AAC pictogram"}

DATES = {  # Pacific time, as the work happened (session 22 transcript; app commits)
    "spec-v1": "2026-12-03T20:04:02-08:00",
    "round-1": "2026-12-03T20:04:48-08:00",
    "round-2": "2026-12-04T10:12:01-08:00",
    "labels": "2026-12-04T17:37:55-08:00",
    "round-3": "2026-12-04T18:01:46-08:00",
    "round-4": "2026-12-04T20:05:46-08:00",
    "round-5": "2026-12-05T15:46:09-08:00",
    "sounds": "2026-12-06T20:03:30-08:00",
    "looks": "2026-12-07T12:26:05-08:00",
    "kit": "2026-12-15T16:50:37-08:00",
}
COMMITS = {"spec": "d47cd0c4", "labels": "444e2dfe", "round-3": "9cbd1cf3", "round-5": "93f9f458",
           "sounds": "11213001", "looks": "bc9ce465", "kit": "ce5762fb"}


def split_style(text, base):
    """`(dimensions, base_style)` from one recovered style text."""
    starts = [(k, t, s) for k, t, s in DIMENSIONS]
    if CLASSIC[2] in text:
        starts.append(CLASSIC)
    cut = text.index(BASE_START[base])
    head, base_style = text[:cut].strip(), text[cut:].strip()
    found = sorted(((head.index(s), k, t) for k, t, s in starts if s in head))
    dims = []
    for i, (pos, k, t) in enumerate(found):
        end = found[i + 1][0] if i + 1 < len(found) else len(head)
        dim = {"key": k, "title": t, "text": head[pos:end].strip()}
        if k == CLASSIC[0]:
            dim["base"] = "classic"
        dims.append(dim)
    return dims, base_style


def look_json(version, history, styles, anchors):
    """look.json from {base: style text}; the dimensions shared by every base
    come from the first, base-only ones from their own."""
    dims, bases = [], {}
    for base, text in styles.items():
        d, base_style = split_style(text, base)
        for dim in d:
            if not any(x["key"] == dim["key"] for x in dims):
                dims.append(dim)
        bases[base] = {"style": base_style, "anchors": anchors[base]}
    look = {"id": "MW", "name": "Malawi", "version": version,
            "about": "How BlasterAI's pictures look for Malawi. The dimensions are what the drawing is "
                     "told, in order, ahead of the base style's own description (bases.<set>.style).",
            "dimensions": dims, "bases": bases, "history": history}
    for base, text in styles.items():  # the split must give back exactly what was sent
        assert f"{kit_review.style_text(look, base)} {bases[base]['style']}" == text, base
    return look


def section(doc, start, stop):
    i = doc.index(start)
    j = doc.find(stop, i + len(start))
    return doc[i:j if j > 0 else None].strip() + "\n"


def git_show(commit, path):
    return subprocess.run(["git", "-C", str(APP), "show", f"{commit}:{path}"],
                          capture_output=True, check=True).stdout


def git_files(commit, path):
    out = subprocess.run(["git", "-C", str(APP), "ls-tree", "-r", "--name-only", commit, "--", path],
                         capture_output=True, text=True, check=True).stdout
    return [Path(p).stem for p in out.split()]


def build(history, scaffold, base_board=None):
    H = Path(history)
    rounds = json.loads((H / "rounds.json").read_text())
    styles = {p.stem: p.read_text().strip() for p in (H / "style").glob("*.txt")}
    keys = {p.stem: [k for k in p.read_text().split() if k] for p in (H / "keys").glob("*.txt")}
    subj = {p.stem: json.loads(p.read_text()) for p in (H / "subjects").glob("*.json") if p.stem != "index"}
    gaps = (H / "gaps.md").read_text()
    doc = subprocess.run(["git", "-C", str(APP), "show", f"HEAD:{LOG}"], capture_output=True, text=True,
                         check=True).stdout

    def run(name):
        return [r for r in rounds if r["round"].split()[0] == name]

    def round_files(n, extra_keys=(), extra_subjects=(), style_names=()):
        """Copies of one round's inputs into looks/MW/rounds/round-N/."""
        dest = f"{L}/rounds/round-{n}"
        ops = [{"to": f"{dest}/run.json", "json": run(str(n))}]
        for name in extra_keys:
            ops.append({"to": f"{dest}/keys-{re.sub(r'^round[0-9-]*?-(?=[a-z])', '', name)}.txt",
                        "text": "\n".join(keys[name]) + "\n"})
        for name in extra_subjects:
            short = name.split("-", 1)[1] if "-" in name else "all"
            ops.append({"to": f"{dest}/subjects-{short}.json", "json": subj[name]})
        for name in style_names:
            ops.append({"to": f"{dest}/{name if name.startswith('style') else 'style-' + name}.txt",
                        "text": styles[name] + "\n"})
        return ops

    p3d_anchor_note = ("The pictures themselves were not kept; the frozen pack was round 1's own drawings "
                       "of these words.")
    anchors_p3d_r1 = {"keys": ["cookie", "hot", "mom", "play"], "kept": False,
                      "note": "Playful 3D's own reference pack (round 1 only)."}
    anchors_p3d = {"keys": ["teacher", "boy", "house", "dinner"], "kept": False, "note": p3d_anchor_note}
    anchors_classic = {"keys": ["boy", "dinner", "house", "teacher"], "kept": False,
                       "note": "First drawn against Classic Dark's big, car, me and speak; boy is the second "
                               "try, with the hair line. The pictures themselves were not kept."}

    h1 = [{"version": 1, "date": DATES["spec-v1"][:10],
           "change": "First guess, written from general knowledge, not by anyone who lives in Malawi."}]
    h2 = h1 + [{"version": 2, "date": DATES["round-2"][:10],
                "change": "Round 1 drew every chitenje in the same print: the prints now vary, and no two "
                          "people wear the same one."}]
    h4 = h2 + [{"version": 3, "date": "2026-12-05",
                "change": "Classic: skin is one flat brown fill, and a chitenje print a few bold flat shapes."},
               {"version": 4, "date": "2026-12-05",
                "change": "Classic: the first anchors copied the reference figures' wavy hair, so hair has "
                          "its own line."}]
    look1 = look_json(1, h1, {"playful_3d": styles["style-v1"]}, {"playful_3d": anchors_p3d_r1})
    look2 = look_json(2, h2, {"playful_3d": styles["style-v2"]}, {"playful_3d": anchors_p3d})
    look4 = look_json(4, h4, {"playful_3d": styles["style-v2"], "classic": styles["classic-v2"]},
                      {"playful_3d": anchors_p3d, "classic": anchors_classic})

    def merged(*names):
        out = {}
        for n in names:
            out.update(subj[n])
        return dict(sorted(out.items()))

    s3 = merged("round2-probe", "round3", "round3-local", "round3-redo", "round3-gapfill")
    s4 = merged("round2-probe", "round3", "round3-local", "round3-redo", "round3-gapfill", "round4-brandi")
    s5 = merged("round2-probe", "round3", "round3-local", "round3-redo", "round3-gapfill", "round4-brandi",
                "round5-redo")

    spec_text = (section(doc, "## The sample spec", "\n---\n")
                 .replace("## The sample spec", "# The Malawi look: the first spec", 1))
    probe_keys = sorted(keys["round1-2-probe"])  # round 2's tiles became the demo's pictures
    r3_keys = sorted((set(keys["round3-first-pass"]) | set(keys["round3-local"]) | set(keys["round3-gapfill"]))
                     - set(probe_keys))
    all_art = git_files(COMMITS["round-3"], f"{LOC}/ny-demo/art")
    r4_keys = sorted(set(all_art) - set(r3_keys) - set(probe_keys))
    assert set(r4_keys) == set(keys["round4-brandi"]), sorted(set(r4_keys) ^ set(keys["round4-brandi"]))
    gap_note = "See looks/MW/rounds/gaps.md for what could not be recovered."

    stages = [
        {"slug": "2026-12-03-look-spec-v1", "kind": "look-spec", "date": DATES["spec-v1"],
         "appCommit": COMMITS["spec"],
         "title": "The Malawi look, first guess",
         "summary": "Who the pictures are for, what looks wrong in Playful 3D, and a first description of "
                    "Malawi for the drawing, written by outsiders for the team to correct. With 14 tiles' "
                    "own subject lines and the questions for the team.",
         "write": [{"to": f"{L}/look.json", "json": look1},
                   {"to": f"{L}/subjects.json", "json": dict(sorted(subj["round1-probe"].items()))},
                   {"to": f"{L}/spec.md", "text": spec_text}]},
        {"slug": "2026-12-03-round-1", "kind": "round", "date": DATES["round-1"], "appCommit": COMMITS["spec"],
         "title": "Trial round 1: 16 tiles", "model": "gpt-image-2.6-sunburst", "tiles": 16, "cost": 0.86,
         "summary": "Sixteen tiles drawn from the first description: people, homes, school, church, market, "
                    "breakfast, dinner, white maize, a chitenje dress.",
         "lessons": ["Places and food read as Malawi at the first try.",
                     "Every chitenje came out in the same print.",
                     "Skin tones were narrow, mostly mid-brown; mom and grandma looked alike."],
         "missing": ["the single tiles (only the composite survives)", "the reference pack images"],
         "copy": [{"from": f"git:{COMMITS['spec']}:docs/imageset-malawi/round1.jpg",
                   "to": f"{L}/rounds/round-1/composite.jpg"}],
         "write": [{"to": f"{L}/rounds/round-1/notes.md", "text": section(doc, "### Round 1", "\n### ")},
                   *round_files(1, ["round1-2-probe"], ["round1-probe"], ["style-v1"]),
                   {"to": f"{L}/rounds/gaps.md", "text": gaps}]},
        {"slug": "2026-12-04-round-2", "kind": "round", "date": DATES["round-2"], "appCommit": COMMITS["spec"],
         "title": "Trial round 2: varied prints, a frozen reference pack", "model": "gpt-image-2.6-sunburst",
         "tiles": 16, "cost": 0.86,
         "summary": "The description now asks for varied chitenje prints; four people got their own skin "
                    "tone and print; round 1's teacher, boy, house and dinner became the reference pack. "
                    "These 16 pictures went on to the demo board.",
         "lessons": ["Prints differ only where a subject names them.",
                     "The model pulls skin tones toward the middle; a range has to be asked for tile by tile."],
         "missing": ["the reference pack images"],
         "affects": ["picture:*"],
         "copy": [{"from": f"git:{COMMITS['round-3']}:{LOC}/ny-demo/art", "to": f"{K}/ny-demo/art",
                   "only": probe_keys},
                  {"from": f"git:{COMMITS['spec']}:docs/imageset-malawi/probe.jpg",
                   "to": f"{L}/rounds/round-2/composite.jpg"},
                  {"from": f"git:{COMMITS['spec']}:docs/imageset-malawi/round1-vs-round2.jpg",
                   "to": f"{L}/rounds/round-2/round1-vs-round2.jpg"}],
         "write": [{"to": f"{L}/look.json", "json": look2},
                   {"to": f"{L}/subjects.json", "json": dict(sorted(subj["round2-probe"].items()))},
                   {"to": f"{L}/rounds/round-2/notes.md", "text": section(doc, "### Round 2", "\n### ")},
                   *round_files(2, ["round1-2-probe"], ["round2-probe"], ["style-v2"])]},
        {"slug": "2026-12-04-labels", "kind": "labels", "date": DATES["labels"], "appCommit": COMMITS["labels"],
         "title": "Placeholder Chichewa labels for BlasterAI 60",
         "summary": "A first Chichewa word for each word on BlasterAI 60, as placeholders until the team's "
                    "review.",
         "copy": [{"from": f"git:{COMMITS['labels']}:{LOC}/ny-demo/labels.csv", "to": f"{K}/ny-demo/labels.csv"}]},
        {"slug": "2026-12-04-round-3", "kind": "round", "date": DATES["round-3"], "appCommit": COMMITS["round-3"],
         "title": "Round 3: the Chichewa demo board's pictures", "model": "gpt-image-2.6-sunburst",
         "tiles": len(r3_keys), "cost": 9.15,
         "summary": "Every person, pronoun, feeling and social tile on the demo board, 11 Malawian foods and "
                    "places drawn in English words' cells, 10 redraws and 8 gap fills.",
         "lessons": ["Name the chitenje print on every tile; the description alone drifts back to one print.",
                     "Unnamed boys and men default to one shirt colour: name clothing in the subject.",
                     "A derived tile (your_turn) needs its own redraw."],
         "missing": ["default subject lines for keys without their own (they came from the base set)", gap_note],
         "copy": [{"from": f"git:{COMMITS['round-3']}:{LOC}/ny-demo/art", "to": f"{K}/ny-demo/art",
                   "only": r3_keys, "merge": True},
                  {"from": f"git:{COMMITS['round-3']}:{LOC}/ny-demo/labels.csv", "to": f"{K}/ny-demo/labels.csv"}],
         "write": [{"to": f"{L}/subjects.json", "json": s3},
                   {"to": f"{L}/rounds/round-3/notes.md",
                    "text": section(doc, "### Round 3: the Chichewa demo", "\n### ")},
                   *round_files(3, ["round3-first-pass", "round3-local", "round3-redo", "round3-gapfill"],
                                ["round3", "round3-local", "round3-redo", "round3-gapfill"], ["style-v2"])]},
        {"slug": "2026-12-04-round-4", "kind": "round", "date": DATES["round-4"], "appCommit": COMMITS["round-3"],
         "title": "Round 4: the words on Brandi's board", "model": "gpt-image-2.6-sunburst",
         "tiles": len(r4_keys), "cost": 1.13,
         "summary": "The words Brandi's spreadsheet uses that round 3 hadn't drawn: verbs, object pronouns "
                    "and places. With her board's placeholder labels.",
         "copy": [{"from": f"git:{COMMITS['round-3']}:{LOC}/ny-demo/art", "to": f"{K}/ny-demo/art",
                   "only": r4_keys, "merge": True},
                  {"from": f"git:{COMMITS['round-3']}:{LOC}/brandis-board/labels.csv",
                   "to": f"{K}/brandis-board/labels.csv"}],
         "write": [{"to": f"{L}/subjects.json", "json": s4},
                   {"to": f"{L}/rounds/round-4/notes.md",
                    "text": "# Round 4: Brandi's board\n\n21 tiles: the words Brandi's spreadsheet "
                            "(`tools/localization/brandis-board/`) uses that round 3 hadn't drawn — verbs, "
                            "object pronouns, places. Same description (version 2) and frozen pack as round 3.\n"},
                   *round_files(4, ["round4-brandi"], ["round4-brandi"])]},
        {"slug": "2026-12-05-round-5-classic", "kind": "round", "date": DATES["round-5"],
         "appCommit": COMMITS["round-5"],
         "title": "Round 5: every picture again in Classic", "model": "gpt-image-2.6-sunburst",
         "tiles": 209, "cost": 11.52,
         "summary": "All 198 demo pictures drawn again on Classic, so a caregiver on Classic sees Malawi too. "
                    "The description gained two Classic lines (flat skin, flat prints) and a hair line.",
         "lessons": ["Hair needed a line of its own: the first anchors copied the reference figures' wavy hair.",
                     "Unnamed boys wear a red shirt, copied from the anchor boy."],
         "missing": ["subjects-round5-merged.json was rebuilt from its inputs, not seen", gap_note],
         "affects": ["picture:*"],
         "copy": [{"from": f"git:{COMMITS['round-5']}:{LOC}/ny-demo/art-classic", "to": f"{K}/ny-demo/art-classic"}],
         "write": [{"to": f"{L}/look.json", "json": look4},
                   {"to": f"{L}/subjects.json", "json": s5},
                   {"to": f"{L}/rounds/round-5/notes.md", "text": section(doc, "### Round 5: Classic", "\n### ")},
                   *round_files(5, ["round5-anchorA", "round5-anchorB", "round5-all", "round5-redo"],
                                ["round5-merged", "round5-redo"], ["classic-v1", "classic-v2"])]},
        {"slug": "2026-12-06-sounds", "kind": "sounds", "date": DATES["sounds"], "appCommit": COMMITS["sounds"],
         "title": "Chichewa sounds: synthetic clips, voice ny:mms-1",
         "summary": "A clip for every labelled word, from Meta's MMS-TTS Chichewa model (CC-BY-NC 4.0), as "
                    "placeholders until recorded voices replace them.",
         "copy": [{"from": f"git:{COMMITS['sounds']}:{LOC}/ny-demo/audio", "to": f"{K}/ny-demo/audio"},
                  {"from": f"git:{COMMITS['sounds']}:{LOC}/brandis-board/audio", "to": f"{K}/brandis-board/audio"}]},
        {"slug": "2026-12-07-pictures-per-look", "kind": "kit", "date": DATES["looks"],
         "appCommit": COMMITS["looks"],
         "title": "Pictures per look: words keep their keys",
         "summary": "The ny-<word> copies are gone: a word keeps its key and its Malawi pictures carry "
                    "look MW. Labels and clips follow.",
         "copy": [{"from": f"git:{COMMITS['looks']}:{LOC}/{d}", "to": f"{K}/{d}"} for d in (
             "ny-demo/labels.csv", "ny-demo/art", "ny-demo/art-classic", "ny-demo/audio",
             "brandis-board/labels.csv", "brandis-board/audio")]},
        {"slug": "2026-12-15-kit-ny-MW", "kind": "kit", "date": DATES["kit"], "appCommit": COMMITS["kit"],
         "title": "Kit ny-MW 2026.12.1",
         "summary": "The kit manifest: labels from the demo and Brandi's board, Malawi pictures for Playful "
                    "3D and Classic, the ny:mms-1 voice. With the two boards the review navigates by.",
         "copy": [*([{"from": str(base_board), "to": "boards/source/BlasterAI60.blasterboard"}] if base_board else []),
                  *[{"from": f"git:{COMMITS['kit']}:{LOC}/{d}", "to": f"{K}/{d}"} for d in (
                      "ny-demo/labels.csv", "brandis-board/labels.csv")]],
         "write": [{"to": f"{K}/kit.json", "json": kit_manifest(COMMITS["kit"])},
                   *[{"to": f"boards/{slug}.json", "json": outline} for slug, outline in boards_at(COMMITS["kit"])]]},
    ]
    sc = Path(scaffold) if scaffold else None
    if sc:
        stages.append({
            "slug": "2026-12-16-review-site", "kind": "tooling", "date": None,
            "title": "The review site and the change path",
            "summary": "The review page (Look, Boards, Search), the function that turns a reviewer's answers "
                       "into this repo's pull requests, its tests, and the README.",
            "copy": [{"from": str(sc / p), "to": p} for p in ("README.md", ".gitignore", "review", "review-tests",
                                                              ".github") if (sc / p).exists() and p != "review"]
                    + [{"from": str(sc / "review" / p), "to": f"review/{p}"}
                       for p in ("index.html", "app.js", "style.css", "functions") if (sc / "review" / p).exists()]})
    return stages


def kit_manifest(commit):
    """The kit manifest as the app repo keeps it (tools/localization/kits/ny-MW/,
    sources two folders up), with its paths made relative to kits/ny-MW/."""
    def fix(v):
        if isinstance(v, str):
            return v[len("../../"):] if v.startswith("../../") else v
        if isinstance(v, list):
            return [fix(x) for x in v]
        if isinstance(v, dict):
            return {k: fix(x) for k, x in v.items()}
        return v
    return fix(json.loads(git_show(commit, f"{LOC}/kits/ny-MW/kit.json")))


def boards_at(commit):
    templates = json.loads(git_show(commit, "claudeBlast/Resources/page_templates.json"))
    for path in (f"{LOC}/ny-demo/BlasterAI60-ny.blasterboard",
                 f"{LOC}/brandis-board/brandis-board-source.blasterboard"):
        board = json.loads(git_show(commit, path))
        outline = kit_review.board_outline(board, templates.get("systemRow"))
        if "brandis" in path:
            outline["name"], outline["slug"] = "Brandi's board", "brandis-board"
        yield re.sub(r"[^a-z0-9-]+", "-", outline["slug"].lower()).strip("-"), outline


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--history", help="the recovered session 22 inputs")
    ap.add_argument("--scaffold", help="the kit repo checkout with the review site")
    ap.add_argument("--base-board", help="BlasterAI 60 exported whole from the app (the kit's boards are "
                                         "built from it); lands in boards/source/")
    ap.add_argument("-o", "--out", help="where to write the batch")
    ap.add_argument("--now", help="the date of the last stage (default: now)")
    ap.add_argument("--self-test", action="store_true")
    args = ap.parse_args(argv)
    if args.self_test:
        return self_test()
    if not (args.history and args.out):
        ap.error("--history and -o are required")
    stages = build(Path(args.history).expanduser(), Path(args.scaffold).expanduser() if args.scaffold else None,
                   Path(args.base_board).expanduser() if args.base_board else None)
    from datetime import datetime
    for s in stages:
        if s["date"] is None:
            s["date"] = args.now or datetime.now().astimezone().isoformat(timespec="seconds")
    Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    Path(args.out).write_text(json.dumps(stages, indent=1, ensure_ascii=False) + "\n")
    for s in stages:
        print(f"{s['date'][:16]}  {s['kind']:9} {s['title']}")
    print(f"{len(stages)} stages → {args.out}")
    return 0


def self_test():
    p3d = ("Everyone lives in Malawi, here. All people are Black. Hair is natural. Women often wear a chitenje. "
           "Chitenje vary. Homes are brick. When the word is about a place outdoors, red earth. Food is Malawian. "
           "Show people as well. 3D clay/plasticine sculpture.")
    classic = p3d.replace(" 3D clay/plasticine sculpture.",
                          " Skin is one flat fill. Hair drawn coiled. Flat 2D AAC pictogram illustration.")
    dims, base = split_style(p3d, "playful_3d")
    assert [d["key"] for d in dims] == [k for k, _, _ in DIMENSIONS]
    assert dims[3]["text"] == "Women often wear a chitenje. Chitenje vary.", "text between starts stays together"
    assert base == "3D clay/plasticine sculpture."
    look = look_json(4, [], {"playful_3d": p3d, "classic": classic},
                     {"playful_3d": {"keys": []}, "classic": {"keys": []}})
    assert look["dimensions"][-1] == {"key": "classic_people", "title": CLASSIC[1],
                                      "text": "Skin is one flat fill. Hair drawn coiled.", "base": "classic"}
    assert kit_review.style_text(look, "playful_3d").endswith("Show people as well.")
    print("backfill_malawi self-test: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
