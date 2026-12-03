#!/usr/bin/env python3
"""Draw the fog overlay designs for the word clock.

    tools/fog-art.py <out dir> [style ...]        # write the art
    tools/fog-art.py --measure <out dir>          # mean/max alpha per design
    tools/fog-art.py --seam <out dir>             # does the strip loop?
    tools/fog-art.py --draw <out dir> [style ...] # same as the default

Why this is a raster field and not SVG shapes: every attempt to DRAW fog was
readable as the shape that drew it. Widely stroked circles came out as
CONCENTRIC RINGS; wavy shelves came out as BLINDS; blurred strands came out as
SCRATCHES. A shape has an edge by definition, and fog has none. The opposite
failure was the first design, one even veil over the whole pane: even from edge
to edge in every frame, which is what a DIMMED DISPLAY looks like.

So the density is a smooth noise field: no shape, no edge, and (because the
octaves are wider than they are tall) banks that lie the way fog lies. Every
design carries the same AMOUNT of haze -- calibrated to the same mean alpha --
so the choice is about its structure, not about how dark the pane gets.

Four designs are ANIMATED, as a strip the face engine plays itself:

  * each octave ORBITS a closed ellipse of the loop instead of sliding:
    cosine in u, sine in v, at different phases per octave, so the fine
    texture travels further than the coarse banks and the field also changes
    shape. cos(0) = cos(2 pi), so phase 0 and phase 1 are the same coordinate
    exactly and the strip cannot seam (the measurement that forced this is in
    sway_offsets: a slide of a fraction of a pane per loop snapped the
    pattern back by 10/255 at the seam);
  * two independent worlds are cross-faded, so banks thicken and thin instead
    of sliding rigidly past (at the loop ends the weight is 0, so the last frame
    is the first);
  * every frame is re-normalised to the design's mean alpha, so the pane does
    not pulse brighter and darker as the fog moves -- the breathing that is
    there is deliberate and small.

At 4 fps every frame was HELD for 250 ms, and a held frame reads as a
slideshow however small the step inside it. The strip is 15 fps now: the point
of the rate is that a fraction of a cell of motion per frame is seamless,
where the same motion cut into quarter-second stills is not.
"""
import math
import os
import random
import subprocess
import sys

SIZE = 360
FIELD = 90                      # the density is computed here, then drawn up
INK = "#dbe6ee"                 # pale, cold: fog is scattered light, not grey

# Animation: 300 frames at 15 fps is a 20-second loop. Fog must not race --
# the point is that it is barely moving, the way it is barely moving outside --
# but the rate has to be well above the point where a step reads as a step.
FOG_FRAMES = 300
FOG_FPS = 15

# plan:   (cells across, cells down, weight) per octave. Fewer cells across
#         than down makes each cell wider than it is tall -- the way fog banks
#         lie.
# lo/hi:  where the fog becomes visible at all, and where it is at its
#         thickest. Without `lo` every pixel is a little grey: a wash again.
# fall:   opacity at the top and at the bottom. It is densest low, because fog
#         lies in the street and thins upward.
# sway:   how far the texture TRAVELS BACK AND FORTH per loop, as a fraction
#         of the pane (u, v). A one-way slide cannot loop -- see the note on
#         the seam below -- but a sway ends where it started, so it can.
# target: the mean alpha of the design, 0..255. Equal across designs so they
#         differ in structure, not in amount.
DESIGNS = {
    "banks": dict(
        plan=[(2, 4, 1.0), (4, 8, 0.55), (8, 16, 0.30), (16, 28, 0.16)],
        lo=0.40, hi=0.92, fall=(0.35, 1.00), sway=(0.05, 0.04), target=13.0),
    "drift": dict(
        plan=[(2, 3, 1.0), (4, 6, 0.50), (8, 12, 0.25)],
        lo=0.44, hi=0.95, fall=(0.55, 1.00), sway=(0.08, 0.12), target=10.0),
    "ground": dict(
        plan=[(2, 3, 1.0), (4, 6, 0.55), (8, 12, 0.28), (16, 24, 0.12)],
        lo=0.28, hi=0.86, fall=(0.00, 1.00), sway=(0.0, 0.0), target=20.0),
    "wisps": dict(
        plan=[(3, 3, 1.0), (6, 6, 0.60), (12, 12, 0.35), (24, 24, 0.20)],
        lo=0.48, hi=1.00, fall=(0.45, 1.00), sway=(0.09, 0.09), target=8.0),#   All three structures in one layer: banks, strands and filaments, at
    # about four fifths of `banks`' mean so more of it shows, and with the
    # coarsest octave at 3 cells rather than 2 -- one bank across the pane is
    # a single cloud over the kanji, several cells are banks you can follow.
    # A lower floor lets the mid octaves cross the threshold too, and a shear
    # so the fine octaves lie along a moving diagonal.
    "mixed": dict(
        plan=[(3, 5, 0.60), (6, 9, 0.55), (12, 18, 0.40), (24, 26, 0.22)],
        lo=0.42, hi=0.96, fall=(0.30, 0.95), sway=(0.13, 0.10), shear=0.30,
        gamma=1.15, target=10.5, morph=0.55, ceiling=0.40),
}
# The first design, kept only so the difference can be seen: a vertical wash
# plus six wide blobs, even from edge to edge. It needs no calibration --
# being flat is what is wrong with it -- and it does not animate.
VEIL_TARGET = 30.8
STYLES = ("banks", "drift", "ground", "wisps", "mixed", "veil")
ANIMATED = ("banks", "drift", "wisps", "mixed")
DEFAULT = "banks"


