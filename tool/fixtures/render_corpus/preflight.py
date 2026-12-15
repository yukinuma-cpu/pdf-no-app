"""Preflight verification for the render-correctness regression corpus.

Asserts intended PDF font facts for every fixture so a generator, font, or
TeX Live / LibreOffice / Chromium upgrade cannot silently alter a test case:
- Embedded vs non-embedded (``emb``)
- Subset flag and ``ABCDEF+`` 6-uppercase-letter subset prefix (``sub``)
- Encoding and vertical writing mode (``UniJIS-UCS2-V``, ``*-V``, ``Identity-V``)
- CIDSystemInfo ``/Ordering`` (``Japan1``, ``GB1``, ``CNS1``, ``Korea1``, ``Identity``)
- Page count and byte-size bounds
"""

from __future__ import annotations

import argparse
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from corpus_spec import CATEGORIES, FIXTURES, FixtureSpec, FontExpectation  # noqa: E402

SUBSET_PREFIX_RE = re.compile(r"^[A-Z]{6}\+")
PDFFONTS_LINE_RE = re.compile(
    r"^(?P<name>.+?)\s+"
    r"(?P<type>CID Type 0C|CID Type 0|CID TrueType|Type 1C|Type 1|Type 3|TrueType)\s+"
    r"(?P<encoding>.+?)\s+"
    r"(?P<emb>yes|no)\s+(?P<sub>yes|no)\s+(?P<uni>yes|no)\s+"
    r"(?P<obj>\d+)\s+(?P<gen>\d+)\s*$"
)
ORDERING_RE = re.compile(r"/Ordering\s*(?:\(([^)]+)\)|/([^\s/<>\[\]]+))")
DESCENDANT_REF_RE = re.compile(r"/DescendantFonts\s*\[\s*(\d+)\s+\d+\s+R")
CIDSYSTEMINFO_REF_RE = re.compile(r"/CIDSystemInfo\s+(\d+)\s+\d+\s+R")
PAGE_SIZE_RE = re.compile(r"^Page size:\s*([0-9.]+)\s*x\s*([0-9.]+)\s*pts", re.MULTILINE)
PAGES_RE = re.compile(r"^Pages:\s*(\d+)", re.MULTILINE)

CJK_ORDERINGS = frozenset({"Japan1", "GB1", "CNS1", "Korea1"})


def _run_tool(cmd: list[str]) -> str:
    completed = subprocess.run(
        cmd,
        check=False,
        capture_output=True,
        encoding="utf-8",
        errors="replace",
        timeout=60,
    )
    if completed.returncode != 0:
        detail = (completed.stderr or completed.stdout).strip()
        raise RuntimeError(f"{cmd[0]} failed ({completed.returncode}): {detail}")
    return completed.stdout


def parse_pdffonts_output(text: str) -> list[dict[str, Any]]:
    """Parse ``pdffonts`` stdout into structured font dictionaries."""
    fonts: list[dict[str, Any]] = []
    lines = text.splitlines()
    started = False
    for line in lines:
        if not started:
            if line.startswith("---"):
                started = True
            continue
        if not line.strip():
            continue
        match = PDFFONTS_LINE_RE.match(line)
        if not match:
            raise ValueError(f"Unrecognized pdffonts row: {line!r}")
        name = match.group("name").strip()
        encoding = match.group("encoding").strip()
        emb = match.group("emb") == "yes"
        sub = match.group("sub") == "yes"
        uni = match.group("uni") == "yes"
        obj_id = int(match.group("obj"))
        vertical = encoding.endswith("-V") or encoding == "Identity-V"
        fonts.append(
            {
                "name": name,
                "type": match.group("type").strip(),
                "encoding": encoding,
                "emb": emb,
                "sub": sub,
                "uni": uni,
                "object_id": obj_id,
                "cid_ordering": None,
                "vertical": vertical,
            }
        )
    return fonts


def extract_cid_ordering_from_object_text(obj_text: str) -> str | None:
    """Extract PDF ``/CIDSystemInfo /Ordering`` string from object text."""
    match = ORDERING_RE.search(obj_text)
    if not match:
        return None
    return match.group(1) or match.group(2)


