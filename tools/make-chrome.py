#!/usr/bin/env python3
"""Rasterise the word clock's decorative chrome for use as a Facer image layer.

The geometry here is the SAME geometry wordclock/index.html draws in its
`chrome()` function and the same box the kanji sits in, so the image lines up
with the text layers pixel for pixel. Everything is expressed in the face's
own 360 x 360 coordinate space and scaled up once, so the PNG is a clean 2x
of the 320 x 320 Facer canvas (640 x 640).

    tools/make-chrome.py            # writes wordclock/chrome.svg + chrome.png

Run it after editing the chrome or the kanji blocks in index.html; the numbers
below have to be kept in step with them by hand (they are measured values, not
re-derived here).
"""

import math
import os
import shutil
import subprocess
import sys

FACE = 360.0          # design space, the watch's own pixel grid
OUT = 640             # 2x the 320 x 320 Facer canvas

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
FACE_DIR = os.path.join(ROOT, "wordclock")

# ---- the ensō, straight out of index.html's chrome() ----------------------
CX = CY = 180.0
R = 172.0
START = -74.0
SWEEP = 328.0
SEGMENTS = [
    (0.30, 1.0, 0.24),
    (0.34, 1.6, 0.36),
    (0.36, 2.2, 0.46),
    (0.36, 2.2, 0.46),
    (0.34, 1.6, 0.36),
    (0.30, 1.0, 0.24),
]

# ---- kanji box, measured from the rendered HTML face ----------------------
# spans are 16 px wide at 16 px/300; centres 167.5 and 192.5, baseline 318.
KANJI = [("改", 167.5), ("善", 192.5)]
KANJI_BASELINE = 318.0
KANJI_SIZE = 16.0
KANJI_OPACITY = 0.22
KANJI_FONT = "'Noto Sans CJK JP', 'Noto Sans JP', sans-serif"


def pt(r, deg):
    a = math.radians(deg)
    return CX + math.cos(a) * r, CY + math.sin(a) * r


def chrome_svg():
    parts = []
    t = 0.0
    for share, width, opacity in SEGMENTS:
        a1 = START + SWEEP * t
        a2 = a1 + SWEEP * share
        t += share
        x1, y1 = pt(R, a1)
        x2, y2 = pt(R, a2)
        parts.append(
            '<path d="M {:.2f} {:.2f} A {} {} 0 0 1 {:.2f} {:.2f}" '
            'fill="none" stroke="#ffffff" stroke-width="{}" '
            'stroke-linecap="round" opacity="{}"/>'.format(
                x1, y1, R, R, x2, y2, width, opacity)
        )

    # twelve faint ticks, just outside the stroke
    for i in range(12):
        a = (i / 12.0) * 360.0 - 90.0
        i1 = pt(176.0, a)
        i2 = pt(179.0, a)
        parts.append(
            '<line x1="{:.2f}" y1="{:.2f}" x2="{:.2f}" y2="{:.2f}" '
            'stroke="#ffffff" stroke-width="0.7" opacity="0.10"/>'.format(
                i1[0], i1[1], i2[0], i2[1])
        )

    # the seal, sitting in the opening of the stroke
    parts.append(
        '<circle cx="{:.2f}" cy="3.5" r="2.2" fill="#c8553d" opacity="0.85"/>'
        .format(CX)
    )

    # 改善, side by side: decoration, not a label
    for ch, x in KANJI:
        parts.append(
            '<text x="{:.2f}" y="{:.2f}" text-anchor="middle" '
            'font-family="{}" font-size="{}" font-weight="300" '
            'fill="#ffffff" opacity="{}">{}</text>'.format(
                x, KANJI_BASELINE, KANJI_FONT, KANJI_SIZE, KANJI_OPACITY, ch)
        )
    return "\n  ".join(parts)


def main():
    scale = OUT / FACE
    svg = (
        '<svg xmlns="http://www.w3.org/2000/svg" width="{o}" height="{o}" '
        'viewBox="0 0 {o} {o}">\n'
        '  <g transform="scale({s:.6f})">\n  {body}\n  </g>\n</svg>\n'
    ).format(o=OUT, s=scale, body=chrome_svg())

    svg_path = os.path.join(FACE_DIR, "chrome.svg")
    png_path = os.path.join(FACE_DIR, "chrome.png")
    flat_path = os.path.join(FACE_DIR, "chrome-flat.png")
    with open(svg_path, "w", encoding="utf-8") as f:
        f.write(svg)
    print("wrote", svg_path)

    if not shutil.which("rsvg-convert"):
        sys.exit("rsvg-convert not found; cannot rasterise")
    subprocess.run(
        ["rsvg-convert", "-w", str(OUT), "-h", str(OUT),
         "--background-color", "none", "-o", png_path, svg_path],
        check=True,
    )
    print("wrote {} ({} bytes)".format(png_path, os.path.getsize(png_path)))

    # Facer's uploader re-encodes the file and mangles a mostly-transparent
    # PNG (it kept only the top sliver of it), so the copy that goes into the
    # face is flattened onto the face's own black. Same picture on the watch,
    # but fully opaque, so there is no alpha for the optimiser to throw away.
    subprocess.run(
        ["magick", png_path, "-background", "#000000", "-alpha", "remove",
         "-alpha", "off", flat_path],
        check=True,
    )
    print("wrote {} ({} bytes)".format(flat_path, os.path.getsize(flat_path)))


if __name__ == "__main__":
    main()
