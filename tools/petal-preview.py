#!/usr/bin/env python3
"""Render the petal design as a contact sheet, without touching the watch.

Top row: the real face at three points of the 30 s loop, so density and
coverage are judged in context. Bottom row: the four white accents magnified
10x, which is the only honest way to judge a 7-13 px sprite.

Usage: python3 tools/petal-preview.py [out.png]
"""
import importlib.util
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
FACE = os.path.join(ROOT, "wordclock", "theme", "out", "com.matrixzockt.wordclock")

spec = importlib.util.spec_from_file_location(
    "gen", os.path.join(ROOT, "wordclock", "theme", "gen.py"))
gen = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gen)

FRAMES = (0, 100, 200)
TILE = 300
ACCENTS = ("tip", "vein", "rim", "base")


def face_tile(frame, tmp, tag):
    out = os.path.join(tmp, "p")
    os.makedirs(out, exist_ok=True)
    gen.render("_p.png", out, gen.petal_layer(frame), background=False)
    png = os.path.join(tmp, f"face{tag}.png")
    # The face is grey pixels, so ImageMagick would classify it Grayscale and
    # flatten the petal colour away. Force RGB around the composite.
    subprocess.run(["magick", os.path.join(FACE, "bg.png"), "-colorspace", "sRGB",
                    os.path.join(FACE, "hour_02.png"), "-composite",
                    os.path.join(FACE, "mins_38.png"), "-composite",
                    os.path.join(out, "_p.png"), "-composite",
                    "-colorspace", "sRGB", "-resize", f"{TILE}x{TILE}", png],
                   check=True)
    return png


def accent_tile(accent, size, tmp, tag):
    """One sprite, cropped tight and blown up with nearest-neighbour pixels."""
    out = os.path.join(tmp, f"a{tag}")
    os.makedirs(out, exist_ok=True)
    x, y = 170, 160
    body = gen.petal_sprite(x, y, size, 255, 0.5,
                            gen.PETAL_PALETTES[2], accent)
    gen.render("_a.png", out, body, background=False)
    png = os.path.join(tmp, f"acc{tag}.png")
    # 40x40 window around a 12 px petal, then 4x with hard pixels.
    subprocess.run(["magick", os.path.join(out, "_a.png"),
                    "-crop", "44x44+146+146", "+repage",
                    "-filter", "point", "-resize", "600%",
                    "-background", "#141414", "-flatten",
                    "-bordercolor", "#141414", "-border", "8", png], check=True)
    return png


def label_row(tiles, names, tmp, tag):
    row = os.path.join(tmp, f"row{tag}.png")
    subprocess.run(["magick", *tiles, "+append", row], check=True)
    strip = os.path.join(tmp, f"lab{tag}.png")
    width = int(subprocess.run(["magick", row, "-format", "%w", "info:"],
                               check=True, capture_output=True, text=True).stdout)
    subprocess.run(["magick", "-size", f"{width}x34", "xc:#141414",
                    "-fill", "#e8e8e8", "-pointsize", "18", "-gravity", "west",
                    "-annotate", "+10+0", "   ".join(names), strip], check=True)
    block = os.path.join(tmp, f"block{tag}.png")
    subprocess.run(["magick", row, strip, "-background", "#141414",
                    "-append", block], check=True)
    return block


def main():
    dest = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
        ROOT, "wordclock", "design", "petals-options.png")
    tmp = tempfile.mkdtemp(prefix="petalprev-")

    faces = [face_tile(f, tmp, i) for i, f in enumerate(FRAMES)]
    n = len(gen.PETALS)
    face_label = (f"in context: {n} petals, 6-13 px, {gen.PETAL_FPS} fps, "
                  f"{gen.PETAL_LOOP:.0f} s loop")
    top = label_row(faces, [face_label], tmp, "face")

    close = [accent_tile(a, 12, tmp, i) for i, a in enumerate(ACCENTS)]
    close_label = "white accents, 12 px petal at 6x: " + " / ".join(ACCENTS)
    bottom = label_row(close, [close_label], tmp, "acc")

    subprocess.run(["magick", top, bottom, "-append", "-background", "#141414",
                    "-bordercolor", "#141414", "-border", "6", dest], check=True)
    print("wrote", dest)


if __name__ == "__main__":
    main()
