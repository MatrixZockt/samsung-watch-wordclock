# Word clock face for the Gear S3 (SM-R800) — runbook

A Japanese-minimalist word clock grafted into the stock Samsung watch-face
engine: `改善` stacked on the left, `IT IS` with a hairline under it, the hour,
and the exact minute as words (`ONE FIFTY ONE`).

It installs as a **normal, switchable watch face** — it appears in
Settings → Watch faces with our dial as its thumbnail, and every stock face
stays selectable next to it. Nothing is written to the root filesystem: the
graft is a handful of `mount --bind`s plus a copy of one XML file, so a reboot
returns the watch to stock, and re-running the script brings the face back.

Every "Traps" item below failed **silently** (black screen, no error). That is
why this document exists.

---

## 1. TL;DR

**On Tizen 5.5 (current firmware) use section 8.** Everything below it — the
root access, Smack transitions, bind mounts and `vconftool` writes — describes
the 4.0 engineering image and is refused by retail 5.5.

```sh
tools/face-install-5.5.sh        # 5.5: stage art + XML into the u6 slot
tools/face-install-5.5.sh --check # 5.5: verify only
tools/face-preview.py --bezel    # what the panel shows: round, true 360 px
```

```sh
tools/watch-restore.sh        # 4.0 only: after every watch reboot (finds the watch, relays sdb, re-applies)
tools/watch-apply.sh          # 4.0 only: when sdb is already connected
```

There is no boot hook: `/` is read-only and `mount -o remount,rw /` fails with
*is write-protected*, `/etc` included. The apply is the boot hook.

It prints `art_bind=1 xml_ok=2 icon=<bytes>` and the selected face. If `sdb`
dropped during boot, run it again.

---

## 2. Which slot the face lives in

Samsung's engine only renders **signed** face packages, so a new face cannot be
registered from scratch. Instead the word clock takes over an existing slot:

| | |
|---|---|
| our slot | `com.samsung.watchface-galileo-u6` (stock name "Large") |
| its art dir | `/usr/apps/com.samsung.watchface/res/theme/U06` |
| its face XML | `/opt/usr/apps/com.samsung.watchface/shared/data/watchlist/com.samsung.watchface-galileo-u6/watchface.xml` |
| its thumbnail | two copies: the ROM `.../shared/res/watchlist/.../*.png` (bound) and the data copy |
| its preview | `<pkg>_result.xml` in the same data dir — ours says `DisplayName: Word Clock` |
| `galileo-r1` | left **stock** ("Tomcat"), so switching back is just picking it |

The face list itself is ROM data — `/usr/apps/com.samsung.watchface/shared/res/watchlist.json`
lists all 12 faces (`pkgid`, `watchname`, `iconpath`, `watchviewtype`) — and
`galileo-u6` is already in it, so no list editing is needed. Only the art, the
XML and the thumbnail are replaced.

### What the engine reads, and from where

| what | path |
|---|---|
| selected face | vconf `file/private/com.samsung.watchface/watchface_name` |
| face XML **(the one used)** | `shared/data/watchlist/<pkg>/watchface.xml` — the *writable* copy |
| face XML **(decoy)** | `shared/res/watchlist/<pkg>/watchface.xml` — the loader never reads this |
| images | `res/theme/` + `<image filepath="R01/bg.png">` etc. |
| loader | `com.samsung.watchface` (`bin/watchface-loader`), launched by `w-home` |
| surface | `WATCH_WINDOW`, a child window of `W-Home` |

So installing the face is exactly three things:

1. `mount --bind <our art dir> /usr/apps/com.samsung.watchface/res/theme/U06`
2. copy `watchface.xml` (clock-type rewritten to the slot) over the **data** copy
3. bind our dial over the slot's thumbnail, then select the slot in vconf

---

## 3. Traps (all silent → black screen)

### 3.1 Grayscale PNGs are rejected
The decoder handles RGB (PNG colour type 2) and RGBA (6) only. ImageMagick
writes *grayscale* PNGs for black-and-white art by default, and the loader then
draws nothing and logs nothing.

`wordclock/theme/gen.py` forces the colour type:

```python
ctype = "2" if background else "6"
magick ... -define png:color-type=$ctype out.png
```

Check any asset: `python3 -c "print(open('bg.png','rb').read(26)[25])"` → 2 or 6.

