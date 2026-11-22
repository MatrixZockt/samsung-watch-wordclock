#!/usr/bin/env python3
"""Build wordclock/wordclock.face — the Facer watch-app face format.

A .face file is a ZIP holding:
  watchface.json     base64 of the layer array
  description.json   title / format
  settings.json      (copied from the shipped starter face)
  complications.json (empty, copied from the starter face)
  preview.png        picker thumbnail
  images/<key>       referenced by a layer's "hash"
  fonts/<name>       referenced by a layer's "new_font_name"

Coordinates are in the face's 320-unit design space (the shipped starter face
uses 320 too); the watch renderer scales that to the 360x360 screen.
"""
import base64
import json
import os
import random
import shutil
import string
import sys
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WC = os.path.join(ROOT, "wordclock")
FACE = os.path.join(WC, "wordclock.face")
CHROME = os.path.join(WC, "chrome-flat.png")
STARTER = "/tmp/facer-face"          # unpacked shipped starter face (scratch)
FONT_SRC = "/tmp/facer-tpk/res/wgt/fonts/Lato-Regular.ttf"

# ---- layout, scaled from the 360 design in wordclock/index.html -------------
S = 320.0 / 360.0
CHAR_W = 20.0 * S
GAP = 9.0 * S
ROW_H = 24.0 * S
FONT = 16.0 * S
ROWS_TOP = (320.0 - 10 * ROW_H) / 2.0

LINES = [
    ["IT", "IS"],
    ["QUARTER"],
    ["TWENTY_M", "FIVE_M"],
    ["HALF", "TEN_M", "TO"],
    ["PAST", "NINE"],
    ["ONE", "SIX", "THREE"],
    ["FOUR", "FIVE_H", "TWO"],
    ["EIGHT", "ELEVEN"],
    ["SEVEN", "TWELVE"],
    ["TEN_H", "OCLOCK"],
]

TEXT = {
    "IT": "IT", "IS": "IS", "QUARTER": "QUARTER",
    "TWENTY_M": "TWENTY", "FIVE_M": "FIVE",
    "HALF": "HALF", "TEN_M": "TEN", "TO": "TO",
    "PAST": "PAST", "NINE": "NINE",
    "ONE": "ONE", "SIX": "SIX", "THREE": "THREE",
    "FOUR": "FOUR", "FIVE_H": "FIVE", "TWO": "TWO",
    "EIGHT": "EIGHT", "ELEVEN": "ELEVEN",
    "SEVEN": "SEVEN", "TWELVE": "TWELVE",
    "TEN_H": "TEN", "OCLOCK": "OCLOCK",
}

HOURS = ["TWELVE", "ONE", "TWO", "THREE", "FOUR", "FIVE_H",
         "SIX", "SEVEN", "EIGHT", "NINE", "TEN_H", "ELEVEN"]

