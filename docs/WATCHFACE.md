# Word clock face for the Gear S3 (SM-R800) — runbook

A Japanese-minimalist word clock grafted into the stock Samsung watch-face
engine: `改善` stacked on the left, `IT IS` with a hairline under it, the hour,
and the exact minute as words (`ONE FIFTY ONE`).

It installs as a **normal, switchable watch face** — it appears in Settings →
Watch faces under the stock "Large" slot, and every stock face stays selectable
next to it. On retail Tizen 5.5 the installer (`tools/face-install-5.5.sh`)
needs no root: it writes the art under `/opt/usr/media/wc` and the slot's XML,
result XML and icon into the writable watch-face data folder. Those writes
survive a reboot, and the face needs no PC after install. The earlier 4.0
engineering-image method (bind mounts, no persistence) is kept below only as
history.

Every "Traps" item below failed **silently** (black screen, no error). That is
why this document exists.

---

## 1. TL;DR

**On Tizen 5.5 (current firmware) use section 8.** Everything below it — the
root access, Smack transitions, bind mounts and `vconftool` writes — describes
the 4.0 engineering image and is refused by retail 5.5. A simple install guide
is in [README.md](../README.md).

```sh
tools/face-install-5.5.sh         # 5.5: stage art + XML into the u6 slot + weather auto-start
tools/face-install-5.5.sh --check # 5.5: verify only
tools/face-preview.py --bezel    # what the panel shows: round, true 360 px
tools/season.sh                  # blossom / snow / rain / wind / frost / fog, from the weather
tools/season.sh frost            # preview that state now (the next tick reverts it)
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

1. **art** → `/opt/usr/media/wc` (one tar; the count follows `gen.py` — 2 629 files
   with four 600-frame strips, the date strip, frost and fog);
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

### 8.3b The colour customizer belongs to the stock face

Settings → Watch faces → Large → colour (and the complication pickers) are the
stock "Large" face's options, not ours. Choosing a colour makes
`com.samsung.watchface` rebuild the slot from the ROM: it wrote its own
`watchface.xml`, `<pkg>_result.xml` and icon over ours, and put the chosen colour
in `/opt/usr/apps/.shared/com.samsung.watchface/data/result.xml`. On 16 Dec that
reset the dial to the stock face and the word clock XML was gone from the watch.

Two things keep that from being irreversible:

* the slot's three files are left read-only (`chmod 555` dir, `444` files) after
  every install, so a customizer run as `owner` cannot replace them;
* `tools/face-guard-5.5.sh` compares the slot with the reference copies in
  `/opt/usr/media/wc/.face` and copies them back if anything did overwrite them.
  `tools/wxswap-keepalive.sh` runs it on every 20 s tick. The engine reloads a
  slot's XML only when the face is re-picked, so after a restore pick Large once
  in Settings → Watch faces.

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

### 8.7 The drift strips (seasons)

The dial no longer always blossoms: it snows when it is snowing, rains when it
is raining, drifts clouds past under an overcast, mists over in fog, blows gusts
across when it is windy, and blossoms in the sun.
`<image-set delay="100" repeat="true">` film strips of 600 frames are built, and
exactly one of them is live (the autumn leaf strip was removed on request — two
confetti seasons was one too many). The strip is 60 s at 10 fps, doubled from 30 s when rain gained drifting
lanes: with six runners on different cycles and lanes that move, a minute of rain
no longer shows the seam.

| strip   | sprite                                          | files            |
| ------- | ----------------------------------------------- | ---------------- |
| blossom | the original 10×12 sakura petal, 6–13 px | `petals_000…599` |
| snow    | 26 flakes of 2–5 px, almost no drift | `snow_000…599` |
| rain    | water **on** the glass: 143 drops in four size bands, plus 6 teardrop runners that jet down in 2–3 bursts and leave a wet trail | `rain_000…599` |
| clouds  | 9 **pixel** clouds of 42–73 px in three lanes, 1 and 2 px/frame, unevenly spaced, drifting left to right behind the type, drawn in the petals' idiom | `clouds_000…599` |
| clear   | 600 identical **empty** frames — the base for fog and for freezing frost, nothing falls | `clear_000…599` |
| wind    | 4 thin gusts (4–5 px) crossing the dial, one at a time | `wind_000…599` |
| wind_strong | 6 gusts, same drawing, nearer each other        | `wind_strong_000…599` |
| wind_gale  | 8 gusts, faster glide, two on the dial at once  | `wind_gale_000…599` |
| ice     | the whole pane iced over — a strip of ONE picture, hardlinked over the 600 live names (an overlay is never re-read; see §8.7) | `ice.png` |
| fog     | overlay, not a strip: one of five mist designs (below) | `fog_on/off.png`  |

### The fog designs

Fog is the one layer whose **art** is a choice. The first version was a single
grey veil over the whole pane, and on the watch it read as a dimmed display:
even from edge to edge in every frame, with nothing to give it depth. Every
attempt to *draw* fog had the same class of failure — widely stroked circles
came out as concentric rings, wavy shelves as blinds, blurred strands as
scratches — because a shape has an edge by definition and fog has none.

So `tools/fog-art.py` computes a smooth **noise field** instead (octaves wider
than they are tall, so the banks lie the way fog lies), cuts the thin air to
zero so there are clear gaps, and is densest low down. Six designs are drawn
and each is calibrated to its own **mean opacity**, so choosing one changes the
shape of the mist and how much of the pane it covers:

| design   | what it is                                        | mean alpha | frames |
| -------- | ------------------------------------------------- | ---------- | ------ |
| `banks`  | soft banks across the lower pane, clear air above | 13.0/255   | 300    |
| `drift`  | long diagonal strands, low contrast               | 10.1/255   | 300    |
| `ground` | dense ground fog with a ragged top edge           | 20.0/255   | still  |
| `wisps`  | fine filament texture, the lightest               | 8.0/255    | 300    |
| `mixed`  | banks + strands + filaments in one layer, four fifths of `banks`' haze | 10.5/255 | 300 |
| `veil`   | the original flat wash, kept for comparison       | 30.8/255   | still  |

`mixed` is the one aimed at the *words* rather than at the weather. It carries
all three structures at once at four fifths of `banks`' mean alpha (10.5/255,
4 %) with a per-pixel ceiling of 0.40, so the type reads as sitting *inside* the
weather instead of behind a tinted rectangle. It was 6.5/255 at first and that
was too little: on the watch one patch cleared the threshold and the rest of
the pane was empty. Counted on the 90×90 field, **35 % of the pane is now above
12/255 and 12 % above 25/255** — several banks you can follow, not one cloud
over the kanji. The coarsest octave is 3 cells rather than 2 for the same
reason, and its morph is gentler than the others (0.55) so coverage breathes
without flashing.

**The mist moves.** `banks`, `drift`, `wisps` and `mixed` are strips: 300 frames
at 15 fps, a 20-second loop, played by the engine through the same `<image-set>`
mechanism as the petals. Three things make it read as fog rather than as a
looping GIF:

- **15 fps, not 4.** The first strips were 48 frames at 4 fps and that was a
  held frame every 250 ms — a slideshow, however small the step inside each
  frame. The rate, not the step size, is what the eye judges: 300 frames of the
  same loop shown at 15 fps is the same motion with nothing to catch.
- **a closed path, not a slide.** A noise field can only repeat after a whole
  pane, and a pane per 20 s is a fog race, so a *one-way drift cannot loop* at
  all. The first animated strips slid by 10–14 % of a pane per loop, and
  measured on the finished frames it was a jump: frame 299 → frame 0 moved
  10.0/255 of alpha on average while two neighbouring frames moved 0.05 —
  the mist snapped to a new pattern every 12 or 20 seconds, and that snap is
  the "end" you can see. Each octave now *orbits* on a closed ellipse of the
  loop instead — cosine in u, sine in v, at its own phase per octave, so the
  fine texture travels further than the coarse banks and the field also
  changes shape. `cos(0) = cos(2π)` and `sin(0) = sin(2π)`, so phase 0 and
  phase 1 are the same coordinate *exactly*, and `tools/fog-art.py --seam`
  checks the drawn frames rather than the formula: the seam has to be as close
to the first as one frame is to its neighbour (it prints `seam 0.0x` against a
  `step 0.2x`). An ellipse also never reverses direction, which a sway does —
  the first attempt swung 4 % of the pane and at 4.5 px/s it did not read as
  moving at all; 13 % of the pane peaks at ~13 px/s and does. The loop has no
  first frame and no last: 299 runs into 0 like 0 into 1.
- **two worlds, cross-faded.** A second independent set of octaves fades in and
  out over the loop (weight 0 at both ends), so banks thicken and thin instead
  of sliding rigidly past.

Every frame is re-normalised to the design's mean alpha, so the pane does not
pulse brighter and darker as the fog moves; the 6 % breathing in step with the
loop is deliberate. Opacity, not density, is what gets blended — averaging two
raw density fields put the middle of the loop at 54/255 of haze instead of 13,
because two half-thick fields sit above the visibility threshold almost
everywhere. And a per-pixel ceiling of 0.46 stops one bright pixel reading as a
white blob instead of mist.

The **always-on** layer keeps a single still frame (`fog_000.png`): 15 fps of
drifting haze on a screen whose point is to cost almost nothing is battery spent
on something read at a glance.

```sh
tools/fog-variant.sh               # designs, haze, motion, and what is on the dial
tools/fog-variant.sh ground        # upload it and put it under the words
tools/fog-variant.sh --draw        # redraw all six (~7 min, no full rebuild)
```

Applying one packs the design's frames, uploads them, records the choice in
`/opt/usr/media/wc/.fogdesign`, and lets `season.sh --refresh` fill the live
`fog_000…299.png` names from it. The engine re-reads art live, so no reinstall is
needed — the XML names the strip once. `fog_<design>_preview.png` is the design
composited under the real time layer, and `fog_<design>_loop.gif` is the strip as
a loop, both for looking at before it is pushed. `tools/face-preview.py --fog
<design> --fogframe N` is the full dial in the engine's own layer order (mist
under the type and under the temperature, no falling strip at all); a preview
that put the mist over the words, or blossom petals under the mist, was a dial
the watch never shows.

**A push that reported success and changed nothing.** `fog-variant.sh` builds
one tar per design instead of 300 pushes, and its file list was split over two
lines inside `$( )`: the shell ran `ls fog_mixed_on.png`, then tried to run
`fog_mixed_[0-9][0-9][0-9].png` as a command with its output thrown away. So
the tar held *only* `_on.png`, every upload said `uploading`/`unpacked`, and the
300 live frames stayed the previous art — the tool then said "the dial is
holding nothing" for a reason that looked like a failed pull. The list is one
line now, and the tool proves it: `dial now holds mixed`, which is a
pixel compare of the dial's frame 0 against the design's.

The `clear` strip costs the same redraws as any other (the engine decodes a
frame whether or not it is blank), so it exists only so a freezing day is
not stuck showing yesterday's weather. The honest alternative would be an even
slower frame delay for that one strip, which the engine cannot be told per-set
without a condition.

**The engine cannot choose between them, and that is measured, not assumed.**
Two installs tried to select the strip with the same `source`-condition machinery
the temperature uses (§8.8) and the hour layer has always used:

1. `<range start_value="10" end_value="15"><image-set …/></range>` — nothing
drifted at all, and **not even the `<default>` branch drew**, so the whole part
was dead, not merely unmatched;
2. the same with the `<image>` wrapper galileo-f2 uses for its weather icon
(`<range><image><image-set …/></image></range>`) — still nothing.

A condition branch on this engine resolves to **one static image**; it cannot
hold an image-set. (Stock faces never nest the two either, which is presumably
why.) So the XML keeps a single unconditional `<image-set>` over the
`petals_*.png` names, and the season is chosen outside the face.

**The choice is made outside the face: on the watch by `tools/wxswap.sh`, and
from this PC by its twin `tools/season.sh`.** The on-watch copy is the one that
normally decides — it reads the sky itself and swaps the frames on local disk
every ten minutes — and the PC script runs the same rules from outside when it
can reach the watch, with the extras a shell cannot do on the glass (geocoding,
humidity against dew point, the wind bands). Artwork is re-read live (only the
XML needs a re-pick, §8.6), so copying `snow_*` over `petals_*` on the watch
changes the dial within a frame — verified on the device: swap, no tap, snow
falling.

Two bugs came out of growing the strips from 300 to 600 frames, both of which
reported success while doing the wrong thing: the copy loop still stopped at a
hard-coded `FRAMES=300`, leaving every frame past 299 on the previous strip (it
now counts `ls ${NAME}_*.png` **on the device** and verifies the last frame as
well as frame 037); and the per-command timeout of 60 s was no longer enough for
600 `cp`s (`wlong`, 420 s). A third: `--refresh` recomputed the weather and
happily switched the season instead of re-copying what the dial was showing — it
now takes the strip and both overlays from the current stamps.

**On the watch (`tools/wxswap.sh`, every ten minutes) the sky outside comes
first** (21 Dec), located at the **phone's town**, and every stored reading has
a freshness check so a stale entry cannot rule the dial:

1. **Open-Meteo, fetched from the watch itself**, at the phone's current town
   (the Samsung entry tagged `cityId:current`, while it is fresh) or the ip-api
   network location when the watch has travelled. The shell has no route of its
   own — the kernel answers every non-loopback connect with ICMP
   port-unreachable — so the request goes through Tizen's loopback HTTP proxy
   (`127.0.0.1:8080`) with the app's CA bundle, cached 30 min so the loop does
   not wake the Wi-Fi radio more often than it must (21 Dec: was 15 min). This
   fetch asks for temperature, code,
   visibility and precipitation; it does **not** ask for humidity or dew point,
   so saturated-air mist is a PC-only rule and the watch's fog is code 45/48 or
   under 1 km of visibility. **20 Dec proved why this is first:** the fresh
   Samsung watch entry said 4 °C "Cloudy" while the phone and the window said
   rain, and the dial showed clouds in the rain;
2. **Samsung's Weather app**, under its 3 h stamp — the fallback when the watch
   has no network route. On this watch it is fed over Bluetooth and carries the
   phone's own location (`cityId:current`), so its town is still the location
   source above;
3. **the watch's own wx app** (`org.matrix.wx`), which fetches Open-Meteo over
   Wi-Fi: `data/cache.txt`, `<temp> <wmo code> <epoch> …`, written whenever the
   app is opened or resumed and fresh within the app's own 6 h. **Not installed
   on this watch today**;
4. **nothing usable: the dial is left exactly as it is.** An unattended loop that
   guesses every ten minutes is worse than one that waits a tick.

**From this PC (`tools/season.sh`, the twin) the order is by closeness to the
wrist**, because the PC can afford to compare all of them and to do the work the
watch's shell cannot:

1. **Open-Meteo from this PC**, **located by the watch's own Weather app**
   (its `cityId:current` town), cached 10 min in `tmp/season-weather.txt`
   (`<temp> <code> <epoch> <vis> <precip> <fog> <mist>`). Like the watch, it
   comes first since 21 Dec: the Samsung entry can be stale ("Cloudy" in the
   rain, 20 Dec);
2. **the watch's own Weather app** — the forecast the user is reading on the
   wrist, at the place the watch resolved from the phone's GPS. Its database
   (`/opt/usr/apps/.shared/com.samsung.weather/data/db/.json.txt`)
   holds one `WEATHER_INFO` object per city, and the one whose `CITY_LOC` is
   `cityId:current` carries `CITY_TODAY_TEMP`, `CITY_TODAY_WEATHER_TEXT`,
   `CITY_TODAY_ICON_NUM`, humidity and wind. Used only when there is no fresh
   network reading;
3. the watch's wx app cache (`/opt/usr/apps/org.matrix.wx/data/cache.txt`,
   `<temp> <wmo code> <epoch> …`, fresh within 6 h) — **not installed on this
   watch today**;
4. the calendar alone when nothing answers — Dec–Feb clouds, else blossom — with
   no claim at all about the sky.

The app's own words are mapped the same way in both scripts:

| the app says                                             | dial                                        |
| -------------------------------------------------------- | ------------------------------------------- |
| `Snow`, `Snow Shower`, `Sleet`, `Hail`                   | snow strip, nothing over                    |
| `Rain`, `Shower`, `Drizzle`, `Thunder`, `Storm`          | rain strip, nothing over                    |
| `Fog`, `Mist`, `Haze`                                    | nothing falls, fog overlay on               |
| nothing falling and ≤ 0 °C                               | the `ice` strip, whatever the words say     |
| `Cloudy`, `Overcast`, **`Fair`**, `Mostly Cloudy`, `Partly Cloudy` | clouds drift past                 |
| `Sunny`, `Clear`                                         | blossom petals                              |
| anything else                                            | the app's icon number, and only for the three that have needed it: 20 fog, 26 clouds, 32 clear |

**`Fair` sits in the cloud row, not the clear one.** Samsung uses `Clear` for a
clear sky and `Fair` for the in-between one; this watch's current entry is
`Fair` with icon 33. Reading it as clear would put petals on a cloudy
afternoon. The two scripts used to disagree on the word — the PC twin had no
`Fair` keyword and fell
through to the icon — which reads as the dial flipping whenever the PC takes over
from the watch; both name it explicitly now. `Mostly Cloudy`, `Partly Cloudy`,
`Snow Shower` and `Clear` are in the table because they are what this watch's
database has actually held, so every real entry matches a word and the icon
fallback is a safety net rather than the path.

The rules for the two code sources, in order, on WMO codes:

| code                                        | dial                                   |
| ------------------------------------------- | -------------------------------------- |
| 71–77, 85, 86 (snow)                        | snow strip, nothing over               |
| 45, 48 **or visibility < 1 km** (fog — outranks the temperature: freezing fog is still fog) | **nothing falls**, fog overlay on |
| 51–57, 61–67, 80–82, 95–99 (drizzle/rain/showers/thunder) **with something falling** | rain strip, nothing over |
| temperature **below 1 °C**, nothing falling (ice **overwrites** cloud, and beats the mist guess below) | the `ice` strip — the pane ices over, nothing falls |
| 1 °C or above with RH ≥ 95 % and a dew spread ≤ 1 °C (saturated mild air = mist) | **nothing falls**, fog overlay on |
| wind_speed ≥ 7 m/s (outranks the rows below, not snow or rain) | wind strip, by band (below). A PC decision: the watch's fetch does not ask for wind, so the on-watch loop never chooses a gust band |
| 2, 3, or a rain code that measured **0.0 mm** (overcast, broken cloud) | **clouds drift past**, nothing falls |
| 0, 1 (clear sky)                            | blossom                                |

Frost moved **above** the mist row on 6 Dec, because the mist row is a guess and
frost is not. The watch read −1 °C on a clear, cloudless, dry morning and the
dial was still misted over: the reading was 96 % humidity with a 0.5 °C dew
spread, the old single `fog` flag treated that as fog, and nothing above it could
rescue the case — a saturated sky below zero is simply a cold, damp morning, and
what −1 °C looks like is ice on the glass. Saturation now decides mist only
ABOVE freezing, where it genuinely is mist (the 3 Dec case), and the flag is
two fields instead of one (`<fog>` = code 45/48 or under 1 km, `<mist>` =
saturated air). `tools/season-rules-test.sh` holds the readings that pin this
down — −1 °C with clear air, the 3 Dec fog morning, code 61 over 0.0 mm at
both +2 and −2 °C — and runs them without a watch or a network:

```sh
tools/season-rules-test.sh      # 25 of 25 passed, 0 failed
```

Two of those rows became measurements rather than codes on 3 Dec, because the
code alone lied twice in one morning:

- **Fog is visibility.** The model posts 45/48 when *it* calls the sky fog, but
a station still reports under 1 km of visibility when it does not — and a phone
forecast saying "fog" is reading exactly that. So `visibility < 1000 m` now
means fog, checked before rain (haze with a little drizzle in it reads as fog).
- **Rain has to be falling.** The reading was code 61 at 6.1 °C with **0.0 mm of
precipitation and 26.7 km of visibility** — no rain anywhere — and the dial
poured, because the rule only read the code, which is the model's 15-minute bin.
A rain code with 0.0 mm and the air still clear (visibility ≥ 20 km) now falls
through to the rows below it (frost at −2 °C, otherwise `clouds`); in murk the
code wins, because a trace reads as 0.0 mm. 21 Dec tightened that cut from 8 km
to 20 km: Open-Meteo reported code 61 over 0.0 mm at 15.6 km visibility while
it was raining outside, and the dial showed clouds.

Neither of those helps if the coordinates are wrong, and by default they were:
`ip-api` answers with the **ISP's city**, and on 3 Dec it answered **Hanover**
for a machine in **Espelkamp** — 130 km and another federal state — so the whole
grid read 18–26 km of visibility while the window said fog. The city was never
the street, no rule could have fixed it, and the dial kept pouring on a foggy
morning.

So the location now comes from the watch, not the router:

```sh
tools/season.sh  ->  (source: watch Weather app "Espelkamp" = Espelkamp)
```

Samsung Weather stores the town it resolved from the paired phone's GPS in
`/opt/usr/apps/.shared/com.samsung.weather/data/db/.json.txt`, and the entry
tagged `cityId:current` is that town (saved cities such as Laax do not win).
That is the phone's own forecast position, so this follows the user around: move
or travel and the app's current city changes and the next 15-minute tick reads
the new one. No key, no API, no router guess. A pinned place still outranks it:

```sh
WC_PLACE="Espelkamp"    # a town name, geocoded once and cached in tmp/
WC_LAT=52.38            # or exact decimals
WC_LON=8.62
```

Those live in `.env.local` (gitignored). ip-api survives only as the last
resort, for a PC with no watch attached and no pin.

**The on-watch fallback had the same city read wrong (20 Dec).** When the
Samsung entry is stale, `tools/wxswap.sh` geocodes the current town for
Open-Meteo. Its `place_latlon()` looked for `CITY_NAME` *after* `CITY_LOC`,
but in Samsung's file the name comes *before* `CITY_LOC` in each entry, so it
read the NEXT entry's name — the first saved town (Laax) instead of the current
one (Ascona). The dial then followed another country's weather whenever the
phone's entry went stale. `db_city()` now keeps the names while reading an
entry and prints them when `CITY_LOC` is `cityId:current`; `--city` prints it
without touching the dial. Two travel bugs went with it: the geocoder query is
now percent-encoded byte by byte (accents and non-Latin names work, not just
spaces), and `.wxplace` stores the town as its 4th field so a change of town
re-geocodes at once instead of keeping the old coordinates for a day.
`tools/wxswap-test.sh` checks the current-city read (19 of 19 passed).

**Network location as the travel guard (20 Dec, tightened 21 Dec).**
`place_latlon()` also asks ip-api through the watch's proxy. If the geocoded
stored town and the network location are more than 200 km apart (another
country or far region), the network location wins; if they are close, the
stored town stays because it is more precise. Since 21 Dec that override does
not wait for the Samsung entry to go stale: a wrong geocode (a namesake town in
another country) also disagrees with the network, and the network is right.
When the phone's town agrees with the network (< 200 km), its town wins.
Checked on the watch: a far stale DB (Cameron, US) becomes Agno (the phone's
network location).

**Geocoding is disambiguated by state (21 Dec).** A name alone is ambiguous:
Open-Meteo's geocoder answers "Cameron" with Cameron, Texas first (North
Carolina is index 7 of 10), "London" with the UK first (Ontario second),
"Paris" with France first (Texas second), "San José" with California first
(Costa Rica second), "Waldkirch" with St. Gallen first
(Baden-Württemberg second). The watch DB also stores the state
(`CITY_STATE_ENG`: "Ticino", "North Carolina" ...). `db_state()` reads it
for `cityId:current`, the geocoder is asked for `count=10` results, and
`geo_pick()` keeps the result whose `admin1` matches the state (normalised:
case, accents folded so "Baden-Württemberg" matches Open-Meteo's
"Baden-Wurttemberg" and "San José" matches "Provincia de San José",
punctuation, leading "Canton of", "Province of", "Region", "Department");
when none matches, the first result stays. Same rule on the PC
(`watch_state()` + `geocode(name, state, source)`); the cache key is
"name, state". `.wxplace` stores "town state" so a state change re-geocodes.
Diagnostics: `sh tools/wxswap.sh --state`, `--geopick <state>` (JSON on stdin).
`tools/wxswap-test.sh` checks the state pick for Cameron NC/TX, London ON/UK,
Paris TX, Waldkirch SG/DE and the "Canton of" normalisation.

**The phone's weather comes first again, and Wi-Fi is a gated fallback (26 Dec).**
On the watch `wxswap.sh` now reads Samsung's `cityId:current` entry first when its
stamp is under 3 h old: its temperature and text ("Rain", "Cloudy" ...) are
enough for every strip rule (rain/snow/fog/cloud/clear, frost below 1 °C).
Open-Meteo is only a fallback, and `read_net()` runs only when Wi-Fi is on
(`wlan0` operstate up), the watch has its own internet route (a default route in
`/proc/net/route`), AND no phone is connected over Bluetooth. Wi-Fi linked to a
router with no internet therefore causes no fetch at all. A failed fetch also
writes `.wxnetfail`, so no new try happens for 30 min (`NET_MAX_AGE`); a success
removes it. The phone link
is read with `tools/bin/btcl status` (adapter ON and a bonded device with
`connected=1`); `tools/wxswap-keepalive.sh` pushes that binary to
`/opt/usr/media/wc/bin/btcl`. The PC twin `season.sh` has the same source order.
The loop (`wxswapd.sh`) also checks the Samsung file's mtime locally every 60 s
(`stat`, no radio) and runs at once when the phone-fed file changes, plus a full
pass every 10 min. A true push from the phone would need an app on the phone.
`tools/wxswap-test.sh` checks the phone-first order, the Wi-Fi/route/Bluetooth
gates, the failed-fetch backoff and the file-change wake (46 of 46 passed). Cross-country checked 26 Dec with
fresh fixtures: Tokyo "Rainy" 14 °C → rain, São Paulo "Clear" 27 °C → blossom,
Zurich "Snow" -2 °C → snow, all from the phone entry with no network fetch; a
stale Tokyo entry with Wi-Fi on and no phone fell back to Open-Meteo at the
geocoded Tokyo coordinates. Live geocoding matched Tokyo, São Paulo, Zurich and
New York to the right city.

**The sky now comes from Open-Meteo first (21 Dec).** On 20 Dec the phone and
the window said rain while the watch showed clouds: the fresh Samsung entry
said 4 °C "Cloudy", and the loop took it over Open-Meteo. The phone's town is
still the location, but the sky is the one outside: Open-Meteo first on the
watch (`wxswap.sh`) and on the PC (`season.sh`); the Samsung text is only the
fallback when there is no network. `tools/wxswap-test.sh` checks a fresh
network reading of rain against a fresh "Cloudy" entry (23 of 23 passed).

One more measurement beat the code on 3 Dec: at the right town the cell still
reported `visibility 21000` — a grid average, not the street — while the same
cell had **98 % humidity, a 0.3 °C dew spread, 100 % cloud and code 51**, which
is what the phone's forecast called *fog*. So saturation now means fog: `RH ≥ 95 %`
and `T − Td ≤ 1 °C` sets the same flag as `visibility < 1000 m`, and it is
checked before rain.

`tools/season.sh --status` prints which location was used and the
temp/code/visibility/humidity-dew-point it decoded, so a wrong dial can be
explained instead of guessed at.

Fog and cloud used to share one branch — both drew the empty `clear` strip with
fog haze over it — and fog sat *below* the cold test, so a foggy morning at -1
°C came out as drifting clouds instead of a misted pane. They are two states
now: 45/48 is fog (overlay, no clouds) and only 2/3 is cloud, which shows the
`clouds` strip.

Freezing then briefly meant cloud as well, and that was the wrong call for one
plain reason: **the same clouds appear at +10 °C over an overcast city**, so
they carry no information about cold at all — the dial looked mild on the coldest
mornings of the year. So frost sits in the rule table again and outranks cloud:
temperature below 1 °C with nothing falling draws the `ice` strip (the frozen
pane, hardlinked over the live names), whatever the WMO code says, 2/3 included.
1 °C, not 0 °C: at 0.4 °C the glass is frozen, and a threshold at zero put the
strip either side of midnight often enough to look like the hour was choosing
it. It is checked after
snow, rain and fog and before wind, so freezing rain is still rain, freezing fog
is still fog, and a freezing gale is still a frosted pane rather than gusts.

The cloud strip is drawn in the petals' idiom rather than beside it: the same
1 px cells, the same nearest-neighbour `crispEdges` rects, the same palette from
the same family — a pale blush body that sits between the petal's cream and its
blush, cream on the cells that face the sky, the palette's shadow on the trailing
edge. Body weight matters: the blush at cloud size mixed into the black dial as a
dull mauve, and a cloud should be the thing that catches the light.

The silhouette is still built from lobes — hand-placed bumps read as a loaf — but
the lobes are generated at 2x and drawn on 1 px cells, with each base at twice
its largest radius plus one so the tallest lobe just clears the top row and the
shorter ones sit below it. Two properties of that construction decide what a
cloud looks like, and neither is obvious: finished height is 4 x the **largest**
radius (the base does not change it), and width is 4 x the **sum** of the radii,
so the aspect is `sum / max`. Scaling every radius only makes the cloud bigger —
three near-equal lobes stay at ~2.7:1, which reads as a bar. These are two-lobe and
three-lobe shapes with a tall centre and small shoulders, at 1.6-2.3:1.

The cloud motion is a set of constraints, most of which were a visible fault first.

Speed is per LANE and in WHOLE PIXELS PER FRAME, and the second half of that
is the fix for a stutter that survived two earlier passes. The frames are drawn
on a 1 px grid, so a speed derived from distance (`span / loop` = 0.74 or
1.69 px/frame) has to be rounded at draw time: measured, the 0.74 px/frame
clouds held their cell for a frame and then moved two, and the 1.69 ones
alternated 1 px and 2 px steps. At 10 fps that reads as a skipped frame, and a
skipped frame reads as the drift restarting rather than flowing.

So the span no longer comes from the sprite at all. A cloud moving k px/frame
has to wrap every `k x 600` px for the last frame to run into the first, so the
span is 600 px and the near lane moves 2 px/frame. Any span wider than the dial
plus the sprite (600 > 360 + 2 x 73) puts the wrap entirely off screen, where the
rim fade is already 0.0, so the seam cannot show whatever the sprite is — and a
lane is free to hold clouds of different widths, which it was not when speed was
`span / loop` (two widths in one lane were two speeds, and that cast overlapped on
11 frames). The far lanes therefore crawl at 1 px/frame (10 px/s) and the near one
sweeps at 2 px/frame (20 px/s): a 2x range, the parallax a real sky has.

There is no vertical bob. There was — a slow sine of 2-5 px, one or two cycles a
loop — and a sine spends a frame or two within a pixel of each turning point,
which is the last way a cloud can look like it stopped. The drift is x only now,
so every cloud moves on every frame.

Measured over the strip: every one of the 5 400 frame-to-frame steps is exactly
the lane's speed, the only exceptions being the 12 wraps, which are at frames
72-587 and never on the seam frame. Frame 599 runs into frame 0 with 671 changed
pixels against a median step of 736 — an ordinary step, not a special one — no
pair of frames is identical, and the alpha anywhere in the outer 2 px of the
frame is 0, so nothing is cut at the edge.

Spacing is uneven on purpose. Even spacing read as a pattern and nothing else:
three clouds a third of a loop apart in every lane, each lane offset from the
next by the same 67 px, and the same size three times in a row — three abreast,
same rhythm, same shapes, so the eye locked onto the repetition instead of the
weather. Two constraints fix the rest. Lanes 0 and 1 share a speed, so whatever
offset a pair of them has it keeps for all 600 frames: a lane 1 cloud near a lane
0 cloud would sit stacked on it for the whole loop, and the closest pair here is
83 px. Within a lane the gaps have to clear the half-widths either side of them,
which they do at 175-225 px against 50-71 px. The sprite differs within each lane
(42/65/69 px, 73/58/42 px, 73/69/58 px), so no two neighbours read as a pair. One
start is not 0 mod the span, because that is the start that wraps on the seam
frame itself.

Measured bounding boxes overlap on 0 of the 600 frames, and 5-8 clouds are on the
dial at once (6.3 on average).

Cutting is handled per pixel by `_cloud_rim`, which fades each cell by its own
distance from the centre over the last 70 px before the rim. A per-cloud fade can
only be right for one point of the sprite: measured, it still left 17 px of cloud
outside the bezel at 30 % opacity, which is the flat slice that reads as a
mistake. Per pixel, a cloud thickens as it drifts in and thins as it leaves, and
nothing is ever chopped.

Wind is three strips rather than one, because the amount of wind has to be baked
into fixed frames — the engine cannot vary a strip live (§8.4). The bands are the
Beaufort ones: `wind` from 7.0 m/s (B5, a fresh breeze), `wind_strong` from 10.8
(B6) and `wind_gale` from 17.2 (B8). Density is per gust count *and* per gust
length, measured over the 600-frame loop: 49 %, 68 % and 76 % of frames carry a
gust, and only the gale ever shows two at once (48 frames). Gale gusts also
glide 88 px instead of 62 while being drawn, so stronger wind reads as faster as
well as more frequent. No gust crosses the loop seam: the highest phase is 0.78
and the longest life 0.13, so the last one is gone by 0.89 of the loop and the
frames before the wrap are empty (measured: frames 597–599 and 000 render
identical on all three strips), which is how the cycle closes cleanly.

The reading is the gate as well as the band: below 7 m/s no wind strip is
chosen at all, and an unreachable API means no wind state rather than a guess
(§8.7 lists the sources). `tools/season.sh wind_strong` (or `wind_gale`) is the
same preview override as any other strip; the next plain run reconsiders.

Exactly one state is shown: every run of the script writes the strip and the mist
together, and a forced strip clears the mist, so a rainy dial can never also be
misted. A month only decides when there is no reading at all: a month is a
season, not a forecast. Snow beats rain beats ice and fog, so a freezing rain
shows rain rather than a white dial. The frozen pane is not an overlay at all —
it is the `ice` strip linked over the live frame names, because an overlay on top
of the strip is what left two weathers on the glass at once.

Rain therefore only ever appears on a wet WMO code (or on the app's own word) —
there is no standing force. `tools/season.sh rain` is a *preview* override and
says so; the next plain run reconsiders.

The sky is re-read **on the watch** by `wxswap.sh`, so the dial follows the
weather and follows it back out of rain without anyone remembering to run it.
**21 Dec: the loop was stopped on request; 26 Dec: started again and it is meant
to stay running.** For battery it is lighter than before: the online reading is
cached 30 min instead of 15, and the phone's town is still cached for a day and
only re-geocoded when the town changes.

**26 Dec: the loop waits for the phone's write instead of polling (wxd).**
The phone already pushes weather to the watch: Samsung's weather sync writes the
watch's shared weather file over Bluetooth. The old loop woke the CPU every 60 s
just to stat that file. `tools/wxd.c` (built by `tools/wxd-build.sh` into
`tools/bin/wxd`, pushed to `/opt/usr/media/wc/bin/wxd`) now watches the file's
folder with the kernel's file-change watch (inotify). It sleeps with zero wakes,
runs `wxswap.sh` when the phone writes or replaces the file, and has one slow
safety pass every hour (`SAFETY`, default 3600 s; 26 Dec: was 30 min, made
slower for battery). `wxswapd.sh` is now only a launcher that hands over to
`wxd`; the old 60 s stat loop was removed (26 Dec). Tested: `tools/wxd-test.sh`
13/13 on the PC (one pass at start, quiet when idle, wakes on direct write and
on rename, ignores other files, one copy, removes its PID file on TERM, safety
pass runs); on the watch a sandbox copy of the DB was written and renamed and
`wxd` woke at once; a live `touch` of the real Samsung file logged
`change: wxswap` within 2 s and the dial stayed on clouds from the Samsung app.

**26 Dec: how often does the phone send?** The Samsung DB holds
`SETTING_AUTO_REFRESH_TIME: 1` and `SETTING_LOCATION_ON: 1` for the current city
(Espelkamp), and the phone's own stamp `CITY_TODAY_DATE` was 17:07 on 26 Dec.
`wxd` logs one `change: wxswap` line for every write. `tools/wxpush-report.sh`
reads that log from the watch and prints the write times, the gaps between them,
and the DB's refresh settings. A real cadence needs a few hours of real phone
writes (manual touches also log a change). The PC cannot change the phone's
weather settings; those live on the phone.

**26 Dec: auto-start after a watch reboot now works on this retail 5.5 watch.**
The word clock face is Samsung's stock engine (`com.samsung.watchface`), not
our app, and custom apps still cannot install (`Check certificate error [-12]`,
sub-code `<-32>`: Samsung's current VD distributor chain is not trusted by this
firmware and Tizen's test distributor certs expired in 2022; `sdb root on` is
denied). The working path is the watch's own **systemd user manager**: it runs
at boot as `owner` (`user@5001`) and loads service files from
`~/.config/systemd/user`, which is on writable `/opt`. `tools/wxswap-autostart.sh`
installs `wxd.service` there (runs `/opt/usr/media/wc/wxswapd.sh`, restarts it
if it dies). No root, no PC, no signature check. Verified on 26 Dec: the
service started wxd, read the Samsung weather file and wrote the sky log; a
touch of the DB produced `change: wxswap` in about 2 s. After a reboot the dial's
**temperature** still follows the phone from Samsung's own weather source
(`weather.currentTemperature`), and now the sky art does too. Check it with
`sh tools/wxswap-autostart.sh --status` or
`sh tools/wxswap-keepalive.sh --status`.

**26 Dec: the PC keepalive timer was installed and then removed on request.**
The PC is not supposed to check the watch. `tools/wxswap-timer.sh remove`
removed the 20 s user timer, so the PC no longer runs `wxswap-keepalive.sh`; the
watch and the phone work by themselves, and `wxd.service` starts at watch boot
(`tools/wxswap-autostart.sh`). `tools/wxswap-keepalive.sh` is only for pushing
changed scripts or repairing the loop by hand. The PC twin can be put on a 15-minute user timer
(`watch-season.timer` → `watch-season.service`) for a machine that wants its own
comparison of every source; `systemctl --user disable --now watch-season.timer`
returns that half to manual, and the watch keeps deciding either way.

That timer needs an sdb session, and the way it got one was a bug that ran for a
day: the unit executed `season.sh` alone, which exits "no watch on sdb" in about
three seconds when nothing is connected. Journal, 2–3 Dec: a failure every 15
minutes, nothing swapped, so a foggy morning kept the frost art it was last
given — the dial was not wrong about the sky, it was simply never told. The
script now calls `tools/watch-connect.sh` itself when sdb is empty, so the
30-second connection attempt rides along with the weather tick.

Proven on the watch, 3 Dec: the 09:41 tick ran with no device, connected by
itself, found the live fog art did not match the sky it had decided on, swapped
the 600-frame rain strip (`frame 037 matches rain`, `last frame 599.png matches
too`) and turned both overlays off, then reported `Finished`. That is the whole
card: before, every tick died on `no watch on sdb`.

One step stays manual, and it is the watch's own: **a watch reboot drops sdb's
trust**, and the next connection answers `device unauthorized. Please check the
confirmation dialog on your device` until that dialog is accepted. Nothing on
this PC can accept it. So after a reboot, wake the watch once and tap Allow;
from then on the loop keeps the dial on the weather on its own.

### The on-watch loop is hosted under an allowed unit name — measured, 8 Dec

The loop that decides the weather on the device (`wxswapd.sh`, ten minutes) is
started at boot by a systemd unit. Its name **cannot** be `wxswap.service`: this
firmware's systemd loads only the names in
`/etc/systemd/system.d/allowed-units` (read-only root, 302 names), and a unit
with any other name is written, `enable`d and `start`ed without a single error
— and then never executed. `systemctl is-active` says `inactive`, `journalctl -u`
is empty, and the only thing that looks wrong is the dial, days later.

That is exactly what happened: the installed `wxswap.timer` was refused by the
allow-list, so every swap that ever reached the glass came from a plain shell
loop the PC started through `tools/season.sh`. Those loops die at every reboot,
and after a reboot sdb also wants a fresh **Allow** tap, so the PC could not
restart one. The dial kept the strip it was last given — clouds on a rainy day —
while the watch's own Weather app said Rain.

### The unit is for the 5.5 watch; this one gets a PC timer instead — 11 Dec

The old SM-R800 engineering image was Tizen 4.0, and none of that recipe could
run on it: `/` was a read-only dm-verity image, `/opt/etc` was not writable,
there was no user systemd and no `cron`, `vconftool` was refused, and installing
an app needed a root-registered certificate. On the current retail **Tizen 5.5**
watch the user systemd does run as `owner` at boot, so `wxd.service` in
`~/.config/systemd/user` is the boot hook (see the 26 Dec note above and
`tools/wxswap-autostart.sh`). On a 4.0 image the PC script below is still the
fallback.

What replaced it was the PC half, which needs no root on either side. **26 Dec:
the timer was removed on request** — the PC no longer checks the watch; run the
script by hand only when the loop has to be started again:

```sh
tools/wxswap-timer.sh remove     # already done: no PC timer
sh tools/wxswap-keepalive.sh     # start/repair the watch loop once, by hand
```

`tools/wxswap-keepalive.sh` is cheap by design: `sdb devices`, and when the watch
answers one `ps` for `wxswapd.sh`. It starts the loop only when it is missing,
pushing a changed `wxswap.sh`/`wxswapd.sh` first. Measured on the watch (11 Dec):
`kill -9` the loop, and the timer had it back in **10 s** with no manual step;
a healthy tick prints nothing. Two details are load-bearing and were measured,
not assumed: the start is `setsid … &` **with the sdb shell kept alive for two
seconds** (a bare `nohup … &` child is killed by the session teardown, so the
"restarted" loop was gone by the next tick), and the restart uses `kill -9`
because busybox `ash` runs a `TERM` trap only after the current `sleep 300`
returns.

A watch reboot still needs one tap: it drops sdb's trust, and only a human can
accept the new **Allow** prompt. The keepalive probes the cached address every
tick and reruns the full discovery at most once every ten minutes, so the loop
returns within a tick of that tap. With the PC switched off nothing restarts it
— that limit belongs to the firmware, and it is why the same start is folded into
`tools/watch-apply.sh` for the post-reboot face apply.

So `tools/wxswap-install.sh` now runs `tools/wxswap-install.device.sh` on the
watch, which picks an **allowed-but-unused** unit name (the firmware's own units
are skipped, and so is `esim-server.service`, which hosts the sound guard),
starts the loop, proves it is `active`, and remembers the name in
`/opt/usr/media/wc/.unit`. The unit's `Description` says what it really is. To
see it, and to read what the loop decided:

```sh
cat /opt/usr/media/wc/.unit                  # the hosted name
systemctl is-active "$(cat /opt/usr/media/wc/.unit)"   # must say: active
tail -5 /opt/usr/media/wc/.wxswap.log        # what the loop decided
tail -5 /opt/usr/media/wc/.wxswapd.log       # and that it is still cycling
```

`is-active`, never `is-enabled`: `enable` happily creates the boot link for a
name this firmware will not run, which is how the broken timer looked installed.

`tools/watch-connect.sh` had the matching half of the fault: it aborted unless
the PC was on the phone's hotspot (`HOTSPOT_GW`). The watch joins the home Wi-Fi
on its own now, so that check turned a reachable watch into "FAILED: the PC is
not on the phone hotspot". The hotspot is one route among several, and its
absence is a note, not a refusal — the Wi-Fi address comes from the cache, our
own ARP table by `WATCH_WIFI_MAC`, or a port scan of whatever subnet wlan0 is
actually on. What can still stop it is the watch itself: with the screen off the
Wi-Fi chip answers TCP but the application processor never completes the sdb
handshake, and the first connection needs the **Allow** tap on the watch. sdb
says `offline` (or drops to `failed to connect`) until that tap, and the retry
loop in `connect()` exists for exactly that window.

**The ice is a STRIP, not an overlay — measured, 6 Dec.** This is the one place
in the face where the obvious design does not work, and it produced the worst
bug in the project, so it is written down properly.

What was tried, in order, on the watch:

| drawn as | result |
|---|---|
| one `<image>` (`frost.png`) | decoded once at face load, **never** re-read: swapping it under a live dial did nothing until the face was re-picked by hand |
| a 4-frame `<image-set>` of identical frames | same: the engine answers a short set from its decode cache |
| the 600-frame season strip under it | **updated live, every time** |

So the dial wore the freezing morning's ice over the afternoon's cloud — two
weathers on the glass at once, and no tick of `season.sh` could take it off —
while the strip beside it followed the sky perfectly. Only 600 paths being
cycled makes the engine decode from disk again.

Hence: freezing is a **strip state**. `ice.png` is the frozen pane, and
`gen.py` also emits `blossom_*.png` so blossom has a name of its own — the
`petals_*.png` names are the LIVE set that every swap writes, and a state that
is itself 600 frames of one picture has to be able to overwrite them and still
leave a way back. The swap links `ice.png` over all 600 live names (one inode,
not 132 MB of copies), and every strip copy does `rm -f` first, because a
`cp -f` over a hardlink rewrites the shared inode and would leave 600 copies of
one picture. `tools/season.sh` and the on-watch `wxswap.sh` both do this; the
`ice` state is chosen at or below 0 °C with nothing falling.

The **fog** stays an overlay (300 frames, drawn right after `bg`, in the normal
and the ambient groups), because 300 paths is enough to be re-read — and because
mist is not a whole-pane state the way ice is. It is never on with ice or
precipitation: `season.sh` writes the strip and the mist together.

The fog overlay is the third state and deliberately the faintest: a vertical
veil (0.045 alpha at the top to 0.135 at the bottom) plus six radial blobs at
0.05–0.10, the whole group passed through a `feGaussianBlur` of 7. The first
numbers were 0.014–0.075 and 0.022–0.055, which on the panel was indistinguishable
from a clean dial — fog has to be visible to be a state at all. The first attempt
stacked widely stroked circles to fake that softness and rendered as
**concentric rings** — the rasteriser is librsvg, which does gradients and
filters properly, so the haze has no edge to see. Like the frost it sits right
after `bg`, under the words.

**The frost overlay was selected again, and only by temperature** — this is the
step before it became the `ice` strip (§8.7 above): `frost.png` is gone now. The
reservation that made it a preview-only state still stands, and it is
specifically about a **wash**: an even lift of the whole surface is a filter with nothing for the eye
to compare against. (Every one of the earlier attempts — rim ferns, dust, bubbles,
a flat wash, masked blooms — failed on that or on looking like the wrong
substance.) So the art does not wash the pane; it draws ice on it, in clusters
with bare glass between them. What changed in the rule is the judgement: a frost
tint is fatal when *unearned*, and below zero it is earned by a measured number
rather than a guess — the pane is allowed to look frosted because
it is, in fact, freezing outside, and the empty `clear` strip underneath is the
honest half of the claim (nothing is falling). The cloud substitute it replaced
failed on the opposite ground: drifting cloud is what the dial already shows on a
soft 12 °C overcast, so it says nothing about ice.

The state was mutually exclusive by construction: the frost overlay went on the
`clear` strip, which draws nothing at all, so a frosted dial could never also
rain, snow or show petals. The `ice` strip keeps that property today — the whole
pane is one picture, hardlinked over the live names — and
`tools/season.sh frost` is still the way to preview it on a warm day.

The cloud strip itself is **pixel art, deliberately small**. Every cloud is built
from lobes whose undersides sit on one line, so the top scallops and the bottom
stays flat — that asymmetry is the whole shape. Lobes at this size placed edge to
edge merge into one mound, so neighbours overlap by less than a pixel: a one-cell
notch remains while the body stays in one piece, and any pixel left stranded on
its own is dropped (on a dial it reads as dust). The top rim cells are drawn
~1.4× brighter than the body, which is what makes the blocks read as lit instead
of as a grey slab, and the bottom corners are stepped in one cell so the base is
not a tray. Clouds are 16–32 px wide at 1 px per cell, a few near ones at 2 px,
scattered across the dial at 0.06–0.10 alpha: many and small, so the pane reads
as cloudy without anything filling it. `CLOUD_STYLE` in `gen.py` switches the
look — `pixel` (the default), `outline` (same silhouettes, drawn as a one-cell
rim), `dither`, `flat` (silhouette with no interior detail, 1 px blur) and `soft`
(the original blurred ellipses).

The overlay is **ice, not tint**: a continuous film of rime over the whole pane,
fern crystals nucleated out on the glass, and a soft fade just inside the bezel
so nothing touches the frame. It replaced a masked turbulent bloom (a fine grey
grain over soft patches), which was itself the last of six tinted attempts; the
ban on a whole-pane *tint* holds, and the reason the current art is allowed is
that it draws **objects with edges** rather than lifting the whole surface a few
steps.

The second version was a **crust**: a ragged band of rime against the inside of
the bezel with ferns growing inward from it. It was accurate about where ice
starts and wrong about what it looked like — at 360 px it is a bright ring
framing the dial, which reads as a border around the watch rather than as a
frozen pane, and it put the frost exactly where the request said not to. Its two
ring-shaped parts are gone: the blob mask that painted the crust, and the 430
needles normal to the rim that feathered it. Crystals now start anywhere on the
glass and the fade does the edge.

Four properties carry the illusion, and each one was a visible fault first:

- **The frost is on the PANE, not on its border.** Clusters are placed at
  0.40–0.86 of the radius in every direction, each spine heading off in its own,
  and a `frostfade` mask takes the film to zero in the last 7% of the disc so no
  crystal sits on the bezel. The veil gradient is **flat** for the same reason:
  thickening it toward the rim (0.022 → 0.230) drew the ring back in by itself.
- **Branches leave at ~60°.** That is the hexagonal ice lattice. Steeper reads as
  a twig, shallower as cracked glass, and each branch carries tip barbs at the
  same angle so the ends look **feathered** instead of cut.
- **Every crystal TAPERS.** Each spine is drawn one segment at a time, each
  fainter and thinner than the last. Drawn at constant weight, a spine is a
  scratch; that single change is most of the difference between "crystal" and
  "line in a vector drawing".
- **The ice is blue, and lit from underneath.** `FROST_INK` is `#e6f3fc`, there is
  a 0.035 wash of `#a9cdf0` over the disc, and every crystal lays a dark
  refraction stroke (`#0a1219`, 0.20 alpha, blurred 0.85) under its bright edge.
  Without that dark line white-on-white reads as **fog**, which is the fault that
  killed the first attempt.

