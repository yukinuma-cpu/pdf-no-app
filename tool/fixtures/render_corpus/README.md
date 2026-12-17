# Render-Correctness Regression Corpus (Issue #262)

Synthetic PDF corpus, font-fact preflight checker, dual-engine reference
renderer (Poppler + MuPDF), and `manifest.json` contract for proving that PDF
pages **render visibly and accurately** — not merely open without crashing.

This suite specifically guards against the real-device regression where
non-embedded CJK CID fonts (such as ReportLab `HeiseiKakuGo-W5` with
`UniJIS-UCS2-H`) rendered blank on Android while Latin text, coloured bands,
and embedded raster images rendered normally.

## Licensing & Content Guarantees

- **Text & graphics**: 100% project-authored synthetic text and Pillow-drawn
  vector/bitmap graphics. No real user PDFs or third-party documents.
- **Fonts**: Only OFL-1.1 fonts installed from Ubuntu's `fonts-noto-cjk`
  package (plus the repo's OFL-1.1 `app/rust/assets/fonts/NotoSansJP-Regular.otf`
  for the full un-subsetted case) or **no embedded font** (non-embedded CID /
  standard PDF Type 1 references by name).
- **Generator note on ReportLab `TTFont` vs CFF**: Ubuntu's `fonts-noto-cjk`
  ships CFF-based OpenType Collections (`.ttc`) and `NotoSansJP-Regular.otf`
  is CFF-based (`OTTO`). ReportLab's `TTFont` supports TrueType (`glyf`) only,
  so subset-embedded Noto CJK is generated with **Pango + Cairo**
  (`PangoCairo`), and full un-subsetted Noto Sans JP is generated with a
  pure-Python PDF 1.6 Type0/CIDFontType0C builder using `fonttools`.
- **ReportLab `MSung-Light` encoding quirk**: ReportLab's built-in
  `defaultUnicodeEncodings` maps `MSung-Light` to `UniGB-UCS2-H`; our generator
  subclasses `UnicodeCIDFont` to explicitly bind `UniCNS-UCS2-H` (and separate
  aliases for vertical `UniJIS-UCS2-V`) so preflight verifies exact encodings.

## Corpus Delivery Mode (CI-Generated Artifact)

Because Windows developer machines lack TeX Live, LibreOffice, Poppler, MuPDF,
and PangoCairo, **no synthetic PDFs or fake `manifest.json` are committed** by
default. Instead:

1. `.github/workflows/render-corpus.yml` runs on `ubuntu-latest` (standalone on
   PR/push/manual dispatch, and callable via `workflow_call` from
   `.github/workflows/flutter.yml`).
2. It regenerates all 15 fixtures, runs `preflight.py`, renders Poppler + MuPDF
   references and checks cross-engine agreement (`render_refs.py`), builds the
   Dart integration-test bundle (`embed_corpus.py`), runs `check_stale.py`, and
   uploads the `render-corpus` artifact containing:
   - `pdfs/*.pdf`
   - `manifest.json`
   - `preflight_report.json`
   - `render_corpus_data.g.dart`
3. Integration-test jobs in `flutter.yml` can invoke `render-corpus.yml` via
   `workflow_call` (or download the `render-corpus` artifact) and place
   `render_corpus_data.g.dart` (or `pdfs/` + `manifest.json`) under
   `app/integration_test/` before running `flutter test` — keeping all test
   PDFs strictly out of Flutter assets and release bundles.
4. **Optional committed mode**: If the team later commits the CI-generated
   `manifest.json` and `< 300 KiB` fixtures into
   `tool/fixtures/render_corpus/generated/` (excluding `embedded_full_ja.pdf`,
   which is ~3.9 MiB and marked `commit_eligible: false`), `check_stale.py`
   automatically switches from CI-artifact mode to strict committed mode and
   fails CI whenever committed files drift from regenerated output.

## Fixture Matrix

