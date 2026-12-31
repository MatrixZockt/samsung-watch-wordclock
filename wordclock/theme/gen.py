#!/usr/bin/env python3
"""Generate the native Tizen watch-face theme: mirrored V3 layout.

Dial: black, 改善 stacked down the LEFT edge (whole glyphs, behind the text),
text block flush RIGHT: a hairline, the hour, the exact minute, a second
hairline and a small seal.

Two layers keep every image dependent on one clock value:

  hour_00..11.png   transparent, only the hour word right-aligned
  mins_00..59.png   transparent, only the minute words right-aligned
  bg.png            everything static (black, kanji, IT IS, rules, seal)

Because the wording is numeric ("ELEVEN FIFTY THREE") the hour never shifts,
so there is no "to the next hour" rollover case.

Usage: python3 gen.py [outdir]
"""
import math
import os
import random
import re
import shutil
import subprocess
import sys

FACE_ID = "com.matrixzockt.wordclock"
SIZE = 360
PREFIX = "R01/"          # images are grafted into res/theme/R01
FONT = "DejaVu Sans"
KANJI_FONT = "Noto Serif CJK JP"

RIGHT = 314              # text block right edge
KANJI_X = 110           # centre of the stacked kanji column (tucked right;
                       #  the hour word may pass slightly in front of it)
KANJI_Y = (147, 316)     # baselines of 改 / 善 (column centred on the dial)
KANJI_SIZE = 136         # see tools/fit-kanji.py: largest column that fits
KANJI_INK = "#141414"    # behind the text, still readable

HOUR_STYLE = dict(size=46, track=1, y=184)
MIN_STYLE = dict(size=18, track=2, y=220)

# --- the date strip --------------------------------------------------------
# One ruled box at the bottom of the text block: `THU · NOV` in the same 11 px
# tracked grey as IT IS, then the day number in white, inside the same 1 px
# stroke the strip is drawn with. No divider between them -- the dot is the only
# separator on the line; the number is held apart by its own cell width.
#
# The weekday and the month are two independent images (the engine keys one
# image on one clock value), and their widths differ by a couple of pixels, so
# every anchored edge is fixed in advance and the slack is pushed to ONE place:
#
#   THU          [drawn right-aligned to the dot]
#   \u00b7            [static, in bg.png]
#   NOV          [drawn right-aligned to the number cell]
#   [26]         [number centred in its cell, flush with the block's right edge]
#
# Right-aligning the month keeps the gap into the number identical every day,
# which is the edge the eye can check against the hour and minute above it; the
# few pixels a short month gives back land next to the dot, where they read as
# air at a separator rather than as a hole.
DATE_STYLE = dict(size=11, track=3, ink="#8a8a8a", stroke="#4a4a4a",
                  y=251, box_h=26, pad=8, num_cell=20, num_size=14,
                  dot_arm=5, num_gap=6)
MONTHS = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP",
          "OCT", "NOV", "DEC"]
# The engine's condition sources, read off the slot's own ROM faces
# (/usr/apps/com.samsung.watchface/shared/res/watchlist/*/watchface.xml):
#
#   day       1..31          galileo-r1 uses it as a rotation over 1..31
#   dayOfWeek 1=Sun .. 7=Sat galileo-r1 compares eq 1..7, sun first
#   month     1..12          not used by any stock face -- ours relies on it
#
# galileo-r1 also proves the element shape to copy: each value gets its own
# <compare eq="N"><image filepath="..."/></compare>. Our first attempt keyed
# them off <range start_value end_value> (the shape the hour/minute layers use)
# and the weekday came out as MON whatever the day was, with the day number a
# day behind -- so the weekday table is 1-based here, sun first, and the day
# image for value N is day_NN.png with NN = N.
SRC_WEEKDAY, SRC_MONTH, SRC_DAY = "dayOfWeek", "month", "day"

# --- the temperature -------------------------------------------------------
# Bottom-left, below the kanji column (善's ink ends at y 326, measured off
# bg.png; the numeral's cap top lands at 326, so the two sit edge to edge).
#
# Every stock face renders its reading as ENGINE TEXT -- a core font in a
# counting-number part -- which is why a stock face's temperature never shares
# the typeface of its own numerals. Copied here, one system-font glyph would
# land in a dial where every letter is drawn by this generator. So the reading
# is drawn like everything else: one full 360x360 frame per whole degree,
# picked by the engine's own expression conditions.
#
# The condition form is galileo-f2's weather complication, verbatim:
#
#   <condition expr="true"><exprs><expr name="..">CDATA</expr>..</exprs>
#   <compare expr=".."><part .../></compare></condition>
#
# f2 leans on document order. Here the buckets are DISJOINT instead
# (`>= n-0.5 && < n+0.5`), so evaluation order cannot matter -- and a float
# reading rounds like a person would (-1.2 shows -1), because the bucket edges
# sit at half degrees. `_[weather.state] != 0` guards the no-info case: without
# it a missing reading (temperature 0) would claim "0°". The 999 sentinel falls
# into no bucket, so "check your phone" simply draws nothing.
#
# These frames are static art: a weather change repaints one of them, so they
# add no redraws to the petal strip's budget.
# Position: centred, 30 px, baseline 54 -- the top of the dial, above 改.
#
# The kanji decides where the top can hold text: 改's upper diagonal reaches
# y 60 at x 158-167, so a centred reading (which spans roughly x 142..218 at
# its widest) has to end above y 56 to clear it. Baseline 54 therefore puts the
# numeral's top corners 27 px from the rim -- the same clearance IT IS keeps on
# the right (26 px) -- and leaves the stroke 10 px below it.
#
# Measured, not eyeballed: `tools/face-preview.py --bezel` clips to r=180, and
# the square canvas is a lie about every edge. The earlier corner placements
# (x 126 / baseline 348) showed 5 px on the square and read as crowding the
# bezel the moment the disc was masked.
TEMP_STYLE = dict(size=30, x=180, y=54, ink="#8a8a8a", track=1,
                  anchor="middle", lo=-40,
                  hi=55)   # whole degrees; one frame each
WEEKDAY_NAMES = ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"]
WEEKDAY_BASE = 1          # the value `dayOfWeek` reports for the first name
MONTH_BASE = 1            # the value `month` reports for JAN

# The label above the hour. Tracking inside the words, an explicit word gap
# so "IT" and "IS" are one phrase, not four floating letters.
IT_TEXT = "IT IS"
IT_STYLE = dict(size=14, track=7, word=9, y=116, ink="#8a8a8a")

HOURS = ["TWELVE", "ONE", "TWO", "THREE", "FOUR", "FIVE",
         "SIX", "SEVEN", "EIGHT", "NINE", "TEN", "ELEVEN"]

# --- drifting particles: blossom / snow / leaves ---------------------------
# The engine has no animation of its own: it decodes a fresh 360x360 image and
# composites it on every <image-set> frame, so the frame rate is paid in draw
# calls, not in a cheap timer. 10 fps is the rate the drift actually reads
# smoothly at (at 3 fps the step is 5.5-9.9 px per frame, up to 108% of a near
# petal's own height, which reads as stepping rather than flow).
#
# The cost is bounded to the dial being on, which is why 10 fps is acceptable:
#
#   * the petals exist ONLY in the normal groups -- the ambient (always-on)
#     groups never reference a single petal frame, so AOD draws nothing of them;
#   * with the panel dark the foreground app is suspended (that is what the
#     face does to whatever is in front), so the image-set stops with it;
#   * when another face or an app is on screen this slot is not composed at all.
#
# So the redraws are paid exactly while someone is looking at the dial. What is
# NOT measured is what that costs in mA: the 3 fps and 10 fps strips were never
# compared on the battery report.
#
# Three strips are built (blossom, snow, leaves). The engine cannot pick
# between them -- a condition branch holds one static image, not an image-set --
# so tools/season.sh copies the chosen strip over the live frame names.
PETAL_FPS = 10            # 100 ms per frame
PETAL_FRAMES = 600        # 600 frames / 10 fps = a 60 s loop
PETAL_LOOP = PETAL_FRAMES / PETAL_FPS      # 60 s

# Palettes follow real sakura colouring: a white throat, pink blush through
# the belly, a deeper rim on the shadowed side.
#            body       shadow
PETAL_PALETTES = (
    ("#edb0c6", "#bd7c94"),   # blush
    ("#f2c3d4", "#cc8fa6"),   # pale
    ("#df96b0", "#ad6680"),   # rose
)
PETAL_CREAM = "#fff1f6"   # white throat / centre vein

# x0, y0, size, alpha, crossings per loop, sway px, sway cycles, phase,
# tilt px/row, palette, white accent.
# Two speed tiers keep the depth: far petals cross the dial once per loop
# (~12 px/s), near ones twice (~25 px/s). Every motion completes a whole
# number of cycles per loop, so frame 299 runs into frame 0 without a jump.
BLOSSOM_CAST = [
    # far: 6-8 px, faint, one crossing
    (30, 40, 7, 118, 1, 3, 3, 0.10, 0.3, 1, "tip"),
    (150, 210, 6, 106, 1, 2, 4, 0.55, -0.4, 0, "vein"),
    (262, 120, 8, 116, 1, 3, 3, 0.30, 0.4, 2, "rim"),
    (330, 300, 7, 110, 1, 2, 5, 0.75, -0.3, 1, "base"),
    (95, 165, 7, 108, 1, 3, 4, 0.20, 0.3, 0, "rim"),
    # mid: 9-10 px, two crossings
    (60, 270, 10, 148, 2, 4, 3, 0.00, 0.5, 2, "tip"),
    (190, 60, 9, 140, 2, 4, 4, 0.45, -0.5, 1, "vein"),
    (300, 200, 10, 146, 2, 5, 3, 0.65, 0.4, 0, "base"),
    (120, 20, 9, 136, 2, 3, 5, 0.15, -0.4, 1, "tip"),
    # near: 11-13 px, the largest, still only decoration
    (15, 130, 12, 164, 2, 6, 3, 0.35, 0.6, 2, "rim"),
    (205, 320, 13, 170, 2, 6, 4, 0.60, -0.7, 0, "vein"),
    (345, 90, 11, 158, 2, 5, 3, 0.90, 0.5, 1, "tip"),
]

# Hand-drawn 10 x 12 petal, tip down: rounded throat at the top, widest through
# the belly, then two lobes with a real cleft between them. Scaling this mask
# keeps the silhouette right at every size; drawing it from width fractions
# gave a pink brick with a nick in it. Petals run ~1.2 x taller than wide.
PETAL_MASK = (
    "....##....",
    "...####...",
    "..######..",
    ".########.",
    ".########.",
    "##########",
    "##########",
    "##########",
    ".########.",
    ".########.",
    ".###..###.",
    ".##....##.",
)
PETAL_ASPECT = 1.2        # height / width, like a real sakura petal

# White accents, in mask coordinates. Each petal gets one form, so a drift of
# them reads as a mix of blossoms instead of one repeated sprite.
PETAL_ACCENTS = {
    "tip": lambda r, c: r == 11,
    "vein": lambda r, c: 3 <= r <= 8 and c == 5,
    "rim": lambda r, c: 3 <= r <= 8 and c == 1,
    "base": lambda r, c: r <= 1 and 3 <= c <= 6,
}

# --- the other seasons -----------------------------------------------------
# Same engine, different sprite: the dial blossoms when it is fine, snows when
# it is not and sheds leaves in autumn. Which one is on screen is a filename
# swap (tools/season.sh), because the engine cannot choose (see `petal_group`).
#
# A flake, 8 x 8: round through the middle so a 4 px sprite still reads as a
# flake and not as a lit pixel -- the smallest of these is 3 px.
# A flake, 7 x 7: a round body and no accent. At 2-5 px the 8 px cross shape
# read as a sparkle, not as snow -- a dot is the honest shape at this size.
FLAKE_MASK = (
    "..###..",
    ".#####.",
    "#######",
    "#######",
    "#######",
    ".#####.",
    "..###..",
)
FLAKE_ASPECT = 1.0
FLAKE_PALETTES = (("#dfeaf2", "#8fa3b2"), ("#f7fbfe", "#b0c4d2"))
FLAKE_ACCENTS = {"clean": lambda r, c: False}

