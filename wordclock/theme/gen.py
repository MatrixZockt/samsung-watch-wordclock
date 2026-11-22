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
KANJI_X = 98            # centre of the stacked kanji column
KANJI_Y = (147, 316)     # baselines of 改 / 善 (column centred on the dial)
KANJI_SIZE = 136         # see tools/fit-kanji.py: largest column that fits
KANJI_INK = "#141414"    # behind the text, still readable

HOUR_STYLE = dict(size=46, track=1, y=184)
MIN_STYLE = dict(size=18, track=2, y=220)

# The label above the hour. Tracking inside the words, an explicit word gap
# so "IT" and "IS" are one phrase, not four floating letters.
IT_TEXT = "IT IS"
IT_STYLE = dict(size=14, track=7, word=9, y=116, ink="#8a8a8a")

HOURS = ["TWELVE", "ONE", "TWO", "THREE", "FOUR", "FIVE",
         "SIX", "SEVEN", "EIGHT", "NINE", "TEN", "ELEVEN"]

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


def static_layer(label_box):
    """Everything that never changes."""
    x0, _, _, y1 = label_box
    return "".join([
        kanji(KANJI_X, KANJI_Y[0], KANJI_SIZE, KANJI_INK, "改"),
        kanji(KANJI_X, KANJI_Y[1], KANJI_SIZE, KANJI_INK, "善"),
        it_is(),
        # thin rule sitting just under the measured IT IS ink
        hairline(x0 - 1, y1 + 3, RIGHT),  # thin rule just under the measured ink
    ])


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "out", FACE_ID)
    os.makedirs(out, exist_ok=True)

    # static background (the label is measured first so the rule can sit tight)
    label_box = ink_box(out, it_is())
    render("bg.png", out, static_layer(label_box))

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

    # picker preview: 10:10
    render("_preview.png", out,
           text(RIGHT, HOUR_STYLE["y"], HOURS[10], HOUR_STYLE["size"],
                "#ffffff", HOUR_STYLE["track"]) +
           text(RIGHT, MIN_STYLE["y"], minute_words(10), MIN_STYLE["size"],
                "#ffffff", MIN_STYLE["track"]))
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

    def groups(attr):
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
\t</groups>'''

    xml = f'''<?xml version="1.0" encoding="UTF-8"?>
<watchface>
\t<metadata key="clock-type" value="{FACE_ID}"/>
\t<metadata key="preview_time" value="10:10:00"/>
{groups("")}
{groups(' type="ambient-fullcolor"')}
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
