#!/usr/bin/env python3
"""Machine-translate a language kit's missing words: a STARTING POINT.

    python3 tools/translate_kit.py ny-MW --kits ~/src/blasterai-kits \\
        --round review/rounds/ny-MW/2026.12.3/round.json [--keys a,b] [--dry-run]

Every word on the kit's boards that no person has labelled (and every page
with no title) is sent to the model in batches, with what it means: English,
word type, word class, the page it is on, and its drawing instruction when it
has one ("orange" the colour and "orange" the fruit). The kit's own reviewed
labels go along as examples, so verb forms and spelling follow the team's.

The answers land in `kits/<id>/machine/labels.csv` (kit_review.MACHINE_CSV),
listed last in kit.json `labels`, so a person's label anywhere wins. The
review site tags these words "machine" (and "unsure" where the model said so);
a word leaves the table when a person approves or fixes it
(tools/apply_review.py). Runs on OPENAI_API_KEY
(in CI, the kit's own key), never above the kit's maxUsd.translate; prints what it cost.
"""
import argparse
import csv
import io
import json
import os
import sys
import tempfile
import time
import urllib.request
from datetime import date
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parent / "eval"))
import apply_labels  # noqa: E402
import kit_review  # noqa: E402
import models  # noqa: E402  (tools/eval/models.py: per-model request rules and prices)

MODEL = "gpt-6.1-sol"     # authoring quality; Luna was weaker at writing (ModelID.sceneAuthoring)
EFFORT = "low"
BATCH = 80
# What the model is told about a language: its name, who speaks it to the child,
# and any rules of its own. A kit's `languageName` and `audience` (kit.json) win,
# so a language that is not here still gets a proper prompt.
SAYS_RULE = "Leave `says` empty unless the label is an abbreviation whose spoken form differs. "
LANGUAGES = {
    "ny": {"name": "Chichewa (Chinyanja) as spoken in Malawi", "audience": "a Malawian parent or teacher"},
    "ja": {"name": "Japanese", "audience": "a Japanese parent or teacher",
           "rules": "Write in hiragana, never kanji; keep a loanword that is normally written in katakana in "
                    "katakana (ジュース). Give verbs in the dictionary form (たべる), and put no spaces inside a label. "
                    "Where English has a small word that Japanese says with a particle, give the particle alone; "
                    "where Japanese has nothing for it (a, the), give the nearest short word and mark it unsure. ",
           "says": "`says` is what the device's voice reads when it differs from the label: a particle on its own is "
                   "written は, へ or を but said わ, え or お, so put that in `says`. Otherwise leave `says` empty. "},
}
CHAT_URL = "https://api.openai.com/v1/chat/completions"


def human_labels(kit, base):
    """key → label, and page key → title, from every table but the machine's."""
    words, pages = {}, {}
    for path in kit_review.label_sources(kit, base):
        if kit_review.is_machine(path) or not path.exists():
            continue
        rows, titles = apply_labels.read_labels(path.read_text())
        for k, w in rows.items():
            target = apply_labels.target_key(kit.get("language", ""), k, w.get("as", ""), None)
            if w["label"]:
                words.setdefault(target, w["label"])
        for k, t in titles.items():
            pages.setdefault(k, t)
    return words, pages


def wanted(round_data, kit, base, keys=None):
    """The words and pages to translate: `[{key, english, type, class, page, picture}]`."""
    words, titles = human_labels(kit, base)
    page_of, page_names = {}, {}
    for board in round_data.get("boards") or []:
        for page in board.get("pages") or []:
            page_names[page["key"]] = page.get("name") or page["key"]
            for cell in page.get("cells") or []:
                if cell.get("key"):
                    page_of.setdefault(cell["key"], page.get("name") or page["key"])
    out = []
    for w in round_data["words"]:
        if (keys and w["key"] not in keys) or (not keys and w["key"] in words):
            continue
        out.append({"key": w["key"], "english": w["english"], "type": w.get("pos") or "",
                    "class": w.get("cls") or "", "page": page_of.get(w["key"], ""),
                    "picture": w.get("subject") or ""})
    for key, name in sorted(page_names.items()):
        k = f"page:{key}"
        if (keys and k not in keys) or (not keys and key in titles):
            continue
        out.append({"key": k, "english": name, "type": "page title", "class": "", "page": "", "picture": ""})
    return out, words


