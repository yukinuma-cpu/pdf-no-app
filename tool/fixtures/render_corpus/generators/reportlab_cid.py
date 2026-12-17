"""ReportLab non-embedded CID font fixtures (Issue #262).

Generates six deterministic, synthetic PDFs covering:
1. cid_ja_report.pdf       - Mirrors the reported real-device bug: HeiseiKakuGo-W5 +
                             Helvetica, coloured background bands, and an embedded
                             raster image of a mathematical formula.
2. cid_ja_mincho_gothic.pdf - Japanese HeiseiKakuGo-W5 & HeiseiMin-W3 + Helvetica/Times.
3. cid_ja_vertical.pdf     - Vertical Japanese (UniJIS-UCS2-V) + Latin header.
4. cid_zh_hans.pdf         - Simplified Chinese STSong-Light (UniGB-UCS2-H) + Latin.
5. cid_zh_hant.pdf         - Traditional Chinese MSung-Light (UniCNS-UCS2-H) + Latin.
6. cid_ko.pdf              - Korean HYSMyeongJo-Medium & HYGothic-Medium (UniKS-UCS2-H) + Latin.

Every fixture uses project-authored synthetic text and records exact normalized
named regions so the reference renderer and Dart comparator can verify each
script/line independently.
"""

from __future__ import annotations

import io
from pathlib import Path
from typing import Any

from PIL import Image, ImageDraw
from reportlab.lib.pagesizes import A4
from reportlab.lib.utils import ImageReader
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase._cidfontdata import widthsByUnichar
from reportlab.pdfbase.cidfonts import CIDFont, UnicodeCIDFont
from reportlab.pdfgen import canvas

from . import pdf_rect_to_norm_bbox

PAGE_W, PAGE_H = A4  # 595.27559 x 841.88976 pt
WHITE_RGB = [255, 255, 255]


class ExplicitUnicodeCIDFont(UnicodeCIDFont):
    """UnicodeCIDFont subclass that supports explicit encoding and alias names.

    Workaround for two ReportLab quirks:
    1. ReportLab's defaultUnicodeEncodings maps MSung-Light to UniGB-UCS2-H
       instead of UniCNS-UCS2-H.
    2. UnicodeCIDFont hardcodes ``self.fontName = face``, preventing horizontal
       and vertical variants of the same face from coexisting in pdfmetrics.
    """

    def __init__(self, face: str, encoding: str, alias: str | None = None) -> None:
        CIDFont.__init__(self, face, encoding)
        self.name = self.fontName = alias or face
        self.vertical = encoding.endswith("-V")
        self.isHalfWidth = "-HW-" in encoding
        self.unicodeWidths = widthsByUnichar[face]


_REGISTERED = False


def _register_cid_fonts() -> None:
    global _REGISTERED
    if _REGISTERED:
        return
    entries = (
        ("HeiseiKakuGo-W5", "UniJIS-UCS2-H", "HeiseiKakuGo-W5"),
        ("HeiseiMin-W3", "UniJIS-UCS2-H", "HeiseiMin-W3"),
        ("HeiseiKakuGo-W5", "UniJIS-UCS2-V", "HeiseiKakuGo-W5-V"),
        ("HeiseiMin-W3", "UniJIS-UCS2-V", "HeiseiMin-W3-V"),
        ("STSong-Light", "UniGB-UCS2-H", "STSong-Light"),
        ("MSung-Light", "UniCNS-UCS2-H", "MSung-Light"),
        ("HYSMyeongJo-Medium", "UniKS-UCS2-H", "HYSMyeongJo-Medium"),
        ("HYGothic-Medium", "UniKS-UCS2-H", "HYGothic-Medium"),
    )
    for face, encoding, alias in entries:
        pdfmetrics.registerFont(ExplicitUnicodeCIDFont(face, encoding, alias))
    _REGISTERED = True


