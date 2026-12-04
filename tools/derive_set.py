#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Mark Lucovsky
"""Start a localized tile set: clone a base set, ready to redraw part of it.

    python3 tools/derive_set.py --base playful_3d --set red_valley_p3d --dry-run
    python3 tools/derive_set.py --base playful_3d --set red_valley_p3d

A localized set is a base set plus a chosen subset of its tiles redrawn, with the
rest of the base cloned in. The app backfills a missing tile from Classic, not
from the base, so the clone is what keeps every other tile in the base's style.

This makes the set and registers it with the tools:
  1. copies the base masters to tools/tile_sets/<set>/ (an APFS clone, so it is
     instant and takes no extra disk until a tile is redrawn);
  2. copies the base's provenance file, so subjects and copied keys carry over;
  3. seeds the set's reference pack from the base's — the probe rounds replace it;
  4. adds the set's style prompt to image_styles.json as a copy of the base's,
     marked for you to edit;
  5. adds the .gitattributes line that keeps the masters in LFS, before any commit;
  6. records the set in tools/tile_sets/derived_sets.json, which the pipeline
     tools read for its prefix and how it is drawn.
Then it prints what is left by hand (the app's catalog entry) and the next step,
choosing tiles with select_tiles.py.

It spends nothing. Guide: docs/guides/localizing-tile-art.md.
"""
import argparse
import datetime
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import derived_sets  # noqa: E402

TILE_SETS = Path("tools/tile_sets")
PACKS = Path("claudeBlast/Resources/ReferencePacks")
STYLES_FILE = Path("claudeBlast/Resources/image_styles.json")
GITATTRIBUTES = Path(".gitattributes")
BUNDLE = Path("claudeBlast/TileImageSets")

# The shipped bases. Prefixes from sync_to_app.SET_PREFIX; layout from
# ImageSetCatalog (cutsArt / tileLayout).
BASES = {
    "classic": {"prefix": "cls", "layout": "cut"},
    "playful_3d": {"prefix": "p3d", "layout": "card"},
    "high_contrast_v2": {"prefix": "hc", "layout": "plate"},
}
STYLE_TODO = ("LOCALIZE: describe how this set's people, clothing, food and places "
              "should look, then keep the base's drawing style below. ")