### 3.1b The image prefix must match the slot
`gen.py` emits every image as `R01/…` because R01 was the original graft. If
the face is installed into another slot (`U06`) and the XML still says `R01/`,
every image 404s: the loader logs an `OnAppTimeTick` error every second, falls
back to the static preview, and the dial stays black while every file looks
correctly installed. The installer rewrites the prefix with
`s|R01/|U06/|g` and reports `stale_prefix=`, which must be 0.

### 3.2 The XML path is the writable copy
Editing or binding `shared/res/watchlist/...` does nothing. The engine also
rewrites the data copy from ROM at boot, so re-copy after a reboot.

### 3.3 Smack labels (no label = unreadable = black)
Art files need `User::Pkg::com.samsung.watchface::RO`; the directory needs
`transmute="TRUE"` so new files inherit it. The XML and thumbnail need
`User::Pkg::com.samsung.watchface::SharedRO`. `sdb push` creates unlabelled
files, so **label after every push**:

```sh
L="User::Pkg::com.samsung.watchface::RO"
for f in $W/*.png; do chsmack -a "$L" "$f"; done
chsmack -a "$L" "$W"
```

`chsmack <file>` reads the label; `chsmack -a <label> <file>` sets it. Forget
the label and you get `invalid Smack label`.

### 3.4 A stale database journal kills the watchface service
`/opt/dbspace/.clock_list_order.db-journal` left by a hard kill makes
`watchface-service` fail every 10 s (`g_error_free: assertion 'error != NULL'`),
so it never hands the loader a face: loader alive, window black, no theme file
opened.

```sh
rm -f /opt/dbspace/.clock_list_order.db-journal
kill -KILL $(pidof watchface-service)
```

### 3.5 `sdb shell` has a length limit
A multi-step inline script dies with `error: service name too long` and nothing
runs. That is why the work is split: `tools/watch-apply.sh` pushes
`tools/face-install.device.sh` and runs it on the device. Do the same for
anything longer than a couple of commands.

### 3.6 The eng idle clock covers everything
`org.tizen.idle-clock-digital` is what `w-home` runs as its idle/AOD clock, and
it paints a debug page (AIRCOMMAND / PDA / BATT_LEVEL) over everything. Both
halves below are needed:

```sh
vconftool set -f -t string db/wms/clocks_set_idle com.samsung.watchface
mount --bind /bin/true /usr/apps/org.tizen.idle-clock-digital/bin/idle-clock-digital
kill -KILL $(pidof idle-clock-digital)   # by PID; pidof on the name returns nothing
```

Killing it without moving the provider is what produces the black, unwakeable
screen: `w-home` asks for the (neutered) engineering clock on screen-off and
nothing draws. The page is also a stale panel layer that outlives the process, so
the installer always restarts `w-home` once to clear it — brightness, `fb0`
blank and a `display-manager` restart all leave it in place.

`db/wms/clocks_set_idle` is reset by the firmware on every boot; re-running the
install (or the repair timer) puts it back.

### 3.7 The face only redraws when home restarts
`kill -KILL $(pidof w-home)` is the reload button: it respawns and re-creates
the loader. Do this after every art or XML change.

### 3.8 Killing home leaves the display dark
Nothing you can send over `sdb` reliably wakes the screen: `app_launcher` lights
it for a moment, but once `w-home` is killed the panel goes dark and stays dark,
so a phone photo taken after a reload can come out entirely black. That is the
screen being asleep, not a broken face — **wake the watch by hand** (the power
key, or turning the bezel; the wrist-raise gesture also works) before
photographing. Tapping the screen does *not* wake it: see "Wake sources" in
`docs/AGENT-PLAYBOOK.md` for the measurement. Verify the art by md5 instead:

```sh
sdb shell 'md5sum /opt/usr/apps/com.samsung.watchface/shared/res/theme/WC/bg.png'
md5sum wordclock/theme/out/com.matrixzockt.wordclock/bg.png     # must match
```

A matching md5 plus a `watchface-loader` started *after* the push is proof the
face is installed, even with no photo.

---

## 4. The fast iteration loop

Change one asset, ~10 seconds:

```sh
cd wordclock/theme && python3 gen.py          # rebuild

W=/opt/usr/apps/com.samsung.watchface/shared/res/theme/WC
sdb shell "echo -n 'System::Privileged' > /proc/self/attr/current; chsmack -a 'User::Shell' $W/bg.png"
sdb push wordclock/theme/out/com.matrixzockt.wordclock/bg.png $W/bg.png

sdb shell "echo -n 'System::Privileged' > /proc/self/attr/current; \
  chsmack -a 'User::Pkg::com.samsung.watchface::RO' $W/bg.png; \
  kill -KILL \$(pidof w-home)"
```

