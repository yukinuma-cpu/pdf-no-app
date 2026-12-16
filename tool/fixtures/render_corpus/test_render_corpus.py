"""Unit tests for the render-correctness regression corpus tooling (Issue #262).

Runs cleanly on both Windows (without Poppler/MuPDF/TeX/LibreOffice) and
Ubuntu CI. Tests ink-grid/region metrics, reference cross-checking, preflight
font-fact verification, staleness detection, Dart embedding, and (when optional
Python libraries are installed) ReportLab / full-CFF / Office source builders.
"""

from __future__ import annotations

import base64
import copy
import importlib.util
import json
import sys
import tempfile
import unittest
from pathlib import Path

from PIL import Image, ImageDraw

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from check_stale import check_stale, compare_manifests  # noqa: E402
from corpus_spec import FIXTURE_BY_ID, GRID_COLS, GRID_ROWS  # noqa: E402
from embed_corpus import embed_corpus  # noqa: E402
from fidelity_metrics import (  # noqa: E402
    FIDELITY_DEFAULTS,
    color_grid,
    compare_color_grids,
    decode_grid,
    encode_grid,
    parse_stext_font_boxes,
    substituted_text_tiles,
    tile_edges,
    zoom_pixel_box,
)
from ink_metrics import (  # noqa: E402
    average_grids,
    compare_app_render,
    compare_references,
    compute_ink_grid,
    compute_region_ink,
    glyph_ink,
    parse_stext_chars,
)
from preflight import (  # noqa: E402
    extract_cid_ordering_from_object_text,
    inspect_pdf_pure_python_fallback,
    parse_pdffonts_output,
    verify_fixture,
)


def _draw_synthetic_page(*, blank_cjk: bool = False) -> tuple[Image.Image, list[dict]]:
    """Create a synthetic A4-ratio image with a coloured band, CJK block, Latin block, and image."""
    w, h = 480, 680
    img = Image.new("RGB", (w, h), (255, 255, 255))
    draw = ImageDraw.Draw(img)

    # Coloured header band (#DCE8F8)
    band_rgb = [220, 232, 248]
    draw.rectangle([24, 24, w - 24, 110], fill=tuple(band_rgb))
    # Title (simulating CJK text on coloured band)
    if not blank_cjk:
        for x in range(44, 340, 22):
            draw.rectangle([x, 42, x + 14, 68], fill=(15, 23, 42))
    # Latin subtitle on coloured band (always rendered)
    for x in range(44, 300, 14):
        draw.rectangle([x, 80, x + 8, 96], fill=(15, 23, 42))

    # CJK body lines on white background
    if not blank_cjk:
        for y in (160, 195, 230):
            for x in range(44, 420, 18):
                draw.rectangle([x, y, x + 12, y + 14], fill=(20, 20, 20))

    # Latin body line on white background (always rendered)
    for x in range(44, 380, 14):
        draw.rectangle([x, 300, x + 8, 314], fill=(20, 20, 20))

    # Embedded raster formula graphic (always rendered)
    draw.rectangle([44, 360, 400, 460], outline=(30, 58, 138), width=4)
    draw.line([(80, 410), (360, 410)], fill=(15, 23, 42), width=6)

    regions = [
        {
            "name": "header_band_bg",
            "script": "graphic",
            "font": None,
            "bbox": [24 / w, 24 / h, (w - 24) / w, 110 / h],
            "background_rgb": [255, 255, 255],
        },
        {
            "name": "title_ja",
            "script": "ja",
            "font": "HeiseiKakuGo-W5",
            "bbox": [40 / w, 38 / h, 350 / w, 74 / h],
            "background_rgb": band_rgb,
        },
        {
            "name": "subtitle_latin",
            "script": "en",
            "font": "Helvetica",
            "bbox": [40 / w, 76 / h, 310 / w, 100 / h],
            "background_rgb": band_rgb,
        },
        {
            "name": "body_ja_1",
            "script": "ja",
            "font": "HeiseiKakuGo-W5",
            "bbox": [40 / w, 155 / h, 430 / w, 250 / h],
            "background_rgb": [255, 255, 255],
        },
        {
            "name": "body_latin",
            "script": "en",
            "font": "Helvetica",
            "bbox": [40 / w, 295 / h, 390 / w, 320 / h],
            "background_rgb": [255, 255, 255],
        },
        {
            "name": "formula_image",
            "script": "graphic",
            "font": None,
            "bbox": [44 / w, 360 / h, 400 / w, 460 / h],
            "background_rgb": [255, 255, 255],
        },
    ]
    return img, regions