# Snow is a smaller sprite on the same paths: the cast is absolutely sized, so
# what makes a flake a flake is 3-6 px rather than a scale factor applied to a
# 7-13 px blossom. `tilt` and `drift` are per-kind: snow falls almost straight
# down, leaves swing further than a petal does.
# Snow is a denser field of smaller marks than blossom: 26 flakes at 2-5 px
# against 12 petals at 6-13 px, all on one crossing per loop so it falls rather
# than streams.
FLAKE_CAST = [
    (22, 30, 4, 165, 1, 2, 3, 0.05, 0.0, 0, "clean"),
    (88, 120, 5, 190, 1, 3, 4, 0.42, 0.0, 1, "clean"),
    (140, 200, 3, 140, 1, 2, 5, 0.71, 0.0, 0, "clean"),
    (196, 60, 5, 200, 1, 3, 3, 0.18, 0.0, 1, "clean"),
    (250, 150, 4, 155, 1, 2, 4, 0.87, 0.0, 0, "clean"),
    (300, 260, 5, 185, 1, 3, 6, 0.33, 0.0, 1, "clean"),
    (338, 100, 3, 135, 1, 2, 3, 0.58, 0.0, 0, "clean"),
    (60, 330, 4, 150, 1, 3, 5, 0.90, 0.0, 1, "clean"),
    (112, 260, 5, 180, 1, 2, 3, 0.25, 0.0, 0, "clean"),
    (168, 320, 3, 145, 1, 3, 4, 0.66, 0.0, 1, "clean"),
    (216, 210, 4, 160, 1, 2, 5, 0.12, 0.0, 0, "clean"),
    (272, 40, 5, 195, 1, 3, 4, 0.47, 0.0, 1, "clean"),
    (318, 190, 3, 138, 1, 2, 6, 0.79, 0.0, 0, "clean"),
    (38, 220, 4, 160, 1, 3, 3, 0.55, 0.0, 1, "clean"),
    (150, 90, 5, 185, 1, 2, 5, 0.02, 0.0, 0, "clean"),
    (240, 330, 4, 155, 1, 3, 4, 0.38, 0.0, 1, "clean"),
    # a second, sparser tier of near flakes, so the field has depth
    (75, 60, 5, 205, 2, 3, 3, 0.28, 0.0, 1, "clean"),
    (205, 130, 4, 175, 2, 2, 5, 0.63, 0.0, 0, "clean"),
    (285, 45, 5, 200, 2, 3, 4, 0.09, 0.0, 1, "clean"),
    (345, 250, 4, 170, 2, 2, 3, 0.52, 0.0, 0, "clean"),
    (130, 150, 5, 190, 2, 3, 6, 0.81, 0.0, 1, "clean"),
    (18, 175, 4, 168, 2, 2, 4, 0.37, 0.0, 0, "clean"),
    (232, 260, 5, 198, 2, 3, 5, 0.94, 0.0, 1, "clean"),
    (96, 300, 3, 150, 2, 2, 3, 0.16, 0.0, 0, "clean"),
    (262, 200, 4, 172, 2, 3, 4, 0.44, 0.0, 1, "clean"),
    (178, 40, 3, 148, 2, 2, 5, 0.69, 0.0, 0, "clean"),
]
# --- rain: water on the glass, not a shower in the air ----------------------
# The dial is the window, not the weather. So this strip does not use the shared
# particle path at all: that one shears every sprite by `tilt` and carries it
# across the dial at a per-kind speed, which is right for a petal falling past
# a window and wrong for a drop ON it. A raindrop on glass does not drift -- it
# beads, sits, and every so often breaks loose and runs straight DOWN, dragging
# a thin wet line behind it.
#
# So this is its own small simulation, drawn bead by bead from two populations:
#
#   * beads   -- ~140 in four size bands, 2-18 px, fixed on the glass, only the
#                light on them moving; the shimmer completes whole cycles per
#                loop;
#   * runners -- six, each with its own cycle (a divisor of 600 frames): a long
#                rest as a heavy bead near the top, swelling, then a stop-start
#                run down a drifting lane that leaves a fading, breaking trail
#                and the small bead it broke away from.
#
# The loop closes by construction: every runner has left the glass before its
# cycle restarts, and every shimmer completes a whole number of cycles in 60 s.
RAIN_GLASS = "#e4eef4"     # body of a bead
RAIN_DEEP = "#8fb0c6"      # shadowed lower rim
RAIN_GLINT = "#f4fdff"     # the specular pixel that makes it read as water
RAIN_SEED = 20261129

# Each must divide PETAL_FRAMES (300) or the strip pops at the loop.
RAIN_RUNNER_CYCLES = (100, 150, 120, 200, 75, 150)

KIND_STYLE = {
    "blossom": dict(mask=PETAL_MASK, aspect=PETAL_ASPECT,
                    palettes=PETAL_PALETTES, cream=PETAL_CREAM,
                    accents=PETAL_ACCENTS, cast=BLOSSOM_CAST,
                    tilt=1.0, drift=1.0, file="petals"),
    "snow": dict(mask=FLAKE_MASK, aspect=FLAKE_ASPECT,
                 palettes=FLAKE_PALETTES, cream="#ffffff",
                 accents=FLAKE_ACCENTS, cast=FLAKE_CAST,
                 tilt=0.3, drift=0.2, file="snow"),
    # rain is the odd one out: no cast, no shared path (rain_window_layer)
    "rain": dict(window=True, file="rain"),
}

# Which strip is on the dial is decided OUTSIDE the face: the engine cannot
# choose between image-sets (see the note on `petal_group` below), so every
# strip ships and tools/season.sh copies the matching one over the live
# `petals_*.png` names. `clear` is a strip of empty frames: a freezing or foggy
# day should fall nothing at all, only frost or fog over.
SEASON_STRIPS = (("blossom", "petals"), ("snow", "snow"),
                 ("rain", "rain"), ("clouds", "clouds"), ("clear", "clear"),
                 ("wind", "wind"), ("wind_strong", "wind_strong"),
                 ("wind_gale", "wind_gale"))


def particle_sprite(x, y, size, alpha, tilt, palette, accent, style):
    """One pixel particle: the kind's mask, a shadowed edge, one accent.

    Sampled nearest-neighbour, so every edge lands on a whole pixel and the
    result stays crisp instead of turning into an anti-aliased grey smudge.
    """
    ink, edge = palette
    op = alpha / 255.0
    mask = style["mask"]
    white = style["accents"][accent]
    rows, cols = len(mask), len(mask[0])
    w = max(3, size)
    h = max(3, round(w * style["aspect"]))
    xi, yi = round(x), round(y)
    out = []
    for j in range(h):
        sr = min(rows - 1, int(j * rows / h))
        line = mask[sr]
        # shear with height: the petal tilts as it flutters
        bx = xi + round(tilt * (j / (h - 1) - 0.5) * 2)
        # sample the whole row first, then emit merged runs of one colour
        cells = []
        for i in range(w):
            sc = min(cols - 1, int(i * cols / w))
            if line[sc] != "#":
                cells.append(None)
            elif white(sr, sc):
                cells.append(style["cream"])
            else:
                cells.append(ink)
        last = max((i for i, c in enumerate(cells) if c), default=-1)
        if last >= 0:
            cells[last] = edge          # shadowed trailing edge
        i = 0
        while i < w:
            colour = cells[i]
            if colour is None:
                i += 1
                continue
            run = 1
            while i + run < w and cells[i + run] == colour:
                run += 1
            out.append(f'<rect x="{bx + i}" y="{yi + j}" width="{run}" height="1" '
                       f'fill="{colour}" fill-opacity="{op:.2f}" '
                       f'shape-rendering="crispEdges"/>')
            i += run
    return "".join(out)


# One radial gradient serves every drop: bright core at the upper left where
# the light enters, a darker waist where the glass shows through the water, and
# a bright meniscus at the rim. Drawn per drop with objectBoundingBox units, so
# the highlight sits in the same place on a 6 px bead and on a 26 px drop.
RAIN_DROP_DEFS = (
    '<defs>'
    '<radialGradient id="waterdrop" cx="0.45" cy="0.28" r="0.72" '
    'fx="0.40" fy="0.24">'
    '<stop offset="0" stop-color="#ffffff" stop-opacity="0.21"/>'
    '<stop offset="0.20" stop-color="#e6f0f6" stop-opacity="0.05"/>'
    '<stop offset="0.55" stop-color="#aab6bd" stop-opacity="0.025"/>'
    '<stop offset="0.84" stop-color="#eef7fb" stop-opacity="0.33"/>'
    '<stop offset="1" stop-color="#ffffff" stop-opacity="0.62"/>'
    '</radialGradient>'
    # The softness is the realism. A vector edge is a drawn edge -- that is what
    # still read as hand-drawn -- so every drop BODY goes through a sub-pixel
    # blur, and only the catchlight stays sharp, exactly as a real specular is.
    '<filter id="softdrop" x="-40%" y="-40%" width="180%" height="180%">'
    '<feGaussianBlur stdDeviation="0.30"/></filter>'
    '</defs>')


def _blob(cx, cy, rx, ry, seed, grow=1.0):
    """A closed, slightly irregular outline: 36 points around the drop whose
    radius wobbles by a few percent. Water on glass is never a perfect circle,
    and that wobble is most of what separates a photograph from a diagram."""
    rnd = random.Random(seed)
    p = [rnd.uniform(0, 2 * math.pi) for _ in range(3)]
    pts = []
    for i in range(36):
        a = 2 * math.pi * i / 36
        k = (1.0 + 0.055 * math.sin(3 * a + p[0])
             + 0.035 * math.sin(5 * a + p[1])
             + 0.020 * math.sin(7 * a + p[2])) * grow
        pts.append(f"{cx + rx * k * math.cos(a):.1f},{cy + ry * k * math.sin(a):.1f}")
    return " ".join(pts)


def rain_drop(cx, cy, rx, ry, op, seed, tail=0.0):
    """One drop of water, as (soft body, sharp catchlight).

    Shape first: a wobbling bead on still glass, or -- with `tail` -- the
    teardrop a running drop pulls into, which is the shape that names
    rain-on-a-window. The fill is the shared radial gradient: a lit core at the
    upper left, a darker waist where the glass shows through, a bright meniscus
    at the rim. Under it sits a faint wet ring, where the water meets the glass.
    """
    op = min(1.0, op)
    body = [f'<polygon points="{_blob(cx, cy, rx, ry, seed, 1.14)}" '
            f'fill="{RAIN_GLASS}" fill-opacity="{op * 0.022:.2f}"/>']
    if tail > 0.5:
        ty = cy - ry - tail
        d = (f"M {cx:.1f} {ty:.1f} "
             f"C {cx + rx * 0.55:.1f} {cy - ry - tail * 0.45:.1f} "
             f"{cx + rx:.1f} {cy - ry * 0.55:.1f} {cx + rx:.1f} {cy:.1f} "
             f"A {rx:.1f} {ry:.1f} 0 1 1 {cx - rx:.1f} {cy:.1f} "
             f"C {cx - rx:.1f} {cy - ry * 0.55:.1f} "
             f"{cx - rx * 0.55:.1f} {cy - ry - tail * 0.45:.1f} "
             f"{cx:.1f} {ty:.1f} Z")
        body.append(f'<path d="{d}" fill="url(#waterdrop)" '
                    f'fill-opacity="{op:.2f}"/>')
    else:
        body.append(f'<polygon points="{_blob(cx, cy, rx, ry, seed)}" '
                    f'fill="url(#waterdrop)" fill-opacity="{op:.2f}"/>')
        # light leaving the bottom of the lens: the bright caustic that makes a
        # bead look wet rather than glassy
        body.append(f'<ellipse cx="{cx + rx * 0.05:.1f}" '
                    f'cy="{cy + ry * 0.46:.1f}" rx="{rx * 0.42:.2f}" '
                    f'ry="{ry * 0.20:.2f}" fill="#ffffff" '
                    f'fill-opacity="{min(1.0, op * 0.22):.2f}"/>')
    spec = (f'<ellipse cx="{cx - rx * 0.34:.1f}" cy="{cy - ry * 0.40:.1f}" '
            f'rx="{max(0.6, rx * 0.13):.2f}" ry="{max(0.6, ry * 0.10):.2f}" '
            f'fill="#ffffff" fill-opacity="{min(1.0, op * 0.70):.2f}"/>')
    return "".join(body), spec


def rain_trail(points, op, width, seed):
    """The wet smear a running drop leaves, as a tapered RIBBON along the path
    the drop actually took.

    A single 1-2 px line with round caps drew a ruled stroke -- the giveaway was
    that its width never changed and it ran dead straight. Water leaves a smear:
    widest just under the drop, narrowing and breaking up behind it, wobbling
    with the drop's own path. So this walks the head-to-tail points the drop
    passed through and emits one small quad per step, its width tapering and its
    edges jittered, at an alpha that dries out toward the tail.
    """
    if len(points) < 2 or op <= 0.01:
        return ""
    rnd = random.Random(seed)
    out, n = [], len(points) - 1
    for i in range(n):
        (x0, y0), (x1, y1) = points[i], points[i + 1]
        t = i / n
        # Nearly constant thin line, not a cone: real trails are a thread of
        # water about the width of a hair, and a long taper read as a pen nib.
        w = max(0.5, width * (1.0 - 0.35 * t) * rnd.uniform(0.85, 1.15))
        a = op * (1.0 - t) ** 2.0
        if a <= 0.012:
            continue
        # and it dries unevenly: a segment here and there has already gone
        if t > 0.45 and rnd.random() < 0.28 * t:
            continue
        quad = (f'{x0 - w / 2:.2f},{y0:.2f} {x0 + w / 2:.2f},{y0:.2f} '
                f'{x1 + w * 0.42:.2f},{y1:.2f} {x1 - w * 0.42:.2f},{y1:.2f}')
        out.append(f'<polygon points="{quad}" fill="{RAIN_GLASS}" '
                   f'fill-opacity="{a:.3f}"/>')
    return "".join(out)


_RAIN_PLAN = None


def _rain_place(beads, w, sep, rnd, tries=400):
    """A spot at least `sep` px clear of every bead already placed -- and clear
    of the drop's own radius, so a big drop keeps its space and a speck can sit
    right beside it. Returns (x, y) or None."""
    for _ in range(tries):
        x, y = rnd.uniform(w, SIZE - w), rnd.uniform(w, SIZE - w)
        ok = True
        for b in beads:
            gap = (w + b["w"]) * 0.5 + sep
            if (x - b["x"]) ** 2 + (y - b["y"]) ** 2 < gap * gap:
                ok = False
                break
        if ok:
            return x, y
    return None