def about(kit):
    """A kit's language as the prompt describes it: {name, audience, rules, says}."""
    tag = kit.get("language", "")
    known = LANGUAGES.get(tag.split("-")[0], {})
    name = known.get("name") or kit.get("languageName") or tag
    return {"name": name, "audience": kit.get("audience") or known.get("audience") or f"a parent or teacher who speaks {name}",
            "rules": known.get("rules", ""), "says": known.get("says", SAYS_RULE)}


def prompt(kit, batch, examples):
    lang = about(kit)
    shown = "\n".join(f"- {e} → {l}" for e, l in examples[:60])
    return [
        {"role": "system", "content":
            f"You translate the word labels of an AAC (picture communication) board for children into {lang['name']}. "
            "Each label sits under a picture and is spoken when a child taps it, so it must be the short, "
            f"everyday word {lang['audience']} would say to a child, in standard spelling. "
            "Translate the MEANING given by the word type, page and picture, not just the English spelling. "
            "Follow the style of the team's existing labels (verb forms, capitalisation). "
            f"{lang['rules']}"
            f"Keep names of people, brands and letters as they are. {lang['says']}"
            "Mark `confidence` \"unsure\" whenever a speaker "
            "should look twice: a loanword, no common word for it, several plausible forms, or a guess."},
        {"role": "user", "content":
            ("The team's labels so far (English → label):\n" + shown + "\n\n" if shown else "") +
            "Translate each of these. Return every key exactly once.\n" + json.dumps(batch, ensure_ascii=False)},
    ]


SCHEMA = {"name": "labels", "strict": True, "schema": {
    "type": "object", "additionalProperties": False, "required": ["labels"],
    "properties": {"labels": {"type": "array", "items": {
        "type": "object", "additionalProperties": False, "required": ["key", "label", "says", "confidence"],
        "properties": {"key": {"type": "string"}, "label": {"type": "string"}, "says": {"type": "string"},
                       "confidence": {"type": "string", "enum": ["sure", "unsure"]}}}}}}}