class InkMetricsTest(unittest.TestCase):
    def test_grid_shape_and_cjk_blanking_caught(self) -> None:
        ref_img, reg_defs = _draw_synthetic_page(blank_cjk=False)
        grid = compute_ink_grid(ref_img)
        self.assertEqual(len(grid), GRID_ROWS)
        self.assertEqual(len(grid[0]), GRID_COLS)

        regions = []
        for r in reg_defs:
            ink = compute_region_ink(ref_img, r["bbox"], background_rgb=r["background_rgb"])
            regions.append({**r, "ref_ink": ink, "poppler_ink": ink, "mupdf_ink": ink})

        manifest_page = {"grid": grid, "regions": regions}

        # Intact render passes completely.
        self.assertEqual(compare_app_render(ref_img, manifest_page), [])

        # Blanked CJK render (even with coloured band, Latin, and formula intact) fails!
        blanked_img, _ = _draw_synthetic_page(blank_cjk=True)
        failures = compare_app_render(blanked_img, manifest_page)
        self.assertTrue(failures, "Expected failures when CJK regions are blanked")
        joined = "\n".join(failures)
        # Must catch BOTH the title on the coloured band AND the body on white!
        self.assertIn("region(title_ja)", joined)
        self.assertIn("region(body_ja_1)", joined)
        self.assertNotIn("region(body_latin)", joined)
        self.assertNotIn("region(formula_image)", joined)

    def test_empty_tile_garbage_caught(self) -> None:
        ref_img, _ = _draw_synthetic_page(blank_cjk=False)
        manifest_page = {"grid": compute_ink_grid(ref_img), "regions": []}

        corrupted = ref_img.copy()
        draw = ImageDraw.Draw(corrupted)
        # Paint a dark artifact in the empty bottom area of the page
        draw.rectangle([100, 560, 320, 640], fill=(0, 0, 0))
        failures = compare_app_render(corrupted, manifest_page)
        self.assertTrue(any(f.startswith("empty_tile(") for f in failures), failures)

    def test_reference_cross_check_fails_when_engines_disagree(self) -> None:
        pop_img, reg_defs = _draw_synthetic_page(blank_cjk=False)
        mu_img_ok = pop_img.copy()
        mu_img_blank, _ = _draw_synthetic_page(blank_cjk=True)

        pop_grid = compute_ink_grid(pop_img)
        mu_grid_ok = compute_ink_grid(mu_img_ok)
        mu_grid_blank = compute_ink_grid(mu_img_blank)

        reg_ok = [
            {
                "name": r["name"],
                "poppler_ink": compute_region_ink(pop_img, r["bbox"], background_rgb=r["background_rgb"]),
                "mupdf_ink": compute_region_ink(mu_img_ok, r["bbox"], background_rgb=r["background_rgb"]),
            }
            for r in reg_defs
        ]
        _, ok_errs = compare_references(
            pop_img.size, mu_img_ok.size, pop_grid, mu_grid_ok, reg_ok, "non_embedded_cid"
        )
        self.assertEqual(ok_errs, [])

        reg_bad = [
            {
                "name": r["name"],
                "poppler_ink": compute_region_ink(pop_img, r["bbox"], background_rgb=r["background_rgb"]),
                "mupdf_ink": compute_region_ink(mu_img_blank, r["bbox"], background_rgb=r["background_rgb"]),
            }
            for r in reg_defs
        ]
        _, bad_errs = compare_references(
            pop_img.size, mu_img_blank.size, pop_grid, mu_grid_blank, reg_bad, "non_embedded_cid"
        )
        self.assertTrue(bad_errs, "Expected cross-check failure when MuPDF misses CJK text")


