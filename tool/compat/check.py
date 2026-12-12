"""Check the PDFs produced by compat_samples, compat_forms, and compat_overlays."""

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
        detail = (completed.stderr or completed.stdout).strip()
        raise ValueError(f"{args[0]} exited {completed.returncode}: {detail}")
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


def count_changed_in_box(pixels, reference, width, x1, y1, x2, y2):
    # Only count pixels fully inside fractional rectangles.
    ix1, iy1, ix2, iy2 = math.ceil(x1), math.ceil(y1), math.floor(x2), math.floor(y2)
    changed = 0
    for y in range(iy1, iy2):
        for x in range(ix1, ix2):
            offset = (y * width + x) * 3
            if any(abs(pixels[i] - reference[i]) >= 16 for i in range(offset, offset + 3)):
                changed += 1
    return changed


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
    return count_changed_in_box(pixels, reference, width, x1, y1, x2, y2)


def form_raster_metrics(annotated, baseline, entry):
    width, height, pixels = ppm(annotated)
    other_width, other_height, reference = ppm(baseline)
    (x1, y1, x2, y2), expected_size = raster_bounds(entry)
    if (width, height) != (other_width, other_height) or (width, height) != expected_size:
        raise ValueError("rendered page size differs from the expected CropBox/rotation")
    if not (0 <= x1 < x2 <= width and 0 <= y1 < y2 <= height):
        raise ValueError("field rectangle lies outside the rendered page")

    metrics = {"full": count_changed_in_box(pixels, reference, width, x1, y1, x2, y2)}
    kind = entry["kind"]
    if kind in ("checkbox", "radio"):
        # Exclude the outer frame/circle stroke when verifying whether a
        # checkmark or inner radio dot is drawn.
        frac = 0.25 if kind == "checkbox" else 0.26
        inset = min(x2 - x1, y2 - y1) * frac
        metrics["interior"] = count_changed_in_box(
            pixels, reference, width, x1 + inset, y1 + inset, x2 - inset, y2 - inset
        )
    elif (
        entry.get("alignment") == 2
        and entry["rotation"] == 0
        and entry.get("field_rotation", 0) == 0
    ):
        mid = (x1 + x2) / 2.0
        metrics["left_half"] = count_changed_in_box(pixels, reference, width, x1, y1, mid, y2)
        metrics["right_half"] = count_changed_in_box(pixels, reference, width, mid, y1, x2, y2)
    return metrics


def render(viewer, pdf, page, output):
    if viewer == "Poppler":
        run("pdftoppm", "-r", "72", "-cropbox", "-f", str(page), "-l", str(page),
            "-singlefile", pdf, output.with_suffix(""))
    else:
        run("mutool", "draw", "-r", "72", "-F", "ppm", "-c", "rgb", "-o", output,
            pdf, str(page))


def inspect_text_appearance(item, join_lines=True):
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
    return ("\n" if join_lines else "").join(lines)


def normalize_value(value):
    if value is None:
        return None
    if isinstance(value, list):
        return [normalize_value(item) for item in value]
    return str(value).replace("\r\n", "\n").replace("\r", "\n")


def values_match(actual, expected):
    if isinstance(expected, list):
        if not isinstance(actual, list):
            actual = [] if actual in (None, "") else [actual]
        return normalize_value(actual) == normalize_value(expected)
    if isinstance(actual, list):
        actual = actual[0] if len(actual) == 1 else None
    return normalize_value(actual) == normalize_value(expected)


def rect_matches(actual, expected):
    return (
        isinstance(actual, list)
        and len(actual) == 4
        and all(abs(a - b) < 0.01 for a, b in zip(actual, expected))
    )


def raster_checks(viewer, directory, scratch, sample, errors):
    result = {"open": False, "draw": False}
    source = directory / sample["pdf"]
    baseline = directory / sample["baseline"]
    page = sample["page"]
    if viewer == "MuPDF":
        result.update(subtype=False, contents=False)
        if sample["appearance_text"] is not None:
            result["appearance_text"] = False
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
        if sample["appearance_text"] is not None:
            try:
                text = inspect_text_appearance(item)
                result["appearance_text"] = text == sample["appearance_text"]
                if not result["appearance_text"]:
                    errors.append(f"decoded appearance text was {text!r}")
            except (KeyError, ValueError) as exc:
                errors.append(f"invalid text appearance or ToUnicode map: {exc}")
    return result