def smoothstep(t):
    return t * t * (3.0 - 2.0 * t)


def lattice(rnd, nx, ny):
    """A PERIODIC lattice: the last row and column repeat the first.

    That is what makes the loop possible. Sampling one whole cell to the left
    lands on the same values again, so a frame shifted by n cells is the same
    picture, and the strip joins itself with no visible cut.
    """
    grid = [[rnd.random() for _ in range(nx)] for _ in range(ny)]
    for row in grid:
        row.append(row[0])
    grid.append(list(grid[0]))
    return grid


def sample(grid, u, v):
    """Bilinear sample of a periodic lattice, smoothed: no creases."""
    ny = len(grid) - 1
    nx = len(grid[0]) - 1
    x = (u % 1.0) * nx
    y = (v % 1.0) * ny
    x0 = int(x) % nx
    y0 = int(y) % ny
    fx = smoothstep(x - int(x))
    fy = smoothstep(y - int(y))
    top = grid[y0][x0] * (1 - fx) + grid[y0][x0 + 1] * fx
    bot = grid[y0 + 1][x0] * (1 - fx) + grid[y0 + 1][x0 + 1] * fx
    return top * (1 - fy) + bot * fy


_WORLDS = {}
_SWAY = {}


def sway_offsets(style, which, nx, phase, sway):
    """Where one octave sits at `phase`: a closed, seamless wander.

    A one-way drift cannot loop. The strip used to slide by a fraction of a
    pane per loop, and measured on the finished frames, frame 299 -> frame 0
    moved 10/255 of alpha on average while two neighbouring frames moved
    0.05/255: the mist snapped to a new pattern every 20 seconds, and that is
    the "end" the eye catches. A periodic noise field only repeats after a
    WHOLE pane (>\u2026 360 px), and a pane per 20 s is a fog race, not fog.

    So each octave ORBITS instead of sliding: cosine in u and sine in v, at
    its own phase per octave, so the path is a closed ellipse of the loop.
    cos(0) == cos(2 pi) and sin(0) == sin(2 pi), so phase 0 and phase 1 are
    the same coordinate exactly and the strip joins itself with no cut.

    The first version of this was a two-harmonic SWAY of 0.04 of the pane and
    it was measured on the watch as "not even realising that it moves":
    0.04 pane swing over 20 s peaks at 4.5 px/s, and a sway also spends its
    time reversing, so most of the loop is nearly still. An ellipse of 0.13
    peaks at 13 px/s and never reverses direction, which is the speed a bank
    of fog reads as moving at this size. The small 2nd harmonic on top keeps
    the path from being a perfect circle, so the field also changes shape.
    """
    key = (style, which, nx)
    if key not in _SWAY:
        rnd = random.Random(211 + sum(map(ord, style)) + 37 * which + 5 * nx)
        _SWAY[key] = [rnd.uniform(0.0, 2.0 * math.pi) for _ in range(4)]
    p0, p1, p2, p3 = _SWAY[key]
    t = 2.0 * math.pi * phase
    # The finer the octave, the further it orbits (parallax): 0.35 of the
    # design's ellipse at the coarsest, all of it at the finest.
    k = 0.35 + 0.65 * min(1.0, nx / 24.0)
    # 1.25 is the peak of cos + 0.25 sin(2t), so the result stays within
    # `sway` and no frame can run further than half its own pattern.
    return (sway[0] * k * (math.cos(t + p0) + 0.25 * math.sin(2 * t + p1)) / 1.25,
            sway[1] * k * (math.sin(t + p2) + 0.25 * math.cos(2 * t + p3)) / 1.25)


