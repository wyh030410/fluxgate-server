"""Draws the characters of the home page's headline as pixels (needs Pillow and Noto Sans SC):
python scripts/draw-headline.py NotoSansSC-VF.ttf

Writes src/components/headlineGlyphs.ts: for every character its width and its pixels as an SVG path, 30 high.
"""
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

LINES = ["让 Claude", "陪你写代码"]
SIZE, HEIGHT, BASE = 24, 30, 24

font = ImageFont.truetype(sys.argv[1], SIZE)
font.set_variation_by_axes([600])


def glyph(char):
    width = round(font.getlength(char))
    image = Image.new("L", (width, HEIGHT))
    ImageDraw.Draw(image).text((0, BASE), char, font=font, fill=255, anchor="ls")
    path = ""
    for y in range(HEIGHT):
        x = 0
        while x < width:
            start = x
            while x < width and image.getpixel((x, y)) >= 120:
                x += 1
            if x > start:
                path += f"M{start} {y}h{x - start}v1h-{x - start}z"
            x += 1
    return f"  '{char}': [{width}, '{path}'],\n"


chars = dict.fromkeys("".join(LINES).replace(" ", ""))
out = Path(__file__).parent.parent / "src/components/headlineGlyphs.ts"
out.write_text(
    "// Written by scripts/draw-headline.py.\n"
    f"export const HEADLINE = {LINES!r} as const\n"
    f"export const GLYPH_HEIGHT = {HEIGHT}\n"
    "export const GLYPHS: Record<string, [width: number, path: string]> = {\n" + "".join(map(glyph, chars)) + "}\n",
    encoding="utf8", newline="\n",
)