def check_annotations(directory, samples):
    if not samples:
        raise ValueError("manifest contains no samples")

    details = []
    try:
        js_results = read_result("node", HERE / "pdfjs_check.mjs", directory)
    except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
        js_results = {}
        details.append(f"pdf.js: {exc}")

    rows = [
        "# PDF annotation compatibility",
        "",
        "| Viewer | Sample | Opens | Draws | Subtype | Contents | Rect | Appearance text |",
        "|---|---|---|---|---|---|---|---|",
    ]
    columns = ("open", "draw", "subtype", "contents", "rect", "appearance_text")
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
                    result = raster_checks(viewer, directory, Path(scratch), sample, errors)
                details.extend(f"{viewer} / {name}: {error}" for error in errors)
                failed |= bool(errors) or any(result.get(column) is False for column in columns)
                statuses = " | ".join(outcomes[result.get(column)] for column in columns)
                rows.append(f"| {viewer} | {name} | {statuses} |")
    if details:
        rows.extend(["", "## Diagnostics", "", "~~~text", *details, "~~~"])
    return "\n".join(rows) + "\n", failed


def evaluate_form_raster(metrics, entry, errors):
    kind = entry["kind"]
    expect_ink = entry["expect_ink"]
    if kind in ("checkbox", "radio"):
        interior = metrics["interior"]
        full = metrics["full"]
        if expect_ink:
            draw_ok = interior >= 12
            if not draw_ok:
                errors.append(f"only {interior} changed pixels inside {kind} interior")
            return draw_ok, None
        draw_ok = full >= 12
        if not draw_ok:
            errors.append(f"only {full} changed pixels in off-state {kind} /Rect")
        off_ok = interior == 0
        if not off_ok:
            errors.append(f"found {interior} unexpected ink pixels inside unchecked {kind}")
        return draw_ok, off_ok

    full = metrics["full"]
    if expect_ink:
        draw_ok = full >= 12
        if not draw_ok:
            errors.append(f"only {full} changed pixels in /Rect")
        elif "right_half" in metrics:
            if metrics["right_half"] < 12 or metrics["left_half"] > 0:
                draw_ok = False
                errors.append(
                    f"right-aligned text ink misaligned: left={metrics['left_half']}, "
                    f"right={metrics['right_half']}"
                )
        return draw_ok, None
    off_ok = full == 0
    if not off_ok:
        errors.append(f"found {full} unexpected ink pixels in empty field")
    return True, off_ok