def world(style, which):
    """One complete set of octaves, seeded per design and per world."""
    key = (style, which)
    if key not in _WORLDS:
        rnd = random.Random(7 + sum(map(ord, style)) + 101 * which)
        _WORLDS[key] = [(w, lattice(rnd, nx, ny), nx)
                        for nx, ny, w in DESIGNS[style]["plan"]]
    return _WORLDS[key]


def world_alpha(style, which, phase, target):
    """One world's opacity, calibrated to `target` mean alpha.

    Each world is thresholded and scaled on its OWN, and only then are they
    blended. Blending the raw density first was the bug: two half-thick fields
    summed to a middling field that sat above `lo` almost everywhere, so the
    middle of the loop went from 13/255 of haze to 54/255 and the pane pulsed.
    Opacity averages linearly; a thresholded area does not.
    """
    cfg = DESIGNS[style]
    wd = world(style, which)
    lo, hi = cfg["lo"], cfg["hi"]
    top, bottom = cfg["fall"]
    sway = cfg.get("sway", (0.0, 0.0))
    # A shear leans the whole field: round cells become long diagonal strands
    # without anything being drawn, and wrapping is unaffected (sample takes u
    # modulo 1).
    shear = cfg.get("shear", 0.0)
    total = sum(wt for wt, _, _ in wd)
    grid = []
    for j in range(FIELD):
        v = j / (FIELD - 1)
        vert = top + (bottom - top) * smoothstep(v)
        row = []
        for i in range(FIELD):
            u = i / (FIELD - 1) + shear * v
            d = 0.0
            for wt, lat, nx in wd:
                du, dv = sway_offsets(style, which, nx, phase, sway)
                d += wt * sample(lat, u + du, v + dv)
            d /= total
            a = (d - lo) / (hi - lo)
            a = 0.0 if a <= 0 else (1.0 if a >= 1 else a)
            # The exponent shapes the edge. 1.4 makes the thick air pop and
            # leaves a visible rim where the density crosses `lo`; a light
            # design wants a longer, softer falloff instead.
            row.append((a ** cfg.get("gamma", 1.4)) * vert)
        grid.append(row)
    mean = sum(sum(r) for r in grid) / (FIELD * FIELD)
    scale = (target / 255.0) / mean if mean > 0 else 0.0
    # A design may cap lower than the global ceiling: at 6/255 of mean haze the
    # ceiling pixel is a bright patch rather than a wisp, and a bright patch
    # reads as a smear, not as fog.
    ceil = cfg.get("ceiling", PEAK_CEILING)
    return [[min(x * scale, ceil) for x in row] for row in grid]


def density(style, phase=0.0):
    """The fog's opacity at FIELD x FIELD for one moment of the loop."""
    return grid_for(style, phase)


def veil_grid():
    """The flat design: a veil plus six blobs, no noise and no depth."""
    rnd = random.Random(7)
    grid = [[0.0] * FIELD for _ in range(FIELD)]
    for j in range(FIELD):
        v = j / (FIELD - 1)
        veil = 0.045 + 0.090 * v
        for i in range(FIELD):
            grid[j][i] += veil
    for _ in range(6):
        cx = rnd.uniform(-0.15, 1.15)
        cy = rnd.uniform(0.25, 1.05)
        r = rnd.uniform(0.25, 0.56)
        op = rnd.uniform(0.050, 0.100)
        for j in range(FIELD):
            for i in range(FIELD):
                dist = math.hypot(i / (FIELD - 1) - cx,
                                  j / (FIELD - 1) - cy) / r
                if dist < 1.0:
                    grid[j][i] += op * (1.0 - dist) * 0.9
    return grid