def resolve_cid_ordering_mutool(pdf_path: Path, obj_id: int) -> str | None:
    """Resolve ``/CIDSystemInfo /Ordering`` for a font object using ``mutool show``."""
    if shutil.which("mutool") is None:
        return None
    obj_text = _run_tool(["mutool", "show", str(pdf_path), str(obj_id)])
    ordering = extract_cid_ordering_from_object_text(obj_text)
    if ordering:
        return ordering

    desc_match = DESCENDANT_REF_RE.search(obj_text)
    if desc_match:
        desc_text = _run_tool(["mutool", "show", str(pdf_path), desc_match.group(1)])
        ordering = extract_cid_ordering_from_object_text(desc_text)
        if ordering:
            return ordering
        csi_match = CIDSYSTEMINFO_REF_RE.search(desc_text)
        if csi_match:
            csi_text = _run_tool(["mutool", "show", str(pdf_path), csi_match.group(1)])
            return extract_cid_ordering_from_object_text(csi_text)

    csi_match = CIDSYSTEMINFO_REF_RE.search(obj_text)
    if csi_match:
        csi_text = _run_tool(["mutool", "show", str(pdf_path), csi_match.group(1)])
        return extract_cid_ordering_from_object_text(csi_text)
    return None


def inspect_pdf_pure_python_fallback(pdf_path: Path) -> dict[str, Any]:
    """Lightweight uncompressed-PDF inspector for local Windows tests without Poppler/MuPDF.

    Not a full PDF parser (does not decode PDF 1.5 ObjStm streams); intended only
    for local unit tests of ReportLab and pure-Python synthetic fixtures.
    """
    raw = pdf_path.read_bytes().decode("latin1")
    obj_pattern = re.compile(r"(\d+)\s+\d+\s+obj\b(.*?)\bendobj\b", re.DOTALL)
    objects: dict[int, str] = {int(m.group(1)): m.group(2) for m in obj_pattern.finditer(raw)}

    page_count = sum(
        1 for body in objects.values() if re.search(r"/Type\s*/Page\b(?!s)", body)
    )
    media_match = re.search(
        r"/MediaBox\s*\[\s*([0-9.-]+)\s+([0-9.-]+)\s+([0-9.-]+)\s+([0-9.-]+)\s*\]",
        raw,
    )
    if media_match:
        width_pt = float(media_match.group(3)) - float(media_match.group(1))
        height_pt = float(media_match.group(4)) - float(media_match.group(2))
    else:
        width_pt, height_pt = 595.28, 841.89

    fonts: list[dict[str, Any]] = []
    for obj_id, body in sorted(objects.items()):
        if not re.search(r"/Type\s*/Font\b", body):
            continue
        subtypes = re.findall(r"/Subtype\s*/([^\s/<>\[\]]+)", body)
        if not subtypes:
            continue
        subtype = "Type0" if "Type0" in subtypes else subtypes[0]
        if subtype in ("CIDFontType0", "CIDFontType2"):
            # Reported via parent Type0 font.
            continue
        base_m = re.search(r"/BaseFont\s*/([^\s/<>\[\]]+)", body)
        if not base_m:
            continue
        name = base_m.group(1)
        enc_m = re.search(r"/Encoding\s*/([^\s/<>\[\]]+)", body)
        encoding = enc_m.group(1) if enc_m else "Custom"
        if encoding == "WinAnsiEncoding":
            encoding = "WinAnsi"

        combined = body
        desc_ref = DESCENDANT_REF_RE.search(body)
        if desc_ref and int(desc_ref.group(1)) in objects:
            desc_body = objects[int(desc_ref.group(1))]
            combined += "\n" + desc_body
            fd_ref = re.search(r"/FontDescriptor\s+(\d+)\s+\d+\s+R", desc_body)
            if fd_ref and int(fd_ref.group(1)) in objects:
                combined += "\n" + objects[int(fd_ref.group(1))]
        else:
            fd_ref = re.search(r"/FontDescriptor\s+(\d+)\s+\d+\s+R", body)
            if fd_ref and int(fd_ref.group(1)) in objects:
                combined += "\n" + objects[int(fd_ref.group(1))]

        emb = bool(re.search(r"/FontFile[23]?\b", combined))
        sub = bool(SUBSET_PREFIX_RE.match(name))
        uni = "/ToUnicode" in body
        ordering = extract_cid_ordering_from_object_text(combined)
        vertical = encoding.endswith("-V") or encoding == "Identity-V"
        font_type = "CID Type 0" if subtype == "Type0" else ("Type 1" if subtype == "Type1" else subtype)
        if subtype == "Type0" and "/CIDFontType0C" in combined:
            font_type = "CID Type 0C"
        fonts.append(
            {
                "name": name,
                "type": font_type,
                "encoding": encoding,
                "emb": emb,
                "sub": sub,
                "uni": uni,
                "object_id": obj_id,
                "cid_ordering": ordering,
                "vertical": vertical,
            }
        )

    return {
        "page_count": page_count,
        "width_pt": round(width_pt, 2),
        "height_pt": round(height_pt, 2),
        "fonts": fonts,
        "inspector": "pure-python-fallback",
    }


