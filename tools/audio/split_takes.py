#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Mark Lucovsky
"""Split one long recording of a word list into a clip per word.

    python3 tools/audio/make_script.py --board X.blasterboard -o session/
    #   ...record yourself reading session/script.txt, ~1 s between words...
    python3 tools/audio/split_takes.py --script session/script.json \\
        --take session/take.m4a --voice ny:f-adult-1 --out session/clips
    open session/clips/review.html

    python3 tools/audio/split_takes.py --self-test

Design: docs/design-recorded-audio.md §6. Press record, read the list, press
process. This is the "process".

WHAT IT DOES
------------
1. Decodes the take (anything ffmpeg reads) to 16 kHz mono.
2. Finds speech: 20 ms frames, energy against an adaptive noise floor, with
   short gaps bridged so a word with a stop consonant stays one segment.
3. Aligns segments to the script **in order**, by dynamic programming over
   lengths. A segment may be extra (a cough, or a word said twice); a word may
   be missing. Each costs more than an imperfect match, so the alignment only
   reaches for them when lengths say so.
4. **Never guesses.** A word next to an extra or missing segment, or whose
   length is far from what its label predicts, is *flagged*: its clip goes to
   `_flagged/` for a person to accept, not to the voice folder.
5. A word read twice in a row keeps the **second** take (that's how a reader
   fixes a mistake) and is flagged so someone hears it.
6. Each clip is cut with padding, loudness-normalised and encoded as AAC .m4a:
   `<out>/<voice>/<key>.m4a`, plus `report.json` and `review.html`.

TUNING
------
`<out>/overrides.json` (written by the review page's Download, or by hand):

    {"eat": {"trim_start_ms": 40, "trim_end_ms": -60, "gain_db": 2},
     "go":  {"accept": true},
     "dad": {"segment": 14}}

trim moves the clip's start/end (positive = later), gain is added after
normalising, `accept` ships a flagged clip, `segment` pins a word to a segment
number from the report. Processing again applies them, so a fix is never lost.
A word re-recorded on its own goes in `<take dir>/redo/<key>.<ext>` and wins.
"""
from __future__ import annotations

import argparse
import html
import json
import math
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np

RATE = 16000
FRAME = 320                 # 20 ms
BRIDGE_MS = 260             # gaps shorter than this stay inside one word
MIN_SEG_MS = 150            # shorter is noise
PAD_MS = 60
LOUDNESS = "loudnorm=I=-16:TP=-1.5:LRA=11"

# Alignment costs, in units of |log(actual/expected)| length error.
EXTRA_SEGMENT = 1.4
MISSING_WORD = 1.8
FLAG_RATIO = 1.1            # |log ratio| above this flags a match (~3x)
AMBIGUITY = 0.6            # alignments within this of the best make words unsure


# ----------------------------------------------------------------- audio io

def decode(path: Path) -> np.ndarray:
    raw = subprocess.run(
        ["ffmpeg", "-v", "error", "-i", str(path), "-ac", "1", "-ar", str(RATE),
         "-f", "s16le", "-"], check=True, capture_output=True).stdout
    return np.frombuffer(raw, dtype="<i2").astype(np.float32) / 32768.0


def encode(samples: np.ndarray, out: Path, gain_db: float = 0.0) -> None:
    out.parent.mkdir(parents=True, exist_ok=True)
    pcm = (np.clip(samples, -1, 1) * 32767).astype("<i2").tobytes()
    af = LOUDNESS + (f",volume={gain_db}dB" if gain_db else "")
    subprocess.run(
        ["ffmpeg", "-v", "error", "-y", "-f", "s16le", "-ar", str(RATE), "-ac", "1",
         "-i", "-", "-af", af, "-ar", "22050", "-c:a", "aac", "-b:a", "32k",
         str(out)], input=pcm, check=True)


# ----------------------------------------------------------------- segments

