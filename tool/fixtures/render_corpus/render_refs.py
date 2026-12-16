"""Render reference bitmaps with Poppler and MuPDF and emit ``manifest.json``.

For every fixture PDF:
1. Render every page with Poppler ``pdftoppm -png -r 150`` (using Ubuntu's
   ``fonts-noto-cjk`` via fontconfig) AND MuPDF ``mutool draw -r 150 -c rgb``.
2. Compute the 24x34 coarse ink grid and every named region's ink fraction.
3. Cross-check Poppler vs MuPDF agreement; FAIL (exit 1) if they disagree
   beyond the fixture's tolerance profile.
4. Write deterministic ``manifest.json`` (schema v1, no timestamps/host paths).
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

from PIL import Image

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from corpus_spec import (  # noqa: E402
    ALPHA_COMPOSITE_RGB,
    CATEGORIES,
    FIXTURES,
    GRID_COLS,
    GRID_ROWS,
    INK_DELTA_THRESHOLD,
    RECOMMENDED_COMPARATOR_DEFAULTS,
    REFERENCE_DPI,
    SCHEMA_VERSION,
)
from ink_metrics import (  # noqa: E402
    average_grids,
    compare_references,
    compute_ink_grid,
    compute_region_ink,
    RgbPixels,
    glyph_ink,
    parse_stext_chars,
)
from fidelity_metrics import (  # noqa: E402
    FIDELITY_DEFAULTS,
    FIDELITY_TILE_PX,
    ZOOM_SCALE,
    ZOOM_TILE_PX,
    color_grid,
    encode_grid,
    zoom_pixel_box,
    parse_stext_font_boxes,
    substituted_text_tiles,
)
from preflight import inspect_pdf  # noqa: E402

PAGE_NUM_RE = re.compile(r"-(\d+)\.png$")


def _run(cmd: list[str]) -> None:
    completed = subprocess.run(
        cmd,
        check=False,
        capture_output=True,
        encoding="utf-8",
        errors="replace",
        timeout=120,
    )
    if completed.returncode != 0:
        detail = (completed.stderr or completed.stdout).strip()
        raise RuntimeError(f"{cmd[0]} failed ({completed.returncode}): {detail}")


def _sorted_page_pngs(directory: Path, prefix: str) -> list[Path]:
    matches: list[tuple[int, Path]] = []
    for path in directory.glob(f"{prefix}-*.png"):
        m = PAGE_NUM_RE.search(path.name)
        if m:
            matches.append((int(m.group(1)), path))
    matches.sort(key=lambda pair: pair[0])
    return [path for _, path in matches]


def render_with_poppler(pdf_path: Path, out_dir: Path, dpi: int = REFERENCE_DPI) -> list[Path]:
    prefix = out_dir / "poppler"
    # -cropbox: draw the visible page area, like MuPDF and PDFium.
    _run(["pdftoppm", "-png", "-cropbox", "-r", str(dpi), str(pdf_path), str(prefix)])
    pages = _sorted_page_pngs(out_dir, "poppler")
    if not pages:
        raise RuntimeError(f"pdftoppm produced no PNGs for {pdf_path}")
    return pages


def render_with_mupdf(pdf_path: Path, out_dir: Path, dpi: int = REFERENCE_DPI) -> list[Path]:
    pattern = out_dir / "mupdf-%d.png"
    _run(["mutool", "draw", "-r", str(dpi), "-c", "rgb", "-o", str(pattern), str(pdf_path)])
    pages = _sorted_page_pngs(out_dir, "mupdf")
    if not pages:
        raise RuntimeError(f"mutool draw produced no PNGs for {pdf_path}")
    return pages


def render_page_pair(pdf_path: Path, out_dir: Path, page_number: int, dpi: int) -> tuple[Path, Path]:
    """One page with Poppler and MuPDF at ``dpi`` (for magnified regions)."""
    pop_prefix = out_dir / f"zpop{page_number}"
    _run(
        [
            "pdftoppm", "-png", "-cropbox", "-r", str(dpi),
            "-f", str(page_number), "-l", str(page_number), "-singlefile",
            str(pdf_path), str(pop_prefix),
        ]
    )
    mu_path = out_dir / f"zmu{page_number}.png"
    _run(["mutool", "draw", "-r", str(dpi), "-c", "rgb", "-o", str(mu_path), str(pdf_path), str(page_number)])
    return pop_prefix.with_suffix(".png"), mu_path


def measure_fidelity(
    pdf_path: Path,
    work: Path,
    page_number: int,
    pop_img: Image.Image,
    mu_img: Image.Image,
    zoom_defs: list[dict[str, Any]],
    dpi: int,
    substituted_boxes: list[list[float]] | None = None,
) -> tuple[dict[str, Any], list[str]]:
    """Per-tile mean colours of the page and of its magnified regions (fidelity_metrics).

    ``substituted_boxes`` are the characters in fonts the PDF does not embed;
    their tiles are listed as ``skip`` (see ``substituted_text_tiles``).
    """
    errors: list[str] = []
    boxes = substituted_boxes or []
    rows, cols, pop_grid = color_grid(pop_img, FIDELITY_TILE_PX)
    mu_rgb = mu_img if mu_img.size == pop_img.size else mu_img.resize(pop_img.size, Image.BILINEAR)
    _, _, mu_grid = color_grid(mu_rgb, FIDELITY_TILE_PX)
    fidelity: dict[str, Any] = {
        "tile_px": FIDELITY_TILE_PX,
        "rows": rows,
        "cols": cols,
        "poppler": encode_grid(pop_grid),
        "mupdf": encode_grid(mu_grid),
        "zoom": [],
    }
    skip = substituted_text_tiles(pop_img.width, pop_img.height, FIDELITY_TILE_PX, boxes)
    if skip:
        fidelity["skip"] = skip
    if zoom_defs:
        zoom_dpi = dpi * ZOOM_SCALE
        zpop_path, zmu_path = render_page_pair(pdf_path, work, page_number, zoom_dpi)
        with Image.open(zpop_path) as zpop_raw, Image.open(zmu_path) as zmu_raw:
            zpop = zpop_raw.convert("RGB")
            zmu = zmu_raw.convert("RGB")
            full_w, full_h = zpop.size
            if abs(zmu.size[0] - full_w) > 2 * ZOOM_SCALE or abs(zmu.size[1] - full_h) > 2 * ZOOM_SCALE:
                errors.append(f"zoom page size differs: Poppler {zpop.size} vs MuPDF {zmu.size}")
            if zmu.size != zpop.size:
                zmu = zmu.resize(zpop.size, Image.BILINEAR)
            for zdef in zoom_defs:
                box = zoom_pixel_box(full_w, full_h, zdef["bbox"])
                zrows, zcols, zp = color_grid(zpop.crop(box), ZOOM_TILE_PX)
                _, _, zm = color_grid(zmu.crop(box), ZOOM_TILE_PX)
                zskip = substituted_text_tiles(full_w, full_h, ZOOM_TILE_PX, boxes, crop=box)
                fidelity["zoom"].append(
                    {
                        **({"skip": zskip} if zskip else {}),
                        "name": zdef["name"],
                        "bbox": zdef["bbox"],
                        "full_px": [full_w, full_h],
                        "box_px": list(box),
                        "tile_px": ZOOM_TILE_PX,
                        "rows": zrows,
                        "cols": zcols,
                        "poppler": encode_grid(zp),
                        "mupdf": encode_grid(zm),
                    }
                )
    return fidelity, errors


def extract_char_boxes(pdf_path: Path, out_dir: Path) -> dict[int, list[tuple[str, list[float]]]]:
    """Per-page character boxes from MuPDF's structured text (``-F stext``)."""
    xml_path = out_dir / "chars.stext.xml"
    _run(["mutool", "draw", "-q", "-F", "stext", "-o", str(xml_path), str(pdf_path)])
    return parse_stext_chars(xml_path.read_text(encoding="utf-8", errors="replace"))


