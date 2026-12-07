#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Mark Lucovsky
"""Write the reading list for a recording session from a board.

    python3 tools/audio/make_script.py --board X.blasterboard -o session/ \\
        [--pages home,people] [--voice ny:f-adult-1] [--missing clips/ny:f-adult-1]

Writes `script.json` (for split_takes.py) and `script.html` (to read from:
big numbered words, one page of the board per section, prints cleanly).
Design: docs/design-recorded-audio.md §6.

Each audible word is listed once, in board order (home first, then each page),
by its label on the board, falling back to the word's name. Folders that only
open a page are skipped; a word that is both is kept. `--missing DIR` leaves
out words that already have a clip in DIR, so a second session records only
what is left. Keep sessions short: `--pages` takes one or a few pages.
"""
from __future__ import annotations

import argparse
import html
import json
from pathlib import Path


def words(board: dict, pages: list[str] | None) -> list[dict]:
    names = {t["key"]: t.get("displayName") or t["key"] for t in board.get("tiles") or []}
    order = sorted(board["pages"], key=lambda p: (p["key"] != board.get("homePageKey"),
                                                  p["key"] == "<row>"))
    seen, out = set(), []
    for page in order:
        if pages and page["key"] not in pages:
            continue
        for t in page.get("tiles") or []:
            key = t.get("key")
            if not key or key in seen or not t.get("isAudible", True) or t.get("isSpacer"):
                continue
            seen.add(key)
            label = t.get("label") or names.get(key) or key.split("-", 1)[-1].replace("_", " ")
            out.append({"key": key, "label": label, "page": page["key"],
                        # Labelled on this board, rather than falling back to
                        # the word's (English) name. tts_clips voices only these.
                        "labelled": bool(t.get("label"))})
    return out


def write(script: list[dict], out: Path, title: str, voice: str) -> None:
    out.mkdir(parents=True, exist_ok=True)
    (out / "script.json").write_text(json.dumps(
        {"title": title, "voice": voice, "words": script}, indent=2, ensure_ascii=False))
    sections, page = [], None
    for i, w in enumerate(script, 1):
        if w["page"] != page:
            page = w["page"]
            sections.append(f"<h2>{html.escape(page)}</h2>")
        sections.append(f'<div class=w><span class=n>{i}</span>{html.escape(w["label"])}</div>')
    (out / "script.html").write_text(f"""<!doctype html><meta charset=utf-8>
<title>{html.escape(title)}</title>
<style>body{{font:22px -apple-system,sans-serif;margin:32px;columns:2}}
h1{{column-span:all;font-size:26px}}h2{{font-size:16px;color:#888;margin:18px 0 6px}}
.w{{padding:6px 0;break-inside:avoid}}.n{{display:inline-block;width:2.4em;color:#aaa;font-size:16px}}
p{{column-span:all;font-size:15px;color:#555}}</style>
<h1>{html.escape(title)}{f" — {html.escape(voice)}" if voice else ""}</h1>
<p>Press record. Read each word once, with a breath (about a second) between words.
If you stumble, just say the word again and carry on. Press stop at the end.</p>
{''.join(sections)}""")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--board", type=Path, required=True)
    ap.add_argument("-o", "--out", type=Path, required=True)
    ap.add_argument("--pages", help="comma-separated page keys (default: all)")
    ap.add_argument("--voice", default="")
    ap.add_argument("--missing", type=Path, help="skip words with a clip already here")
    a = ap.parse_args()
    board = json.loads(a.board.read_text())
    script = words(board, a.pages.split(",") if a.pages else None)
    if a.missing and a.missing.exists():
        have = {p.stem for p in a.missing.glob("*.m4a")}
        script = [w for w in script if w["key"] not in have]
    write(script, a.out, board.get("name", a.board.stem), a.voice)
    print(f"{len(script)} words → {a.out / 'script.html'}")


if __name__ == "__main__":
    main()