| ID | Category | Producer | Embedded / Subset | Key Font Facts (Preflight) | CJK Fallback Required | Commit Eligible (<300 KiB) | Named Regions |
|---|---|---|---|---|:---:|:---:|:---:|
| `cid_ja_report` | `reportlab_cid` | ReportLab CID (mirrors reported bug) | non-embedded | `HeiseiKakuGo-W5` (`UniJIS-UCS2-H`, `Japan1`, `emb=no`), `Helvetica` (`emb=no`) + coloured bands + raster formula | **yes** | yes | 9 |
| `cid_ja_mincho_gothic` | `reportlab_cid` | ReportLab CID | non-embedded | `HeiseiKakuGo-W5` & `HeiseiMin-W3` (`UniJIS-UCS2-H`, `Japan1`), `Helvetica`, `Times-Roman` | **yes** | yes | 6 |
| `cid_ja_vertical` | `reportlab_cid` | ReportLab CID | non-embedded | `HeiseiMin-W3` & `HeiseiKakuGo-W5` (`UniJIS-UCS2-V`, `Japan1`, `vertical=true`), `Helvetica` | **yes** | yes | 5 |
| `cid_zh_hans` | `reportlab_cid` | ReportLab CID | non-embedded | `STSong-Light` (`UniGB-UCS2-H`, `GB1`), `Helvetica`, `Times-Roman` | **yes** | yes | 5 |
| `cid_zh_hant` | `reportlab_cid` | ReportLab CID | non-embedded | `MSung-Light` (`UniCNS-UCS2-H`, `CNS1`), `Helvetica`, `Times-Roman` | **yes** | yes | 5 |
| `cid_ko` | `reportlab_cid` | ReportLab CID | non-embedded | `HYSMyeongJo-Medium` & `HYGothic-Medium` (`UniKS-UCS2-H`, `Korea1`), `Helvetica`, `Times-Roman` | **yes** | yes | 6 |
| `embedded_subset_cjk` | `embedded_subset` | PangoCairo (`fonts-noto-cjk`) | subset (`ABCDEF+`) | `NotoSansCJKjp/sc/tc/kr`, `NotoSerifCJKjp` (`emb=yes`, `sub=yes`) | no | yes | 7 |
| `embedded_full_ja` | `embedded_full` | Pure-Python Type0/CIDFontType0C | full (no prefix) | `NotoSansJP-Regular` (`Identity-H`, `Identity`, `emb=yes`, `sub=no`) | no | no (~3.9 MiB) | 4 |
| `latex_pdflatex_en_math` | `latex` | pdfLaTeX | subset (`ABCDEF+`) | Computer Modern (`CM*`, `emb=yes`, `sub=yes`) | no | yes | 0 (grid) |
| `latex_lualatex_ja` | `latex` | LuaLaTeX + `luatexja` | subset (`ABCDEF+`) | `NotoSerifCJKjp` / `NotoSansCJKjp` (`emb=yes`, `sub=yes`) | no | yes | 0 (grid) |
| `latex_uplatex_ja_embedded` | `latex` | upLaTeX + `dvipdfmx -f embed.map` | subset (`ABCDEF+`) | `NotoSerifCJKjp` / `NotoSansCJKjp` (`UniJIS-UTF16-H`, `emb=yes`, `sub=yes`) | no | yes | 0 (grid) |
| `latex_uplatex_ja_noembed` | `latex` | upLaTeX + `dvipdfmx -f noembed.map` | non-embedded | `Ryumin-Light` & `GothicBBB-Medium` (`UniJIS-UTF16-H`, `Japan1`, `emb=no`) | **yes** | yes | 0 (grid) |
| `office_libreoffice_docx` | `office_libreoffice` | LibreOffice Writer (headless `.docx`) | subset (`ABCDEF+`) | `NotoSansCJK*` (`emb=yes`, `sub=yes`); JA/EN/ZH/KO + table | no | yes | 0 (grid) |
| `office_libreoffice_xlsx` | `office_libreoffice` | LibreOffice Calc (headless `.xlsx`) | subset (`ABCDEF+`) | `NotoSansCJK*` (`emb=yes`, `sub=yes`); JA/EN/ZH/KO + grid/formula | no | yes | 0 (grid) |
| `chromium_html_cjk` | `chromium_html` | Playwright Chromium `1.52.0` | subset (`ABCDEF+`) | `NotoSansCJK*` (`emb=yes`, `sub=yes`); JA/EN/ZH/KO + banner/table | no | yes | 0 (grid) |

Real Microsoft Word / Excel / Google Docs exports belong under
[`external/`](external/README.md).

---

## `manifest.json` Schema (v1) — Contract for Dart Comparator & Integration Tests

Consumers (Deliverable 3 Dart comparator in `app/test/` and Deliverable 4
integration test in `app/integration_test/render_corpus_test.dart`) read
`manifest.json` with the exact structure below.

### Top-Level Object

