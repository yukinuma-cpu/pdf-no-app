"""LaTeX synthetic fixtures (pdfLaTeX, LuaLaTeX + luatexja, upLaTeX + dvipdfmx).

Generates four PDFs:
1. ``latex_pdflatex_en_math.pdf``   - English prose and math via pdfLaTeX.
2. ``latex_lualatex_ja.pdf``        - Japanese (Noto Serif/Sans CJK JP) via LuaLaTeX + luatexja.
3. ``latex_uplatex_ja_embedded.pdf`` - Japanese via upLaTeX + dvipdfmx (-f embed.map using Noto CJK JP).
4. ``latex_uplatex_ja_noembed.pdf``  - Japanese via upLaTeX + dvipdfmx (-f noembed.map referencing
                                       non-embedded Ryumin-Light and GothicBBB-Medium).
"""

from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
from pathlib import Path
from typing import Any

FIXED_EPOCH = "1700000000"


def _tex_env() -> dict[str, str]:
    env = os.environ.copy()
    env["SOURCE_DATE_EPOCH"] = FIXED_EPOCH
    env["FORCE_SOURCE_DATE"] = "1"
    env["TEXMFVAR"] = env.get("TEXMFVAR", "/tmp/texmf-var")
    return env


def _run(cmd: list[str], cwd: Path) -> None:
    completed = subprocess.run(
        cmd,
        cwd=str(cwd),
        env=_tex_env(),
        check=False,
        capture_output=True,
        encoding="utf-8",
        errors="replace",
        timeout=180,
    )
    if completed.returncode != 0:
        raise RuntimeError(
            f"Command failed ({completed.returncode}): {' '.join(cmd)}\n"
            f"--- stdout ---\n{completed.stdout[-2500:]}\n"
            f"--- stderr ---\n{completed.stderr[-2500:]}"
        )


def _find_noto_cjk_ttc_face(ttc_candidates: tuple[str, ...], wanted_ps_substring: str) -> tuple[Path, int]:
    """Locate a Noto CJK .ttc file and return (path, face_index) for the wanted face."""
    from fontTools.ttLib import TTCollection  # type: ignore[import-not-found]

    for candidate in ttc_candidates:
        path = Path(candidate)
        if not path.is_file():
            continue
        ttc = TTCollection(str(path))
        try:
            for idx, font in enumerate(ttc.fonts):
                if "CFF " in font:
                    ps_name = font["CFF "].cff.fontNames[0]
                    if wanted_ps_substring in ps_name:
                        return path, idx
                name_table = font["name"]
                ps_rec = name_table.getName(6, 3, 1, 0x0409) or name_table.getName(6, 1, 0, 0)
                if ps_rec and wanted_ps_substring in str(ps_rec):
                    return path, idx
        finally:
            ttc.close()
    raise FileNotFoundError(
        f"Could not find font matching {wanted_ps_substring!r} in {ttc_candidates}. "
        "Ensure Ubuntu package 'fonts-noto-cjk' is installed."
    )


PDFLATEX_SRC = r"""\documentclass[a4paper,11pt]{article}
\usepackage[margin=22mm]{geometry}
\usepackage{amsmath}
\usepackage{amssymb}
\pagestyle{empty}
\begin{document}
\section*{Render Regression Fixture: pdfLaTeX English and Mathematics}

This synthetic document is generated exclusively from project-authored text for
render-correctness regression testing. It verifies standard Computer Modern
Type 1 subset embedding, inline symbols, and display mathematics across
Poppler, MuPDF, and PDFium.

\subsection*{1. Analytic Identities}
For any positive parameter $\alpha > 0$ and real frequency $\omega \in \mathbb{R}$,
the Gaussian integral and Fourier transform satisfy:
\begin{equation*}
  \int_{-\infty}^{\infty} e^{-\alpha x^2} \cos(\omega x)\, dx
  = \sqrt{\frac{\pi}{\alpha}} \exp\!\left(-\frac{\omega^2}{4\alpha}\right).
\end{equation*}

\subsection*{2. Series and Linear Algebra}
The partial sum of a geometric progression and a $2 \times 2$ rotation matrix
are written as:
\begin{equation*}
  \sum_{k=0}^{n-1} r^k = \frac{1 - r^n}{1 - r} \quad (r \neq 1),
  \qquad
  R(\theta) = \begin{pmatrix}
    \cos\theta & -\sin\theta \\
    \sin\theta & \cos\theta
  \end{pmatrix}.
\end{equation*}

\subsection*{3. Control Sentence}
Digits and punctuation: 0123456789, $(a + b)^2 = a^2 + 2ab + b^2$,
$\forall \varepsilon > 0,\ \exists \delta > 0$.
\end{document}
"""