Swap the whole set (77 images, avoids 77 round trips):

```sh
tar -czf /tmp/wc.tgz -C wordclock/theme/out/com.matrixzockt.wordclock .
sdb push /tmp/wc.tgz /opt/usr/media/wc.tgz
sdb shell "cd $W && tar -xzf /opt/usr/media/wc.tgz"
# relabel as in 3.3, then kill w-home
```

---

## 5. Verifying on the device

```sh
sdb shell 'md5sum $W/bg.png'                       # must equal the local md5
sdb shell 'mount | grep -c res/theme/U06'          # 1 = art grafted
sdb shell 'pidof watchface-loader'                 # non-empty
sdb shell 'vconftool get -f -t string file/private/com.samsung.watchface/watchface_name'
sdb shell 'enlightenment_info -topwins'            # WATCH_WINDOW mapped + visible
```

Physical proof is a phone photo (the camera dies whenever `sdb` runs, so take
the shot in its own command):

```sh
ADB=$(command -v adb || echo ~/Android/Sdk/platform-tools/adb)
PHONE=$($ADB devices | awk 'NR>1 && $2=="device" {print $1; exit}')
$ADB -s "$PHONE" shell 'am force-stop com.sec.android.app.camera'
$ADB -s "$PHONE" shell 'am start -a android.media.action.STILL_IMAGE_CAMERA -n com.sec.android.app.camera/.Camera'
sleep 4
$ADB -s "$PHONE" exec-out screencap -p > tmp/cam.png
magick tmp/cam.png -crop 660x660+930+230 +repage -resize 500x /tmp/w.png
```

Read the crop numbers off your own setup once: they depend on where the phone
sits. `magick identify` the raw screenshot and centre the watch by eye.

**Before believing a dark photo**, read the panel state — the screen may simply
be off:

```sh
sdb shell 'cat /sys/class/backlight/*/brightness'   # 0 = off, >0 = lit
```

Switching faces from a shell (the picker writes the same value):

```sh
sdb shell 'echo -n "System::Privileged" > /proc/self/attr/current
  vconftool set -f -t string file/private/com.samsung.watchface/watchface_name com.samsung.watchface-galileo-u6
  kill -KILL $(pidof watchface-loader); kill -KILL $(pidof w-home)'
```

`design/face-switch-test.png` is the recorded proof: stock "Tomcat" (`r1`) next
to the word clock (`u6`), both rendering from their own slots.

---

## 6. Reboot recovery

Volatile: every bind, the vconf face selection, the data-path XML (rewritten
from ROM at boot), and the thumbnail bind. Persistent: everything under `/opt`.

```sh
tools/watch-apply.sh
```

If `art_bind=0`, the connection died mid-run — run it again.

---

## 7. Layout of the face

`wordclock/theme/gen.py` is the single source. Three 360×360 layers, composited
by the engine:

* `bg.png` — black, the kanji column, `IT IS`, and a 1 px hairline placed from
  the **measured** ink box of `IT IS` (`ink_box()`), so the rule stays tight if
  the type changes.
* `hour_00..11.png` — the hour word, keyed on `hour0-11`.
* `mins_00..59.png` — the exact minute in words, keyed on `minute`.
  Minute 0 reads `O'CLOCK`, with the apostrophe.

| constant | meaning |
|---|---|
| `KANJI_X = 110` | centre of the `改善` column (tucked right; the hour word may pass slightly in front) |
| `KANJI_Y = (147, 316)` | baselines of `改` / `善` (column centred on the dial) |
| `KANJI_SIZE = 136` | largest column that fits the round dial |
| `RIGHT = 314` | right edge of the text block |
| `HOUR_STYLE` | 46 px, tracking 1, baseline 184 |
| `MIN_STYLE` | 18 px, tracking 2, baseline 220 |
| `IT_STYLE` | 14 px, tracking 7, word-spacing 9, baseline 116 |

Wording is numeric (`ELEVEN FIFTY THREE`), so the hour never shifts and there
is no "to the next hour" rollover case.

### Sizing the kanji

Do not guess the size. `python3 tools/fit-kanji.py` renders candidate
`(size, x)` pairs, rejects any whose ink leaves the dial's safe radius or runs
into the hour word, and prints the constants to paste here. It reports 138 at
x=100 as the limit; the face uses 136 at x=110, which deliberately trades a
little clearance to the hour word for a column that sits further right.
`design/kanji-sizes.png` is the 108 / 118 / 136 comparison at equal scale.

