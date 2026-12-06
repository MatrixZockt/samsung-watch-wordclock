#!/usr/bin/env python3
"""Render the dial the way the watch actually shows it: round, at true size.

Every mock in this repo so far composited onto the full 360x360 square, so a
corner that sat 5 px from the rim looked like it had room. The panel is a
circle: the square canvas is a lie about the corners, and the corners are
exactly where the date strip and the temperature live.

  tools/face-preview.py                      # now, current reading, one tile
  tools/face-preview.py --temp -12 --out x.png
  tools/face-preview.py --scale 2 --bezel    # zoomed, with a rim
  tools/face-preview.py --fog mixed --fogframe 120   # a foggy dial

The composite is the face's own art in the ENGINE's order (bg, then fog, then
the falling strip, then hour + mins + date + temperature), so what it shows is
what the engine draws, minus the engine's own text rendering -- this face has
none. Two things are easy to get wrong here and both were:

  * petals go UNDER the type, not over it: the XML puts the petals group
    before hour/minutes/date/temp;
  * fog goes UNDER everything, and it never shares the dial with a falling
    strip: tools/season.sh puts the empty `clear` strip up whenever fog is on.
    So --fog means no petals -- a blossom preview with mist over it is a dial
    the watch never shows.

Options:
  --face DIR     built face directory (default wordclock/theme/out/<id>)
  --time H:M     12h hour/minute to draw (default: now)
  --date D       day of month to draw (default: today)
  --temp N       whole degrees, -40..55, or 'none' (default: -1)
  --petal N      petal frame 0..599 (default: 37)
  --fog DESIGN   fog design to draw under the type, e.g. mixed
  --fogframe N   fog frame 0..299 (default: 0)
  --scale N      integer upscale, point filter (default: 1 = true size)
  --bezel        draw the rim ring (the dial's edge is r=180)
  --out PATH     where to write (default tmp/preview.png)
"""
import argparse
import datetime
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FACE_ID = "com.matrixzockt.wordclock"
SIZE = 360
R = SIZE / 2.0


def magick(*args, check=True):
    return subprocess.run(["magick", *args], check=check)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--face", default=os.path.join(ROOT, "wordclock", "theme",
                                                  "out", FACE_ID))
    ap.add_argument("--time", default=None)
    ap.add_argument("--date", type=int, default=None)
    ap.add_argument("--temp", default="-1")
    ap.add_argument("--petal", type=int, default=37)
    ap.add_argument("--fog", default=None)
    ap.add_argument("--fogframe", type=int, default=0)
    ap.add_argument("--frost", action="store_true",
                    help="draw the ice (ice.png -- the frozen pane) under the type")
    ap.add_argument("--scale", type=int, default=1)
    ap.add_argument("--bezel", action="store_true")
    ap.add_argument("--out", default=os.path.join(ROOT, "tmp", "preview.png"))
    a = ap.parse_args()

    now = datetime.datetime.now()
    if a.time:
        hh, mm = (int(v) for v in a.time.split(":"))
    else:
        hh, mm = now.hour % 12, now.minute
    day = a.date if a.date is not None else now.day
    day = datetime.date(now.year, now.month, day)

    face = lambda n: os.path.join(a.face, n)
    # The engine's group order, top to bottom: bg, fog, petals, hour, minutes,
    # weekday, month, day, temp.
    layers = [face("bg.png")]
    # frost sits between the background and everything else (the XML's group
    # order is bg, frost, fog, petals, then the type) -- so a preview with
    # --frost is the -1 C dial the watch actually plays.
    if a.frost:
        # The frozen pane is a strip state now: the live petals_* names hold
        # ice.png when the dial is iced, so the preview draws that one picture.
        layers.append(face("ice.png"))
    if a.fog:
        layers.append(face("fog_%s_%03d.png" % (a.fog, a.fogframe)))
    else:
        layers.append(face("petals_%03d.png" % a.petal))
    layers += [face("hour_%02d.png" % (hh % 12)),
               face("mins_%02d.png" % mm),
               face("wd_%d.png" % ((day.weekday() + 1) % 7)),
               face("mon_%02d.png" % day.month),
               face("day_%02d.png" % day.day)]
    if a.temp != "none":
        t = int(a.temp)
        layers.append(face("temp_m%02d.png" % -t if t < 0
                           else "temp_p%02d.png" % t))

    missing = [p for p in layers if not os.path.exists(p)]
    if missing:
        sys.exit("missing art: %s (run: cd wordclock/theme && python3 gen.py)"
                 % ", ".join(os.path.basename(p) for p in missing))

    work = os.path.join(ROOT, "tmp", "_preview_work")
    os.makedirs(work, exist_ok=True)
    flat = os.path.join(work, "flat.png")
    cmd = [layers[0]]
    for p in layers[1:]:
        cmd += ["(", p, ")", "-composite"]
    magick(*cmd, "-colorspace", "sRGB", flat)

    # The panel is a circle: clip to r=180 with an antialiased edge, then put the
    # dial on a black card so the round shape is what you judge, not the square.
    mask = os.path.join(work, "mask.png")
    magick("-size", "%dx%d" % (SIZE, SIZE), "xc:none", "-fill", "white",
           "-draw", "circle %d,%d %d,0" % (R, R, R), mask)
    dial = os.path.join(work, "dial.png")
    magick(flat, mask, "-alpha", "off", "-compose", "copy_opacity",
           "-composite", dial)

    card = os.path.join(work, "card.png")
    magick("-size", "%dx%d" % (SIZE, SIZE), "xc:#0a0a0a", "(", dial, ")",
           "-composite", card)
    if a.bezel:
        magick(card, "-stroke", "#333333", "-strokewidth", "3", "-fill",
               "none", "-draw", "circle %d,%d %d,1.5" % (R, R, R), card)
    out = a.out if os.path.isabs(a.out) else os.path.join(ROOT, a.out)
    os.makedirs(os.path.dirname(out) or ".", exist_ok=True)
    if a.scale > 1:
        magick(card, "-filter", "point", "-resize", "%d00%%" % a.scale,
               "-colorspace", "sRGB", out)
    else:
        magick(card, "-colorspace", "sRGB", out)
    print(out)


if __name__ == "__main__":
    main()