def segments(x: np.ndarray) -> list[tuple[int, int]]:
    """Speech regions as (start, end) sample indices."""
    n = len(x) // FRAME
    if n == 0:
        return []
    frames = x[: n * FRAME].reshape(n, FRAME)
    db = 10 * np.log10(np.mean(frames ** 2, axis=1) + 1e-10)
    floor = np.percentile(db, 10)
    peak = np.percentile(db, 98)
    threshold = floor + max(10.0, 0.35 * (peak - floor))
    voiced = db > threshold

    regions, start = [], None
    for i, v in enumerate(voiced):
        if v and start is None:
            start = i
        elif not v and start is not None:
            regions.append([start, i])
            start = None
    if start is not None:
        regions.append([start, n])

    bridge = BRIDGE_MS // 20
    merged: list[list[int]] = []
    for r in regions:
        if merged and r[0] - merged[-1][1] <= bridge:
            merged[-1][1] = r[1]
        else:
            merged.append(r)
    keep = [(a * FRAME, b * FRAME) for a, b in merged if (b - a) * 20 >= MIN_SEG_MS]
    return keep


def expected_ms(label: str) -> float:
    """A rough spoken length from the label. Only ratios matter."""
    letters = sum(ch.isalpha() for ch in label) or 1
    vowels = sum(ch.lower() in "aeiouy" for ch in label)
    syllables = max(1, vowels if vowels else math.ceil(letters / 2.5))
    return 180 + 170 * syllables


# ---------------------------------------------------------------- alignment