def check_forms(directory, manifest, manifest_name):
    fields = manifest.get("fields", [])
    if not fields:
        raise ValueError("forms manifest contains no fields")

    source = directory / manifest["pdf"]
    baseline = directory / manifest["baseline"]
    details = []

    poppler_open = False
    try:
        run("pdfinfo", source)
        poppler_open = True
    except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
        details.append(f"Poppler / pdfinfo: {exc}")

    structure_ok = False
    try:
        run("qpdf", "--check", source)
        structure_ok = True
    except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
        details.append(f"qpdf --check: {exc}")

    mupdf_open = False
    mupdf_data = None
    try:
        mupdf_data = read_result("mutool", "run", HERE / "mupdf_check.js", "--forms", source)
        mupdf_open = True
    except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
        details.append(f"MuPDF / inspect: {exc}")

    try:
        js_results = read_result(
            "node", HERE / "pdfjs_check.mjs", "--forms", directory, manifest_name
        )
    except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
        js_results = {}
        details.append(f"pdf.js: {exc}")

    rows = [
        "# PDF form compatibility",
        "",
        "| Viewer | Field | Opens | Structure | NeedAppearances=false | Value | Rect | Draws | Off-state | Text |",
        "|---|---|---|---|---|---|---|---|---|---|",
    ]
    columns = (
        "open", "structure", "need_appearances_false", "value", "rect", "draw", "off_state", "text"
    )
    outcomes = {True: "PASS", False: "FAIL", None: "—"}
    failed = not structure_ok
    render_cache = {}

    def rendered_pair(viewer, scratch, page):
        key = (viewer, page)
        if key not in render_cache:
            filled_ppm = scratch / f"{viewer}-filled-p{page}.ppm"
            base_ppm = scratch / f"{viewer}-base-p{page}.ppm"
            try:
                render(viewer, source, page, filled_ppm)
                render(viewer, baseline, page, base_ppm)
                render_cache[key] = (filled_ppm, base_ppm, None)
            except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
                render_cache[key] = (None, None, str(exc))
        return render_cache[key]

    with tempfile.TemporaryDirectory() as scratch:
        scratch_path = Path(scratch)
        for entry in fields:
            sample = entry["sample"]
            page = entry["page"]
            for viewer in ("Poppler", "MuPDF", "pdf.js"):
                errors = []
                if viewer == "Poppler":
                    result = {
                        "open": poppler_open,
                        "structure": structure_ok,
                        "draw": False,
                    }
                    if not entry["expect_ink"]:
                        result["off_state"] = False
                    filled_ppm, base_ppm, render_err = rendered_pair(viewer, scratch_path, page)
                    if render_err:
                        errors.append(render_err)
                    else:
                        try:
                            metrics = form_raster_metrics(filled_ppm, base_ppm, entry)
                            draw_ok, off_ok = evaluate_form_raster(metrics, entry, errors)
                            result["draw"] = draw_ok
                            if off_ok is not None:
                                result["off_state"] = off_ok
                        except (OSError, ValueError) as exc:
                            errors.append(str(exc))
                elif viewer == "MuPDF":
                    result = {
                        "open": mupdf_open,
                        "need_appearances_false": False,
                        "value": False,
                        "rect": False,
                        "draw": False,
                    }
                    if not entry["expect_ink"]:
                        result["off_state"] = False
                    if entry.get("expected_display") is not None:
                        result["text"] = False

                    if mupdf_open and mupdf_data is not None:
                        need_ap_false = mupdf_data.get("need_appearances") is False
                        result["need_appearances_false"] = need_ap_false
                        if not need_ap_false:
                            errors.append("AcroForm /NeedAppearances must be false")
                        widgets = [
                            w for w in mupdf_data.get("widgets", [])
                            if w.get("page") == page and w.get("name") == entry["name"]
                        ]
                        matched = next(
                            (w for w in widgets if rect_matches(w.get("rect"), entry["rect"])),
                            widgets[0] if len(widgets) == 1 else None,
                        )
                        if matched is None:
                            errors.append(f"widget {entry['name']} not found on page {page}")
                        else:
                            result["rect"] = rect_matches(matched.get("rect"), entry["rect"])
                            if not result["rect"]:
                                errors.append(f"rect mismatch: {matched.get('rect')}")
                            val_ok = values_match(matched.get("value"), entry["expected_value"])
                            state_ok = (
                                entry.get("widget_state") is None
                                or matched.get("as_state") == entry["widget_state"]
                            )
                            ap_ok = bool(matched.get("has_ap"))
                            result["value"] = val_ok and state_ok and ap_ok
                            if not result["value"]:
                                errors.append(
                                    f"value/state/AP mismatch: V={matched.get('value')!r}, "
                                    f"AS={matched.get('as_state')!r}, has_ap={ap_ok}"
                                )
                            if entry.get("expected_display") is not None:
                                try:
                                    decoded = inspect_text_appearance(
                                        matched, join_lines=entry["kind"] != "comb"
                                    )
                                    result["text"] = decoded == entry["expected_display"]
                                    if not result["text"]:
                                        errors.append(f"decoded text was {decoded!r}")
                                except (KeyError, ValueError) as exc:
                                    errors.append(f"invalid appearance or ToUnicode map: {exc}")

                    filled_ppm, base_ppm, render_err = rendered_pair(viewer, scratch_path, page)
                    if render_err:
                        errors.append(render_err)
                    else:
                        try:
                            metrics = form_raster_metrics(filled_ppm, base_ppm, entry)
                            draw_ok, off_ok = evaluate_form_raster(metrics, entry, errors)
                            result["draw"] = draw_ok
                            if off_ok is not None:
                                result["off_state"] = off_ok
                        except (OSError, ValueError) as exc:
                            errors.append(str(exc))
                else:
                    fallback = {
                        "open": False,
                        "value": False,
                        "rect": False,
                        "draw": False,
                    }
                    if not entry["expect_ink"]:
                        fallback["off_state"] = False
                    result = js_results.get(sample, fallback)
                    if "error" in result:
                        errors.append(result["error"])

                details.extend(f"{viewer} / {sample}: {error}" for error in errors)
                failed |= bool(errors) or any(result.get(column) is False for column in columns)
                statuses = " | ".join(outcomes[result.get(column)] for column in columns)
                rows.append(f"| {viewer} | {sample} | {statuses} |")

    if details:
        rows.extend(["", "## Diagnostics", "", "~~~text", *details, "~~~"])
    return "\n".join(rows) + "\n", failed