def measure_glyphs(
    pop_img: Image.Image,
    mu_img: Image.Image,
    chars: list[tuple[str, list[float]]],
) -> tuple[list[list[Any]], list[str]]:
    """Reference ink for each character, cross-checked between Poppler and MuPDF.

    Returns ``(glyphs, disagreements)``. A character one engine draws and the
    other leaves (nearly) blank means a reference is itself missing a glyph.
    """
    min_ref = RECOMMENDED_COMPARATOR_DEFAULTS["glyph_min_ref_ink"]
    min_share = RECOMMENDED_COMPARATOR_DEFAULTS["glyph_min_share"]
    glyphs: list[list[Any]] = []
    disagreements: list[str] = []
    pop_px, mu_px = RgbPixels(pop_img), RgbPixels(mu_img)
    for c, box in chars:
        p_ink = glyph_ink(pop_px, box)
        m_ink = glyph_ink(mu_px, box)
        hi, lo = max(p_ink, m_ink), min(p_ink, m_ink)
        if hi < min_ref:
            continue  # too small or too faint to measure at reference resolution
        if lo < hi * min_share:
            disagreements.append(f"{c!r} at {box[0]:.3f},{box[1]:.3f} (poppler={p_ink}, mupdf={m_ink})")
            continue
        glyphs.append([c, *box, round((p_ink + m_ink) / 2.0, 4)])
    return glyphs, disagreements


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def _load_external_registry(external_dir: Path) -> list[dict[str, Any]]:
    registry_path = external_dir / "registry.json"
    if not registry_path.is_file():
        return []
    data = json.loads(registry_path.read_text(encoding="utf-8"))
    if not isinstance(data, list):
        raise ValueError(f"Expected a JSON list in {registry_path}")
    return data


