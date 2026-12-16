"""Ink-grid and named-region metrics shared by reference rendering and tests.

The exact same pixel ink definition is documented in ``README.md`` for the Dart
comparator so Python reference generation and Dart integration tests agree
bit-for-bit on tile boundaries, alpha compositing, and ink thresholding.
"""

from __future__ import annotations

import math
import re
from typing import Any, Sequence

from PIL import Image

from corpus_spec import (
    ALPHA_COMPOSITE_RGB,
    GRID_COLS,
    GRID_ROWS,
    INK_DELTA_THRESHOLD,
    RECOMMENDED_COMPARATOR_DEFAULTS,
    REF_TOLERANCE_PROFILES,
)


def composite_over_background(
    image: Image.Image,
    bg_rgb: tuple[int, int, int] = ALPHA_COMPOSITE_RGB,
) -> Image.Image:
    """Return an 8-bit RGB image with straight-alpha composited over ``bg_rgb``."""
    if image.mode == "RGB":
        return image
    rgba = image.convert("RGBA")
    bg = Image.new("RGBA", rgba.size, (*bg_rgb, 255))
    return Image.alpha_composite(bg, rgba).convert("RGB")


def _count_ink_in_box(
    rgb_bytes: bytes,
    width: int,
    x0: int,
    y0: int,
    x1: int,
    y1: int,
    bg_rgb: Sequence[int],
    threshold: int,
) -> float:
    total = (x1 - x0) * (y1 - y0)
    if total <= 0:
        return 0.0
    br, bg, bb = int(bg_rgb[0]), int(bg_rgb[1]), int(bg_rgb[2])
    ink = 0
    row_stride = width * 3
    for y in range(y0, y1):
        row_off = y * row_stride
        for x in range(x0, x1):
            off = row_off + x * 3
            r = rgb_bytes[off]
            g = rgb_bytes[off + 1]
            b = rgb_bytes[off + 2]
            if abs(r - br) >= threshold or abs(g - bg) >= threshold or abs(b - bb) >= threshold:
                ink += 1
    return ink / total


def compute_ink_grid(
    image: Image.Image,
    cols: int = GRID_COLS,
    rows: int = GRID_ROWS,
    ink_delta_threshold: int = INK_DELTA_THRESHOLD,
    bg_rgb: Sequence[int] = ALPHA_COMPOSITE_RGB,
) -> list[list[float]]:
    """Compute a ``rows x cols`` grid of non-background ink fractions in [0.0, 1.0].

    Tile ``(row, col)`` spans:
      ``x in [floor(col * w / cols), floor((col + 1) * w / cols))``
      ``y in [floor(row * h / rows), floor((row + 1) * h / rows))``
    """
    rgb = composite_over_background(image)
    width, height = rgb.size
    data = rgb.tobytes()
    x_bounds = [math.floor(c * width / cols) for c in range(cols + 1)]
    y_bounds = [math.floor(r * height / rows) for r in range(rows + 1)]

    grid: list[list[float]] = []
    for r in range(rows):
        y0, y1 = y_bounds[r], y_bounds[r + 1]
        row_vals: list[float] = []
        for c in range(cols):
            x0, x1 = x_bounds[c], x_bounds[c + 1]
            frac = _count_ink_in_box(data, width, x0, y0, x1, y1, bg_rgb, ink_delta_threshold)
            row_vals.append(round(frac, 4))
        grid.append(row_vals)
    return grid


def compute_region_ink(
    image: Image.Image,
    bbox: Sequence[float],
    background_rgb: Sequence[int] = ALPHA_COMPOSITE_RGB,
    ink_delta_threshold: int = INK_DELTA_THRESHOLD,
) -> float:
    """Compute the ink fraction inside a normalized [x0, y0, x1, y1] region."""
    rgb = composite_over_background(image)
    width, height = rgb.size
    data = rgb.tobytes()

    x0 = max(0, min(width, math.floor(bbox[0] * width)))
    y0 = max(0, min(height, math.floor(bbox[1] * height)))
    x1 = max(x0 + 1, min(width, math.ceil(bbox[2] * width)))
    y1 = max(y0 + 1, min(height, math.ceil(bbox[3] * height)))
    frac = _count_ink_in_box(data, width, x0, y0, x1, y1, background_rgb, ink_delta_threshold)
    return round(frac, 4)