def rain_plan():
    """The drops on the glass and the runners that come down it.

    Real rain on a window has a SIZE HIERARCHY, not a uniform sprinkle: a lot of
    tiny beads, fewer mid-sized, a handful of big ones, and the small ones
    huddled in clusters where water has collected. Three earlier versions were
    all wrong in the same direction -- first a hundred flat specks (paint), then
    one size band of 8-18 px (marbles), then a dozen evenly spaced beads (a
    pattern). This builds four size bands with their own spacing rules, then
    scatters huddles of small drops around the big ones.

    Merging was tried and dropped: a drop swallowing beads and swelling looked
    like beads popping off, not water. The trails carry the life instead.
    """
    global _RAIN_PLAN
    if _RAIN_PLAN is not None:
        return _RAIN_PLAN
    rnd = random.Random(RAIN_SEED)
    beads = []

    def add(w, h, op, sep):
        spot = _rain_place(beads, w, sep, rnd)
        if spot is None:
            return None
        beads.append(dict(
            x=spot[0], y=spot[1], w=w, h=h, op=op,
            seed=(len(beads) + 1) * 7919,
            cycles=rnd.choice((1, 2)),
            phase=rnd.uniform(0, 1),
            amp=rnd.uniform(0.03, 0.10),
        ))
        return beads[-1]

    # 1. the few big drops, 12-18 px, well apart
    anchors = []
    for w in (18, 16, 14, 13, 12, 11):
        b = add(w, w * rnd.uniform(1.05, 1.25), rnd.uniform(0.55, 0.70), 46)
        if b:
            anchors.append(b)
    # 2. mid-sized, 6-10 px
    for _ in range(14):
        w = rnd.uniform(6, 10)
        add(w, w * rnd.uniform(1.0, 1.18), rnd.uniform(0.42, 0.58), 24)
    # 3. huddles: 3-5 small drops clumped against a big one, which is where water
    #    actually collects on glass
    for a in anchors:
        for _ in range(rnd.randint(3, 6)):
            ang = rnd.uniform(0, 2 * math.pi)
            d = a["w"] * rnd.uniform(0.6, 1.5)
            x, y = a["x"] + d * math.cos(ang), a["y"] + d * math.sin(ang)
            if not (4 < x < SIZE - 4 and 4 < y < SIZE - 4):
                continue
            w = rnd.uniform(2.5, 5.5)
            if any((x - b["x"]) ** 2 + (y - b["y"]) ** 2 <
                   ((w + b["w"]) * 0.5 + 3) ** 2 for b in beads):
                continue
            beads.append(dict(
                x=x, y=y, w=w, h=w * rnd.uniform(1.0, 1.2),
                op=rnd.uniform(0.30, 0.48),
                seed=(len(beads) + 1) * 7919,
                cycles=1, phase=rnd.uniform(0, 1),
                amp=rnd.uniform(0.02, 0.06),
            ))
    # 4. the fine bead field, 2-5 px -- this is most of the count and it is what
    #    makes the glass look wet rather than decorated
    for _ in range(68):
        w = rnd.uniform(2, 3.2)
        add(w, w * rnd.uniform(1.0, 1.2), rnd.uniform(0.18, 0.32), 5)
    for _ in range(39):
        w = rnd.uniform(3.5, 5.0)
        add(w, w * rnd.uniform(1.0, 1.2), rnd.uniform(0.26, 0.40), 8)

    # Runners: a drop that arrives, holds, and comes down in bursts. Six of
    # them, each with its own cycle and its own drifting lane.
    runners = []
    for i, cycle in enumerate(RAIN_RUNNER_CYCLES):
        hw = rnd.uniform(8, 12)
        runners.append(dict(
            x=rnd.uniform(40, SIZE - 40),
            lane_amp=rnd.uniform(12, 34),
            lane_k=rnd.choice((1, 2, 3)),
            lane_phase=rnd.uniform(0, 2 * math.pi),
            y0=rnd.uniform(-14, 60),
            head_w=hw, head_h=hw * rnd.uniform(1.35, 1.6),
            tail=rnd.uniform(6, 14),
            seed=9001 + i,
            length=rnd.uniform(80, 200),
            jets=rnd.choice((2, 3)),
            wait=rnd.uniform(0.52, 0.78),
            cycle=cycle,
            phase=(i / len(RAIN_RUNNER_CYCLES) + rnd.uniform(-0.04, 0.04)) % 1.0,
            bob=rnd.uniform(0.5, 1.4),
            op=rnd.uniform(0.55, 0.72),
        ))

    _RAIN_PLAN = (beads, runners)
    return _RAIN_PLAN


def rain_lane(r, t):
    """The column a runner is in right now. It drifts across the dial over the
    loop, a whole number of times, so the cycle stays seamless."""
    return r["x"] + r["lane_amp"] * math.sin(
        2 * math.pi * r["lane_k"] * t / PETAL_LOOP + r["lane_phase"])


def rain_run(r, frame, t):
    """Where one runner is at this frame: lane, head y, how far it has run, and
    whether it is still sitting still."""
    u = (frame / r["cycle"] + r["phase"]) % 1.0
    lane = rain_lane(r, t)
    if u < r["wait"]:
        return dict(lane=lane, rest=u / r["wait"], running=False,
                    travelled=0.0, y=r["y0"], p=0.0)
    p = (u - r["wait"]) / (1.0 - r["wait"])
    q = p * r["jets"]
    k = min(r["jets"] - 1, int(q))
    f = q - k
    travelled = (k + f ** 1.7) / r["jets"]
    return dict(lane=lane, rest=1.0, running=True, travelled=travelled,
                y=r["y0"] + r["length"] * travelled, p=p)


def rain_window_layer(frame):
    """One frame of rain ON the window: the bead field, plus runners that arrive
    at the top and come down in bursts, each leaving a wet trail.

    Bodies go inside one blurred group and catchlights outside it, so the water
    is soft and only the specular point is sharp.
    """
    t = frame / PETAL_FPS
    beads, runners = rain_plan()
    soft, spec = [], []

    # beads: fixed, only the light moves them
    for b in beads:
        theta = 2 * math.pi * (b["cycles"] * t / PETAL_LOOP + b["phase"])
        op = b["op"] * (1.0 + b["amp"] * math.sin(theta))
        body, glint = rain_drop(b["x"], b["y"], b["w"] / 2.0, b["h"] / 2.0,
                                op, b["seed"])
        soft.append(body)
        spec.append(glint)

    for r in runners:
        lane = rain_lane(r, t)
        st = rain_run(r, frame, t)
        if not st["running"]:
            swell = 0.88 + 0.14 * st["rest"]       # swelling before it lets go
            body, glint = rain_drop(lane, r["y0"],
                                    r["head_w"] * 0.5 * swell,
                                    r["head_h"] * 0.5 * swell,
                                    r["op"], r["seed"])
            soft.append(body)
            spec.append(glint)
            continue

        travelled = st["travelled"]
        y = st["y"]
        x = lane + r["bob"] * math.sin(travelled * 9.0)

        # the drop thins out at the end of its run, so the next cycle starts
        # with no cut -- a drop that evaporates, not one that teleports
        fade = min(1.0, st["p"] / 0.07) * min(1.0, (1.0 - st["p"]) / 0.16)
        if fade <= 0.01:
            continue

        # the wet line the drop has covered, head first, clipped to 68 px
        back = min(travelled, 68.0 / max(1.0, r["length"]))
        pts = []
        for k in range(12):
            tt = max(0.0, travelled - back * k / 11.0)
            pts.append((lane + r["bob"] * math.sin(tt * 9.0),
                        r["y0"] + r["length"] * tt))
        pts[0] = (x, y - r["head_h"] * 0.35)
        soft.append(rain_trail(pts, min(0.95, 0.45 * fade),
                               max(1.6, r["head_w"] * 0.30), r["seed"]))
        # a bead left where it paused
        for j in range(1, min(2, r["jets"])):
            yj = r["y0"] + r["length"] * j / r["jets"]
            if yj < y - r["head_h"] * 0.5:
                bw = r["head_w"] * 0.34
                body, glint = rain_drop(lane, yj, bw / 2.0, bw * 0.62,
                                        0.34 * fade, r["seed"] + j)
                soft.append(body)
                spec.append(glint)
        body, glint = rain_drop(x, y, r["head_w"] * 0.5, r["head_h"] * 0.5,
                                min(1.0, r["op"] * fade), r["seed"],
                                tail=r["tail"])
        soft.append(body)
        spec.append(glint)

    return (RAIN_DROP_DEFS + '<g filter="url(#softdrop)">' + "".join(soft) +
            '</g>' + "".join(spec))


def particle_layer(frame, kind):
    """One frame of drifting particles, as the film strip for that kind.

    The engine plays these with <image-set delay="100">, so this is real
    motion, not one image per clock tick. Each particle falls at its own speed
    (a whole number of crossings per loop), drifts, sways and tilts; every
    motion completes a whole number of cycles per loop, so the last frame runs
    straight into the first without a visible jump.

    Rain takes the other path: it is water on the glass, not weather in the
    air, so it has no cast and no shared motion (see rain_window_layer).
    """
    style = KIND_STYLE[kind]
    if style.get("window"):
        return rain_window_layer(frame)
    t = frame / PETAL_FPS
    out = []
    for (x0, y0, size, alpha, cycles, sway, sway_cycles, phase, tilt,
         palette, accent) in style["cast"]:
        span_y = SIZE + size
        vy = cycles * span_y / PETAL_LOOP
        y = (y0 + vy * t) % span_y - size
        # wrap across the dial so particles keep arriving from the right and
        # the whole screen stays covered instead of thinning into one column
        span_x = SIZE + 2 * size
        vx = style["drift"] * span_x / PETAL_LOOP
        theta = 2 * math.pi * (sway_cycles * t / PETAL_LOOP + phase)
        x = (x0 - vx * t + sway * math.sin(theta)) % span_x - size
        out.append(particle_sprite(x, y, size, alpha,
                                   style["tilt"] * tilt * math.cos(theta),
                                   style["palettes"][palette], accent, style))
    return "".join(out)

# --- frost ---------------------------------------------------------------
# Below freezing with nothing falling, the PANE frosts over: ice on the glass,
# read through by the time. tools/season.sh selects it at or below 0 C, and it
# outranks the cloud state -- drifting cloud looks identical at +10, so it never
# said "freezing" (see the rules at the top of that script).
#
# What makes frost read as frost, in order of how much it matters:
#   * it GROWS FROM THE RIM INWARD, in ferns, not evenly over the pane. Ice forms
#     where the glass is coldest, which is the edge, and the crystals fan toward
#     the middle. An even wash -- however fine its grain -- reads as a filter over
#     the dial, which is exactly what this layer used to look like, and why it was
#     mistaken for noise at arm's length.
#   * the growth is DENDRITIC: a spine, side branches at roughly 60 degrees, short
#     barbs on those. That angle is the hexagonal ice lattice. Wider and it reads
#     as a plant; narrower and as cracked glass.
#   * the rim is CRUST, not a line: granular rime whose inner edge is ragged and
#     which thickens where a spine starts.
#   * ice is BLUE, never grey. FROST_INK is the pale sky of a freezing morning,
#     and every crystal carries a dark refraction line under its bright edge --
#     that dark line is what stops white-on-white from reading as fog.
#   * the middle stays thinner than the rim, which is both true (the centre of a
#     window is its warmest part) and the reason the words keep their contrast.
#     The layer sits UNDER the type, so it cannot wash the letters out, but a
#     bright field would still flatten the dial.
#
# Everything comes from FROST_SEED, so a rebuild is the same window.
FROST_R = 178            # the disc the panel is clipped to
FROST_INK = "#e6f3fc"
FROST_SEED = 0x0F2C
# One knob for "too faint" / "too milky" on the panel. 0.72 read as a strong
# pane -- the veil lifted the whole dial a few steps to grey and the crystals
# came up with it, so the ice looked painted on rather than sitting in the
# glass. 0.45 keeps the fern plus its dark refraction halo readable and drops
# the veil to about 2-3 % of white, which is what rime looks like at arm's
# length. Raise it again if the ice disappears in daylight.
FROST_GAIN = 0.45
# ... and one for how see-through the finished pane is. Gain scales the ice's
# brightness; this scales the whole layer against the dial underneath, because
# "too much ice" on the wrist meant the pane still read as a surface you look AT
# rather than glass you look THROUGH. 0.55 keeps the ferns while the time sits
# on top of the dial rather than behind a film; 1.0 restores the old weight.
FROST_OPACITY = 0.55

# THE ICE IS A STRIP STATE, NOT AN OVERLAY. Measured on the watch, 6 Dec:
#
#   * a plain `<image>` (the old `frost.png`) is decoded once at face load and
#     NEVER re-read, so replacing the file under a running dial changed nothing
#     until the face was re-picked -- the dial wore last night's ice over the
#     afternoon's cloud, two weathers on the glass at once;
#   * an `<image-set>` of four identical frames was tried next and behaved the
#     same way (the engine answers a small set from its decode cache);
#   * the 600-frame season strip under it DID update live, every time (the
#     engine thrashes its cache cycling 600 paths, so each frame is decoded
#     from disk).
#
# So the frost is not drawn in a group of its own any more: it IS one of the
# strips the chooser can pick. `ice.png` is the frozen pane, and when the rules
# say freeze, tools/season.sh (or the on-watch wxswap.sh) links that one file
# over the 600 live `petals_*.png` names -- a hardlink per frame, so a freezing
# morning costs one inode instead of 132 MB of copies. The engine plays it like
# any other strip, and it changes by itself with no face re-pick.
ICE = "ice"
ICE_PNG = "ice.png"