The film is `feTurbulence` — coarse at `baseFrequency` 0.17, fine at 0.86 — drawn
straight onto the pane with no blob mask, and the entire disc takes a sparse
`turbulence` (not `fractalNoise`: that is a smooth quilt and read as **woven
fabric**) grain at 2.6 gain. The blob mask was tried here too and read as
**clumps of mould** — soft balls of white with bare glass between them; real rime
is a film, and it is the individual grains that differ, which is what the
turbulence already is. `stitchTiles="stitch"` on all three: without it the
turbulence repeats at filter-tile boundaries and leaves visible **square seams**
in the middle of the dial.

The layer is rendered by `render_hi` at **4× and downsampled**, because its detail
is finer than a pixel: at 360 a 0.5 px crystal can only be snapped or dropped,
which is what made the ferns look scratched. The dark halos are collected into a
single `<g filter>` — one blur per path made the rasteriser blur thousands of
separate rasters and cost three minutes per rebuild.

Legibility now rests on the overall weight rather than on a thin centre: the
layer sits at `FROST_GAIN` **0.45**, which is light enough that "TWO / THIRTY
EIGHT" keeps its contrast through it. `FROST_SEED` fixes the whole pattern (a
rebuild is the same window) and `FROST_GAIN` scales it from one number.

It was 0.72 until 6 Dec, when the frozen dial on the wrist read as **too
strong**: at that gain the veil lifts the whole pane a few steps to grey and the
crystals come up with it, so the ice looks painted on the glass rather than in
it. 0.45 keeps the fern and its dark refraction halo and drops the veil to about
2–3 % white. Nothing else about the art changed — same seed, same crystals, same
blue; only the weight.