def _max_3x3(grid: list[list[float]], r: int, c: int) -> float:
    rows = len(grid)
    cols = len(grid[0]) if rows else 0
    best = 0.0
    for dr in (-1, 0, 1):
        nr = r + dr
        if 0 <= nr < rows:
            for dc in (-1, 0, 1):
                nc = c + dc
                if 0 <= nc < cols:
                    val = grid[nr][nc]
                    if val > best:
                        best = val
    return best


def compare_references(
    poppler_size: tuple[int, int],
    mupdf_size: tuple[int, int],
    poppler_grid: list[list[float]],
    mupdf_grid: list[list[float]],
    region_pairs: list[dict[str, Any]],
    profile_name: str,
) -> tuple[dict[str, float], list[str]]:
    """Cross-check Poppler and MuPDF reference renders for agreement.

    Returns ``(summary_stats, errors)``. Non-empty ``errors`` fails generation.
    """
    profile = REF_TOLERANCE_PROFILES[profile_name]
    errors: list[str] = []

    pw, ph = poppler_size
    mw, mh = mupdf_size
    max_dim_diff = profile["max_dim_diff_px"]
    if abs(pw - mw) > max_dim_diff or abs(ph - mh) > max_dim_diff:
        errors.append(
            f"Reference pixel dimensions disagree beyond +-{max_dim_diff}px: "
            f"poppler={pw}x{ph}, mupdf={mw}x{mh}"
        )

    rows = len(poppler_grid)
    cols = len(poppler_grid[0]) if rows else 0
    if len(mupdf_grid) != rows or (rows and len(mupdf_grid[0]) != cols):
        errors.append("Grid dimensions differ between Poppler and MuPDF")
        return {"mean_abs_tile_diff": 1.0, "max_abs_tile_diff": 1.0, "total_ink_ratio": 0.0}, errors

    diffs: list[float] = []
    pop_sum = 0.0
    mu_sum = 0.0
    active_thresh = profile["active_tile_for_neighbor_check"]
    min_nbr = profile["min_neighbor_ink"]
    missing_tiles: list[str] = []

    for r in range(rows):
        for c in range(cols):
            pv = poppler_grid[r][c]
            mv = mupdf_grid[r][c]
            pop_sum += pv
            mu_sum += mv
            diffs.append(abs(pv - mv))
            if pv >= active_thresh and _max_3x3(mupdf_grid, r, c) < min_nbr:
                missing_tiles.append(f"({r},{c}: poppler={pv:.3f}, mupdf_3x3<0.001)")
            if mv >= active_thresh and _max_3x3(poppler_grid, r, c) < min_nbr:
                missing_tiles.append(f"({r},{c}: mupdf={mv:.3f}, poppler_3x3<0.001)")

    mean_diff = sum(diffs) / len(diffs) if diffs else 0.0
    max_diff = max(diffs) if diffs else 0.0
    max_sum = max(pop_sum, mu_sum)
    total_ink_ratio = (min(pop_sum, mu_sum) / max_sum) if max_sum > 0 else 1.0

    if max_sum <= 0.0:
        errors.append("Both Poppler and MuPDF rendered an entirely blank page")
    if mean_diff > profile["max_mean_abs_tile_diff"]:
        errors.append(
            f"Mean abs tile diff {mean_diff:.4f} exceeds {profile['max_mean_abs_tile_diff']}"
        )
    if total_ink_ratio < profile["min_total_ink_ratio"]:
        errors.append(
            f"Page total ink ratio {total_ink_ratio:.4f} < {profile['min_total_ink_ratio']} "
            f"(poppler_sum={pop_sum:.3f}, mupdf_sum={mu_sum:.3f})"
        )
    if missing_tiles:
        preview = ", ".join(missing_tiles[:6])
        errors.append(
            f"{len(missing_tiles)} tile(s) present in one reference but empty in the other's 3x3 "
            f"neighborhood: {preview}"
        )

    reg_min = profile["region_min_ink_for_ratio"]
    reg_ratio_min = profile["min_region_ink_ratio"]
    for reg in region_pairs:
        p_ink = reg["poppler_ink"]
        m_ink = reg["mupdf_ink"]
        hi = max(p_ink, m_ink)
        lo = min(p_ink, m_ink)
        if hi < reg_min:
            errors.append(
                f"Named region {reg['name']!r} has near-zero reference ink "
                f"(poppler={p_ink:.4f}, mupdf={m_ink:.4f})"
            )
            continue
        ratio = lo / hi
        if ratio < reg_ratio_min:
            errors.append(
                f"Named region {reg['name']!r} disagrees between references: "
                f"poppler={p_ink:.4f}, mupdf={m_ink:.4f}, ratio={ratio:.3f} < {reg_ratio_min}"
            )

    summary = {
        "mean_abs_tile_diff": round(mean_diff, 4),
        "max_abs_tile_diff": round(max_diff, 4),
        "total_ink_ratio": round(total_ink_ratio, 4),
    }
    return summary, errors