def frost_layer():
    """The frozen pane: rim rime, fern crystals growing inward, thin middle."""
    rnd = random.Random(FROST_SEED)
    c = SIZE / 2.0
    g = FROST_GAIN

    defs = [
        '<clipPath id="frostdisc">'
        f'<circle cx="{c}" cy="{c}" r="{FROST_R}"/></clipPath>',
        # Thickness over the pane: clear-ish at the centre, rime at the rim.
        '<radialGradient id="frostveil" gradientUnits="userSpaceOnUse" '
        f'cx="{c}" cy="{c}" r="{FROST_R}">'
        # A flat veil, not a rim-weighted one: the frost is ON the pane, and
        # a gradient that thickened toward the bezel drew a RING around the time.
        f'<stop offset="0" stop-color="{FROST_INK}" stop-opacity="{0.030 * g:.3f}"/>'
        f'<stop offset="0.42" stop-color="{FROST_INK}" stop-opacity="{0.038 * g:.3f}"/>'
        f'<stop offset="0.70" stop-color="{FROST_INK}" stop-opacity="{0.046 * g:.3f}"/>'
        f'<stop offset="0.88" stop-color="{FROST_INK}" stop-opacity="{0.054 * g:.3f}"/>'
        f'<stop offset="1" stop-color="{FROST_INK}" stop-opacity="{0.064 * g:.3f}"/>'
        '</radialGradient>',
        # Coarse rime: the mottling you see when you look along the glass.
        '<filter id="rimering" x="-20%" y="-20%" width="140%" height="140%">'
        '<feTurbulence type="fractalNoise" baseFrequency="0.17" numOctaves="3" '
        'seed="7" stitchTiles="stitch"/>'
        '<feColorMatrix type="matrix" values="0 0 0 0 0.902  0 0 0 0 0.949  '
        '0 0 0 0 0.988  1.45 0 0 0 -0.36"/></filter>',
        # Fine rime: the actual granulation of the ice.
        '<filter id="rimefine" x="-20%" y="-20%" width="140%" height="140%">'
        '<feTurbulence type="fractalNoise" baseFrequency="0.86" numOctaves="2" '
        'seed="13" stitchTiles="stitch"/>'
        '<feColorMatrix type="matrix" values="0 0 0 0 0.925  0 0 0 0 0.965  '
        '0 0 0 0 1  1.65 0 0 0 -0.45"/></filter>',
        '<filter id="crustsoft" x="-60%" y="-60%" width="220%" height="220%">'
        '<feGaussianBlur stdDeviation="6.0"/></filter>',
        # The pane fades out just inside the bezel. The frost used to be a
        # crust MASKED to the rim, which put a bright border around the dial --
        # exactly the "frost around the watch's border" this layer must not do.
        # Frost nucleates on the glass, wherever the glass is, so this is only a
        # soft edge that keeps the crystals off the bezel itself.
        '<mask id="frostpane" maskUnits="userSpaceOnUse" x="0" y="0" '
        f'width="{SIZE}" height="{SIZE}">'
        f'<rect width="{SIZE}" height="{SIZE}" fill="url(#frostfade)"/>'
        '</mask>',
        '<radialGradient id="frostfade" gradientUnits="userSpaceOnUse" '
        f'cx="{c}" cy="{c}" r="{FROST_R}">'
        '<stop offset="0" stop-color="#fff" stop-opacity="0.62"/>'
        '<stop offset="0.60" stop-color="#fff" stop-opacity="0.78"/>'
        '<stop offset="0.86" stop-color="#fff" stop-opacity="0.92"/>'
        '<stop offset="0.93" stop-color="#fff" stop-opacity="0.42"/>'
        '<stop offset="1" stop-color="#fff" stop-opacity="0"/>'
        '</radialGradient>',
        # A faint granulation over the WHOLE disc, so the middle is thin ice
        # rather than clean glass with a decorated rim.
        # `turbulence`, not `fractalNoise`: fractalNoise at a low frequency is a
        # smooth quilt and it read as woven fabric across the middle of the dial.
        # turbulence makes filaments, and the steep alpha ramp below keeps only
        # its brightest points, which is what scattered ice grains look like.
        '<filter id="paneice" x="0" y="0" width="100%" height="100%">'
        '<feTurbulence type="turbulence" baseFrequency="0.52" numOctaves="2" '
        'seed="21" stitchTiles="stitch"/>'
        '<feColorMatrix type="matrix" values="0 0 0 0 0.902  0 0 0 0 0.949  '
        '0 0 0 0 0.988  2.6 0 0 0 -1.25"/></filter>',
        # The soft dark edge under each crystal: refraction, not shadow.
        '<filter id="crystalsf" x="-40%" y="-40%" width="180%" height="180%">'
        '<feGaussianBlur stdDeviation="0.85"/></filter>',
    ]

    # ---- the pane: a continuous film, not clumps --------------------------
    # NOT a band of rime on the inside of the bezel. That band was the whole
    # problem: a bright, unambiguous ring framing the dial, which is the border
    # the frost must not have. Frost is on the pane, so it is the whole disc
    # that frosts over, evenly from grain to grain.
    #
    # The first pass after that was masked by scattered blobs, and the blobs
    # read as CLUMPS of mould across the dial -- soft balls of white with bare
    # glass between them. Real rime is a film: the crystals are everywhere and
    # it is the individual grains that differ, which is what the turbulence
    # below already is. So there is no blob mask at all now.
    #
    # The film thins toward the bezel by the fade it is drawn inside
    # (frostfade), and it never grows longer spines there, so nothing draws a
    # ring around the edge.

    # ---- the crystals ------------------------------------------------------
    # Two lists, not one: every dark refraction stroke goes into `halos` and is
    # blurred ONCE as a group. Giving each path its own filter attribute made the
    # rasteriser blur ~5000 separate rasters and took three minutes per rebuild;
    # one group filter is the same picture in a couple of seconds.
    crystals = []
    halos = []

    def branch(x, y, ang, length, width, alpha, depth):
        """One spine with its children. Appends to `crystals`; returns nothing."""
        pts = [(x, y)]
        # 5 segments with a light wander. More segments per spine went too far:
        # at 10 the pane filled with a fine diagonal MESH, which reads as gauze
        # rather than ice, and the organic gaps between ferns disappeared.
        steps = 5
        step = length / steps
        a = ang
        for i in range(steps):
            a += rnd.uniform(-0.17, 0.17)
            x += math.cos(a) * step
            y += math.sin(a) * step
            pts.append((x, y))
            if depth > 0 and i >= 1:
                for side in (-1, 1):
                    if rnd.random() < 0.92:
                        # 60 degrees off the parent: the ice lattice, not a twig
                        branch(x, y, a + side * rnd.uniform(0.94, 1.20),
                               length * rnd.uniform(0.22, 0.44),
                               max(0.32, width * 0.48),
                               alpha * 0.86, depth - 1)
            elif depth == 0:
                # barbs at the tips: what makes a branch look feathered
                for side in (-1, 1):
                    ta = a + side * rnd.uniform(0.8, 1.3)
                    tl = rnd.uniform(1.2, 3.4)
                    crystals.append(
                        f'<path d="M{x:.1f} {y:.1f} L'
                        f'{x + tl * math.cos(ta):.1f} '
                        f'{y + tl * math.sin(ta):.1f}" fill="none" '
                        f'stroke="{FROST_INK}" stroke-width="0.42" '
                        f'stroke-linecap="round" opacity="{alpha * 0.8:.3f}"/>')
        # One path PER SEGMENT, each a little fainter and thinner than the last.
        # A spine of constant weight reads as a drawn wire or a scratch; ice
        # thins toward its tip and disappears, and that taper is most of what
        # separates a crystal from a line in a drawing.
        for i in range(len(pts) - 1):
            (x0, y0), (x1, y1) = pts[i], pts[i + 1]
            f = 1.0 - (i / max(1, len(pts) - 1)) * 0.62
            d = f"M{x0:.1f} {y0:.1f} L{x1:.1f} {y1:.1f}"
            halos.append(
                f'<path d="{d}" fill="none" stroke="#0a1219" '
                f'stroke-width="{width * 2.6 * f:.2f}" stroke-linecap="round" '
                f'opacity="{alpha * 0.20 * f:.3f}"/>')
            crystals.append(
                f'<path d="{d}" fill="none" stroke="{FROST_INK}" '
                f'stroke-width="{width * f:.2f}" stroke-linecap="round" '
                f'opacity="{alpha * f:.3f}"/>')

    # Ferns CLUSTER: ice nucleates at a few points on the rim and each one grows
    # a whole fan, with bare stretches of crust between. Evenly spaced spines read
    # as a sunburst, which is the one thing frost never looks like. Spines are
    # also much thinner than they were -- the texture is supposed to come from the
    # branches, not from a drawn line.
    clusters = []
    while len(clusters) < 13:
        a = rnd.uniform(0.0, 2 * math.pi)
        if all(abs((a - b + math.pi) % (2 * math.pi) - math.pi) > 0.34
               for b in clusters):
            clusters.append(a)
    for a0 in clusters:
        r0 = FROST_R * rnd.uniform(0.40, 0.86)
        for _ in range(rnd.choice((2, 2, 3, 3, 4))):
            a = a0 + rnd.uniform(-0.16, 0.16)
            # ON THE PANE, not on its rim: the crystal starts where the ice
            # started, which is a grain of dust out in the glass, and its
            # spines fan in every direction from there.
            sx = c + (r0 + rnd.uniform(-14, 14)) * math.cos(a)
            sy = c + (r0 + rnd.uniform(-14, 14)) * math.sin(a)
            heading = a + rnd.uniform(0.0, 2 * math.pi)
            branch(sx, sy, heading, rnd.uniform(18, 64),
                   rnd.uniform(0.55, 0.90), rnd.uniform(0.32, 0.50), 2)

    # ---- second generation, nucleated out on the glass ---------------------
    # A pane that is really frozen is not a rim with an open middle: crystals
    # start on dust and scratches too, and those smaller ferns are what make the
    # middle read as ice rather than as glass with a border.
    for _ in range(22):
        a = rnd.uniform(0.0, 2 * math.pi)
        r0 = FROST_R * rnd.uniform(0.16, 0.90)
        sx, sy = c + r0 * math.cos(a), c + r0 * math.sin(a)
        branch(sx, sy, rnd.uniform(0.0, 2 * math.pi),
               rnd.uniform(12, 34), rnd.uniform(0.36, 0.56),
               rnd.uniform(0.13, 0.23), 1)

    # ---- grain over the pane ------------------------------------------------
    # Short needles anywhere on the glass, shorter near the bezel so the edge
    # reads as a soft thinning instead of a drawn ring. This is the texture
    # that makes the middle ice rather than clean glass.
    for _ in range(300):
        a = rnd.uniform(0.0, 2 * math.pi)
        r0 = FROST_R * math.sqrt(rnd.uniform(0.0, 0.86))
        sx, sy = c + r0 * math.cos(a), c + r0 * math.sin(a)
        heading = rnd.uniform(0.0, 2 * math.pi)
        L = max(1.2, rnd.uniform(1.6, 6.4) * (1.0 - r0 / (FROST_R * 1.15)))
        ex, ey = sx + L * math.cos(heading), sy + L * math.sin(heading)
        crystals.append(
            f'<path d="M{sx:.1f} {sy:.1f} L{ex:.1f} {ey:.1f}" fill="none" '
            f'stroke="{FROST_INK}" stroke-width="0.48" stroke-linecap="round" '
            f'opacity="{rnd.uniform(0.12, 0.34):.3f}"/>')

    # ---- a few free crystals that nucleated mid-pane ------------------------
    for _ in range(9):
        a = rnd.uniform(0.0, 2 * math.pi)
        r0 = rnd.uniform(40, FROST_R - 40)
        sx, sy = c + r0 * math.cos(a), c + r0 * math.sin(a)
        for k in range(6):
            ang = k * math.pi / 3 + rnd.uniform(-0.1, 0.1)
            L = rnd.uniform(4, 11)
            crystals.append(
                f'<path d="M{sx:.1f} {sy:.1f} L'
                f'{sx + L * math.cos(ang):.1f} {sy + L * math.sin(ang):.1f}" '
                f'fill="none" stroke="{FROST_INK}" stroke-width="0.5" '
                f'stroke-linecap="round" opacity="{rnd.uniform(0.16, 0.34):.3f}"/>')

    # ---- glints: ice catches the light at the junctions --------------------
    for _ in range(55):
        a = rnd.uniform(0.0, 2 * math.pi)
        # anywhere on the pane, edge included: a glint in open glass reads as
        # dust on the dial, but a glint only near the rim reads as a halo
        r0 = FROST_R * math.sqrt(rnd.uniform(0.0, 0.86))
        crystals.append(
            f'<circle cx="{c + r0 * math.cos(a):.1f}" '
            f'cy="{c + r0 * math.sin(a):.1f}" r="{rnd.uniform(0.4, 0.8):.2f}" '
            f'fill="#ffffff" opacity="{rnd.uniform(0.30, 0.65):.3f}"/>')

    # ---- assembly ----------------------------------------------------------
    body = [
        f'<rect width="{SIZE}" height="{SIZE}" fill="url(#frostveil)"/>',
        f'<g clip-path="url(#frostdisc)">',
        # Everything is held inside the fade, so the frost has no hard edge and
        # nothing sits on the bezel. The rime granulation uses the pane mask
        # rather than the old crust, which was a ring by construction.
        f'<g mask="url(#frostpane)">',
        f'<rect width="{SIZE}" height="{SIZE}" fill="#000" '
        f'filter="url(#rimering)" opacity="{0.20 * g:.3f}"/>'
        f'<rect width="{SIZE}" height="{SIZE}" fill="#000" '
        f'filter="url(#rimefine)" opacity="{0.17 * g:.3f}"/>',
        f'<rect width="{SIZE}" height="{SIZE}" fill="#000" '
        f'filter="url(#paneice)" opacity="{0.22 * g:.3f}"/>',
        # A whisper of cold blue: ice scatters blue first, so a frozen pane is
        # never neutral grey. Almost invisible one frame at a time, and the
        # difference between "ice" and "haze" at arm's length.
        f'<circle cx="{c}" cy="{c}" r="{FROST_R}" fill="#a9cdf0" '
        f'opacity="{0.025 * g:.3f}"/>',
        f'<g filter="url(#crystalsf)">{"".join(halos)}</g>',
        "".join(crystals),
        '</g>',
        '</g>',
    ]

    return (f'<defs>{"".join(defs)}</defs>'
            f'<g opacity="{FROST_OPACITY:.3f}">' + "".join(body) + '</g>')


