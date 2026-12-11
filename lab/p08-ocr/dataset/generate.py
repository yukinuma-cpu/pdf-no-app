#!/usr/bin/env python3
"""Generate a deterministic Japanese OCR evaluation set using Pillow only."""
from __future__ import annotations

from io import BytesIO
import json
from pathlib import Path
import random

from PIL import Image, ImageDraw, ImageFilter, ImageFont


ROOT = Path(__file__).resolve().parent
REPO_ROOT = ROOT.parents[2]
OUT = ROOT / "out"
FONT_PATH = REPO_ROOT / "app" / "rust" / "assets" / "fonts" / "NotoSansJP-Regular.otf"
SEED = 20261211
CANVAS = (1200, 1000)
INK = (28, 31, 34)
PAPER = (255, 255, 252)

TOPICS = (
    "書類", "資料", "記録", "手順", "一覧", "番号", "予定", "項目",
    "内容", "結果", "確認", "検査", "図書", "表紙", "住所録", "作業",
)
OPENINGS = ("本資料では", "今日の記録は", "作業の前に", "検査担当者は", "図書室では")
ENDINGS = ("を確認します。", "を記録します。", "で整理します。", "にまとめます。", "を比較します。")
VERTICAL_PREFIXES = ("資料", "確認", "作業", "記録", "一覧", "検査", "図書")
VERTICAL_ENDINGS = ("を読む", "を確認", "を記録", "にまとめる", "を整理")
TABLE_VALUES = (
    "受付番号", "確認済", "資料一式", "作業中", "記録あり", "未処理",
    "検査後", "一覧表", "保管先", "更新済", "要確認", "完了",
    "分類A", "分類B", "分類C", "分類D", "午前", "午後", "本館", "別館",
)
ROTATED_VERTICAL = set("ー（）()「」『』【】〈〉《》〜―")
VERTICAL_GLYPHS = {
    "\u300c": "\ufe41",
    "\u300d": "\ufe42",
    "\u300e": "\ufe43",
    "\u300f": "\ufe44",
    "\uff08": "\ufe35",
    "\uff09": "\ufe36",
    "\u3001": "\ufe11",
    "\u3002": "\ufe12",
}


def font(size: int) -> ImageFont.FreeTypeFont:
    return ImageFont.truetype(str(FONT_PATH), size=size)


def make_line(rng: random.Random) -> str:
    return (
        rng.choice(OPENINGS)
        + rng.choice(TOPICS)
        + rng.choice(("を", "の", "に"))
        + rng.choice(TOPICS)
        + rng.choice(ENDINGS)
    )


def make_vertical_column(rng: random.Random) -> str:
    return (
        "「"
        + rng.choice(VERTICAL_PREFIXES)
        + "、"
        + rng.choice(TOPICS)
        + "」"
        + rng.choice(VERTICAL_ENDINGS)
        + "ー。"
    )


def draw_lines(
    image: Image.Image,
    lines: list[str],
    *,
    x: int = 70,
    y: int = 75,
    size: int = 34,
    line_gap: int | None = None,
) -> None:
    draw = ImageDraw.Draw(image)
    selected_font = font(size)
    gap = line_gap if line_gap is not None else size + 22
    for line in lines:
        draw.text((x, y), line, fill=INK, font=selected_font)
        y += gap