| Field | Type | Description |
|---|---|---|
| `schema_version` | `int` | Always `1` for this schema. Fail fast if unsupported. |
| `dpi` | `int` | Fixed reference rasterization DPI (`150`). |
| `grid` | `object` | `{ "cols": 24, "rows": 34 }` — tile dimensions for every page's `grid`. |
| `ink_metric` | `object` | Pixel ink definition: `{ "color_space": "sRGB", "alpha_composite_rgb": [255, 255, 255], "ink_delta_threshold": 24 }`. |
| `recommended_comparator_defaults` | `object` | Tunable default thresholds (detailed below). |
| `fixtures` | `array<FixtureEntry>` | Ordered list of fixtures in the corpus. |

### `FixtureEntry`

| Field | Type | Description |
|---|---|---|
| `id` | `string` | Unique snake_case fixture ID (e.g. `"cid_ja_report"`). Also the key in `renderCorpusPdfsBase64`. |
| `file` | `string` | Relative PDF path under `pdfs/` (or `"external/<name>.pdf"` when `source == "external"`). |
| `source` | `string` | `"generated"` or `"external"`. |
| `category` | `string` | One of `reportlab_cid`, `embedded_subset`, `embedded_full`, `latex`, `office_libreoffice`, `chromium_html`, `external`. |
| `producer_label` | `string` | Human-readable producer description (e.g. LibreOffice vs real Word). |
| `expects_cjk_fallback` | `bool` | `true` for non-embedded CJK CID fixtures that rely on PDFium font fallback (expected to fail before the fix and pass after). |
| `commit_eligible` | `bool` | `true` if the PDF is under the 300 KiB commit budget (`false` for `embedded_full_ja`). |
| `byte_size` | `int` | PDF file size in bytes. |
| `sha256` | `string` | Lowercase hex SHA-256 of the PDF bytes used to build this manifest. |
| `fonts` | `array<FontFact>` | Preflight-verified fonts (`name`, `type`, `encoding`, `emb`, `sub`, `uni`, `cid_ordering`, `vertical`). |
| `pages` | `array<PageEntry>` | Per-page reference metrics, 1-indexed by `page_number`. |

### `PageEntry`

| Field | Type | Description |
|---|---|---|
| `page_number` | `int` | 1-based page number (`1`, `2`, ...). |
| `width_pt`, `height_pt` | `number` | Page size in PDF points (`pdfinfo`). |
| `ref_width_px`, `ref_height_px` | `int` | Poppler reference bitmap size at `dpi`. |
| `poppler_mupdf_diff` | `object` | Sanity telemetry: `{ "mean_abs_tile_diff": number, "max_abs_tile_diff": number, "total_ink_ratio": number }`. |
| `grid` | `array<array<number>>` | `rows` x `cols` (34 x 24) row-major matrix of floats in `[0.0, 1.0]` (`grid[row][col]`, top-to-bottom, left-to-right). Value is `(poppler_ink + mupdf_ink) / 2` rounded to 4 decimals. |
| `regions` | `array<RegionEntry>` | Named text/graphic regions where the generator knows exact layout coordinates (`[]` for LaTeX/LibreOffice/Chromium/external). |

### `RegionEntry`

| Field | Type | Description |
|---|---|---|
| `name` | `string` | Stable region identifier (e.g. `"title_ja"`, `"body_ja_1"`, `"formula_image"`). |
| `script` | `string` | `"ja"`, `"zh-Hans"`, `"zh-Hant"`, `"ko"`, `"en"`, `"mixed"`, or `"graphic"`. |
| `font` | `string \| null` | Font family/name for text regions, or `null` for graphics/bands. |
| `bbox` | `[number, number, number, number]` | Normalized top-left `[x0, y0, x1, y1]` in `[0.0, 1.0]` (`x0 < x1`, `y0 < y1`). |
| `background_rgb` | `[int, int, int]` | Expected background sRGB colour `[r, g, b]` (`[255, 255, 255]` on white paper; band RGB such as `[220, 232, 248]` for text sitting on a coloured band so blank text cannot hide behind a filled band). |
| `ref_ink` | `number` | Mean `(poppler_ink + mupdf_ink) / 2` in `[0.0, 1.0]`, rounded to 4 decimals. |
| `poppler_ink` | `number` | Poppler ink fraction for diagnostics. |
| `mupdf_ink` | `number` | MuPDF ink fraction for diagnostics. |

### Minimal Example