# --- clouds ---------------------------------------------------------------
# Cloudy (and not foggy, not freezing) the window shows clouds drifting past
# the dial.
#
# The silhouette comes from lobes (below), because a cloud IS a row of round
# bumps on a flat base and hand-placing that by eye reads as a loaf. What is
# borrowed from the blossom petals is the DRAWING: the same coarse pixel idiom,
# the same palette, the same two notes a petal is built from -- cream where the
# shape faces the sky, the palettes shadow on the trailing edge -- and the same
# crispEdges nearest-neighbour cells, so a cloudy dial and a blossom dial look
# like one watch instead of two.
#
# They sit BEHIND the type (the strip group is before hour/minutes) and slighter
# than a petal -- 0.30-0.40 alpha against a petal's 0.50 -- because a cloud is
# 44-88 px across and at full petal weight it would swallow the words. At 0.28
# the blush mixed down to mud on the panel; at 0.35 it reads as the same pink.
CLOUD_SEED = 0x51D3
CLOUD_LANES = (104.0, 180.0, 254.0)
# (sprite, lane, start px) per cloud. The starts are deliberately uneven.
#
# An even cast read as a pattern and nothing else: three clouds a third of a
# loop apart in every lane, every lane offset from the next by the same 67 px,
# and the same size three times in a row. That is the lattice-looking drift of
# the previous version -- three abreast, same rhythm, same shapes, so the eye
# locks onto the repetition instead of the weather.
#
# Two things had to be checked rather than eyeballed. Lanes 0 and 1 share a
# speed, so whatever offset a pair of them has it keeps for all 600 frames: any
# lane 1 cloud near a lane 0 cloud would sit stacked on it for the whole loop.
# The closest pair here is 80 px. And within a lane the gaps have to clear the
# half-widths of the two sprites either side of them, or they collide -- the
# gaps below are 175-225 px against half-widths of 50-71 px.
#
# The sprites differ within each lane (42/65/69 px, 73/58/42 px and 73/69/58 px)
# so neighbouring clouds never read as a pair.
#
# Movement is measured in WHOLE PIXELS PER FRAME, and that is the fix for a
# stutter that survived two earlier passes. The frames are drawn on a 1 px grid,
# so a speed of 0.74 px/frame has to be rounded: the cloud stands still for a
# frame and then lurches one pixel. At 10 fps that reads as a skipped frame, and
# a skipped frame reads as the drift restarting rather than flowing. At exactly
# k px/frame the same rectangles are drawn k cells over on every frame, so the
# motion is even by construction and there is no rounding left to go wrong.
#
# Whole-pixel speed is what decides the span. A cloud moving k px/frame has to
# wrap every CLOUD_SPAN px for the last frame to run into the first, so the span
# is 600 px -- 1 px/frame x 600 frames. It is deliberately NOT the sprite width
# any more: the span only has to clear the dial plus the sprite (600 > 360 +
# 2 x 73) for the wrap to happen entirely off screen, where the rim fade is
# already 0.0, so the seam cannot show whatever the sprite is. That also frees a
# lane from holding one sprite width: before, speed was span/loop, so two widths
# in a lane were two speeds and the pair drifted into each other -- measured as
# 11 overlapping frames.
#
# Speed is still a property of the LANE and not of the cloud: clouds sharing a
# lane at different speeds must eventually coincide. 1 px/frame for the two far
# lanes and 2 px/frame for the near one is the 2x range that reads as parallax --
# the wide near clouds sweep past while the small ones crawl. Mirroring gives
# the variety in shape instead of size.
CLOUD_CAST = (
    (2, 0, 12), (3, 1, 95), (3, 2, 40),
    (4, 0, 190), (1, 1, 300), (0, 2, 250),
    (0, 0, 415), (2, 1, 520), (1, 2, 455),   # far lanes 10 px/s, near lane 20 px/s
)
CLOUD_LANE_SPEED = (1, 1, 2)     # px per frame, indexed by lane
# Pixels one cloud travels in a loop: speed x frames, so a k px/frame cloud
# crosses it k times per strip and the loop closes exactly.
CLOUD_SPAN = float(PETAL_FRAMES)
# The disc the panel is clipped to, same radius the frost uses. Clouds fade out
# across the approach to it instead of being cut off: a cloud sliced flat by the
# bezel reads as a mistake, and one that vanishes at full strength pops.
CLOUD_R = FROST_R
# Width of the ring, inside the rim, over which cloud pixels thin to nothing.
# 70 px is wide enough that a cloud crossing the bezel looks like haze
# gathering rather than a shape being erased, and narrow enough that the
# middle of the dial still reads as solid cloud.
CLOUD_RIM_BAND = 70.0
# The petals are drawn on 1 px cells (a 10 x 12 mask at 6-13 px), so the cloud
# silhouette is generated at 2x and drawn on 1 px cells: same density as a petal,
# and the scallops are still several pixels of shape rather than a smooth blob.
CLOUD_RES = 2
CLOUD_CELL = 1
# Lighter than the dial, like the petals are: a cloud is what catches the light,
# and the blush at body weight mixed into the black to a dull mauve instead. So
# the body sits between the cream and the blush, the sky-facing rim is the
# petal's own cream, and only the trailing edge keeps the palette's shadow.
CLOUD_INK = "#f2dfe6"
CLOUD_SHADOW = PETAL_PALETTES[0][1]    # petal shadow
CLOUD_CREAM = PETAL_CREAM              # the petal's white accent

# Lobes whose undersides sit on one line, so the top scallops and the bottom
# stays flat -- that asymmetry is the whole shape. Neighbours overlap by less
# than a pixel so a one-cell notch survives between them while the body stays in
# one piece; anything the notches strand on its own is dropped, because on a
# dial a lone pixel reads as dust.
# A lobe sits ON the base line, so its top is `base - 2r` above the bottom: the
# radii must DIFFER by more than a little or every bump reaches the same height
# and the "cloud" comes out as a slab with rounded corners -- which is what the
# first attempts here did. So each base is 2 x its largest radius + 1: the tallest
# lobe then just clears the top row and the shorter ones sit below it, which is
# the whole silhouette.
#
# Two facts about these numbers, which is why they are shaped this way rather
# than scaled: the finished height is 4 x the LARGEST radius (the base does not
# change it at all), and the width is 4 x the SUM of the radii. So the aspect a
# cloud gets is sum(radii) / max(radius) -- scale every radius and the cloud only
# grows, it stays exactly as bar-like as it was. Three equal lobes give ~2.7:1,
# which reads as a bar; a tall middle with small shoulders gives 1.6-2.2:1, which
# is a cumulus. Iteration is cheap because the grid is built here, not drawn.
CLOUD_SPRITE_SPECS = (
    ((5.0, 8.0, 4.5), 17.0, 0.4),      # 70 x 34, 2.1:1 -- the standard one
    ((6.0, 8.5), 18.0, 0.4),           # 58 x 36, 1.6:1 -- a tall puff
    ((4.0, 6.5), 14.0, 0.3),           # 42 x 28, 1.5:1 -- the small far one
    ((5.5, 8.0, 5.0), 17.0, 0.3),      # 74 x 34, 2.2:1 -- the wide one
    ((4.0, 7.5, 5.0), 16.0, 0.5),      # 66 x 32, 2.1:1
)

_CLOUD_SPRITES = None


def _build_sprite(radii, base, overlap):
    radii = [r * CLOUD_RES for r in radii]
    base *= CLOUD_RES
    overlap *= CLOUD_RES
    xs, x = [], radii[0]
    for i, r in enumerate(radii):
        if i:
            x += radii[i - 1] + r - overlap
        xs.append(x)
    cols = int(round(xs[-1] + radii[-1])) + 1
    rows = int(base) + 2
    grid = [[False] * cols for _ in range(rows)]
    for cx, r in zip(xs, radii):
        cy = base - r
        for j in range(rows):
            for i in range(cols):
                if (i - cx) ** 2 + (j - cy) ** 2 <= r * r:
                    grid[j][i] = True
    # the underside of a cloud is flat: run every column down to the base line
    for i in range(cols):
        filled = [j for j in range(rows) if grid[j][i]]
        if filled:
            for j in range(filled[0], rows):
                grid[j][i] = j <= base
    # a square-ended base reads as a tray: take a step off each bottom corner
    for j, trim in ((rows - 1, 2), (rows - 2, 1)):
        live = [i for i in range(cols) if grid[j][i]]
        if len(live) > 4:
            for i in live[:trim] + live[-trim:]:
                grid[j][i] = False
    # strand-killer: a pixel with no neighbour left or right of it is a speck
    for j in range(rows):
        for i in range(cols):
            if grid[j][i] and not (i and grid[j][i - 1]) and not (
                    i + 1 < cols and grid[j][i + 1]):
                grid[j][i] = False
    # trim empty rows and columns so the sprite has a tight box
    keep_rows = [j for j in range(rows) if any(grid[j])]
    keep_cols = [i for i in range(cols) if any(grid[j][i] for j in range(rows))]
    return [[grid[j][i] for i in keep_cols] for j in keep_rows]


def _sprite_grid(which):
    global _CLOUD_SPRITES
    if _CLOUD_SPRITES is None:
        _CLOUD_SPRITES = [_build_sprite(r, b, o) for r, b, o in CLOUD_SPRITE_SPECS]
    return [list(row) for row in _CLOUD_SPRITES[which]]


_CLOUD_PLAN = None


def cloud_plan():
    """Where each cloud starts, how big its cells are, and how it drifts.

    Every number here is now a whole number of pixels or a whole number of
    pixels per frame, because the positions are drawn on a 1 px grid and a
    fractional speed is what made the drift stutter: measured over the strip, a
    0.74 px/frame cloud held its cell for one frame and then moved two, and a
    1.69 px/frame one alternated 1 px and 2 px steps.

    Start positions come from the cast and are uneven on purpose, for the reason
    given there: even spacing turns the drift into a lattice. They are also
    whole pixels, so no start needs rounding either, and none of them is 0 mod
    the span -- that is the one start that would wrap on the seam frame itself,
    the place a player is most likely to stall for reasons of its own.
    """
    global _CLOUD_PLAN
    if _CLOUD_PLAN is not None:
        return _CLOUD_PLAN
    rnd = random.Random(CLOUD_SEED)
    clouds = []
    for which, lane, start in CLOUD_CAST:
        grid = _sprite_grid(which)
        if rnd.random() < 0.5:               # mirror for variety
            grid = [list(reversed(r)) for r in grid]
        px = CLOUD_CELL
        w = len(grid[0]) * px
        y = CLOUD_LANES[lane] + rnd.uniform(-7, 7)
        clouds.append(dict(
            grid=grid,
            px=px,
            w=w,
            y=y,
            # near = wider and a little stronger
            op=0.26 + 0.12 * (w - 42) / 32.0 + rnd.uniform(-0.02, 0.02),
            # whole pixels per frame, from the lane: same lane, same speed
            speed=CLOUD_LANE_SPEED[lane],
            # whole pixels of travel, so x never needs rounding per frame
            start=start,
        ))
    _CLOUD_PLAN = clouds
    return _CLOUD_PLAN


def _cloud_rim(d):
    """1 well inside the dial, 0 at the rim -- evaluated per pixel.

    A per-cloud fade can only be right for one point of the sprite: whichever
    point it is measured from, the rest of the body is either still visible
    when it is cut by the bezel (a flat slice) or gone while it is still
    inside the dial (a cloud evaporating in mid-air). Measured: the per-cloud
    version still left 17 px of cloud outside the rim at 30 % opacity, which
    is the chop that made the loop look like it was restarting. Fading each
    pixel by its own distance from the centre has neither failure, so nothing
    is ever cut and nothing ever pops: a cloud thickens as it drifts in and
    thins as it leaves.
    """
    v = (CLOUD_R - d) / CLOUD_RIM_BAND
    v = max(0.0, min(1.0, v))
    return v * v * (3.0 - 2.0 * v)