Gain alone was not enough to answer "still too much ice, make it more
transparent": it scales brightness, so turning it down also dims the crystals.
`FROST_OPACITY` (0.55) scales the finished layer against the dial underneath
instead, which is the difference between a surface you look at and glass you
look through — the ferns stay, the film over the time goes. 1.0 restores the old
weight without touching the drawing. Rebuild it on its own without touching the other 1 100
images:

```sh
python3 - <<'PY'
import sys; sys.path.insert(0, 'wordclock/theme'); import gen
face = 'wordclock/theme/out/com.matrixzockt.wordclock'
gen.render_hi('ice.png', face, gen.frost_layer(), background=False)
PY
```

`ice.png` is the whole frozen pane — one file, and the dial re-reads it every
frame because it is played as the strip. `gen.py` deletes `frost.png`,
`frost_on/off.png` and any `frost_NNN.png` so a stale overlay cannot ship or be
picked up by old tooling.

Pushing new art to the watch is one file: `tools/season.sh` compares the build's
`ice.png` with the watch's on every tick and pushes when it differs. A dial that
is currently iced is already linked to it, so the next frame shows the change.
`wxswap.sh` decides the state
state from the pixels (`frost_000.png` against the on/off art), not just from
`.frost`, because a face re-install re-extracts the OFF frames while the stamp
still says 1.

