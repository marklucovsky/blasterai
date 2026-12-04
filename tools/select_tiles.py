#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Mark Lucovsky
"""Choose which tiles a localized set redraws, in a page, over as many passes as you like.

    python3 tools/select_tiles.py --set red_valley_p3d                 # open the page
    python3 tools/select_tiles.py --set red_valley_p3d --import ~/Downloads/red_valley_p3d_redraw.json

The page shows every tile of the set's base. Click a tile to choose it; "Select
all with people" chooses every tile the skin check found a person in; select or
clear everything visible to take a whole class at once (all of food, say). The
count and the cost of redrawing sit at the top.

**Passes.** Export downloads `<set>_redraw.json`; `--import` writes it next to
the set as `tools/tile_sets/<set>_redraw.json`, plus `<set>_redraw.txt` (one key
per line) for generate_by_reference.py and build_review_page.py. The next time
the page opens it starts from that file, so a pass adds to or trims the last:
people first, then the cultural tiles with your local team, then a trim. Each key
records why it was chosen (people / picked) and in which pass.

Spends nothing. Guide: docs/guides/localizing-tile-art.md.
"""
import argparse
import datetime
import json
import os
import sys
import webbrowser
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import derived_sets  # noqa: E402

TILE_SETS = Path("tools/tile_sets")
VOCAB = Path("claudeBlast/Resources/vocabulary.json")
COST_PER_TILE = 0.054   # sunburst at medium; generate_by_reference.COST_PER_TILE


def redraw_json(name: str) -> Path:
    return TILE_SETS / f"{name}_redraw.json"


def skin_cache(base: str) -> tuple[Path, bool]:
    """The base's own skin cache, else Classic's (same keys, so a fair first guess)."""
    own = TILE_SETS / ("classic_skin_tiles.json" if base == "classic" else f"{base}_skin_tiles.json")
    return (own, True) if own.exists() else (TILE_SETS / "classic_skin_tiles.json", False)


def do_import(name: str, path: Path) -> None:
    data = json.loads(path.expanduser().read_text())
    if data.get("set") != name:
        sys.exit(f"{path} is a selection for '{data.get('set')}', not '{name}'")
    keys = data.get("keys", {})
    master = TILE_SETS / name
    unknown = [k for k in keys if not (master / f"{k}.png").exists()]
    if unknown:
        sys.exit(f"{len(unknown)} keys are not tiles of {name}: {', '.join(unknown[:10])}")
    redraw_json(name).write_text(json.dumps(data, indent=1, sort_keys=True) + "\n")
    txt = TILE_SETS / f"{name}_redraw.txt"
    txt.write_text("".join(f"{k}\n" for k in sorted(keys)))
    why = {}
    for v in keys.values():
        why[v["why"]] = why.get(v["why"], 0) + 1
    print(f"{name}: pass {data.get('passes')}, {len(keys)} tiles to redraw "
          f"({', '.join(f'{n} {w}' for w, n in sorted(why.items()))}), "
          f"≈ ${len(keys) * COST_PER_TILE:.2f} at medium")
    print(f"  → {redraw_json(name)}\n  → {txt}")
    print(f"\nNext: probe a few with\n  python3 tools/generate_by_reference.py --set {name} "
          f"--key <key> --key <key> --dry-run")


