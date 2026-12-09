#!/usr/bin/env python3
"""Imports a new Solderbird logo and remakes every image made from it.

Usage: python3 Tools/icon/import-logo.py <logo.png>
(or Tools/icon/solderbird.png itself, to remake the images from the master)

The logo is a transparent PNG of the bird. Only its shape is kept: the
large connected parts (body, wing, pads) at their edges' transparency,
with faint specks and ghost marks dropped, all in Solderbird pink #F12275.
Then it writes:

- Tools/icon/solderbird.png: the master, cropped (make-icon.swift draws the
  Mac icon from it; run `swift Tools/icon/make-icon.swift
  App/Resources/Assets.xcassets/AppIcon.appiconset` after this)
- Web/app/public/solderbird.png: the web app's logo
- Web/app/src/app/favicon.ico, icon.png and apple-icon.png: its favicons
  (all the white bird on solid Solderbird pink)
  (Next.js links them by name), and public/icon-192.png and icon-512.png
  for installing it (app/manifest.ts)
- Web/site/public/: solderbird.com's logo, favicon.ico, icon-192.png,
  icon-512.png and apple-touch-icon.png
"""

import sys
from pathlib import Path

from PIL import Image

PINK = (241, 34, 117)  # #F12275, Solderbird's pink
ROOT = Path(__file__).resolve().parents[2]


def shape(path: Path) -> Image.Image:
    """The logo's alpha, without specks: parts under 0.5% of the area go."""
    alpha = Image.open(path).convert("RGBA").getchannel("A")
    width, height = alpha.size
    pixels = alpha.load()
    seen = bytearray(width * height)
    keep = Image.new("L", alpha.size, 0)
    out = keep.load()
    total = width * height
    for y in range(height):
        for x in range(width):
            if pixels[x, y] <= 8 or seen[y * width + x]:
                continue
            part, queue = [], [(x, y)]
            seen[y * width + x] = 1
            while queue:
                cx, cy = queue.pop()
                part.append((cx, cy))
                for nx, ny in ((cx + 1, cy), (cx - 1, cy), (cx, cy + 1), (cx, cy - 1)):
                    if 0 <= nx < width and 0 <= ny < height and not seen[ny * width + nx] and pixels[nx, ny] > 8:
                        seen[ny * width + nx] = 1
                        queue.append((nx, ny))
            if len(part) > total * 0.0005:
                for px, py in part:
                    out[px, py] = pixels[px, py]
    return keep.crop(keep.getbbox())


def pink(mask: Image.Image) -> Image.Image:
    image = Image.new("RGBA", mask.size, PINK + (255,))
    image.putalpha(mask)
    return image


def scaled(mask: Image.Image, width: int) -> Image.Image:
    return mask.resize((width, round(mask.size[1] * width / mask.size[0])), Image.LANCZOS)


def square(mask: Image.Image, size: int, padding: int) -> Image.Image:
    inner = size - 2 * padding
    scale = inner / max(mask.size)
    small = mask.resize((round(mask.size[0] * scale), round(mask.size[1] * scale)), Image.LANCZOS)
    canvas = Image.new("L", (size, size), 0)
    canvas.paste(small, ((size - small.size[0]) // 2, (size - small.size[1]) // 2))
    return canvas


def touch_icon(mask: Image.Image, size: int = 180) -> Image.Image:
    """Full-bleed icon (home screen, install, emails, social avatars): the
    bird in white on solid Solderbird pink, no gradient."""
    icon = Image.new("RGB", (size, size), PINK)
    width = round(size * 0.66)
    bird = scaled(mask, width)
    icon.paste((255, 255, 255), ((size - bird.size[0]) // 2, (size - bird.size[1]) // 2), bird)
    return icon


def tab_icon(mask: Image.Image, size: int) -> Image.Image:
    """Browser tab icon: the touch icon on a rounded square, transparent
    outside, so it reads as a tile next to other sites' icons."""
    from PIL import ImageDraw

    big = size * 4
    corners = Image.new("L", (big, big), 0)
    ImageDraw.Draw(corners).rounded_rectangle((0, 0, big - 1, big - 1), radius=round(big * 0.22), fill=255)
    tile = Image.new("RGBA", (size, size), PINK + (255,))
    width = round(size * 0.74)
    bird = scaled(mask, width)
    tile.paste((255, 255, 255, 255), ((size - bird.size[0]) // 2, (size - bird.size[1]) // 2), bird)
    tile.putalpha(corners.resize((size, size), Image.LANCZOS))
    return tile


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    mask = shape(Path(sys.argv[1]))
    outputs = {
        "Tools/icon/solderbird.png": pink(mask),
        "Web/app/public/solderbird.png": pink(scaled(mask, 520)),
        "Web/app/src/app/icon.png": tab_icon(mask, 512),
        "Web/app/src/app/apple-icon.png": touch_icon(mask),
        "Web/site/public/solderbird.png": pink(scaled(mask, 720)),
        "Web/site/public/apple-touch-icon.png": touch_icon(mask),
        # Install icons fill their square (Android masks them to its shape).
        "Web/site/public/icon-192.png": touch_icon(mask, 192),
        "Web/site/public/icon-512.png": touch_icon(mask, 512),
        "Web/app/public/icon-192.png": touch_icon(mask, 192),
        "Web/app/public/icon-512.png": touch_icon(mask, 512),
    }
    for name, image in outputs.items():
        image.save(ROOT / name, optimize=True)
        print(f"{name}  {image.size[0]}×{image.size[1]}")
    # Browser tabs: the white bird on a solid pink tile, at 16, 32 and 48 px.
    tab = tab_icon(mask, 256)
    for name in ("Web/app/src/app/favicon.ico", "Web/site/public/favicon.ico"):
        tab.save(ROOT / name, sizes=[(16, 16), (32, 32), (48, 48)])
        print(f"{name}  16, 32, 48")


if __name__ == "__main__":
    main()