def display_page_size(entry):
    left, bottom, right, top = entry["crop_box"]
    pdf_w, pdf_h = right - left, top - bottom
    rotation = entry["rotation"] % 360
    if rotation in (0, 180):
        return pdf_w, pdf_h
    if rotation in (90, 270):
        return pdf_h, pdf_w
    raise ValueError(f"unsupported fixture rotation {entry['rotation']}")


def display_box_to_raster(box, disp_h):
    dx1, dy1, dx2, dy2 = box
    return (dx1, disp_h - dy2, dx2, disp_h - dy1)


def inspect_overlay_box(pixels, reference, width, x1, y1, x2, y2, fg_rgb=None):
    ix1, iy1, ix2, iy2 = math.ceil(x1), math.ceil(y1), math.floor(x2), math.floor(y2)
    changed = 0
    max_alpha = None
    for y in range(iy1, iy2):
        for x in range(ix1, ix2):
            offset = (y * width + x) * 3
            if any(abs(pixels[i] - reference[i]) >= 16 for i in range(offset, offset + 3)):
                changed += 1
                if fg_rgb is not None:
                    best_denom = 0
                    best_alpha = None
                    for c in range(3):
                        denom = fg_rgb[c] - reference[offset + c]
                        if abs(denom) > abs(best_denom):
                            best_denom = denom
                            best_alpha = (pixels[offset + c] - reference[offset + c]) / denom
                    if abs(best_denom) >= 64 and best_alpha is not None:
                        if max_alpha is None or best_alpha > max_alpha:
                            max_alpha = best_alpha
    return changed, max_alpha


def overlay_raster_check(overlaid, baseline, entry, errors):
    width, height, pixels = ppm(overlaid)
    other_width, other_height, reference = ppm(baseline)
    disp_w, disp_h = display_page_size(entry)
    if (width, height) != (other_width, other_height) or (width, height) != (disp_w, disp_h):
        raise ValueError(
            f"rendered page size {(width, height)} differs from expected {(disp_w, disp_h)}"
        )

    opacity = entry.get("opacity")
    fg_rgb = None
    if opacity is not None:
        fg_rgb = [round(c * 255.0) for c in entry["color_rgb"]]

    boxes = entry.get("display_boxes", [])
    if not boxes:
        raise ValueError("overlay entry has no display_boxes")

    draw_ok = True
    alpha_ok = True if opacity is not None else None
    for idx, box in enumerate(boxes):
        x1, y1, x2, y2 = display_box_to_raster(box, disp_h)
        if not (0 <= x1 < x2 <= width and 0 <= y1 < y2 <= height):
            raise ValueError(f"display box {box} lies outside rendered page {(width, height)}")
        changed, max_alpha = inspect_overlay_box(pixels, reference, width, x1, y1, x2, y2, fg_rgb)
        if changed < 12:
            draw_ok = False
            errors.append(f"box[{idx}] {box}: only {changed} changed pixels")
        if opacity is not None:
            low = max(0.05, opacity - 0.20)
            high = min(0.85, opacity + 0.25)
            if max_alpha is None or not (low <= max_alpha <= high):
                alpha_ok = False
                errors.append(
                    f"box[{idx}] {box}: estimated max alpha {max_alpha} outside "
                    f"semi-transparent range [{low:.2f}, {high:.2f}] for opacity {opacity}"
                )
    return draw_ok, alpha_ok


def overlay_text_pattern(expected):
    parts = expected.split()
    body = r"\s*".join(re.escape(part) for part in parts)
    if parts and parts[0][0].isdigit():
        body = r"(?<!\d)" + body
    if parts and parts[-1][-1].isdigit():
        body = body + r"(?!\d)"
    return re.compile(body)