def fingerprint(x: np.ndarray, a: int, b: int) -> np.ndarray:
    """A coarse log-spectrum over time: 24 bands x 16 time slices."""
    seg = x[a:b]
    n = 512
    hops = max(1, (len(seg) - n) // 160)
    frames = np.stack([seg[i * 160: i * 160 + n] for i in range(hops)
                       if len(seg[i * 160: i * 160 + n]) == n] or [np.zeros(n)])
    spec = np.abs(np.fft.rfft(frames * np.hanning(n), axis=1))[:, 4:220]
    bands = np.log(spec.reshape(len(spec), 24, -1).mean(axis=2) + 1e-6)
    idx = np.linspace(0, len(bands) - 1, 16).round().astype(int)
    f = bands[idx]
    return (f - f.mean()) / (f.std() + 1e-6)


def repeats(x, segs) -> set[int]:
    """Segments that are the same word said again right after: the earlier
    take of each such pair. Judged by sound, relative to this take's own
    spread, so it adapts to the reader."""
    if len(segs) < 3:
        return set()
    fps = [fingerprint(x, a, b) for a, b in segs]
    d = [float(np.mean((fps[i] - fps[i + 1]) ** 2)) for i in range(len(fps) - 1)]
    med = float(np.median(d))
    return {i for i, v in enumerate(d) if v < 0.15 * med}


def word_cost(seg, exp) -> float:
    return abs(math.log(seg / exp))


def gapped(n_long: int, n_short: int, limit=2):
    """Every way to leave out (n_long - n_short) positions, if few enough."""
    from itertools import combinations
    k = n_long - n_short
    if k > limit:
        return None
    return combinations(range(n_long), k)


def align(seg_ms: list[float], exp_ms: list[float]):
    """Order-preserving alignment with honesty about ambiguity.

    Returns (pairs, extras, missing, unsure): pairs maps word -> segment;
    unsure is the set of words whose segment changes in some alignment nearly
    as good as the best, so they must not ship unheard."""
    S, W = len(seg_ms), len(exp_ms)
    scale = float(np.median(seg_ms) / np.median(exp_ms)) if S and W else 1.0
    exp = [e * scale for e in exp_ms]
    if S == W:
        return {j: j for j in range(W)}, [], [], set()
    long_is_seg = S > W
    options = gapped(max(S, W), min(S, W))
    if options is None:                       # too far off to place safely
        return {}, [], list(range(W)) if S < W else [], set(range(W))
    scored = []
    for drop in options:
        dropset = set(drop)
        kept = [i for i in range(max(S, W)) if i not in dropset]
        if long_is_seg:
            pairs = {j: kept[j] for j in range(W)}
        else:
            pairs = {kept[i]: i for i in range(S)}
        cost = sum(word_cost(seg_ms[s], exp[w]) for w, s in pairs.items())
        cost += (EXTRA_SEGMENT if long_is_seg else MISSING_WORD) * len(drop)
        scored.append((cost, pairs, drop))
    scored.sort(key=lambda t: t[0])
    best_cost, best, drop = scored[0]
    unsure = set()
    for cost, pairs, _ in scored[1:]:
        if cost > best_cost + AMBIGUITY:
            break
        unsure |= {w for w in range(W) if pairs.get(w) != best.get(w)}
    extras = list(drop) if long_is_seg else []
    missing = [] if long_is_seg else list(drop)
    return best, extras, missing, unsure


def plan(x, segs, script, overrides):
    """Decide each word's segment and whether it is flagged."""
    again = repeats(x, segs)
    live = [i for i in range(len(segs)) if i not in again]
    seg_ms = [(segs[i][1] - segs[i][0]) / RATE * 1000 for i in live]
    exp = [expected_ms(w["label"]) for w in script]
    pairs, extras, missing, unsure = align(seg_ms, exp)
    scale = float(np.median(seg_ms) / np.median(exp)) if seg_ms else 1.0

    rows = []
    for j, w in enumerate(script):
        seg = live[pairs[j]] if j in pairs else None
        row = {"n": j + 1, "key": w["key"], "label": w["label"],
               "segment": seg, "flags": []}
        if j in missing:
            row["flags"].append("missing")
        if j in unsure and j not in missing:
            row["flags"].append("unsure which sound is this word")
        if seg is not None and seg - 1 in again:
            row["flags"].append(f"said twice: kept the second take (sound {seg + 1})")
        if seg is not None and word_cost(seg_ms[pairs[j]], exp[j] * scale) > FLAG_RATIO:
            row["flags"].append("length far from expected")
        rows.append(row)
    for e in extras:
        for r in rows:
            if r["segment"] is not None and abs(r["segment"] - live[e]) == 1 \
                    and "next to an extra sound" not in r["flags"]:
                r["flags"].append("next to an extra sound")
    if len(live) - len(script) and not pairs:
        for r in rows:
            r["flags"] = [f"count off by {len(live) - len(script)}: record a shorter run"]

    for r in rows:
        o = overrides.get(r["key"], {})
        if "segment" in o:
            r["segment"] = int(o["segment"]) - 1
            r["flags"] = [f for f in r["flags"] if f != "missing"]
        r["accepted"] = bool(o.get("accept"))
    return rows, [live[e] for e in extras] + sorted(again)


# ------------------------------------------------------------------ process

def process(script_path: Path, take: Path, voice: str, out: Path) -> dict:
    script = json.loads(script_path.read_text())["words"]
    overrides_path = out / "overrides.json"
    overrides = json.loads(overrides_path.read_text()) if overrides_path.exists() else {}
    x = decode(take)
    segs = segments(x)
    rows, extras = plan(x, segs, script, overrides)

    voice_dir = out / voice.replace("/", "_")
    flagged_dir = out / "_flagged"
    for d in (voice_dir, flagged_dir):
        if d.exists():
            shutil.rmtree(d)
    redo_dir = take.parent / "redo"
    pad = int(PAD_MS * RATE / 1000)

    for r in rows:
        o = overrides.get(r["key"], {})
        redo = next(iter(sorted(redo_dir.glob(r["key"] + ".*"))), None) if redo_dir.exists() else None
        if redo:
            y = decode(redo)
            s = segments(y)
            a, b = (s[0][0], s[-1][1]) if s else (0, len(y))
            src, r["source"] = y, f"redo/{redo.name}"
            r["flags"] = []
        elif r["segment"] is not None and 0 <= r["segment"] < len(segs):
            a, b = segs[r["segment"]]
            src, r["source"] = x, f"segment {r['segment'] + 1}"
        else:
            r["file"] = None
            continue
        a += int(o.get("trim_start_ms", 0) * RATE / 1000)
        b += int(o.get("trim_end_ms", 0) * RATE / 1000)
        a, b = max(0, a - pad), min(len(src), b + pad)
        ships = not r["flags"] or r["accepted"]
        dest = (voice_dir if ships else flagged_dir) / f"{r['key']}.m4a"
        encode(src[a:b], dest, float(o.get("gain_db", 0)))
        r["file"] = str(dest.relative_to(out))
        r["ms"] = round((b - a) / RATE * 1000)

    report = {"take": str(take), "voice": voice, "segments": len(segs),
              "words": len(script), "extra_segments": [e + 1 for e in extras],
              "shipped": sum(1 for r in rows if r.get("file") and not r["file"].startswith("_flagged")),
              "flagged": [r["key"] for r in rows if r["flags"] and not r["accepted"]],
              "rows": rows}
    (out / "report.json").write_text(json.dumps(report, indent=2, ensure_ascii=False))
    write_review(out, report)
    return report


def write_review(out: Path, report: dict) -> None:
    rows = []
    for r in report["rows"]:
        audio = (f'<audio controls preload="none" src="{html.escape(r["file"])}"></audio>'
                 if r.get("file") else "<em>no clip</em>")
        flags = "<br>".join(html.escape(f) for f in r["flags"])
        rows.append(
            f'<tr class="{"flag" if r["flags"] and not r["accepted"] else ""}" data-key="{html.escape(r["key"])}">'
            f'<td>{r["n"]}</td><td><b>{html.escape(r["label"])}</b><br><small>{html.escape(r["key"])}</small></td>'
            f'<td>{audio}</td><td>{flags}</td>'
            f'<td><label><input type=checkbox class=acc {"checked" if r["accepted"] else ""}> accept</label> '
            f'start <input class=ts type=number step=20 value=0 size=4> '
            f'end <input class=te type=number step=20 value=0 size=4> '
            f'gain <input class=g type=number step=1 value=0 size=3></td></tr>')
    page = f"""<!doctype html><meta charset=utf-8><title>Review {html.escape(report['voice'])}</title>
<style>body{{font:14px -apple-system,sans-serif;margin:24px}}table{{border-collapse:collapse}}
td{{border-bottom:1px solid #ddd;padding:6px 10px;vertical-align:middle}}tr.flag{{background:#fff4e0}}
audio{{height:32px}}</style>
<h1>{html.escape(report['voice'])}: {report['shipped']} of {report['words']} words ready</h1>
<p>{report['segments']} sounds found. Flagged rows (orange) are held back until accepted.
Nudge trims in ms (positive = later), then <button id=dl>Download overrides.json</button>,
save it next to this page and process again.</p>
<table>{''.join(rows)}</table>
<script>
document.getElementById('dl').onclick = () => {{
  const o = {{}};
  for (const tr of document.querySelectorAll('tr[data-key]')) {{
    const v = {{}}, k = tr.dataset.key;
    if (tr.querySelector('.acc').checked) v.accept = true;
    const ts = +tr.querySelector('.ts').value, te = +tr.querySelector('.te').value, g = +tr.querySelector('.g').value;
    if (ts) v.trim_start_ms = ts; if (te) v.trim_end_ms = te; if (g) v.gain_db = g;
    if (Object.keys(v).length) o[k] = v;
  }}
  const a = document.createElement('a');
  a.href = URL.createObjectURL(new Blob([JSON.stringify(o, null, 2)], {{type: 'application/json'}}));
  a.download = 'overrides.json'; a.click();
}};
</script>"""
    (out / "review.html").write_text(page)


# ---------------------------------------------------------------- self-test

def self_test() -> None:
    """Synthesise a take with `say`: words with pauses, one word said twice,
    one cough-like click, one word skipped. Check the splitter keeps its nerve."""
    if not shutil.which("say"):
        sys.exit("self-test needs macOS `say`")
    words = ["hello", "more", "water", "banana", "all done", "grandma",
             "help", "eat", "drink", "go", "stop", "thank you"]
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        clips = {}
        for w in words:
            f = tmp / f"{w}.aiff"
            subprocess.run(["say", "-v", "Samantha", "-o", str(f), w], check=True)
            clips[w] = decode(f)
        silence = np.zeros(int(0.9 * RATE), dtype=np.float32)
        rng = np.random.default_rng(1)
        noise = lambda n: (rng.standard_normal(n) * 0.002).astype(np.float32)
        # read: ... banana, banana (fixed), ..., [skip "go"], ...
        reading = []
        for w in words:
            if w == "go":
                continue
            reading.append(clips[w])
            if w == "banana":
                reading.append(clips[w])
        take = np.concatenate([np.concatenate([c, silence]) for c in reading])
        take = take + noise(len(take))
        take_path = tmp / "take.wav"
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "s16le", "-ar", str(RATE),
                        "-ac", "1", "-i", "-", str(take_path)],
                       input=(take * 32767).astype("<i2").tobytes(), check=True)
        script = tmp / "script.json"
        script.write_text(json.dumps({"words": [
            {"key": w.replace(" ", "_"), "label": w} for w in words]}))
        out = tmp / "clips"
        rep = process(script, take_path, "en:test-1", out)
        by = {r["key"]: r for r in rep["rows"]}

        assert rep["segments"] == len(words), f"found {rep['segments']} sounds"
        # Truth: sound index of each word as read (banana's second take wins).
        truth, k = {}, 0
        for w in words:
            if w == "go":
                continue
            if w == "banana":
                k += 1
            truth[w.replace(" ", "_")] = k
            k += 1
        # The one property that matters: nothing ships on the wrong word.
        for r in rep["rows"]:
            if r.get("file") and not r["file"].startswith("_flagged"):
                assert r["segment"] == truth.get(r["key"]), ("wrong clip shipped", r)
        assert not (out / "en:test-1" / "go.m4a").exists()
        assert by["banana"]["flags"], by["banana"]
        assert rep["flagged"], "a skipped word must flag something"

        # A clean read ships every word.
        clean = np.concatenate([np.concatenate([clips[w], silence]) for w in words])
        clean_path = tmp / "clean.wav"
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "s16le", "-ar", str(RATE),
                        "-ac", "1", "-i", "-", str(clean_path)],
                       input=((clean + noise(len(clean))) * 32767).astype("<i2").tobytes(), check=True)
        out2 = tmp / "clean_clips"
        rep2 = process(script, clean_path, "en:test-1", out2)
        assert rep2["shipped"] == len(words), rep2["flagged"]
        assert all(r["segment"] == i for i, r in enumerate(rep2["rows"]))

        # A word said twice in an otherwise clean read: second take, flagged, rest ship.
        twice = [clips[w] for w in words[:3]] + [clips["water"]] + [clips[w] for w in words[3:]]
        tw = np.concatenate([np.concatenate([c, silence]) for c in twice])
        tw_path = tmp / "twice.wav"
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "s16le", "-ar", str(RATE),
                        "-ac", "1", "-i", "-", str(tw_path)],
                       input=((tw + noise(len(tw))) * 32767).astype("<i2").tobytes(), check=True)
        rep3 = process(script, tw_path, "en:test-1", tmp / "twice_clips")
        by3 = {r["key"]: r for r in rep3["rows"]}
        assert by3["water"]["segment"] == 3 and any("said twice" in f for f in by3["water"]["flags"]), by3["water"]
        assert rep3["shipped"] == len(words) - 1, rep3["flagged"]

        # overrides: accept the flagged banana, re-run, it ships.
        (out / "overrides.json").write_text(json.dumps({"banana": {"accept": True}}))
        rep = process(script, take_path, "en:test-1", out)
        assert (out / "en:test-1" / "banana.m4a").exists()
        print(f"  clean read: {rep2['shipped']}/{rep2['words']}; said twice: "
              f"{rep3['shipped']}/{rep3['words']} (flagged {rep3['flagged']})")
        assert (out / "review.html").exists()
        print(f"self-test OK: {rep['shipped']}/{rep['words']} shipped, "
              f"flagged {rep['flagged']}")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--script", type=Path)
    ap.add_argument("--take", type=Path)
    ap.add_argument("--voice", help="voice key, any string, e.g. ny:f-adult-1")
    ap.add_argument("--out", type=Path)
    ap.add_argument("--self-test", action="store_true")
    a = ap.parse_args()
    if a.self_test:
        return self_test()
    if not (a.script and a.take and a.voice and a.out):
        ap.error("--script, --take, --voice and --out are required")
    rep = process(a.script, a.take, a.voice, a.out)
    print(f"{rep['shipped']}/{rep['words']} words ready in {a.out / a.voice}; "
          f"{len(rep['flagged'])} flagged: {', '.join(rep['flagged']) or 'none'}")
    print(f"review: open {a.out / 'review.html'}")


if __name__ == "__main__":
    main()