The words stay legible for two reasons, in this order: the frost is drawn
**under** them (its group is right after `bg`, before hour/minutes/date/temp), so
white type is never washed over; and the only thing under the type is the 改善
column and the rules, drawn into `bg.png` at `#141414`, covered at 0.02–0.05
alpha — a few RGB steps on an almost-black glyph and nothing at all on white.

The **drift strip moved under the type for the same reason**. Petals over the
words were fine at 6–13 px, but a 26 px water lens sitting on "THIRTY EIGHT" made
the time unreadable, so the strip group now comes before hour/minutes/date/temp:
the words stay crisp and a drop reads as being beyond the glass.

The sprites are drawn, not scaled from one: the blossom keeps its 10×12 petal
mask, and snow is a dense 26-flake field of 2–5 px dots with almost no drift (an
8×8 cross mask read as a sparkle).

**Rain is not a particle fall at all, and that is the point.** The first rain
strip reused the shared path — a 3×12 streak mask carried across the dial at
four crossings per loop with `tilt=1.6` — and it read as diagonal streaks
drifting past a screen, which is weather *in the air*. Rain falling on a window
is the opposite: the dial **is** the glass. A drop beads, sits, swells, breaks
loose, jets a short way, sticks again, and finally thins out and is gone; what
it leaves is a thin wet line just behind it and a bead at each pause.