def inspect_pdf(pdf_path: Path, allow_fallback: bool = False) -> dict[str, Any]:
    """Inspect a PDF using ``pdfinfo``, ``pdffonts``, and ``mutool show``."""
    has_poppler = shutil.which("pdffonts") is not None and shutil.which("pdfinfo") is not None
    if not has_poppler:
        if allow_fallback:
            return inspect_pdf_pure_python_fallback(pdf_path)
        raise RuntimeError("pdfinfo / pdffonts not found on PATH (install poppler-utils)")

    info_out = _run_tool(["pdfinfo", str(pdf_path)])
    pages_m = PAGES_RE.search(info_out)
    if not pages_m:
        raise RuntimeError(f"pdfinfo did not report Pages for {pdf_path}")
    page_count = int(pages_m.group(1))

    size_m = PAGE_SIZE_RE.search(info_out)
    width_pt = round(float(size_m.group(1)), 2) if size_m else 0.0
    height_pt = round(float(size_m.group(2)), 2) if size_m else 0.0

    fonts_out = _run_tool(["pdffonts", str(pdf_path)])
    fonts = parse_pdffonts_output(fonts_out)
    for font in fonts:
        if font["type"].startswith("CID"):
            font["cid_ordering"] = resolve_cid_ordering_mutool(pdf_path, font["object_id"])

    return {
        "page_count": page_count,
        "width_pt": width_pt,
        "height_pt": height_pt,
        "fonts": fonts,
        "inspector": "poppler+mupdf",
    }


def _matches_expectation(font: dict[str, Any], exp: FontExpectation) -> bool:
    if not re.search(exp.name_pattern, font["name"]):
        return False
    if font["emb"] != exp.emb:
        return False
    if exp.sub is not None and font["sub"] != exp.sub:
        return False
    if exp.encoding is not None and font["encoding"] != exp.encoding:
        return False
    if exp.cid_ordering is not None and font.get("cid_ordering") != exp.cid_ordering:
        return False
    if exp.vertical is not None and font["vertical"] != exp.vertical:
        return False
    return True


def verify_fixture(
    spec: FixtureSpec,
    pdf_path: Path,
    info: dict[str, Any],
) -> list[str]:
    """Return a list of preflight violation messages (empty list means pass)."""
    errors: list[str] = []
    if not pdf_path.is_file():
        return [f"{spec.id}: missing PDF file {pdf_path}"]

    size = pdf_path.stat().st_size
    if size <= 0:
        errors.append(f"{spec.id}: PDF file is empty")
    if size > spec.max_bytes:
        errors.append(
            f"{spec.id}: size {size:,} bytes exceeds limit {spec.max_bytes:,} bytes"
        )

    if info["page_count"] != spec.page_count:
        errors.append(
            f"{spec.id}: expected {spec.page_count} page(s), found {info['page_count']}"
        )

    fonts: list[dict[str, Any]] = info["fonts"]
    if not fonts:
        errors.append(f"{spec.id}: PDF contains no fonts")

    # Subset prefix consistency check on every font in the PDF.
    for font in fonts:
        has_prefix = bool(SUBSET_PREFIX_RE.match(font["name"]))
        if font["sub"] and not has_prefix:
            errors.append(
                f"{spec.id}: font {font['name']!r} marked sub=True without ABCDEF+ prefix"
            )
        if not font["sub"] and has_prefix:
            errors.append(
                f"{spec.id}: font {font['name']!r} has ABCDEF+ prefix but marked sub=False"
            )

    # Assert every required FontExpectation matched at least one font.
    for exp in spec.expected_fonts:
        if not any(_matches_expectation(font, exp) for font in fonts):
            errors.append(
                f"{spec.id}: no font matched expectation "
                f"(pattern={exp.name_pattern!r}, emb={exp.emb}, sub={exp.sub}, "
                f"encoding={exp.encoding!r}, cid_ordering={exp.cid_ordering!r}, "
                f"vertical={exp.vertical}); actual fonts={fonts}"
            )

    if spec.forbid_non_embedded:
        non_emb = [f["name"] for f in fonts if not f["emb"]]
        if non_emb:
            errors.append(
                f"{spec.id}: forbid_non_embedded=True, but found non-embedded fonts: {non_emb}"
            )

    if spec.require_non_embedded_cjk:
        has_non_emb_cjk = any(
            (not f["emb"])
            and (f.get("cid_ordering") in CJK_ORDERINGS or f["type"].startswith("CID"))
            for f in fonts
        )
        if not has_non_emb_cjk:
            errors.append(
                f"{spec.id}: require_non_embedded_cjk=True, but no non-embedded CJK CID font found"
            )

    return errors


