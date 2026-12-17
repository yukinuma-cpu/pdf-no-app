"""Embedded CJK fixtures: subset-embedded (PangoCairo) and full-embedded (CFF Type0).

Why two generators instead of ReportLab TTFont:
- Ubuntu's ``fonts-noto-cjk`` package ships CFF-based OpenType Collections
  (``.ttc``), and the bundled OFL font ``app/rust/assets/fonts/NotoSansJP-Regular.otf``
  is also CFF-based (``OTTO``). ReportLab's ``TTFont`` only supports TrueType
  (``glyf``) fonts.
- ``embedded_subset_cjk.pdf`` uses Pango + Cairo (``PangoCairo`` PDFSurface)
  with Ubuntu's OFL ``fonts-noto-cjk`` to produce standard ``ABCDEF+`` subset-
  embedded CFF fonts covering JA (Sans + Serif), ZH-Hans, ZH-Hant, KO, and EN,
  while recording exact layout bounding boxes for named regions.
- ``embedded_full_ja.pdf`` embeds the complete, un-subsetted CFF table of
  OFL ``NotoSansJP-Regular.otf`` via ``/FontFile3 << /Subtype /CIDFontType0C >>``
  with no ``ABCDEF+`` subset prefix (``emb=yes, sub=no``).
"""

from __future__ import annotations

import zlib
from pathlib import Path
from typing import Any

from . import pdf_rect_to_norm_bbox, topleft_rect_to_norm_bbox

PAGE_W = 595.28
PAGE_H = 841.89
WHITE_RGB = [255, 255, 255]

REPO_ROOT = Path(__file__).resolve().parents[4]
DEFAULT_FULL_OTF = REPO_ROOT / "app/rust/assets/fonts/NotoSansJP-Regular.otf"


def generate_embedded_subset_cjk(out_dir: Path) -> dict[str, list[dict[str, Any]]]:
    """Generate ``embedded_subset_cjk.pdf`` via PangoCairo using fonts-noto-cjk."""
    import cairo  # type: ignore[import-not-found]
    import gi  # type: ignore[import-not-found]

    gi.require_version("Pango", "1.0")
    gi.require_version("PangoCairo", "1.0")
    from gi.repository import Pango, PangoCairo  # type: ignore[import-not-found]

    out_path = out_dir / "embedded_subset_cjk.pdf"
    surface = cairo.PDFSurface(str(out_path), PAGE_W, PAGE_H)
    surface.restrict_to_version(cairo.PDFVersion.VERSION_1_5)
    ctx = cairo.Context(surface)

    # Paint crisp white page background
    ctx.set_source_rgb(1.0, 1.0, 1.0)
    ctx.paint()

    blocks = [
        (
            "title_en",
            "en",
            "Noto Sans CJK JP",
            "Noto Sans CJK JP Bold 17",
            "Subset-Embedded OFL Noto CJK Corpus (JA / ZH-Hans / ZH-Hant / KO / EN)",
        ),
        (
            "ja_sans",
            "ja",
            "Noto Sans CJK JP",
            "Noto Sans CJK JP 13",
            "日本語（ゴシック・サブセット埋め込み）：\n"
            "合成テキストによる描画確認。漢字・ひらがな・カタカナ・約物「」、。を表示します。",
        ),
        (
            "ja_serif",
            "ja",
            "Noto Serif CJK JP",
            "Noto Serif CJK JP 13",
            "日本語（明朝・サブセット埋め込み）：\n"
            "細線の多い漢字（鬱・薔薇・図書館・構造解析）でも輪郭が鮮明に描画されること。",
        ),
        (
            "zh_hans",
            "zh-Hans",
            "Noto Sans CJK SC",
            "Noto Sans CJK SC 13",
            "简体中文（子集嵌入 Noto Sans CJK SC）：\n"
            "本段为项目合成测试文本，验证简体中文字符、标点与数字 0123456789 的正确显示。",
        ),
        (
            "zh_hant",
            "zh-Hant",
            "Noto Sans CJK TC",
            "Noto Sans CJK TC 13",
            "繁體中文（子集嵌入 Noto Sans CJK TC）：\n"
            "本段為專案合成測試文字，驗證繁體中文檔案檢視、縮放捲動與字型算繪品質。",
        ),
        (
            "ko_sans",
            "ko",
            "Noto Sans CJK KR",
            "Noto Sans CJK KR 13",
            "한국어 (서브셋 임베딩 Noto Sans CJK KR):\n"
            "프로젝트 합성 테스트 텍스트입니다. 한글 자모 조합과 문장 부호가 선명하게 표시됩니다.",
        ),
        (
            "en_control",
            "en",
            "Noto Sans CJK JP",
            "Noto Sans CJK JP 12",
            "English control block: Pack my box with five dozen liquor jugs. 0123456789.",
        ),
    ]

    regions: list[dict[str, Any]] = []
    margin_x = 48.0
    max_width = PAGE_W - 2 * margin_x
    cursor_y = 52.0

    for name, script, font_label, pango_desc, text in blocks:
        layout = PangoCairo.create_layout(ctx)
        layout.set_font_description(Pango.FontDescription.from_string(pango_desc))
        layout.set_width(int(max_width * Pango.SCALE))
        layout.set_wrap(Pango.WrapMode.WORD_CHAR)
        layout.set_spacing(int(5 * Pango.SCALE))
        layout.set_text(text, -1)

        _, logical = layout.get_extents()
        width_pt = logical.width / Pango.SCALE
        height_pt = logical.height / Pango.SCALE

        ctx.set_source_rgb(0.06, 0.08, 0.12)
        ctx.move_to(margin_x, cursor_y)
        PangoCairo.show_layout(ctx, layout)

        regions.append(
            {
                "name": name,
                "script": script,
                "font": font_label,
                "bbox": topleft_rect_to_norm_bbox(
                    margin_x - 4.0,
                    cursor_y - 3.0,
                    margin_x + width_pt + 6.0,
                    cursor_y + height_pt + 4.0,
                    PAGE_W,
                    PAGE_H,
                ),
                "background_rgb": WHITE_RGB,
            }
        )
        cursor_y += height_pt + 28.0

    surface.show_page()
    surface.finish()
    return {"embedded_subset_cjk": [{"page_number": 1, "regions": regions}]}