So `rain_window_layer()` is its own simulation, deterministic from a fixed seed
(`RAIN_SEED`) and a frame number, in two populations:

- **drops** — 143 of them in four size bands, each with its own spacing rule:
  six big anchors of 11–18 px at least 46 px apart, fourteen mid-sized of 6–10 px
  (24 px apart), 68 specks of 2–3 px and 39 small of 3.5–5 px (5 and 8 px apart),
  plus a **huddle** of 3–6 small drops clumped against each anchor, which is where
  water actually collects on glass. This is the fix for "not like real rain": the
  three earlier fields were all one size band (a hundred specks, or a dozen
  8–18 px beads), and rain on a window is a size *hierarchy*, not a sprinkle;
- **runners** — 6, each with its own cycle (a divisor of 600 frames), resting
  52–78 % of it as a heavy bead near the top, then running `jets` = 2–3 bursts
  (`travelled = (k + f**1.7) / jets`) over 80–200 px with a ±2 px wobble. Their
  heads are teardrops, which is the shape that names rain on a window.

**Merging was tried and removed.** Runners swallowing the beads they crossed, and
growing 20 % per bead, was measured working (181 collisions in 120 sampled
frames) and still read as *beads popping off*, not water — so the trails carry
the movement instead and the bead field stays put.