def _glyph_line(
    blank_index: int | None = None, stroke: int = 3, band: tuple[int, int, int] | None = None
) -> tuple[Image.Image, list[list[float]]]:
    """Six box-shaped "characters" in a row; optionally one left undrawn."""
    img = Image.new("RGB", (400, 100), band or (255, 255, 255))
    draw = ImageDraw.Draw(img)
    boxes = []
    for i in range(6):
        x0, y0, x1, y1 = 20 + i * 60, 30, 60 + i * 60, 70
        boxes.append([x0 / 400, y0 / 100, x1 / 400, y1 / 100])
        if i != blank_index:
            draw.rectangle([x0 + 4, y0 + 4, x1 - 4, y1 - 4], outline=(0, 0, 0), width=stroke)
    return img, boxes


class GlyphPresenceTest(unittest.TestCase):
    def _page(self, ref: Image.Image, boxes: list[list[float]]) -> dict:
        grid = compute_ink_grid(ref)
        glyphs = [["字", *b, glyph_ink(ref, b)] for b in boxes]
        return {"grid": grid, "regions": [], "glyphs": glyphs}

    def test_lighter_glyphs_pass_but_one_missing_glyph_fails(self) -> None:
        ref, boxes = _glyph_line(stroke=3)
        page = self._page(ref, boxes)
        lighter, _ = _glyph_line(stroke=1)  # ~1/3 of the ink: a lighter substitute
        self.assertEqual([f for f in compare_app_render(lighter, page) if f.startswith("glyph")], [])

        missing, _ = _glyph_line(blank_index=2, stroke=3)
        failures = compare_app_render(missing, page)
        glyph_failures = [f for f in failures if f.startswith("glyph")]
        self.assertEqual(len(glyph_failures), 1, failures)

    def test_glyph_ink_measures_against_tinted_background(self) -> None:
        ref, boxes = _glyph_line(band=(250, 230, 160))
        self.assertGreater(glyph_ink(ref, boxes[0]), 0.1)
        blank, _ = _glyph_line(blank_index=0, band=(250, 230, 160))
        self.assertEqual(glyph_ink(blank, boxes[0]), 0.0)

    def test_missing_glyph_on_band_with_white_edge_is_not_counted_as_ink(self) -> None:
        # A 1 px white line on the box edge must not become the background,
        # or the whole tinted band would count as ink and hide the missing glyph.
        blank, boxes = _glyph_line(blank_index=0, band=(254, 243, 199))
        ImageDraw.Draw(blank).line([(20, 30), (60, 30)], fill=(255, 255, 255))
        self.assertLess(glyph_ink(blank, boxes[0]), 0.05)

    def test_white_glyph_on_dark_band_is_ink_and_its_absence_is_not(self) -> None:
        img = Image.new("RGB", (400, 100), (30, 58, 138))
        box = [20 / 400, 30 / 100, 60 / 400, 70 / 100]
        self.assertEqual(glyph_ink(img, box), 0.0)
        ImageDraw.Draw(img).rectangle([24, 34, 56, 66], outline=(255, 255, 255), width=3)
        self.assertGreater(glyph_ink(img, box), 0.1)

    def test_box_on_the_last_pixel_column_stays_in_bounds(self) -> None:
        img = Image.new("RGB", (40, 10), (255, 255, 255))
        self.assertEqual(glyph_ink(img, [1.0, 1.0, 1.0, 1.0]), 0.0)

    def test_parse_stext_chars_drops_forbidden_control_character_references(self) -> None:
        xml = (
            '<document><page id="page1" width="200" height="100"><block><line><font name="F" size="10">'
            '<char quad="20 10 40 10 20 30 40 30" x="20" y="28" c="&#x1;"/>'
            '<char quad="40 10 60 10 40 30 60 30" x="40" y="28" c="A"/>'
            '</font></line></block></page></document>'
        )
        pages = parse_stext_chars(xml)
        self.assertEqual([c for c, _ in pages[1]], ["A"])

    def test_parse_stext_chars_normalizes_quads_and_skips_spaces(self) -> None:
        xml = (
            '<document><page id="page1" width="200" height="100"><block><line><font name="F" size="10">'
            '<char quad="20 10 40 10 20 30 40 30" x="20" y="28" c="&#x6F22;"/>'
            '<char quad="40 10 45 10 40 30 45 30" x="40" y="28" c=" "/>'
            '<char quad="195 10 215 10 195 30 215 30" x="195" y="28" c="&#xB2E4;"/>'
            '</font></line></block></page></document>'
        )
        pages = parse_stext_chars(xml)
        self.assertEqual(pages, {1: [("漢", [0.1, 0.1, 0.2, 0.3])]})



