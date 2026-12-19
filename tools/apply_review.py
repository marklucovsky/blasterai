#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Mark Lucovsky
"""Load a review round into the kit's source: run on the round's PR branch.

    cd ~/src/blasterai-kits && git switch review/ny-MW-2026.12.1
    python3 tools/apply_review.py --kits ~/src/blasterai-kits --kit ny-MW [--bump]

    python3 tools/apply_review.py --self-test

The review page commits one file per submission to the round's PR,
`reviews/<kit>/<version>/<reviewer>-<time>.json`:

    {"kit": "ny-MW", "version": "2026.12.1", "reviewer": "Amara",
     "submitted": "2026-12-20T09:14:02Z",
     "items": {"dress": {"label":   {"verdict": "fix", "label": "diresi", "says": "", "note": "",
                                     "hash": "<what they saw>"},
                         "picture": {"verdict": "reject", "note": "reads Nigerian", "hash": "…"},
                         "sound":   {"verdict": "approve", "hash": "…"}}}}

A reviewer's later submission replaces their earlier one, part by part.
Across reviewers a part is **rejected** if anyone rejected it, else **fixed**
if anyone corrected it (two different corrections are a conflict, reported
and not applied), else **approved**. Then:

- a label fix is written into the labels.csv row that holds the word (only
  that line changes; comments and order stay);
- `kits/<kit>/review-state.json` records each part's standing, bound to the
  hash the reviewer saw, with their notes;
- `--bump` moves kit.json to the next version (`2026.12.1` → `2026.12.2`,
  or `<year>.<month>.1` in a new month) for the next round.

Rejected pictures are the regeneration list: regenerating spends Mark's key,
so it is never run from here. Mark reviews the diff on the PR and merges it.

**Look items** (`look:<dimension>`, `subject:<tile>`, one part `text`) go to
the kit's look, `looks/<id>/`: a fix rewrites that dimension's text in
`look.json` (bumping its version and noting the change in its history) or
that tile's line in `subjects.json`, and their standing goes to
`looks/<id>/review-state.json`. A fixed description puts the pictures drawn
under it on `looks/<id>/redraw.json` (a subject fix: that tile; a
dimension: every picture of the kit), bound to each picture's current hash,
which is why a round with look fixes needs `--built`.
"""
from __future__ import annotations

import argparse
import csv
import io
import json
import sys
import tempfile
from datetime import date
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import apply_labels  # noqa: E402
import kit_review  # noqa: E402


def normalized(part, verdict):
    """The page's two answers, approve and flag, as the loader's three. A flag
    that carries a changed text or label is a fix; any other flag (and a "fix"
    that leaves the text as the reviewer saw it) is a reject with its note:
    the request is in the note, and the work is still to do."""
    v = dict(verdict)
    if v["verdict"] in ("flag", "fix"):
        if part == "text":
            changed = (v.get("text") or "").strip() and \
                kit_review.digest((v.get("text") or "").strip()) != v.get("hash")
        elif part == "label":
            changed = (v.get("label") or "").strip() and \
                kit_review.digest((v.get("label") or "").strip(), (v.get("says") or "").strip()) != v.get("hash")
        else:
            changed = False
        v["verdict"] = "fix" if changed else "reject"
    if v["verdict"] == "reject":
        for k in ("text", "label", "says"):
            v.pop(k, None)
    return v