def cloud_layer(frame):
    """One frame of clouds: the petal idiom, applied to a cloud silhouette."""
    out = []
    c0 = SIZE / 2.0
    for c in cloud_plan():
        # integer arithmetic only: x lands on a whole pixel every frame, so the
        # cloud steps exactly `speed` cells and never stalls waiting for a
        # fractional position to round up
        x = (c["start"] + c["speed"] * frame) % CLOUD_SPAN - c["w"]
        # y is fixed per cloud. A sine bob was here, and a sine that reaches its
        # turning point holds within a pixel for a frame or two, which is the
        # last way a cloud could look like it had stopped: the drift is now x
        # only, so every cloud moves every frame.
        y = c["y"]
        grid, px = c["grid"], c["px"]
        rows, cols = len(grid), len(grid[0])
        left, top = round(x), round(y - rows * px / 2)
        for j in range(rows):
            filled = [i for i in range(cols) if grid[j][i]]
            if not filled:
                continue
            last = filled[-1]
            cells = []
            for i in range(cols):
                if not grid[j][i]:
                    cells.append((None, 0.0))
                    continue
                # cream where the shape faces the sky, shadow on the trailing
                # edge -- the same two notes a petal is built from
                above = j == 0 or not grid[j - 1][i]
                colour = (CLOUD_CREAM if above
                          else CLOUD_SHADOW if i == last
                          else CLOUD_INK)
                cx = left + i * px + px / 2.0
                cy = top + j * px + px / 2.0
                # 0.02 steps keep neighbouring cells mergeable into one rect
                a = round(c["op"] * _cloud_rim(math.hypot(cx - c0, cy - c0)) * 50) / 50.0
                cells.append((colour, a) if a >= 0.02 else (None, 0.0))
            i = 0
            while i < cols:
                colour, a = cells[i]
                if colour is None:
                    i += 1
                    continue
                run = 1
                while i + run < cols and cells[i + run] == (colour, a):
                    run += 1
                out.append(f'<rect x="{left + i * px}" y="{top + j * px}" '
                           f'width="{run * px}" height="{px}" fill="{colour}" '
                           f'fill-opacity="{a:.2f}" '
                           f'shape-rendering="crispEdges"/>')
                i += run
    return "".join(out)


# --- wind -----------------------------------------------------------------
# A windy state: SHORT gust strokes (~170 px, the original shape: a bowed run,
# one loop, a bowed run out), but many of them on the dial at the same time and
# randomized over it. A breeze keeps ~3 in flight, a gale ~6.
#
# Each gust is born at a random spot inside the dial (x0 = -70..200, y = 44..316),
# drifts right far enough that its whole path ends past the right rim (x ~ 400),
# and lives one life. The head writes the stroke in, the tail follows the head,
# and in the second half of the life the tail catches the head, so the stroke is
# REMOVED -- never faded in place. Only the first 8 % of the life eases in.
#
# The three strips still exist because the engine plays fixed art and season.sh
# gates on the Beaufort bands (7.0 / 10.8 / 17.2 m/s), but they differ only in
# how many gusts they carry: 14, 20 and 28 per 60 s loop. The gust rows are
# built once per level by _wind_gusts() so the three bands cannot drift apart.
# tools/season.sh only copies these strips over `petals_*` when it is windy.
WIND_INK = "#dbe9f4"
WIND_WINDOW = 0.46      # most of its own path a gust shows at once
WIND_FADE_IN = 0.08     # ease the head in; the exit is geometric, never faded
WIND_HEAD_AT = 0.55     # share of the life spent writing the head to the end
WIND_LOOP_AT = 0.58     # loop past halfway, so the window can hold all of it
WIND_X0_RANGE = (-70.0, 200.0)     # where a stroke is born along x
WIND_Y_RANGE = (44.0, 316.0)
WIND_LEN_RANGE = (150.0, 196.0)    # short stroke, as the first wind art was
WIND_END_RANGE = (400.0, 430.0)    # where the whole stroke has left the dial
WIND_COUNTS = {"wind": 14, "wind_strong": 20, "wind_gale": 28}
WIND_SEEDS = {"wind": 11, "wind_strong": 23, "wind_gale": 37}
WIND_LIFE = 0.26        # ~15.6 s per gust at 10 fps


def _wind_gusts(n, seed):
    """n gust rows, randomized over the dial and the loop time.

    Row: x0, y, length, loop r, bend in, bend out, tilt, phase, thickness,
    alpha, drift. Deterministic for a seed, so a rebuild is the same art.
    """
    rnd = random.Random(seed)
    rows = []
    for i in range(n):
        y = rnd.uniform(*WIND_Y_RANGE)
        x0 = rnd.uniform(*WIND_X0_RANGE)
        length = rnd.uniform(*WIND_LEN_RANGE)
        drift = rnd.uniform(*WIND_END_RANGE) - x0
        phase = ((i + rnd.uniform(-0.18, 0.18)) / n) % 1.0
        sign = -1 if i % 2 else 1
        rows.append((x0, y, length,
                     rnd.uniform(9.0, 12.0),
                     sign * rnd.uniform(8.0, 12.0),
                     -sign * rnd.uniform(8.0, 12.0),
                     -sign * rnd.uniform(0.035, 0.055),
                     phase, rnd.uniform(4.2, 4.8), rnd.uniform(0.20, 0.24),
                     drift))
    return tuple(rows)


WIND_LEVELS = {lvl: dict(life=WIND_LIFE,
                         gusts=_wind_gusts(n, WIND_SEEDS[lvl]))
               for lvl, n in WIND_COUNTS.items()}

_WIND_PLANS = {}


def _wind_smooth(v):
    v = max(0.0, min(1.0, v))
    return v * v * (3 - 2 * v)


def _wind_cubic(p0, p1, p2, p3, n=40):
    out = []
    for i in range(n + 1):
        t = i / n
        u = 1 - t
        out.append((u**3 * p0[0] + 3 * u * u * t * p1[0] + 3 * u * t * t * p2[0]
                    + t**3 * p3[0],
                    u**3 * p0[1] + 3 * u * u * t * p1[1] + 3 * u * t * t * p2[1]
                    + t**3 * p3[1]))
    return out


def _wind_loop(b, n=76, ratio=0.40):
    """One prolate-cycloid loop: horizontal at both ends, crossing once."""
    a = b * ratio
    out = []
    for i in range(n + 1):
        u = -math.pi + 2 * math.pi * i / n
        out.append((a * u - b * math.sin(u), -b * math.cos(u) - b))
    return out


def _wind_path(length, b, ha, hb, rot):
    """Bowed run in, one loop, bowed run out -- an S with a loop in it."""
    x_entry = length * WIND_LOOP_AT - 1.27 * b
    x_exit = x_entry + 2.54 * b
    head = _wind_cubic((0, 0), (x_entry * 0.30, ha), (x_entry * 0.72, 0), (x_entry, 0))
    loop = [(x + x_entry + 1.27 * b, y) for x, y in _wind_loop(b)]
    tail_run = max(length - x_exit, 12.0)
    tail = _wind_cubic((x_exit, 0), (x_exit + tail_run * 0.30, 0),
                       (x_exit + tail_run * 0.64, hb), (x_exit + tail_run, 0))
    ca, sa = math.cos(rot), math.sin(rot)
    return [(x * ca - y * sa, x * sa + y * ca) for x, y in head + loop + tail]


def wind_plan(level="wind"):
    """Each gust's centreline, arc-length table and look, built once per level."""
    if level in _WIND_PLANS:
        return _WIND_PLANS[level]
    plan = []
    for (x0, y, length, b, ha, hb, rot, phase, thick, alpha,
         drift) in WIND_LEVELS[level]["gusts"]:
        pts = _wind_path(length, b, ha, hb, rot)
        acc = [0.0]
        for i in range(1, len(pts)):
            acc.append(acc[-1] + math.hypot(pts[i][0] - pts[i - 1][0],
                                            pts[i][1] - pts[i - 1][1]))
        plan.append(dict(pts=pts, acc=acc, total=acc[-1], x0=x0, y=y,
                         phase=phase, thick=thick, alpha=alpha, drift=drift))
    _WIND_PLANS[level] = plan
    return plan


def _wind_at(samples, marks, s):
    s = max(0.0, min(s, marks[-1]))
    lo, hi = 0, len(marks) - 1
    while lo < hi - 1:
        mid = (lo + hi) // 2
        lo, hi = (mid, hi) if marks[mid] <= s else (lo, mid)
    span = marks[hi] - marks[lo]
    f = 0.0 if span <= 0 else (s - marks[lo]) / span
    return (samples[lo][0] + (samples[hi][0] - samples[lo][0]) * f,
            samples[lo][1] + (samples[hi][1] - samples[lo][1]) * f)


def _wind_slice(samples, marks, a, b):
    """The visible part of the centreline, between two arc-length marks."""
    if b - a <= 0.4:
        return []
    out = [_wind_at(samples, marks, a)]
    for i, m in enumerate(marks):
        if a < m < b:
            out.append(samples[i])
    out.append(_wind_at(samples, marks, b))
    return out


def _wind_ribbon(pts, thick, alpha):
    if len(pts) < 2:
        return ""
    n = len(pts)
    acc = [0.0]
    for i in range(1, n):
        acc.append(acc[-1] + math.hypot(pts[i][0] - pts[i - 1][0],
                                        pts[i][1] - pts[i - 1][1]))
    total = acc[-1] or 1.0
    left, right = [], []
    for i, (x, y) in enumerate(pts):
        s = acc[i] / total
        w = (thick / 2.0) * (0.40 + 0.60 * (math.sin(math.pi * s) ** 0.55))
        j0, j1 = max(0, i - 1), min(n - 1, i + 1)
        dx, dy = pts[j1][0] - pts[j0][0], pts[j1][1] - pts[j0][1]
        ln = math.hypot(dx, dy) or 1.0
        nx, ny = -dy / ln, dx / ln
        left.append((x + nx * w, y + ny * w))
        right.append((x - nx * w, y - ny * w))
    d = "M " + " L ".join(f"{x:.1f},{y:.1f}" for x, y in left)
    d += " L " + " L ".join(f"{x:.1f},{y:.1f}" for x, y in reversed(right)) + " Z"
    return f'<path d="{d}" fill="{WIND_INK}" fill-opacity="{alpha:.3f}"/>'


def wind_layer(frame, level="wind"):
    """One frame of a wind strip: `wind`, `wind_strong` or `wind_gale`."""
    cfg = WIND_LEVELS[level]
    life = cfg["life"]
    t = frame / PETAL_FPS
    out = []
    for g in wind_plan(level):
        u = (t / PETAL_LOOP - g["phase"]) % 1.0
        if u >= life:
            continue
        p = u / life
        if p < WIND_HEAD_AT:              # the head writes along the path
            head = _wind_smooth(p / WIND_HEAD_AT)
            tail = max(0.0, head - WIND_WINDOW)
        else:                             # head parked off the dial; tail follows
            head = 1.0
            tail = (WIND_WINDOW + (1.0 - WIND_WINDOW)
                    * _wind_smooth((p - WIND_HEAD_AT) / (1.0 - WIND_HEAD_AT)))
        env = _wind_smooth(p / WIND_FADE_IN)
        x = g["x0"] + g["drift"] * _wind_smooth(p)
        y = g["y"] + 2.0 * math.sin(t * 0.9 + g["y"])
        moved = [(px + x, py + y) for px, py in g["pts"]]
        out.append(_wind_ribbon(
            _wind_slice(moved, g["acc"], g["total"] * tail, g["total"] * head),
            g["thick"], g["alpha"] * env))
    return "".join(out)


# --- fog ------------------------------------------------------------------
# Cloud without rain: the pane mists over. It is haze on the glass, not
# something falling in front of the time -- and, like the frost, drawn UNDER the
# words so the type is never washed out. It never shares the dial with rain, snow
# or frost: tools/season.sh picks exactly one state.
#
# One grey veil was the whole layer at first, even from edge to edge in every
# frame, and that read as a DIMMED DISPLAY: fog has banks, gaps and a
# direction, and an even wash has none of them. So the art is a choice now,
# drawn by tools/fog-art.py, and tools/fog-variant.sh applies one to the dial.
FOG_STYLES = ("banks", "drift", "ground", "wisps", "mixed", "veil")
FOG_DEFAULT = "mixed"
FOG_TOOL = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                        "..", "..", "tools", "fog-art.py")


ONES = ["", "ONE", "TWO", "THREE", "FOUR", "FIVE", "SIX", "SEVEN", "EIGHT",
        "NINE", "TEN", "ELEVEN", "TWELVE", "THIRTEEN", "FOURTEEN", "FIFTEEN",
        "SIXTEEN", "SEVENTEEN", "EIGHTEEN", "NINETEEN"]
TENS = {2: "TWENTY", 3: "THIRTY", 4: "FORTY", 5: "FIFTY"}