# ---- minute buckets (identical to index.html's floor((m+2.5)/5)*5) ----------
def bucket(m):
    # may return 60, which wraps to the next hour exactly like index.html
    return int((m + 2.5) // 5) * 5


# ---- Facer expressions ------------------------------------------------------
MIN = "#Dm#"
# The hour advances for minutes 33..57 (the "to" side) and for 58,59 (rounds
# up past the hour). Both are covered by m>=33, so the hour word is lit either
# for (m<=32 and hour==k) or for (m>=33 and hour==k-1).

def lit(test, off=13):
    """Opacity expression: full when the test holds, faint otherwise."""
    return "$ (%s) ? 100 : %d $" % (test, off)

def minute_word(name):
    steps = {
        "FIVE_M": [5, 25, 35, 55],
        "TEN_M": [10, 50],
        "QUARTER": [15, 45],
        "TWENTY_M": [20, 25, 35, 40],
        "HALF": [30],
        "OCLOCK": [0],
    }[name]
    tests = []
    for st in steps:
        lo = st - 2 if st >= 3 else 58
        hi = st + 2 if st <= 57 else 2
        if lo > hi:                     # wraps over the hour: 58,59,0,1,2
            tests.append("(%s>=%d||%s<=%d)" % (MIN, lo, MIN, hi))
        else:
            tests.append("(%s>=%d&&%s<=%d)" % (MIN, lo, MIN, hi))
    return "||".join(tests)

def hour_test(idx):
    now = idx
    prev = (idx + 11) % 12
    return "(((%s<=32)&&((#Dh#%%12)==%d))||((%s>=33)&&((#Dh#%%12)==%d)))" % (
        MIN, now, MIN, prev)

def uid(k):
    rnd = random.Random("wordclock-" + k)
    return "".join(rnd.choice(string.ascii_lowercase + string.digits) for _ in range(10))


def build_layers():
    layers = []
    lid = 0

    # chrome: ensō, ticks, seal and 改善, one flat image
    layers.append({
        "uid": uid("chrome"), "id": lid, "type": "image", "hash": "chrome",
        "name": "chrome", "x": "160", "y": "160", "width": "320", "height": "320",
        "alignment": 1, "opacity": "100", "r": "0",
        "low_power": False, "state_active_1": True, "state_active_2": True,
    })
    lid += 1

    for row_i, line in enumerate(LINES):
        cy = ROWS_TOP + (row_i + 0.5) * ROW_H
        width = sum(len(TEXT[k]) * CHAR_W for k in line) + GAP * (len(line) - 1)
        x = 160.0 - width / 2.0
        for key in line:
            w = len(TEXT[key]) * CHAR_W
            cx = x + w / 2.0
            x += w + GAP

            if key in ("IT", "IS"):
                op = "100"
            elif key == "PAST":
                op = lit("%s>=3&&%s<=32" % (MIN, MIN))
            elif key == "TO":
                op = lit("%s>=33&&%s<=57" % (MIN, MIN))
            elif key in HOURS:
                op = lit(hour_test(HOURS.index(key)))
            else:
                op = lit(minute_word(key))

            layers.append({
                "uid": uid(key), "id": lid, "type": "text",
                "x": "%.2f" % cx, "y": "%.2f" % (cy + FONT / 2.0), "r": "0",
                "opacity": op, "low_power": False,
                "name": TEXT[key], "type_opt": "custom",
                "text": TEXT[key], "size": "14", "alignment": 1,
                "color": -1, "low_power_color": "-1",
                "text_effect": 0, "glow_color": "-16777216", "glow_size": "0",
                "stroke_color": "-16777216", "stroke_size": "0",
                "state_active_1": True, "state_active_2": True,
                "new_font_name": "Lato-Regular.ttf",
            })
            lid += 1
    return layers


def self_check(layers):
    """Evaluate the generated expressions for all 1440 minutes against the
    logic in index.html. Returns a list of mismatches."""
    layers = [l for l in layers if l["type"] == "text"]

    def on(layer, h24, m):
        e = layer["opacity"]
        if e == "100":
            return True
        cond = e.strip("$ ").split(" ? ")[0]      # "$ (cond) ? 100 : 13 $"
        dh = h24 % 12 or 12                        # #Dh# is 12-hour, 12 not 0
        py = (cond.replace("#Dh#", str(dh)).replace("#Dm#", str(m))
                  .replace("&&", " and ").replace("||", " or "))
        return bool(eval(py))

    bad = []
    for h24 in range(24):
        for m in range(60):
            want = set(["IT", "IS"])
            step = bucket(m)
            h = h24 % 12
            if step == 60:
                step = 0
                h = (h + 1) % 12
            past = True
            if step == 5: want.add("FIVE")
            elif step == 10: want.add("TEN")
            elif step == 15: want.add("QUARTER")
            elif step == 20: want.add("TWENTY")
            elif step == 25: want.update(["TWENTY", "FIVE"])
            elif step == 30: want.add("HALF")
            elif step == 35: want.update(["TWENTY", "FIVE"]); past = False
            elif step == 40: want.add("TWENTY"); past = False
            elif step == 45: want.add("QUARTER"); past = False
            elif step == 50: want.add("TEN"); past = False
            elif step == 55: want.add("FIVE"); past = False
            if step != 0: want.add("PAST" if past else "TO")
            want.add(TEXT[HOURS[h if past else (h + 1) % 12]])
            if step == 0: want.add("OCLOCK")

            # compare by displayed text: FIVE/TEN appear as both minute and
            # hour words, and the screen cannot tell them apart either.
            got = set()
            for layer in layers:
                if on(layer, h24, m):
                    got.add(layer["text"])
            if got != want:
                bad.append((h24, m, sorted(want ^ got)))
    return bad


def main():
    if not os.path.exists(CHROME):
        sys.exit("missing %s" % CHROME)
    layers = build_layers()
    print("layers:", len(layers))

    bad = self_check(layers)
    if bad:
        print("SELF-CHECK FAILED, %d minutes mismatch, first: %s" % (len(bad), bad[0]))
        sys.exit(1)
    print("self-check: all 1440 minutes match index.html")

    desc = {
        "is_protected": False, "protection_version": 0,
        "title": "Kaizen Word Clock", "watch_type": 0,
        "format_version": "2.0",
        "description": "Japanese-minimalist word clock",
        "is_optimized": True,
        "optimization_spec": {"size": "400", "mode": ["active", "dim"],
                              "shape": ["circular", "square"]},
    }

    with zipfile.ZipFile(FACE, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("watchface.json", base64.b64encode(
            json.dumps(layers, separators=(",", ":")).encode()).decode())
        z.writestr("description.json", json.dumps(desc))
        for name in ("settings.json", "complications.json"):
            src = os.path.join(STARTER, name)
            if os.path.exists(src):
                z.write(src, name)
            else:
                z.writestr(name, "[]" if name.startswith("compl") else "{}")
        z.write(CHROME, "images/chrome")
        if os.path.exists(FONT_SRC):
            z.write(FONT_SRC, "fonts/Lato-Regular.ttf")
        prev = os.path.join(STARTER, "preview.png")
        if os.path.exists(prev):
            z.write(prev, "preview.png")

    print("wrote", FACE, os.path.getsize(FACE), "bytes")


if __name__ == "__main__":
    main()
