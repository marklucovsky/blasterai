# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Mark Lucovsky
"""Fit a drawn tile's picture to 90% of the frame — the offline twin of
`TilePhotoProcessor.fitted` in the app. Keep the two in step.

The reference prompt asks for a margin on every side so the edge cut never
takes part of the picture, and gpt-image-2.6-sunburst keeps a wider one than the
shipped art (the subject spans ~85% of the tile against ~87%). Cropping to the
picture and scaling it back up gives the size back without asking the model to
draw nearer the edge. Measured on the build-14 preview: at 90% all 60 tiles
still cut cleanly (docs/eval/image-model-switch.md).

Applied to Classic and its skin-tone sets only — the sets that are cut off
their white ground. Playful 3D and High Contrast are drawn on a card / plate
and keep the model's framing, as they do in the app.

Applied when a tile is DRAWN, to the new master, never in optimize_tiles.py:
there it would refit every shipped tile on the next sync.
"""

import sys
from pathlib import Path

import numpy as np
from PIL import Image

FIT = 0.90
INK = 235  # a pixel whose darkest channel is below this is picture, not ground

# Master folders that are cut, and so fitted. Mirrors ImageSetCatalog.cutsArt.
FITTED_SETS = {"classic", "classic_chain_medium", "classic_chain_medium_dark",
               "classic_chain_dark"}
sys.path.insert(0, str(Path(__file__).resolve().parent))
import derived_sets  # noqa: E402

FITTED_SETS |= derived_sets.members_like(FITTED_SETS)   # a cut base's clones are cut too


def fit_to_frame(im: Image.Image, fit: float = FIT) -> Image.Image:
    """Crop to the picture's bounds on white and scale it up, centred, until its
    longer side is `fit` of the tile. Never shrinks; returns the input
    unchanged (as RGB) when there is no picture or it is already that big."""
    rgb = im.convert("RGB")
    a = np.asarray(rgb)
    ys, xs = np.nonzero(a.min(axis=2) < INK)
    if len(ys) == 0:
        return rgb
    box = (xs.min(), ys.min(), xs.max() + 1, ys.max() + 1)
    w, h = box[2] - box[0], box[3] - box[1]
    side = rgb.width
    scale = fit * side / max(w, h)
    if scale <= 1.0:
        return rgb
    pic = rgb.crop(box).resize((round(w * scale), round(h * scale)), Image.LANCZOS)
    out = Image.new("RGB", (side, side), (255, 255, 255))
    out.paste(pic, ((side - pic.width) // 2, (side - pic.height) // 2))
    return out


def fit_file(path: Path, fit: float = FIT) -> bool:
    """Fit the PNG at `path` in place. True when it changed."""
    im = Image.open(path)
    fitted = fit_to_frame(im, fit)
    if fitted.size == im.size and np.array_equal(np.asarray(fitted), np.asarray(im.convert("RGB"))):
        return False
    fitted.save(path)
    return True
