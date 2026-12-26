# Agent playbook — putting a custom watch face on this Gear S3

Written for whoever picks this up next (human or agent). Everything here was
verified on the actual watch, not inferred. If you follow section 4 in order and
read section 5 when something looks wrong, a new face takes about twenty
minutes. The long part is the art, not the install.

Device: **Samsung Gear S3 (SM-R800)**, combination/eng firmware, Tizen, stock
Samsung watch-face engine.

---

## 0. How to report back to the owner

They read the headings first and often only the headings, so:

* **Short and structured.** Headings, bullets, small tables. No walls of text.
* **Let the titles carry it.** A reader who skims only the headings must still
  know what was done, what is true now, and what is still missing.
* **Plain words.** Say what it means for the watch, not how it works inside.
* **Order:** what happened → what is true now → what they need to do.
* **Cut hard.** No process narration, no restating the question, no repeated
  status. One sentence per point.

---

## 1. Three commands

```sh
tools/watch-connect.sh      # find the watch, authorise sdb      (once per session)
tools/watch-apply.sh        # install the face                   (after every reboot)
sdb shell 'cat /sys/class/backlight/*/brightness'   # is the screen actually on?
```

`tools/watch-apply.sh` prints a line you can trust:

```
art_bind=1 xml_imgs=61 stale_prefix=0 icon=1230
```

* `art_bind=1` — the art is grafted into the slot's theme directory
* `xml_imgs` — how many images the installed XML references under that slot
* `stale_prefix=0` — **must be 0**; anything else means the XML points at a
  different theme directory and the face will be black (see 6.1)
* `icon` — the picker thumbnail is installed

---

## 2. Connecting

```sh
cp .env.example .env.local && $EDITOR .env.local    # your addresses, hotspot
tools/watch-connect.sh                              # discovery + sdb authorisation
sdb root on                                         # required for the install
```

The watch has Wi-Fi only (no USB data). `watch-connect.sh` finds the address by:
argument → pinned address → cached `.watch-ip` → phone ARP table by MAC →
subnet scan, then retries because the watch refuses the first handshake while
its screen is asleep. Wake the watch and accept the authorisation prompt on it
if asked; that prompt cannot be accepted remotely.

Nothing machine-specific belongs in this repo — addresses, hotspot credentials
and MACs live in `.env.local` (gitignored).

---

## 3. How the engine loads a face (the model that makes this easy)

Samsung's engine only renders **signed** face packages, so you cannot register
a new face id. Instead you **graft** your face into an existing slot, and from
then on it behaves exactly like a stock face: it appears in
Settings → Watch faces, it can be selected, and the stock face it replaced is
still in the list under the previous slot.

Two independent lookups have to agree, and this is the whole secret:

| what | where the engine looks |
|---|---|
| **layout** | `/opt/usr/apps/com.samsung.watchface/shared/data/watchlist/<pkg>/watchface.xml` — the *writable* copy |
| **images** | `/usr/apps/com.samsung.watchface/res/theme/<CODE>/…` — `res/theme/` + the prefix written inside the XML |
| thumbnail | `.../shared/res/watchlist/<pkg>/<pkg>.png` (bound) and the data-dir copy |
| preview description | `.../data/watchlist/<pkg>/<pkg>_result.xml` |
| selected face | vconf `file/private/com.samsung.watchface/watchface_name` |

`<pkg>` is the slot's package id and `<CODE>` is its art directory. They must
match, and **the image prefix inside the XML must be the art directory of the
slot you installed into** — not the slot you originally developed against.
That single mismatch cost an entire session and looks exactly like "the theme
did not apply".

`/opt/usr/apps/com.samsung.watchface` and
`/opt/usr/home/owner/apps_rw/com.samsung.watchface` are the same directory
(same inode); the engine logs the `apps_rw` spelling, which is why grepping for
your own `/opt/usr/apps` path can mislead you.

The current face occupies `com.samsung.watchface-galileo-u6` (art dir `U06`).
`galileo-r1` was left stock on purpose.

---

## 4. The install, step by step

All of this is `tools/face-install.device.sh`, executed on the watch
(`tools/watch-apply.sh` pushes it and runs it — `sdb shell` silently refuses
long inline commands, see 6.6).

```sh
W=/opt/usr/apps/com.samsung.watchface/shared/res/theme/WC      # staged art + xml
U=/opt/usr/apps/com.samsung.watchface/shared/data/watchlist/com.samsung.watchface-galileo-u6
RO="User::Pkg::com.samsung.watchface::RO"
SHARED="User::Pkg::com.samsung.watchface::SharedRO"
U6=com.samsung.watchface-galileo-u6
```

1. **Become privileged and open the staging dir**
   `echo -n "System::Privileged" > /proc/self/attr/current`
   `chsmack -a "User::Shell" $W $U` (put the labels back at the end)
2. **Graft the art into the slot's theme directory**
   Unmount any earlier bind, then
   `mount --bind $W /usr/apps/com.samsung.watchface/res/theme/U06`.
   Repeat binds stack — unmount in a loop, not once.
3. **Retarget the XML — both substitutions**
   ```sh
   sed "s|com.matrixzockt.wordclock|$U6|g; s|R01/|U06/|g" $W/watchface.xml > $W/watchface-$U6.xml
   ```
   The first rewrites the clock-type, the second rewrites the image prefix.
   Then copy it over the writable XML (`SharedRO`, `owner:system_share`).
4. **Picker thumbnail** — copy the dial render to `$U/$U6.png` (`SharedRO`) and
   bind it over the ROM copy that `watchlist.json`'s `iconpath` points at.
5. **Preview description** — `$U/${U6}_result.xml` from our own `_result.xml`
   (DisplayName, clock type). Without it the picker describes the stock face.
6. **Restore the slot(s) you are not using** — copy the ROM
   `shared/res/watchlist/<pkg>/watchface.xml` back so the stock face works.
7. **Labels back** to `$RO` on the art dir, `$SHARED` on the two data files.
   An unlabelled file is unreadable to the engine and fails silently.
8. **Select and reload**
   ```sh
   vconftool set -f -t string file/private/com.samsung.watchface/watchface_name $U6
   kill -KILL $(pidof watchface-loader); kill -KILL $(pidof w-home)
   ```
   `w-home` respawns itself and re-creates the loader in ~9 s.

---

## 5. Getting TRUE feedback (do this before claiming success)

Four independent signals. Use at least two, and never rely on a file hash alone.

### 5.1 Is the panel even on?

```sh
sdb shell 'cat /sys/class/backlight/*/brightness'     # 100 = lit, 0 = off
```

A dark photo proves nothing if this is 0, and a black dial with this at 100
means the engine is failing to render — two completely different problems.

### 5.2 What the loader decided (the best signal)

```sh
sdb shell 'dlogutil -d > /tmp/wf.log'
sdb shell 'grep -E "LoadWatchfaceResource|ResourceLocator|ShowPreview|OnAppTimeTick" /tmp/wf.log | tail -20'
```

Read it like this:

| log line | meaning |
|---|---|
| `ResourceLocator … mFilepath[.../watchface.xml]` | it resolved the face's XML — good |
| `LoadWatchfaceResource … load resource from …` | it is loading that file |
| `… filepath.empty[0]` | it could **not** resolve the face — wrong pkgid/slot |
| `ShowPreview … previewPath[.../pkg.png]` right after loading | it fell back to the **static preview image** because the live face failed: expect a frozen or black dial |
| `I/watchface-viewer … dummy mode!! ignored!!` | preview/dummy rendering, not your face |
| `E/watchface-loader … OnAppTimeTick(789) >` (empty message, ~1/s) | **noise — ignore it.** It is logged by a healthy face too. Measured on this watch: a black, broken face and a perfectly rendering face both emit it, so it tells you nothing |

Measure, do not guess: take a count, wait, take it again, and compare against
the pixels. `grep -c` growing proves only that the loader is alive.

Also useful: `grep -o "U06/[a-z_0-9]*\.png" /tmp/wf.log | sort -u | head` shows
which images it actually asked for — if those paths do not exist on the watch,
you have the prefix bug.

