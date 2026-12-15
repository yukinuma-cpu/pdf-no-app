"""Generate the synthetic PDF corpus for render-correctness regression testing.

Usage:
    python3 tool/fixtures/render_corpus/generate.py --out /tmp/render-corpus

Run with ``--only reportlab_cid embedded_full`` for local partial verification
on machines without TeX Live / LibreOffice / Playwright / PangoCairo.
In CI, run without ``--only`` so every generator is strictly required.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any, Callable

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from corpus_spec import CATEGORIES, FIXTURES  # noqa: E402
from generators.chromium_html import generate_chromium_html  # noqa: E402
from generators.embedded_cjk import (  # noqa: E402
    generate_embedded_full_ja,
    generate_embedded_subset_cjk,
)
from generators.latex_fixtures import generate_latex_fixtures  # noqa: E402
from generators.office_libreoffice import generate_office_libreoffice  # noqa: E402
from generators.reportlab_cid import generate_reportlab_cid  # noqa: E402

GENERATORS: dict[str, Callable[[Path], dict[str, list[dict[str, Any]]]]] = {
    "reportlab_cid": generate_reportlab_cid,
    "embedded_subset": generate_embedded_subset_cjk,
    "embedded_full": generate_embedded_full_ja,
    "latex": generate_latex_fixtures,
    "office_libreoffice": generate_office_libreoffice,
    "chromium_html": generate_chromium_html,
}


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--out",
        type=Path,
        required=True,
        help="Output directory for generated PDFs and layout_regions.json",
    )
    parser.add_argument(
        "--only",
        nargs="+",
        choices=CATEGORIES,
        default=None,
        help="Generate only the selected fixture categories (default: all)",
    )
    args = parser.parse_args(argv)

    selected = list(args.only) if args.only else list(CATEGORIES)
    out_dir: Path = args.out.resolve()
    pdfs_dir = out_dir / "pdfs"
    pdfs_dir.mkdir(parents=True, exist_ok=True)

    all_regions: dict[str, list[dict[str, Any]]] = {}
    for category in selected:
        print(f"[generate] category={category}")
        regions = GENERATORS[category](pdfs_dir)
        all_regions.update(regions)

    expected_specs = [spec for spec in FIXTURES if spec.category in selected]
    missing = [spec.file for spec in expected_specs if not (pdfs_dir / spec.file).is_file()]
    if missing:
        raise RuntimeError(f"Expected generated PDFs missing: {missing}")

    layout_path = out_dir / "layout_regions.json"
    layout_path.write_text(
        json.dumps(all_regions, indent=2, ensure_ascii=False, sort_keys=True) + "\n",
        encoding="utf-8",
        newline="\n",
    )

    print(f"[generate] wrote {len(expected_specs)} PDFs into {pdfs_dir}")
    for spec in expected_specs:
        size = (pdfs_dir / spec.file).stat().st_size
        print(f"  - {spec.file}: {size:,} bytes (commit_eligible={spec.commit_eligible})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