**The lanes drift.** `rain_lane()` swings each runner's column 12–34 px across the
dial a whole number of times per loop, so no drop comes down the same column
twice in a session.

**The trail is a ribbon, not a stroke.** It first shipped as a run of
round-capped lines, and that drew a ruled stroke: constant width, dead straight,
edges always in the same place. Water leaves a smear. So `rain_trail()` walks the
points the drop actually passed through (11 samples of its own wobble path, head
first, clipped to the last 68 px) and emits one small quad per step, its width
nearly constant (about 1.6–2.4 px, jittered ±15 %) and the alpha drying out as
`(1-t)**2` — plus a few segments dropped entirely past 45 % of the length,
because a drying trail breaks up. Widening it into a long taper instead made the
drop look like a **pen nib**.

Measured over all 600 frames: nothing leaves the canvas, and frame 599 runs into
frame 0 with no visible jump.

The strips are `<image-set delay="100" repeat="true">`: the engine has no
animation of its own, so 10 fps means 600 decodes and composites of a full
360×360 frame for one 60 s loop. That rate is a redraw budget, which is why it is
gated rather than throttled:

* the strips exist **only** in the normal groups — the `ambient-fullcolor` groups
  reference none of the frames, so the always-on display draws nothing of them;
* with the panel dark the foreground app is suspended, and the image-set stops
  with it;
* while another face or app is on screen this slot is not composed at all.

What is **not** measured is the cost in mA: the 3 fps and 10 fps strips were never
compared with `tools/battery-report.sh`. The 3 fps figure quoted in an earlier
version of `gen.py` was a motion judgement (a 5.5–9.9 px step per frame reads as
stepping), not a battery measurement. Nor is anything measured about the two
strips that are not on the dial: they cost 600 files of flash and nothing else,
because the XML references one set — but flash is not free, and nobody has timed
an install of 1 123 files against the old 523.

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