### 5.3 Are the bytes the ones you built?

```sh
sdb shell 'md5sum $W/bg.png'; md5sum wordclock/theme/out/com.matrixzockt.wordclock/bg.png
sdb shell 'stat -c "%y %x" $W/bg.png'     # mtime = pushed, atime = read by the loader
sdb shell 'ps -o lstart= -p $(pidof watchface-loader)'   # must be AFTER the push
```

A matching md5 proves the file is *there*. It does not prove the engine opened
it — that is what the log and the atime tell you.

### 5.4 A photo, last

The camera on the paired phone dies whenever `sdb` runs, so take the shot in a
command of its own (see `docs/WATCHFACE.md` for the adb snippet and crop). The
crop numbers depend on where the phone sits; check your own once.

---

## 6. Failure catalogue

Symptom first, because that is what you will have.

### 6.1 Black dial, files all present and hashes matching
**Cause:** the XML's image prefix does not match the art directory of the slot
(e.g. XML says `R01/…` while the art is bound at `U06`). Every image 404s and
the loader ends up on the preview fallback.
**Fix:** rewrite the prefix during install (`s|R01/|U06/|g`), verify
`stale_prefix=0`, then reload.

### 6.2 Black dial, `filepath.empty[0]` in the log
**Cause:** the selected `watchface_name` has no resolvable face XML — wrong
pkgid, or the data-dir copy for that slot is missing.
**Fix:** check the vconf value and that
`shared/data/watchlist/<pkg>/watchface.xml` exists and is labelled `SharedRO`.

### 6.3 Nothing renders at all, ever
**Cause:** grayscale PNGs. The decoder accepts only RGB (colour type 2) and
RGBA (6); ImageMagick writes grayscale for black-and-white art by default.
**Fix:** force it — `-define png:color-type=2` (opaque) / `=6` (with alpha) —
and check any asset with
`python3 -c "print(open('bg.png','rb').read(26)[25])"`.

### 6.4 The layout you edited is ignored
**Cause:** you edited/bound `shared/res/watchlist/...`. The engine reads
`shared/data/watchlist/...`. The engine also rewrites that data copy from ROM at
boot, so re-install after every reboot.

### 6.5 Installed, then the watchface service loops
**Cause:** a stale journal from a hard kill:
`/opt/dbspace/.clock_list_order.db-journal` makes `watchface-service` fail every
10 s (`g_error_free: assertion 'error != NULL'`), so it never hands the loader a
face.
**Fix:** `rm -f` it and restart the service.

### 6.6 `error: service name too long`, nothing runs
**Cause:** `sdb shell` has a command-length limit.
**Fix:** put the steps in a file (`tools/face-install.device.sh`), push it, run
it (`sh /opt/usr/media/face-install.device.sh`).

### 6.7 The screen stays black after a reload
**Cause:** darkness, not failure. Killing `w-home` can leave the panel off and
nothing you can send over `sdb` reliably wakes it. Check 5.1; if brightness is 0,
wake the watch by hand (tap it or raise your wrist) and re-check the log.

### 6.8 A debug page (AIRCOMMAND / PDA / BATT_LEVEL) covers the face
**Cause, fully traced:** `/usr/bin/atd-server`, the combination firmware's **factory
test daemon**. At every boot it puts the engineering clock into the idle slot
(`vconftool set db/wms/clocks_set_idle org.tizen.idle-clock-digital`, on the `/wms`
db) and starts `org.tizen.idle-clock-digital`, whose yellow/blue PDA page lands on
top of whatever is on the panel. That page is a **panel layer**: killing the app
does not take it off, and once it is drawn only a reboot clears it — which is why
the labels used to sit over the dial for the whole session.

**Permanent fix — one lever, `tools/eng-clock-off.sh off`:**

```sh
# /etc/systemd/system is a symlink to /opt/etc/systemd/system (rw, survives a reboot)
ln -sf /dev/null /etc/systemd/system/atd-server.service
ln -sf /dev/null /etc/systemd/system/atd-server-restart.path
ln -sf /dev/null /etc/systemd/system/atd-server-restart.service
systemctl daemon-reload && rm -f /run/.atd-server-restart
```

Measured across reboots, one lever at a time — the table is the whole story:

| levers in place at boot | result |
|---|---|
| none | provider flipped, page drawn, repair had to clean up |
| Smack exec revoke + data dir closed | **still flipped and drew** (the app was launched anyway, just not through `app_launcher`) |
| `atd-server` masked + both of those | clean: no flip, no page, repair silent |
| `atd-server` masked only, exec grant and data dir restored | **clean: no flip, no page, repair silent** |

So the mask is both necessary and sufficient; the Smack revoke and the data-dir chmod
were cut. Verify a clean boot with: `atd=0`, `clocks_set_idle` still
`com.samsung.watchface`, no engineering-clock process, and an empty repair log.

**Live-session halves (both in `face-install.device.sh`, both still worth keeping):**

```sh
vconftool set -f -t string db/wms/clocks_set_idle com.samsung.watchface
mount --bind /bin/true /usr/apps/org.tizen.idle-clock-digital/bin/idle-clock-digital
```

Killing the app alone is not enough and is actively harmful: the page is a
**stale panel layer** that survives the process (it survived `fg0` blank, a
backlight cycle, and a `display-manager` restart), and with the provider still
pointing at the neutered app, screen-off leaves a black watch that no tap, turn
or button wakes. Point the provider at the face *first*, then the app is only
noise. Kill by PID — `pidof idle-clock-digital` returns nothing because the task
name is truncated.

The layer clears only on a full `w-home` restart with the app neutered, so the
installer **always** reloads at least once, even when the face already looks
healthy.

### 6.9 Anything at all, after a reboot
Every bind is volatile and the firmware rewrites `db/wms/clocks_set_idle` back to
the engineering clock at boot, so a cold boot shows the stock dial and the debug
page (the vconf face selection does survive). Run
**`tools/watch-restore.sh`** — one command, no hotspot juggling: it finds the
watch in the phone's neighbour table, relays sdb through `adb forward` + `nc`,
and re-applies the face.

**Automatic:** `tools/watch-repair-timer.sh install` adds a user-systemd timer
(`~/.config/systemd/user/watch-face-repair.timer`) that runs
`tools/watch-repair.sh` **every 5 seconds** — that tick is what makes the gap
between a boot and the face coming back one apply (~20 s) instead of minutes. The
script exits in under a second when the face is healthy, takes a lock so a manual
run cannot stack on the timer's, and does nothing unless the watch is reachable
and unhealthy (no loader, wrong idle provider, or the engineering process back).
It needs the phone plugged into this PC — with the phone away, nothing repairs
itself.

**The weather loop starts itself at boot on retail Tizen 5.5.** The watch runs
a systemd user manager as `owner` (`user@5001`) from boot and loads services
from `~/.config/systemd/user` on writable `/opt`. `tools/wxswap-autostart.sh`
installs `wxd.service` there (runs `/opt/usr/media/wc/wxswapd.sh`, restarts on
failure); no root, no PC, no signature check. Verified 26 Dec: the service
started wxd, read the Samsung weather DB, and a touched DB logged
`change: wxswap` in ~2 s. **The PC keepalive timer stays removed on request**;
`tools/wxswap-keepalive.sh` is only for pushing changed scripts or restarting
the service by hand (`tools/watch-apply.sh` also calls it). On the watch,
`wxswapd.sh` is only a launcher for `bin/wxd` (inotify file-change wait, no
60 s polling; safety pass every hour). Custom TPKs still cannot install
(`Check certificate error [-12]`, sub-code `<-32>` — the VD distributor chain
is untrusted here and Tizen test certs expired in 2022), so the face stays
Samsung's stock engine and runs no code by itself. The old 4.0 engineering
watch had no user systemd; there the PC script or a manual start is still the
fallback.

**It must never fight a face you picked.** The rule the script encodes:

| selected face | what is on screen | action |
|---|---|---|
| word clock | drawing, idle clock is the face | nothing, silent |
| word clock | not drawing, or idle clock flipped | `quick` (9 s, measured), then `full` only if the face is still down |
| word clock | drawing, but the engineering process is back | **one** `quick` per watch boot, then silent until that boot is replaced |
| anything else | that face, nothing wrong | **nothing — your choice is kept** |
| anything else | the engineering page is up | `provider_only`: fix the idle provider, never the selection |

The full ~20 s reinstall is only ever used for the word clock's own selection and
only after a `quick` repair left the face itself down — because it is the only path
that writes the selection and the XML. It is capped at one per ten minutes, and a
run whose repair fails is not retried for a minute: three failed attempts under a
5-second timer is a repair that runs forever, and every attempt restarts home on
the watch.

**Why it never churns on a returning engineering process (measured 22 Nov):**
until `atd-server` is masked *and the watch has booted again*, the factory daemon
relaunches the neutered engineering clock about a minute after every home restart.
The old rule — a live engineering process means a full reinstall — then rewrote
the face and killed home every ~60 s (log: full repairs at 21:00:24, 21:01:46,
21:02:17). A repair cannot win that fight live; only the boot does. The script now
records the boot id it has already repaired for, does one `quick`, and says so in
the log. If a log line says *engineering process is back on boot …*, the watch
needs the reboot, not another repair.

Measured on the device: a boot-shaped state (loader not drawing, provider flipped)
is repaired in 9–12 s, and a healthy one exits in under a second. An unreachable or
not-yet-root watch is left alone rather than "repaired".

There is no way to *modify* the rootfs: `/` is `/dev/mapper/rootfs` mounted **ro**,
`mount -o remount,rw /` fails with *is write-protected* (dm-verity), and
`/usr/lib/systemd/system` is on it. But `/etc/systemd/system` is a **symlink to
`/opt/etc/systemd/system`** on the rw `/opt` partition, so a unit *can* be added or
masked persistently — that is how `atd-server` is disabled. Do not repeat the old
"nothing writable runs at boot" claim; check `/etc/systemd/system` first.

**The art does not need the bind any more.** The engine resolves image paths
relative to `res/theme/<CODE>/`, and a relative traversal into the persistent
tree works:

```xml
<image filepath="../../../../../../opt/usr/apps/com.samsung.watchface/shared/res/theme/WC/bg.png"/>
```

Verified on the device: with the bind unmounted and a marker image in a copy of
the theme dir, the marker rendered — so the images come from `/opt`, which
survives a reboot. An **absolute** `/opt/...` path is rejected (black face); the
six-level traversal is the one that works. `tools/face-install.device.sh` emits
that form now, and keeps the bind only as a fallback for anything else that
reads `res/theme/U06`.

### 6.10 The screen never sleeps, even with always-on off
Two causes. Check them in this order, because the first is free and the second is
ours.

**1. Is it on the charger?** `cat /sys/class/power_supply/battery/status` →
`Full`/`Charging` means the watch is on its dock, and a docked Gear S3 keeps the
display on by design. Off the dock the normal screen timeout applies.
`batt_status=Full` was the whole answer to the first "gyro doesn't turn the screen
off" report.

**2. Is the repair timer churning?** Every repair path kills `w-home`, and a fresh
home wakes the panel and restarts the screen-timeout countdown, so a timer that
repairs on every tick makes the watch look like it never sleeps. Measure, do not
guess:

```sh
grep -c repairing tmp/watch-repair.log        # more than one per few minutes is churn
tools/watch-repair-timer.sh remove            # pause it, then test wrist-down again
```

Measured on 22 Nov, while the engineering process kept returning: three full
reinstalls inside two minutes, and brightness dropped 100 → 70 and stayed at 70
(lit, dimmed) for the rest of that watch. That is a suggestion, not proof — pause
the timer and repeat the wrist-down test before blaming either the face or the
sensor. The repair no longer repeats itself in that state, so this should be quiet
now; check the log first.

**3. Still lit with the timer paused?** Then it is a watch setting — always-on
display, or the screen timeout under Settings → Display. Both are owner-side
settings; nothing in this repo changes them, and a grafted face cannot mark the
panel as always-on by itself.

### 6.11 The quick panel is blank, or half the new style

You skinned the panel (`tools/quickpanel-skin.sh on`) and it came up wrong. This
is the one place where a mistake shows in **system** UI rather than on the dial,
so the way out has to be immediate:

```sh
tools/quickpanel-skin.sh off
```

That is the whole reversal. Nothing was copied over the stock files to begin
with: the skin is a bind mount from `/opt/usr/media/quickpanel-skin` onto the
app's own resource directory, so `off` unmounts and the stock bytes are back.
It finds its mounts by their source, not by this checkout's notes, so it still
works if `tmp/quickpanel-skin.env` is gone — and it does not need the
touchscreen, which matters when the panel is the thing that broke.

If even `off` cannot reach the watch, **reboot it**: bind mounts do not survive
a boot, and neither the repair script nor the timer ever re-applies a skin. That
is the structural guarantee, not a backup copy someone has to remember to
restore.

After `on` or `off` the script restarts `w-home` to redraw the panel; as in 3.8
the panel can then stay dark until you touch the watch, so wake it before
judging the result.

The workflow, and the refusals that keep it boring:

```sh
tools/quickpanel-skin.sh find                 # read-only survey: where are the icons?
tools/quickpanel-skin.sh snapshot <dir>       # record names, md5, Smack label
tools/quickpanel-skin.sh seed                 # copy stock into quickpanel/skin/
$EDITOR quickpanel/skin/*.png                 # edit the copies, keep every name
tools/quickpanel-skin.sh on                   # try it
tools/quickpanel-skin.sh off                  # and back, in one command
```

* `on` refuses a skin whose file set differs from the snapshot, a subdirectory
  in the skin, or stock bytes that moved since the snapshot — those are exactly
  the cases that draw blank tiles.
* It stages under `/opt/usr/media`, labels every file with the **app's own**
  `chsmack` label (read from the stock file, not guessed), and re-reads the
  target after mounting: if the mount did not actually change the bytes, it
  unmounts itself and says so instead of leaving a half-styled panel.
* Repeating `on` does not stack mounts; a second `off` is a no-op.
* `find` reports `*.edj` files as well. If the panel's art turns out to be a
  compiled theme bundle rather than loose PNGs, per-file binds are out and this
  tool will refuse: a bundle would have to be replaced whole.

### 6.12 The face loaded, but the panel shows the old frame
`kill -KILL $(pidof w-home)` does not repaint the panel immediately: home and
its loader need ~10 s to come back and the panel keeps the last frame until
then, so a photo taken too early shows the previous screen (or the dead
engineering page). Wait for `pidof watchface-loader` and about three more
seconds before believing a photo.

### 6.13 The quick panel order "changes" and nothing moves

It was written, it read back correct, the watch was rebooted — and the panel
still showed the factory tiles, theater mode included. The files were right and
the app was never reading them.

**Where the order lives.** `com.samsung.windicator` keeps one file per slot in
`/opt/usr/apps/com.samsung.windicator/data/.pref/<sha1("<index>")>`, record
`u32 key_len | key | u32 type(1=string) | value`, keys plain `"0"`, `"1"`, … in
panel order. The `quick.setting.%d` string inside the binary belongs to the
*editor* app, not to this store — following it wastes an hour.

**Why writing it from sdb does nothing.** The app runs as uid 5001 with the
Smack label `User::Pkg::com.samsung.windicator`. A file created from an sdb
shell carries `User::Shell`, so the app cannot read it, silently loads
`res/quick_setting_default_items.xml` instead, and cannot save that factory list
either. Its own log is the tell, and it is the only tell — the UI just looks
unchanged:

```
E/CAPI_APPFW_APPLICATION_PREFERENCE: preference_set_string(3177) : key(6/theater_mode) error
E/CAPI_APPFW_APPLICATION_PREFERENCE: _preference_set_key(639) step(-21) failed(13 / Permission denied)
```

So a slot file needs three things, and any one of them missing means silence:
correct bytes, owner `5001:1051`, label `User::Pkg::com.samsung.windicator`.