LUALATEX_JA_SRC = r"""\documentclass[a4paper,11pt]{ltjsarticle}
\usepackage[margin=22mm]{geometry}
\usepackage{luatexja-fontspec}
\setmainjfont{Noto Serif CJK JP}
\setsansjfont{Noto Sans CJK JP}
\pagestyle{empty}
\begin{document}
{\sffamily\bfseries\Large 描画回帰テスト：LuaLaTeX + luatexja（埋め込み日本語）\par}
\vspace{8mm}

\section*{1. 明朝体（Noto Serif CJK JP）による本文}
本文書は描画品質の回帰検証用にプロジェクト内で作成した合成文書です。
LuaLaTeX と luatexja-fontspec を用いて OFL ライセンスの Noto Serif CJK JP を
サブセット埋め込みし、漢字・ひらがな・カタカナ・約物「」、。および欧文
（English control text 0123456789）が正しく表示されることを確認します。

細線や画数の多い漢字の例：図書館、構造解析、回帰検証、閲覧画面、注釈保存、
薔薇、鬱、東京・大阪・京都・札幌・福岡。

\section*{2. ゴシック体（Noto Sans CJK JP）による見出しと箇条書き}
{\sffamily
ゴシック体段落：見出しや注意書きに用いられるサンセリフ体でも、
すべての文字領域で参照インク比が基準値を満たすことを確認します。
\begin{itemize}
  \item 第 1 項目：日本語サブセット埋め込みフォント（ABCDEF+ 接頭辞あり）
  \item 第 2 項目：Poppler と MuPDF の参照描画が許容誤差内で一致すること
  \item 第 3 項目：PDFium（Android / iOS）での表示結果が参照と一致すること
\end{itemize}
}
\end{document}
"""


UPLATEX_JA_SRC = r"""\documentclass[uplatex,a4paper,11pt]{ujarticle}
\usepackage[margin=22mm]{geometry}
\pagestyle{empty}
\begin{document}
{\gtfamily\Large 描画回帰テスト：upLaTeX + dvipdfmx（和文組版）\par}
\vspace{8mm}

\section*{1. 明朝体段落（uprml-h）}
本文書は upLaTeX で生成した同一の DVI ファイルから、dvipdfmx のフォントマップ
（\texttt{-f} オプション）を切り替えて埋め込み版と非埋め込み版の 2 種類を
出力するための合成文書です。

非埋め込み版では Ryumin-Light および GothicBBB-Medium（Adobe-Japan1 /
UniJIS-UTF16-H）を参照するため、代替フォント設定が欠けている環境では日本語が
空白になります。

\section*{2. ゴシック体段落（upgbm-h）}
{\gtfamily
ゴシック体の合成本文です。漢字・ひらがな・カタカナ・数字 0123456789・
記号「」、。が欠落なく描画されることを検証します。
日本の主要都市：東京、横浜、名古屋、京都、大阪、神戸、広島、福岡、札幌。
}

\section*{3. English Control Paragraph}
This English paragraph verifies that Latin glyphs render alongside Japanese
text in both embedded and non-embedded dvipdfmx output variants.
\end{document}
"""