def build_page(name: str, base: str) -> Path:
    master = TILE_SETS / base
    keys = sorted(p.stem for p in master.glob("*.png"))
    word_class = {t["key"]: t.get("wordClass", "other") for t in json.loads(VOCAB.read_text())}
    cache_path, own = skin_cache(base)
    people = {k for k, v in json.loads(cache_path.read_text()).items() if v} if cache_path.exists() else set()
    if not own:
        print(f"note: no skin check for {base} yet; using Classic's ({cache_path.name}). "
              f"derive_set.py prints the command that makes {base}'s own.")
    prior = json.loads(redraw_json(name).read_text()) if redraw_json(name).exists() else None
    html_dir = TILE_SETS
    tiles = [{"key": k, "cls": word_class.get(k, "other"), "people": k in people,
              "img": os.path.relpath((master / f"{k}.png").resolve(), html_dir.resolve())}
             for k in keys]
    seed = {
        "set": name, "base": base,
        "passes": prior["passes"] if prior else 0,
        "updated": prior["updated"] if prior else "",
        "keys": prior["keys"] if prior else {},
    }
    page = PAGE.replace("__DATA__", json.dumps({"tiles": tiles, "seed": seed, "cost": COST_PER_TILE,
                                                "peopleSource": cache_path.name}))
    page = page.replace("__TITLE__", f"Choose tiles to redraw — {name} (from {base})")
    out = TILE_SETS / f"select_{name}.html"
    out.write_text(page)
    return out


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--set", required=True, help="a set made by derive_set.py")
    ap.add_argument("--import", dest="import_path", type=Path,
                    help="write an exported selection into the set")
    ap.add_argument("--no-open", action="store_true", help="don't open the page")
    args = ap.parse_args()

    reg = derived_sets.load()
    if args.set not in reg:
        sys.exit(f"'{args.set}' is not a derived set; make it with derive_set.py first")
    if args.import_path:
        do_import(args.set, args.import_path)
        return
    out = build_page(args.set, reg[args.set]["base"])
    print(f"Selection page: {out}")
    if not args.no_open:
        webbrowser.open(out.resolve().as_uri())


