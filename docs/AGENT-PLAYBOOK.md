# Agent playbook — putting a custom watch face on this Gear S3

Written for whoever picks this up next (human or agent). Everything here was
verified on the actual watch, not inferred. If you follow section 4 in order and
read section 5 when something looks wrong, a new face takes about twenty
minutes. The long part is the art, not the install.

Device: **Samsung Gear S3 (SM-R800)**, combination/eng firmware, Tizen, stock
Samsung watch-face engine.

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
run cannot stack on the timer's, does nothing unless the watch is reachable and
unhealthy (no loader, wrong face selected, or the engineering idle clock back),
retries the apply up to 3 times and only reports success once the state checks
pass. It needs the phone plugged into this PC — with the phone away, nothing
repairs itself.

**It must never fight a face you picked.** The rule the script encodes:

| selected face | what is on screen | action |
|---|---|---|
| word clock | drawing, idle clock is the face | nothing, silent |
| word clock | not drawing, or idle clock flipped | quick (9 s, measured) |
| anything else | that face, nothing wrong | **nothing — your choice is kept** |
| anything else | the engineering page is up | `provider_only`: fix the idle provider, never the selection |

The full ~20 s reinstall is only ever used for the word clock's own selection,
because it is the only path that writes the selection back.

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
Check the charger before touching any setting:
`cat /sys/class/power_supply/battery/status` → `Full`/`Charging` means the watch
is on its dock, and a docked Gear S3 keeps the display on by design. Off the
dock the normal screen timeout applies. `batt_status=Full` was the whole answer
to the "gyro doesn't turn the screen off" report.

### 6.11 The face loaded, but the panel shows the old frame
`kill -KILL $(pidof w-home)` does not repaint the panel immediately: home and
its loader need ~10 s to come back and the panel keeps the last frame until
then, so a photo taken too early shows the previous screen (or the dead
engineering page). Wait for `pidof watchface-loader` and about three more
seconds before believing a photo.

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