def minute_words(m):
    """Exact minute as words; 0 reads as O'CLOCK."""
    if m == 0:
        return "O'CLOCK"
    if m < 20:
        return ONES[m]
    return TENS[m // 10] + (" " + ONES[m % 10] if m % 10 else "")


def text(x, y, s, size, fill="#ffffff", track=3, anchor="end",
         weight="normal", family=FONT, opacity=1, word=None):
    ws = f' word-spacing="{word}"' if word is not None else ""
    return (f'<text x="{x}" y="{y}" font-family="{family}" font-size="{size}" '
            f'fill="{fill}" fill-opacity="{opacity}" letter-spacing="{track}"{ws} '
            f'text-anchor="{anchor}" font-weight="{weight}">{s}</text>')


def kanji(x, y, size, fill, ch):
    return (f'<text x="{x}" y="{y}" font-family="{KANJI_FONT}" font-size="{size}" '
            f'fill="{fill}" text-anchor="middle">{ch}</text>')


def rule(x1, y, x2, colour="#3a3a3a", h=0.6):
    """A hairline that bows with the round dial, soft rounded ends."""
    half = (x2 - x1) / 2.0
    sag = 8.0
    r = (half * half + sag * sag) / (2 * sag)
    sweep = 1 if y < SIZE / 2 else 0      # bow away from the centre
    return (f'<path d="M {x1} {y} A {r:.1f} {r:.1f} 0 0 {sweep} {x2} {y}" '
            f'fill="none" stroke="{colour}" stroke-width="1" stroke-linecap="round"/>')


def hairline(x1, y, x2, colour="#3a3a3a"):
    """A straight, thin rule with clean ends."""
    return (f'<line x1="{x1}" y1="{y}" x2="{x2}" y2="{y}" stroke="{colour}" '
            f'stroke-width="1" stroke-linecap="butt"/>')


def it_is():
    return text(RIGHT, IT_STYLE["y"], IT_TEXT, IT_STYLE["size"],
                IT_STYLE["ink"], IT_STYLE["track"], word=IT_STYLE["word"])


def svg(body, background=True):
    bg = f'<rect width="{SIZE}" height="{SIZE}" fill="#000"/>' if background else ""
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{SIZE}" height="{SIZE}">'
            f'{bg}{body}</svg>')


def render_hi(name, out, body, background=True, scale=4):
    """Render at `scale` x and downsample: only for art whose detail is finer
    than a pixel at 360.

    The frost is hairline crystals and 1 px rime. Drawn straight at 360, every
    crystal is a one-pixel line the rasteriser can only snap or drop, which is
    what made the ferns look like scratches; at 4x the same geometry is four
    pixels wide with real anti-aliasing, and the downsample keeps the softness.
    """
    tmp = os.path.join(out, "_tmp.svg")
    bg = f'<rect width="{SIZE}" height="{SIZE}" fill="#000"/>' if background else ""
    with open(tmp, "w", encoding="utf-8") as fh:
        fh.write(f'<svg xmlns="http://www.w3.org/2000/svg" '
                 f'width="{SIZE * scale}" height="{SIZE * scale}" '
                 f'viewBox="0 0 {SIZE} {SIZE}">{bg}{body}</svg>')
    subprocess.run(["magick", "-background", "none", tmp, "-depth", "8",
                    "-colorspace", "sRGB", "-filter", "Lanczos",
                    "-resize", f"{SIZE}x{SIZE}",
                    "-define", "png:color-type=" + ("2" if background else "6"),
                    os.path.join(out, name)], check=True)
    os.unlink(tmp)


def render(name, out, body, background=True):
    tmp = os.path.join(out, "_tmp.svg")
    with open(tmp, "w", encoding="utf-8") as fh:
        fh.write(svg(body, background))
    # The Tizen loader only decodes RGB(A) PNGs. Grayscale output renders black.
    ctype = "2" if background else "6"   # 2 = RGB, 6 = RGBA
    subprocess.run(["magick", "-background", "none", tmp, "-depth", "8",
                    "-colorspace", "sRGB", "-define", "png:color-type=" + ctype,
                    os.path.join(out, name)], check=True)
    os.unlink(tmp)


def ink_box(out, body):
    """Tight ink bounds of a transparent layer: (x0, y0, x1, y1) in px.

    The hairline has to follow the real glyphs, so measure them instead of
    guessing from the font metrics.
    """
    base = os.path.join(out, "_bbox")
    with open(base + ".svg", "w", encoding="utf-8") as fh:
        fh.write(svg(body, background=False))
    subprocess.run(["magick", "-background", "none", base + ".svg", "-depth", "8",
                    base + ".png"], check=True)
    geom = subprocess.run(["magick", base + ".png", "-format", "%@", "info:"],
                          check=True, capture_output=True, text=True).stdout.strip()
    os.unlink(base + ".svg")
    os.unlink(base + ".png")
    m = re.match(r"(\d+)x(\d+)([-+]\d+)([-+]\d+)", geom)
    if not m:
        raise SystemExit("could not measure IT IS: %r" % geom)
    w, h, x, y = (int(g) for g in m.groups())
    return x, y, x + w, y + h


def date_box(out):
    """Geometry of the date strip, measured from the real glyphs.

    Returned once and reused for the static box, the dot and every date image,
    so nothing can drift out of alignment with the cell it sits in.
    """
    s = DATE_STYLE
    wd_w = max(ink_box(out, text(0, s["y"], w, s["size"], "#ffffff",
                             s["track"], anchor="start"))[2] for w in WEEKDAY_NAMES)
    mo_w = max(ink_box(out, text(0, s["y"], m, s["size"], "#ffffff",
                             s["track"], anchor="start"))[2] for m in MONTHS)
    dot_w = ink_box(out, text(0, s["y"], "\u00b7", s["size"], "#ffffff",
                             s["track"], anchor="start"))[2]
    # Anchors, right to left: the number cell sits on the block's right edge;
    # the month ends a fixed gap before it; the dot a fixed gap before the
    # widest month; the weekday a fixed gap before the dot.
    num_left = RIGHT - s["num_cell"]
    mo_right = num_left - s["num_gap"]
    # The month is centred in a cell of the widest month's width, so its few
    # pixels of slack split evenly either side of it: half shows as air after
    # the dot, half as air before the number. Pushing all of it to one side made
    # the dot look glued to the weekday.
    mo_c = mo_right - mo_w / 2.0
    dot_c = mo_right - mo_w - s["dot_arm"] - dot_w / 2.0
    wd_right = dot_c - dot_w / 2.0 - s["dot_arm"]
    x = wd_right - wd_w - s["pad"]
    total = RIGHT - x
    top = s["y"] - (s["box_h"] - s["num_size"]) - 5   # caps centred in the cell
    num_c = num_left + s["num_cell"] / 2.0
    num_y = top + s["box_h"] / 2.0 + s["num_size"] * 0.36
    return dict(x=x, top=top, total=total, wd_right=wd_right, dot_c=dot_c,
                mo_c=mo_c, num_c=num_c, num_y=num_y)


def temp_label(t):
    """-3 reads as U+2212 + 3 + degree: a real minus, not a hyphen."""
    return ("\u2212" + str(-t) if t < 0 else str(t)) + "\u00b0"


def temp_name(t):
    return "temp_m%02d.png" % -t if t < 0 else "temp_p%02d.png" % t


def temp_layer(t):
    s = TEMP_STYLE
    return text(s["x"], s["y"], temp_label(t), s["size"], s["ink"],
                s["track"], anchor=s["anchor"])


# --- asking the engine for weather ----------------------------------------
# Measured on the device, twice:
#
#   * a stock face's complication shows the real reading at the same moment
#     this face draws 0deg, so the watch has weather and the engine has it too;
#   * a probe part conditioned on `weather.type` changed nothing -- the record
#     the CDATA expressions see stayed at its defaults (valid state, 0 degrees).
#
# So the expressions are not the road. The parts that DO move with weather in
# every stock face are `source` parts: `<condition source="weather.type">` for
# the icon, `<format source="weather.currentTemperature"/>` for the number.
# That is also how this face's hour and minute layers work -- `<condition
# source="hour0-11"><range .../>` -- and they have never been wrong.
#
# The reading therefore uses a source part now, with one integer range per
# degree (the same half-open shape as the hour ranges: start inclusive, end
# exclusive). The open ranges at both ends catch anything outside the table.
# `weather.currentTemperature` is whole degrees, so ranges and not .5 buckets:
# -4 is the range [-4, -3), which is what the Weather app itself displays.
WEATHER_TEXT = (
    '\t\t<group name="temp" x="0" y="0" width="360" height="360">\n'
    '\t\t\t<part type="image" x="0" y="0" width="360" height="360">\n'
    '\t\t\t\t<image>\n'
    '\t\t\t\t\t<condition source="weather.currentTemperature">\n'
    '{ranges}\n'
    '\t\t\t\t\t</condition>\n'
    '\t\t\t\t</image>\n'
    '\t\t\t</part>\n'
    '\t\t</group>\n')


def temperature_group():
    """The reading, as one range table over the engine's own weather source."""
    s = TEMP_STYLE
    rows = []
    rows.append('\t\t\t\t\t\t<range start_value="%d" end_value="%d">%s%s'
                '</range>' % (s["lo"] - 40, s["lo"], PREFIX, temp_name(s["lo"])))
    for t in range(s["lo"], s["hi"] + 1):
        rows.append('\t\t\t\t\t\t<range start_value="%d" end_value="%d">%s%s'
                    '</range>' % (t, t + 1, PREFIX, temp_name(t)))
    rows.append('\t\t\t\t\t\t<range start_value="%d" end_value="%d">%s%s'
                '</range>' % (s["hi"] + 1, s["hi"] + 40, PREFIX,
                              temp_name(s["hi"])))
    return WEATHER_TEXT.format(ranges="\n".join(rows))


def date_frame(box):
    """The ruled box and the dot: the two parts that never change."""
    s = DATE_STYLE
    return "".join([
        f'<rect x="{box["x"]}" y="{box["top"]}" width="{box["total"]}" '
        f'height="{s["box_h"]}" fill="none" stroke="{s["stroke"]}" '
        f'stroke-width="1"/>',
        text(box["dot_c"], s["y"], "\u00b7", s["size"], s["ink"], 0,
             anchor="middle"),
    ])


def static_layer(label_box, date):
    """Everything that never changes."""
    x0, _, _, y1 = label_box
    return "".join([
        kanji(KANJI_X, KANJI_Y[0], KANJI_SIZE, KANJI_INK, "改"),
        kanji(KANJI_X, KANJI_Y[1], KANJI_SIZE, KANJI_INK, "善"),
        it_is(),
        # thin rule sitting just under the measured IT IS ink
        hairline(x0 - 1, y1 + 3, RIGHT),  # thin rule just under the measured ink
        date_frame(date),
    ])


def date_groups(date):
    """The three date images as <compare eq> tables, the way the ROM does it.

    Each <part> is keyed on one clock value, so the strip is three independent
    images stacked: the weekday, the month and the day number.
    """

    def part(name, src, pairs):
        body = "\n".join(
            '\t\t\t\t\t<compare eq="%d"><image filepath="%s%s"/></compare>'
            % (value, PREFIX, fname) for value, fname in pairs)
        return f'''\t\t<group name="{name}" x="0" y="0" width="360" height="360">
\t\t\t<part type="image" x="0" y="0" width="360" height="360">
\t\t\t\t<image>
\t\t\t\t\t<condition source="{src}">
{body}
\t\t\t\t\t</condition>
\t\t\t\t</image>
\t\t\t</part>
\t\t</group>
'''

    weekdays = [(WEEKDAY_BASE + i, "wd_%d.png" % i)
                for i in range(len(WEEKDAY_NAMES))]
    months = [(MONTH_BASE + i, "mon_%02d.png" % (i + 1))
              for i in range(len(MONTHS))]
    days = [(d, "day_%02d.png" % d) for d in range(1, 32)]
    return (part("weekday", SRC_WEEKDAY, weekdays) +
            part("month", SRC_MONTH, months) +
            part("day", SRC_DAY, days))