def generate_latex_fixtures(out_dir: Path) -> dict[str, list[dict[str, Any]]]:
    """Generate all four LaTeX fixtures into ``out_dir``."""
    for tool in ("pdflatex", "lualatex", "uplatex", "dvipdfmx"):
        if shutil.which(tool) is None:
            raise RuntimeError(f"Required TeX tool not found on PATH: {tool}")

    with tempfile.TemporaryDirectory(prefix="render-corpus-tex-") as tmp:
        work = Path(tmp)

        # 1. pdfLaTeX (English + math)
        pdflatex_dir = work / "pdflatex"
        pdflatex_dir.mkdir()
        (pdflatex_dir / "doc.tex").write_text(PDFLATEX_SRC, encoding="utf-8")
        _run(["pdflatex", "-interaction=nonstopmode", "-halt-on-error", "doc.tex"], pdflatex_dir)
        shutil.copy2(pdflatex_dir / "doc.pdf", out_dir / "latex_pdflatex_en_math.pdf")

        # 2. LuaLaTeX + luatexja (Japanese embedded)
        lualatex_dir = work / "lualatex"
        lualatex_dir.mkdir()
        (lualatex_dir / "doc.tex").write_text(LUALATEX_JA_SRC, encoding="utf-8")
        _run(["lualatex", "-interaction=nonstopmode", "-halt-on-error", "doc.tex"], lualatex_dir)
        shutil.copy2(lualatex_dir / "doc.pdf", out_dir / "latex_lualatex_ja.pdf")

        # 3 & 4. upLaTeX + dvipdfmx (embedded and non-embedded -f map variants)
        uplatex_dir = work / "uplatex"
        uplatex_dir.mkdir()
        (uplatex_dir / "doc.tex").write_text(UPLATEX_JA_SRC, encoding="utf-8")
        _run(["uplatex", "-interaction=nonstopmode", "-halt-on-error", "doc.tex"], uplatex_dir)

        serif_ttc, serif_idx = _find_noto_cjk_ttc_face(
            (
                "/usr/share/fonts/opentype/noto/NotoSerifCJK-Regular.ttc",
                "/usr/share/fonts/noto-cjk/NotoSerifCJK-Regular.ttc",
            ),
            "NotoSerifCJKjp-Regular",
        )
        sans_ttc, sans_idx = _find_noto_cjk_ttc_face(
            (
                "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
                "/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc",
            ),
            "NotoSansCJKjp-Regular",
        )

        # dvipdfmx rejects an absolute path after the ":n:" TTC index, so link the
        # fonts into the working directory and refer to them by file name.
        serif_name = "corpus-serif.ttc"
        sans_name = "corpus-sans.ttc"
        (uplatex_dir / serif_name).symlink_to(serif_ttc)
        (uplatex_dir / sans_name).symlink_to(sans_ttc)
        embed_map = uplatex_dir / "embed.map"
        embed_map.write_text(
            # Noto CJK TTCs use the Adobe-Identity-0 ROS, which the Adobe-Japan1
            # CMaps reject; upLaTeX emits Unicode, so map through the font cmap.
            f"uprml-h unicode :{serif_idx}:{serif_name}\n"
            f"upgbm-h unicode :{sans_idx}:{sans_name}\n"
            f"uprml-hq unicode :{serif_idx}:{serif_name}\n"
            f"upgbm-hq unicode :{sans_idx}:{sans_name}\n",
            encoding="utf-8",
        )
        _run(
            [
                "dvipdfmx",
                "-f",
                str(embed_map),
                "-o",
                str(out_dir / "latex_uplatex_ja_embedded.pdf"),
                "doc.dvi",
            ],
            uplatex_dir,
        )

        noembed_map = uplatex_dir / "noembed.map"
        noembed_map.write_text(
            "uprml-h UniJIS-UTF16-H !Ryumin-Light\n"
            "upgbm-h UniJIS-UTF16-H !GothicBBB-Medium\n"
            "uprml-hq UniJIS-UCS2-H !Ryumin-Light\n"
            "upgbm-hq UniJIS-UCS2-H !GothicBBB-Medium\n",
            encoding="utf-8",
        )
        _run(
            [
                "dvipdfmx",
                "-f",
                str(noembed_map),
                "-o",
                str(out_dir / "latex_uplatex_ja_noembed.pdf"),
                "doc.dvi",
            ],
            uplatex_dir,
        )

    return {
        "latex_pdflatex_en_math": [{"page_number": 1, "regions": []}],
        "latex_lualatex_ja": [{"page_number": 1, "regions": []}],
        "latex_uplatex_ja_embedded": [{"page_number": 1, "regions": []}],
        "latex_uplatex_ja_noembed": [{"page_number": 1, "regions": []}],
    }
