#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Mark Lucovsky
"""Synthesise one clip per word on a board with Meta's MMS-TTS.

    tools/audio/.venv/bin/python tools/audio/tts_clips.py \\
        --board tools/localization/ny-demo/BlasterAI60-ny.blasterboard \\
        --voice ny:mms-1 --out tools/localization/ny-demo/audio

Runs in the local venv (torch + transformers; see tools/audio/README.md).
Words and labels come from make_script.words, so the clips are exactly the
reading list a person would record. Each clip is trimmed and normalised with
split_takes' own segmenter and encoder, so synthetic and recorded clips match.

Writes `<out>/<voice dir>/<key>.m4a` plus `<out>/<voice dir>/manifest.json`,
which records the voice key, model, licence and every word's label, and is
what attach_clips.py reads. Synthesis is cached by (model, label), so a
re-run only pays for words whose label changed.

**Licence.** facebook/mms-tts-nya is CC-BY-NC-4.0. Its clips are not
Apache-2.0: the manifest and every clip on a board carry `license` and
`provenance`, so they can be found and replaced. docs/research/tts-chichewa.md.
"""
from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import sys
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import make_script  # noqa: E402
import split_takes  # noqa: E402

MODELS = {
    # language → (model, licence, credit)
    "ny": ("facebook/mms-tts-nya", "CC-BY-NC-4.0",
           "Meta MMS-TTS (facebook/mms-tts-nya), Pratap et al. 2023, CC-BY-NC-4.0"),
}
PAD = int(split_takes.RATE * split_takes.PAD_MS / 1000)


def voice_dir(voice: str) -> str:
    """A voice key as a folder name: `ny:mms-1` → `ny-mms-1` (no colons on disk)."""
    return voice.replace(":", "-").replace("/", "-")


class Synth:
    def __init__(self, model_id: str, cache: Path):
        import torch
        from transformers import AutoTokenizer, VitsModel
        self.torch = torch
        self.model = VitsModel.from_pretrained(model_id).eval()
        self.tokenizer = AutoTokenizer.from_pretrained(model_id)
        self.rate = self.model.config.sampling_rate
        self.model_id = model_id
        self.cache = cache / model_id.replace("/", "_")
        self.cache.mkdir(parents=True, exist_ok=True)

    def __call__(self, text: str) -> np.ndarray:
        """16 kHz mono float samples for `text`, from the cache when possible."""
        path = self.cache / (hashlib.sha256(text.encode()).hexdigest()[:20] + ".npy")
        if path.exists():
            return np.load(path)
        self.torch.manual_seed(0)          # VITS samples noise: fix it, so a re-run is identical
        inputs = self.tokenizer(text, return_tensors="pt")
        with self.torch.no_grad():
            wave = self.model(**inputs).waveform[0].numpy().astype(np.float32)
        if self.rate != split_takes.RATE:
            n = int(len(wave) * split_takes.RATE / self.rate)
            wave = np.interp(np.linspace(0, len(wave) - 1, n), np.arange(len(wave)), wave).astype(np.float32)
        np.save(path, wave)
        return wave


def trimmed(x: np.ndarray) -> np.ndarray:
    segs = split_takes.segments(x)
    if not segs:
        return x
    return x[max(0, segs[0][0] - PAD): min(len(x), segs[-1][1] + PAD)]


def write_listen(out: Path, manifest: dict) -> None:
    """`listen.html`: every clip with its label, for a native speaker to judge."""
    import html
    rows = "".join(
        f'<tr><td>{html.escape(w["label"])}</td><td class=k>{html.escape(w["key"])}</td>'
        f'<td><audio controls preload=none src="{html.escape(w["key"])}.m4a"></audio></td></tr>'
        for w in manifest["words"])
    (out / "listen.html").write_text(f"""<!doctype html><meta charset=utf-8>
<title>{html.escape(manifest["voice"])}</title>
<style>body{{font:18px -apple-system,sans-serif;margin:32px}}td{{padding:4px 12px}}
.k{{color:#999;font-size:14px}}p{{color:#555;font-size:15px;max-width:44em}}</style>
<h1>{html.escape(manifest["voice"])}: {len(manifest["words"])} words</h1>
<p>{html.escape(manifest["provenance"])}. Please mark any word that is wrong, unclear or
sounds unnatural. Labels are placeholders until reviewed.</p><table>{rows}</table>""")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--board", type=Path, required=True)
    ap.add_argument("--voice", required=True, help="voice key, e.g. ny:mms-1")
    ap.add_argument("--out", type=Path, required=True)
    ap.add_argument("--pages", help="comma-separated page keys (default: all)")
    ap.add_argument("--cache", type=Path, default=HERE / ".cache")
    a = ap.parse_args()

    board = json.loads(a.board.read_text())
    # Clips are filed under the language part only: a `ny-MW` board plays
    # `ny` clips (`BoardLanguage.clipLanguage`); the region is the picture look.
    language = (board.get("language") or "").replace("_", "-").split("-")[0].lower()
    if language not in MODELS:
        sys.exit(f"no model for language {language!r}; have {sorted(MODELS)}")
    model_id, license_id, credit = MODELS[language]
    words = make_script.words(board, a.pages.split(",") if a.pages else None)
    # A word with no label on the board would be its English name read by a
    # Chichewa voice. Leave it to TTS-or-silence instead.
    unlabelled = [w["key"] for w in words if not w["labelled"]]
    words = [w for w in words if w["labelled"]]
    synth = Synth(model_id, a.cache)
    out = a.out / voice_dir(a.voice)
    out.mkdir(parents=True, exist_ok=True)

    today = dt.date.today().isoformat()
    entries = []
    for i, w in enumerate(words, 1):
        clip = trimmed(synth(w["label"]))
        split_takes.encode(clip, out / f"{w['key']}.m4a")
        entries.append({"key": w["key"], "label": w["label"], "page": w["page"],
                        "ms": round(len(clip) / split_takes.RATE * 1000)})
        print(f"\r{i}/{len(words)} {w['label'][:30]:<30}", end="", flush=True)
    print()
    manifest = {
        "voice": a.voice, "language": language, "model": model_id,
        "license": license_id,
        "provenance": f"{credit}; generated {today}",
        "board": board.get("id") or a.board.name,
        "words": entries,
        "unlabelled": unlabelled,
    }
    (out / "manifest.json").write_text(json.dumps(manifest, indent=2, ensure_ascii=False))
    write_listen(out, manifest)
    print(f"{len(entries)} clips → {out}; {len(unlabelled)} words have no label, left silent")


if __name__ == "__main__":
    main()