class FidelityMetricsTest(unittest.TestCase):
    """Whole-page colour comparison (fidelity_metrics.py)."""

    @staticmethod
    def _table(shift: int = 0, fill=(255, 230, 150), box=(220, 120, 120), line_width: int = 2) -> Image.Image:
        """A bordered table with a filled header and a box drawn over it."""
        img = Image.new("RGB", (480, 240), (255, 255, 255))
        d = ImageDraw.Draw(img)
        d.rectangle([20 + shift, 20, 460 + shift, 60], fill=fill)
        if line_width:
            for y in (20, 60, 100, 140, 180, 220):
                d.line([(20 + shift, y), (460 + shift, y)], fill=(0, 0, 0), width=line_width)
            for x in (20, 130, 240, 350, 460):
                d.line([(x + shift, 20), (x + shift, 220)], fill=(0, 0, 0), width=line_width)
        d.rectangle([150 + shift, 110, 330 + shift, 200], fill=box)
        return img

    @staticmethod
    def _mismatches(app: Image.Image, ref: Image.Image, tile: int = 24, base=None):
        _, cols, g_ref = color_grid(ref, tile)
        _, _, g_app = color_grid(app, tile)
        base = FIDELITY_DEFAULTS["fidelity_base_tolerance"] if base is None else base
        return compare_color_grids(cols, g_app, g_ref, g_ref, base, 1.0)

    def test_tile_edges_cover_length_evenly(self) -> None:
        self.assertEqual(tile_edges(100, 24), [0, 25, 50, 75, 100])
        self.assertEqual(tile_edges(10, 24), [0, 10])
        edges = tile_edges(1754, 24)
        self.assertEqual((edges[0], edges[-1], len(edges) - 1), (0, 1754, 73))

    def test_color_grid_means_round_half_up(self) -> None:
        img = Image.new("RGB", (2, 1))
        img.putpixel((0, 0), (0, 10, 255))
        img.putpixel((1, 0), (1, 11, 254))
        rows, cols, grid = color_grid(img, 24)
        self.assertEqual((rows, cols), (1, 1))
        self.assertEqual(grid, [1, 11, 255])  # 0.5 -> 1, 10.5 -> 11, 254.5 -> 255

    def test_hex_round_trip(self) -> None:
        self.assertEqual(decode_grid(encode_grid([0, 15, 255, 128])), [0, 15, 255, 128])

    def test_identical_render_passes(self) -> None:
        self.assertEqual(self._mismatches(self._table(), self._table()), [])

    def test_wrong_fill_colour_fails(self) -> None:
        self.assertTrue(self._mismatches(self._table(fill=(150, 200, 255)), self._table()))

    def test_opaque_instead_of_transparent_fails(self) -> None:
        # The reference box is 50% red over white; the app draws it opaque.
        self.assertTrue(self._mismatches(self._table(box=(200, 0, 0)), self._table(box=(228, 128, 128))))

    def test_missing_borders_fail(self) -> None:
        self.assertTrue(self._mismatches(self._table(line_width=0), self._table(), tile=12))

    def test_shift_is_caught_when_magnified(self) -> None:
        # A 1 px shift at 150 dpi passes the page grid; at 4x (zoom) it is 4 px and fails.
        self.assertEqual(self._mismatches(self._table(shift=1), self._table()), [])
        big = self._table().resize((1920, 960), Image.NEAREST)
        big_shifted = self._table(shift=1).resize((1920, 960), Image.NEAREST)
        self.assertTrue(self._mismatches(big_shifted, big, base=FIDELITY_DEFAULTS["zoom_base_tolerance"]))

    def test_reference_disagreement_widens_tolerance(self) -> None:
        app = [100, 100, 100]
        self.assertTrue(compare_color_grids(1, app, [140, 100, 100], [140, 100, 100], 28, 1.0))
        # Poppler and MuPDF 30 apart: the tile allows 28 + 30.
        self.assertEqual(compare_color_grids(1, app, [140, 100, 100], [110, 100, 100], 28, 1.0), [])

    def test_zoom_pixel_box_stays_in_page(self) -> None:
        self.assertEqual(zoom_pixel_box(1000, 2000, [0.1, 0.2, 0.3, 0.4]), (100, 400, 300, 800))
        self.assertEqual(zoom_pixel_box(1000, 2000, [0.9995, 0.9995, 1.0, 1.0]), (999, 1999, 1000, 2000))

    def test_substituted_font_text_is_skipped(self) -> None:
        xml = (
            '<document><page width="100" height="100"><block><line>'
            '<font name="ABCDEF+Embedded"><char quad="0 0 10 0 0 10 10 10" c="A"/></font>'
            '<font name="Noto-Sans-JP"><char quad="50 50 60 50 50 60 60 60" c="1"/>'
            '<char quad="60 50 64 50 60 60 64 60" c=" "/></font>'
            "</line></block></page></document>"
        )
        boxes = parse_stext_font_boxes(xml, {"Noto-Sans-JP"})
        self.assertEqual(boxes, {1: [[0.5, 0.5, 0.6, 0.6]]})
        # 100 px page, 25 px tiles: the box 50..60 (+2 margin) touches tiles (1,1) and (2,2) corners.
        self.assertEqual(substituted_text_tiles(100, 100, 25, boxes[1], margin_px=0), [10])
        self.assertEqual(substituted_text_tiles(100, 100, 25, boxes[1]), [5, 6, 9, 10])
        # Inside a crop the indices are the crop's own tiles.
        self.assertEqual(substituted_text_tiles(100, 100, 25, boxes[1], crop=(50, 50, 100, 100), margin_px=0), [0])
        self.assertEqual(substituted_text_tiles(100, 100, 25, boxes[1], crop=(0, 0, 40, 40)), [])
        # A skipped tile never fails; the others still do.
        self.assertEqual(compare_color_grids(2, [0, 0, 0, 0, 0, 0], [255] * 6, [255] * 6, 28, 1.0, skip=[0, 1]), [])
        self.assertEqual(len(compare_color_grids(2, [0, 0, 0, 0, 0, 0], [255] * 6, [255] * 6, 28, 1.0, skip=[0])), 1)

    def test_stale_check_flags_colour_drift(self) -> None:
        page = {
            "page_number": 1,
            "width_pt": 100,
            "height_pt": 100,
            "grid": [[0.0]],
            "regions": [],
            "glyphs": [],
            "fidelity": {"tile_px": 24, "rows": 1, "cols": 1, "poppler": "ffffff", "mupdf": "ffffff", "zoom": []},
        }
        fx = {
            "id": "x",
            "file": "x.pdf",
            "source": "generated",
            "category": "c",
            "expects_cjk_fallback": False,
            "commit_eligible": True,
            "fonts": [],
            "pages": [page],
        }
        committed = {"fixtures": [fx]}
        drifted = copy.deepcopy(committed)
        drifted["fixtures"][0]["pages"][0]["fidelity"]["mupdf"] = "f0ffff"
        self.assertEqual(compare_manifests(copy.deepcopy(committed), committed), [])
        self.assertTrue(any("drifted" in d for d in compare_manifests(drifted, committed)))