---

## 8. Tizen 5.5 (retail firmware) — what actually works

Verified on the device after flashing `R800XXU1GWE2`: **`Tizen5/Unified 5.5.0
(arm)`**, codename `Next`.

### 8.1 Every privilege the 4.0 graft used is refused

Measured on the watch, not assumed:

| what the 4.0 runbook did | result on 5.5 |
|---|---|
| `sdb root on` | `Permission denied` |
| `echo System::Privileged > /proc/self/attr/current` | `write error: Operation not permitted` |
| `chsmack -a <label> <file>` | needs `SMACK_MAC_ADMIN`, which we lack |
| `vconftool get/set …` | `/usr/bin/vconftool: Permission denied` |
| `mkdir /opt/usr/apps/…/shared/res/theme/WC` | `Permission denied` |
| `mount --bind` over the theme dir | unavailable without the above |

So no root, no Smack, no bind mounts, no face selection from the shell — and
with them, none of the 4.0 "Traps" about labels and mounts apply. What is left:

| what is allowed | evidence |
|---|---|
| write `/opt/usr/media` | `drwxrwsrwx`, 1.6 GB free, survives reboot |
| write `…/shared/data/watchlist` | writable; label `User::App::Shared transmute="TRUE"`, so pushed files inherit a label the engine reads |
| install packages | `pkgcmd -l` runs as owner |

### 8.2 The install is two writes

`tools/face-install-5.5.sh` does exactly this:

1. **art** → `/opt/usr/media/wc` (one tar; the count follows `gen.py`, ~218 files
   with the date strip, ~1.6 MB);
2. **face XML + icon + result** → `/opt/usr/apps/com.samsung.watchface/shared/data/watchlist/com.samsung.watchface-galileo-u6/`.

Three details, each of which fails silently when wrong:

* `clock-type` must be rewritten to the slot's pkgid (`…-galileo-u6`) or the engine ignores the file.
* every `R01/` image prefix becomes `../../../../../../opt/usr/media/wc/` — a **relative
  traversal** from `res/theme/U06`, because an absolute `/opt` path renders black.
* the root element needs 5.5's attributes:
  `<watchface schema_version="0.1" name="U6" width="360" height="360">`. Our
  4.0-era file had a bare `<watchface>`.
* the icon must be PNG colour type 2 or 6; the face's own preview is grayscale
  (type 0), which the decoder drops. The script converts it.

### 8.3 Selecting it is one tap, and there is no shortcut

`galileo-u6` is `WDS_CLOCK_MBODY_LARGE` — the picker calls it **Large**. Pick it
in **Settings → Watch faces**. Only that app can write
`file/private/com.samsung.watchface/watchface_name`, and switching to the face is
what makes the engine load the slot's XML. In testing the data-dir XML survived
being selected (md5 unchanged after), so the graft is not overwritten.

Because the slot is borrowed, the **thumbnail in the picker stays Samsung's stock
"Large" dial**: that PNG is on the read-only system partition. The dial itself is
ours; the preview tile cannot be, without root.

### 8.4 What 5.5 keeps and what it drops

* `com.samsung.watchface` is unchanged in shape: `res/theme/<CODE>`, the same
  `watchlist.json` (14 slots, `galileo-r1 … u6`), one directory per slot in
  `shared/res/watchlist/<pkg>/` and the writable copy in `shared/data/watchlist/`.
* `org.tizen.idle-clock-digital` — the engineering page (AIRCOMMAND / PDA /
  BATT_LEVEL) that 4.0 had to neuter for the idle clock — **is gone**. `w-home`
  uses `com.samsung.idle-service`. The 4.0 "idle clock" step has no 5.5
  equivalent to reproduce.
* A third-party face is still impossible: the face list is ROM data keyed by
  localisation strings, and nothing scans installed packages for faces, so a
  signed TPK we build can never appear in the picker.

### 8.5 Reboot behaviour

The XML and art live under `/opt`, which persists, and the face selection is a
normal vconf setting, so the face is expected to survive a reboot. That has **not**
been re-tested since the install; if the picker comes back on a stock face, reselect
Large, and if the dial is stock or black, re-run `tools/face-install-5.5.sh`
followed by `--check`.

### 8.6 The date strip, and what the engine actually keys on

