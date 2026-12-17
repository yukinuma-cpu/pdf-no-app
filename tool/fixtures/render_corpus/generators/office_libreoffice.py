"""Office-style fixtures produced by LibreOffice headless export (.docx & .xlsx).

These fixtures are explicitly labelled as LibreOffice-produced. Real Microsoft
Word / Excel / Google Docs exports are tracked separately under
``tool/fixtures/render_corpus/external/``.
"""

from __future__ import annotations

import shutil
import subprocess
import tempfile
from pathlib import Path
from typing import Any


def _set_run_font(run: Any, font_name: str, size_pt: int, bold: bool = False) -> None:
    from docx.oxml import OxmlElement  # type: ignore[import-not-found]
    from docx.oxml.ns import qn  # type: ignore[import-not-found]
    from docx.shared import Pt  # type: ignore[import-not-found]

    run.font.name = font_name
    run.font.size = Pt(size_pt)
    run.bold = bold
    r_pr = run._r.get_or_add_rPr()
    r_fonts = r_pr.find(qn("w:rFonts"))
    if r_fonts is None:
        r_fonts = OxmlElement("w:rFonts")
        r_pr.insert(0, r_fonts)
    for attr in ("w:ascii", "w:hAnsi", "w:eastAsia", "w:cs"):
        r_fonts.set(qn(attr), font_name)


def build_synthetic_docx(docx_path: Path) -> None:
    """Create a synthetic .docx with JA/EN/ZH-Hans/ZH-Hant/KO text and a table."""
    from docx import Document  # type: ignore[import-not-found]
    from docx.oxml import OxmlElement  # type: ignore[import-not-found]
    from docx.oxml.ns import qn  # type: ignore[import-not-found]
    from docx.shared import Cm  # type: ignore[import-not-found]

    doc = Document()
    for section in doc.sections:
        section.top_margin = Cm(1.8)
        section.bottom_margin = Cm(1.8)
        section.left_margin = Cm(1.8)
        section.right_margin = Cm(1.8)

    p_title = doc.add_paragraph()
    _set_run_font(
        p_title.add_run("LibreOffice Writer Multilingual Fixture (JA / EN / ZH / KO)"),
        "Noto Sans CJK JP",
        16,
        bold=True,
    )

    samples = [
        (
            "Noto Sans CJK JP",
            "日本語：合成ドキュメントによる表組および多言語フォント埋め込みの描画検証です。"
            "漢字・ひらがな・カタカナ・数字 0123456789 を確認します。",
        ),
        (
            "Noto Sans CJK JP",
            "English: Synthetic Word-compatible document exported via LibreOffice headless "
            "with embedded OFL Noto Sans CJK fonts and structured table borders.",
        ),
        (
            "Noto Sans CJK SC",
            "简体中文：由 LibreOffice 无头导出生成的合成文档，验证简体中文字形与表格边框渲染。",
        ),
        (
            "Noto Sans CJK TC",
            "繁體中文：由 LibreOffice 無頭匯出產生的合成文件，驗證繁體中文字型與表格呈現品質。",
        ),
        (
            "Noto Sans CJK KR",
            "한국어: LibreOffice 헤드리스 변환으로 생성한 합성 문서이며 한글과 표 테두리를 검증합니다.",
        ),
    ]
    for font_name, text in samples:
        p = doc.add_paragraph()
        _set_run_font(p.add_run(text), font_name, 11)

    rows_data = [
        ("Script", "Font Family", "Sample Text", "Status"),
        ("JA", "Noto Sans CJK JP", "閲覧画面・注釈・安全保存", "Pass"),
        ("ZH-Hans", "Noto Sans CJK SC", "文档浏览・注释保存・字体嵌入", "Pass"),
        ("ZH-Hant", "Noto Sans CJK TC", "檔案檢視・註解儲存・字型嵌入", "Pass"),
        ("KO", "Noto Sans CJK KR", "문서 보기・주석 저장・글꼴 검증", "Pass"),
        ("EN", "Noto Sans CJK JP", "Viewer / Annotations / Safe Save", "Pass"),
    ]
    table = doc.add_table(rows=len(rows_data), cols=4)
    table.style = "Table Grid"
    row_fonts = [
        "Noto Sans CJK JP",
        "Noto Sans CJK JP",
        "Noto Sans CJK SC",
        "Noto Sans CJK TC",
        "Noto Sans CJK KR",
        "Noto Sans CJK JP",
    ]
    for r_idx, (row_vals, font_name) in enumerate(zip(rows_data, row_fonts)):
        row = table.rows[r_idx]
        for c_idx, val in enumerate(row_vals):
            cell = row.cells[c_idx]
            if r_idx == 0:
                shading = OxmlElement("w:shd")
                shading.set(qn("w:fill"), "DCE8F8")
                cell._tc.get_or_add_tcPr().append(shading)
            p = cell.paragraphs[0]
            _set_run_font(p.add_run(val), font_name, 10, bold=(r_idx == 0))

    doc.save(str(docx_path))


