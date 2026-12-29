#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Mark Lucovsky
"""Start a kit: the intake answers in, a change for the kit repo out.

    python3 tools/new_kit.py intake.json --kits ~/src/blasterai-kits-live -o build/
    python3 tools/send_kit_change.py --kits ~/src/blasterai-kits-live build/<slug>.json --push
    python3 tools/new_kit.py --self-test

The intake file holds what is known so far; only the first four are required:

    {"id": "ja-JP", "language": "ja-JP", "languageName": "Japanese",
     "boardName": "BlasterAI 60 — 日本語",
     "nativeName": "日本語", "audience": "a Japanese parent or teacher",
     "name": "Japanese — Japan", "boardDescription": "...", "authorName": "BlasterAI",
     "goal": "", "speech": {"runtimeTTS": "device", "required": "none"},
     "look": {"id": "JP", "name": "Japan"},
     "answers": {"2": "Hiragana for now."}}

`answers` are to the numbered questions in
docs/design-kit-access-and-commissioning.md (§3), which become the kit's
`intake.md`, with a space under each one still to be asked.

The change it writes:

    kits/<id>/kit.json             the kit, its boards built from BlasterAI 60
    kits/<id>/words.csv            its own words: none yet
    kits/<id>/machine/labels.csv   machine translation: none yet (translate_kit.py)
    kits/<id>/intake.md            the questions, and the answers so far
    looks/<LOOK>/                  when it names a look that does not exist yet:
                                   a description with every part still to write on
                                   the review site, and BlasterAI's own pictures as
                                   the drawing reference. Its picture scope is empty,
                                   so nothing is drawn until someone chooses words.

Refuses a kit that is already in the repo.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import apply_review  # noqa: E402
import kit_review  # noqa: E402

APP = Path(__file__).resolve().parent.parent
QUESTIONS = APP / "docs" / "design-kit-access-and-commissioning.md"
STYLES = APP / "claudeBlast" / "Resources" / "image_styles.json"
REQUIRED = ("id", "language", "languageName", "boardName")

# The parts of a look's description: what the review site asks for, one card each.
DIMENSIONS = [
    ("place", "Where", "Where everyone lives and what everyday life there looks like, in a sentence."),
    ("people", "People and skin", "Who the people are, and how skin tones vary from person to person."),
    ("hair", "Hair", "Everyday hair for men, women, boys and girls."),
    ("dress", "Clothes", "What people wear on an ordinary day, at home, at school and at work."),
    ("homes", "Homes", "What an ordinary home looks like, outside and in."),
    ("ground", "The ground outdoors", "What is underfoot and around when a picture is outdoors."),
    ("food", "Food", "Everyday meals, and what they are served in and eaten with."),
    ("tone", "How people are shown", "How people should come across, and anything a picture must never show."),
    ("classic_people", "People in Classic's flat style", "Anything that needs saying again for the flat, outlined "
                                                         "Classic pictures: skin and hair as solid colours, for example."),
]
# BlasterAI's own pictures a new look is first drawn against: things, not people,
# so the reference gives the style and the description gives the place.
REFERENCES = ("house", "car", "cup", "tree")


def questions(text=None):
    """[(heading, [(number, question)])] from the commissioning doc's §3."""
    text = QUESTIONS.read_text() if text is None else text
    section = text.split("## 3. Commissioning", 1)[1].split("\n## ", 1)[0]
    out = []
    for line in section.splitlines():
        if m := re.fullmatch(r"\*\*(.+)\*\*", line.strip()):
            out.append((m[1], []))
        elif (m := re.match(r"(\d+)\. (.+)", line)) and out:
            out[-1][1].append((m[1], m[2]))
    return out