class PreflightParsingTest(unittest.TestCase):
    def test_parse_pdffonts_and_verify_facts(self) -> None:
        sample = (
            "name                                 type              encoding         emb sub uni object ID\n"
            "------------------------------------ ----------------- ---------------- --- --- --- ---------\n"
            "HeiseiKakuGo-W5                      CID Type 0        UniJIS-UCS2-H    no  no  no       4  0\n"
            "Helvetica                            Type 1            WinAnsi          no  no  no       2  0\n"
            "ABCDEF+NotoSansCJKjp-Regular         CID Type 0C       Identity-H       yes yes yes     12  0\n"
        )
        fonts = parse_pdffonts_output(sample)
        self.assertEqual(len(fonts), 3)
        self.assertEqual(fonts[0]["name"], "HeiseiKakuGo-W5")
        self.assertFalse(fonts[0]["emb"])
        self.assertEqual(fonts[0]["encoding"], "UniJIS-UCS2-H")
        self.assertTrue(fonts[2]["emb"])
        self.assertTrue(fonts[2]["sub"])
        self.assertTrue(fonts[2]["uni"])

    def test_extract_cid_ordering(self) -> None:
        self.assertEqual(
            extract_cid_ordering_from_object_text("/CIDSystemInfo << /Registry (Adobe) /Ordering (Japan1) >>"),
            "Japan1",
        )
        self.assertEqual(
            extract_cid_ordering_from_object_text("/Ordering (CNS1) /Registry (Adobe)"),
            "CNS1",
        )

    def test_preflight_catches_unexpected_embedding_or_missing_vertical(self) -> None:
        spec = FIXTURE_BY_ID["cid_ja_vertical"]
        with tempfile.TemporaryDirectory() as tmp:
            dummy = Path(tmp) / "cid_ja_vertical.pdf"
            dummy.write_bytes(b"%PDF-1.4\n%%EOF\n")
            wrong_info = {
                "page_count": 1,
                "width_pt": 595.28,
                "height_pt": 841.89,
                "fonts": [
                    {
                        "name": "HeiseiMin-W3",
                        "type": "CID Type 0",
                        "encoding": "UniJIS-UCS2-H",  # Wrong: horizontal instead of vertical
                        "emb": False,
                        "sub": False,
                        "uni": False,
                        "cid_ordering": "Japan1",
                        "vertical": False,
                    },
                    {
                        "name": "Helvetica",
                        "type": "Type 1",
                        "encoding": "WinAnsi",
                        "emb": False,
                        "sub": False,
                        "uni": False,
                        "cid_ordering": None,
                        "vertical": False,
                    },
                ],
            }
            errors = verify_fixture(spec, dummy, wrong_info)
            self.assertTrue(errors, "Expected vertical encoding mismatch to fail preflight")


