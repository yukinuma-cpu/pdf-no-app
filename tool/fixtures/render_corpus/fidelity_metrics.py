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
    skip: Sequence[int] = (),
) -> list[TileMismatch]:
    """Tiles whose colour differs from both references beyond tolerance.

    Tiles listed in ``skip`` (text in fonts the PDF does not embed, see
    ``substituted_text_tiles``) are left to the ink and glyph checks.
    """
    if not (len(app) == len(poppler) == len(mupdf)):
        raise ValueError("grid sizes differ")
    skipped = set(skip)
    mismatches: list[TileMismatch] = []
    for i in range(0, len(app), 3):
        if i // 3 in skipped:
            continue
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


def parse_stext_font_boxes(xml_text: str, font_names: set[str]) -> dict[int, list[list[float]]]:
    """Normalized boxes of the characters drawn in ``font_names``, per page.

    ``xml_text`` is ``mutool draw -F stext`` output; a subset prefix
    (``ABCDEF+``) is ignored on both sides.
    """
    import re
    import xml.etree.ElementTree as ET

    def base(name: str) -> str:
        return re.sub(r"^[A-Z]{6}\+", "", name)

    wanted = {base(n) for n in font_names}
    xml_text = re.sub(
        r"&#(x0*(?:[0-8bcef]|1[0-9a-f])|0*(?:[0-8]|1[124-9]|2[0-9]|3[01]));", "", xml_text, flags=re.I
    )
    root = ET.fromstring(xml_text)
    pages: dict[int, list[list[float]]] = {}
    for index, page in enumerate(root.iter("page"), start=1):
        pw = float(page.get("width", "0"))
        ph = float(page.get("height", "0"))
        boxes: list[list[float]] = []
        if pw > 0 and ph > 0:
            for font in page.iter("font"):
                if base(font.get("name", "")) not in wanted:
                    continue
                for ch in font.iter("char"):
                    coords = ch.get("quad") or ch.get("bbox")
                    if not coords or ch.get("c", "").isspace():
                        continue
                    nums = [float(v) for v in coords.split()]
                    xs, ys = nums[0::2], nums[1::2]
                    boxes.append([min(xs) / pw, min(ys) / ph, max(xs) / pw, max(ys) / ph])
        pages[index] = boxes
    return pages


def substituted_text_tiles(
    width_px: int,
    height_px: int,
    tile_px: int,
    boxes: Sequence[Sequence[float]],
    crop: tuple[int, int, int, int] | None = None,
    margin_px: int = 2,
) -> list[int]:
    """Indices of the tiles of a ``width_px`` x ``height_px`` page (or of its
    ``crop``) that any character box touches.

    Text in a font the PDF does not embed is drawn with whatever font the
    viewer substitutes, so its weight and shape differ legitimately between
    viewers. Its presence is checked per character elsewhere; the colour check
    leaves those tiles out instead of widening the tolerance everywhere.
    """
    x0c, y0c, x1c, y1c = crop if crop else (0, 0, width_px, height_px)
    xs = tile_edges(x1c - x0c, tile_px)
    ys = tile_edges(y1c - y0c, tile_px)
    cols = len(xs) - 1
    out: set[int] = set()
    for b in boxes:
        bx0 = b[0] * width_px - x0c - margin_px
        by0 = b[1] * height_px - y0c - margin_px
        bx1 = b[2] * width_px - x0c + margin_px
        by1 = b[3] * height_px - y0c + margin_px
        if bx1 <= 0 or by1 <= 0 or bx0 >= x1c - x0c or by0 >= y1c - y0c:
            continue
        for r in range(len(ys) - 1):
            if ys[r + 1] <= by0 or ys[r] >= by1:
                continue
            for c in range(cols):
                if xs[c + 1] <= bx0 or xs[c] >= bx1:
                    continue
                out.add(r * cols + c)
    return sorted(out)


def zoom_pixel_box(width_px: int, height_px: int, bbox: Sequence[float]) -> tuple[int, int, int, int]:
    """Integer pixel box (x0, y0, x1, y1) of a normalized region: floor, ceil."""
    x0 = min(width_px - 1, int(bbox[0] * width_px))
    y0 = min(height_px - 1, int(bbox[1] * height_px))
    x1 = min(width_px, max(x0 + 1, math.ceil(bbox[2] * width_px)))
    y1 = min(height_px, max(y0 + 1, math.ceil(bbox[3] * height_px)))
    return x0, y0, x1, y1


def crop_normalized(image: Image.Image, bbox: Sequence[float]) -> Image.Image:
    return image.crop(zoom_pixel_box(image.size[0], image.size[1], bbox))