```sh
tools/quickpanel-order.sh show                  # what the watch has now
tools/quickpanel-order.sh set brightness sound_mode do_not_disturb wifi \
    bt_headset power_saving_mode find_my_mobile good_night always_on_display
```

`set` backs the slots up to `/opt/usr/media/qp-pref-backup-<timestamp>`, clears
all sixteen slots, writes the list, fixes owner and label per file, restarts the
app (it is respawned in about a second) and then **fails loudly** if `dlogutil`
shows a single `preference_set_string … error` — that error is the old bug, so a
zero here is the proof the panel loaded the new order. A restart alone is not
enough: the app holds the list in memory.

Undo with `tools/quickpanel-order.sh restore <that backup dir>`. The files live
under `/opt`, so they also survive a reboot — which is why a reboot is a check,
not a fix.

**Layout is 4 × 2 = 8 tiles, one page, and there is no second page on this
firmware.** Measured in the binary, not assumed: the loader walks the slots in a
loop ending `cmp r4, #0x8 / bne loop`, so slots `0`–`7` are read and slot `8`
onwards is written, kept, and never looked at. Slot 7 is the second row's
right-hand tile; slots 4–7 are the second row. `tools/quickpanel-order.sh`
refuses more than eight for that reason. Samsung's "rotate the bezel for the next
quick panel" applies to later watches — the Gear S3 status panel is one page, and
paging with the bezel or a sideways swipe does nothing here.

**Not visible from the shell:** which tiles the panel actually paints. It builds
them on demand, so `dlogutil` shows only the few touched recently; the
`quick_settings/item/<name>` groups it does log are in the new order, and
`theater_mode` disappears from the log entirely. A swipe is still the last step.

---

## 7. Building the NEXT face

`wordclock/theme/gen.py` is the reference implementation — copy it and change
the artwork. Nothing else in the repo is face-specific.

**Canvas** 360×360. The dial is round: keep ink inside radius ~195 or the bezel
cuts it. `tools/fit-kanji.py` shows how to measure that instead of guessing.

**Three layers**, all composited by the engine:

| layer | keyed on | notes |
|---|---|---|
| `bg.png` | nothing | opaque RGB (colour type 2); everything static |
| `hour_00..11.png` | `hour0-11` | transparent RGBA, 12 files |
| `mins_00..59.png` | `minute` | transparent RGBA, 60 files |

**XML shape** (the only parts that matter):

```xml
<watchface>
  <metadata key="clock-type" value="<pkgid of the slot>"/>
  <metadata key="preview_time" value="10:10:00"/>
  <groups>
    <group name="bg" x="0" y="0" width="360" height="360">
      <part type="image" x="0" y="0" width="360" height="360">
        <image filepath="U06/bg.png"/>
      </part>
    </group>
    <group name="hour" …>
      <part type="image" …>
        <image><condition source="hour0-11">
          <range start_value="0" end_value="1">U06/hour_00.png</range>
          …
        </condition></image>
      </part>
    </group>
    <group name="minutes" …>
      <image><condition source="minute">
        <range start_value="0" end_value="1">U06/mins_00.png</range>
        …
      </condition></image>
    </group>
  </groups>
  <!-- repeat the same <groups> with type="ambient-fullcolor" for AOD -->
</watchface>
```

**Steps**

1. Render the art (any tool; ImageMagick/SVG in this repo).
2. Emit `watchface.xml` with the slot's pkgid and the art directory as prefix.
3. Choose a slot you do not care about — the full list is
   `/usr/apps/com.samsung.watchface/shared/res/watchlist.json` (12 entries, each
   with `pkgid`, `watchname`, `iconpath`, `watchviewtype`); its art dir is
   `res/theme/<CODE>`. Prefer a slot whose stock art you will not miss, and
   leave at least one stock face untouched so you can always switch back.
4. Stage the art at `/opt/usr/apps/com.samsung.watchface/shared/res/theme/WC`,
   push, label every file `User::Pkg::com.samsung.watchface::RO`.
5. Run `tools/watch-apply.sh` (edit `U6`/`U06` for your slot).
6. Verify with section 5 — log first, photo last.

**Rehearsing without the watch:** `magick bg.png hour_02.png -composite
mins_38.png -composite mock.png` gives you the exact 360×360 output for any
time before it ever touches hardware.

---

## 8. Checklist before you say "it's applied"

- [ ] `cat /sys/class/backlight/*/brightness` is not 0
- [ ] `stale_prefix=0`, `art_bind=1` from the installer
- [ ] the installed XML's `clock-type` equals the selected `watchface_name`
- [ ] `dlogutil` shows `load resource from …/watchface.xml`
- [ ] the log shows the loader reading **this slot's** image paths
      (`grep -o "U06/[a-z_0-9]*\.png" /tmp/wf.log | sort -u`)
- [ ] no `ShowPreview` fallback after that load (or you know why)
- [ ] `filepath.empty` does **not** appear
- [ ] `md5sum` on the device equals the local build
- [ ] the loader process started after the last push
- [ ] a photo shows the time you expect

---

## 9. What is *not* in this repo, and why

* **Patched vendor binaries** (`bc.so`, `bcf.so`, …) used to hide the factory
  weight/battery labels. They are modified Samsung firmware and are not
  redistributed here. If you want that cosmetic tweak, build your own and bind
  it over `/usr/lib/libbincfg-factory.so`; the face does not depend on it.
* **Firmware archives and Odin payloads** — multi-GB, and not needed to install
  a face.
* **Any machine-specific value** — addresses, hotspot credentials, MACs. They
  live in `.env.local` (gitignored); `.env.example` shows the shape.

## 10. Reversibility

Nothing here writes to the root filesystem: bind mounts, one vconf value, and
files under `/opt`. A reboot returns the watch to stock. `SAFETY.md` records the
original rules (no rootfs writes, no dm-verity changes, no irreversible steps
without asking).

To hand a slot back: unmount its theme directory, restore the ROM
`shared/res/watchlist/<pkg>/watchface.xml` into the data dir, and pick a stock
face in Settings → Watch faces.

The quick-panel skin follows the same rule and then some: its stock files are
never written, the skin only exists as a bind mount, `tools/quickpanel-skin.sh
off` unmounts it in one command, and a reboot does the same without being asked
(6.11).

The quick-panel **order** is the one piece of state that does not revert by
itself: it is a handful of files under `/opt`, so it survives a reboot by
design. `tools/quickpanel-order.sh` snapshots the slots to
`/opt/usr/media/qp-pref-backup-<timestamp>` before every write and
`quickpanel-order.sh restore <dir>` puts them back (6.13).

## 11. Custom apps (native TPK)

The watch has **no web runtime** — `wrt-*` packages are absent — so an app is a
native C/C++ TPK or nothing. The build side is solved and reproducible; the
install side is not yet proven.

### 11.1 Getting a toolchain that matches the watch

Tizen Studio's live package list no longer advertises 4.0 (`pkg_list_ubuntu-64`
starts at 6.0), and its package manager refuses to install the toolchain anyway
because it wants `python3.8`/`libncurses6` through sudo. The archives are still
on the mirror under `official/binary/`, so the pieces are fetched directly:

- `WEARABLE-4.0-NativeAppDevelopment` (meta) → `wearable-4.0-rs-device.core`
  (115 MB rootstrap) + `4.0-efl-tools`
- `cross-arm-gcc-4.9` (52 MB) → `tools/arm-linux-gnueabi-gcc-4.9`
- `NativeCLI` → `new-native-cli`, `new-common-cli`, `sbilib`, `tpklib`,
  `rpklib` (the `tizen` CLI itself, without which `tizen create` dies with
  `NoClassDefFoundError: org/tizen/nativecommon/...`)
- `tizen-core` for the native toolchain definitions

Every one of those archives keeps its payload under `data/`, so unpacking is
`unzip -d x && cp -a x/data/. ~/tizen-studio/`. `tmp/sdk/resolve.py` walks the
`Install-dependency` lines of the meta packages; the dependency names carry a
`[ubuntu-64]` suffix that has to be stripped before lookup.

