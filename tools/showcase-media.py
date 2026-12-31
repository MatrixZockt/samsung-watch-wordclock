#!/usr/bin/env python3
"""Render X-ready showcase media for the weather states of the word clock.

For every weather state this draws the real dial art (the same layer order the
face engine uses) onto a 1080x1080 dark card, then writes:

  media/showcase/stills/<state>.png    one 1080x1080 still
  media/showcase/clips/<state>.mp4     one full loop of the animation
  media/showcase/all-weathers.mp4      a short cut through all states
  media/showcase/contact-sheet.png     all nine stills in one 3x3 sheet

Usage:
  tools/showcase-media.py              # everything
  tools/showcase-media.py --only clear # just one state (still + clip)
  tools/showcase-media.py --stills     # only the stills + sheet

Requires: ffmpeg, ImageMagick 7 (magick) and the fonts named below.
"""
import argparse
import os
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FACE = os.path.join(ROOT, "wordclock", "theme", "out", "com.matrixzockt.wordclock")
OUT = os.path.join(ROOT, "media", "showcase")
TMP = os.path.join(ROOT, "tmp", "showcase-build")

SIZE = 1080
DIAL = 640                      # 360 px art scaled by 1.778
DIAL_X = (SIZE - DIAL) // 2
DIAL_Y = 92
BG = "#0a0b0d"
INK = "#f3f4f6"
MUTED = "#b7bbc3"
DIM = "#70757e"
FRAME = "#ffffff1a"

# The dial content every card shows: 10:10, Thursday 31 December.
HOUR, MINS, WD, MON, DAY = 10, 10, 4, 12, 31

# name, kicker, title, caption (two lines), accent, temperature, strip, fps,
# frames (loop length), still frame, sheet label
STATES = [
    dict(key="clear", kicker="01 / 07 · SPIRIT BLOSSOM · +21 °C", title="BLOSSOM",
         cap="Petals drift\nin the sun.", accent="#f3a9bf", temp=21,
         strip="blossom", fps=10, frames=600, still=120, short="SPIRIT BLOSSOM"),
    dict(key="clouds", kicker="02 / 07 · CLOUDY · +14 °C", title="CLOUDS",
         cap="Pixel clouds\nroll past.", accent="#c8bedb", temp=14,
         strip="clouds", fps=10, frames=600, still=150, short="CLOUDS"),
    dict(key="rain", kicker="03 / 07 · RAIN · +9 °C", title="RAIN",
         cap="Drops on glass,\nrunners in bursts.", accent="#8fc0e8", temp=9,
         strip="rain", fps=10, frames=600, still=120, short="RAIN"),
    dict(key="snow", kicker="04 / 07 · SNOW · −3 °C", title="SNOW",
         cap="Quiet flakes,\nbarely drifting.", accent="#d9e8f4", temp=-3,
         strip="snow", fps=10, frames=600, still=120, short="SNOW"),
    dict(key="ice", kicker="05 / 07 · FREEZING · −8 °C", title="ICE",
         cap="The whole pane\nfreezes over.", accent="#a8dff2", temp=-8,
         strip="ice", fps=10, frames=80, still=None, short="ICE"),
    dict(key="fog", kicker="06 / 07 · FOG · +6 °C", title="FOG",
         cap="Mist banks move\nunder the type.", accent="#b9bec5", temp=6,
         strip="fog_banks", fps=15, frames=300, still=120, short="FOG"),
    dict(key="windy", kicker="07 / 07 · WINDY · +15 °C", title="WINDY",
         cap="Gusts sweep across\nthe whole dial.", accent="#cfe0d2", temp=15,
         strip="wind_gale", fps=10, frames=600, still=562, short="WINDY"),
]

# How long each state stays on screen in all-weathers.mp4 (before the speed
# factor below) and how much the whole cut is sped up.
CUT = dict(clear=3.75, clouds=2.75, rain=3.0, snow=2.75, ice=1.75, fog=2.75,
           windy=3.5)
SPEED = 1.25
FADE = 0.3

