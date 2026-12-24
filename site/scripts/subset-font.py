"""Rebuilds src/assets/heading.woff2, the serif font of the headings, with only the characters the site uses.

    pip install fonttools brotli
    python scripts/subset-font.py /path/to/NotoSerifSC-VF.ttf

Run it when site-check says that the font lacks a character. Noto Serif SC is under the SIL Open Font
License 1.1; the copyright and licence stay readable in the font's name table.
"""
import pathlib
import subprocess
import sys
import tempfile

site = pathlib.Path(__file__).resolve().parent.parent
files = [f for f in (site / "src").rglob("*") if f.suffix in (".ts", ".tsx", ".html")]
used = {c for f in files for c in f.read_text("utf-8") if ord(c) > 0x2000} | {chr(i) for i in range(32, 127)}
glyphs = site / "src/assets/heading-glyphs.txt"
glyphs.write_text("".join(sorted(used)) + "\n", "utf-8", newline="\n")
with tempfile.TemporaryDirectory() as tmp:
    font = pathlib.Path(tmp, "font.ttf")
    subprocess.check_call([sys.executable, "-m", "fontTools.varLib.instancer", sys.argv[1], "wght=500:700", "-o", font, "-q"])
    subprocess.check_call([
        sys.executable, "-m", "fontTools.subset", font, f"--text-file={glyphs}", "--flavor=woff2", "--name-IDs=*",
        "--layout-features=kern,palt", f"--output-file={site / 'src/assets/heading.woff2'}",
    ])
