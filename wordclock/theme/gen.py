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
import re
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

# --- spirit blossom petals -------------------------------------------------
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
PETAL_FPS = 10            # 100 ms per frame
PETAL_FRAMES = 300        # 300 frames / 10 fps = the same 30 s loop
PETAL_LOOP = PETAL_FRAMES / PETAL_FPS      # 30 s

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
PETALS = [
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


def petal_sprite(x, y, size, alpha, tilt, palette, accent):
    """One pixel petal: the mask above, a shadowed edge, one white accent.

    Sampled nearest-neighbour, so every edge lands on a whole pixel and the
    result stays crisp instead of turning into an anti-aliased grey smudge.
    """
    ink, edge = palette
    op = alpha / 255.0
    white = PETAL_ACCENTS[accent]
    rows, cols = len(PETAL_MASK), len(PETAL_MASK[0])
    w = max(4, size)
    h = max(5, round(w * PETAL_ASPECT))
    xi, yi = round(x), round(y)
    out = []
    for j in range(h):
        sr = min(rows - 1, int(j * rows / h))
        line = PETAL_MASK[sr]
        # shear with height: the petal tilts as it flutters
        bx = xi + round(tilt * (j / (h - 1) - 0.5) * 2)
        # sample the whole row first, then emit merged runs of one colour
        cells = []
        for i in range(w):
            sc = min(cols - 1, int(i * cols / w))
            if line[sc] != "#":
                cells.append(None)
            elif white(sr, sc):
                cells.append(PETAL_CREAM)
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


def petal_layer(frame):
    """One frame of drifting blossoms, as the 3 fps film strip.

    The engine plays these with <image-set delay="333">, so this is real
    motion, not one image per clock tick. Each petal falls at its own speed (a
    whole number of crossings per loop), drifts left, sways and tilts; all
    three motions complete a whole number of cycles per loop, so the last frame
    runs straight into the first without a visible jump.
    """
    t = frame / PETAL_FPS
    out = []
    for (x0, y0, size, alpha, cycles, sway, sway_cycles, phase, tilt,
         palette, accent) in PETALS:
        span_y = SIZE + size
        vy = cycles * span_y / PETAL_LOOP
        y = (y0 + vy * t) % span_y - size
        # wrap across the dial so petals keep arriving from the right and the
        # whole screen stays covered instead of thinning into one column
        span_x = SIZE + 2 * size
        vx = span_x / PETAL_LOOP
        theta = 2 * math.pi * (sway_cycles * t / PETAL_LOOP + phase)
        x = (x0 - vx * t + sway * math.sin(theta)) % span_x - size
        out.append(petal_sprite(x, y, size, alpha, tilt * math.cos(theta),
                                PETAL_PALETTES[palette], accent))
    return "".join(out)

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


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "out", FACE_ID)
    os.makedirs(out, exist_ok=True)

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

    # petal film strip: one image per animation frame, transparent overlay
    for old in os.listdir(out):
        if old.startswith("petals_") and old.endswith(".png"):
            os.unlink(os.path.join(out, old))
    for s in range(PETAL_FRAMES):
        render("petals_%03d.png" % s, out, petal_layer(s), background=False)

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
    # tick. 90 x 333 ms = a 30 s loop, at 3 redraws per second instead of 10.
    petal_frames = "\n".join(
        '\t\t\t\t\t<image filepath="%spetals_%03d.png"/>' % (PREFIX, s)
        for s in range(PETAL_FRAMES))

    # Petals are only in the normal layer. The ambient (always-on) call omits
    # this group entirely, so nothing falls over the AOD screen.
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

    def groups(attr, petals=True):
        return f'''\t<groups{attr}>
\t\t<group name="bg" x="0" y="0" width="360" height="360">
\t\t\t<part type="image" x="0" y="0" width="360" height="360">
\t\t\t\t<image filepath="{PREFIX}bg.png"/>
\t\t\t</part>
\t\t</group>
\t\t<group name="hour" x="0" y="0" width="360" height="360">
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
{date_groups_xml}{temp_xml}{petal_group if petals else ""}\t</groups>'''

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