def merged(submissions):
    """`(outcomes, conflicts)`: key → part → {status, value, notes, label, says}."""
    latest = {}
    for sub in sorted(submissions, key=lambda s: s.get("submitted", "")):
        who = sub.get("reviewer", "?")
        for key, parts in (sub.get("items") or {}).items():
            for part, verdict in parts.items():
                if key == "kit:scope":
                    ok = kit_review.scope_part(part) is not None
                elif kit_review.is_look_key(key) or kit_review.is_kit_key(key):
                    ok = part in kit_review.LOOK_PARTS
                else:
                    ok = kit_review.is_word_part(part)
                if ok and verdict.get("verdict") in ("approve", "fix", "reject", "flag"):
                    latest[(key, part, who)] = normalized(part, verdict)
    by_part = {}
    for (key, part, who), verdict in latest.items():
        by_part.setdefault((key, part), []).append((who, verdict))
    outcomes, conflicts = {}, []
    for (key, part), votes in sorted(by_part.items()):
        notes = [f"{who}: {v['note'].strip()}" for who, v in votes if (v.get("note") or "").strip()]
        rejects = [v for _, v in votes if v["verdict"] == "reject"]
        fixes = [v for _, v in votes if v["verdict"] == "fix"]
        value = votes[-1][1].get("hash")
        if rejects:
            outcome = {"status": "rejected", "value": rejects[-1].get("hash", value)}
        elif fixes and part == "text":
            wanted = {(f.get("text") or "").strip() for f in fixes}
            if len(wanted) > 1:
                conflicts.append(f"{key} text: " + " / ".join(repr(t) for t in sorted(wanted)))
                continue
            outcome = {"status": "fixed", "value": fixes[-1].get("hash", value), "text": wanted.pop()}
        elif fixes:
            wanted = {((f.get("label") or "").strip(), (f.get("says") or "").strip()) for f in fixes}
            if len(wanted) > 1:
                conflicts.append(f"{key} {part}: " + " / ".join(f"{l!r} says {s!r}" for l, s in sorted(wanted)))
                continue
            label, says = wanted.pop()
            outcome = {"status": "fixed", "value": fixes[-1].get("hash", value), "label": label, "says": says}
        else:
            outcome = {"status": "approved", "value": value}
        if notes:
            outcome["notes"] = notes
        outcomes.setdefault(key, {})[part] = outcome
    return outcomes, conflicts


def write_fix(sources, language, key, label, says):
    """Put a corrected label into the row that holds `key`. Returns the file."""
    for path in sources:
        if kit_review.is_machine(path):     # a person's fix never lands in the machine table
            continue
        lines = path.read_text().splitlines()
        for i, header, row in kit_review.csv_rows(path):
            if row.get("key", "").startswith("page:"):
                continue
            target = apply_labels.target_key(language, row.get("key", "").strip(), (row.get("as") or "").strip(), None)
            if target != key:
                continue
            row["label"] = label
            if "says" in header:
                row["says"] = says
            buf = io.StringIO()
            csv.writer(buf, lineterminator="").writerow([row.get(h, "") for h in header])
            lines[i] = buf.getvalue()
            path.write_text("\n".join(lines) + "\n")
            return path
    return None


def apply_scope(kit, outcomes):
    """Approved `kit:scope` answers → kit.json `pictureScope`: `add:<word>`
    joins the scope, `remove:<word>` leaves it. `draw:<word>` asks for the
    word to be drawn now; it stays in the review state for the work order.
    Returns True when the scope changed."""
    spec = kit.setdefault("pictureScope", {})
    add, remove = set(spec.get("add") or []), set(spec.get("remove") or [])
    before = (set(add), set(remove))
    for part, outcome in outcomes.items():
        verb, word = kit_review.scope_part(part) or (None, None)
        if outcome["status"] != "approved" or verb not in ("add", "remove"):
            continue
        if verb == "add":
            add.add(word); remove.discard(word)
        else:
            remove.add(word); add.discard(word)
    spec["add"], spec["remove"] = sorted(add), sorted(remove)
    if not spec["add"]:
        spec.pop("add")
    if not spec["remove"]:
        spec.pop("remove")
    return (add, remove) != before


def next_version(version, today=None):
    today = today or date.today()
    parts = str(version).split(".")
    if len(parts) == 3 and parts[0] == str(today.year) and parts[1] == str(today.month):
        return f"{parts[0]}.{parts[1]}.{int(parts[2]) + 1}"
    return f"{today.year}.{today.month}.1"


