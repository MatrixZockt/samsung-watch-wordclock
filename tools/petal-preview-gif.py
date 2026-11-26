#!/usr/bin/env python3
"""Animated preview of the shipping petals, at the watch's real frame rate.

The face plays its petal frames with <image-set delay>, currently 90 frames at
333 ms each: 3 fps, one 30 s loop. This gif uses the same frames at the same
delay, so the motion here is the motion on the watch -- including the 3 fps
stepping, which is the point of the lower rate.

Usage: python3 tools/petal-preview-gif.py [out.gif]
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

TILE = 300
FRAMES = gen.PETAL_FRAMES   # the whole loop: 90 frames at 3 fps
STEP = 1
# ImageMagick's -delay is in 1/100 s, not ms: 33 = 330 ms, the closest the gif
# format can get to the watch's 333 ms (1% fast, invisible over a slow drift).
DELAY = round(100 / gen.PETAL_FPS)


def main():
    dest = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
        ROOT, "wordclock", "design", "petals-motion.gif")
    tmp = tempfile.mkdtemp(prefix="petalgif-")

    # Keep the face at native 360 so the petal layer lines up, and only shrink
    # after compositing.
    base = os.path.join(tmp, "base.png")
    # -colorspace sRGB keeps the frame RGB: the face is all grey pixels, so
    # ImageMagick would otherwise treat it as Grayscale and grey the petals.
    subprocess.run(["magick", os.path.join(FACE, "bg.png"),
                    os.path.join(FACE, "hour_02.png"), "-composite",
                    os.path.join(FACE, "mins_38.png"), "-composite",
                    "-colorspace", "sRGB", base], check=True)

    out = os.path.join(tmp, "layer")
    os.makedirs(out, exist_ok=True)
    frames = []
    for i in range(FRAMES):
        f = (i * STEP) % gen.PETAL_FRAMES
        gen.render("_p.png", out, gen.petal_layer(f), background=False)
        png = os.path.join(tmp, f"f{i:02d}.png")
        subprocess.run(["magick", base, "-colorspace", "sRGB",
                        os.path.join(out, "_p.png"), "-composite",
                        "-colorspace", "sRGB", "-resize", f"{TILE}x{TILE}",
                        png], check=True)
        frames.append(png)
        if i % 20 == 0:
            print(f"  frame {i}/{FRAMES}", flush=True)

    # No -layers Optimize: it rewrites frame canvases and breaks the layout.
    subprocess.run(["magick", "-delay", str(DELAY), "-loop", "0", *frames,
                    "-colors", "160", dest], check=True)
    print("wrote", dest)


if __name__ == "__main__":
    main()