```json
{
  "schema_version": 1,
  "dpi": 150,
  "grid": { "cols": 24, "rows": 34 },
  "ink_metric": {
    "color_space": "sRGB",
    "alpha_composite_rgb": [255, 255, 255],
    "ink_delta_threshold": 24
  },
  "recommended_comparator_defaults": {
    "active_tile_threshold": 0.025,
    "min_tile_ink_ratio": 0.40,
    "empty_tile_max_ref": 0.001,
    "empty_tile_max_app": 0.03,
    "empty_tile_neighbor_guard": 0.01,
    "active_region_threshold": 0.005,
    "min_region_ink_ratio": 0.40
  },
  "fixtures": [
    {
      "id": "cid_ja_report",
      "file": "cid_ja_report.pdf",
      "source": "generated",
      "category": "reportlab_cid",
      "producer_label": "ReportLab CID (non-embedded, mirrors reported bug)",
      "expects_cjk_fallback": true,
      "commit_eligible": true,
      "byte_size": 14820,
      "sha256": "...",
      "fonts": [
        {
          "name": "HeiseiKakuGo-W5",
          "type": "CID Type 0",
          "encoding": "UniJIS-UCS2-H",
          "emb": false,
          "sub": false,
          "uni": false,
          "cid_ordering": "Japan1",
          "vertical": false
        }
      ],
      "pages": [
        {
          "page_number": 1,
          "width_pt": 595.28,
          "height_pt": 841.89,
          "ref_width_px": 1240,
          "ref_height_px": 1754,
          "poppler_mupdf_diff": {
            "mean_abs_tile_diff": 0.0091,
            "max_abs_tile_diff": 0.0480,
            "total_ink_ratio": 0.9210
          },
          "grid": [[0.0]],
          "regions": [
            {
              "name": "title_ja",
              "script": "ja",
              "font": "HeiseiKakuGo-W5",
              "bbox": [0.084, 0.0627, 0.892, 0.0995],
              "background_rgb": [220, 232, 248],
              "ref_ink": 0.0812,
              "poppler_ink": 0.0845,
              "mupdf_ink": 0.0779
            }
          ]
        }
      ]
    }
  ]
}
```

---

## Exact Ink Formula & Recommended Dart Comparator Contract

To ensure Python reference generation (`ink_metrics.py`) and the Dart comparator
agree identically regardless of render resolution:

1. **RGBA to RGB compositing over white `(255, 255, 255)`** (for straight RGBA
   bytes such as Flutter `ImageByteFormat.rawRgba`; note PDFium's BGRA buffers
   must swap R/B if not already RGBA):
   ```text
   if a == 255: (r', g', b') = (r, g, b)
   else:        c' = (c * a + 255 * (255 - a) + 127) ~/ 255
   ```
2. **Ink predicate** against a background `(br, bg, bb)` (white `(255, 255, 255)`
   for global tiles, `region.background_rgb` for named regions):
   ```text
   isInk = |r' - br| >= 24 || |g' - bg| >= 24 || |b' - bb| >= 24
   ```
   Using `24` (on `0..255`) ignores minor color-management/rounding shifts on
   coloured bands (`<= 2`) while reliably capturing dark and coloured strokes.
3. **Tile bounds** for tile `(row, col)` on an app bitmap of size `(W, H)`:
   ```text
   x0 = floor(col * W / cols),       x1 = floor((col + 1) * W / cols)
   y0 = floor(row * H / rows),       y1 = floor((row + 1) * H / rows)
   tileInk = inkPixels / ((x1 - x0) * (y1 - y0))
   ```
4. **Region bounds** for `bbox = [nx0, ny0, nx1, ny1]`:
   ```text
   px0 = clamp(floor(nx0 * W), 0, W)
   py0 = clamp(floor(ny0 * H), 0, H)
   px1 = clamp(ceil(nx1 * W), px0 + 1, W)
   py1 = clamp(ceil(ny1 * H), py0 + 1, H)
   regionInk = inkPixels / ((px1 - px0) * (py1 - py0))
   ```
5. **Pass/fail rules** (all thresholds configurable; defaults live in
   `manifest.recommended_comparator_defaults`):
   - **Active tile check**: For every `(r, c)` with
     `refGrid[r][c] >= active_tile_threshold` (`0.025`), require
     `appGrid[r][c] >= min_tile_ink_ratio * refGrid[r][c]` (`0.40`).
   - **Empty tile check**: For every `(r, c)` with
     `refGrid[r][c] <= empty_tile_max_ref` (`0.001`) **and** all 8 neighbors
     `< empty_tile_neighbor_guard` (`0.01`), require
     `appGrid[r][c] <= empty_tile_max_app` (`0.03`). The neighbor guard avoids
     false failures when fallback font metrics shift a stroke by 1–2 px across
     a tile border, while still catching inverted pages, garbage, or misplaced
     content.
   - **Named region check**: For every region with
     `region.ref_ink >= active_region_threshold` (`0.005`), require
     `appRegionInk >= min_region_ink_ratio * region.ref_ink` (`0.40`).