def apply_look(kits, kit, outcomes, version, built, conflicts, today=None):
    """Look outcomes into `looks/<id>/`. Returns a report."""
    report = {"look_fixed": [], "redraw": 0}
    path = kit_review.look_dir(kits, kit)
    if not outcomes:
        return report
    if path is None:
        conflicts.append(f"look items sent, but {kit['id']} has no look folder")
        return report
    look_file, subjects_file = path / "look.json", path / "subjects.json"
    look = json.loads(look_file.read_text())
    subjects = json.loads(subjects_file.read_text()) if subjects_file.exists() else {}
    state = kit_review.load_state(path)
    redraw = kit_review.load_redraw(path)
    pictures = ({i["key"]: {p.split(":", 1)[1]: h for p, h in i["hash"].items() if p.startswith("picture:") and h}
                 for i in kit_review.items(built)} if built else None)
    look_changed = subjects_changed = False
    for key, parts in sorted(outcomes.items()):
        outcome = parts.get("text")
        if not outcome:
            continue
        if outcome["status"] == "fixed":
            if not outcome["text"]:
                conflicts.append(f"{key}: a fix with no text")
                continue
            if pictures is None:
                conflicts.append(f"{key}: a look fix needs --built (to mark pictures for redraw)")
                continue
            kind, name = key.split(":", 1)
            if kind == "look":
                dim = next((d for d in look.get("dimensions", []) if d["key"] == name), None)
                if dim is None:
                    conflicts.append(f"{key}: no such dimension")
                    continue
                dim["text"] = outcome["text"]
                look_changed = True
                base = dim.get("base", "")   # a base's own line redraws only that base
                affected = {k: {s: h for s, h in sets.items() if not base or s == base}
                            for k, sets in pictures.items()}
            else:
                subjects[name] = outcome["text"]
                subjects_changed = True
                affected = {name: pictures.get(name, {})}
            for k, sets in affected.items():
                if sets:
                    redraw[k] = {**(redraw[k] if isinstance(redraw.get(k), dict) else {}), **sets}
            report["look_fixed"].append(key)
            report["redraw"] = len(redraw)
        entry = {k: v for k, v in outcome.items() if k in ("status", "value", "notes")}
        entry["round"] = version
        state.setdefault(key, {})["text"] = entry
    if look_changed:
        look["version"] = int(look.get("version") or 0) + 1
        look.setdefault("history", []).append({
            "version": look["version"], "date": str(today or date.today()),
            "change": f"review round {version}: " + ", ".join(k for k in report["look_fixed"] if k.startswith("look:"))})
        look_file.write_text(json.dumps(look, indent=2, ensure_ascii=False) + "\n")
    if subjects_changed:
        subjects_file.write_text(json.dumps(dict(sorted(subjects.items())), indent=2, ensure_ascii=False) + "\n")
    kit_review.save_state(path, state)
    if redraw:
        (path / kit_review.REDRAW_FILE).write_text(json.dumps(redraw, indent=1, sort_keys=True) + "\n")
    return report