class StaleCheckAndEmbedTest(unittest.TestCase):
    def _sample_manifest(self) -> dict:
        grid = [[0.0 for _ in range(GRID_COLS)] for _ in range(GRID_ROWS)]
        grid[2][3] = 0.12
        return {
            "schema_version": 1,
            "dpi": 150,
            "grid": {"cols": GRID_COLS, "rows": GRID_ROWS},
            "ink_metric": {
                "color_space": "sRGB",
                "alpha_composite_rgb": [255, 255, 255],
                "ink_delta_threshold": 24,
            },
            "recommended_comparator_defaults": {"active_tile_threshold": 0.025},
            "fixtures": [
                {
                    "id": "cid_ja_report",
                    "file": "cid_ja_report.pdf",
                    "source": "generated",
                    "category": "reportlab_cid",
                    "expects_cjk_fallback": True,
                    "commit_eligible": True,
                    "byte_size": 100,
                    "sha256": "abc",
                    "fonts": [
                        {
                            "name": "AAAAAA+NotoSansCJKjp-Regular",
                            "type": "CID Type 0C",
                            "encoding": "Identity-H",
                            "emb": True,
                            "sub": True,
                            "uni": True,
                            "cid_ordering": "Identity",
                            "vertical": False,
                        }
                    ],
                    "pages": [
                        {
                            "page_number": 1,
                            "width_pt": 595.28,
                            "height_pt": 841.89,
                            "ref_width_px": 1240,
                            "ref_height_px": 1754,
                            "grid": grid,
                            "regions": [
                                {
                                    "name": "title_ja",
                                    "bbox": [0.1, 0.1, 0.8, 0.2],
                                    "background_rgb": [255, 255, 255],
                                    "ref_ink": 0.08,
                                }
                            ],
                        }
                    ],
                }
            ],
        }

    def test_compare_manifests_tolerates_subset_tag_and_catches_drift(self) -> None:
        m1 = self._sample_manifest()
        m2 = copy.deepcopy(m1)
        # Subset tag letters changed (AAAAAA+ -> BBBBBB+) -> still equivalent
        m2["fixtures"][0]["fonts"][0]["name"] = "BBBBBB+NotoSansCJKjp-Regular"
        self.assertEqual(compare_manifests(m1, m2), [])

        # Grid drift above tolerance -> fails
        m3 = copy.deepcopy(m1)
        m3["fixtures"][0]["pages"][0]["grid"][2][3] = 0.25
        diffs = compare_manifests(m1, m3, grid_tol=0.015)
        self.assertTrue(any("ink grid drifted" in d for d in diffs), diffs)

        # Font emb drift -> fails
        m4 = copy.deepcopy(m1)
        m4["fixtures"][0]["fonts"][0]["emb"] = False
        diffs = compare_manifests(m1, m4)
        self.assertTrue(any("font facts drifted" in d for d in diffs), diffs)

    def test_check_stale_ci_artifact_mode_vs_committed_mode(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            gen = base / "gen"
            gen.mkdir()
            (gen / "manifest.json").write_text(json.dumps(self._sample_manifest()), encoding="utf-8")

            # No committed files -> passes in CI-artifact mode, fails with --require-committed
            ok, _ = check_stale(gen, base / "manifest.json", base / "generated", require_committed=False)
            self.assertTrue(ok)
            ok_req, _ = check_stale(gen, base / "manifest.json", base / "generated", require_committed=True)
            self.assertFalse(ok_req)

    def test_embed_corpus_writes_valid_dart_bundle(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            (base / "pdfs").mkdir()
            (base / "pdfs" / "cid_ja_report.pdf").write_bytes(b"%PDF-1.4\nhello\n%%EOF\n")
            (base / "manifest.json").write_text(json.dumps(self._sample_manifest()), encoding="utf-8")
            dart_out = base / "render_corpus_data.g.dart"
            included = embed_corpus(base, dart_out)
            self.assertEqual(included, ["cid_ja_report"])
            text = dart_out.read_text(encoding="utf-8")
            self.assertIn("const String renderCorpusManifestBase64 =", text)
            self.assertIn("'cid_ja_report':", text)
            expected_b64 = base64.b64encode(b"%PDF-1.4\nhello\n%%EOF\n").decode("ascii")
            self.assertIn(expected_b64, text)


class LocalGeneratorsSmokeTest(unittest.TestCase):
    @unittest.skipUnless(importlib.util.find_spec("reportlab") is not None, "reportlab not installed")
    def test_reportlab_cid_generators_and_fallback_preflight(self) -> None:
        from generators.reportlab_cid import generate_reportlab_cid

        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp)
            regions = generate_reportlab_cid(out)
            self.assertEqual(len(regions), 6)
            for fid in regions:
                spec = FIXTURE_BY_ID[fid]
                pdf_path = out / spec.file
                self.assertTrue(pdf_path.is_file())
                info = inspect_pdf_pure_python_fallback(pdf_path)
                errors = verify_fixture(spec, pdf_path, info)
                self.assertEqual(errors, [], f"Preflight failed for {fid}: {errors}")

    @unittest.skipUnless(importlib.util.find_spec("fontTools") is not None, "fontTools not installed")
    def test_embedded_full_ja_generator_and_fallback_preflight(self) -> None:
        from generators.embedded_cjk import DEFAULT_FULL_OTF, generate_embedded_full_ja

        if not DEFAULT_FULL_OTF.is_file():
            self.skipTest("Bundled NotoSansJP-Regular.otf not present")
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp)
            regions = generate_embedded_full_ja(out)
            self.assertIn("embedded_full_ja", regions)
            spec = FIXTURE_BY_ID["embedded_full_ja"]
            pdf_path = out / spec.file
            self.assertTrue(pdf_path.is_file())
            info = inspect_pdf_pure_python_fallback(pdf_path)
            errors = verify_fixture(spec, pdf_path, info)
            self.assertEqual(errors, [], f"Preflight failed for embedded_full_ja: {errors}")

    @unittest.skipUnless(
        importlib.util.find_spec("docx") is not None and importlib.util.find_spec("openpyxl") is not None,
        "python-docx / openpyxl not installed",
    )
    def test_office_source_builders(self) -> None:
        from generators.office_libreoffice import build_synthetic_docx, build_synthetic_xlsx

        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp)
            docx_path = out / "test.docx"
            xlsx_path = out / "test.xlsx"
            build_synthetic_docx(docx_path)
            build_synthetic_xlsx(xlsx_path)
            self.assertGreater(docx_path.stat().st_size, 1000)
            self.assertGreater(xlsx_path.stat().st_size, 1000)


if __name__ == "__main__":
    unittest.main()
