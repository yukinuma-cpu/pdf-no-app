"""Canonical specification of the render-correctness regression corpus (Issue #262).

Single source of truth shared by:
- ``generate.py`` (fixture generation)
- ``preflight.py`` (font-fact assertions)
- ``render_refs.py`` (Poppler + MuPDF reference rendering and cross-checks)
- ``check_stale.py`` (CI staleness verification)
"""

from __future__ import annotations

from dataclasses import dataclass, field


SCHEMA_VERSION = 1
REFERENCE_DPI = 150
GRID_COLS = 24
GRID_ROWS = 34
INK_DELTA_THRESHOLD = 24
ALPHA_COMPOSITE_RGB = (255, 255, 255)

RECOMMENDED_COMPARATOR_DEFAULTS = {
    "active_tile_threshold": 0.025,
    "min_tile_ink_ratio": 0.40,
    "empty_tile_max_ref": 0.001,
    "empty_tile_max_app": 0.03,
    "empty_tile_neighbor_guard": 0.01,
    "active_region_threshold": 0.005,
    "min_region_ink_ratio": 0.40,
    # Per-character presence (see ink_metrics.glyph_ink). A substitute font
    # that is lighter or shaped differently keeps well over 20% of the
    # reference ink inside each character box; a character that is not drawn
    # keeps ~0%. Tiles and regions cannot tell one missing character in a
    # line apart from a lighter weight; this check can.
    "glyph_min_ref_ink": 0.05,
    "glyph_min_share": 0.20,
    "glyph_ink_delta": 48,
}

# Reference cross-check profiles (Poppler vs MuPDF)
# Embedded fonts render identical glyph outlines across engines; non-embedded
# CID fonts rely on each engine's fallback font (fontconfig Noto CJK for Poppler
# vs MuPDF's built-in Noto CJK), so metrics can shift slightly.
REF_TOLERANCE_PROFILES = {
    "embedded": {
        "max_mean_abs_tile_diff": 0.03,
        "min_total_ink_ratio": 0.70,
        "min_region_ink_ratio": 0.55,
        "region_min_ink_for_ratio": 0.005,
        "active_tile_for_neighbor_check": 0.04,
        "min_neighbor_ink": 0.001,
        "max_dim_diff_px": 2,
    },
    "non_embedded_cid": {
        "max_mean_abs_tile_diff": 0.06,
        "min_total_ink_ratio": 0.45,
        "min_region_ink_ratio": 0.35,
        "region_min_ink_for_ratio": 0.005,
        "active_tile_for_neighbor_check": 0.05,
        "min_neighbor_ink": 0.001,
        "max_dim_diff_px": 2,
    },
}

DEFAULT_MAX_COMMIT_BYTES = 307_200  # 300 KiB
FULL_EMBED_MAX_BYTES = 5_242_880  # 5 MiB (un-subsetted NotoSansJP-Regular.otf)


@dataclass(frozen=True)
class FontExpectation:
    """Assertion rule matched against at least one font entry in a PDF."""

    name_pattern: str
    emb: bool
    sub: bool | None = None
    encoding: str | None = None
    cid_ordering: str | None = None
    vertical: bool | None = None
    description: str = ""


@dataclass(frozen=True)
class FixtureSpec:
    """Definition of one synthetic corpus PDF and its preflight expectations."""

    id: str
    file: str
    category: str
    producer_label: str
    description: str
    expects_cjk_fallback: bool
    commit_eligible: bool
    max_bytes: int
    page_count: int
    reference_tolerance: str
    expected_fonts: tuple[FontExpectation, ...] = field(default_factory=tuple)
    forbid_non_embedded: bool = False
    require_non_embedded_cjk: bool = False
    # Whole-page colour comparison (fidelity_metrics.py). Only where every font
    # is embedded: a substitute font draws other glyph shapes by design.
    fidelity: bool = False