The `tizen` CLI needs the SDK's own JDK 8, not the system's 17:
`export JAVA_HOME=~/tizen-studio/jdk`.

### 11.2 Building

`tools/watch-app-build.sh <app-dir>` compiles and links. Three things that are
easy to get wrong:

- **`--sysroot=<rootstrap>`** is mandatory. Without it gcc chases the build
  host's baked-in paths (`/root/.dibs/...`) and dies on `Permission denied`.
- **soft-float**, `-mfloat-abi=softfp`. `readelf -h` on any of the watch's own
  binaries says `soft-float ABI`; the rootstrap only ships `gnu/stubs-soft.h`,
  so a hard-float build cannot even compile.
- **pkg-config needs stubs.** `elementary.pc` requires `ecore-wayland`,
  `ecore-drm`, `eeze`, `emotion` … none of which the 4.0 wearable rootstrap
  ships a `.pc` for, so pkg-config refuses the whole query. `tools/tizen-pc/`
  holds empty stubs with a high version to satisfy the constraints, and
  `libefl`/`libemotion` are dropped from `-l` because those libraries are not
  present (only their symbols inside `libelementary`).

### 11.3 Packaging and installing (verified)

`tizen package -t tpk` fails in this hand-built SDK with *"Cannot find build
information. build.info file does not exist"* even when `build.info` is written,
and `tizen build-native` fails earlier with *"Can not get the toolchain id"*
(that mapping lives in a platform `build/` directory the archived packages do
not deliver). Signing through Tizen's own library works (section 12), so a TPK
is produced with `tools/tpk-sign.sh` and installed with
`tools/watch-app-install.sh`; `pkgcmd -l` shows `org.matrix.wx` on the device.
Do not report a custom app as installed until that line appears.

A package installed by root lands in `/opt/usr/globalapps/<pkgid>` and runs as
the `owner` user, not `app`. That difference matters for privilege-gated APIs —
see section 13.3.

### 11.4 The app catalog (`docs/WATCH-APPS.md`)

Apps live under `watch-apps/<name>/`, each with `tizen-manifest.xml`, `build.conf`
(`BIN=`, `PKGS=`, optional `WIDGET_BIN=`), `src/`, `res/` and its own
`make-icon.py`. `tools/watch-app-catalog.sh` lists them and does
`--build NAME` / `--install NAME`; `--samples` lists the wearable templates that
come with the SDK. Samsung's stock apps cannot be installed this way — they are
signed by Samsung and part of the firmware — so "a pool of ready apps" means the
SDK's sample templates plus what is built here.

Two API facts cost time here and belong in every music/audio app on this
firmware: the 4.0 media player CAPI is `player_*` (`player_create`,
`player_prepare_async`, `player_get_play_position`); the `media_player_*` names in
current Tizen docs are 5.5 and do not exist in this rootstrap. And the player must
never be driven from inside its own callbacks — a completed-track callback
schedules the next track with `ecore_idler`, it does not set a URI there.

For **controlling** a phone instead of playing, use the media-controller client
(`capi-media-controller`, `mc_client_*`). Two of its exported functions are
mobile API that builds and links on wearable and then kills the process when
called: `mc_client_set_*_updated_cb` and `mc_client_send_playback_action_cmd`.
Use `mc_client_set_*_update_cb` and `mc_client_send_playback_state_command`
(the latter carries `NEXT_FILE` / `PREV_FILE`, so next/prev work too). Details in
`docs/WATCH-APPS.md`, Music section.

**File access is Smack, not Unix.** An app installed as a globalapp runs as
`User::Pkg::<pkgid>` and is denied `User::App::Shared`, which is the label on
`/opt/usr/media` and everything in it: `opendir` fails with `Permission denied`
despite `mediastorage` in the manifest, and writing the `rwxat` rule the stock
apps have into `/sys/fs/smackfs/load2` does not change it. Files you create from
the root shell carry `User::Shell` and are denied the same way — including a
folder created inside the app's own data directory. So anything the app must
read is copied there and labelled with `chsmack -a User::Pkg::<pkgid>`, folder
and file both. The Music app's `now.txt` (written by the app) and `cmd.txt`
(written by the root shell to drive the app) are the worked examples: the file
the shell creates is unreadable until it is relabelled.

`fb0` is a hardware-overlay plane and reads back empty, so there is no screenshot
to check; write milestones to a file in the app's data directory instead
(`loc.txt`, `mu.txt`) and read those back over sdb.

The pieces: `tools/watch-app-build.sh`, `tools/tpk-sign.sh`,
`tools/watch-app-install.sh` (push + `pkgcmd -i` + `pkgcmd -l` check) and
`tools/wx-place.sh` (manual location override, see 13.3).

### 11.4 What the platform does and does not expose

- `libcapi-media-controller` is present, and one server is listed on the watch
  that is clearly the phone side: `com.samsung.w-music-player.music-control-
  service`, registered by the stock Bluetooth bridge. It is listed even with no
  Bluetooth link, reporting `MC_SERVER_STATE_NONE`, no metadata, and commands
  that return `rc=0` with no visible effect on the phone. What has **not** been
  observed is the live path: whether that server carries the phone's track and
  forwards commands once the link is up. That needs a paired watch, which needs
  taps (see the Bluetooth section below).
- `sap.h` is absent, so Samsung's accessory protocol cannot be spoken directly;
  the media-controller server above is the supported way in.
- Samsung Health is not a TPK and cannot be added; steps and heart rate are
  readable through the sensor APIs instead.

### Wake sources: what can and cannot turn the screen on

Measured on this SM-R800 (eng firmware `FT40_R800XXU1ARI2`), because "tap to wake"
comes up and the answer is not a setting:

| wake source | works | evidence |
| --- | --- | --- |
| power key | yes | `KEY_POWER` events in dlog, `PowerKeyLCDOff` on deviced |
| bezel rotation | yes | `db/setting/wakeup_by_bezel_enable` = True, read by `deviced` |
| wrist raise | yes | `db/wms/wakeup_by_gesture_enable` = True; `deviced`: *"skip platform lcd off by gesture"* |
| **tap on the screen** | **no** | the touch controller is powered down in sleep |

The touch panel is the reason. When the panel sleeps, `deviced` puts the
touchscreen into `disable`:

```
/sys/class/sec/tsp/mode          -> disable      (read-only: writes fail rc=1)
/sys/class/sec/tsp/all_touch_count -> 0          (counter resets with the panel)
```

There is no userspace knob that keeps it scanning: `StayTouchScreenOff(0)` and
`CustomLCDOn(1)` on `org.tizen.system.deviced.display` are accepted but change
nothing, and `changestate("LCD_ON")` returns `-22` (invalid argument). The kernel
driver refuses commands outright while the panel is off — writing `tsp/cmd`
gives `store_cmd: TSP is not enabled.` and `#test:FAIL` in `tsp/cmd_result` — so
even a low-power scan mode cannot be armed by hand. A tap therefore produces no
input event at all while the screen is off: nothing for a daemon to wake on.

Always-on display would be the one mode where the panel keeps scanning
(`/sys/class/sec/tsp/aod_touch_count` exists for exactly that), but it does not
engage here: `vconftool set -f -t bool db/starter/always_on_display 1` is stored
yet `starter` still logs `LCD OFF as reserved app[(null)] aod mode[0]`, because
AOD is requested through `org.tizen.idled.AOD.RequestMode` by the reserved
face/idle app, and this watch's idle clock was replaced (section on the eng idle
clock, `docs/WATCHFACE.md`). The setting was left at its original `False`.

### Bluetooth: the link a remote depends on

A phone remote is only as good as the Bluetooth link, and on this watch that link
is currently **absent**: `hcitool con` prints an empty `Connections:` list, and
`/var/lib/bluetooth/18:54:CF:93:0A:6B/` holds only `settings` — no `info` file for
any device, i.e. the re-flashed watch has no paired phone at the BT level even
though the phone still shows an old bond. That is why a media-controller server
is listed but reports `MC_SERVER_STATE_NONE`.

What that means in practice:

- The adapter itself is fine (`hciconfig hci0` → `UP RUNNING`), so this is a
  pairing problem, not a radio problem.
- **Pairing no longer needs a human on the watch.** `org.matrix.bt` (see
  `docs/WATCH-APPS.md`) scans, bonds and unpairs from the watch, and the bond was
  proved end to end against a laptop: the watch answered `BONDED … connected=1`
  while the peer logged `Paired: yes`, and the bond was still there after a
  reboot. Only the **far** end still needs a confirmation tap.
- Once the link is up, the same app starts showing the phone's track with no
  code change, and commands reach the phone.

### Bluetooth power chain (four pieces, each silently breaks the next)

`tools/bt-power.sh` repairs and prints all four; `tools/bt-power.sh status` only
reports. What to check, in order, when every app reports Bluetooth OFF:

1. **rfkill** — `rfkill list` says `bcm43xx Bluetooth: Soft blocked: yes`, and
   then `/sys/class/bluetooth` is empty: no `hci0` exists at all.
2. **the hci attach** — `/usr/etc/bluetooth/bt-dev-start.sh` (rfkill unblock,
   `setbd`, `btattach -B /dev/ttySAC5 -P bcm`) is a systemd oneshot with
   `RemainAfterExit=yes`, so after a boot where it failed it never runs again by
   itself.
3. **bluetoothd** — nothing on this firmware starts it separately; it appears
   when bt-service powers the adapter.
4. **bt-service** — reads the vconf key `db/bluetooth/status` at startup and
   **exits immediately (status 0)** if it reads "not enabled", after writing 0
   back into that same key. The key must be an **Int32 1**: as a Boolean or as
   the string `"1"` it reads as false and the whole stack stays down.
   `vconftool set -t int db/bluetooth/status 1 -f` is the write.

**Never `systemctl restart bluetooth-hci-device.service`.** Its `ExecStop`
(`bt-dev-end.sh`) soft-blocks the radio again, so the restart leaves you worse
than before and bt-service then exits over the missing adapter. Build the chain
by hand instead, which is what `tools/bt-power.sh` does.

**`hciconfig hci0 reset` is not free.** It drops the UART-attached Broadcom chip
and leaves it soft-blocked with no `hci0`; nothing short of re-attaching the chip
brings it back, and a stale *LE* link is not worth that. Clear stale links with
the adapter's own power cycle or by rebooting instead.

After a repair the whole chain comes up on its own at boot, verified twice:
`db/bluetooth/status = 1 (Int32)`, `rfkill` unblocked, `hci0` `UP RUNNING PSCAN
ISCAN`, bluetoothd and bt-service running, and the CAPI answering `adapter
state=ON`, `visible 1 (discoverable)`.

### Sound: the ringer switch outranks every app

The rule this watch runs by is that **vibrate or silent means no sound from any
app**, so the enforcement is not left to each app. The switch lives in vconf:

```
db/setting/sound/sound_on      False -> vibrate or silent, no sound allowed
db/setting/sound/vibration_on  False -> silent (no buzz either)
```

(`dev/setting/sound/*`, found by pulling `/usr/apps/com.samsung.clocksetting/bin/
setting-sound` and reading its vconf keys — the obvious guesses
`db/setting/sound` / `db/sound/system` do not exist. There is no `vconf.h` in the
rootstrap, so an app that needs the value looks up `vconf_get_bool` in
`libvconf.so.0` with `dlopen`; that is what Clock does.)

Enforcement is at the sink, because Tizen lets a media/alarm stream play over the
ringer's vibrate setting:

```
pactl set-sink-mute alsa_output.hw_0_0 1     # silences every stream, every app
pactl set-sink-mute alsa_output.hw_0_0 0
pactl list sinks | grep Mute:                # busybox grep: no \s in patterns
```

`pactl` works as root against `/var/run/pulse/native`; as `owner` it connects but
**cannot** mute a sink, so the guard has to be root. `tools/sound-guard.sh`
installs and supervises it (`tools/sound-guard.device.sh` is the daemon);
`docs/WATCH-APPS.md` has the behaviour and the measurement.

### systemd on this firmware: the allow-list nobody mentions

A custom unit in `/etc/systemd/system` loads as **`denied`**, whatever its
contents, owner, mode (644) or Smack label — `ExecStart=/bin/sh -c "sleep 40"` is
refused the same way, and `journalctl -u` stays empty, so there is no error to
read. The cause is `/etc/systemd/system.d/allowed-units`: 302 unit names, on the
read-only root, that systemd 231 (`+SMACK`) will load. Nothing else is eligible.

What does work:

- `/etc/systemd/system` is a symlink to `/opt/etc/systemd/system` (rw, persistent),
  so **files can be created** there.
- A unit whose **name** is in the allow-list and whose file is absent from
  `/lib/systemd/system` is loaded normally. `systemctl cat` reads it, `enable`
  creates the `multi-user.target.wants` link, `start` runs it.
- Masks (`ln -sf /dev/null …`) are unaffected by the list, which is why masking
  `atd-server` works.
- `mount -o remount,rw /` still fails (*write-protected*, dm-verity), so the list
  itself cannot be extended.

Find an allowed-but-absent name with:

```sh
for u in $(cat /etc/systemd/system.d/allowed-units); do
  case "$u" in *.service) [ -e "/lib/systemd/system/$u" ] || echo "$u";; esac
done
```

The sound guard uses `esim-server.service` because an SM-R800 is Bluetooth-only
and can never need an eSIM daemon; pick another unused name rather than inventing
one, and say so in the unit's `Description` so the next person is not mystified.

The word clock's weather loop is the same trick (`tools/wxswap-install.device.sh`
picks an allowed-but-unused name and records it in `/opt/usr/media/wc/.unit`). It
was installed as `wxswap.service` + `wxswap.timer` first, and that pair never
ran: `enable` and `start` both answered normally and the dial still sat on one
strip for days. When a unit "starts" and nothing in its log moves, check
`systemctl is-active` against the allow-list before debugging the script — and
never trust `is-enabled` as evidence that anything executes.


### An alarm launch sends a burst of back keys

When the system alarm server launches an app, the firmware delivers **several**
`XF86Back` key events to the new window, about 350 ms apart, as the screen comes
on — enough to close the app before the user sees it. Timestamps from the Clock
log:

```
08:36:03.865 ignoring launch key burst (since_ring=… gap=…)
08:36:04.239 key 'XF86Back'  08:36:04.583 key 'XF86Back'  08:36:04.878 key 'XF86Back'
```

A single later press (22 s into a ring, in the measured run) is a human and should
count. So an alarm-style screen should ignore a key that arrives less than ~6 s
after it opened *or* less than 1.5 s after the previous key, and honour the rest.

### A drawn UI can be completely deaf to touch — and look fine

Three independent things have to be right before a tap reaches an app, and only
the first one is obvious. All three were wrong in the Clock app's first build,
which is why it only answered `data/cmd.txt`.

1. **Objects must be in a chain the event can travel.** `evas_object_*_add(
   evas_object_evas_get(win))` leaves the object *unparented*: it is on the
   canvas, above the window, and an event delivered to it stops there — pointer
   events only travel **up the parent chain**. A full-screen background rectangle
   drawn that way swallows every tap on the screen. `evas_object_pass_events_set
   (o, EINA_TRUE)` on all decoration is the fix.
2. **The handler must be on something that is in the chain.** `elm_win` is a
   smart object whose members pass events, so `evas_object_event_callback_add
   (win, EVAS_CALLBACK_MOUSE_DOWN, …)` never fires. Put a plain full-screen
   rectangle at the bottom of the scene and hang the callback on *that*.
3. **The app must be awake.** While the panel is dark the system suspends the
   foreground app (`AUL_SUSPEND` in dlog); taps and its own timer both stop. Wake
   it with `tools/wake-watch.sh`, which arms a system alarm a few seconds out.

