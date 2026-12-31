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
| 7 | Wind (7+ m/s) | `#d7e5da` | +17 °C | 60 s, 10 fps |
| 8 | Wind strong (10.8+ m/s) | `#cfe0d2` | +15 °C | 60 s, 10 fps |
| 9 | Wind gale (17.2+ m/s) | `#c3d6cc` | +12 °C | 60 s, 10 fps |

## Files

```
stills/<state>.png          1080 × 1080 PNG, one still per state
clips/<state>.mp4           1080 × 1080 H.264, one full loop (silent AAC)
all-weathers.mp4            17 s cut through all nine states (1.25× speed, 0.3 s fades)
contact-sheet.jpg           3 × 3 overview of all stills
```

Clips run at the watch's own frame rate (10 fps for the strips, 15 fps for fog)
so they match what the dial really does. Each clip loops cleanly.

## Post text (ready to use)

> My Gear S3 word clock now reads the sky. Nine weather animations: petals on a
> clear day, pixel clouds, rain on the glass, snow, frost, fog, and three
> strengths of wind. It updates by itself, no phone or PC needed.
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
7. **Wind** — "Windy? Four thin gusts cross the dial."
8. **Wind strong** — "Stronger wind: six gusts, closer together."
9. **Wind gale** — "Gale: eight gusts, two on the dial at once."

Or a single post with `all-weathers.mp4`: "Nine skies on one watch face. The
weather picks the animation; the watch updates it by itself."

## Alt text for the stills

- clear: "Dark square card showing a round Gear S3 word-clock dial with pink
  petals drifting over the words TEN / TEN and the date THU · DEC 31. Kicker:
  01 / 09 · SPIRIT BLOSSOM · +21 °C. Title: BLOSSOM."
- clouds: same card, pixel clouds drifting across the dial, accent lilac, title
  CLOUDS.
- rain: raindrops on the dial glass with running trails, blue accent, title RAIN.
- snow: sparse small white flakes on the dial, pale blue accent, title SNOW.
- ice: the dial covered in a frozen pane of frost, cyan accent, title ICE.
- fog: soft grey mist banks under the dial text, grey accent, title FOG.
- wind / wind_strong / wind_gale: one thin curved gust line across the dial,
  green-grey accent, titles WIND I, WIND II, WIND III.

## Regenerate

```
tools/showcase-media.py               # everything (~2 min)
tools/showcase-media.py --only clear  # one state
tools/showcase-media.py --stills      # stills + contact sheet only
```

Needs `ffmpeg`, ImageMagick 7 (`magick`), and the fonts Manrope, JetBrains Mono
and Noto Serif CJK JP. The face art must be built first
(`cd wordclock/theme && python3 gen.py`).