FIXTURES: tuple[FixtureSpec, ...] = (
    # ------------------------------------------------------------------
    # 1. ReportLab CID non-embedded (must FAIL before CJK fallback fix)
    # ------------------------------------------------------------------
    FixtureSpec(
        id="cid_ja_report",
        file="cid_ja_report.pdf",
        category="reportlab_cid",
        producer_label="ReportLab CID (non-embedded, mirrors reported bug)",
        description=(
            "Mirrors the reported real-device bug: Japanese title, headings, "
            "and body in non-embedded HeiseiKakuGo-W5 (UniJIS-UCS2-H) with "
            "Helvetica Latin text, coloured background bands, and an embedded "
            "raster formula graphic."
        ),
        expects_cjk_fallback=True,
        commit_eligible=True,
        max_bytes=DEFAULT_MAX_COMMIT_BYTES,
        page_count=1,
        reference_tolerance="non_embedded_cid",
        expected_fonts=(
            FontExpectation(
                name_pattern=r"^HeiseiKakuGo-W5$",
                emb=False,
                sub=False,
                encoding="UniJIS-UCS2-H",
                cid_ordering="Japan1",
                vertical=False,
                description="Japanese gothic CID font, non-embedded",
            ),
            FontExpectation(
                name_pattern=r"^Helvetica$",
                emb=False,
                sub=False,
                vertical=False,
                description="Latin Type1 Helvetica",
            ),
        ),
        require_non_embedded_cjk=True,
    ),
    FixtureSpec(
        id="cid_ja_mincho_gothic",
        file="cid_ja_mincho_gothic.pdf",
        category="reportlab_cid",
        producer_label="ReportLab CID (non-embedded JA Mincho + Gothic)",
        description=(
            "Japanese non-embedded HeiseiKakuGo-W5 and HeiseiMin-W3 "
            "(UniJIS-UCS2-H) alongside Helvetica and Times-Roman."
        ),
        expects_cjk_fallback=True,
        commit_eligible=True,
        max_bytes=DEFAULT_MAX_COMMIT_BYTES,
        page_count=1,
        reference_tolerance="non_embedded_cid",
        expected_fonts=(
            FontExpectation(
                name_pattern=r"^HeiseiKakuGo-W5$",
                emb=False,
                sub=False,
                encoding="UniJIS-UCS2-H",
                cid_ordering="Japan1",
                vertical=False,
            ),
            FontExpectation(
                name_pattern=r"^HeiseiMin-W3$",
                emb=False,
                sub=False,
                encoding="UniJIS-UCS2-H",
                cid_ordering="Japan1",
                vertical=False,
            ),
            FontExpectation(
                name_pattern=r"^Helvetica$",
                emb=False,
                sub=False,
                vertical=False,
            ),
            FontExpectation(
                name_pattern=r"^Times-Roman$",
                emb=False,
                sub=False,
                vertical=False,
            ),
        ),
        require_non_embedded_cjk=True,
    ),
    FixtureSpec(
        id="cid_ja_vertical",
        file="cid_ja_vertical.pdf",
        category="reportlab_cid",
        producer_label="ReportLab CID (non-embedded JA vertical)",
        description=(
            "Vertical Japanese text in non-embedded HeiseiMin-W3 and "
            "HeiseiKakuGo-W5 with UniJIS-UCS2-V encoding plus Latin header."
        ),
        expects_cjk_fallback=True,
        commit_eligible=True,
        max_bytes=DEFAULT_MAX_COMMIT_BYTES,
        page_count=1,
        reference_tolerance="non_embedded_cid",
        expected_fonts=(
            FontExpectation(
                name_pattern=r"^HeiseiMin-W3$",
                emb=False,
                sub=False,
                encoding="UniJIS-UCS2-V",
                cid_ordering="Japan1",
                vertical=True,
            ),
            FontExpectation(
                name_pattern=r"^HeiseiKakuGo-W5$",
                emb=False,
                sub=False,
                encoding="UniJIS-UCS2-V",
                cid_ordering="Japan1",
                vertical=True,
            ),
            FontExpectation(
                name_pattern=r"^Helvetica$",
                emb=False,
                sub=False,
                vertical=False,
            ),
        ),
        require_non_embedded_cjk=True,
    ),
    FixtureSpec(
        id="cid_zh_hans",
        file="cid_zh_hans.pdf",
        category="reportlab_cid",
        producer_label="ReportLab CID (non-embedded ZH-Hans)",
        description=(
            "Simplified Chinese non-embedded STSong-Light (UniGB-UCS2-H) "
            "alongside Helvetica and Times-Roman."
        ),
        expects_cjk_fallback=True,
        commit_eligible=True,
        max_bytes=DEFAULT_MAX_COMMIT_BYTES,
        page_count=1,
        reference_tolerance="non_embedded_cid",
        expected_fonts=(
            FontExpectation(
                name_pattern=r"^STSong-Light$",
                emb=False,
                sub=False,
                encoding="UniGB-UCS2-H",
                cid_ordering="GB1",
                vertical=False,
            ),
            FontExpectation(
                name_pattern=r"^Helvetica$",
                emb=False,
                sub=False,
                vertical=False,
            ),
            FontExpectation(
                name_pattern=r"^Times-Roman$",
                emb=False,
                sub=False,
                vertical=False,
            ),
        ),
        require_non_embedded_cjk=True,
    ),
    FixtureSpec(
        id="cid_zh_hant",
        file="cid_zh_hant.pdf",
        category="reportlab_cid",
        producer_label="ReportLab CID (non-embedded ZH-Hant)",
        description=(
            "Traditional Chinese non-embedded MSung-Light (UniCNS-UCS2-H) "
            "alongside Helvetica and Times-Roman."
        ),
        expects_cjk_fallback=True,
        commit_eligible=True,
        max_bytes=DEFAULT_MAX_COMMIT_BYTES,
        page_count=1,
        reference_tolerance="non_embedded_cid",
        expected_fonts=(
            FontExpectation(
                name_pattern=r"^MSung-Light$",
                emb=False,
                sub=False,
                encoding="UniCNS-UCS2-H",
                cid_ordering="CNS1",
                vertical=False,
            ),
            FontExpectation(
                name_pattern=r"^Helvetica$",
                emb=False,
                sub=False,
                vertical=False,
            ),
            FontExpectation(
                name_pattern=r"^Times-Roman$",
                emb=False,
                sub=False,
                vertical=False,
            ),
        ),
        require_non_embedded_cjk=True,
    ),
    FixtureSpec(
        id="cid_ko",
        file="cid_ko.pdf",
        category="reportlab_cid",
        producer_label="ReportLab CID (non-embedded KO)",
        description=(
            "Korean non-embedded HYSMyeongJo-Medium and HYGothic-Medium "
            "(UniKS-UCS2-H) alongside Helvetica and Times-Roman."
        ),
        expects_cjk_fallback=True,
        commit_eligible=True,
        max_bytes=DEFAULT_MAX_COMMIT_BYTES,
        page_count=1,
        reference_tolerance="non_embedded_cid",
        expected_fonts=(
            FontExpectation(
                name_pattern=r"^HYSMyeongJo-Medium$",
                emb=False,
                sub=False,
                encoding="UniKS-UCS2-H",
                cid_ordering="Korea1",
                vertical=False,
            ),
            FontExpectation(
                name_pattern=r"^HYGothic-Medium$",
                emb=False,
                sub=False,
                encoding="UniKS-UCS2-H",
                cid_ordering="Korea1",
                vertical=False,
            ),
            FontExpectation(
                name_pattern=r"^Helvetica$",
                emb=False,
                sub=False,
                vertical=False,
            ),
            FontExpectation(
                name_pattern=r"^Times-Roman$",
                emb=False,
                sub=False,
                vertical=False,
            ),
        ),
        require_non_embedded_cjk=True,
    ),
    # ------------------------------------------------------------------
    # 2. Embedded subset & embedded full font (OFL Noto CJK)
    # ------------------------------------------------------------------
    FixtureSpec(
        id="embedded_subset_cjk",
        file="embedded_subset_cjk.pdf",
        category="embedded_subset",
        producer_label="PangoCairo (CFF subset-embedded Noto CJK)",
        description=(
            "Subset-embedded OFL Noto Sans/Serif CJK (JA, ZH-Hans, ZH-Hant, "
            "KO, EN) rendered via Pango + Cairo because Ubuntu fonts-noto-cjk "
            "ships CFF OpenType Collections which ReportLab TTFont does not load."
        ),
        expects_cjk_fallback=False,
        commit_eligible=True,
        max_bytes=512 * 1024,  # six CFF CJK subsets (Sans JA bold+regular, Serif JA, SC, TC, KR)
        page_count=1,
        reference_tolerance="embedded",
        fidelity=True,
        expected_fonts=(
            FontExpectation(
                name_pattern=r"^[A-Z]{6}\+NotoSansCJKjp",
                emb=True,
                sub=True,
                vertical=False,
            ),
            FontExpectation(
                name_pattern=r"^[A-Z]{6}\+NotoSerifCJKjp",
                emb=True,
                sub=True,
                vertical=False,
            ),
            FontExpectation(
                name_pattern=r"^[A-Z]{6}\+NotoSansCJKsc",
                emb=True,
                sub=True,
                vertical=False,
            ),
            FontExpectation(
                name_pattern=r"^[A-Z]{6}\+NotoSansCJKtc",
                emb=True,
                sub=True,
                vertical=False,
            ),
            FontExpectation(
                name_pattern=r"^[A-Z]{6}\+NotoSansCJKkr",
                emb=True,
                sub=True,
                vertical=False,
            ),
        ),
        forbid_non_embedded=True,
    ),
    FixtureSpec(
        id="embedded_full_ja",
        file="embedded_full_ja.pdf",
        category="embedded_full",
        producer_label="Synthetic PDF Type0/CIDFontType0C (full un-subsetted NotoSansJP-Regular.otf)",
        description=(
            "Full (non-subset) embedded OFL NotoSansJP-Regular.otf CFF stream "
            "with no ABCDEF+ subset prefix, covering Japanese and English text. "
            "Exceeds 300 KiB (~3.9 MiB) so it is CI-generated only."
        ),
        expects_cjk_fallback=False,
        commit_eligible=False,
        max_bytes=FULL_EMBED_MAX_BYTES,
        page_count=1,
        reference_tolerance="embedded",
        expected_fonts=(
            FontExpectation(
                name_pattern=r"^NotoSansJP-Regular$",
                emb=True,
                sub=False,
                encoding="Identity-H",
                cid_ordering="Identity",
                vertical=False,
            ),
        ),
        forbid_non_embedded=True,
    ),
    # ------------------------------------------------------------------
    # 3. LaTeX (pdfLaTeX, LuaLaTeX, upLaTeX + dvipdfmx embedded & noembed)
    # ------------------------------------------------------------------
    FixtureSpec(
        id="latex_pdflatex_en_math",
        file="latex_pdflatex_en_math.pdf",
        category="latex",
        producer_label="pdfLaTeX (English + math)",
        description="English prose and mathematical equations compiled with pdfLaTeX.",
        expects_cjk_fallback=False,
        commit_eligible=True,
        max_bytes=DEFAULT_MAX_COMMIT_BYTES,
        page_count=1,
        reference_tolerance="embedded",
        fidelity=True,
        expected_fonts=(
            FontExpectation(
                name_pattern=r"^[A-Z]{6}\+CM",
                emb=True,
                sub=True,
                vertical=False,
            ),
        ),
        forbid_non_embedded=True,
    ),
    FixtureSpec(
        id="latex_lualatex_ja",
        file="latex_lualatex_ja.pdf",
        category="latex",
        producer_label="LuaLaTeX + luatexja (embedded Noto CJK JP)",
        description=(
            "Japanese document with headings, body text, and English inline "
            "text compiled with LuaLaTeX + luatexja-fontspec using Noto CJK JP."
        ),
        expects_cjk_fallback=False,
        commit_eligible=True,
        max_bytes=DEFAULT_MAX_COMMIT_BYTES,
        page_count=1,
        reference_tolerance="embedded",
        fidelity=True,
        expected_fonts=(
            FontExpectation(
                name_pattern=r"^[A-Z]{6}\+Noto(Serif|Sans)CJKjp",
                emb=True,
                sub=True,
                vertical=False,
            ),
        ),
        forbid_non_embedded=True,
    ),
    FixtureSpec(
        id="latex_uplatex_ja_embedded",
        file="latex_uplatex_ja_embedded.pdf",
        category="latex",
        producer_label="upLaTeX + dvipdfmx (embedded Noto CJK JP map)",
        description=(
            "Japanese Mincho + Gothic document compiled with upLaTeX and "
            "dvipdfmx using an explicit -f map embedding Noto Serif/Sans CJK JP."
        ),
        expects_cjk_fallback=False,
        commit_eligible=True,
        max_bytes=DEFAULT_MAX_COMMIT_BYTES,
        page_count=1,
        reference_tolerance="embedded",
        fidelity=True,
        expected_fonts=(
            FontExpectation(
                name_pattern=r"^[A-Z]{6}\+Noto(Serif|Sans)CJKjp",
                emb=True,
                sub=True,
                # dvipdfmx re-encodes fonts mapped through the font cmap as Identity-H.
                encoding="Identity-H",
                vertical=False,
            ),
        ),
        forbid_non_embedded=True,
    ),
    FixtureSpec(
        id="latex_uplatex_ja_noembed",
        file="latex_uplatex_ja_noembed.pdf",
        category="latex",
        producer_label="upLaTeX + dvipdfmx (non-embedded -f CID map)",
        description=(
            "Same upLaTeX DVI converted with dvipdfmx -f noembed.map referencing "
            "non-embedded Ryumin-Light and GothicBBB-Medium (UniJIS-UTF16-H, Japan1)."
        ),
        expects_cjk_fallback=True,
        commit_eligible=True,
        max_bytes=DEFAULT_MAX_COMMIT_BYTES,
        page_count=1,
        reference_tolerance="non_embedded_cid",
        expected_fonts=(
            FontExpectation(
                # dvipdfmx writes the CMap-converted font as "<name>-Identity-H".
                name_pattern=r"^Ryumin-Light(-Identity-H)?$",
                emb=False,
                sub=False,
                encoding="Identity-H",
                cid_ordering="Japan1",
                vertical=False,
            ),
            FontExpectation(
                name_pattern=r"^GothicBBB-Medium(-Identity-H)?$",
                emb=False,
                sub=False,
                encoding="Identity-H",
                cid_ordering="Japan1",
                vertical=False,
            ),
        ),
        require_non_embedded_cjk=True,
    ),
    # ------------------------------------------------------------------
    # 4. Office-style (LibreOffice headless export of .docx and .xlsx)
    # ------------------------------------------------------------------
    FixtureSpec(
        id="office_libreoffice_docx",
        file="office_libreoffice_docx.pdf",
        category="office_libreoffice",
        producer_label="LibreOffice Writer (headless export from synthetic .docx)",
        description=(
            "LibreOffice-produced PDF exported from a python-docx document "
            "containing JA/EN/ZH-Hans/ZH-Hant/KO text and a styled table."
        ),
        expects_cjk_fallback=False,
        commit_eligible=True,
        max_bytes=DEFAULT_MAX_COMMIT_BYTES,
        page_count=1,
        reference_tolerance="embedded",
        fidelity=True,
        expected_fonts=(
            FontExpectation(
                name_pattern=r"^[A-Z]{6}\+NotoSansCJK",
                emb=True,
                sub=True,
                vertical=False,
            ),
        ),
        forbid_non_embedded=True,
    ),
    FixtureSpec(
        id="office_libreoffice_xlsx",
        file="office_libreoffice_xlsx.pdf",
        category="office_libreoffice",
        producer_label="LibreOffice Calc (headless export from synthetic .xlsx)",
        description=(
            "LibreOffice-produced PDF exported from an openpyxl workbook "
            "containing JA/EN/ZH-Hans/ZH-Hant/KO text, numeric cells, and a grid."
        ),
        expects_cjk_fallback=False,
        commit_eligible=True,
        max_bytes=DEFAULT_MAX_COMMIT_BYTES,
        page_count=1,
        reference_tolerance="embedded",
        fidelity=True,
        expected_fonts=(
            FontExpectation(
                name_pattern=r"^[A-Z]{6}\+NotoSansCJK",
                emb=True,
                sub=True,
                vertical=False,
            ),
        ),
        forbid_non_embedded=True,
    ),
    # ------------------------------------------------------------------
    # 5. Chromium print-to-PDF (Playwright)
    # ------------------------------------------------------------------
    FixtureSpec(
        id="chromium_html_cjk",
        file="chromium_html_cjk.pdf",
        category="chromium_html",
        producer_label="Chromium Print-to-PDF (Playwright)",
        description=(
            "HTML page with JA/EN/ZH-Hans/ZH-Hant/KO sections, coloured banner, "
            "and table printed to PDF via Playwright Chromium."
        ),
        expects_cjk_fallback=False,
        commit_eligible=True,
        max_bytes=512 * 1024,  # five CJK subsets from Chromium
        page_count=1,
        reference_tolerance="embedded",
        fidelity=True,
        expected_fonts=(
            FontExpectation(
                name_pattern=r"^[A-Z]{6}\+NotoSansCJK",
                emb=True,
                sub=True,
                vertical=False,
            ),
        ),
        forbid_non_embedded=True,
    ),
)

FIXTURE_BY_ID: dict[str, FixtureSpec] = {spec.id: spec for spec in FIXTURES}
CATEGORIES: tuple[str, ...] = (
    "reportlab_cid",
    "embedded_subset",
    "embedded_full",
    "latex",
    "office_libreoffice",
    "chromium_html",
)