def build_synthetic_xlsx(xlsx_path: Path) -> None:
    """Create a synthetic .xlsx with JA/EN/ZH-Hans/ZH-Hant/KO cells and a grid."""
    from openpyxl import Workbook  # type: ignore[import-not-found]
    from openpyxl.styles import Alignment, Border, Font, PatternFill, Side  # type: ignore[import-not-found]

    wb = Workbook()
    ws = wb.active
    ws.title = "RenderCorpus"
    ws.views.sheetView[0].showGridLines = True
    ws.print_options.gridLines = True
    ws.page_setup.orientation = ws.ORIENTATION_PORTRAIT
    ws.page_setup.paperSize = ws.PAPERSIZE_A4
    ws.page_setup.fitToWidth = 1
    ws.page_setup.fitToHeight = 1
    ws.sheet_properties.pageSetUpPr.fitToPage = True

    thin = Side(style="thin", color="334155")
    border = Border(left=thin, right=thin, top=thin, bottom=thin)
    header_fill = PatternFill("solid", fgColor="DCE8F8")
    total_fill = PatternFill("solid", fgColor="FEF3C7")

    ws.merge_cells("A1:D1")
    ws["A1"] = "LibreOffice Calc Multilingual Grid Fixture (JA / EN / ZH / KO)"
    ws["A1"].font = Font(name="Noto Sans CJK JP", size=14, bold=True)
    ws["A1"].alignment = Alignment(horizontal="left", vertical="center")
    ws.row_dimensions[1].height = 28

    headers = ["Locale", "Label (Multilingual)", "Description", "Score"]
    for col_idx, text in enumerate(headers, start=1):
        cell = ws.cell(row=3, column=col_idx, value=text)
        cell.font = Font(name="Noto Sans CJK JP", size=11, bold=True)
        cell.fill = header_fill
        cell.border = border
        cell.alignment = Alignment(horizontal="center", vertical="center")
    ws.row_dimensions[3].height = 24

    data_rows = [
        ("JA", "日本語テスト", "表計算グリッドと罫線の描画確認", 120, "Noto Sans CJK JP"),
        ("EN", "English Control", "Gridlines, borders, and numeric totals", 100, "Noto Sans CJK JP"),
        ("ZH-Hans", "简体中文测试", "表格边框与简体汉字嵌入渲染验证", 115, "Noto Sans CJK SC"),
        ("ZH-Hant", "繁體中文測試", "試算表框線與繁體漢字算繪驗證", 110, "Noto Sans CJK TC"),
        ("KO", "한국어 테스트", "스프레드시트 격자와 한글 렌더링 점검", 105, "Noto Sans CJK KR"),
    ]
    for offset, (locale, label, desc, score, font_name) in enumerate(data_rows):
        row_num = 4 + offset
        ws.row_dimensions[row_num].height = 24
        values = (locale, label, desc, score)
        for col_idx, val in enumerate(values, start=1):
            cell = ws.cell(row=row_num, column=col_idx, value=val)
            cell.font = Font(name=font_name, size=11)
            cell.border = border
            cell.alignment = Alignment(
                horizontal="right" if col_idx == 4 else "left",
                vertical="center",
            )

    total_row = 4 + len(data_rows)
    ws.row_dimensions[total_row].height = 24
    ws.cell(row=total_row, column=1, value="SUM").font = Font(name="Noto Sans CJK JP", size=11, bold=True)
    ws.cell(row=total_row, column=2, value="合計 / Total").font = Font(name="Noto Sans CJK JP", size=11, bold=True)
    ws.cell(row=total_row, column=3, value="Formula evaluation check").font = Font(name="Noto Sans CJK JP", size=11)
    ws.cell(row=total_row, column=4, value="=SUM(D4:D8)").font = Font(name="Noto Sans CJK JP", size=11, bold=True)
    for col_idx in range(1, 5):
        cell = ws.cell(row=total_row, column=col_idx)
        cell.fill = total_fill
        cell.border = border
        cell.alignment = Alignment(
            horizontal="right" if col_idx == 4 else "left",
            vertical="center",
        )

    widths = {"A": 12, "B": 20, "C": 38, "D": 12}
    for col_letter, width in widths.items():
        ws.column_dimensions[col_letter].width = width

    wb.save(str(xlsx_path))