MONO = "JetBrainsMono-NF-Regular"
MONO_MED = "JetBrainsMono-NF-Medium"
SANS = "Manrope-Medium"
SANS_BOLD = "Manrope-ExtraBold"
CJK = "Noto-Serif-CJK-JP"


def run(cmd, **kw):
    r = subprocess.run(cmd, capture_output=True, text=True, **kw)
    if r.returncode != 0:
        sys.stderr.write("failed: %s\n%s\n%s\n" % (" ".join(map(str, cmd)),
                                                    r.stdout[-2000:], r.stderr[-4000:]))
        sys.exit(1)
    return r.stdout.strip()


def face(name):
    p = os.path.join(FACE, name)
    if not os.path.exists(p):
        sys.exit("missing face art: %s" % p)
    return p


def temp_name(t):
    return "temp_m%02d.png" % -t if t < 0 else "temp_p%02d.png" % t


def strip_frame(st, idx):
    if st["strip"] == "ice":
        return face("ice.png")
    return face("%s_%03d.png" % (st["strip"], idx))


def make_card(st):
    """1080x1080 card: background, glow, frame, labels. No dial yet."""
    out = os.path.join(TMP, "card_%s.png" % st["key"])
    if os.path.exists(out):
        return out
    glow = os.path.join(TMP, "glow.png")
    run(["magick", "-size", "%dx%d" % (SIZE, SIZE), "xc:none",
         "-fill", st["accent"], "-draw", "circle 540,430 540,760",
         "-channel", "A", "-evaluate", "multiply", "0.20", "+channel",
         "-blur", "0x130", glow])
    args = ["magick", "-size", "%dx%d" % (SIZE, SIZE), "xc:" + BG, glow,
            "-compose", "over", "-composite",
            "-stroke", FRAME, "-strokewidth", "1", "-fill", "none",
            "-draw", "rectangle 40,40 1040,1040",
            # header
            "-font", MONO_MED, "-pointsize", "20", "-kerning", "4",
            "-fill", "#b3b7bf", "-gravity", "NorthWest", "-annotate", "+80+58",
            "WORD CLOCK",
            "-font", MONO, "-pointsize", "20", "-kerning", "3",
            "-fill", DIM, "-gravity", "NorthEast", "-annotate", "+80+58",
            "GEAR S3 · TIZEN 5.5",
            # kicker
            "-font", MONO_MED, "-pointsize", "22", "-kerning", "3.5",
            "-fill", st["accent"], "-gravity", "NorthWest", "-annotate",
            "+80+778", st["kicker"],
            # title
            "-font", SANS_BOLD, "-pointsize", "108", "-kerning", "-1",
            "-fill", INK, "-gravity", "NorthWest", "-annotate", "+70+808",
            st["title"],
            # caption, right aligned
            "-font", SANS, "-pointsize", "29", "-kerning", "0",
            "-fill", MUTED, "-interline-spacing", "8", "-gravity",
            "NorthEast", "-annotate", "+80+818", st["cap"],
            # divider + footer
            "-stroke", "#ffffff1f", "-strokewidth", "1", "-fill", "none",
            "-gravity", "NorthWest", "-draw", "line 80,968 1000,968",
            "-font", MONO, "-pointsize", "18", "-kerning", "1.5",
            "-fill", DIM, "-gravity", "NorthWest", "-annotate", "+80+990",
            "github.com/MatrixZockt/samsung-watch-wordclock",
            "-font", CJK, "-pointsize", "30", "-kerning", "0",
            "-fill", "#9a9fa8", "-gravity", "NorthEast", "-annotate",
            "+80+982", "改善",
            "-seed", "7", "-attenuate", "0.03", "+noise", "Gaussian",
            "-colorspace", "sRGB", out]
    run(args)
    return out


