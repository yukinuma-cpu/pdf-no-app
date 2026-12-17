"""Project-authored test images for the Office/Google fixtures.

art_alpha.png: elliptical gradient with a transparent outside (alpha channel),
an opaque yellow box, a semi-transparent triangle and faint grid lines.
art_rgb.jpg: the same picture flattened on black, without alpha.

    python make_images.py <out_dir>
"""

import sys
from pathlib import Path

from PIL import Image, ImageDraw


def main(out_dir: Path) -> None:
    width, height = 360, 240
    image = Image.new("RGBA", (width, height), (0, 0, 0, 0))
    for y in range(height):
        for x in range(width):
            inside = (x - 180) ** 2 / 180**2 + (y - 120) ** 2 / 120**2 <= 1
            image.putpixel(
                (x, y),
                (
                    int(40 + 180 * x / width),
                    int(90 + 120 * y / height),
                    int(200 - 120 * x / width),
                    255 if inside else 0,
                ),
            )
    draw = ImageDraw.Draw(image)
    draw.rectangle([40, 40, 150, 120], fill=(255, 210, 0, 255), outline=(0, 0, 0, 255), width=3)
    draw.polygon([(250, 30), (330, 200), (170, 200)], fill=(200, 30, 60, 160))
    for i in range(0, width, 24):
        draw.line([(i, 0), (i, height)], fill=(255, 255, 255, 90), width=1)
    draw.text((60, 150), "PDF test 2026", fill=(0, 0, 0, 255))
    out_dir.mkdir(parents=True, exist_ok=True)
    image.save(out_dir / "art_alpha.png")
    image.convert("RGB").save(out_dir / "art_rgb.jpg", quality=85)


if __name__ == "__main__":
    main(Path(sys.argv[1]))