def verify_overlay_text(text, entry, errors):
    ok = True
    normalized = re.sub(r"\s+", " ", text)
    for expected in entry.get("expected_texts", []):
        if not overlay_text_pattern(expected).search(normalized):
            ok = False
            errors.append(
                f"expected text {expected!r} not found in extracted text {normalized!r}"
            )
    for forbidden in entry.get("forbidden_texts", []):
        if overlay_text_pattern(forbidden).search(normalized):
            ok = False
            errors.append(f"unexpected text {forbidden!r} found in extracted text")
    watermark = entry.get("watermark_text")
    if watermark:
        min_occ = entry.get("min_occurrences", 1)
        for ch in dict.fromkeys(c for c in watermark if not c.isspace()):
            count = text.count(ch)
            if count < min_occ:
                ok = False
                errors.append(
                    f"watermark character {ch!r} appeared {count} times (expected >= {min_occ})"
                )
    return ok


def check_qpdf_clean(source):
    completed = subprocess.run(
        ("qpdf", "--check", source),
        check=False,
        capture_output=True,
        encoding="utf-8",
        errors="replace",
        timeout=60,
    )
    combined = "\n".join(part for part in (completed.stdout, completed.stderr) if part).strip()
    if completed.returncode != 0:
        raise ValueError(f"qpdf --check exited {completed.returncode}: {combined}")
    if "WARNING:" in combined:
        raise ValueError(f"qpdf --check reported warnings: {combined}")