def _make_formula_raster_png() -> bytes:
    """Synthesize a crisp raster PNG depicting a framed mathematical formula.

    Drawn purely with Pillow geometric primitives so it requires zero external
    system fonts and is byte-for-byte deterministic across OSes.
    Depicts:  f(x) = [integral] (a + b) / c  (stylized equation graphic)
    """
    w, h = 640, 180
    img = Image.new("RGB", (w, h), (248, 250, 252))
    draw = ImageDraw.Draw(img)

    # Outer border
    draw.rectangle([4, 4, w - 5, h - 5], outline=(30, 58, 138), width=4)
    # Subtle inner accent bar on left
    draw.rectangle([4, 4, 18, h - 5], fill=(37, 99, 235))

    ink = (15, 23, 42)
    accent = (30, 64, 175)

    # Stylized "E" on the left
    draw.line([(52, 50), (52, 130)], fill=ink, width=8)
    draw.line([(52, 50), (96, 50)], fill=ink, width=8)
    draw.line([(52, 90), (88, 90)], fill=ink, width=8)
    draw.line([(52, 130), (96, 130)], fill=ink, width=8)

    # "=" sign
    draw.line([(125, 78), (168, 78)], fill=ink, width=7)
    draw.line([(125, 102), (168, 102)], fill=ink, width=7)

    # Stylized integral symbol
    draw.arc([198, 26, 236, 66], start=180, end=350, fill=accent, width=7)
    draw.line([(212, 46), (206, 134)], fill=accent, width=7)
    draw.arc([172, 114, 210, 154], start=0, end=170, fill=accent, width=7)

    # Fraction bar
    draw.line([(258, 92), (478, 92)], fill=ink, width=6)

    # Numerator: stylized "A + B"
    # "A"
    draw.line([(285, 76), (305, 34), (325, 76)], fill=ink, width=6)
    draw.line([(292, 60), (318, 60)], fill=ink, width=5)
    # "+"
    draw.line([(352, 55), (384, 55)], fill=accent, width=6)
    draw.line([(368, 39), (368, 71)], fill=accent, width=6)
    # "B" (rectangular stylized glyph)
    draw.line([(412, 34), (412, 76)], fill=ink, width=6)
    draw.arc([400, 34, 446, 56], start=270, end=90, fill=ink, width=6)
    draw.arc([400, 54, 448, 76], start=270, end=90, fill=ink, width=6)

    # Denominator: stylized square-root + "2" + curve
    draw.line([(300, 128), (312, 146), (332, 106), (438, 106)], fill=accent, width=6)
    draw.ellipse([348, 116, 382, 150], outline=ink, width=6)
    draw.line([(398, 118), (424, 148)], fill=ink, width=6)
    draw.line([(424, 118), (398, 148)], fill=ink, width=6)

    # Right-hand plotted wave (visual formula diagram)
    points = []
    for i in range(110):
        px = 505 + i
        py = int(92 + 34 * (1 if (i // 14) % 2 == 0 else -1) * ((i % 14) / 14.0 - 0.5) * 2)
        points.append((px, py))
    draw.line(points, fill=(180, 83, 9), width=5)
    draw.line([(500, 92), (620, 92)], fill=(100, 116, 139), width=2)

    buf = io.BytesIO()
    img.save(buf, format="PNG", optimize=True)
    return buf.getvalue()


def _text_region(
    name: str,
    script: str,
    font_display: str,
    x: float,
    y_baseline: float,
    width_pt: float,
    font_size: float,
    background_rgb: list[int] | None = None,
    lines: int = 1,
    leading: float | None = None,
) -> dict[str, Any]:
    """Compute a padded region covering one or more horizontal text lines."""
    step = leading if leading is not None else font_size * 1.45
    y_top = y_baseline + font_size * 1.15
    y_bottom = y_baseline - (lines - 1) * step - font_size * 0.40
    x0 = max(0.0, x - 4.0)
    x1 = min(PAGE_W, x + width_pt + 8.0)
    return {
        "name": name,
        "script": script,
        "font": font_display,
        "bbox": pdf_rect_to_norm_bbox(x0, y_bottom, x1, y_top, PAGE_W, PAGE_H),
        "background_rgb": background_rgb or WHITE_RGB,
    }


def _draw_lines(
    c: canvas.Canvas,
    font_alias: str,
    font_size: float,
    x: float,
    y_start: float,
    lines: list[str],
    leading: float,
) -> float:
    c.setFont(font_alias, font_size)
    y = y_start
    max_w = 0.0
    for line in lines:
        c.drawString(x, y, line)
        w = pdfmetrics.stringWidth(line, font_alias, font_size)
        if w > max_w:
            max_w = w
        y -= leading
    return max_w


def _build_cid_ja_report(out_path: Path) -> list[dict[str, Any]]:
    """Mirror the reported real-device bug: HeiseiKakuGo-W5 + Helvetica + bands + raster."""
    regions: list[dict[str, Any]] = []
    c = canvas.Canvas(str(out_path), pagesize=A4, invariant=1)
    c.setTitle("Render Regression Fixture: ReportLab Japanese Report")

    # 1. Coloured header band (#DCE8F8)
    band_rgb = [220, 232, 248]
    band_x0, band_y0, band_w, band_h = 36.0, 708.0, PAGE_W - 72.0, 96.0
    c.setFillColorRGB(band_rgb[0] / 255.0, band_rgb[1] / 255.0, band_rgb[2] / 255.0)
    c.rect(band_x0, band_y0, band_w, band_h, stroke=0, fill=1)
    regions.append(
        {
            "name": "header_band_bg",
            "script": "graphic",
            "font": None,
            "bbox": pdf_rect_to_norm_bbox(
                band_x0, band_y0, band_x0 + band_w, band_y0 + band_h, PAGE_W, PAGE_H
            ),
            "background_rgb": WHITE_RGB,
        }
    )

    # Title in HeiseiKakuGo-W5 on coloured band
    c.setFillColorRGB(0.07, 0.09, 0.15)
    title_text = "描画回帰テスト報告書：非埋め込み日本語フォント"
    title_w = _draw_lines(c, "HeiseiKakuGo-W5", 20, 54.0, 766.0, [title_text], 26.0)
    regions.append(
        _text_region(
            "title_ja",
            "ja",
            "HeiseiKakuGo-W5",
            54.0,
            766.0,
            title_w,
            20.0,
            background_rgb=band_rgb,
        )
    )

    # Latin subtitle on coloured band
    sub_text = "Render Correctness Regression Fixture - ReportLab HeiseiKakuGo-W5 + Helvetica"
    sub_w = _draw_lines(c, "Helvetica", 11, 54.0, 732.0, [sub_text], 16.0)
    regions.append(
        _text_region(
            "subtitle_latin",
            "en",
            "Helvetica",
            54.0,
            732.0,
            sub_w,
            11.0,
            background_rgb=band_rgb,
        )
    )

    # 2. Section heading in Japanese
    c.setFillColorRGB(0.10, 0.24, 0.52)
    h1_text = "1. 概要と検証対象（平成角ゴシック・非埋め込み）"
    h1_w = _draw_lines(c, "HeiseiKakuGo-W5", 15, 54.0, 666.0, [h1_text], 22.0)
    regions.append(_text_region("heading_ja_1", "ja", "HeiseiKakuGo-W5", 54.0, 666.0, h1_w, 15.0))

    # 3. Japanese body paragraph 1
    c.setFillColorRGB(0.05, 0.05, 0.05)
    body1 = [
        "本文はプロジェクト独自の合成テキストであり、外部文書を含みません。",
        "非埋め込みの CID フォント（HeiseiKakuGo-W5 / UniJIS-UCS2-H）が",
        "Android および iOS の端末上で代替フォントへ正しくフォールバックし、",
        "日本語の漢字・ひらがな・カタカナが空白にならず描画されることを確認します。",
    ]
    b1_w = _draw_lines(c, "HeiseiKakuGo-W5", 12, 54.0, 632.0, body1, 20.0)
    regions.append(
        _text_region(
            "body_ja_1",
            "ja",
            "HeiseiKakuGo-W5",
            54.0,
            632.0,
            b1_w,
            12.0,
            lines=len(body1),
            leading=20.0,
        )
    )

    # 4. Latin body paragraph (must render even before CJK fix)
    latin_body = [
        "English control text rendered in built-in Type1 Helvetica.",
        "Numbers and symbols: 0123456789, alpha + beta = gamma (2026-12).",
    ]
    lb_w = _draw_lines(c, "Helvetica", 12, 54.0, 536.0, latin_body, 18.0)
    regions.append(
        _text_region(
            "body_latin",
            "en",
            "Helvetica",
            54.0,
            536.0,
            lb_w,
            12.0,
            lines=len(latin_body),
            leading=18.0,
        )
    )

    # 5. Section heading 2 + embedded raster image of formula
    c.setFillColorRGB(0.10, 0.24, 0.52)
    h2_text = "2. 数式ラスタ画像の埋め込み確認"
    h2_w = _draw_lines(c, "HeiseiKakuGo-W5", 15, 54.0, 474.0, [h2_text], 22.0)
    regions.append(_text_region("heading_ja_2", "ja", "HeiseiKakuGo-W5", 54.0, 474.0, h2_w, 15.0))

    formula_bytes = _make_formula_raster_png()
    img_x, img_y, img_w, img_h = 54.0, 324.0, 420.0, 118.0
    c.drawImage(ImageReader(io.BytesIO(formula_bytes)), img_x, img_y, width=img_w, height=img_h)
    regions.append(
        {
            "name": "formula_image",
            "script": "graphic",
            "font": None,
            "bbox": pdf_rect_to_norm_bbox(
                img_x, img_y, img_x + img_w, img_y + img_h, PAGE_W, PAGE_H
            ),
            "background_rgb": WHITE_RGB,
        }
    )

    # 6. Coloured callout band (#FEF3C7) with Japanese text inside
    callout_rgb = [254, 243, 199]
    cb_x0, cb_y0, cb_w, cb_h = 54.0, 210.0, PAGE_W - 108.0, 82.0
    c.setFillColorRGB(callout_rgb[0] / 255.0, callout_rgb[1] / 255.0, callout_rgb[2] / 255.0)
    c.rect(cb_x0, cb_y0, cb_w, cb_h, stroke=0, fill=1)
    regions.append(
        {
            "name": "callout_band_bg",
            "script": "graphic",
            "font": None,
            "bbox": pdf_rect_to_norm_bbox(
                cb_x0, cb_y0, cb_x0 + cb_w, cb_y0 + cb_h, PAGE_W, PAGE_H
            ),
            "background_rgb": WHITE_RGB,
        }
    )

    c.setFillColorRGB(0.12, 0.10, 0.05)
    callout_lines = [
        "注意：色付き背景帯の上にある日本語文字も欠落してはならない。",
        "文字が白抜けしても背景帯だけでは合格しないことを領域比較で検証する。",
    ]
    co_w = _draw_lines(c, "HeiseiKakuGo-W5", 12, 68.0, 260.0, callout_lines, 22.0)
    regions.append(
        _text_region(
            "callout_ja",
            "ja",
            "HeiseiKakuGo-W5",
            68.0,
            260.0,
            co_w,
            12.0,
            background_rgb=callout_rgb,
            lines=len(callout_lines),
            leading=22.0,
        )
    )

    # 7. Footer Japanese body line on white paper
    c.setFillColorRGB(0.05, 0.05, 0.05)
    footer_ja = "検証完了条件：全タイルおよび全スクリプト領域で参照インク比が基準以上。"
    fj_w = _draw_lines(c, "HeiseiKakuGo-W5", 12, 54.0, 146.0, [footer_ja], 18.0)
    regions.append(_text_region("body_ja_footer", "ja", "HeiseiKakuGo-W5", 54.0, 146.0, fj_w, 12.0))

    c.showPage()
    c.save()
    return regions


def _build_cid_ja_mincho_gothic(out_path: Path) -> list[dict[str, Any]]:
    regions: list[dict[str, Any]] = []
    c = canvas.Canvas(str(out_path), pagesize=A4, invariant=1)
    c.setTitle("Render Regression Fixture: Japanese Mincho and Gothic CID")
    c.setFillColorRGB(0.05, 0.05, 0.05)

    t1 = "日本語ゴシック見出し（HeiseiKakuGo-W5 / UniJIS-UCS2-H）"
    w = _draw_lines(c, "HeiseiKakuGo-W5", 16, 54.0, 760.0, [t1], 22.0)
    regions.append(_text_region("ja_gothic_heading", "ja", "HeiseiKakuGo-W5", 54.0, 760.0, w, 16.0))

    g_lines = [
        "吾輩は合成文書である。表題・本文・記号「」、。・（）を描画する。",
        "春夏秋冬、東京・大阪・札幌・福岡、漢字と仮名の視認性を確認する。",
    ]
    w = _draw_lines(c, "HeiseiKakuGo-W5", 13, 54.0, 718.0, g_lines, 22.0)
    regions.append(
        _text_region("ja_gothic_body", "ja", "HeiseiKakuGo-W5", 54.0, 718.0, w, 13.0, lines=2, leading=22.0)
    )

    t2 = "日本語明朝見出し（HeiseiMin-W3 / UniJIS-UCS2-H）"
    w = _draw_lines(c, "HeiseiMin-W3", 16, 54.0, 624.0, [t2], 22.0)
    regions.append(_text_region("ja_mincho_heading", "ja", "HeiseiMin-W3", 54.0, 624.0, w, 16.0))

    m_lines = [
        "明朝体の非埋め込み CID フォントでも同様に文字が描画される必要がある。",
        "細線や払いの多い漢字：鬱・薔薇・会議・図書館・構造解析・確認済。",
    ]
    w = _draw_lines(c, "HeiseiMin-W3", 13, 54.0, 582.0, m_lines, 22.0)
    regions.append(
        _text_region("ja_mincho_body", "ja", "HeiseiMin-W3", 54.0, 582.0, w, 13.0, lines=2, leading=22.0)
    )

    h_text = "Helvetica Latin Control: The quick brown fox jumps over 123 lazy dogs."
    w = _draw_lines(c, "Helvetica", 13, 54.0, 480.0, [h_text], 20.0)
    regions.append(_text_region("latin_helvetica", "en", "Helvetica", 54.0, 480.0, w, 13.0))

    tr_text = "Times-Roman Latin Control: Typography and serif metrics verification (2026)."
    w = _draw_lines(c, "Times-Roman", 13, 54.0, 434.0, [tr_text], 20.0)
    regions.append(_text_region("latin_times", "en", "Times-Roman", 54.0, 434.0, w, 13.0))

    c.showPage()
    c.save()
    return regions


def _build_cid_ja_vertical(out_path: Path) -> list[dict[str, Any]]:
    regions: list[dict[str, Any]] = []
    c = canvas.Canvas(str(out_path), pagesize=A4, invariant=1)
    c.setTitle("Render Regression Fixture: Japanese Vertical CID")
    c.setFillColorRGB(0.05, 0.05, 0.05)

    header = "Vertical Japanese CID Test (UniJIS-UCS2-V: HeiseiMin-W3 & HeiseiKakuGo-W5)"
    w = _draw_lines(c, "Helvetica", 12, 54.0, 790.0, [header], 18.0)
    regions.append(_text_region("latin_header", "en", "Helvetica", 54.0, 790.0, w, 12.0))

    columns = [
        ("ja_vertical_mincho_1", "HeiseiMin-W3-V", "HeiseiMin-W3", 470.0, 710.0, 18.0,
         "縦書き日本語の描画試験第一列、明朝体で表示確認。"),
        ("ja_vertical_mincho_2", "HeiseiMin-W3-V", "HeiseiMin-W3", 400.0, 710.0, 18.0,
         "非埋め込み縦組フォントでも文字が欠落しないこと。"),
        ("ja_vertical_gothic_1", "HeiseiKakuGo-W5-V", "HeiseiKakuGo-W5", 310.0, 710.0, 18.0,
         "角ゴシック縦書き第二列、漢字仮名混じり文を検証。"),
        ("ja_vertical_gothic_2", "HeiseiKakuGo-W5-V", "HeiseiKakuGo-W5", 240.0, 710.0, 18.0,
         "行頭から行末まで連続してインクが検出されること。"),
    ]
    for name, alias, display_font, x, y_top, size, text in columns:
        c.setFont(alias, size)
        c.drawString(x, y_top, text)
        x0 = x - size * 0.9
        x1 = x + size * 0.9
        y_bottom = y_top - (len(text) + 0.6) * size
        y_upper = y_top + size * 0.6
        regions.append(
            {
                "name": name,
                "script": "ja",
                "font": display_font,
                "bbox": pdf_rect_to_norm_bbox(x0, y_bottom, x1, y_upper, PAGE_W, PAGE_H),
                "background_rgb": WHITE_RGB,
            }
        )

    c.showPage()
    c.save()
    return regions


def _build_cid_zh_hans(out_path: Path) -> list[dict[str, Any]]:
    regions: list[dict[str, Any]] = []
    c = canvas.Canvas(str(out_path), pagesize=A4, invariant=1)
    c.setTitle("Render Regression Fixture: Simplified Chinese CID")
    c.setFillColorRGB(0.05, 0.05, 0.05)

    title = "简体中文非嵌入字体渲染回归测试（STSong-Light）"
    w = _draw_lines(c, "STSong-Light", 18, 54.0, 756.0, [title], 24.0)
    regions.append(_text_region("zh_hans_title", "zh-Hans", "STSong-Light", 54.0, 756.0, w, 18.0))

    body1 = [
        "本测试文档使用合成文本，验证未嵌入的简体中文 CID 字体",
        "（STSong-Light / UniGB-UCS2-H）能够正确回退并清晰显示。",
    ]
    w = _draw_lines(c, "STSong-Light", 13, 54.0, 704.0, body1, 22.0)
    regions.append(
        _text_region("zh_hans_body_1", "zh-Hans", "STSong-Light", 54.0, 704.0, w, 13.0, lines=2, leading=22.0)
    )

    body2 = [
        "常用汉字示例：文档管理、页面浏览、缩放平移、注释保存、字体回退。",
        "标点与数字：一二三四五六七八九十，。、（）《》！",
    ]
    w = _draw_lines(c, "STSong-Light", 13, 54.0, 626.0, body2, 22.0)
    regions.append(
        _text_region("zh_hans_body_2", "zh-Hans", "STSong-Light", 54.0, 626.0, w, 13.0, lines=2, leading=22.0)
    )

    h_text = "Helvetica Latin Control: Simplified Chinese STSong-Light (UniGB-UCS2-H)."
    w = _draw_lines(c, "Helvetica", 13, 54.0, 530.0, [h_text], 20.0)
    regions.append(_text_region("latin_helvetica", "en", "Helvetica", 54.0, 530.0, w, 13.0))

    t_text = "Times-Roman Latin Control: Side-by-side Latin serif verification line."
    w = _draw_lines(c, "Times-Roman", 13, 54.0, 486.0, [t_text], 20.0)
    regions.append(_text_region("latin_times", "en", "Times-Roman", 54.0, 486.0, w, 13.0))

    c.showPage()
    c.save()
    return regions


def _build_cid_zh_hant(out_path: Path) -> list[dict[str, Any]]:
    regions: list[dict[str, Any]] = []
    c = canvas.Canvas(str(out_path), pagesize=A4, invariant=1)
    c.setTitle("Render Regression Fixture: Traditional Chinese CID")
    c.setFillColorRGB(0.05, 0.05, 0.05)

    title = "繁體中文非嵌入字體算繪回歸測試（MSung-Light）"
    w = _draw_lines(c, "MSung-Light", 18, 54.0, 756.0, [title], 24.0)
    regions.append(_text_region("zh_hant_title", "zh-Hant", "MSung-Light", 54.0, 756.0, w, 18.0))

    body1 = [
        "本測試文件使用專案自製的合成文字，驗證未嵌入的繁體中文 CID 字體",
        "（MSung-Light / UniCNS-UCS2-H）能正確套用替代字型且不出現空白。",
    ]
    w = _draw_lines(c, "MSung-Light", 13, 54.0, 704.0, body1, 22.0)
    regions.append(
        _text_region("zh_hant_body_1", "zh-Hant", "MSung-Light", 54.0, 704.0, w, 13.0, lines=2, leading=22.0)
    )

    body2 = [
        "常用繁體字範例：檔案開啟、頁面檢視、縮放捲動、註解儲存、字型顯示。",
        "傳統漢字筆畫驗證：閱讀體驗、圖書館、台灣與香港地區常用字元。",
    ]
    w = _draw_lines(c, "MSung-Light", 13, 54.0, 626.0, body2, 22.0)
    regions.append(
        _text_region("zh_hant_body_2", "zh-Hant", "MSung-Light", 54.0, 626.0, w, 13.0, lines=2, leading=22.0)
    )

    h_text = "Helvetica Latin Control: Traditional Chinese MSung-Light (UniCNS-UCS2-H)."
    w = _draw_lines(c, "Helvetica", 13, 54.0, 530.0, [h_text], 20.0)
    regions.append(_text_region("latin_helvetica", "en", "Helvetica", 54.0, 530.0, w, 13.0))

    t_text = "Times-Roman Latin Control: Side-by-side Latin serif verification line."
    w = _draw_lines(c, "Times-Roman", 13, 54.0, 486.0, [t_text], 20.0)
    regions.append(_text_region("latin_times", "en", "Times-Roman", 54.0, 486.0, w, 13.0))

    c.showPage()
    c.save()
    return regions


def _build_cid_ko(out_path: Path) -> list[dict[str, Any]]:
    regions: list[dict[str, Any]] = []
    c = canvas.Canvas(str(out_path), pagesize=A4, invariant=1)
    c.setTitle("Render Regression Fixture: Korean CID")
    c.setFillColorRGB(0.05, 0.05, 0.05)

    t1 = "한국어 명조체 비임베딩 렌더링 테스트 (HYSMyeongJo-Medium)"
    w = _draw_lines(c, "HYSMyeongJo-Medium", 16, 54.0, 756.0, [t1], 24.0)
    regions.append(
        _text_region("ko_myeongjo_title", "ko", "HYSMyeongJo-Medium", 54.0, 756.0, w, 16.0)
    )

    b1 = [
        "이 문서는 프로젝트에서 직접 작성한 합성 테스트 텍스트입니다.",
        "비임베딩 한국어 CID 글꼴(UniKS-UCS2-H)이 정상적으로 대체되어 표시되는지 확인합니다.",
    ]
    w = _draw_lines(c, "HYSMyeongJo-Medium", 13, 54.0, 712.0, b1, 22.0)
    regions.append(
        _text_region(
            "ko_myeongjo_body", "ko", "HYSMyeongJo-Medium", 54.0, 712.0, w, 13.0, lines=2, leading=22.0
        )
    )

    t2 = "한국어 고딕체 비임베딩 렌더링 테스트 (HYGothic-Medium)"
    w = _draw_lines(c, "HYGothic-Medium", 16, 54.0, 624.0, [t2], 24.0)
    regions.append(
        _text_region("ko_gothic_heading", "ko", "HYGothic-Medium", 54.0, 624.0, w, 16.0)
    )

    b2 = [
        "한글 자모와 받침 조합 검증: 가나다라마바사 아자차카타파하.",
        "문서 보기, 페이지 이동, 확대 및 축소, 주석 저장, 글꼴 렌더링 점검.",
    ]
    w = _draw_lines(c, "HYGothic-Medium", 13, 54.0, 580.0, b2, 22.0)
    regions.append(
        _text_region(
            "ko_gothic_body", "ko", "HYGothic-Medium", 54.0, 580.0, w, 13.0, lines=2, leading=22.0
        )
    )

    h_text = "Helvetica Latin Control: Korean HYSMyeongJo-Medium & HYGothic-Medium."
    w = _draw_lines(c, "Helvetica", 13, 54.0, 482.0, [h_text], 20.0)
    regions.append(_text_region("latin_helvetica", "en", "Helvetica", 54.0, 482.0, w, 13.0))

    t_text = "Times-Roman Latin Control: Side-by-side Latin serif verification line."
    w = _draw_lines(c, "Times-Roman", 13, 54.0, 438.0, [t_text], 20.0)
    regions.append(_text_region("latin_times", "en", "Times-Roman", 54.0, 438.0, w, 13.0))

    c.showPage()
    c.save()
    return regions


def generate_reportlab_cid(out_dir: Path) -> dict[str, list[dict[str, Any]]]:
    """Generate all six ReportLab CID fixtures and return per-fixture page regions."""
    _register_cid_fonts()
    builders = {
        "cid_ja_report": _build_cid_ja_report,
        "cid_ja_mincho_gothic": _build_cid_ja_mincho_gothic,
        "cid_ja_vertical": _build_cid_ja_vertical,
        "cid_zh_hans": _build_cid_zh_hans,
        "cid_zh_hant": _build_cid_zh_hant,
        "cid_ko": _build_cid_ko,
    }
    regions_by_fixture: dict[str, list[dict[str, Any]]] = {}
    for fixture_id, builder in builders.items():
        pdf_path = out_dir / f"{fixture_id}.pdf"
        page1_regions = builder(pdf_path)
        regions_by_fixture[fixture_id] = [{"page_number": 1, "regions": page1_regions}]
    return regions_by_fixture