def average_grids(
    grid_a: list[list[float]],
    grid_b: list[list[float]],
) -> list[list[float]]:
    """Compute element-wise mean of two ink grids rounded to 4 decimals."""
    return [
        [round((a + b) / 2.0, 4) for a, b in zip(row_a, row_b)]
        for row_a, row_b in zip(grid_a, grid_b)
    ]


class RgbPixels:
    """An image as packed 8-bit RGB bytes, converted once for many glyph boxes."""

    def __init__(self, image: Image.Image):
        rgb = composite_over_background(image)
        self.width, self.height = rgb.size
        self.data = rgb.tobytes()


def glyph_ink(
    image: Image.Image | RgbPixels,
    bbox: Sequence[float],
    ink_delta: int = int(RECOMMENDED_COMPARATOR_DEFAULTS["glyph_ink_delta"]),
) -> float:
    """Ink fraction inside one character box, against the box's own background.

    The background is the median pixel of the box's outline (pixels ordered by
    R+G+B, then row-major position), so text on a tinted band, white text on a
    dark band, a 1 px white edge on a band, and a glyph that touches the box
    middle are all measured against the surrounding colour. A pixel is ink when
    any channel differs from it by ``ink_delta``.
    Mirrored by ``glyphInk`` in app/integration_test/render_corpus_compare.dart.
    """
    px = image if isinstance(image, RgbPixels) else RgbPixels(image)
    width, height, data = px.width, px.height, px.data
    x0 = max(0, min(width - 1, math.floor(bbox[0] * width)))
    y0 = max(0, min(height - 1, math.floor(bbox[1] * height)))
    x1 = max(x0 + 1, min(width, math.ceil(bbox[2] * width)))
    y1 = max(y0 + 1, min(height, math.ceil(bbox[3] * height)))
    outline: list[tuple[int, int]] = []  # (R+G+B, offset)
    for y in range(y0, y1):
        for x in range(x0, x1):
            if y not in (y0, y1 - 1) and x not in (x0, x1 - 1):
                continue
            off = (y * width + x) * 3
            outline.append((data[off] + data[off + 1] + data[off + 2], off))
    outline.sort()
    off = outline[len(outline) // 2][1]
    bg = (data[off], data[off + 1], data[off + 2])
    return round(_count_ink_in_box(data, width, x0, y0, x1, y1, bg, ink_delta), 4)

def parse_stext_chars(xml_text: str) -> dict[int, list[tuple[str, list[float]]]]:
    """Character boxes per page from ``mutool draw -F stext`` output.

    Boxes are normalized to [0, 1] of the page, top-left origin, from each
    character's quad (or its bbox attribute on older MuPDF). Whitespace is
    skipped: it has no ink to check.
    """
    import xml.etree.ElementTree as ET

    # MuPDF writes control characters (e.g. from fonts without ToUnicode) as
    # character references that XML 1.0 forbids.
    xml_text = re.sub(r"&#(x0*(?:[0-8bcef]|1[0-9a-f])|0*(?:[0-8]|1[124-9]|2[0-9]|3[01]));", "", xml_text, flags=re.I)
    root = ET.fromstring(xml_text)
    pages: dict[int, list[tuple[str, list[float]]]] = {}
    for index, page in enumerate(root.iter("page"), start=1):
        pw = float(page.get("width", "0"))
        ph = float(page.get("height", "0"))
        if pw <= 0 or ph <= 0:
            continue
        chars: list[tuple[str, list[float]]] = []
        for ch in page.iter("char"):
            c = ch.get("c", "")
            if not c or c.isspace():
                continue
            coords = ch.get("quad") or ch.get("bbox")
            if not coords:
                continue
            nums = [float(v) for v in coords.split()]
            xs, ys = nums[0::2], nums[1::2]
            box = [min(xs) / pw, min(ys) / ph, max(xs) / pw, max(ys) / ph]
            if box[2] <= box[0] or box[3] <= box[1]:
                continue
            clipped = [max(0.0, min(1.0, v)) for v in box]
            area = (box[2] - box[0]) * (box[3] - box[1])
            visible = max(0.0, clipped[2] - clipped[0]) * max(0.0, clipped[3] - clipped[1])
            if visible < area * 0.5:
                continue  # mostly off the page: engines clip it differently
            chars.append((c, [round(v, 5) for v in clipped]))
        pages[index] = chars
    return pages


def compare_glyphs(
    app_image: Image.Image,
    glyphs: list[list[Any]],
    cfg: dict[str, float],
) -> list[str]:
    """Characters drawn in the reference but not in the app render.

    Each glyph entry is ``[char, x0, y0, x1, y1, ref_ink]``.
    """
    failures: list[str] = []
    px = RgbPixels(app_image)
    for c, gx0, gy0, gx1, gy1, ref_ink in glyphs:
        if ref_ink < cfg["glyph_min_ref_ink"]:
            continue
        app_ink = glyph_ink(px, (gx0, gy0, gx1, gy1), int(cfg["glyph_ink_delta"]))
        if app_ink < ref_ink * cfg["glyph_min_share"]:
            failures.append(
                f"glyph({c!r} at {gx0:.3f},{gy0:.3f}): app={app_ink:.4f} < "
                f"{ref_ink * cfg['glyph_min_share']:.4f} (ref={ref_ink:.4f})"
            )
    if len(failures) > 20:
        failures = failures[:20] + [f"... {len(failures) - 20} more missing glyph(s)"]
    return failures


def compare_app_render(
    app_image: Image.Image,
    manifest_page: dict[str, Any],
    defaults: dict[str, float] | None = None,
) -> list[str]:
    """Reference Python implementation of the Dart comparator contract.

    Used by local unit tests to prove the manifest thresholds reject a
    CJK-blanked render and accept an intact render.
    """
    cfg = dict(RECOMMENDED_COMPARATOR_DEFAULTS)
    if defaults:
        cfg.update(defaults)

    ref_grid: list[list[float]] = manifest_page["grid"]
    rows = len(ref_grid)
    cols = len(ref_grid[0]) if rows else 0
    app_grid = compute_ink_grid(app_image, cols=cols, rows=rows)

    failures: list[str] = []
    for r in range(rows):
        for c in range(cols):
            ref_val = ref_grid[r][c]
            app_val = app_grid[r][c]
            if ref_val >= cfg["active_tile_threshold"]:
                min_required = ref_val * cfg["min_tile_ink_ratio"]
                if app_val < min_required:
                    failures.append(
                        f"tile({r},{c}): app={app_val:.4f} < {min_required:.4f} "
                        f"(ref={ref_val:.4f})"
                    )
            elif (
                ref_val <= cfg["empty_tile_max_ref"]
                and _max_3x3(ref_grid, r, c) < cfg["empty_tile_neighbor_guard"]
            ):
                if app_val > cfg["empty_tile_max_app"]:
                    failures.append(
                        f"empty_tile({r},{c}): app={app_val:.4f} > {cfg['empty_tile_max_app']} "
                        f"(ref={ref_val:.4f})"
                    )

    for reg in manifest_page.get("regions", []):
        ref_ink = reg["ref_ink"]
        if ref_ink < cfg["active_region_threshold"]:
            continue
        app_ink = compute_region_ink(
            app_image,
            reg["bbox"],
            background_rgb=reg.get("background_rgb", ALPHA_COMPOSITE_RGB),
        )
        min_required = ref_ink * cfg["min_region_ink_ratio"]
        if app_ink < min_required:
            failures.append(
                f"region({reg['name']}): app={app_ink:.4f} < {min_required:.4f} "
                f"(ref={ref_ink:.4f})"
            )
    failures.extend(compare_glyphs(app_image, manifest_page.get("glyphs", []), cfg))
    return failures