PAGE = r"""<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>__TITLE__</title>
<style>
  :root { --sel: #e8590c; --ink: #1d2433; --mute: #6b7280; --line: #e5e7eb; }
  * { box-sizing: border-box; }
  body { margin: 0; font: 14px/1.4 -apple-system, system-ui, sans-serif; color: var(--ink); background: #f7f7f8; }
  header { position: sticky; top: 0; z-index: 2; background: #fff; border-bottom: 1px solid var(--line);
           padding: 10px 16px; display: flex; flex-wrap: wrap; gap: 8px 12px; align-items: center; }
  h1 { font-size: 15px; margin: 0 12px 0 0; }
  .stat { font-variant-numeric: tabular-nums; }
  .stat b { color: var(--sel); }
  button, select, input { font: inherit; padding: 5px 10px; border: 1px solid #cbd5e1; border-radius: 6px; background: #fff; }
  button { cursor: pointer; } button:hover { background: #f1f5f9; }
  button.primary { background: var(--ink); color: #fff; border-color: var(--ink); }
  .spacer { flex: 1; }
  .note { width: 100%; color: var(--mute); font-size: 12px; }
  main { display: grid; grid-template-columns: repeat(auto-fill, minmax(118px, 1fr)); gap: 10px; padding: 16px; }
  .tile { background: #fff; border: 2px solid var(--line); border-radius: 10px; padding: 6px; cursor: pointer;
          position: relative; user-select: none; }
  .tile img { width: 100%; aspect-ratio: 1; object-fit: contain; display: block; }
  .tile .k { font-size: 12px; text-align: center; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .tile .c { font-size: 10px; color: var(--mute); text-align: center; }
  .tile.on { border-color: var(--sel); box-shadow: 0 0 0 2px var(--sel) inset; }
  .tile.on::after { content: attr(data-why); position: absolute; top: 4px; right: 4px; background: var(--sel);
                    color: #fff; font-size: 10px; padding: 1px 5px; border-radius: 8px; }
  .tile .p { position: absolute; top: 4px; left: 4px; font-size: 10px; color: var(--mute); }
  .hidden { display: none; }
</style></head><body>
<header>
  <h1 id="title"></h1>
  <span class="stat"><b id="count">0</b> to redraw · ≈ $<span id="cost">0</span> · pass <span id="pass"></span></span>
  <span class="spacer"></span>
  <select id="cls"><option value="">All classes</option></select>
  <select id="view">
    <option value="all">All tiles</option><option value="on">Chosen</option>
    <option value="off">Not chosen</option><option value="people">With people</option>
  </select>
  <input id="q" placeholder="Search  ( / )" size="14">
  <button id="people">Select all with people</button>
  <button id="selvis">Select visible</button>
  <button id="clrvis">Clear visible</button>
  <button id="export" class="primary">Export</button>
  <div class="note" id="note"></div>
</header>
<main id="grid"></main>
<script>
const DATA = __DATA__;
const S = DATA.seed;
const STORE = "select_tiles:" + S.set;
// Start from the imported file; keep unexported edits from this browser only if
// they were made on top of that same file (same `updated` stamp).
let state = { updated: S.updated, keys: { ...S.keys } };
try {
  const saved = JSON.parse(localStorage.getItem(STORE));
  if (saved && saved.updated === S.updated) state = saved;
} catch (e) {}
const PASS = S.passes + 1;
const save = () => { try { localStorage.setItem(STORE, JSON.stringify(state)); } catch (e) {} };

document.getElementById("title").textContent = S.set + " (from " + S.base + ")";
document.getElementById("pass").textContent = PASS;
document.getElementById("note").textContent =
  "Click a tile to choose it. People come from " + DATA.peopleSource +
  ". Export, then run: python3 tools/select_tiles.py --set " + S.set +
  " --import ~/Downloads/" + S.set + "_redraw.json";

const grid = document.getElementById("grid");
const classes = [...new Set(DATA.tiles.map(t => t.cls))].sort();
for (const c of classes) document.getElementById("cls").add(new Option(c, c));
const cards = DATA.tiles.map(t => {
  const d = document.createElement("div");
  d.className = "tile"; d.dataset.key = t.key;
  d.innerHTML = `<img loading="lazy" src="${t.img}" alt=""><div class="k"></div><div class="c"></div>` +
                (t.people ? `<span class="p">person</span>` : "");
  d.querySelector(".k").textContent = t.key;
  d.querySelector(".c").textContent = t.cls;
  d.onclick = () => { toggle(t, !state.keys[t.key]); render(); };
  grid.appendChild(d);
  return [t, d];
});

function toggle(t, on, why) {
  if (on) { if (!state.keys[t.key]) state.keys[t.key] = { why: why || "picked", pass: PASS }; }
  else delete state.keys[t.key];
}
function visible() {
  const c = document.getElementById("cls").value, v = document.getElementById("view").value;
  const q = document.getElementById("q").value.trim().toLowerCase();
  return cards.filter(([t]) => (!c || t.cls === c) && (!q || t.key.includes(q)) &&
    (v === "all" || (v === "on" && state.keys[t.key]) || (v === "off" && !state.keys[t.key]) ||
     (v === "people" && t.people)));
}
function render() {
  const vis = new Set(visible().map(([t]) => t.key));
  for (const [t, d] of cards) {
    const on = state.keys[t.key];
    d.classList.toggle("on", !!on);
    d.dataset.why = on ? on.why : "";
    d.classList.toggle("hidden", !vis.has(t.key));
  }
  const n = Object.keys(state.keys).length;
  document.getElementById("count").textContent = n;
  document.getElementById("cost").textContent = (n * DATA.cost).toFixed(n * DATA.cost < 10 ? 2 : 0);
  save();
}
document.getElementById("people").onclick = () => {
  for (const [t] of cards) if (t.people) toggle(t, true, "people");
  render();
};
document.getElementById("selvis").onclick = () => { for (const [t] of visible()) toggle(t, true); render(); };
document.getElementById("clrvis").onclick = () => { for (const [t] of visible()) toggle(t, false); render(); };
for (const id of ["cls", "view"]) document.getElementById(id).onchange = render;
document.getElementById("q").oninput = render;
document.addEventListener("keydown", e => {
  if (e.key === "/" && document.activeElement.id !== "q") { e.preventDefault(); document.getElementById("q").focus(); }
});
document.getElementById("export").onclick = () => {
  const out = { set: S.set, base: S.base, passes: PASS,
                updated: new Date().toISOString(), keys: state.keys };
  const a = document.createElement("a");
  a.href = URL.createObjectURL(new Blob([JSON.stringify(out, null, 1)], { type: "application/json" }));
  a.download = S.set + "_redraw.json";
  a.click();
};
render();
</script></body></html>
"""


if __name__ == "__main__":
    main()
