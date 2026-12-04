# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Mark Lucovsky
"""Registry of derived (localized) tile sets: a base set cloned, then partly redrawn.

`tools/tile_sets/derived_sets.json`, written by `derive_set.py`:

    {"red_valley_p3d": {"base": "playful_3d", "prefix": "rvp", "created": "2026-12-04"}}

The pipeline tools read it so a derived set needs no hand edits to their tables:
it gets its own bundle prefix (sync_to_app, check_tileset_drift), and it is drawn,
fitted and cut the way its base is (generate_by_reference, tile_fit,
optimize_tiles). An empty or missing file changes nothing.

Design: docs/design-localized-image-sets.md.
"""
import json
from pathlib import Path

REGISTRY = Path("tools/tile_sets/derived_sets.json")


def load() -> dict[str, dict]:
    path = Path(__file__).resolve().parent / "tile_sets" / "derived_sets.json"
    return json.loads(path.read_text()) if path.exists() else {}


def prefixes() -> dict[str, str]:
    """Derived set → its bundle prefix, for merging into a SET_PREFIX table."""
    return {name: d["prefix"] for name, d in load().items()}


def base_of(name: str) -> str:
    """The set this one was derived from, or the set itself."""
    return load().get(name, {}).get("base", name)


def members_like(members: set[str]) -> set[str]:
    """Derived sets whose base is in `members`: a cut set's clone is cut too."""
    return {name for name, d in load().items() if d["base"] in members}