def grid_for(style, phase=0.0):
    """Final opacity grid: two calibrated worlds, cross-faded over the loop."""
    if style == "veil":
        grid = veil_grid()
        mean = sum(sum(r) for r in grid) / (FIELD * FIELD)
        scale = (VEIL_TARGET / 255.0) / mean if mean > 0 else 0.0
        return [[min(x * scale, PEAK_CEILING) for x in row] for row in grid]
    target = target_for(style, phase)
    a = world_alpha(style, 0, phase, target)
    b = world_alpha(style, 1, phase, target)
    # `morph` trims how far the second world comes in. In a light design a full
    # cross-fade changed the picture so much that the middle of the loop looked
    # like a different, heavier design; at 0.45 it only thickens and thins.
    blend = (0.5 - 0.5 * math.cos(2.0 * math.pi * phase)) \
        * DESIGNS[style].get("morph", 1.0)
    return [[a[j][i] * (1.0 - blend) + b[j][i] * blend for i in range(FIELD)]
            for j in range(FIELD)]


def target_for(style, phase=0.0):
    if style == "veil":
        return VEIL_TARGET
    # A small deliberate breathing: fog does thicken and thin. 6 % of the haze,
    # in step with the loop, so there is nothing to see at the seam.
    return DESIGNS[style]["target"] * (1.0 + 0.06 * math.sin(2 * math.pi * phase))


# A hard ceiling per pixel. Fog is scattered light: a pixel at full opacity is
# a white blob, not mist. The morphed frames needed a bigger scale than frame 0
# to hold their mean, and one of them put a pixel at 251/255 -- a spot, plainly
# wrong. The ceiling is above the thickest part of any still design (90/255 for
# banks) so it only ever catches that kind of blowout.
PEAK_CEILING = 0.46


def rgba_bytes(style, phase=0.0, ink=INK):
    grid = grid_for(style, phase)
    r = int(ink[1:3], 16)
    g = int(ink[3:5], 16)
    b = int(ink[5:7], 16)
    span = FIELD - 1
    buf = bytearray(SIZE * SIZE * 4)
    at = 0
    for j in range(SIZE):
        v = j / (SIZE - 1) * span
        y0 = min(int(v), FIELD - 2)
        fy = smoothstep(v - y0)
        row0 = grid[y0]
        row1 = grid[y0 + 1]
        for i in range(SIZE):
            u = i / (SIZE - 1) * span
            x0 = int(u)
            x0 = FIELD - 2 if x0 > FIELD - 2 else x0
            fx = smoothstep(u - x0)
            a = ((row0[x0] * (1 - fx) + row0[x0 + 1] * fx) * (1 - fy)
                 + (row1[x0] * (1 - fx) + row1[x0 + 1] * fx) * fy)
            buf[at] = r
            buf[at + 1] = g
            buf[at + 2] = b
            buf[at + 3] = min(255, int(min(a, PEAK_CEILING) * 255 + 0.5))
            at += 4
    return bytes(buf)


def write_png(path, style, phase=0.0):
    raw = os.path.join(os.path.dirname(path), "_fog.raw")
    with open(raw, "wb") as fh:
        fh.write(rgba_bytes(style, phase))
    subprocess.run(["magick", "-size", "%dx%d" % (SIZE, SIZE), "-depth", "8",
                    "rgba:" + raw, "-define", "png:color-type=6", path],
                   check=True)
    os.unlink(raw)


def preview(out, style):
    """The design on the dial, so it can be looked at without the watch.

    `bg.png` and `_fogtext.png` are the face's own background and time layer;
    gen.py writes them, and this is skipped when they are not there.
    """
    bg = os.path.join(out, "bg.png")
    txt = os.path.join(out, "_fogtext.png")
    if not (os.path.exists(bg) and os.path.exists(txt)):
        return
    tint = os.path.join(out, "_fogtint.png")
    subprocess.run(["magick", bg, os.path.join(out, "fog_%s_on.png" % style),
                    "-compose", "over", "-composite", tint], check=True)
    subprocess.run(["magick", tint, txt, "-compose", "over", "-composite",
                    os.path.join(out, "fog_%s_preview.png" % style)], check=True)
    os.unlink(tint)