`tools/touch-tap.sh` was built to test this from the outside, and the honest
result is that it does **not** work on this firmware: a `uinput` digitizer is
picked up by udev (`ID_INPUT_TOUCHSCREEN=1`), by the gesture module
(`e_mod_gesture_device: … is touch device: add list`) and by `amd_input`, but
enlightenment's evas input enumerates devices at startup, so it never routes
from a hot-added one. Nothing arrives at the app. What does work is inside the
app: `probeall` (below) feeds `evas_event_feed_mouse_*` at each button centre,
which is the same hit-test and the same propagation a finger takes.

`probeall` also prints each control's rectangle, and `tools/clock-layout.py`
checks those against the 360 px glass — the panel is a circle, so a rectangle
that fits at the vertical middle is clipped at the top edge.

### sdb-written files and SMACK: the queue that never gets read

A file pushed with `sdb push` (or written by `sdb shell`) is labelled
`User::Shell`. An app runs as `User::Pkg::<appid>` and **cannot read it** — no
error is raised anywhere, the app simply never sees the file. `ls -Z` in the data
dir shows it, and `chsmack -a User::Pkg::<appid> <file>` fixes it. That is the
whole content of `tools/clock-cmd.sh`.

## 12. Signing and installing a TPK on this SM-R800

The install chain works end to end now; the traps are all in the signature
checks, which report a single `Check certificate error [-12]` and hide the
reason. Read the sub-code, it is the whole diagnosis:

| sub-code | message | what it really means |
|---|---|---|
| `<-1>` | Invalid format of signature file | the XMLDSig was mangled (e.g. hand-inserted certs); only Tizen's own writer produces a parseable one |
| `<-3>` | Invalid certificate chain | the chain does not reach a root in `/usr/share/ca-certificates/tizen` — the usual cause of failure |
| `<-5>` | An unsigned file was found | a file in the zip is not covered by the signatures, e.g. the `.sign/` copy Tizen's signer writes |
| `<-12>` | (no message) | pkgmgr's outer wrapper; always look at the sub-code above |
| `<-35>` | Unknown error | `fingerprint_list.xsd` missing from the shadowed fingerprint dir |

Rules that are not obvious from the docs:

- **Both** signatures are mandatory: `author-signature.xml` and `signature1.xml`.
  Missing either is `Author or distribuor signature is missing` before any crypto.
- The author root must be in the `tizen-developer` domain; the distributor root
  must **not** be. `author-signature.xml's root certificate isn't in tizen
  developer domain` / `distributor signautre root certificate shouldn't be in
  tizen developer domain`.
- The domain list alone is not enough: the root certificate itself must be
  present in the CA store, or chain building fails with `<-3>`.
- Samsung's Certificate Extension distributor certificate for VD devices roots
  at `VD DEVELOPER Public Root Class`, which this eng firmware does not ship, so
  it cannot be used here no matter how correctly it is signed. The Tizen test
  distributor keystores in the SDK are password-protected by Tizen.

**Which author certificate.** The Samsung keystore exported by Certificate
Extension (`~/SamsungCertificate/tizen_watch`) can no longer be opened: its
password was never recorded and no candidate matches the PKCS#12 MAC, so nothing
can be signed with it any more. pkgmgr identifies a package by its **author
certificate**, not by its name, so an update signed with a different one is
refused with `Check certificate error [-12]` and
`Package with the same id and different certificate has been already installed`.

The keystore now used is `tmp/certs/author.p12` (password in
`tmp/certs/password`, both gitignored): leaf `CN=matrix` issued by Tizen
Developers CA, rooted in *Tizen Developers Root Class*, which this firmware
trusts. That the root is really trusted was proved without touching the installed
apps, by signing a throwaway package id (`org.matrix.mutest`) and installing it —
it landed with `val[ok]`.

The consequence for the first install with this key: the package already on the
watch carries the old certificate, so `pkgcmd -u -n org.matrix.mu` must come
before the new TPK is installed. `tools/tpk-sign.sh` picks `tmp/certs`
automatically when `TIZEN_CERT_DIR` is unset, and reads the password from
`tmp/certs/password` when `TIZEN_CERT_PASSWORD` is unset.

**A refused install still exits 0.** `pkgcmd` reports failure only in its text
(`key[error] val[-12]`, `Package with the same id and different certificate has
been already installed`, `key[end] val[fail]`) and returns success to the shell,
so a script that checks `$?` — or worse, `$?` after a pipe into `tr`, which is
tr's status — prints "installed" for a package that never changed. Check the
binary, not the exit code:

```
md5sum watch-apps/clock/bin/clapp
sdb shell md5sum /opt/usr/globalapps/org.matrix.clock/bin/clapp
```

Crossing an author-key change without losing state: copy the app's data out,
uninstall, install, copy it back and relabel it.

```
sdb shell 'cp -a /opt/usr/apps/org.matrix.clock/data /opt/usr/media/bak-clock'
sdb shell 'pkgcmd -u -n org.matrix.clock'
tools/watch-app-install.sh watch-apps/clock/org.matrix.clock-1.0.0-arm.tpk
sdb shell 'cp -a /opt/usr/media/bak-clock/* /opt/usr/apps/org.matrix.clock/data/'
sdb shell 'chsmack -a User::Pkg::org.matrix.clock /opt/usr/apps/org.matrix.clock/data/*'
```

**Keeping the panel on for a check.** `tools/wake-watch.sh` arms a system alarm,
but it does not always light the panel, and once the screen goes dark the system
*terminates* the foreground app a few seconds later (`terminate` in the app's
log, then every queued command sits unread — `pidof` comes back empty). Writing
the backlight from the root shell and relaunching works at once, and can be held
for as long as a check needs:

```
sdb shell 'nohup setsid sh -c "while true; do echo 100 > /sys/class/backlight/s6e36w3x01-bl/brightness; sleep 1; done" >/dev/null 2>&1 &'
sdb shell 'app_launcher -s org.matrix.clock'
```

Stop it afterwards — match the loop with a bracketed pattern so the command line
doing the killing is not itself a match:

```
sdb shell 'ps -ef | grep "[w]hile true" | awk "{print \$2}" | xargs -r kill'
```

How we install, then:

```
tools/watch-app-build.sh watch-apps/weather
tools/tpk-sign.sh watch-apps/weather watch-apps/weather/org.matrix.wx-1.1.0-arm.tpk
tools/watch-app-install.sh watch-apps/weather/org.matrix.wx-1.1.0-arm.tpk
```

- `tools/tpk-sign.sh` drives Tizen's own `NativeSigner` (`tools/signer/SignTpk.java`)
  with a profile XML. `tizen package` cannot do this on a hand-built SDK
  (`build.info file does not exist`, `Can not get the toolchain id`); the library
  has no such requirement. `TPK.signing()` takes
  `(pkg, pkg, scratchDir, profilesXml, profileName)` — the fifth argument is the
  profile *name*, not a password.
- The keystore password comes from `TIZEN_CERT_PASSWORD`, else from
  `tmp/certs/password`; it is written to a 0600 profile under `tmp/` and removed
  on exit.
- `tools/watch-trust.sh` mints a local root + distributor leaf and shadow-mounts
  them into `/usr/share/ca-certificates/tizen` and `.../fingerprint` (see the
  script header for the exact mounts and how to undo). Re-run after a reboot.
  `tools/watch-app-install.sh` calls it automatically.
- Launch with `app_launcher -s org.matrix.wx`; `-r` resumes. The app's data
  directory holds `place.txt` (the location it resolved).

### Weather app: why it showed "no data"

`curl_easy_perform` returned `rc=60 SSL certificate problem: unable to get local
issuer certificate`. The device CA bundle (`/opt/share/cert-svc/ca-certificate.crt`)
is from 2018 and has no `ISRG Root X1`, while Open-Meteo is served by Let's
Encrypt — so the app carries its own bundle in `res/ca-bundle.pem` and points
`CURLOPT_CAINFO` at it. Do not "fix" this by disabling verification.

The app writes one diagnostic line to its data dir, `last.txt`
(`ok http=200 3.1C code=1`, or `fetch rc=60 http=0 err=...`), which is the only
way to see the fetch result without looking at the watch screen.

### Weather app v1.1: leaving it, the real place, and the widget