def intake_md(intake, today):
    answers = {str(k): v for k, v in (intake.get("answers") or {}).items()}
    native = intake.get("nativeName")
    answers.setdefault("1", f"{intake['language']}: {intake['languageName']}" + (f" ({native})" if native else "") + ".")
    if intake.get("goal"):
        answers.setdefault("13", intake["goal"])
    lines = [f"# {intake['languageName']} ({intake['id']}): intake", "",
             f"Started {today}. The questions are from the app repo's `docs/design-kit-access-and-commissioning.md`.",
             "An answer that changes the kit also goes into `kit.json`.", ""]
    for heading, items in questions():
        lines += [f"## {heading}", ""]
        for number, question in items:
            lines += [f"**{number}. {question}**", "", answers.get(number, "_Not asked yet._"), ""]
    return "\n".join(lines)


def kit_json(intake, version):
    kit = {"id": intake["id"], "kind": "language", "version": version,
           "name": intake.get("name") or intake["languageName"],
           "language": intake["language"], "languageName": intake["languageName"],
           "nativeName": intake.get("nativeName") or intake["languageName"]}
    if intake.get("audience"):
        kit["audience"] = intake["audience"]
    look = intake.get("look") or {}
    if look:
        kit["look"] = look["id"]
    kit.update({
        "reviewed": False, "authorName": intake.get("authorName") or "BlasterAI",
        "labels": [kit_review.WORDS_CSV, kit_review.MACHINE_CSV],
        "moreArt": {"classic": "art-classic"},
        "boards": [{"key": "core_first", "name": intake["boardName"],
                    "description": intake.get("boardDescription") or f"BlasterAI 60 in {intake['languageName']}."}],
        "reviewBoards": [],                              # its own boards, as built
        "pictureScope": {"rule": "none", "add": []},     # BlasterAI's pictures until someone chooses words
        "speech": {"runtimeTTS": "none", "fallback": "silent", "required": "all", "gate": False,
                   **(intake.get("speech") or {})},
        "maxUsd": {**kit_review.MAX_USD, **(intake.get("maxUsd") or {})},   # the most one run may spend
        "goal": intake.get("goal") or ""})
    return kit


def base_styles():
    """BlasterAI's own style text for the two sets a look is drawn in."""
    styles = json.loads(STYLES.read_text())
    return {s: styles[s] for s in ("playful_3d", "classic")}


def look_json(look, today):
    return {"id": look["id"], "name": look["name"], "version": 1,
            "about": f"How BlasterAI's pictures are drawn for {look['name']}. Not described yet.",
            "dimensions": [{"key": k, "title": t, "text": "", "prompt": p,
                            **({"base": "classic"} if k.startswith("classic_") else {})} for k, t, p in DIMENSIONS],
            "bases": {s: {"style": style, "anchors": {"keys": list(REFERENCES), "kept": False,
                                                      "note": "BlasterAI's own pictures of these words, for the style only."}}
                      for s, style in base_styles().items()},
            "history": [{"version": 1, "date": today, "change": "started; every part still to write"}]}


def reference_pictures(look_id, out, convert=None):
    """The look's first drawing reference: BlasterAI's own pictures as PNGs
    under `out`. Returns `copy` steps for the change."""
    import redraw_kit
    from publish_review import BASE_PREFIX
    convert = convert or redraw_kit.to_image
    steps = []
    for image_set, prefix in BASE_PREFIX.items():
        for key in REFERENCES:
            png = Path(out) / f"{look_id}-packs" / image_set / f"{key}.png"
            convert((APP / "claudeBlast" / "TileImageSets" / f"{prefix}_{key}.heic").read_bytes(),
                    png, redraw_kit.PACK_SIZE, "png")
            steps.append({"from": str(png.resolve()), "to": f"looks/{look_id}/packs/{image_set}/{key}.png"})
    return steps


