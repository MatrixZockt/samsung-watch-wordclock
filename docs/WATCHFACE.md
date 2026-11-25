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

```sh
tools/watch-restore.sh        # after every watch reboot (finds the watch, relays sdb, re-applies)
tools/watch-apply.sh          # when sdb is already connected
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
