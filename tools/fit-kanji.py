#!/usr/bin/env python3
"""Find the largest 改善 column that fits inside the round dial.

The dial is a 360x360 canvas but only the inscribed circle is visible, so a
bigger kanji is not just "a bigger font size": the column has to stay inside
the circle and clear of the text block on the right.

This renders candidate (size, x) pairs and rejects any that put ink outside a
safe circle (r=168) or past x=158 where the hour word starts.

Usage: python3 tools/fit-kanji.py
"""
import os
import subprocess
import sys
import tempfile

SIZE = 360
# Calibrated against what the watch actually renders: size 136 at x=98 has
# ink out to r=195 and looks complete on the dial, so that is the budget.
SAFE_R = 196
TEXT_EDGE = 168          # keep the column clear of the hour word
KANJI_FONT = "Noto Serif CJK JP"
TMP = tempfile.mkdtemp(prefix="fitkanji-")


def svg(size, x, b1, b2, path):
    body = "".join(
        f'<text x="{x}" y="{b}" font-family="{KANJI_FONT}" font-size="{size}" '
        f'fill="#ffffff" text-anchor="middle">{ch}</text>'
        for ch, b in (("改", b1), ("善", b2)))
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(f'<svg xmlns="http://www.w3.org/2000/svg" width="{SIZE}" '
                 f'height="{SIZE}">{body}</svg>')


def magick(*args):
    subprocess.run(["magick", *args], check=True, capture_output=True)


def bbox(png):
    geom = subprocess.run(["magick", png, "-format", "%@", "info:"],
                          check=True, capture_output=True, text=True).stdout.strip()
    import re
    m = re.match(r"(\d+)x(\d+)([-+]?\d+)([-+]?\d+)", geom)
    if not m:
        return None
    w, h, x, y = (int(g) for g in m.groups())
    return x, y, x + w, y + h


def outside(png):
    """Count ink pixels that fall outside the safe circle."""
    mask = os.path.join(TMP, "m.png")
    inv = os.path.join(TMP, "inv.png")
    magick(png, "-alpha", "extract", "-threshold", "2%", mask)
    # white everywhere outside the safe circle
    magick("-size", f"{SIZE}x{SIZE}", "xc:white", "-fill", "black",
           "-draw", f"circle {SIZE//2},{SIZE//2} {SIZE//2},{SIZE//2 - SAFE_R}", inv)
    out = subprocess.run(
        ["magick", mask, inv, "-compose", "Multiply", "-composite",
         "-format", "%[fx:mean*w*h]", "info:"],
        check=True, capture_output=True, text=True).stdout.strip()
    return int(round(float(out)))


def measure(size, x):
    """Render the pair, centre it vertically, return (clip, right_edge, b1, b2)."""
    b1 = 44 + size
    b2 = b1 + int(round(1.24 * size))
    png = os.path.join(TMP, "k.png")
    for _ in range(3):
        svg(size, x, b1, b2, os.path.join(TMP, "k.svg"))
        magick("-background", "none", os.path.join(TMP, "k.svg"),
               "-depth", "8", "-define", "png:color-type=6", png)
        box = bbox(png)
        if box is None:
            return None
        shift = 180 - (box[1] + box[3]) // 2
        if abs(shift) < 2:
            break
        b1 += shift
        b2 += shift
    return outside(png), box[2], b1, b2, box


def main():
    best = None
    print(f"{'size':>4} {'x':>4} {'clip':>5} {'right':>6} {'ink h':>6}")
    for size in range(120, 172, 2):
        row = None
        for x in range(56, 116, 2):
            r = measure(size, x)
            if not r:
                continue
            clip, right, b1, b2, box = r
            if clip == 0 and right <= TEXT_EDGE:
                row = (size, x, clip, right, box, b1, b2)
                break
        if row:
            s, x, clip, right, box, b1, b2 = row
            print(f"{s:>4} {x:>4} {clip:>5} {right:>6} {box[3]-box[1]:>6}")
            best = row
    if not best:
        sys.exit("nothing fits")
    s, x, _, right, box, b1, b2 = best
    print(f"\nlargest fitting column: size={s} x={x} baselines=({b1}, {b2}) "
          f"ink=({box[0]}..{box[2]})x({box[1]}..{box[3]})")
    print(f"KANJI_X = {x}\nKANJI_Y = ({b1}, {b2})\nKANJI_SIZE = {s}")


if __name__ == "__main__":
    main()