def skin_cache_for(base: str) -> Path:
    return TILE_SETS / f"{base}_skin_tiles.json"


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--base", required=True, choices=sorted(BASES))
    ap.add_argument("--set", required=True,
                    help="new set name: lowercase letters, digits and _, e.g. red_valley_p3d")
    ap.add_argument("--prefix", help="bundle file prefix, 2-8 lowercase letters/digits "
                                     "(default: initials of the set name)")
    ap.add_argument("--dry-run", action="store_true", help="say what would happen; write nothing")
    args = ap.parse_args()

    name, base = args.set, args.base
    if not re.fullmatch(r"[a-z][a-z0-9_]{2,40}", name):
        sys.exit("--set: lowercase letters, digits and _, starting with a letter")
    prefix = args.prefix or "".join(w[0] for w in name.split("_"))
    if len(prefix) < 2:
        prefix = name[:3]
    if not re.fullmatch(r"[a-z][a-z0-9]{1,7}", prefix):
        sys.exit("--prefix: 2-8 lowercase letters or digits, starting with a letter")

    src, dst = TILE_SETS / base, TILE_SETS / name
    styles = json.loads(STYLES_FILE.read_text())
    taken = {b["prefix"] for b in BASES.values()} | set(derived_sets.prefixes().values())
    taken |= {p.name.split("_")[0] for p in BUNDLE.glob("*.heic")}
    problems = []
    if not src.is_dir():
        problems.append(f"no base masters at {src}")
    if dst.exists():
        problems.append(f"{dst} already exists")
    if name in styles or name in derived_sets.load():
        problems.append(f"'{name}' is already a style or derived set")
    if prefix in taken:
        problems.append(f"prefix '{prefix}' is taken; pass --prefix")
    pngs = sorted(src.glob("*.png"))
    if pngs and not pngs[0].read_bytes()[:4] == b"\x89PNG":
        problems.append("the base masters are LFS pointers: run `git lfs pull` first")
    if problems:
        sys.exit("\n".join(f"error: {p}" for p in problems))

    pack = sorted(PACKS.glob(f"refpack_{base}__*.png"))
    prov = TILE_SETS / f"{base}_provenance.json"
    attr_line = f"tools/tile_sets/{name}/*.png filter=lfs diff=lfs merge=lfs -text\n"

    print(f"{name}: derived from {base}, bundle prefix '{prefix}'")
    print(f"  clone {len(pngs)} masters  {src}/ → {dst}/")
    if prov.exists():
        print(f"  copy  {prov.name} → {name}_provenance.json")
    print(f"  seed  reference pack: {', '.join(p.stem.split('__')[1] for p in pack)}")
    print(f"  add   '{name}' to {STYLES_FILE} (a copy of {base}'s style, marked LOCALIZE)")
    print(f"  add   {attr_line.strip()}  to .gitattributes")
    print(f"  add   {name} to {derived_sets.REGISTRY}")
    if args.dry_run:
        print("\n--dry-run: nothing written.")
        return

    # 1. clone (cp -c is an APFS copy-on-write clone; fall back to a real copy)
    dst.mkdir(parents=True)
    r = subprocess.run(["cp", "-c", *map(str, pngs), str(dst)], capture_output=True)
    if r.returncode != 0:
        for p in pngs:
            shutil.copy2(p, dst / p.name)
    # 2. provenance
    if prov.exists():
        shutil.copy2(prov, TILE_SETS / f"{name}_provenance.json")
    # 3. reference pack
    for p in pack:
        shutil.copy2(p, PACKS / p.name.replace(f"refpack_{base}__", f"refpack_{name}__"))
    # 4. style prompt, appended so existing entries keep their order
    styles[name] = STYLE_TODO + styles[base]
    STYLES_FILE.write_text(json.dumps(styles, indent=2, ensure_ascii=False))  # as the file is
    # 5. LFS, before anything can be committed
    text = GITATTRIBUTES.read_text()
    if attr_line.split()[0] not in text:
        GITATTRIBUTES.write_text(text + ("" if text.endswith("\n") else "\n") + attr_line)
    # 6. registry
    reg = derived_sets.load()
    reg[name] = {"base": base, "prefix": prefix, "created": datetime.date.today().isoformat()}
    derived_sets.REGISTRY.write_text(json.dumps(reg, indent=2, sort_keys=True) + "\n")

    print("\nDone. Left for you:")
    print(f"  1. Edit the '{name}' entry in {STYLES_FILE}: replace the LOCALIZE note "
          f"with what should look different.")
    cache = TILE_SETS / "classic_skin_tiles.json" if base == "classic" else skin_cache_for(base)
    if not cache.exists():
        print(f"  2. Find the tiles with people in {base} (about $0.45 of gpt-6-luna calls):")
        print(f"       python3 tools/build_tone_variants.py --classify "
              f"--source {src} --classify-cache {cache}")
    print(f"  3. Choose the tiles to redraw:  python3 tools/select_tiles.py --set {name}")
    print(f"  4. Before the app can show it, add a catalog entry to "
          f"claudeBlast/Services/ImageSetCatalog.swift (ImageSetCatalog.system):")
    print(swift_snippet(name, base, prefix))


def swift_snippet(name: str, base: str, prefix: str) -> str:
    title = name.replace("_", " ").title()
    layout = BASES[base]["layout"]
    note = {
        "cut": f"\n       // and add ImageSetID(\"{name}\") to `cutsArt`, as for Classic",
        "plate": f"\n       // and return .plate for ImageSetID(\"{name}\") in `tileLayout`, as for High Contrast",
        "card": "",
    }[layout]
    return f"""
        ImageSetDescriptor(
            id: ImageSetID("{name}"),
            setID: firstPartyID("{name}"),
            displayName: "{title}",
            shortName: "{title}",
            summary: "One sentence: who it is for and what looks different.",
            bundlePrefix: "{prefix}",
            version: "1.0.0",
            systemSetKey: "{name}",
            isShippable: false,          // true once reviewed and complete
            isGenerationTarget: true,
            stylePromptKey: "{name}",
            styleName: "{title}",
            toneTarget: nil,
            variantIndex: 0),{note}
"""


if __name__ == "__main__":
    main()
