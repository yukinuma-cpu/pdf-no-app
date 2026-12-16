"""Verify committed ``manifest.json`` and fixtures are not stale relative to CI generation.

Two supported operating modes:
1. **CI-artifact mode** (default when neither ``manifest.json`` nor ``generated/*.pdf``
   is committed in the repository): logs that no committed artifacts exist and
   exits 0 unless ``--require-committed`` is passed.
2. **Committed-corpus mode** (automatically activated as soon as a committed
   ``manifest.json`` or any PDF in ``generated/`` exists): strictly compares the
   regenerated manifest and commit-eligible PDFs against committed files and
   exits 1 on any missing, extra, font-fact, layout, or ink-grid drift.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from corpus_spec import FIXTURE_BY_ID  # noqa: E402


def _normalize_fonts(fonts: list[dict[str, Any]]) -> list[tuple[Any, ...]]:
    """Canonical font-fact signature ignoring randomized 6-letter subset prefixes."""
    sigs: list[tuple[Any, ...]] = []
    for f in fonts:
        name = f["name"]
        # Subset tag letters (ABCDEF+) can vary across generator runs while
        # still proving subset embedding via the ``sub`` boolean and base name.
        if f.get("sub") and len(name) > 7 and name[6] == "+":
            name = "<SUBSET>+" + name[7:]
        sigs.append(
            (
                name,
                f.get("type"),
                f.get("encoding"),
                bool(f.get("emb")),
                bool(f.get("sub")),
                f.get("cid_ordering"),
                bool(f.get("vertical")),
            )
        )
    return sorted(sigs)


def _compare_glyphs(
    fid: str, pnum: int, regen: list[list[Any]], committed: list[list[Any]], ink_tol: float
) -> list[str]:
    """Per-character reference ink must match the committed manifest."""
    if [g[0] for g in regen] != [g[0] for g in committed]:
        return [f"{fid} p.{pnum}: checked characters differ ({len(committed)} committed, {len(regen)} regenerated)"]
    for r, c in zip(regen, committed):
        if any(abs(a - b) > 0.002 for a, b in zip(r[1:5], c[1:5])) or abs(r[5] - c[5]) > ink_tol:
            return [f"{fid} p.{pnum}: glyph {r[0]!r} box/ink changed (committed={c[1:]}, regenerated={r[1:]})"]
    return []


def _max_color_drift(regen_hex: str, committed_hex: str) -> int:
    a, b = bytes.fromhex(regen_hex), bytes.fromhex(committed_hex)
    if len(a) != len(b):
        return 256
    return max((abs(x - y) for x, y in zip(a, b)), default=0)


def _compare_fidelity(
    fid: str, pnum: int, regen: dict[str, Any] | None, committed: dict[str, Any] | None, color_tol: int
) -> list[str]:
    """Per-tile reference colours (page and magnified regions) must match the committed manifest."""
    if (regen is None) != (committed is None):
        return [f"{fid} p.{pnum}: fidelity data present in only one manifest"]
    if regen is None or committed is None:
        return []
    out: list[str] = []
    grids = [("page", regen, committed)]
    r_zoom = {z["name"]: z for z in regen.get("zoom", [])}
    c_zoom = {z["name"]: z for z in committed.get("zoom", [])}
    if set(r_zoom) != set(c_zoom):
        return [f"{fid} p.{pnum}: zoom regions differ (committed={sorted(c_zoom)}, regenerated={sorted(r_zoom)})"]
    for name in sorted(r_zoom):
        rz, cz = r_zoom[name], c_zoom[name]
        if rz["bbox"] != cz["bbox"] or rz["box_px"] != cz["box_px"] or rz["full_px"] != cz["full_px"]:
            out.append(f"{fid} p.{pnum} zoom {name!r}: region box changed")
            continue
        grids.append((f"zoom {name!r}", rz, cz))
    for label, r, c in grids:
        if (r["rows"], r["cols"]) != (c["rows"], c["cols"]):
            out.append(f"{fid} p.{pnum} {label}: colour grid shape differs")
            continue
        if r.get("skip", []) != c.get("skip", []):
            out.append(f"{fid} p.{pnum} {label}: tiles of substituted-font text changed")
            continue
        drift = max(_max_color_drift(r[k], c[k]) for k in ("poppler", "mupdf"))
        if drift > color_tol:
            out.append(f"{fid} p.{pnum} {label}: reference colours drifted by {drift} > {color_tol}")
    return out


def compare_manifests(
    regenerated: dict[str, Any],
    committed: dict[str, Any],
    *,
    grid_tol: float = 0.015,
    region_tol: float = 0.02,
    pt_tol: float = 0.5,
    color_tol: int = 8,
) -> list[str]:
    """Compare a regenerated manifest against a committed manifest semantically."""
    diffs: list[str] = []

    for top_key in (
        "schema_version",
        "dpi",
        "grid",
        "ink_metric",
        "recommended_comparator_defaults",
        "fidelity_metric",
    ):
        if regenerated.get(top_key) != committed.get(top_key):
            diffs.append(
                f"Top-level {top_key!r} differs: committed={committed.get(top_key)!r}, "
                f"regenerated={regenerated.get(top_key)!r}"
            )

    regen_by_id = {f["id"]: f for f in regenerated.get("fixtures", [])}
    comm_by_id = {f["id"]: f for f in committed.get("fixtures", [])}

    missing_in_committed = sorted(set(regen_by_id) - set(comm_by_id))
    extra_in_committed = sorted(set(comm_by_id) - set(regen_by_id))
    if missing_in_committed:
        diffs.append(f"Fixtures missing from committed manifest: {missing_in_committed}")
    if extra_in_committed:
        diffs.append(f"Stale extra fixtures in committed manifest: {extra_in_committed}")

    for fid in sorted(set(regen_by_id) & set(comm_by_id)):
        rf = regen_by_id[fid]
        cf = comm_by_id[fid]
        for meta_key in ("file", "source", "category", "expects_cjk_fallback", "commit_eligible"):
            if rf.get(meta_key) != cf.get(meta_key):
                diffs.append(
                    f"{fid}: metadata {meta_key!r} differs "
                    f"(committed={cf.get(meta_key)!r}, regenerated={rf.get(meta_key)!r})"
                )
        if _normalize_fonts(rf.get("fonts", [])) != _normalize_fonts(cf.get("fonts", [])):
            diffs.append(
                f"{fid}: font facts drifted "
                f"(committed={_normalize_fonts(cf.get('fonts', []))}, "
                f"regenerated={_normalize_fonts(rf.get('fonts', []))})"
            )

        r_pages = rf.get("pages", [])
        c_pages = cf.get("pages", [])
        if len(r_pages) != len(c_pages):
            diffs.append(
                f"{fid}: page count differs (committed={len(c_pages)}, regenerated={len(r_pages)})"
            )
            continue

        for rp, cp in zip(r_pages, c_pages):
            pnum = rp["page_number"]
            if (
                abs(rp["width_pt"] - cp["width_pt"]) > pt_tol
                or abs(rp["height_pt"] - cp["height_pt"]) > pt_tol
            ):
                diffs.append(
                    f"{fid} p.{pnum}: page size differs "
                    f"(committed={cp['width_pt']}x{cp['height_pt']}, "
                    f"regenerated={rp['width_pt']}x{rp['height_pt']})"
                )

            r_grid = rp["grid"]
            c_grid = cp["grid"]
            if len(r_grid) != len(c_grid) or any(len(a) != len(b) for a, b in zip(r_grid, c_grid)):
                diffs.append(f"{fid} p.{pnum}: grid shape differs")
            else:
                max_delta = 0.0
                worst_cell = (0, 0)
                for r_idx, (ra, rb) in enumerate(zip(r_grid, c_grid)):
                    for c_idx, (va, vb) in enumerate(zip(ra, rb)):
                        d = abs(va - vb)
                        if d > max_delta:
                            max_delta = d
                            worst_cell = (r_idx, c_idx)
                if max_delta > grid_tol:
                    diffs.append(
                        f"{fid} p.{pnum}: ink grid drifted by {max_delta:.4f} > {grid_tol} "
                        f"at tile {worst_cell}"
                    )

            diffs.extend(_compare_glyphs(fid, pnum, rp.get("glyphs", []), cp.get("glyphs", []), region_tol))
            diffs.extend(_compare_fidelity(fid, pnum, rp.get("fidelity"), cp.get("fidelity"), color_tol))

            r_regs = {r["name"]: r for r in rp.get("regions", [])}
            c_regs = {r["name"]: r for r in cp.get("regions", [])}
            if set(r_regs) != set(c_regs):
                diffs.append(
                    f"{fid} p.{pnum}: region names differ "
                    f"(committed={sorted(c_regs)}, regenerated={sorted(r_regs)})"
                )
            else:
                for name in sorted(r_regs):
                    rr, cr = r_regs[name], c_regs[name]
                    if rr.get("bbox") != cr.get("bbox") or rr.get("background_rgb") != cr.get("background_rgb"):
                        diffs.append(f"{fid} p.{pnum} region {name!r}: bbox/background changed")
                    elif abs(rr["ref_ink"] - cr["ref_ink"]) > region_tol:
                        diffs.append(
                            f"{fid} p.{pnum} region {name!r}: ref_ink drifted "
                            f"(committed={cr['ref_ink']:.4f}, regenerated={rr['ref_ink']:.4f}, "
                            f"tol={region_tol})"
                        )
    return diffs


def check_stale(
    generated_dir: Path,
    committed_manifest: Path,
    committed_pdfs_dir: Path,
    *,
    require_committed: bool = False,
    grid_tol: float = 0.015,
    region_tol: float = 0.02,
) -> tuple[bool, list[str]]:
    """Return ``(passed, messages)``."""
    has_manifest = committed_manifest.is_file()
    committed_pdfs = (
        sorted(p.name for p in committed_pdfs_dir.glob("*.pdf"))
        if committed_pdfs_dir.is_dir()
        else []
    )
    has_pdfs = len(committed_pdfs) > 0

    if not has_manifest and not has_pdfs:
        if require_committed:
            return False, [
                f"No committed manifest ({committed_manifest}) or PDFs ({committed_pdfs_dir}) found, "
                "and --require-committed is set."
            ]
        return True, [
            "CI-artifact mode: no committed manifest.json or generated/*.pdf present; "
            "freshly generated corpus will be distributed via CI artifact."
        ]

    errors: list[str] = []
    if not has_manifest:
        errors.append(
            f"Committed PDFs exist in {committed_pdfs_dir} without committed {committed_manifest}"
        )
    else:
        regen_manifest_path = generated_dir / "manifest.json"
        if not regen_manifest_path.is_file():
            errors.append(f"Regenerated manifest missing: {regen_manifest_path}")
        else:
            regen = json.loads(regen_manifest_path.read_text(encoding="utf-8"))
            comm = json.loads(committed_manifest.read_text(encoding="utf-8"))
            errors.extend(
                compare_manifests(regen, comm, grid_tol=grid_tol, region_tol=region_tol)
            )

    if has_pdfs:
        expected_commit_pdfs = sorted(
            spec.file for spec in FIXTURE_BY_ID.values() if spec.commit_eligible
        )
        missing_pdfs = sorted(set(expected_commit_pdfs) - set(committed_pdfs))
        extra_pdfs = sorted(set(committed_pdfs) - set(expected_commit_pdfs))
        if missing_pdfs:
            errors.append(f"Missing commit-eligible PDFs in {committed_pdfs_dir}: {missing_pdfs}")
        if extra_pdfs:
            errors.append(f"Unexpected or non-commit-eligible PDFs in {committed_pdfs_dir}: {extra_pdfs}")
        for name in sorted(set(expected_commit_pdfs) & set(committed_pdfs)):
            spec = FIXTURE_BY_ID[Path(name).stem]
            size = (committed_pdfs_dir / name).stat().st_size
            if size > spec.max_bytes:
                errors.append(
                    f"Committed PDF {name} exceeds max_bytes ({size:,} > {spec.max_bytes:,})"
                )

    return len(errors) == 0, errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--generated",
        type=Path,
        required=True,
        help="Directory containing newly regenerated manifest.json and pdfs/",
    )
    parser.add_argument(
        "--committed-manifest",
        type=Path,
        default=HERE / "manifest.json",
        help="Path to committed manifest.json (if present)",
    )
    parser.add_argument(
        "--committed-pdfs",
        type=Path,
        default=HERE / "generated",
        help="Directory of committed commit-eligible PDFs (if present)",
    )
    parser.add_argument(
        "--require-committed",
        action="store_true",
        help="Fail if committed manifest.json/PDFs have not been checked into git",
    )
    parser.add_argument(
        "--grid-tol",
        type=float,
        default=0.015,
        help="Maximum allowed per-tile ink drift between committed and regenerated manifest",
    )
    parser.add_argument(
        "--region-tol",
        type=float,
        default=0.02,
        help="Maximum allowed per-region ref_ink drift",
    )
    args = parser.parse_args(argv)

    passed, messages = check_stale(
        args.generated.resolve(),
        args.committed_manifest.resolve(),
        args.committed_pdfs.resolve(),
        require_committed=args.require_committed,
        grid_tol=args.grid_tol,
        region_tol=args.region_tol,
    )
    for msg in messages:
        stream = sys.stdout if passed else sys.stderr
        print(f"[check_stale] {msg}", file=stream)
    if passed and not messages:
        print("[check_stale] PASS: committed manifest and fixtures match regenerated corpus")
    return 0 if passed else 1


if __name__ == "__main__":
    raise SystemExit(main())