def render_wind_strips(out):
    """The three wind strips, 600 frames each. The `wind_` prefix clears all
    three before writing, so no stale frame can survive a rebuild."""
    for old in os.listdir(out):
        if old.startswith("wind_") and old.endswith(".png"):
            os.unlink(os.path.join(out, old))
    for level in WIND_LEVELS:
        for s in range(PETAL_FRAMES):
            render("%s_%03d.png" % (level, s), out,
                   wind_layer(s, level), background=False)


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "out", FACE_ID)
    os.makedirs(out, exist_ok=True)
    if "wind" in sys.argv[2:]:
        # Rebuild just the wind strips (the rest of the art takes minutes and
        # its inputs did not change).
        render_wind_strips(out)
        print("wrote wind strips in", out)
        return

    # static background (the label is measured first so the rule can sit tight,
    # and the date strip's cells are measured before its box is drawn)
    label_box = ink_box(out, it_is())
    date = date_box(out)
    render("bg.png", out, static_layer(label_box, date))

    # date layers: one image per weekday, month and day number
    ds = DATE_STYLE
    for i, name in enumerate(WEEKDAY_NAMES):
        render("wd_%d.png" % i, out,
               text(date["wd_right"], ds["y"], name, ds["size"], ds["ink"],
                    ds["track"], anchor="end"), background=False)
    for i, name in enumerate(MONTHS):
        render("mon_%02d.png" % (i + 1), out,
               text(date["mo_c"], ds["y"], name, ds["size"], ds["ink"],
                    ds["track"], anchor="middle"), background=False)
    for d in range(1, 32):
        render("day_%02d.png" % d, out,
               text(date["num_c"], date["num_y"], str(d), ds["num_size"],
                    "#ffffff", 0, anchor="middle"), background=False)

    # hour layer
    for h, word in enumerate(HOURS):
        render("hour_%02d.png" % h, out,
               text(RIGHT, HOUR_STYLE["y"], word, HOUR_STYLE["size"],
                    "#ffffff", HOUR_STYLE["track"]),
               background=False)

    # minute layer
    for m in range(60):
        render("mins_%02d.png" % m, out,
               text(RIGHT, MIN_STYLE["y"], minute_words(m), MIN_STYLE["size"],
                    "#ffffff", MIN_STYLE["track"]),
               background=False)

    # temperature: one transparent frame per whole degree, on the full canvas
    # so the numeral lands where the mock measured it rather than where a part
    # offset puts it
    for old in os.listdir(out):
        if old.startswith("temp_") and old.endswith(".png"):
            os.unlink(os.path.join(out, old))
    ts = TEMP_STYLE
    for t in range(ts["lo"], ts["hi"] + 1):
        render(temp_name(t), out, temp_layer(t), background=False)

    # drift film strips: one image per animation frame, transparent overlay,
    # one whole strip per weather kind (blossom / snow / leaf / rain)
    for kind, style in KIND_STYLE.items():
        prefix = style["file"] + "_"
        for old in os.listdir(out):
            if old.startswith(prefix) and old.endswith(".png"):
                os.unlink(os.path.join(out, old))
        for s in range(PETAL_FRAMES):
            render("%s%03d.png" % (prefix, s), out,
                   particle_layer(s, kind), background=False)

    # THE BLOSSOM STRIP GETS ITS OWN NAME TOO. `petals_*.png` is the LIVE set --
    # the names the XML plays and every swap writes -- so a state that is itself
    # 600 frames of one picture (the ice, see ICE) has to be able to overwrite
    # them and still leave a way back. Blossom used to exist only as `petals_*`;
    # it keeps a private copy under `blossom_*` (600 small files) so the chooser
    # can always name it, whichever state the dial is in.
    for old in os.listdir(out):
        if old.startswith("blossom_") and old.endswith(".png"):
            os.unlink(os.path.join(out, old))
    for s in range(PETAL_FRAMES):
        shutil.copyfile(os.path.join(out, "petals_%03d.png" % s),
                        os.path.join(out, "blossom_%03d.png" % s))

    # the cloud strip: the "cold and dry" state is drifting cloud, not a frost
    # over the whole pane (see the note above cloud_layer).
    for old in os.listdir(out):
        if old.startswith("clouds_") and old.endswith(".png"):
            os.unlink(os.path.join(out, old))
    for s in range(PETAL_FRAMES):
        render("clouds_%03d.png" % s, out, cloud_layer(s), background=False)

    # the wind strips: one per strength level, only ever swapped in by
    # tools/season.sh and only while the reading says it is actually windy (see
    # the note above wind_layer). The `wind_` prefix clears all three.
    render_wind_strips(out)

    # the empty strip: 300 identical transparent frames, so a freezing clear
    # day can still be a strip (the engine can only play a set, not nothing --
    # the alternative was leaving a stale season on the dial). One render, 299
    # copies: they are byte-identical on purpose.
    for old in os.listdir(out):
        if old.startswith("clear_") and old.endswith(".png"):
            os.unlink(os.path.join(out, old))
    render("clear_000.png", out, "", background=False)
    for s in range(1, PETAL_FRAMES):
        shutil.copyfile(os.path.join(out, "clear_000.png"),
                        os.path.join(out, "clear_%03d.png" % s))

    # the frozen pane, as ONE strip state (see ICE): the chooser links this over
    # the live petals_*.png names, so it needs no frames of its own and no group
    # of its own. Supersampled: see render_hi -- the frost is the one layer whose
    # detail is finer than a pixel. The old `frost*.png` stills and the frozen
    # frames that replaced them are removed here so a stale copy cannot ship and
    # be picked up by anything that still thinks the ice is an overlay.
    for old in (["frost.png", "frost_on.png", "frost_off.png", ICE_PNG,
                 "fog.png", "fog_on.png", "fog_off.png"]
                + ["frost_%03d.png" % s for s in range(64)]
                + ["fog_%s_on.png" % s for s in FOG_STYLES]
                + ["fog_%s_preview.png" % s for s in FOG_STYLES]):
        p = os.path.join(out, old)
        if os.path.exists(p):
            os.unlink(p)
    render_hi(ICE_PNG, out, frost_layer(), background=False)
    # Every fog design is generated, and `fog_on.png` (the file the dial reads)
    # is a copy of the default: one layer is a choice now, so the designs can
    # be swapped without touching the XML or the rules.
    # The text layer first: tools/fog-art.py puts each design under it, so a
    # design can be looked at on the dial before it is pushed to the watch.
    render("_fogtext.png", out,
           text(RIGHT, HOUR_STYLE["y"], HOURS[10], HOUR_STYLE["size"],
                "#ffffff", HOUR_STYLE["track"]) +
           text(RIGHT, MIN_STYLE["y"], minute_words(10), MIN_STYLE["size"],
                "#ffffff", MIN_STYLE["track"]), background=False)
    # The count and rate come FROM tools/fog-art.py: the XML and the artwork
    # have to agree on them, and two constants that can drift apart is how a
    # dial ends up with a strip it cannot play.
    fog_count, FOG_FPS = (int(x) for x in subprocess.run(
        [sys.executable, os.path.normpath(FOG_TOOL), "--info"],
        capture_output=True, text=True, check=True).stdout.split())
    subprocess.run([sys.executable, os.path.normpath(FOG_TOOL), out], check=True)
    # Only the previews keep the text layer; the face itself has it drawn once
    # in the XML, and a stray _fogtext.png would ship in the art tarball.
    os.unlink(os.path.join(out, "_fogtext.png"))
    shutil.copyfile(os.path.join(out, "fog_%s_on.png" % FOG_DEFAULT),
                    os.path.join(out, "fog_on.png"))
    # ...and its frames become the live strip, so a fresh install has moving fog
    # before any tool has run. season.sh swaps these same names later.
    for n in range(fog_count):
        shutil.copyfile(os.path.join(out, "fog_%s_%03d.png" % (FOG_DEFAULT, n)),
                        os.path.join(out, "fog_%03d.png" % n))
    render("fog_off.png", out, "", background=False)
    shutil.copyfile(os.path.join(out, "fog_off.png"),
                    os.path.join(out, "fog.png"))

    # picker preview: 10:10 with a fixed date, so the thumbnail shows the strip
    render("_preview.png", out,
           text(RIGHT, HOUR_STYLE["y"], HOURS[10], HOUR_STYLE["size"],
                "#ffffff", HOUR_STYLE["track"]) +
           text(RIGHT, MIN_STYLE["y"], minute_words(10), MIN_STYLE["size"],
                "#ffffff", MIN_STYLE["track"]) +
           text(date["wd_right"], ds["y"], "THU", ds["size"], ds["ink"],
                ds["track"], anchor="end") +
           text(date["mo_c"], ds["y"], "NOV", ds["size"], ds["ink"],
                ds["track"], anchor="middle") +
           text(date["num_c"], date["num_y"], "26", ds["num_size"],
                "#ffffff", 0, anchor="middle") +
           temp_layer(-1))   # the strip's thumbnail still needs a reading
    subprocess.run(["magick", os.path.join(out, "bg.png"),
                    os.path.join(out, "_preview.png"), "-composite",
                    os.path.join(out, FACE_ID + ".png")], check=True)
    os.unlink(os.path.join(out, "_preview.png"))

    mins_ranges = "\n".join(
        '\t\t\t\t\t<range start_value="%d" end_value="%d">%smins_%02d.png</range>'
        % (m, m + 1, PREFIX, m) for m in range(60))
    hour_ranges = "\n".join(
        '\t\t\t\t\t<range start_value="%d" end_value="%d">%shour_%02d.png</range>'
        % (h, h + 1, PREFIX, h) for h in range(12))
    # <image-set> is what the stock faces use for real animation: the engine
    # plays these itself at `delay` ms per frame, independent of the 1 Hz clock
    # tick. 300 x 100 ms = a 30 s loop.
    #
    # It is UNCONDITIONAL, and that is a measurement, not a preference. Two
    # installs tried to pick the strip by weather with the same `source`
    # machinery the temperature uses:
    #
    #   1. <range><image-set .../></range>            -> nothing drifts at all,
    #      and not even the <default> branch drew, so the whole part was dead;
    #   2. <range><image><image-set .../></image></range>  (the wrapper shape
    #      galileo-f2 uses for static art)          -> still nothing.
    #
    # So a condition branch on this engine resolves to ONE static image and
    # cannot hold an <image-set>. The seasons are therefore swapped by
    # filenames instead: art is re-read live (the XML is not), so
    # tools/season.sh copies the matching strip (`snow_*`, `leaf_*`, `petals_*`)
    # over `petals_000..299` and the dial changes without a re-pick.
    petal_frames = "\n".join(
        '\t\t\t\t\t<image filepath="%spetals_%03d.png"/>' % (PREFIX, s)
        for s in range(PETAL_FRAMES))

    # The fog is a strip too, and the engine plays it the same way it plays the
    # petals: `fog_count` frames of slowly advected, slowly morphing mist.
    fog_frames = "\n".join(
        '\t\t\t\t\t<image filepath="%sfog_%03d.png"/>' % (PREFIX, n)
        for n in range(fog_count))

    # Drift is only in the normal layer. The ambient (always-on) call omits
    # this group entirely, so nothing falls over the AOD screen.
    #
    # The group sits BEFORE hour/minutes/date/temp: the particles pass behind
    # the type. That was not the first order -- petals over the words looked
    # fine while they were 6-13 px, but rain's drops are 8-26 px lenses and a
    # bead sitting on "THIRTY EIGHT" made the time unreadable. Behind the type
    # the words stay crisp and the drop reads as being beyond the glass.
    petal_group = f'''\t\t<group name="petals" x="0" y="0" width="360" height="360">
\t\t\t<part type="image" x="0" y="0" width="360" height="360">
\t\t\t\t<image-set delay="{1000 // PETAL_FPS}" repeat="true" delay_repeat="0">
{petal_frames}
\t\t\t\t</image-set>
\t\t\t</part>
\t\t</group>
'''

    date_groups_xml = date_groups(date)
    temp_xml = temperature_group()

    # Normal layer: the mist moves. Ambient (always-on): one still frame, because
    # 15 fps of drifting haze on a screen whose whole point is to cost almost
    # nothing is battery spent on something read at a glance.
    fog_group = f'''\t\t<group name="fog" x="0" y="0" width="360" height="360">
\t\t\t<part type="image" x="0" y="0" width="360" height="360">
\t\t\t\t<image-set delay="{1000 // FOG_FPS}" repeat="true" delay_repeat="0">
{fog_frames}
\t\t\t\t</image-set>
\t\t\t</part>
\t\t</group>
'''
    fog_aod = f'''\t\t<group name="fog" x="0" y="0" width="360" height="360">
\t\t\t<part type="image" x="0" y="0" width="360" height="360">
\t\t\t\t<image filepath="{PREFIX}fog_000.png"/>
\t\t\t</part>
\t\t</group>
'''



    def groups(attr, petals=True):
        return f'''\t<groups{attr}>
\t\t<group name="bg" x="0" y="0" width="360" height="360">
\t\t\t<part type="image" x="0" y="0" width="360" height="360">
\t\t\t\t<image filepath="{PREFIX}bg.png"/>
\t\t\t</part>
\t\t</group>
{fog_group if petals else fog_aod}{petal_group if petals else ""}\t\t<group name="hour" x="0" y="0" width="360" height="360">
\t\t\t<part type="image" x="0" y="0" width="360" height="360">
\t\t\t\t<image>
\t\t\t\t\t<condition source="hour0-11">
{hour_ranges}
\t\t\t\t\t</condition>
\t\t\t\t</image>
\t\t\t</part>
\t\t</group>
\t\t<group name="minutes" x="0" y="0" width="360" height="360">
\t\t\t<part type="image" x="0" y="0" width="360" height="360">
\t\t\t\t<image>
\t\t\t\t\t<condition source="minute">
{mins_ranges}
\t\t\t\t\t</condition>
\t\t\t\t</image>
\t\t\t</part>
\t\t</group>
{date_groups_xml}{temp_xml}\t</groups>'''

    xml = f'''<?xml version="1.0" encoding="UTF-8"?>
<watchface>
\t<metadata key="clock-type" value="{FACE_ID}"/>
\t<metadata key="preview_time" value="10:10:00"/>
{groups("")}
{groups(' type="ambient-fullcolor"', petals=False)}
</watchface>
'''
    with open(os.path.join(out, "watchface.xml"), "w", encoding="utf-8") as fh:
        fh.write(xml)

    result = f'''<?xml version="1.0" encoding="UTF-8"?>
<Application type="clock">
\t<PackageName>{FACE_ID}</PackageName>
\t<DisplayName>Word Clock</DisplayName>
\t<Preview>
\t\t<ClockType>{FACE_ID}</ClockType>
\t\t<Backgrounds/>
\t\t<FontColor>
\t\t\t<Color a="255" b="255" g="255" r="255">White</Color>
\t\t</FontColor>
\t</Preview>
\t<Result/>
</Application>
'''
    with open(os.path.join(out, FACE_ID + "_result.xml"), "w", encoding="utf-8") as fh:
        fh.write(result)

    print("wrote", out)
    print("IT IS ink box: x %d..%d, bottom %d" % (label_box[0], label_box[2], label_box[3]))
    print("kanji: size %d at x=%d, baselines %d/%d"
          % (KANJI_SIZE, KANJI_X, KANJI_Y[0], KANJI_Y[1]))


if __name__ == "__main__":
    main()