def apply(kits, kit_id, version=None, bump=False, built=None):
    base = kits / "kits" / kit_id
    kit_path = base / "kit.json"
    kit = json.loads(kit_path.read_text())
    version = version or str(kit["version"])
    folder = kits / "reviews" / kit_id / version
    files = sorted(folder.glob("*.json")) if folder.exists() else []
    submissions = [json.loads(f.read_text()) for f in files]
    outcomes, conflicts = merged(submissions)
    look_outcomes = {k: v for k, v in outcomes.items() if kit_review.is_look_key(k)}
    outcomes = {k: v for k, v in outcomes.items() if not kit_review.is_look_key(k)}
    look_report = apply_look(kits, kit, look_outcomes, version, built, conflicts)
    state = kit_review.load_state(base)
    sources = kit_review.label_sources(kit, base)
    report = {"approved": 0, "rejected": 0, "fixed": 0, "unplaced": [], "added": []}
    if built:   # the first format's one "picture" means every look's picture
        sets = {i["key"]: [p for p in kit_review.parts(i) if p.startswith("picture:")] for i in kit_review.items(built)}
        for key, parts in outcomes.items():
            if "picture" in parts:
                legacy = parts.pop("picture")
                for p in sets.get(key, []):
                    parts.setdefault(p, dict(legacy))
    kit_changed = apply_scope(kit, outcomes["kit:scope"]) if "kit:scope" in outcomes else False
    machine = kit_review.machine_rows(kit, base)
    report["promoted"] = []
    for key, parts in outcomes.items():
        for part, outcome in parts.items():
            if kit_review.is_kit_key(key) and outcome["status"] == "fixed":   # kit:goal → kit.json
                kit["goal"] = outcome["text"]
                kit_changed = True
            if outcome["status"] == "fixed" and part == "label":
                if not outcome["label"]:
                    conflicts.append(f"{key} label: a fix with no label")
                    continue
                if write_fix(sources, kit.get("language", ""), key, outcome["label"], outcome["says"]) is None:
                    kit_review.words_row(kit, base, key, label=outcome["label"], says=outcome["says"])
                    kit_changed = True          # kit.json may list words.csv now
                    sources = kit_review.label_sources(kit, base)
                    report["added"].append(key)
                kit_review.drop_machine_row(base, key)
            elif outcome["status"] == "approved" and part == "label" and key in machine:
                # A person approved the machine's word: it is theirs now. Same
                # text, so the same hash, and the approval holds.
                m = machine[key]
                kit_review.words_row(kit, base, key, label=m["label"], says=m["says"])
                kit_review.drop_machine_row(base, key)
                kit_changed = True
                sources = kit_review.label_sources(kit, base)
                report["promoted"].append(key)
            entry = {k: v for k, v in outcome.items() if k in ("status", "value", "notes")}
            entry["round"] = version
            state.setdefault(key, {})[part] = entry
            report[outcome["status"]] += 1
    kit_review.save_state(base, state)
    if bump:
        kit["version"] = next_version(version)
    if bump or kit_changed:
        kit_path.write_text(json.dumps(kit, indent=2, ensure_ascii=False) + "\n")
    rejected = sorted({k for k, parts in state.items() for p, v in parts.items()
                       if p.startswith("picture") and v.get("status") == "rejected"})
    return {"files": len(files), "reviewers": sorted({s.get("reviewer", "?") for s in submissions}),
            "conflicts": conflicts, "rejected_pictures": rejected, "version": kit["version"], **report,
            **look_report}


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--kits", help="the kit repo checkout")
    ap.add_argument("--kit", help="the kit id (ny-MW)")
    ap.add_argument("--version", help="the round (default: kit.json's version)")
    ap.add_argument("--bump", action="store_true", help="move kit.json to the next version")
    ap.add_argument("--built", help="the round's .blasterkit (needed when the look was fixed)")
    ap.add_argument("--self-test", action="store_true")
    args = ap.parse_args(argv)
    if args.self_test:
        return self_test()
    if not (args.kits and args.kit):
        ap.error("--kits and --kit are required")
    built = json.loads(Path(args.built).read_text()) if args.built else None
    r = apply(Path(args.kits).expanduser(), args.kit, args.version, args.bump, built)
    print(f"{r['files']} submissions from {', '.join(r['reviewers']) or 'nobody'}: "
          f"{r['approved']} approved, {r['fixed']} fixed, {r['rejected']} rejected")
    for c in r["conflicts"]:
        print(f"  conflict, not applied: {c}")
    if r["unplaced"]:
        print(f"  no labels.csv row for: {' '.join(r['unplaced'])}")
    if r["added"]:
        print(f"  new words in words.csv: {' '.join(r['added'])}")
    if r["rejected_pictures"]:
        print(f"  pictures to redraw ({len(r['rejected_pictures'])}): {' '.join(r['rejected_pictures'])}")
    if r["look_fixed"]:
        print(f"  look fixed: {' '.join(r['look_fixed'])}; {r['redraw']} pictures marked for redraw")
    print(f"  kit.json version: {r['version']}")
    return 0


