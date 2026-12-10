"""Check the PDFs produced by the compat_samples example."""

import argparse
import json
import math
import re
import subprocess
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
RESULT_PREFIX = "COMPAT_JSON "


def run(*args):
    completed = subprocess.run(
        args, check=False, capture_output=True, encoding="utf-8", errors="replace",
        timeout=60,
    )
    if completed.returncode:
        raise ValueError(f"{args[0]} exited {completed.returncode}: {completed.stderr.strip()}")
    return completed.stdout


def read_result(*args):
    output = run(*args)
    for line in output.splitlines():
        if line.startswith(RESULT_PREFIX):
            return json.loads(line[len(RESULT_PREFIX):])
    raise ValueError(f"{args[0]} produced no structured results: {output.strip()}")


def ppm(path):
    data = path.read_bytes()
    header = re.match(
        rb"P6(?:\s+|#[^\n]*\n)+(\d+)(?:\s+|#[^\n]*\n)+(\d+)"
        rb"(?:\s+|#[^\n]*\n)+255(?:\r\n|\s)",
        data,
    )
    if not header:
        raise ValueError(f"expected an 8-bit RGB PPM at {path}")
    width, height = map(int, header.groups())
    pixels = data[header.end():]
    if len(pixels) != width * height * 3:
        raise ValueError(f"unexpected PPM data size at {path}")
    return width, height, pixels


def raster_bounds(sample):
    left, bottom, right, top = sample["crop_box"]
    x1, y1, x2, y2 = sample["rect"]
    # At 72 dpi, each point is one pixel. Convert default PDF user space
    # (bottom-left origin) to raster coordinates (top-left origin).
    if sample["rotation"] == 90:
        return (y1 - bottom, x1 - left, y2 - bottom, x2 - left), (top - bottom, right - left)
    if sample["rotation"] == 0:
        return (x1 - left, top - y2, x2 - left, top - y1), (right - left, top - bottom)
    raise ValueError(f"unsupported fixture rotation {sample['rotation']}")


def changed_pixels(annotated, baseline, sample):
    width, height, pixels = ppm(annotated)
    other_width, other_height, reference = ppm(baseline)
    (x1, y1, x2, y2), expected_size = raster_bounds(sample)
    if (width, height) != (other_width, other_height) or (width, height) != expected_size:
        raise ValueError("rendered page size differs from the expected CropBox/rotation")
    if not (0 <= x1 < x2 <= width and 0 <= y1 < y2 <= height):
        raise ValueError("annotation rectangle lies outside the rendered page")
    if sample.get("subtype") == "Text" and sample["rotation"] != 0:
        # PDF 32000 12.5.6.4: 付箋（Text）は NoRotate/NoZoom として扱われ、回転ページでは
        # アイコンが正立のまま /Rect の左上を基点に描かれる（Poppler・MuPDF・Acrobat）。
        # そのため /Rect の外へはみ出す。/Rect の幅・高さ分だけ四方に広げた範囲で数える。
        w, h = x2 - x1, y2 - y1
        x1, y1 = max(0, x1 - w), max(0, y1 - h)
        x2, y2 = min(width, x2 + w), min(height, y2 + h)

    # Only count pixels fully inside fractional rectangles.
    x1, y1, x2, y2 = math.ceil(x1), math.ceil(y1), math.floor(x2), math.floor(y2)
    changed = 0
    for y in range(y1, y2):
        for x in range(x1, x2):
            offset = (y * width + x) * 3
            if any(abs(pixels[i] - reference[i]) >= 16 for i in range(offset, offset + 3)):
                changed += 1
    return changed


def render(viewer, pdf, page, output):
    if viewer == "Poppler":
        run("pdftoppm", "-r", "72", "-cropbox", "-f", str(page), "-l", str(page),
            "-singlefile", pdf, output.with_suffix(""))
    else:
        run("mutool", "draw", "-r", "72", "-F", "ppm", "-c", "rgb", "-o", output,
            pdf, str(page))