def _build_tounicode_cmap(cid_to_char: dict[int, str]) -> bytes:
    """Build a standard PDF ToUnicode CMap stream mapping CID -> UTF-16BE."""
    entries = sorted(cid_to_char.items())
    lines = [
        "/CIDInit /ProcSet findresource begin",
        "12 dict begin",
        "begincmap",
        "/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def",
        "/CMapName /Adobe-Identity-UCS def",
        "/CMapType 2 def",
        "1 begincodespacerange",
        "<0000> <FFFF>",
        "endcodespacerange",
    ]
    # Emit bfchar chunks of at most 100 entries (PDF spec limit).
    for start in range(0, len(entries), 100):
        chunk = entries[start : start + 100]
        lines.append(f"{len(chunk)} beginbfchar")
        for cid, ch in chunk:
            utf16_hex = ch.encode("utf-16-be").hex().upper()
            lines.append(f"<{cid:04X}> <{utf16_hex}>")
        lines.append("endbfchar")
    lines.extend(
        [
            "endcmap",
            "CMapName currentdict /CMap defineresource pop",
            "end",
            "end",
        ]
    )
    return ("\n".join(lines) + "\n").encode("ascii")


def _encode_pdf_stream(dictionary: bytes, payload: bytes, compress: bool = True) -> bytes:
    if compress:
        body = zlib.compress(payload, 9)
        header = dictionary + f" /Filter /FlateDecode /Length {len(body)}".encode("ascii")
    else:
        body = payload
        header = dictionary + f" /Length {len(body)}".encode("ascii")
    return b"<< " + header + b" >>\nstream\n" + body + b"\nendstream"