**Getting out.** The first native build was a dead end on the watch: it covered
the whole screen and nothing left it. A wearable has one hardware button and the
window must grab it (`evas_object_key_grab` on `XF86Back` and `Escape`) and call
`ui_app_exit()`; `delete,request` and an on-screen `×` cover the rest. The grab
is silent, so it logs `keygrab back=1 esc=1` to `loc.txt` — `last.txt` gets
overwritten by the fetch a second later, which is why the first version's
`back key grab refused` line could never be seen. `ui_app_exit()` is the only
exit path — never `exit()`.

**The real place.** `location_manager_start()` answers `rc=-13` (EACCES) for this
build: the author certificate is a public-level one, and the `location`
privilege is a partner/platform privilege on this firmware. Raising the author
level is not an option here. So `wx.c` resolves the place in this order, logging
every attempt to `loc.txt`:

1. `location_manager_get_last_location()` / `get_position()` — works while some
   other component holds a fix;
2. the platform's stored fix, read straight from vconf
   (`memory/location/last/gps|wps/Latitude|Longitude|Timestamp`), which needs no
   privilege. `libvconf.so.0` exists only on the device, so it is `dlopen`ed and
   a missing library simply means "no stored fix";
3. a Wi-Fi scan resolved by BeaconDB (`api.beacondb.net/v1/geolocate`), which
   needs only the **public** privileges `network.get`/`network.set` — a scan is
   public level where the location service is not, so this is the only path to a
   real fix on this certificate. It is free and key-less. In Germany the APs are
   mostly unknown to their database, where the POST returns HTTP 404 ("no
   location could be estimated") and the next fallback runs;
4. `place.txt` in the app data dir (GPS or a manual override, via
   `tools/wx-place.sh 52.5200 13.4050 Berlin`);
5. ip-api, last resort and deliberately **not** cached — an IP answer is only
   true for the network it came from, and caching it pinned the app to one place.

The device Settings switch must also be on, or every source reports nothing:
`vconftool get db/location/setting/GpsEnabled` and `NetworkEnabled`.

**The widget.** `widget-application` in `tizen-manifest.xml`, `exec="wxwid"`: a
second binary built from `widget/`, sharing `src/wxcore.h` and `src/wxdraw.h`.
It is not a face and never joins the face list; the watch's widget viewer (swipe
from the face) draws it, and the face list is untouched.

A widget instance must never block or grab input, so it draws `cache.txt` (the
last fetch the app wrote) immediately and only then starts a thread if that
cache is older than 30 minutes. `update-period="0"` means the framework never
wakes it on a timer.

Trap: the widget is a **different app id**, so its own `app_get_data_path()`
points at its own data dir and `cache.txt` is not there — the widget then shows
its placeholder forever while the app looks fine. `wxc_dir()` in `wxcore.h`
resolves the UI app's dir as a sibling of its own (`<root>/org.matrix.wx/data`),
which covers both `/opt/usr/apps` and `/opt/usr/globalapps`.

**Icons.** Both binaries draw the icons themselves (`wxdraw.h`, Evas polygons
and rectangles) — one code path for the app's 104 px hero and the widget's small
line, sharp on the OLED, no second asset. The package icon `res/wx.png` is
generated by `watch-apps/weather/make-icon.py` (standard library only — this
machine has no Pillow) and must keep a transparent background: the launcher
masks icons to a circle, and the earlier opaque black square rendered as a
black blob. Keep the rays to the three upper ones: side rays sit level with the
sun's middle and read as detached orange dashes.

### Why the watch had no data at all (and the DNS fix)

Symptom: the app shows "no data", `last.txt` reads
`no place: no fix from GPS, place.txt or ip-api`, and **every** hostname on the
watch fails, not just ours. Cause is in `/opt/usr/data/network/connman.log`:

```
dnsp:create_server_sec() Adding DNS server 2a01:599:609:4829::43
dnsp:request_timeout() id 0x4bf3
```

The phone's hotspot hands the watch **only IPv6 (RDNSS) DNS servers**, and those
time out; no IPv4 nameserver is ever configured, so connman's resolver at
127.0.0.1:53 has no working upstream. The PC on the same hotspot gets IPv4 DNS
(the gateway) and works — which makes the watch look like the broken party when
it is the only one being handed IPv6-only DNS.

Fix, applied and verified on the device:

1. `/var/lib/connman/<service>/settings`: `IPv6.method=off` for this hotspot, so
   the dead IPv6 resolvers are not the service's only nameservers.
2. `/etc` is read-only, so append `FallbackNameservers = <your-hotspot-gateway>,1.1.1.1`
   to a copy of `/etc/connman/main.conf` under `/opt/usr/media` and bind-mount it
   over the original (same pattern as `tools/watch-trust.sh`).
3. `systemctl restart connman`.

`tools/watch-dns.sh` reapplies both and is needed after a reboot, because bind
mounts do not survive one. Verified by `last.txt` = `ok http=200 ...` with
`/opt/etc/resolv.conf` back to the normal `nameserver 127.0.0.1`.

Gotcha that cost time: after the connman restart `sdb` accepted TCP on 26101 and
closed it immediately (`transport.c readx FD(8) disconnected`) until the watch
screen was woken; a port probe succeeding is not the same as sdb being usable.

### Pairing the watch to a phone, and what "connected" really means

The watch pairs with a phone in two layers, and only the first one is Bluetooth:

1. **The BT bond.** Made from the watch with `tools/bt-cli.sh bond <phone-addr>`
   (`btcl` -> `bt_adapter_bond`). Android answers the pairing request itself, so
   this succeeds in about 6 s **only if the phone is unlocked**; on the lock
   screen the request sits unanswered and the tool reports
   `no bond after 60s -- the phone did not confirm`. The phone's own address is
   readable over USB: `settings get secure bluetooth_address`.
2. **SAP**, the Samsung Accessory Protocol link that actually carries data
   (notifications, music, weather, watch faces). `sapd` runs on the watch and the
   phone side is the Gear plugin (`com.samsung.android.geargplugin`) plus
   `com.samsung.android.app.watchmanager`. Watch-side evidence is in
   `/var/log/dlog/main`: `WECONN ... Phone <-- Gear : [SAP_PDU_CMD_GENERIC]` means
   the link is live, `__service_connection_terminated_cb` means it died, and
   `W_INDICATOR ... sap connected : 1|0` reports its state.

Findings that cost time:

* A **BT bond alone delivers nothing**. Until SAP is up the watch shows the phone
  as paired while no notification, track or weather item arrives.
* SAP **will not re-establish while the watch screen is asleep**. Wake it first
  (`tools/wake-watch.sh 300`), then use the Wearable app's drawer -> `Connect`.
* After a watch **reboot**, SAP comes back on its own (verified: PDUs flowing
  372 s after boot), but the local `sdb` server must be restarted or every
  `sdb connect` fails although port 26101 is open and ping succeeds:
  `sdb kill-server; sdb start-server; sdb connect <watch-ip>:26101`.
* The watch's Wi-Fi needs ~60 s after a reboot before it answers ping; the BT
  link is up long before that.
* `com.grafizum.lucid` (the translation app on the test S22+) repeatedly takes
  foreground and eats `input tap`, which makes coordinate-based UI automation
  land in the wrong app. Use `tools/phone-tap.sh <label>` (resolves the label to
  its current bounds) and suspend that package with
  `pm disable-user --user 0 com.grafizum.lucid` while driving the phone, then
  `pm enable` it again.

Notifications are forwarded by the Gear plugin's `Notification4G_GO` listener. It
logs `NotificationListener.onNotificationPosted-Socket is not available` when the
watch-side forwarding socket is not open, and nothing reaches the watch: the
system store (`sqlite3 /opt/dbspace/.notification.db "select count(*) from
noti_list"`) and the Gear store (`/opt/usr/dbspace/.wnoti-service.db`, table
`data`) both stay empty. A notification posted with
`cmd notification post -t ... tag text` is a valid probe (it appears as package
`com.android.shell`), but it is only forwarded once that socket exists.
