# Showcase media

Stills and short loops of every weather state of the word clock, cut for an X
(Twitter) post. Made with `tools/showcase-media.py` from the face's real art
(the same layer order the watch engine uses), on a 1080 × 1080 dark card.

The dial always shows the same sample reading: 10:10, Thursday 31 December.
Each state has its own accent colour and temperature, chosen to match the art.

| # | State | Accent | Temp | Loop |
|---|-------|--------|------|------|
| 1 | Spirit Blossom (blossom petals) | `#f3a9bf` | +21 °C | 60 s, 10 fps |
| 2 | Clouds | `#c8bedb` | +14 °C | 60 s, 10 fps |
| 3 | Rain on glass | `#8fc0e8` | +9 °C | 60 s, 10 fps |
| 4 | Snow | `#d9e8f4` | −3 °C | 60 s, 10 fps |
| 5 | Ice (frozen pane) | `#a8dff2` | −8 °C | 8 s, still frame |
| 6 | Fog | `#b9bec5` | +6 °C | 20 s, 15 fps |
| 7 | Windy (gusts across the dial) | `#cfe0d2` | +15 °C | 60 s, 10 fps |

The wind card shows the densest wind strip: short gust strokes (the original
looped shape) appear at random spots across the dial, several at the same time.
Each stroke is drawn in, slides right across the dial and is then removed by its
tail (never faded in place). The watch itself still picks one of three wind
bands by wind speed (7 / 10.8 / 17.2 m/s), with 14, 20 or 28 gusts per minute
loop; the card uses the strongest.

## Files

```
stills/<state>.png          1080 × 1080 PNG, one still per state
clips/<state>.mp4           1080 × 1080 H.264, one full loop (silent AAC)
all-weathers.mp4            14 s cut through all seven states (1.25× speed, 0.3 s fades)
contact-sheet.jpg           4 + 3 overview of all stills
```

Clips run at the watch's own frame rate (10 fps for the strips, 15 fps for fog)
so they match what the dial really does. Each clip loops cleanly.

## Post text (ready to use)

> My Gear S3 word clock now reads the sky. Seven weather animations: spirit
> blossom petals, pixel clouds, rain on the glass, snow, frost, fog, and wind
> lines that sweep across the dial. It updates by itself, no phone or PC needed.
> #TizenWatch #GearS3 #watchface

## Post ideas

One post, one clip, short text. Suggested captions:

1. **Spirit Blossom** — "Sunny? Petals fall across the dial for a full minute
   before they repeat. #TizenWatch #GearS3"
2. **Clouds** — "No sun today. Pixel clouds roll past the type. #watchface
   #GearS3"
3. **Rain** — "Rain on the glass, not in the air. Drops sit, then run."
4. **Snow** — "−3 °C and the flakes barely drift. Quiet on purpose."
5. **Ice** — "Freezing turns the whole pane to frost, then thaws when it warms."
6. **Fog** — "Fog banks slide under the words. No falling strip, only mist."
7. **Windy** — "Windy? Gust lines sweep across the whole dial, many at once."

Or a single post with `all-weathers.mp4`: "Seven skies on one watch face. The
weather picks the animation; the watch updates it by itself."

## Alt text for the stills

- clear: "Dark square card showing a round Gear S3 word-clock dial with pink
  petals drifting over the words TEN / TEN and the date THU · DEC 31. Kicker:
  01 / 07 · SPIRIT BLOSSOM · +21 °C. Title: BLOSSOM."
- clouds: same card, pixel clouds drifting across the dial, accent lilac, title
  CLOUDS.
- rain: raindrops on the dial glass with running trails, blue accent, title RAIN.
- snow: sparse small white flakes on the dial, pale blue accent, title SNOW.
- ice: the dial covered in a frozen pane of frost, cyan accent, title ICE.
- fog: soft grey mist banks under the dial text, grey accent, title FOG.
- windy: several short looped gust strokes scattered over the dial at once,
  green-grey accent, title WINDY.

## Regenerate

```
tools/showcase-media.py               # everything (~90 s)
tools/showcase-media.py --only clear  # one state
tools/showcase-media.py --stills      # stills + contact sheet only
```

Needs `ffmpeg`, ImageMagick 7 (`magick`), and the fonts Manrope, JetBrains Mono
and Noto Serif CJK JP. The face art must be built first
(`cd wordclock/theme && python3 gen.py`, or `python3 gen.py <out> wind` for just
the wind strips).