def _glyph_name_to_cid(glyph_name: str) -> int:
    if glyph_name == ".notdef":
        return 0
    if glyph_name.startswith("cid") and glyph_name[3:].isdigit():
        return int(glyph_name[3:])
    raise ValueError(f"Expected CID-keyed CFF glyph name 'cidNNNNN', got {glyph_name!r}")


def generate_embedded_full_ja(
    out_dir: Path,
    otf_path: Path | None = None,
) -> dict[str, list[dict[str, Any]]]:
    """Generate ``embedded_full_ja.pdf`` embedding the full un-subsetted CFF table."""
    from fontTools.ttLib import TTFont  # type: ignore[import-not-found]

    source_otf = otf_path or DEFAULT_FULL_OTF
    if not source_otf.is_file():
        raise FileNotFoundError(f"Full CFF OTF font not found: {source_otf}")

    tt = TTFont(str(source_otf))
    try:
        if "CFF " not in tt:
            raise ValueError(f"Expected CFF OpenType font at {source_otf}")
        cff_table = tt["CFF "].cff
        top_dict = cff_table[0]
        if not hasattr(top_dict, "ROS"):
            raise ValueError(f"Expected CID-keyed CFF font at {source_otf}")
        font_name = cff_table.fontNames[0]
        cff_bytes = tt.getTableData("CFF ")

        cmap = tt.getBestCmap()
        hmtx = tt["hmtx"]
        head = tt["head"]
        hhea = tt["hhea"]
        upem = float(head.unitsPerEm)
        scale = 1000.0 / upem

        bbox = [
            round(head.xMin * scale),
            round(head.yMin * scale),
            round(head.xMax * scale),
            round(head.yMax * scale),
        ]
        ascent = round(hhea.ascent * scale)
        descent = round(hhea.descent * scale)
        cap_height = round(getattr(tt["OS/2"], "sCapHeight", hhea.ascent * 0.75) * scale)

        blocks = [
            (
                "ja_title",
                "ja",
                20.0,
                54.0,
                760.0,
                28.0,
                ["完全埋め込み日本語フォント試験（NotoSansJP-Regular）"],
            ),
            (
                "ja_body_1",
                "ja",
                13.0,
                54.0,
                706.0,
                22.0,
                [
                    "本ファイルはサブセット化を行わず、OFL ライセンスの NotoSansJP-Regular.otf の",
                    "CFF テーブル全体を Type0 / CIDFontType0C として埋め込んだ合成文書です。",
                    "フォント名に ABCDEF+ 接頭辞が付かず、emb=yes・sub=no であることを検証します。",
                ],
            ),
            (
                "ja_body_2",
                "ja",
                13.0,
                54.0,
                614.0,
                22.0,
                [
                    "漢字・ひらがな・カタカナ・記号の確認：東京・大阪・京都・札幌・那覇。",
                    "図書館・構造解析・閲覧画面・注釈保存・安全書き込み・回帰試験（2026）。",
                ],
            ),
            (
                "en_body",
                "en",
                13.0,
                54.0,
                536.0,
                20.0,
                [
                    "English text rendered from the same full-embedded NotoSansJP-Regular CFF font.",
                    "Numbers and punctuation: 0123456789, [A-Z], {a-z}, (alpha + beta = gamma).",
                ],
            ),
        ]

        cid_to_char: dict[int, str] = {}
        cid_to_width: dict[int, int] = {}
        content_ops: list[str] = ["0.05 0.05 0.05 rg"]
        regions: list[dict[str, Any]] = []

        for region_name, script, size, x, y_start, leading, lines in blocks:
            max_width_pt = 0.0
            y = y_start
            for line in lines:
                hex_parts: list[str] = []
                line_w_1000 = 0
                for ch in line:
                    gname = cmap.get(ord(ch))
                    if gname is None:
                        raise ValueError(f"Character U+{ord(ch):04X} ({ch!r}) missing in {source_otf}")
                    cid = _glyph_name_to_cid(gname)
                    width_1000 = round(hmtx[gname][0] * scale)
                    cid_to_char[cid] = ch
                    cid_to_width[cid] = width_1000
                    hex_parts.append(f"{cid:04X}")
                    line_w_1000 += width_1000
                line_w_pt = line_w_1000 * size / 1000.0
                if line_w_pt > max_width_pt:
                    max_width_pt = line_w_pt
                hex_str = "".join(hex_parts)
                content_ops.append(f"BT /F1 {size:.2f} Tf 1 0 0 1 {x:.2f} {y:.2f} Tm <{hex_str}> Tj ET")
                y -= leading

            y_top = y_start + size * 1.15
            y_bottom = y_start - (len(lines) - 1) * leading - size * 0.40
            regions.append(
                {
                    "name": region_name,
                    "script": script,
                    "font": font_name,
                    "bbox": pdf_rect_to_norm_bbox(
                        max(0.0, x - 4.0),
                        y_bottom,
                        min(PAGE_W, x + max_width_pt + 8.0),
                        y_top,
                        PAGE_W,
                        PAGE_H,
                    ),
                    "background_rgb": WHITE_RGB,
                }
            )
    finally:
        tt.close()

    # Build /W array: [ cid [w] cid [w] ... ]
    w_entries = " ".join(f"{cid} [{w}]" for cid, w in sorted(cid_to_width.items()))
    content_bytes = ("\n".join(content_ops) + "\n").encode("ascii")
    tounicode_bytes = _build_tounicode_cmap(cid_to_char)

    # Assemble deterministic PDF 1.6 objects
    # 1: Catalog
    # 2: Pages
    # 3: Page
    # 4: Contents stream
    # 5: Type0 Font
    # 6: CIDFontType0 descendant
    # 7: FontDescriptor
    # 8: FontFile3 (/CIDFontType0C) full CFF stream
    # 9: ToUnicode CMap stream
    objects: list[bytes] = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
        (
            f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {PAGE_W:.2f} {PAGE_H:.2f}] "
            f"/Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>"
        ).encode("ascii"),
        _encode_pdf_stream(b"", content_bytes, compress=True),
        (
            f"<< /Type /Font /Subtype /Type0 /BaseFont /{font_name} "
            f"/Encoding /Identity-H /DescendantFonts [6 0 R] /ToUnicode 9 0 R >>"
        ).encode("ascii"),
        (
            f"<< /Type /Font /Subtype /CIDFontType0 /BaseFont /{font_name} "
            f"/CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> "
            f"/FontDescriptor 7 0 R /DW 1000 /W [{w_entries}] >>"
        ).encode("ascii"),
        (
            f"<< /Type /FontDescriptor /FontName /{font_name} /Flags 4 "
            f"/FontBBox [{bbox[0]} {bbox[1]} {bbox[2]} {bbox[3]}] "
            f"/ItalicAngle 0 /Ascent {ascent} /Descent {descent} "
            f"/CapHeight {cap_height} /StemV 80 /FontFile3 8 0 R >>"
        ).encode("ascii"),
        _encode_pdf_stream(b"/Subtype /CIDFontType0C", cff_bytes, compress=True),
        _encode_pdf_stream(b"", tounicode_bytes, compress=True),
    ]

    pdf = bytearray(b"%PDF-1.6\n%\xe2\xe3\xcf\xd3\n")
    offsets = [0]
    for obj_num, body in enumerate(objects, start=1):
        offsets.append(len(pdf))
        pdf.extend(f"{obj_num} 0 obj\n".encode("ascii"))
        pdf.extend(body)
        pdf.extend(b"\nendobj\n")
    xref_pos = len(pdf)
    pdf.extend(f"xref\n0 {len(offsets)}\n0000000000 65535 f \n".encode("ascii"))
    for offset in offsets[1:]:
        pdf.extend(f"{offset:010d} 00000 n \n".encode("ascii"))
    pdf.extend(
        (
            f"trailer\n<< /Size {len(offsets)} /Root 1 0 R >>\n"
            f"startxref\n{xref_pos}\n%%EOF\n"
        ).encode("ascii")
    )

    out_path = out_dir / "embedded_full_ja.pdf"
    out_path.write_bytes(bytes(pdf))
    return {"embedded_full_ja": [{"page_number": 1, "regions": regions}]}