def _process_pdf(
    *,
    fixture_id: str,
    rel_file: str,
    pdf_path: Path,
    source: str,
    category: str,
    producer_label: str,
    expects_cjk_fallback: bool,
    commit_eligible: bool,
    tolerance_profile: str,
    page_region_defs: list[dict[str, Any]],
    preflight_entry: dict[str, Any] | None,
    debug_png_dir: Path | None,
    dpi: int,
    fidelity: bool = False,
    zoom_defs_by_page: dict[int, list[dict[str, Any]]] | None = None,
) -> tuple[dict[str, Any], list[str]]:
    if preflight_entry is not None:
        fonts = preflight_entry["fonts"]
        width_pt = preflight_entry["width_pt"]
        height_pt = preflight_entry["height_pt"]
    else:
        info = inspect_pdf(pdf_path)
        fonts = [
            {
                "name": f["name"],
                "type": f["type"],
                "encoding": f["encoding"],
                "emb": f["emb"],
                "sub": f["sub"],
                "uni": f["uni"],
                "cid_ordering": f["cid_ordering"],
                "vertical": f["vertical"],
            }
            for f in info["fonts"]
        ]
        width_pt = info["width_pt"]
        height_pt = info["height_pt"]

    regions_by_page = {
        int(entry["page_number"]): entry.get("regions", []) for entry in page_region_defs
    }

    errors: list[str] = []
    pages_manifest: list[dict[str, Any]] = []

    with tempfile.TemporaryDirectory(prefix=f"ref-{fixture_id}-") as tmp:
        work = Path(tmp)
        pop_pngs = render_with_poppler(pdf_path, work, dpi=dpi)
        mu_pngs = render_with_mupdf(pdf_path, work, dpi=dpi)

        if debug_png_dir is not None:
            fdir = debug_png_dir / fixture_id
            fdir.mkdir(parents=True, exist_ok=True)
            for p in pop_pngs + mu_pngs:
                shutil.copy2(p, fdir / p.name)

        if len(pop_pngs) != len(mu_pngs):
            errors.append(
                f"{fixture_id}: page count mismatch between Poppler ({len(pop_pngs)}) "
                f"and MuPDF ({len(mu_pngs)})"
            )
        page_total = min(len(pop_pngs), len(mu_pngs))
        char_boxes = extract_char_boxes(pdf_path, work)
        substituted_fonts = {f["name"] for f in fonts if not f.get("emb", True)}
        substituted_by_page = (
            parse_stext_font_boxes(
                (work / "chars.stext.xml").read_text(encoding="utf-8", errors="replace"),
                substituted_fonts,
            )
            if fidelity and substituted_fonts
            else {}
        )

        for idx in range(page_total):
            page_num = idx + 1
            with Image.open(pop_pngs[idx]) as pop_img, Image.open(mu_pngs[idx]) as mu_img:
                pop_grid = compute_ink_grid(pop_img)
                mu_grid = compute_ink_grid(mu_img)

                measured_regions: list[dict[str, Any]] = []
                for reg_def in regions_by_page.get(page_num, []):
                    bg = reg_def.get("background_rgb", list(ALPHA_COMPOSITE_RGB))
                    p_ink = compute_region_ink(pop_img, reg_def["bbox"], background_rgb=bg)
                    m_ink = compute_region_ink(mu_img, reg_def["bbox"], background_rgb=bg)
                    measured_regions.append(
                        {
                            "name": reg_def["name"],
                            "script": reg_def["script"],
                            "font": reg_def.get("font"),
                            "bbox": reg_def["bbox"],
                            "background_rgb": bg,
                            "ref_ink": round((p_ink + m_ink) / 2.0, 4),
                            "poppler_ink": p_ink,
                            "mupdf_ink": m_ink,
                        }
                    )

                diff_summary, page_errors = compare_references(
                    pop_img.size,
                    mu_img.size,
                    pop_grid,
                    mu_grid,
                    measured_regions,
                    tolerance_profile,
                )
                for err in page_errors:
                    errors.append(f"{fixture_id} p.{page_num}: {err}")
                glyphs, disagreements = measure_glyphs(
                    pop_img, mu_img, char_boxes.get(page_num, [])
                )
                if disagreements:
                    errors.append(
                        f"{fixture_id} p.{page_num}: {len(disagreements)} character(s) drawn by "
                        f"only one reference engine: {', '.join(disagreements[:6])}"
                    )

                page_fidelity = None
                if fidelity:
                    page_fidelity, fid_errors = measure_fidelity(
                        pdf_path,
                        work,
                        page_num,
                        pop_img.convert("RGB"),
                        mu_img.convert("RGB"),
                        (zoom_defs_by_page or {}).get(page_num, []),
                        dpi,
                        substituted_by_page.get(page_num, []),
                    )
                    errors.extend(f"{fixture_id} p.{page_num}: {err}" for err in fid_errors)

                pages_manifest.append(
                    {
                        "page_number": page_num,
                        "width_pt": width_pt,
                        "height_pt": height_pt,
                        "ref_width_px": pop_img.size[0],
                        "ref_height_px": pop_img.size[1],
                        "poppler_mupdf_diff": diff_summary,
                        "grid": average_grids(pop_grid, mu_grid),
                        "regions": measured_regions,
                        "glyphs": glyphs,
                        **({"fidelity": page_fidelity} if page_fidelity is not None else {}),
                    }
                )

    entry = {
        "id": fixture_id,
        "file": rel_file,
        "source": source,
        "category": category,
        "producer_label": producer_label,
        "expects_cjk_fallback": expects_cjk_fallback,
        "commit_eligible": commit_eligible,
        "byte_size": pdf_path.stat().st_size,
        "sha256": _sha256_file(pdf_path),
        "fonts": fonts,
        "pages": pages_manifest,
    }
    return entry, errors