### Dart Bundle Output (`embed_corpus.py`)

Running `embed_corpus.py` produces a generated Dart file (identical pattern to
`tool/fixtures/embed_test_pdfs.py`) exporting:
- `const String renderCorpusManifestBase64` (UTF-8 `manifest.json` in Base64)
- `const Map<String, String> renderCorpusPdfsBase64` (keyed by fixture `id`)

## Whole-Page Colour Fidelity and Magnified Regions (`fidelity_metrics.py`)

The ink metrics above find missing text. They cannot tell a fill drawn in the
wrong colour, transparency drawn opaque, an ignored clip path or soft mask, a
missing chart, border or image, or a line drawn in the wrong place. For
fixtures whose fonts are all embedded (`fidelity=True` in `corpus_spec.py`,
`"fidelity": true` in `external/registry.json`), each page entry also carries:

- `fidelity.poppler` / `fidelity.mupdf`: per-tile mean sRGB (hex, 3 bytes per
  tile, row-major) of each reference engine, `tile_px` = 24 px at 150 dpi.
- `fidelity.zoom[]`: named regions (`bbox` normalized) rendered at 600 dpi
  (`zoom_scale` 4), with `full_px` (page size at that scale), `box_px` (the
  region in it) and the same two colour grids.

Text in a font the PDF does not embed (for example the chart digits of an
Excel export whose font Excel did not embed) is drawn with whatever font each
viewer substitutes, so its weight differs legitimately (a thin face in one
viewer, a regular one in another). The tiles such characters touch (MuPDF
`stext` boxes, 2 px margin) are listed as `skip` and left to the ink and
per-character checks above; the colour of everything else is still compared.
On these pages the ink-tile check above is also cross-checked against colour:
an ink-tile failure counts only if the tile's mean colour moved by at least 4
from both references (`dropInvisibleInkLoss` in the Dart comparator). Faint
lines near the ink threshold (light-grey spreadsheet gridlines, #e0–#e3) flip
between viewers through anti-aliasing alone and move the tile colour by ~1,
whereas a missing 1 px black line in a 24 px tile moves it by ~10.
An app tile passes when its colour is within `base + gain × |Poppler − MuPDF|`
(max channel) of either reference: the base absorbs anti-aliasing and
resampling, and where the two independent viewers disagree the tolerance widens
by the same amount. Bases: 28 for pages, 32 for zoom regions.

Calibration (local, Google Sheets/Docs fixtures, 6 pages): PDFium vs MuPDF
differs by at most 12 per tile at 150 dpi and 16 at 600 dpi; no tile exceeds
the bases. Sensitivity (the same PDFs with content streams rewritten the way a
renderer bug would draw them, rendered by PDFium, compared at 150 / 600 dpi):
clip ignored, images dropped, strokes dropped, fills wrong, `/ca` ignored and
image `/SMask` ignored each fail tens to thousands of tiles; a whole-page shift
of 0.48 pt passes the 150 dpi grid but fails 348–1705 tiles in the 600 dpi
regions.
## Local & CI Commands

```bash
# Run unit tests (works on Windows and Linux without TeX/LibreOffice/Poppler)
python3 -m unittest discover -s tool/fixtures/render_corpus -p 'test_*.py' -v

# Full generation + preflight + Poppler/MuPDF reference build (Ubuntu Linux)
out="$(mktemp -d)"
python3 tool/fixtures/render_corpus/generate.py --out "$out"
python3 tool/fixtures/render_corpus/preflight.py "$out"
python3 tool/fixtures/render_corpus/render_refs.py "$out"
python3 tool/fixtures/render_corpus/embed_corpus.py --corpus "$out" --out "$out/render_corpus_data.g.dart"
python3 tool/fixtures/render_corpus/check_stale.py --generated "$out"
```

On Windows (with a temporary venv containing `reportlab`, `fonttools`,
`python-docx`, `openpyxl`, `pillow`), you can smoke-test the Python-native
generators locally:

```powershell
python tool/fixtures/render_corpus/generate.py --out "$env:TEMP\rc-out" --only reportlab_cid embedded_full
python tool/fixtures/render_corpus/preflight.py "$env:TEMP\rc-out" --only reportlab_cid embedded_full --allow-fallback
```