The strip under the minute (`THU · NOV 26` in one ruled box) is three independent
images, because the engine keys **one image per clock value**. The valid source
names are written down nowhere we could read — the loader binary is unreadable at
uid 5001 and there is no schema on the device — but the slot's own ROM faces
answer it. `shared/res/watchlist/*/watchface.xml` is world-readable:

| source | range | evidence |
|---|---|---|
| `day` | 1..31 | `galileo-r1` rotates it 1..31 |
| `dayOfWeek` | 1=Sun … 7=Sat | `galileo-r1` compares `eq` 1..7, `day_sun.png` first |
| `month` | 1..12 | **no stock face uses it**; ours relies on it and it renders |
| `date` | — | a *text* source, `<icu-skeleton source="date">EEE</icu-skeleton>` |
| `weather.currentTemperature`, `weather.state` | — | text only, see below |

Three traps, all measured:

* **Use `<compare eq="N">`, not `<range start_value end_value>`.** Our hour and
  minute layers use ranges and work, but the same shape on `dayOfWeek` rendered
  MON whatever the day was. Copying `galileo-r1`'s per-value compare form fixed it.
  The weekday table is 1-based with **sun first** (`wd_0.png` = SUN).
* **An image set that is off by one is silently plausible.** The first build keyed
  `day` N to `day_(N-1).png`, so the 26th rendered "25"; nothing errored, it just
  showed yesterday's date. `gen.py` now maps value N to `day_NN.png` with NN = N.
* **Artwork is re-read live; the XML is not.** Pushing new PNGs changes the dial
  immediately, but a changed `watchface.xml` does nothing until the face is
  re-picked (Settings → Watch faces → another face → back). This looked exactly
  like "the date groups were rejected" for two installs.

The date adds one image per weekday (7), month (12) and day (31) — static art,
swapped at midnight, so it costs no redraws. The petals are still the only layer
that redraws on a timer.

Weather is the exception to all of the above: every stock face renders
temperature as a **text** part — `<format source="weather.currentTemperature"/>`
inside a `counting-number` part with an icon — not as an image condition. Done
that way a temperature can never use the face's own typeface: it is engine-drawn
in a core font, which is why no stock face's reading matches its own numerals.
§8.8 is the way around it. `weather.state == 0` means "no info" (the phone's
weather app has not reported), and `>= 999` is the "check your phone" sentinel —
any weather element needs a `_[weather.state] == 0` guard so it can hide itself.

### 8.7 The petal strip

The blossoms are a `<image-set delay="100" repeat="true">` of 300 frames — the
engine has no animation of its own, so 10 fps means 300 decodes and composites of
a full 360×360 frame for one 30 s loop. That rate is a redraw budget, which is
why it is gated rather than throttled:

* the petals exist **only** in the normal groups — the `ambient-fullcolor` groups
  reference none of the 300 frames, so the always-on display draws nothing of
  them (`python3 - <<'…'` over `watchface.xml` prints `petal refs: 0` for ambient);
* with the panel dark the foreground app is suspended, and the image-set stops
  with it;
* while another face or app is on screen this slot is not composed at all.

What is **not** measured is the cost in mA: the 3 fps and 10 fps strips were never
compared with `tools/battery-report.sh`. The 3 fps figure quoted in an earlier
version of `gen.py` was a motion judgement (a 5.5–9.9 px step per frame reads as
stepping), not a battery measurement.

### 8.8 The temperature

Bottom-left, 30 px, `#8a8a8a`, one full-canvas frame per whole degree (−40…55,
96 of them), selected by `weather.currentTemperature`. The frames are static art:
a weather change repaints one of them, so they add nothing to the petal budget.

**Why frames and not engine text.** §8.6's text part is the standard route and it
costs the face its typeface — one system-font glyph beside letters this generator
drew. Baking the reading into art keeps it DejaVu at the same tracking, and the
degree is drawn rather than borrowed from an icon.

**It is a `source` part with one integer range per degree — and that is the
whole fix.** The first version selected the frames from `<exprs>` CDATA
conditions instead (`_[weather.state] != 0 && weather.currentTemperature >= …`,
the shape `galileo-f2` uses). On the watch that drew **0° for ever**, while the
Weather app and a stock face showed −4° at the same moment: the expression
context never received a weather record, so every bucket was compared against
zero. A probe part conditioned on `weather.type` did not change that. What works
is the path stock faces use for weather-driven art, and the one this face's
o'clock layer has always used:

```xml
<group name="temp" …>
  <part type="image" …>
    <image>
      <condition source="weather.currentTemperature">
        <range start_value="-80" end_value="-40">R01/temp_m40.png</range>
        <range start_value="-40" end_value="-39">R01/temp_m40.png</range>
        … one per degree …
        <range start_value="56"  end_value="95">R01/temp_p55.png</range>
      </condition>
    </image>
  </part>
</group>
```

Ranges are **half-open** — start inclusive, end exclusive — which is exactly how
the hour ranges are read (`0→1`, `1→2`, …), so −4 picks `[-4, -3)` and matches
the number the Weather app itself prints. The two open ranges at the ends keep a
silly value from blanking the corner. Measured after the swap: the reading came
up correct and then **moved on its own** (−4 → 1 without a reload), which is the
property the whole exercise was for.

Two consequences, both accepted deliberately:

* the reading is whole degrees; a half-degree is not expressible in this table,
  and nothing on the watch displays one;
* the old per-bucket `_[weather.state] != 0` guard is **gone** — a watch with no
  weather record at all reports temperature 0 and will print `0°`. Gating that
  again means a second part conditioned on `weather.state`, which the engine
  offers; it was not added because no reading at all is the rarer failure, and a
  silently empty corner hides a broken weather channel instead of showing it.

**Placement is measured, not eyeballed, and on the round mask.** 善's ink ends at
y 326 and its legs sit at x 70–78 / 141–149 (read off `bg.png` at a 3 % threshold
-- its ink is `#141414`, so a 12 % threshold reports an empty corner).

The reading is **centred at the top**: 30 px, `text-anchor="middle"` at x 180,
baseline 54. Its worst-case gap to the rim is **27.4 px** across all 96 frames —
the same clearance IT IS keeps on the right (26 px).

改 is what sets that baseline. Its upper diagonal climbs to y 60 at x 158–167, so
a centred reading (which spans about x 142..218 at its widest) has to end above
y 56 to keep air under it; at baseline 54 the stroke sits 6 px below the numerals
and 10 px clear of the widest one's left edge.

Two earlier placements were rejected on measurement:

* **x 126 / baseline 348 (bottom-left)** measured **5 px** to the bezel on the
  round mask while the right block keeps 24–40. The corner of the *square* is
  outside the panel -- at y 340 the disc only begins at x 82 -- and 善's leg
  occupies exactly the x that is left, so every tighter candidate put a digit on
  a stroke.
* **x 150 / baseline 342** cleared both (15.8 px, no collision) but read as
  bottom-centre rather than a corner, which is not what the dial wanted.

**Preview on the round mask.** `tools/face-preview.py` composites the face's own
art and clips it to r=180, at true 360 px (or `--scale 3`), optionally with the
rim drawn:

```
tools/face-preview.py --bezel                      # now, current reading
tools/face-preview.py --temp -12 --scale 2 --bezel # a given reading, zoomed
tools/face-preview.py --temp none                  # the hide case
```

Every earlier mock in this repo composited onto the full square, which is why a
5 px corner gap was invisible until it was on the watch. Use the tool for
anything that lives near the edge.

Verified on the device: 96 frames, 196 `temp_` references (98 ranges in each of
the normal and ambient groups, the two open ends included), 524 art files,
`temp_m01.png` / `temp_p55.png` md5 matching the build — and the reading
following a real temperature change without a reload.

#### Where the number comes from

The face measures nothing. The engine reads it from `com.samsung.weather`, via
the agent: `/usr/apps/com.samsung.watchface/bin/watchface` carries
`GET_CURRENT_WEATHER_INFO` / `GET_UPDATED_CURRENT_WEATHER_INFO`,
`RequestUpdateWeatherInfo`, `InitialWeatherInfoTimeTick` and the port name
`com.samsung.weather.message.port.local`. In the ROM, `com.samsung.weather`
holds `internet` and `location` privileges and its own `addCity` flow, and its
agent logs the failure cases by name (`There is no city.`, `Current cityptr is
null`, `Current location is not exist`) — those are real, but they were **not**
this bug: on the watch the Weather app showed −4° while the face showed 0°, so
the record existed and the face was not reading it.

That is worth keeping straight: the engine hands a `source` part the live
record, and hands a CDATA expression whatever its expression context was
initialised with. Same watch, same minute, two different numbers. When a
weather-driven layer reads 0°, the first thing to check is which of those two
mechanisms it uses.