def _export_with_libreoffice(src_path: Path, out_pdf: Path, work_dir: Path) -> None:
    lo = shutil.which("libreoffice") or shutil.which("soffice")
    if lo is None:
        raise RuntimeError("libreoffice / soffice not found on PATH")
    profile_dir = work_dir / f"lo-profile-{src_path.stem}"
    profile_dir.mkdir(parents=True, exist_ok=True)
    convert_dir = work_dir / f"lo-out-{src_path.stem}"
    convert_dir.mkdir(parents=True, exist_ok=True)
    cmd = [
        lo,
        "--headless",
        "--nologo",
        "--nodefault",
        "--nofirststartwizard",
        "--norestore",
        f"-env:UserInstallation={profile_dir.as_uri()}",
        "--convert-to",
        "pdf",
        "--outdir",
        str(convert_dir),
        str(src_path),
    ]
    completed = subprocess.run(
        cmd,
        check=False,
        capture_output=True,
        encoding="utf-8",
        errors="replace",
        timeout=180,
    )
    if completed.returncode != 0:
        raise RuntimeError(
            f"LibreOffice export failed ({completed.returncode}): {' '.join(cmd)}\n"
            f"stdout: {completed.stdout}\nstderr: {completed.stderr}"
        )
    produced = convert_dir / f"{src_path.stem}.pdf"
    if not produced.is_file():
        raise RuntimeError(f"LibreOffice did not produce expected PDF: {produced}")
    shutil.copy2(produced, out_pdf)


def generate_office_libreoffice(out_dir: Path) -> dict[str, list[dict[str, Any]]]:
    """Generate LibreOffice-exported .docx and .xlsx PDF fixtures."""
    with tempfile.TemporaryDirectory(prefix="render-corpus-office-") as tmp:
        work = Path(tmp)
        docx_path = work / "synthetic.docx"
        xlsx_path = work / "synthetic.xlsx"
        build_synthetic_docx(docx_path)
        build_synthetic_xlsx(xlsx_path)
        _export_with_libreoffice(docx_path, out_dir / "office_libreoffice_docx.pdf", work)
        _export_with_libreoffice(xlsx_path, out_dir / "office_libreoffice_xlsx.pdf", work)

    return {
        "office_libreoffice_docx": [{"page_number": 1, "regions": []}],
        "office_libreoffice_xlsx": [{"page_number": 1, "regions": []}],
    }