def inspect_freetext(item):
    # pdf.js page text extraction does not include display-only annotation
    # appearances. Decode the fixture's Identity-H hex Tj operands using
    # bfchar entries from that appearance's embedded font, without /Contents,
    # ActualText or any viewer font fallback.
    blocks = re.findall(r"beginbfchar\s+(.*?)\s+endbfchar", item.get("cmap", ""), re.S)
    mapping = {
        bytes.fromhex(cid): bytes.fromhex(unicode).decode("utf-16-be")
        for block in blocks
        for cid, unicode in re.findall(r"<([\da-fA-F]{4})>\s*<([\da-fA-F]+)>", block)
    }
    lines = []
    for operand in re.findall(r"<([\da-fA-F]+)>\s+Tj\b", item["appearance"]):
        encoded = bytes.fromhex(operand)
        lines.append("".join(mapping[encoded[i:i + 2]] for i in range(0, len(encoded), 2)))
    return "\n".join(lines)


def raster_checks(viewer, directory, scratch, sample, errors):
    result = {"open": False, "draw": False}
    source = directory / sample["pdf"]
    baseline = directory / sample["baseline"]
    page = sample["page"]
    if viewer == "MuPDF":
        result.update(subtype=False, contents=False)
        if sample["freetext"] is not None:
            result["freetext"] = False
    try:
        if viewer == "Poppler":
            run("pdfinfo", source)
        else:
            annotations = read_result("mutool", "run", HERE / "mupdf_check.js", source, str(page))
        result["open"] = True
    except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
        errors.append(str(exc))

    try:
        output = scratch / f"{viewer}-annotated.ppm"
        reference = scratch / f"{viewer}-{baseline.stem}-{page}.ppm"
        render(viewer, source, page, output)
        if not reference.is_file():
            render(viewer, baseline, page, reference)
        count = changed_pixels(output, reference, sample)
        result["draw"] = count >= 12
        if not result["draw"]:
            errors.append(f"only {count} changed pixels in /Rect")
    except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
        errors.append(str(exc))

    if viewer == "MuPDF" and result["open"]:
        if len(annotations) != 1:
            errors.append(f"expected one annotation, found {len(annotations)}")
            return result
        item = annotations[0]
        result.update(subtype=item["subtype"] == sample["subtype"],
                      contents=item["contents"] == sample["contents"])
        if sample["freetext"] is not None:
            try:
                text = inspect_freetext(item)
                result["freetext"] = text == sample["freetext"]
                if not result["freetext"]:
                    errors.append(f"decoded FreeText was {text!r}")
            except (KeyError, ValueError) as exc:
                errors.append(f"invalid FreeText appearance or ToUnicode map: {exc}")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("samples", type=Path)
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    samples = json.loads((args.samples / "manifest.json").read_text(encoding="utf-8"))
    if not samples:
        parser.error("manifest contains no samples")

    details = []
    try:
        js_results = read_result("node", HERE / "pdfjs_check.mjs", args.samples)
    except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
        js_results = {}
        details.append(f"pdf.js: {exc}")

    rows = [
        "# PDF annotation compatibility",
        "",
        "| Viewer | Sample | Opens | Draws | Subtype | Contents | Rect | FreeText text |",
        "|---|---|---|---|---|---|---|---|",
    ]
    columns = ("open", "draw", "subtype", "contents", "rect", "freetext")
    outcomes = {True: "PASS", False: "FAIL", None: "—"}
    failed = False
    with tempfile.TemporaryDirectory() as scratch:
        for sample in samples:
            name = sample["sample"]
            for viewer in ("Poppler", "MuPDF", "pdf.js"):
                errors = []
                if viewer == "pdf.js":
                    result = js_results.get(name, dict.fromkeys(columns[:-1], False))
                    if "error" in result:
                        errors.append(result["error"])
                else:
                    result = raster_checks(viewer, args.samples, Path(scratch), sample, errors)
                details.extend(f"{viewer} / {name}: {error}" for error in errors)
                failed |= bool(errors) or any(result.get(column) is False for column in columns)
                statuses = " | ".join(outcomes[result.get(column)] for column in columns)
                rows.append(f"| {viewer} | {name} | {statuses} |")
    if details:
        rows.extend(["", "## Diagnostics", "", "~~~text", *details, "~~~"])
    report = "\n".join(rows) + "\n"
    if args.report:
        args.report.write_text(report, encoding="utf-8")
    # ジョブサマリーに加えてログにも出す（API からログで失敗内容を読めるように）。
    print(report, end="")
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())

