"""Whole-page colour fidelity: per-tile mean colour and magnified regions.

The ink metrics (``ink_metrics.py``) ask "is there ink where the reference has
ink", which catches missing text but not wrong graphics: a fill in the wrong
colour, transparency drawn opaque, an image or clip path ignored, a chart or
border missing or moved. This module compares what the page looks like.

Each page is cut into square tiles of ``FIDELITY_TILE_PX`` reference pixels and
reduced to the mean RGB of every tile, for Poppler and MuPDF separately. An app
tile matches when it is within tolerance of either reference, where the
tolerance is a base allowance for anti-aliasing plus the distance between the
two references in that tile (where independent viewers already disagree, the
page is ambiguous there, so the app may differ as much).

Magnified regions ("zoom") repeat the same comparison on a part of the page
rendered at a higher scale, so thin lines, small offsets and image edges count
for whole tiles instead of fractions of one.

The Dart mirror is ``colorGrid``/``compareColorGrid`` in
``app/integration_test/render_corpus_compare.dart``.
"""

from __future__ import annotations

import math
from dataclasses import dataclass
from typing import Sequence

from PIL import Image

FIDELITY_TILE_PX = 24
# Magnified regions are rendered at REFERENCE_DPI * ZOOM_SCALE (600 dpi).
ZOOM_SCALE = 4
ZOOM_TILE_PX = 24

# Comparator defaults (also written to the manifest).
FIDELITY_DEFAULTS = {
    # Max channel difference allowed in any tile when both references agree:
    # anti-aliasing, gamma of thin lines, image resampling.
    "fidelity_base_tolerance": 28,
    # Extra allowance per unit of Poppler/MuPDF disagreement in the tile.
    "fidelity_reference_gain": 1.0,
    "zoom_base_tolerance": 32,
    "zoom_reference_gain": 1.0,
}


def tile_edges(length: int, tile_px: int) -> list[int]:
    """Tile boundaries: ``round(length / tile_px)`` tiles of near-equal size."""
    count = max(1, (length + tile_px // 2) // tile_px)
    return [(i * length) // count for i in range(count + 1)]


def color_grid(image: Image.Image, tile_px: int) -> tuple[int, int, list[int]]:
    """(rows, cols, flat [r, g, b, ...]) of per-tile mean colour, rounded half up."""
    rgb = image if image.mode == "RGB" else image.convert("RGB")
    width, height = rgb.size
    data = rgb.tobytes()
    xs = tile_edges(width, tile_px)
    ys = tile_edges(height, tile_px)
    rows, cols = len(ys) - 1, len(xs) - 1
    out: list[int] = []
    for r in range(rows):
        y0, y1 = ys[r], ys[r + 1]
        for c in range(cols):
            x0, x1 = xs[c], xs[c + 1]
            sr = sg = sb = 0
            for y in range(y0, y1):
                row = data[(y * width + x0) * 3 : (y * width + x1) * 3]
                sr += sum(row[0::3])
                sg += sum(row[1::3])
                sb += sum(row[2::3])
            n = (x1 - x0) * (y1 - y0)
            out.extend(((2 * sr + n) // (2 * n), (2 * sg + n) // (2 * n), (2 * sb + n) // (2 * n)))
    return rows, cols, out


def encode_grid(colors: Sequence[int]) -> str:
    return bytes(colors).hex()


def decode_grid(text: str) -> list[int]:
    return list(bytes.fromhex(text))


@dataclass(frozen=True)
class TileMismatch:
    row: int
    col: int
    diff: int
    tolerance: float
    app: tuple[int, int, int]
    ref: tuple[int, int, int]

    def describe(self, label: str) -> str:
        return (
            f"{label} tile({self.row},{self.col}): app rgb{self.app} vs ref rgb{self.ref}, "
            f"diff {self.diff} > {self.tolerance:.0f}"
        )


def compare_color_grids(
    cols: int,
    app: Sequence[int],
    poppler: Sequence[int],
    mupdf: Sequence[int],
    base_tolerance: float,
    reference_gain: float,
) -> list[TileMismatch]:
    """Tiles whose colour differs from both references beyond tolerance."""
    if not (len(app) == len(poppler) == len(mupdf)):
        raise ValueError("grid sizes differ")
    mismatches: list[TileMismatch] = []
    for i in range(0, len(app), 3):
        a = app[i : i + 3]
        p = poppler[i : i + 3]
        m = mupdf[i : i + 3]
        refs_apart = max(abs(p[k] - m[k]) for k in range(3))
        tolerance = base_tolerance + reference_gain * refs_apart
        to_p = max(abs(a[k] - p[k]) for k in range(3))
        to_m = max(abs(a[k] - m[k]) for k in range(3))
        diff = min(to_p, to_m)
        if diff > tolerance:
            ref = p if to_p <= to_m else m
            tile = i // 3
            mismatches.append(
                TileMismatch(tile // cols, tile % cols, diff, tolerance, tuple(a), tuple(ref))
            )
    return mismatches


def zoom_pixel_box(width_px: int, height_px: int, bbox: Sequence[float]) -> tuple[int, int, int, int]:
    """Integer pixel box (x0, y0, x1, y1) of a normalized region: floor, ceil."""
    x0 = min(width_px - 1, int(bbox[0] * width_px))
    y0 = min(height_px - 1, int(bbox[1] * height_px))
    x1 = min(width_px, max(x0 + 1, math.ceil(bbox[2] * width_px)))
    y1 = min(height_px, max(y0 + 1, math.ceil(bbox[3] * height_px)))
    return x0, y0, x1, y1


def crop_normalized(image: Image.Image, bbox: Sequence[float]) -> Image.Image:
    return image.crop(zoom_pixel_box(image.size[0], image.size[1], bbox))