def loop_gif(out, style):
    """The strip as a GIF, so the motion can be judged away from the watch."""
    frames = [os.path.join(out, "fog_%s_%03d.png" % (style, n))
              for n in range(FOG_FRAMES)]
    if not all(os.path.exists(f) for f in frames):
        return
    # GIF has no alpha worth the name: the mist is a translucent layer, and
    # written straight to GIF it was flattened to two colours -- a black frame,
    # byte-identical for every design. The frames are laid over the dial's own
    # near-black first, which is what the watch does anyway.
    # GIF delays are hundredths of a second; 100 // 15 truncates to 6 (16.6 fps)
    # and the same truncation is what the XML does, so both stay in step.
    subprocess.run(["magick", "-delay", str(100 // FOG_FPS), "-loop", "0"]
                   + frames
                   + ["-background", "#0b0e10", "-alpha", "remove", "-alpha", "off",
                      os.path.join(out, "fog_%s_loop.gif" % style)],
                   check=True)


def draw(out, style):
    """One design: still, or a strip when it is one of the animated three."""
    if style in ANIMATED:
        for n in range(FOG_FRAMES):
            write_png(os.path.join(out, "fog_%s_%03d.png" % (style, n)),
                      style, n / FOG_FRAMES)
        loop_gif(out, style)
    frame0 = os.path.join(out, "fog_%s_000.png" % style)
    if os.path.exists(frame0):
        # `fog_<style>_on.png` stays the single still the older tools and the
        # previews look for; for a strip it is simply frame 0.
        with open(frame0, "rb") as src, \
                open(os.path.join(out, "fog_%s_on.png" % style), "wb") as dst:
            dst.write(src.read())
    else:
        write_png(os.path.join(out, "fog_%s_on.png" % style), style)
    preview(out, style)


def alpha_of(path):
    """The frame's alpha channel as bytes, to compare frames by pixels."""
    return subprocess.run(["magick", path, "-alpha", "extract", "-depth", "8",
                           "gray:-"], check=True,
                          capture_output=True).stdout


def seam(out, style):
    """How far the last frame is from the first, in mean alpha out of 255.

    This is the check the strip failed without anyone looking: a one-way
    drift made frame 299 -> frame 0 move 10/255 while neighbouring frames
    moved 0.05, so the loop snapped to a new pattern every cycle. A loop is
    only seamless if this number is as small as a normal step.
    """
    frames = [os.path.join(out, "fog_%s_%03d.png" % (style, n))
              for n in (0, 1, FOG_FRAMES - 1)]
    if not all(os.path.exists(f) for f in frames):
        return None
    a, b, z = (alpha_of(f) for f in frames)
    step = sum(abs(x - y) for x, y in zip(a, b)) / len(a)
    last = sum(abs(x - y) for x, y in zip(a, z)) / len(a)
    return step, last


def measure(path):
    out = subprocess.run(
        ["magick", path, "-alpha", "extract", "-format",
         "%[fx:mean*255] %[fx:maxima*255]", "info:"],
        check=True, capture_output=True, text=True).stdout.split()
    return float(out[0]), float(out[1])


def main(argv):
    if not argv:
        sys.stderr.write(__doc__)
        return 2
    # gen.py asks for the strip length rather than keeping its own copy: the
    # XML and the artwork must agree on how many frames there are, and two
    # constants that can drift apart is exactly how a dial loses its fog.
    if argv[0] == "--info":
        print("%d %d" % (FOG_FRAMES, FOG_FPS))
        return 0
    if argv[0] == "--seam":
        if len(argv) < 2:
            sys.stderr.write(__doc__)
            return 2
        for style in (argv[2:] or ANIMATED):
            s = seam(argv[1], style)
            if s is None:
                print("%-7s not drawn" % style)
                continue
            step, last = s
            print("%-7s seam %5.2f  step %5.2f  %s"
                  % (style, last, step,
                     "loops" if last <= max(2.0 * step, 0.2) else "JUMPS"))
        return 0
    mode = "--measure" if argv[0] == "--measure" else "write"
    args = argv[1:] if mode == "--measure" else argv
    if args and args[0] == "--draw":
        args = args[1:]
    if not args:
        sys.stderr.write(__doc__)
        return 2
    out = args[0]
    styles = args[1:] or list(STYLES)
    for style in styles:
        if style not in STYLES:
            sys.stderr.write("unknown design %r (have: %s)\n"
                             % (style, ", ".join(STYLES)))
            return 2
        path = os.path.join(out, "fog_%s_on.png" % style)
        if mode == "write":
            draw(out, style)
        mean, top = measure(path)
        note = "strip of %d" % FOG_FRAMES if style in ANIMATED else "still"
        print("%-7s mean %5.1f  max %5.1f  %-12s %s"
              % (style, mean, top, note, path))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