def new_kit(intake, kits, out, now=None, convert=None):
    """The change spec for send_kit_change.py."""
    missing = [f for f in REQUIRED if not str(intake.get(f) or "").strip()]
    if missing:
        raise SystemExit(f"new_kit: the intake needs {', '.join(missing)}")
    kid, look = intake["id"], intake.get("look") or {}
    if not re.fullmatch(r"[A-Za-z0-9-]+", kid):
        raise SystemExit("new_kit: a kit id is letters, digits and '-'")
    if look and not (re.fullmatch(r"[A-Za-z0-9-]+", look.get("id") or "") and look.get("name")):
        raise SystemExit("new_kit: a look needs an id (letters, digits and '-') and a name")
    if (Path(kits) / "kits" / kid).exists():
        raise SystemExit(f"new_kit: {kid} is already in {kits}")
    now = now or datetime.now(timezone.utc)
    today = now.date().isoformat()
    text = lambda to, body: {"to": to, "text": body}
    base = f"kits/{kid}"
    write = [{"to": f"{base}/kit.json", "json": kit_json(intake, f"{now.year}.{now.month}.1")},
             text(f"{base}/{kit_review.WORDS_CSV}", kit_review.WORDS_HEADER),
             text(f"{base}/{kit_review.MACHINE_CSV}", kit_review.MACHINE_HEADER),
             text(f"{base}/intake.md", intake_md(intake, today))]
    copy, about_look = [], ""
    if look and not (Path(kits) / "looks" / look["id"] / "look.json").exists():
        folder = f"looks/{look['id']}"
        write += [{"to": f"{folder}/look.json", "json": look_json(look, today)},
                  {"to": f"{folder}/subjects.json", "json": {}},
                  {"to": f"{folder}/{kit_review.REDRAW_FILE}", "json": {}},
                  text(f"{folder}/spec.md", f"# The {look['name']} look\n\nNot described yet. Its parts are written on "
                                            "the review site's Look tab and land in `look.json`.\n")]
        copy = reference_pictures(look["id"], out, convert)
        about_look = (f" The {look['name']} look is set up with every part of its description still to write, "
                      "and no word in its picture scope, so nothing is drawn.")
    return {"slug": f"{today}-new-kit-{kid}", "kind": "kit", "title": f"Start the {intake['languageName']} kit ({kid})",
            "summary": f"A new kit, {kid}: BlasterAI 60 with no {intake['languageName']} labels yet, and the intake "
                       f"questions in {base}/intake.md.{about_look}",
            "date": now.isoformat(timespec="seconds"), "write": write, **({"copy": copy} if copy else {})}


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("intake", nargs="?", type=Path, help="the intake answers (JSON)")
    ap.add_argument("--kits", type=Path, help="the kit repo checkout")
    ap.add_argument("-o", "--out", type=Path, default=Path("build"), help="where the change spec goes (default build/)")
    ap.add_argument("--self-test", action="store_true")
    args = ap.parse_args(argv)
    if args.self_test:
        return self_test()
    if not (args.intake and args.kits):
        ap.error("the intake file and --kits are required")
    args.out.mkdir(parents=True, exist_ok=True)
    spec = new_kit(json.loads(args.intake.read_text()), args.kits.expanduser(), args.out)
    path = args.out / f"{spec['slug']}.json"
    path.write_text(json.dumps(spec, indent=2, ensure_ascii=False) + "\n")
    print(f"{path}: {len(spec['write']) + len(spec.get('copy', []))} files")
    print(f"  send: python3 tools/send_kit_change.py --kits {args.kits} {path} --push")
    return 0