def openai_call(messages, key):
    body, _ = models.adapt({"model": MODEL, "messages": messages,
                            "response_format": {"type": "json_schema", "json_schema": SCHEMA}}, MODEL, EFFORT)
    for attempt in range(4):
        req = urllib.request.Request(CHAT_URL, data=json.dumps(body).encode(), method="POST",
                                     headers={"Authorization": f"Bearer {key}", "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=300) as r:
                data = json.load(r)
            return json.loads(data["choices"][0]["message"]["content"])["labels"], data.get("usage") or {}
        except Exception as e:      # rate limits and timeouts: back off and retry
            if attempt == 3:
                raise
            print(f"  retry {attempt + 1}: {e}", file=sys.stderr)
            time.sleep(5 * (attempt + 1))


def write_machine(kit, base, rows, stamp):
    """Merge `rows` ({key, label, says, english, confidence}) into the machine
    table by key; list it last in kit.json `labels`. Returns the kit."""
    path = base / kit_review.MACHINE_CSV
    path.parent.mkdir(parents=True, exist_ok=True)
    have = {}
    if path.exists():
        for _, _, r in kit_review.csv_rows(path):
            if (r.get("key") or "").strip():
                have[r["key"].strip()] = r
    for r in rows:
        have[r["key"]] = {"key": r["key"], "label": r["label"].strip(), "says": r.get("says", "").strip(),
                          "english": r.get("english", ""), "source": stamp, "confidence": r["confidence"]}
    buf = io.StringIO()
    w = csv.writer(buf, lineterminator="\n")
    for k in sorted(have):
        r = have[k]
        w.writerow([r.get(h, "") for h in ("key", "label", "says", "english", "source", "confidence")])
    path.write_text(kit_review.MACHINE_HEADER + buf.getvalue())
    listed = kit["labels"] if isinstance(kit.get("labels"), list) else [kit["labels"]]
    if kit_review.MACHINE_CSV not in [s if isinstance(s, str) else s.get("csv") for s in listed]:
        kit["labels"] = listed + [kit_review.MACHINE_CSV]
    return kit


def translate(kits, kit_id, round_data, keys=None, dry_run=False, call=None, today=None):
    base = Path(kits) / "kits" / kit_id
    kit = json.loads((base / "kit.json").read_text())
    todo, words = wanted(round_data, kit, base, keys)
    english = {w["key"]: w["english"] for w in round_data["words"]}
    examples = sorted((english.get(k, k), l) for k, l in words.items())
    batches = [todo[i:i + BATCH] for i in range(0, len(todo), BATCH)]
    report = {"words": len(todo), "batches": len(batches), "cost": 0.0, "unsure": 0, "missing": []}
    # About 60 tokens a word in, 40 out with low reasoning, plus the prompt.
    m = models.get(MODEL)
    report["estimate"] = round((len(batches) * 1500 + len(todo) * 60) * m.input / 1e6 + len(todo) * 40 * m.output / 1e6, 4)
    if dry_run or not todo:
        return report
    limit = kit_review.max_usd(kit, "translate")
    over = f"the ${limit:.2f} limit (maxUsd.translate in kits/{kit_id}/kit.json)"
    if report["estimate"] > limit:
        raise SystemExit(f"translate_kit: about ${report['estimate']:.2f} is over {over}; nothing sent")
    if call is None:
        key = os.environ.get("OPENAI_API_KEY") or sys.exit("translate_kit: set OPENAI_API_KEY")
        call = lambda msgs: openai_call(msgs, key)  # noqa: E731
    out = []
    for n, batch in enumerate(batches, 1):
        if report["cost"] >= limit:   # dearer than estimated: keep what is paid for, ask for no more
            print(f"  stopped at {over}", file=sys.stderr)
            report["missing"] += [item["key"] for rest in batches[n - 1:] for item in rest]
            break
        labels, usage = call(prompt(kit, batch, examples))
        report["cost"] += models.cost(MODEL, usage) if usage else 0.0
        got = {l["key"]: l for l in labels if l.get("label", "").strip()}
        for item in batch:
            l = got.get(item["key"])
            if not l:
                report["missing"].append(item["key"])
                continue
            out.append({**l, "english": item["english"]})
        print(f"  batch {n}/{len(batches)}: {len(got)} labels · ${report['cost']:.2f} so far", file=sys.stderr)
    report["unsure"] = sum(1 for r in out if r["confidence"] == "unsure")
    stamp = f"machine:{MODEL}:{(today or date.today()).isoformat()}"
    kit = write_machine(kit, base, out, stamp)
    (base / "kit.json").write_text(json.dumps(kit, indent=2, ensure_ascii=False) + "\n")
    report["written"] = len(out)
    report["cost"] = round(report["cost"], 2)
    return report


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("kit", nargs="?")
    ap.add_argument("--kits", help="the kit repo")
    ap.add_argument("--round", help="the round's round.json (tools/publish_review.py)")
    ap.add_argument("--keys", help="comma-separated keys (page:<key> for a page); default every missing word")
    ap.add_argument("--dry-run", action="store_true", help="count and estimate, send nothing")
    ap.add_argument("--json", action="store_true", help="print the report as JSON")
    ap.add_argument("--self-test", action="store_true")
    args = ap.parse_args(argv)
    if args.self_test:
        return self_test()
    if not (args.kit and args.kits and args.round):
        ap.error("kit, --kits and --round are required")
    keys = {k.strip() for k in args.keys.split(",") if k.strip()} if args.keys else None
    r = translate(args.kits, args.kit, json.loads(Path(args.round).read_text()), keys, args.dry_run)
    if args.json:
        print(json.dumps(r))
    elif args.dry_run:
        print(f"{r['words']} to translate in {r['batches']} batches · about ${r.get('estimate', 0):.2f} ({MODEL})")
    else:
        print(f"{r.get('written', 0)} machine labels ({r['unsure']} unsure) · ${r['cost']:.2f} ({MODEL})"
              + (f" · no answer for {', '.join(r['missing'])}" if r["missing"] else ""))
    return 0


def self_test():
    kits = Path(tempfile.mkdtemp())
    base = kits / "kits" / "ny-MW"
    base.mkdir(parents=True)
    (base / "kit.json").write_text(json.dumps({"id": "ny-MW", "language": "ny-MW", "labels": ["labels.csv"]}))
    (base / "labels.csv").write_text("key,label,says,english,art,as\npage:food,Chakudya,,Food,,\n"
                                     "eat,kudya,,eat,,\npizza,nsima,,pizza,,ny:nsima\n")
    rnd = {"words": [{"key": "eat", "english": "eat", "pos": "verb", "cls": "actions"},
                     {"key": "orange", "english": "orange", "pos": "adjective", "cls": "colors"},
                     {"key": "cup", "english": "cup", "pos": "noun", "cls": "kit", "subject": "a tin cup"},
                     {"key": "ny-nsima", "english": "nsima"}],
           "boards": [{"pages": [{"key": "food", "name": "Food", "cells": [{"key": "cup"}]},
                                 {"key": "colors", "name": "Colours", "cells": [{"key": "orange"}]}]}]}
    seen = []

    def fake(messages):
        batch = json.loads(messages[1]["content"].rsplit("\n", 1)[1])
        seen.extend(batch)
        assert "eat → kudya" in messages[1]["content"], "the team's labels go along as examples"
        return [{"key": b["key"], "label": {"orange": "lalanje", "cup": "kapu", "page:colors": "Mitundu"}.get(b["key"], ""),
                 "says": "", "confidence": "unsure" if b["key"] == "orange" else "sure"} for b in batch], \
            {"prompt_tokens": 1000, "completion_tokens": 100}
    dry = translate(kits, "ny-MW", rnd, dry_run=True)
    assert dry["words"] == 3 and dry["estimate"] > 0, dry   # orange, cup, page:colors (eat, nsima, food are the team's)
    r = translate(kits, "ny-MW", rnd, call=fake, today=date(2026, 12, 19))
    assert {b["key"] for b in seen} == {"orange", "cup", "page:colors"}, seen
    assert next(b for b in seen if b["key"] == "cup")["page"] == "Food" and \
        next(b for b in seen if b["key"] == "cup")["picture"] == "a tin cup", "the meaning goes along"
    assert r["written"] == 3 and r["unsure"] == 1 and r["cost"] == round(models.cost(MODEL, {"prompt_tokens": 1000, "completion_tokens": 100}), 2)
    kit = json.loads((base / "kit.json").read_text())
    assert kit["labels"] == ["labels.csv", kit_review.MACHINE_CSV], kit["labels"]
    m = kit_review.machine_rows(kit, base)
    assert m["orange"] == {"label": "lalanje", "says": "", "source": "machine:gpt-6.1-sol:2026-12-19", "confidence": "unsure"}
    # A person's label wins in the built kit: the machine table only fills gaps.
    words, pages = apply_labels.read_labels((base / kit_review.MACHINE_CSV).read_text())
    assert pages["colors"] == "Mitundu" and words["cup"]["label"] == "kapu"
    # Run again: the words a person has since labelled are not asked again, and
    # the machine's rows merge by key.
    (base / "labels.csv").write_text((base / "labels.csv").read_text() + "cup,kapu yachitsulo,,cup,,\n")
    (base / "kit.json").write_text(json.dumps({**kit, "maxUsd": {"translate": 0.000001}}))
    seen.clear()
    try:
        translate(kits, "ny-MW", rnd, keys={"orange"}, call=fake)
        raise AssertionError("over the kit's limit")
    except SystemExit as e:
        assert "nothing sent" in str(e) and not seen
    (base / "kit.json").write_text(json.dumps(kit))
    seen.clear()
    translate(kits, "ny-MW", rnd, keys={"orange"}, call=fake, today=date(2026, 12, 20))
    assert [b["key"] for b in seen] == ["orange"]
    assert set(kit_review.machine_rows(kit, base)) == {"orange", "cup", "page:colors"}
    assert wanted(rnd, kit, base)[0] == [] or all(w["key"] != "cup" for w in wanted(rnd, kit, base)[0])
    # Each language gets its own prompt; ny's reads as it always has.
    ny = prompt({"language": "ny-MW"}, [], [])[0]["content"]
    assert "into Chichewa (Chinyanja) as spoken in Malawi. " in ny and "a Malawian parent or teacher would say" in ny
    assert "Leave `says` empty unless the label is an abbreviation whose spoken form differs. Mark `confidence`" in ny
    ja = prompt({"language": "ja-JP", "languageName": "Japanese"}, [], [])[0]["content"]
    assert "hiragana, never kanji" in ja and "said わ, え or お" in ja and "Malawi" not in ja and "abbreviation" not in ja
    other = prompt({"language": "sw-KE", "languageName": "Swahili", "audience": "a Kenyan teacher"}, [], [])[0]["content"]
    assert "into Swahili. " in other and "a Kenyan teacher would say" in other
    print("translate_kit self-test: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