def draw_vertical_text(
    image: Image.Image,
    text: str,
    *,
    x: int,
    y: int,
    size: int,
    max_chars: int,
) -> None:
    """Draw a top-to-bottom column, approximating common vertical glyph forms."""
    draw = ImageDraw.Draw(image)
    selected_font = font(size)
    cell = size + 10
    for index, char in enumerate(text[:max_chars]):
        px = x
        py = y + index * cell
        vertical_char = VERTICAL_GLYPHS.get(char)
        if vertical_char is not None:
            mask = selected_font.getmask(vertical_char)
            missing_glyph = selected_font.getmask("\U0010FFFF")
            if mask.size != missing_glyph.size or bytes(mask) != bytes(missing_glyph):
                draw.text((px, py), vertical_char, fill=INK, font=selected_font)
                continue
        if char in "、。":
            # Japanese comma/full stop sit toward the upper-right in vertical text.
            draw.text((px + size // 5, py - size // 5), char, fill=INK, font=selected_font)
        elif char in ROTATED_VERTICAL:
            tile_size = size * 2
            tile = Image.new("RGBA", (tile_size, tile_size), (255, 255, 255, 0))
            tile_draw = ImageDraw.Draw(tile)
            box = tile_draw.textbbox((0, 0), char, font=selected_font)
            glyph_w, glyph_h = box[2] - box[0], box[3] - box[1]
            tile_draw.text(
                ((tile_size - glyph_w) / 2 - box[0], (tile_size - glyph_h) / 2 - box[1]),
                char,
                fill=INK + (255,),
                font=selected_font,
            )
            rotated = tile.rotate(90, resample=Image.Resampling.BICUBIC)
            image.paste(rotated, (px - (tile_size - cell) // 2, py - (tile_size - cell) // 2), rotated)
        else:
            draw.text((px, py), char, fill=INK, font=selected_font)


def draw_columns(image: Image.Image, columns: list[str], *, size: int = 32) -> None:
    cell = size + 10
    x = CANVAS[0] - 95
    for column in columns:
        draw_vertical_text(
            image,
            column,
            x=x,
            y=65,
            size=size,
            max_chars=(CANVAS[1] - 130) // cell,
        )
        x -= size + 40


def draw_table(image: Image.Image, rows: list[list[str]], *, size: int = 25) -> None:
    draw = ImageDraw.Draw(image)
    x0, y0 = 70, 220
    cell_w, cell_h = 265, 105
    selected_font = font(size)
    for row_index, row in enumerate(rows):
        for column_index, value in enumerate(row):
            left = x0 + column_index * cell_w
            top = y0 + row_index * cell_h
            draw.rectangle(
                (left, top, left + cell_w, top + cell_h),
                outline=(65, 69, 72),
                width=2,
            )
            box = draw.textbbox((0, 0), value, font=selected_font)
            text_w, text_h = box[2] - box[0], box[3] - box[1]
            draw.text(
                (left + (cell_w - text_w) / 2 - box[0], top + (cell_h - text_h) / 2 - box[1]),
                value,
                fill=INK,
                font=selected_font,
            )


def degrade_lowres(image: Image.Image, dpi: int, quality: int) -> Image.Image:
    scale = dpi / 300
    small_size = (max(1, round(image.width * scale)), max(1, round(image.height * scale)))
    small = image.resize(small_size, Image.Resampling.LANCZOS)
    buffer = BytesIO()
    small.save(buffer, format="JPEG", quality=quality, subsampling=2)
    buffer.seek(0)
    with Image.open(buffer) as compressed:
        return compressed.convert("RGB").resize(image.size, Image.Resampling.LANCZOS)


def add_scan_noise(image: Image.Image, rng: random.Random, level: int) -> Image.Image:
    specks = Image.new("RGB", image.size, PAPER)
    draw = ImageDraw.Draw(specks)
    count = 180 + level * 100
    for _ in range(count):
        x = rng.randrange(image.width)
        y = rng.randrange(image.height)
        shade = rng.randrange(150, 238)
        radius = rng.choice((1, 1, 2))
        draw.ellipse((x, y, x + radius, y + radius), fill=(shade, shade, shade))
    combined = Image.blend(image.convert("RGB"), specks, 0.06 + level * 0.015)
    combined = combined.filter(ImageFilter.GaussianBlur(radius=0.45 + level * 0.2))
    threshold = 205 + level * 5
    return combined.convert("L").point(lambda value: 255 if value > threshold else 0).convert("RGB")


def write_sample(
    category: str,
    sample_id: str,
    image: Image.Image,
    text: str,
    manifest: list[dict],
    *,
    writing_direction: str,
    dpi: int = 300,
    angle: float = 0,
    **metadata: object,
) -> None:
    directory = OUT / category
    directory.mkdir(parents=True, exist_ok=True)
    image_path = directory / f"{sample_id}.png"
    text_path = directory / f"{sample_id}.txt"
    image.save(image_path, format="PNG", dpi=(dpi, dpi))
    text_path.write_text(text + "\n", encoding="utf-8")
    manifest.append(
        {
            "id": sample_id,
            "category": category,
            "image": image_path.relative_to(OUT).as_posix(),
            "ground_truth": text_path.relative_to(OUT).as_posix(),
            "writing_direction": writing_direction,
            "dpi": dpi,
            "angle_degrees": angle,
            **metadata,
        }
    )


def main() -> None:
    if not FONT_PATH.is_file():
        raise SystemExit(f"同梱フォントが見つかりません: {FONT_PATH}")
    OUT.mkdir(parents=True, exist_ok=True)
    for category in ("horizontal", "vertical", "lowres", "skew", "multicolumn", "table", "noise"):
        for path in (OUT / category).glob("*"):
            if path.is_file() and path.suffix.lower() in {".png", ".txt"}:
                path.unlink()
    manifest: list[dict] = []

    rng = random.Random(SEED)
    sizes = (25, 30, 36, 42, 48)
    for index, size in enumerate(sizes, 1):
        image = Image.new("RGB", CANVAS, PAPER)
        lines = [make_line(rng) for _ in range(7)]
        draw_lines(image, lines, size=size, line_gap=size + 24)
        write_sample(
            "horizontal", f"horizontal_{index:03d}", image, "\n".join(lines), manifest,
            writing_direction="horizontal-ltr", font_size=size,
        )

    for index in range(1, 6):
        image = Image.new("RGB", CANVAS, PAPER)
        columns = [make_vertical_column(rng) for _ in range(7)]
        draw_columns(image, columns, size=34)
        write_sample(
            "vertical", f"vertical_{index:03d}", image, "\n".join(columns), manifest,
            writing_direction="vertical-rtl", column_order="right-to-left",
        )

    for index, (dpi, quality) in enumerate(((150, 48), (100, 38), (72, 30), (100, 25), (72, 42)), 1):
        image = Image.new("RGB", CANVAS, PAPER)
        lines = [make_line(rng) for _ in range(7)]
        draw_lines(image, lines, size=36)
        degraded = degrade_lowres(image, dpi, quality)
        write_sample(
            "lowres", f"lowres_{index:03d}", degraded, "\n".join(lines), manifest,
            writing_direction="horizontal-ltr", dpi=dpi, jpeg_quality=quality,
        )

    for index, angle in enumerate((2, -2, 5, -5, 10), 1):
        image = Image.new("RGB", CANVAS, PAPER)
        lines = [make_line(rng) for _ in range(7)]
        draw_lines(image, lines, size=36)
        skewed = image.rotate(
            angle,
            resample=Image.Resampling.BICUBIC,
            expand=False,
            fillcolor=PAPER,
        )
        write_sample(
            "skew", f"skew_{index:03d}", skewed, "\n".join(lines), manifest,
            writing_direction="horizontal-ltr", angle=angle,
        )

    for index in range(1, 6):
        if index % 2:
            image = Image.new("RGB", CANVAS, PAPER)
            left_lines = [make_line(rng) for _ in range(9)]
            right_lines = [make_line(rng) for _ in range(9)]
            draw_lines(image, left_lines, x=65, y=75, size=28, line_gap=42)
            draw_lines(image, right_lines, x=625, y=75, size=28, line_gap=42)
            text = "\n".join(left_lines + right_lines)
            write_sample(
                "multicolumn", f"multicolumn_{index:03d}", image, text, manifest,
                writing_direction="horizontal-ltr", columns=2, column_order="left-to-right",
            )
        else:
            image = Image.new("RGB", CANVAS, PAPER)
            columns = [make_vertical_column(rng) for _ in range(3)]
            draw_columns(image, columns, size=40)
            write_sample(
                "multicolumn", f"multicolumn_{index:03d}", image, "\n".join(columns), manifest,
                writing_direction="vertical-rtl", columns=3, column_order="right-to-left",
            )
    # Add a second pair so both layouts have at least two examples each.
    for index, vertical in ((6, True), (7, False), (8, True), (9, False), (10, True)):
        image = Image.new("RGB", CANVAS, PAPER)
        if vertical:
            columns = [make_vertical_column(rng) for _ in range(3)]
            draw_columns(image, columns, size=40)
            text, direction, order = "\n".join(columns), "vertical-rtl", "right-to-left"
        else:
            left_lines = [make_line(rng) for _ in range(9)]
            right_lines = [make_line(rng) for _ in range(9)]
            draw_lines(image, left_lines, x=65, y=75, size=28, line_gap=42)
            draw_lines(image, right_lines, x=625, y=75, size=28, line_gap=42)
            text, direction, order = "\n".join(left_lines + right_lines), "horizontal-ltr", "left-to-right"
        write_sample(
            "multicolumn", f"multicolumn_{index:03d}", image, text, manifest,
            writing_direction=direction, columns=3 if vertical else 2, column_order=order,
        )

    for index in range(1, 6):
        image = Image.new("RGB", CANVAS, PAPER)
        row_count = 3 if index % 2 else 4
        rows = [
            [rng.choice(TABLE_VALUES) for _ in range(4)]
            for _ in range(row_count)
        ]
        draw_table(image, rows, size=25)
        truth = "\n".join("\t".join(row) for row in rows)
        write_sample(
            "table", f"table_{index:03d}", image, truth, manifest,
            writing_direction="horizontal-ltr", rows=row_count, columns=4,
            cell_order="row-major", delimiter="tab",
        )

    for index in range(1, 6):
        image = Image.new("RGB", CANVAS, PAPER)
        lines = [make_line(rng) for _ in range(7)]
        draw_lines(image, lines, size=36)
        noisy = add_scan_noise(image, rng, index)
        write_sample(
            "noise", f"noise_{index:03d}", noisy, "\n".join(lines), manifest,
            writing_direction="horizontal-ltr", noise_level=index,
            effects=["specks", "blur", "binarization"],
        )

    (OUT / "manifest.json").write_text(
        json.dumps({"seed": SEED, "samples": manifest}, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    counts: dict[str, int] = {}
    for item in manifest:
        counts[item["category"]] = counts.get(item["category"], 0) + 1
    print(f"{len(manifest)} 枚生成: " + ", ".join(f"{key}={value}" for key, value in counts.items()))
    print(f"出力先: {OUT}")


if __name__ == "__main__":
    main()