def self_test():
    kits = Path(tempfile.mkdtemp())
    base = kits / "kits" / "ny-MW"
    base.mkdir(parents=True)
    (base / "kit.json").write_text(json.dumps({"id": "ny-MW", "version": "2026.12.1", "language": "ny-MW",
                                                "labels": ["labels.csv"]}))
    (base / "labels.csv").write_text("# placeholder\nkey,label,says,english,art,as\n"
                                     "page:food,Chakudya,,Food,,\n"
                                     "dress,diresi,,dress,art/dress.heic,\n"
                                     "pizza,nsima,,pizza,art/nsima.heic,ny:nsima\n"
                                     "eat,kudya,,eat,,\n")
    rv = kits / "reviews" / "ny-MW" / "2026.12.1"
    rv.mkdir(parents=True)

    def sub(name, who, when, items):
        (rv / name).write_text(json.dumps({"kit": "ny-MW", "version": "2026.12.1", "reviewer": who,
                                           "submitted": when, "items": items}))
    sub("amara-1.json", "Amara", "2026-12-20T09:00:00Z",
        {"dress": {"label": {"verdict": "reject", "note": "wrong", "hash": "h1"}}})
    sub("amara-2.json", "Amara", "2026-12-20T10:00:00Z",
        {"dress": {"label": {"verdict": "fix", "label": "dilesi", "says": "di-le-si", "hash": "h1"},
                   "picture": {"verdict": "reject", "note": "reads Nigerian", "hash": "p1"}},
         "ny-nsima": {"label": {"verdict": "fix", "label": "nsima yoyera", "hash": "h2"}},
         "eat": {"label": {"verdict": "fix", "label": "kudya", "hash": "h3"}}})
    sub("chifundo-1.json", "Chifundo", "2026-12-20T11:00:00Z",
        {"dress": {"picture": {"verdict": "approve", "hash": "p1"}},
         "eat": {"label": {"verdict": "fix", "label": "idya", "hash": "h3"}, "sound": {"verdict": "approve", "hash": "s3"}}})
    r = apply(kits, "ny-MW", bump=True)

    csv_text = (base / "labels.csv").read_text()
    assert csv_text.startswith("# placeholder\n"), "comments stay"
    assert "dress,dilesi,di-le-si,dress,art/dress.heic," in csv_text, "a reviewer's later fix replaces their reject"
    assert "pizza,nsima yoyera,,pizza,art/nsima.heic,ny:nsima" in csv_text, "a swapped word's row is found by its target"
    assert "eat,kudya,,eat,,\n" in csv_text, "two different fixes conflict and change nothing"
    assert any(c.startswith("eat label") for c in r["conflicts"])
    state = json.loads((base / "review-state.json").read_text())
    assert state["dress"]["picture"]["status"] == "rejected", "one reject outweighs an approval"
    assert state["dress"]["picture"]["notes"] == ["Amara: reads Nigerian"]
    assert state["dress"]["label"] == {"status": "fixed", "value": "h1", "round": "2026.12.1"}
    assert state["eat"]["sound"]["status"] == "approved" and "label" not in state["eat"]
    assert r["rejected_pictures"] == ["dress"]
    assert json.loads((base / "kit.json").read_text())["version"] == next_version("2026.12.1")
    assert next_version("2026.12.1", date(2026, 12, 20)) == "2026.12.2"
    assert next_version("2026.12.4", date(2027, 1, 3)) == "2027.1.1"
    # The look: a dimension fix and a subject fix, with a built kit to bind redraws.
    look = kits / "looks" / "MW"
    look.mkdir(parents=True)
    (look / "look.json").write_text(json.dumps({"id": "MW", "version": 2, "dimensions": [
        {"key": "dress", "text": "Women wear a chitenje."}, {"key": "food", "text": "Food is nsima."}]}))
    (look / "subjects.json").write_text(json.dumps({"house": "a brick house", "corn": "white maize"}))
    kit = json.loads((base / "kit.json").read_text())
    kit["look"] = "MW"
    (base / "kit.json").write_text(json.dumps(kit))
    v = kit["version"]
    rv2 = kits / "reviews" / "ny-MW" / v
    rv2.mkdir(parents=True)
    (rv2 / "a.json").write_text(json.dumps({"reviewer": "Amara", "submitted": "2026-12-21T09:00:00Z", "items": {
        "look:dress": {"text": {"verdict": "fix", "text": "Women wear a chitenje over a blouse.", "hash": "d"}},
        "look:food": {"text": {"verdict": "approve", "hash": "f"}},
        "subject:house": {"text": {"verdict": "fix", "text": "a brick house with an iron-sheet roof", "hash": "s"}},
        "subject:corn": {"text": {"verdict": "fix", "text": "white maize", "hash": "cc090d770a5d6708",
                                   "note": "the white is too strong"}},
        "look:dress-bad": {"label": {"verdict": "approve"}}}}))
    pic = "cGlj"
    built = {"kit": {"id": "ny-MW", "version": v, "look": "MW"}, "labels": {},
             "tiles": [{"key": "house", "art": [{"imageSet": "playful_3d", "imageData": pic, "look": "MW"}]},
                       {"key": "mom", "art": [{"imageSet": "playful_3d", "imageData": pic, "look": "MW"}]}]}
    r = apply(kits, "ny-MW", built=None)
    assert any("needs --built" in c for c in r["conflicts"]), "a look fix without --built is refused"
    r = apply(kits, "ny-MW", built=built)
    spec = json.loads((look / "look.json").read_text())
    assert spec["dimensions"][0]["text"] == "Women wear a chitenje over a blouse." and spec["version"] == 3
    assert spec["history"][-1]["change"].endswith("look:dress")
    assert json.loads((look / "subjects.json").read_text())["house"].endswith("iron-sheet roof")
    lstate = json.loads((look / "review-state.json").read_text())
    assert lstate["look:food"]["text"]["status"] == "approved" and lstate["look:dress"]["text"]["status"] == "fixed"
    assert "look:dress-bad" not in lstate, "a look key with a word part is ignored"
    assert lstate["subject:corn"]["text"]["status"] == "rejected", "a fix that changes nothing is a Wrong"
    assert lstate["subject:corn"]["text"]["notes"] == ["Amara: the white is too strong"]
    # The kit's goal: written from empty on the review page, it lands in kit.json as fixed.
    goal_dir = rv2
    (goal_dir / "zz-goal.json").write_text(json.dumps({"reviewer": "Mark", "submitted": "2026-12-20T00:00:00Z",
        "items": {"kit:goal": {"text": {"verdict": "flag", "hash": kit_review.digest(""), "text": "Talkers for Malawi."}}}}))
    apply(kits, "ny-MW", built=built)
    assert json.loads((base / "kit.json").read_text())["goal"] == "Talkers for Malawi."
    assert kit_review.load_state(base)["kit:goal"]["text"]["status"] == "fixed"
    assert json.loads((look / "subjects.json").read_text())["corn"] == "white maize"
    redraw = json.loads((look / "redraw.json").read_text())
    house = {i["key"]: i for i in kit_review.items(built)}["house"]
    assert set(redraw) == {"house", "mom"} and redraw["house"] == {"playful_3d": house["hash"]["picture:playful_3d"]}
    assert kit_review.status({}, house, "picture:playful_3d", redraw) == "redraw"
    moved = dict(house, hash=dict(house["hash"], **{"picture:playful_3d": "new art"}))
    assert kit_review.status({}, moved, "picture:playful_3d", redraw) == "open", "a redrawn picture is open again"
    # The page's answers: approve and flag, per look; a flag on one look only.
    rv3 = kits / "reviews" / "ny-MW" / "2026.12.9"
    rv3.mkdir(parents=True)
    (base / "kit.json").write_text(json.dumps(dict(kit, version="2026.12.9")))
    two = {"kit": {"id": "ny-MW", "version": "2026.12.9", "look": "MW"}, "labels": {},
           "tiles": [{"key": "corn", "art": [{"imageSet": "playful_3d", "imageData": "cDNk", "look": "MW"},
                                             {"imageSet": "classic", "imageData": "Y2xz", "look": "MW"}]},
                     {"key": "eat", "art": [{"imageSet": "playful_3d", "imageData": "ZWF0", "look": "MW"},
                                            {"imageSet": "classic", "imageData": "ZWF1", "look": "MW"}]}]}
    corn = {i["key"]: i for i in kit_review.items(two)}["corn"]
    assert kit_review.parts(corn)[:2] == ["picture:playful_3d", "picture:classic"] and "needs-look" not in kit_review.parts(corn)
    (rv3 / "m.json").write_text(json.dumps({"reviewer": "Mark", "submitted": "2026-12-22T09:00:00Z", "items": {
        "corn": {"picture:classic": {"verdict": "flag", "note": "white too strong", "hash": corn["hash"]["picture:classic"]},
                 "picture:playful_3d": {"verdict": "approve", "hash": corn["hash"]["picture:playful_3d"]}},
        "eat": {"picture": {"verdict": "reject", "note": "the first format", "hash": "old"}}}}))
    r = apply(kits, "ny-MW", built=two)
    state = json.loads((base / "review-state.json").read_text())
    assert state["corn"]["picture:classic"]["status"] == "rejected" and \
        state["corn"]["picture:playful_3d"]["status"] == "approved", "each look is judged on its own"
    assert set(state["eat"]) >= {"picture:playful_3d", "picture:classic"}, "the first format's picture means every look"
    assert "corn" in r["rejected_pictures"]
    assert normalized("label", {"verdict": "flag", "label": "x", "says": "", "hash": kit_review.digest("x", "")})["verdict"] \
        == "reject", "a label flag that changes nothing is a reject"
    assert normalized("label", {"verdict": "flag", "label": "y", "says": "", "hash": kit_review.digest("x", "")})["verdict"] \
        == "fix"
    # A word no table holds gets its Chichewa in the kit's own words.csv; the
    # picture scope's add and remove land in kit.json; a draw is kept for the work order.
    rv4 = kits / "reviews" / "ny-MW" / "2026.12.10"
    rv4.mkdir(parents=True)
    (base / "kit.json").write_text(json.dumps(dict(json.loads((base / "kit.json").read_text()), version="2026.12.10",
                                                    pictureScope={"rule": "people", "remove": ["sit"]})))
    (rv4 / "s.json").write_text(json.dumps({"reviewer": "Mark", "submitted": "2026-12-23T09:00:00Z", "items": {
        "pencil": {"label": {"verdict": "flag", "label": "pensulo", "says": "", "hash": kit_review.digest("", "")}},
        "kit:scope": {"add:corn": {"verdict": "approve"}, "add:sit": {"verdict": "approve"},
                      "remove:mom": {"verdict": "approve"}, "draw:aunt": {"verdict": "approve"},
                      "bogus": {"verdict": "approve"}}}}))
    r = apply(kits, "ny-MW", built=two)
    k4 = json.loads((base / "kit.json").read_text())
    assert r["added"] == ["pencil"] and (base / "words.csv").read_text().splitlines()[-1] == "pencil,pensulo,,", r
    assert k4["labels"][-1] == "words.csv", k4["labels"]
    assert k4["pictureScope"] == {"rule": "people", "add": ["corn", "sit"], "remove": ["mom"]}, k4["pictureScope"]
    s4 = kit_review.load_state(base)["kit:scope"]
    assert s4["draw:aunt"]["status"] == "approved" and "bogus" not in s4
    assert kit_review.picture_scope(k4, {"corn", "mom", "dad", "sit", "cup"}, {"mom", "dad", "sit"}) == {"corn", "dad", "sit"}
    # Machine labels: a person's approval moves the word to words.csv (before the
    # machine table in kit.json), and a fix lands there too, never in machine.
    rv5 = kits / "reviews" / "ny-MW" / "2026.12.11"
    rv5.mkdir(parents=True)
    k5 = dict(k4, version="2026.12.11")
    k5["labels"] = [s for s in k5["labels"] if s != "words.csv"] + [kit_review.MACHINE_CSV]
    (base / "words.csv").unlink()
    (base / "kit.json").write_text(json.dumps(k5))
    (base / "machine").mkdir()
    (base / kit_review.MACHINE_CSV).write_text(kit_review.MACHINE_HEADER +
        "cup,kapu,,cup,machine:m:2026-12-19,sure\nspoon,supuni,,spoon,machine:m:2026-12-19,unsure\n")
    assert set(kit_review.machine_rows(k5, base)) == {"cup", "spoon"}
    (rv5 / "s.json").write_text(json.dumps({"reviewer": "Mark", "submitted": "2026-12-24T09:00:00Z", "items": {
        "cup": {"label": {"verdict": "approve", "hash": kit_review.digest("kapu", "")}},
        "spoon": {"label": {"verdict": "flag", "label": "chipande", "says": "", "hash": kit_review.digest("supuni", "")}}}}))
    r = apply(kits, "ny-MW", built=two)
    k6 = json.loads((base / "kit.json").read_text())
    assert r["promoted"] == ["cup"] and r["added"] == ["spoon"], r
    assert k6["labels"][-2:] == ["words.csv", kit_review.MACHINE_CSV], k6["labels"]
    words_csv = (base / "words.csv").read_text()
    assert "cup,kapu,," in words_csv and "spoon,chipande,," in words_csv, words_csv
    assert kit_review.machine_rows(k6, base) == {}, "both left the machine table"
    print("apply_review self-test: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
