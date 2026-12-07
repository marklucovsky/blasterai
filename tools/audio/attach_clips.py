#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Mark Lucovsky
"""Put a folder of word clips onto a board.

    python3 tools/audio/attach_clips.py --board X.blasterboard \\
        --clips tools/localization/ny-demo/audio/ny-mms-1 [--set-voice] -o X.blasterboard

Reads `<clips>/manifest.json` (written by tts_clips.py, or by hand for a
recorded set: voice, language, license, provenance) and every `<key>.m4a`
next to it. Each clip becomes an `audio` entry on the board's `tiles` entry
for that word, with its language, voice key, provenance and licence. A
system word with no `tiles` entry gets one, carrying only its clips, so the
board is still read by an older build. `--set-voice` makes this voice the
board's (`voice`). Re-running replaces this voice's clips and keeps others.

Standard library only. Format: SceneTransferModels.swift, ExportableTileAudio.
"""
from __future__ import annotations

import argparse
import base64
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
MAX_CLIP = 200 * 1024     # TileAudioVariant.maxClipSize


def system_words() -> dict[str, dict]:
    vocab = json.loads((ROOT / "claudeBlast/Resources/vocabulary.json").read_text())
    return {w["key"]: w for w in vocab}


def attach(board: dict, clips: Path, set_voice: bool) -> tuple[int, list[str]]:
    manifest = json.loads((clips / "manifest.json").read_text())
    voice, language = manifest["voice"], manifest.get("language", "")
    tiles = board.setdefault("tiles", [])
    by_key = {t["key"]: t for t in tiles}
    system = system_words()
    added, skipped = 0, []
    for path in sorted(clips.glob("*.m4a")):
        key = path.stem
        data = path.read_bytes()
        if not data or len(data) > MAX_CLIP:
            skipped.append(key)
            continue
        tile = by_key.get(key)
        if tile is None:
            word = system.get(key)
            if word is None:
                skipped.append(key)       # neither on the board's tiles nor a system word
                continue
            tile = {"key": key, "wordClass": word.get("wordClass", ""), "displayName": word.get("value") or key}
            tiles.append(tile)
            by_key[key] = tile
        entry = {"language": language, "voiceKey": voice,
                 "audioData": base64.b64encode(data).decode()}
        if manifest.get("provenance"):
            entry["provenance"] = manifest["provenance"]
        if manifest.get("license"):
            entry["license"] = manifest["license"]
        tile["audio"] = [c for c in tile.get("audio", []) if c.get("voiceKey") != voice] + [entry]
        added += 1
    if set_voice:
        board["voice"] = voice
    return added, skipped


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--board", type=Path, required=True)
    ap.add_argument("--clips", type=Path, required=True)
    ap.add_argument("--set-voice", action="store_true")
    ap.add_argument("-o", "--out", type=Path, required=True)
    a = ap.parse_args()
    board = json.loads(a.board.read_text())
    added, skipped = attach(board, a.clips, a.set_voice)
    a.out.write_text(json.dumps(board, indent=2, ensure_ascii=False, sort_keys=True))
    print(f"{added} clips on {a.out.name}" + (f"; skipped {skipped}" if skipped else ""))


if __name__ == "__main__":
    main()