def run_preflight(
    corpus_dir: Path,
    categories: list[str] | None = None,
    allow_fallback: bool = False,
) -> tuple[dict[str, Any], list[str]]:
    """Run preflight across all selected fixtures in ``corpus_dir``."""
    pdfs_dir = corpus_dir / "pdfs" if (corpus_dir / "pdfs").is_dir() else corpus_dir
    selected = [
        spec for spec in FIXTURES if categories is None or spec.category in categories
    ]

    report: dict[str, Any] = {"fixtures": {}}
    all_errors: list[str] = []

    for spec in selected:
        pdf_path = pdfs_dir / spec.file
        if not pdf_path.is_file():
            all_errors.append(f"{spec.id}: missing PDF file {pdf_path}")
            continue
        info = inspect_pdf(pdf_path, allow_fallback=allow_fallback)
        errors = verify_fixture(spec, pdf_path, info)
        all_errors.extend(errors)
        # Strip transient object_id from exported manifest metadata
        cleaned_fonts = [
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
        report["fixtures"][spec.id] = {
            "file": spec.file,
            "byte_size": pdf_path.stat().st_size,
            "page_count": info["page_count"],
            "width_pt": info["width_pt"],
            "height_pt": info["height_pt"],
            "fonts": cleaned_fonts,
            "inspector": info["inspector"],
            "passed": len(errors) == 0,
            "errors": errors,
        }

    return report, all_errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "corpus_dir",
        type=Path,
        help="Directory containing pdfs/ (or PDF files directly)",
    )
    parser.add_argument(
        "--only",
        nargs="+",
        choices=CATEGORIES,
        default=None,
        help="Verify only the selected fixture categories",
    )
    parser.add_argument(
        "--allow-fallback",
        action="store_true",
        help="Allow pure-Python uncompressed PDF fallback when pdfinfo/pdffonts are unavailable",
    )
    parser.add_argument(
        "--out",
        type=Path,
        default=None,
        help="Optional output path for preflight_report.json (default: <corpus_dir>/preflight_report.json)",
    )
    args = parser.parse_args(argv)

    corpus_dir: Path = args.corpus_dir.resolve()
    report, errors = run_preflight(
        corpus_dir,
        categories=args.only,
        allow_fallback=args.allow_fallback,
    )
    report_path = args.out or (corpus_dir / "preflight_report.json")
    report_path.write_text(
        json.dumps(report, indent=2, ensure_ascii=False, sort_keys=True) + "\n",
        encoding="utf-8",
        newline="\n",
    )

    for fid, entry in report["fixtures"].items():
        status = "PASS" if entry["passed"] else "FAIL"
        font_summary = ", ".join(
            f"{f['name']}(emb={int(f['emb'])},sub={int(f['sub'])},enc={f['encoding']},ord={f['cid_ordering']})"
            for f in entry["fonts"]
        )
        print(f"[preflight] {status} {fid} ({entry['byte_size']:,} B): {font_summary}")

    if errors:
        print("\nPreflight failures:", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
