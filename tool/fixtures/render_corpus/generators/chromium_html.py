"""Chromium Print-to-PDF synthetic fixture using pinned Playwright."""

from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
from pathlib import Path
from typing import Any

CORPUS_DIR = Path(__file__).resolve().parents[1]
SCRIPT_PATH = CORPUS_DIR / "chromium_pdf.mjs"

HTML_DOCUMENT = """<!DOCTYPE html>
<html lang="ja">
<head>
<meta charset="utf-8">
<title>Chromium Print-to-PDF Multilingual Render Corpus Fixture</title>
<style>
  @page {
    size: A4;
    margin: 18mm;
  }
  body {
    margin: 0;
    padding: 0;
    color: #0f172a;
    background: #ffffff;
    font-family: "Noto Sans CJK JP", sans-serif;
    font-size: 11.5pt;
    line-height: 1.55;
  }
  .banner {
    background: #dce8f8;
    border-left: 6px solid #1d4ed8;
    padding: 14px 18px;
    margin-bottom: 18px;
  }
  .banner h1 {
    margin: 0 0 4px 0;
    font-size: 16pt;
    color: #0f172a;
  }
  .banner p {
    margin: 0;
    font-size: 10pt;
    color: #334155;
  }
  section {
    margin-bottom: 14px;
    padding-bottom: 10px;
    border-bottom: 1px solid #cbd5e1;
  }
  h2 {
    margin: 0 0 6px 0;
    font-size: 12.5pt;
    color: #1e3a8a;
  }
  .ja { font-family: "Noto Sans CJK JP", sans-serif; }
  .zh-hans { font-family: "Noto Sans CJK SC", sans-serif; }
  .zh-hant { font-family: "Noto Sans CJK TC", sans-serif; }
  .ko { font-family: "Noto Sans CJK KR", sans-serif; }
  .en { font-family: "Noto Sans CJK JP", sans-serif; }
  table {
    width: 100%;
    border-collapse: collapse;
    margin-top: 12px;
    font-size: 10.5pt;
  }
  th, td {
    border: 1px solid #475569;
    padding: 6px 10px;
    text-align: left;
  }
  th {
    background: #f1f5f9;
  }
</style>
</head>
<body>
  <div class="banner">
    <h1 class="ja">Chromium PDF 出力・多言語描画回帰テスト</h1>
    <p class="en">Synthetic HTML printed to PDF via Playwright Chromium (JA / EN / ZH-Hans / ZH-Hant / KO)</p>
  </div>

  <section class="ja" lang="ja">
    <h2>1. 日本語（Noto Sans CJK JP）</h2>
    <p>本文書はプロジェクト独自の合成 HTML を Chromium の Print-to-PDF で出力したものです。
    漢字・ひらがな・カタカナ・約物「」、。および数字 0123456789 の描画を検証します。</p>
  </section>

  <section class="zh-hans" lang="zh-Hans">
    <h2>2. 简体中文（Noto Sans CJK SC）</h2>
    <p>本段落用于验证 Chromium 打印生成的 PDF 中，简体中文字形与背景色块能够准确渲染。</p>
  </section>

  <section class="zh-hant" lang="zh-Hant">
    <h2>3. 繁體中文（Noto Sans CJK TC）</h2>
    <p>本段落用於驗證 Chromium 列印輸出的 PDF 中，繁體中文常用漢字與標點符號皆清晰顯示。</p>
  </section>

  <section class="ko" lang="ko">
    <h2>4. 한국어 (Noto Sans CJK KR)</h2>
    <p>이 문단은 Playwright Chromium으로 출력한 PDF에서 한글 음절과 표가 정확히 표시되는지 확인합니다.</p>
  </section>

  <section class="en" lang="en">
    <h2>5. English Control &amp; Summary Table</h2>
    <p>All five script blocks must produce consistent ink density across Poppler, MuPDF, and PDFium.</p>
    <table>
      <thead>
        <tr>
          <th>Script</th>
          <th>Font Family</th>
          <th>Sample</th>
        </tr>
      </thead>
      <tbody>
        <tr><td>JA</td><td>Noto Sans CJK JP</td><td class="ja">描画品質・回帰試験</td></tr>
        <tr><td>ZH-Hans</td><td>Noto Sans CJK SC</td><td class="zh-hans">渲染回归・字体嵌入</td></tr>
        <tr><td>ZH-Hant</td><td>Noto Sans CJK TC</td><td class="zh-hant">算繪回歸・字型嵌入</td></tr>
        <tr><td>KO</td><td>Noto Sans CJK KR</td><td class="ko">렌더링 회귀・글꼴 점검</td></tr>
        <tr><td>EN</td><td>Noto Sans CJK JP</td><td class="en">Render Regression Check</td></tr>
      </tbody>
    </table>
  </section>
</body>
</html>
"""


def generate_chromium_html(out_dir: Path) -> dict[str, list[dict[str, Any]]]:
    """Render ``HTML_DOCUMENT`` to ``chromium_html_cjk.pdf`` via Playwright Chromium."""
    node = shutil.which("node")
    if node is None:
        raise RuntimeError("node not found on PATH")
    if not SCRIPT_PATH.is_file():
        raise FileNotFoundError(f"Playwright helper script missing: {SCRIPT_PATH}")

    out_pdf = out_dir / "chromium_html_cjk.pdf"
    with tempfile.TemporaryDirectory(prefix="render-corpus-html-") as tmp:
        html_path = Path(tmp) / "multilingual.html"
        html_path.write_text(HTML_DOCUMENT, encoding="utf-8")
        env = os.environ.copy()
        node_modules = CORPUS_DIR / "node_modules"
        if node_modules.is_dir():
            existing = env.get("NODE_PATH", "")
            env["NODE_PATH"] = f"{node_modules}{os.pathsep}{existing}" if existing else str(node_modules)
        cmd = [node, str(SCRIPT_PATH), str(html_path), str(out_pdf)]
        completed = subprocess.run(
            cmd,
            cwd=str(CORPUS_DIR),
            env=env,
            check=False,
            capture_output=True,
            encoding="utf-8",
            errors="replace",
            timeout=120,
        )
        if completed.returncode != 0:
            raise RuntimeError(
                f"Chromium PDF generation failed ({completed.returncode}): {' '.join(cmd)}\n"
                f"stdout: {completed.stdout}\nstderr: {completed.stderr}"
            )
    if not out_pdf.is_file():
        raise RuntimeError(f"Playwright script did not produce {out_pdf}")
    return {"chromium_html_cjk": [{"page_number": 1, "regions": []}]}