def check_overlays(directory, manifest, manifest_name):
    overlays = manifest.get("overlays", [])
    if not overlays:
        raise ValueError("overlays manifest contains no entries")

    source = directory / manifest["pdf"]
    baseline = directory / manifest["baseline"]
    details = []

    poppler_open = False
    try:
        run("pdfinfo", source)
        poppler_open = True
    except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
        details.append(f"Poppler / pdfinfo: {exc}")

    structure_ok = False
    try:
        check_qpdf_clean(source)
        structure_ok = True
    except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
        details.append(f"qpdf --check: {exc}")

    mupdf_open = False
    mupdf_pages = {}
    try:
        mupdf_data = read_result("mutool", "run", HERE / "mupdf_check.js", "--overlays", source)
        mupdf_pages = {item["page"]: item for item in mupdf_data.get("pages", [])}
        mupdf_open = True
    except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
        details.append(f"MuPDF / inspect: {exc}")

    try:
        js_results = read_result(
            "node", HERE / "pdfjs_check.mjs", "--overlays", directory, manifest_name
        )
    except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
        js_results = {}
        details.append(f"pdf.js: {exc}")

    rows = [
        "# PDF overlay compatibility",
        "",
        "| Viewer | Sample | Opens | Structure | Text | Draws | Semi-transparent |",
        "|---|---|---|---|---|---|---|",
    ]
    columns = ("open", "structure", "text", "draw", "alpha")
    outcomes = {True: "PASS", False: "FAIL", None: "—"}
    failed = not structure_ok
    render_cache = {}
    pdftotext_cache = {}

    def rendered_pair(viewer, scratch, page):
        key = (viewer, page)
        if key not in render_cache:
            overlaid_ppm = scratch / f"{viewer}-overlay-p{page}.ppm"
            base_ppm = scratch / f"{viewer}-base-p{page}.ppm"
            try:
                render(viewer, source, page, overlaid_ppm)
                render(viewer, baseline, page, base_ppm)
                render_cache[key] = (overlaid_ppm, base_ppm, None)
            except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
                render_cache[key] = (None, None, str(exc))
        return render_cache[key]

    def poppler_text(page):
        if page not in pdftotext_cache:
            try:
                text = run("pdftotext", "-enc", "UTF-8", "-f", str(page), "-l", str(page), source, "-")
                pdftotext_cache[page] = (text, None)
            except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
                pdftotext_cache[page] = (None, str(exc))
        return pdftotext_cache[page]

    with tempfile.TemporaryDirectory() as scratch:
        scratch_path = Path(scratch)
        for entry in overlays:
            sample = entry["sample"]
            page = entry["page"]
            opacity = entry.get("opacity")
            for viewer in ("Poppler", "MuPDF", "pdf.js"):
                errors = []
                if viewer == "Poppler":
                    result = {
                        "open": poppler_open,
                        "structure": structure_ok,
                        "text": False,
                        "draw": False,
                    }
                    if opacity is not None:
                        result["alpha"] = False

                    extracted, text_err = poppler_text(page)
                    if text_err:
                        errors.append(f"pdftotext: {text_err}")
                    else:
                        result["text"] = verify_overlay_text(extracted, entry, errors)

                    overlaid_ppm, base_ppm, render_err = rendered_pair(viewer, scratch_path, page)
                    if render_err:
                        errors.append(render_err)
                    else:
                        try:
                            draw_ok, alpha_ok = overlay_raster_check(
                                overlaid_ppm, base_ppm, entry, errors
                            )
                            result["draw"] = draw_ok
                            if alpha_ok is not None:
                                result["alpha"] = alpha_ok
                        except (OSError, ValueError) as exc:
                            errors.append(str(exc))
                elif viewer == "MuPDF":
                    result = {
                        "open": mupdf_open,
                        "text": False,
                        "draw": False,
                    }
                    if opacity is not None:
                        result["alpha"] = False

                    gs_ok = True
                    if mupdf_open:
                        page_info = mupdf_pages.get(page)
                        if page_info is None:
                            errors.append(f"page {page} missing from MuPDF output")
                            gs_ok = False
                        else:
                            text_ok = verify_overlay_text(page_info.get("text", ""), entry, errors)
                            if not page_info.get("has_embedded_tounicode"):
                                text_ok = False
                                errors.append("missing embedded Type0 font with ToUnicode on page")
                            result["text"] = text_ok
                            if opacity is not None:
                                states = page_info.get("ext_gstates", [])
                                gs_ok = any(
                                    isinstance(gs.get("ca"), (int, float))
                                    and isinstance(gs.get("CA"), (int, float))
                                    and abs(gs["ca"] - opacity) < 0.01
                                    and abs(gs["CA"] - opacity) < 0.01
                                    for gs in states
                                )
                                if not gs_ok:
                                    errors.append(
                                        f"missing ExtGState with ca/CA={opacity}: {states!r}"
                                    )
                    else:
                        gs_ok = False

                    overlaid_ppm, base_ppm, render_err = rendered_pair(viewer, scratch_path, page)
                    if render_err:
                        errors.append(render_err)
                    else:
                        try:
                            draw_ok, alpha_ok = overlay_raster_check(
                                overlaid_ppm, base_ppm, entry, errors
                            )
                            result["draw"] = draw_ok
                            if alpha_ok is not None:
                                result["alpha"] = alpha_ok and gs_ok
                        except (OSError, ValueError) as exc:
                            errors.append(str(exc))
                else:
                    fallback = {
                        "open": False,
                        "text": False,
                        "draw": False,
                    }
                    if opacity is not None:
                        fallback["alpha"] = False
                    result = js_results.get(sample, fallback)
                    if "error" in result:
                        errors.append(result["error"])

                details.extend(f"{viewer} / {sample}: {error}" for error in errors)
                failed |= bool(errors) or any(result.get(column) is False for column in columns)
                statuses = " | ".join(outcomes[result.get(column)] for column in columns)
                rows.append(f"| {viewer} | {sample} | {statuses} |")

    if details:
        rows.extend(["", "## Diagnostics", "", "~~~text", *details, "~~~"])
    return "\n".join(rows) + "\n", failed


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("samples", type=Path)
    parser.add_argument("--manifest", default="manifest.json")
    parser.add_argument("--report", type=Path)
    parser.add_argument("--append", action="store_true")
    args = parser.parse_args()

    manifest_path = args.samples / args.manifest
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    if isinstance(manifest, dict) and "fields" in manifest:
        report, failed = check_forms(args.samples, manifest, args.manifest)
    elif isinstance(manifest, dict) and "overlays" in manifest:
        report, failed = check_overlays(args.samples, manifest, args.manifest)
    else:
        report, failed = check_annotations(args.samples, manifest)

    if args.report:
        if args.append and args.report.is_file() and args.report.stat().st_size > 0:
            existing = args.report.read_text(encoding="utf-8")
            args.report.write_text(existing.rstrip("\n") + "\n\n" + report, encoding="utf-8")
        else:
            args.report.write_text(report, encoding="utf-8")
    # ジョブサマリーに加えてログにも出す（API からログで失敗内容を読めるように）。
    print(report, end="")
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