def _format_markdown_summary(manifest: dict[str, Any], errors: list[str]) -> str:
    lines = [
        "## Render Corpus Reference Summary",
        "",
        f"- Schema v{manifest['schema_version']}, DPI={manifest['dpi']}, "
        f"Grid={manifest['grid']['cols']}x{manifest['grid']['rows']}",
        "",
        "| Fixture | Category | Bytes | CJK Fallback | Pages | Regions | Mean Tile Diff | Total Ink Ratio |",
        "|---|---|---:|:---:|---:|---:|---:|---:|",
    ]
    for fx in manifest["fixtures"]:
        p0 = fx["pages"][0] if fx["pages"] else {}
        diff = p0.get("poppler_mupdf_diff", {})
        region_count = sum(len(p.get("regions", [])) for p in fx["pages"])
        lines.append(
            f"| `{fx['id']}` | `{fx['category']}` | {fx['byte_size']:,} | "
            f"{'yes' if fx['expects_cjk_fallback'] else 'no'} | "
            f"{len(fx['pages'])} | {region_count} | "
            f"{diff.get('mean_abs_tile_diff', 0.0):.4f} | "
            f"{diff.get('total_ink_ratio', 0.0):.4f} |"
        )
    lines.append("")
    if errors:
        lines.append("### Reference Cross-Check Failures")
        for err in errors:
            lines.append(f"- {err}")
        lines.append("")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "corpus_dir",
        type=Path,
        help="Directory produced by generate.py (containing pdfs/, layout_regions.json)",
    )
    parser.add_argument(
        "--out",
        type=Path,
        default=None,
        help="Output manifest.json path (default: <corpus_dir>/manifest.json)",
    )
    parser.add_argument(
        "--external-dir",
        type=Path,
        default=HERE / "external",
        help="Directory containing optional external committed fixtures + registry.json",
    )
    parser.add_argument(
        "--debug-png-dir",
        type=Path,
        default=None,
        help="Optional directory to save Poppler & MuPDF PNGs for CI diagnostics",
    )
    parser.add_argument(
        "--summary",
        type=Path,
        default=None,
        help="Optional Markdown file (e.g. $GITHUB_STEP_SUMMARY) to append a summary table",
    )
    parser.add_argument(
        "--only",
        nargs="+",
        choices=CATEGORIES,
        default=None,
        help="Process only the selected fixture categories",
    )
    parser.add_argument(
        "--dpi",
        type=int,
        default=REFERENCE_DPI,
        help=f"Reference rasterization DPI (default: {REFERENCE_DPI})",
    )
    args = parser.parse_args(argv)

    for tool in ("pdftoppm", "mutool"):
        if shutil.which(tool) is None:
            raise RuntimeError(f"Required reference renderer not found on PATH: {tool}")

    corpus_dir: Path = args.corpus_dir.resolve()
    pdfs_dir = corpus_dir / "pdfs" if (corpus_dir / "pdfs").is_dir() else corpus_dir

    layout_path = corpus_dir / "layout_regions.json"
    layout_regions: dict[str, list[dict[str, Any]]] = (
        json.loads(layout_path.read_text(encoding="utf-8")) if layout_path.is_file() else {}
    )

    preflight_path = corpus_dir / "preflight_report.json"
    preflight_fixtures: dict[str, dict[str, Any]] = (
        json.loads(preflight_path.read_text(encoding="utf-8")).get("fixtures", {})
        if preflight_path.is_file()
        else {}
    )

    selected = [spec for spec in FIXTURES if args.only is None or spec.category in args.only]
    fixture_entries: list[dict[str, Any]] = []
    all_errors: list[str] = []

    for spec in selected:
        pdf_path = pdfs_dir / spec.file
        if not pdf_path.is_file():
            all_errors.append(f"{spec.id}: missing generated PDF {pdf_path}")
            continue
        print(f"[render_refs] rendering {spec.id} ({spec.file}) at {args.dpi} dpi")
        entry, errs = _process_pdf(
            fixture_id=spec.id,
            rel_file=spec.file,
            pdf_path=pdf_path,
            source="generated",
            category=spec.category,
            producer_label=spec.producer_label,
            expects_cjk_fallback=spec.expects_cjk_fallback,
            commit_eligible=spec.commit_eligible,
            tolerance_profile=spec.reference_tolerance,
            page_region_defs=layout_regions.get(spec.id, []),
            preflight_entry=preflight_fixtures.get(spec.id),
            debug_png_dir=args.debug_png_dir,
            dpi=args.dpi,
            fidelity=spec.fidelity,
        )
        fixture_entries.append(entry)
        all_errors.extend(errs)

    # Optionally include any committed external fixtures declared in external/registry.json.
    if args.only is None and args.external_dir.is_dir():
        for ext in _load_external_registry(args.external_dir):
            ext_file = ext["file"]
            ext_path = args.external_dir / ext_file
            if not ext_path.is_file():
                all_errors.append(f"external/{ext['id']}: missing PDF {ext_path}")
                continue
            print(f"[render_refs] rendering external {ext['id']} ({ext_file})")
            entry, errs = _process_pdf(
                fixture_id=ext["id"],
                rel_file=f"external/{ext_file}",
                pdf_path=ext_path,
                source="external",
                category="external",
                producer_label=ext["producer_label"],
                expects_cjk_fallback=bool(ext.get("expects_cjk_fallback", False)),
                commit_eligible=True,
                tolerance_profile=ext.get("reference_tolerance", "embedded"),
                page_region_defs=ext.get("pages", []),
                preflight_entry=None,
                debug_png_dir=args.debug_png_dir,
                dpi=args.dpi,
                fidelity=bool(ext.get("fidelity", True)),
                zoom_defs_by_page={
                    int(pg["page_number"]): pg.get("zoom", []) for pg in ext.get("pages", [])
                },
            )
            fixture_entries.append(entry)
            all_errors.extend(errs)

    manifest = {
        "schema_version": SCHEMA_VERSION,
        "dpi": args.dpi,
        "grid": {
            "cols": GRID_COLS,
            "rows": GRID_ROWS,
        },
        "ink_metric": {
            "color_space": "sRGB",
            "alpha_composite_rgb": list(ALPHA_COMPOSITE_RGB),
            "ink_delta_threshold": INK_DELTA_THRESHOLD,
        },
        "recommended_comparator_defaults": RECOMMENDED_COMPARATOR_DEFAULTS,
        "fidelity_metric": {
            "description": "per-tile mean sRGB of Poppler and MuPDF renders (fidelity_metrics.py)",
            "zoom_scale": ZOOM_SCALE,
            **FIDELITY_DEFAULTS,
        },
        "fixtures": fixture_entries,
    }

    out_path = args.out or (corpus_dir / "manifest.json")
    out_path.write_text(
        json.dumps(manifest, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
        newline="\n",
    )
    print(f"[render_refs] wrote {out_path} ({len(fixture_entries)} fixtures)")

    if args.summary is not None:
        md = _format_markdown_summary(manifest, all_errors)
        with args.summary.open("a", encoding="utf-8") as fh:
            fh.write(md + "\n")

    if all_errors:
        print("\nPoppler vs MuPDF reference cross-check FAILED:", file=sys.stderr)
        for err in all_errors:
            print(f"  - {err}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