def self_test():
    import build_kit
    import publish_review
    import redraw_kit
    import send_kit_change
    import translate_kit
    asked = questions()
    assert [n for _, items in asked for n, _ in items] == [str(i) for i in range(1, 18)], "the 17 questions, in order"
    intake = {"id": "ja-JP", "language": "ja-JP", "languageName": "Japanese", "nativeName": "日本語",
              "boardName": "BlasterAI 60 — 日本語", "speech": {"runtimeTTS": "device", "required": "none"},
              "look": {"id": "JP", "name": "Japan"}, "answers": {"2": "Hiragana for now."}}
    with tempfile.TemporaryDirectory() as d:
        kits, out = Path(d) / "kits-repo", Path(d) / "build"
        def fake(data, path, size, fmt):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b"png")
        spec = new_kit(intake, kits, out, now=datetime(2026, 12, 24, tzinfo=timezone.utc), convert=fake)
        assert send_kit_change.validate(spec) == [], send_kit_change.validate(spec)
        for w in spec["write"]:
            p = kits / w["to"]
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(w["text"] if "text" in w else json.dumps(w["json"], ensure_ascii=False))
        for c in spec["copy"]:
            (kits / c["to"]).parent.mkdir(parents=True, exist_ok=True)
            (kits / c["to"]).write_bytes(Path(c["from"]).read_bytes())
        base = kits / "kits" / "ja-JP"
        notes = (base / "intake.md").read_text()
        assert "Hiragana for now." in notes and "ja-JP: Japanese (日本語)." in notes and notes.count("_Not asked yet._") == 15
        # It builds, with no label and no picture yet.
        kit = json.loads((base / "kit.json").read_text())
        assert kit["version"] == "2026.12.1" and kit["speech"]["runtimeTTS"] == "device" and kit["speech"]["gate"] is False
        source = {"name": "BlasterAI 60", "homePageKey": "home", "pages": [
            {"key": "home", "displayName": "Home", "tiles": [{"key": "eat", "isAudible": True, "link": ""}]}]}
        context = {"templates": {"systemRow": []}, "word_classes": {}, "names": {}, "parts": {}, "known": {"eat"}}
        built, _ = build_kit.build(kit, base, source, context)
        assert built["labels"] == {} and not built.get("tiles") and len(built["boards"]) == 1
        # Its round asks for every word's label, and offers each part of the look to write.
        look_path = kit_review.look_dir(kits, kit)
        look = {"path": look_path, "look": json.loads((look_path / "look.json").read_text()), "subjects": {}, "state": {}, "redraw": {}}
        boards = publish_review.kit_boards(kits, kit, built)
        built["kit"]["pictureScope"] = kit["pictureScope"]
        rnd = publish_review.round_data(built, {}, {}, boards=boards, look=look, convert=False, people={"eat"})
        eat = next(w for w in rnd["words"] if w["key"] == "eat")
        assert eat["status"] == {"label": "open"} and not eat["inScope"]
        items = rnd["lookReview"]["items"]
        assert len(items) == len(DIMENSIONS) and all(i["empty"] and i["prompt"] for i in items)
        assert translate_kit.wanted(rnd, kit, base)[0][0]["key"] == "eat", "machine translation has the board to work from"
        # A word chosen to draw waits for the description.
        (base / "review-state.json").write_text(json.dumps({"kit:scope": {"draw:eat": {"status": "approved"}}}))
        order, waiting = redraw_kit.work_order(kits, "ja-JP", built)
        assert order == [] and waiting[0]["key"] == "JP description", (order, waiting)
        spec_file = look_path / "look.json"
        written = json.loads(spec_file.read_text())
        written["dimensions"][0]["text"] = "Everyone lives in Japan."
        spec_file.write_text(json.dumps(written))
        order, waiting = redraw_kit.work_order(kits, "ja-JP", built)
        assert {o["imageSet"] for o in order} == {"playful_3d", "classic"} and waiting == []
        assert apply_review.next_version(kit["version"], datetime(2026, 12, 25).date()) == "2026.12.2"
        # A second kit with the same look leaves the look alone; the same kit twice is refused.
        again = new_kit({**intake, "id": "ja-JP-school"}, kits, out, convert=fake)
        assert not any(w["to"].startswith("looks/") for w in again["write"]) and "copy" not in again
        try:
            new_kit(intake, kits, out, convert=fake)
            raise AssertionError("an existing kit is refused")
        except SystemExit:
            pass
        plain = new_kit({k: v for k, v in intake.items() if k != "look"} | {"id": "ja"}, kits, out, convert=fake)
        assert "look" not in plain["write"][0]["json"], "a kit may have no look"
    print("new_kit self-test: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