def make_mask():
    out = os.path.join(TMP, "mask.png")
    if not os.path.exists(out):
        run(["magick", "-size", "%dx%d" % (DIAL, DIAL), "xc:none", "-fill",
             "white", "-draw", "circle %d,%d %d,1" % (DIAL // 2, DIAL // 2,
                                                       DIAL // 2), out])
    return out


def dial_filter(st, temp, n_type):
    """Filter graph: composite 360 art, scale, round, put on card."""
    layers = [temp_name(temp)] if temp is not None else []
    chain = ["[0:v]format=rgba[b]", "[1:v]format=rgba[s]",
             "[b][s]overlay=format=auto:shortest=1[a0]"]
    for i in range(n_type + len(layers)):
        src = i + 2
        chain.append("[a%d][%d:v]overlay=format=auto:shortest=1[a%d]"
                     % (i, src, i + 1))
    last = n_type + len(layers)
    mask_in = 2 + n_type + len(layers)
    card_in = mask_in + 1
    chain.append("[a%d]scale=%d:%d:flags=lanczos,format=rgba[d0]" % (last, DIAL, DIAL))
    chain.append("[d0][%d:v]alphamerge[dial]" % mask_in)
    chain.append("[%d:v][dial]overlay=%d:%d:format=auto[out]" % (card_in, DIAL_X, DIAL_Y))
    return ";".join(chain), card_in


def common_type_inputs(st, fps):
    """Type layer PNGs, looped, in engine order (after strip)."""
    inputs = []
    for n in ("hour_%02d.png" % HOUR, "mins_%02d.png" % MINS,
              "wd_%d.png" % WD, "mon_%02d.png" % MON, "day_%02d.png" % DAY):
        inputs += ["-loop", "1", "-framerate", str(fps), "-i", face(n)]
    return inputs


def render_still(st):
    os.makedirs(os.path.join(OUT, "stills"), exist_ok=True)
    dst = os.path.join(OUT, "stills", st["key"] + ".png")
    card = make_card(st)
    mask = make_mask()
    fps = st["fps"]
    strip = face("ice.png") if st["strip"] == "ice" else strip_frame(st, st["still"])
    temp = st["temp"]
    inputs = ["-loop", "1", "-framerate", str(fps), "-i", face("bg.png"),
              "-loop", "1", "-framerate", str(fps), "-i", strip]
    inputs += common_type_inputs(st, fps)
    if temp is not None:
        inputs += ["-loop", "1", "-framerate", str(fps), "-i", face(temp_name(temp))]
    n_type = 5
    inputs += ["-loop", "1", "-framerate", str(fps), "-i", mask,
               "-loop", "1", "-framerate", str(fps), "-i", card]
    fc, _ = dial_filter(st, temp, n_type)
    run(["ffmpeg", "-y", "-hide_banner", "-loglevel", "error", *inputs,
         "-filter_complex", fc, "-map", "[out]", "-frames:v", "1",
         "-update", "1", "-pix_fmt", "rgb24", dst])
    return dst


def render_clip(st, dst, seconds=None, crf="16"):
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    card = make_card(st)
    mask = make_mask()
    fps = st["fps"]
    if st["strip"] == "ice":
        strip_in = ["-loop", "1", "-framerate", str(fps), "-i", face("ice.png")]
    else:
        strip_in = ["-framerate", str(fps), "-start_number", "0", "-i",
                    os.path.join(FACE, st["strip"] + "_%03d.png")]
    temp = st["temp"]
    inputs = ["-loop", "1", "-framerate", str(fps), "-i", face("bg.png")] + strip_in
    inputs += common_type_inputs(st, fps)
    if temp is not None:
        inputs += ["-loop", "1", "-framerate", str(fps), "-i", face(temp_name(temp))]
    n_type = 5
    inputs += ["-loop", "1", "-framerate", str(fps), "-i", mask,
               "-loop", "1", "-framerate", str(fps), "-i", card]
    fc, _ = dial_filter(st, temp, n_type)
    dur = seconds if seconds is not None else st["frames"] / float(fps)
    run(["ffmpeg", "-y", "-hide_banner", "-loglevel", "error", *inputs,
         "-f", "lavfi", "-i", "anullsrc=channel_layout=stereo:sample_rate=48000",
         "-filter_complex", fc, "-map", "[out]", "-map", "%d:a" % (2 + n_type + (1 if temp is not None else 0) + 2),
         "-t", "%.3f" % dur, "-r", str(fps),
         "-c:v", "libx264", "-preset", "slow", "-crf", crf,
         "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "96k",
         "-movflags", "+faststart", dst])
    return dst


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", default=None, help="one state key")
    ap.add_argument("--stills", action="store_true", help="stills and sheet only")
    ap.add_argument("--no-combined", action="store_true")
    a = ap.parse_args()

    states = [s for s in STATES if a.only in (None, s["key"])]
    if not states:
        sys.exit("unknown state: %s (one of %s)" % (a.only,
                                                    ", ".join(s["key"] for s in STATES)))
    os.makedirs(TMP, exist_ok=True)
    os.makedirs(OUT, exist_ok=True)

    stills = []
    for st in states:
        p = render_still(st)
        stills.append(p)
        print("still", os.path.relpath(p, ROOT))

    if not a.stills:
        for st in states:
            p = os.path.join(OUT, "clips", st["key"] + ".mp4")
            render_clip(st, p)
            print("clip ", os.path.relpath(p, ROOT))

    if a.only is None:
        sheet = os.path.join(OUT, "contact-sheet.jpg")
        card_w, gap, cols, rows = 540, 8, 4, 2
        w = cols * card_w + (cols + 1) * gap
        h = rows * card_w + (rows + 1) * gap
        args = ["magick", "-size", "%dx%d" % (w, h), "xc:#000000"]
        for idx, p in enumerate(stills):
            row, col = divmod(idx, cols)
            if row == 1:
                n = len(stills) - cols
                row_w = n * card_w + (n - 1) * gap
                x = (w - row_w) // 2 + col * (card_w + gap)
            else:
                x = gap + col * (card_w + gap)
            y = gap + row * (card_w + gap)
            args += ["(", p, "-resize", "%dx%d!" % (card_w, card_w), ")",
                     "-geometry", "+%d+%d" % (x, y), "-composite"]
        args += ["-quality", "90", sheet]
        run(args)
        print("sheet", os.path.relpath(sheet, ROOT))

    if not a.stills and not a.no_combined and a.only is None:
        seg_dir = os.path.join(TMP, "seg")
        shutil.rmtree(seg_dir, ignore_errors=True)
        os.makedirs(seg_dir, exist_ok=True)
        segs = []
        for st in STATES:
            seg = os.path.join(seg_dir, st["key"] + ".mp4")
            render_clip(st, seg, seconds=CUT[st["key"]], crf="14")
            segs.append(seg)
        cmd = ["ffmpeg", "-y", "-hide_banner", "-loglevel", "error"]
        for s in segs:
            cmd += ["-i", s]
        fc = []
        lengths = []
        for i, st in enumerate(STATES):
            ln = CUT[st["key"]] / SPEED
            lengths.append(ln)
            fc.append("[%d:v]setpts=PTS/%.4f,fps=30,settb=1/30,"
                      "setpts=PTS-STARTPTS[v%d]" % (i, SPEED, i))
        prev = "[v0]"
        offset = lengths[0] - FADE
        for i in range(1, len(segs)):
            out = "[x%d]" % i
            fc.append("%s[v%d]xfade=transition=fade:duration=%.2f:offset=%.2f%s"
                      % (prev, i, FADE, offset, out))
            prev = out
            if i < len(segs) - 1:
                offset += lengths[i] - FADE
        # audio: concat of the silent tracks, cut to the joined video length
        acmd = "".join("[%d:a]" % i for i in range(len(segs))) + \
            "concat=n=%d:v=0:a=1[aout]" % len(segs)
        fc.append(acmd)
        total = float(offset + lengths[-1])
        cmd += ["-filter_complex", ";".join(fc), "-map", prev, "-map", "[aout]",
                "-t", "%.3f" % total,
                "-c:v", "libx264", "-preset", "slow", "-crf", "17",
                "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "96k",
                "-movflags", "+faststart", os.path.join(OUT, "all-weathers.mp4")]
        run(cmd)
        print("all  ", os.path.relpath(os.path.join(OUT, "all-weathers.mp4"), ROOT))


if __name__ == "__main__":
    main()
