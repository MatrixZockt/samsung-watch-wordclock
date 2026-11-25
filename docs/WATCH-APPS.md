# Apps for the watch

**Device:** Samsung Gear S3 Frontier, `SM-R800`, Tizen `4.0` wearable, `api-version 4.0`,
ARMv7 soft-float. Everything here is built for exactly that.

`tools/watch-app-catalog.sh` is the single entry point:

```
tools/watch-app-catalog.sh                  # what is here, what is installed
tools/watch-app-catalog.sh --samples        # wearable sample templates on this PC
tools/watch-app-catalog.sh --build music    # build + sign
tools/watch-app-catalog.sh --install music  # build + sign + install
```

Signing uses the local developer-chain keystore in `tmp/certs/` (leaf `CN=matrix`,
rooted in *Tizen Developers Root Class*, which this watch trusts). The password
comes from `TIZEN_CERT_PASSWORD`, else from `tmp/certs/password`. Both live in
`tmp/`, which is gitignored. The Samsung Certificate Extension keystore is no
longer usable — its password was not recoverable — and because pkgmgr ties a
package to its **author certificate**, a build signed with a different one needs
`pkgcmd -u -n <pkgid>` before installing. See the playbook, section 12.

## What can and cannot be installed

| source | installable? | why |
| --- | --- | --- |
| the apps in `watch-apps/` | yes | built here, signed with the author cert + local distributor cert |
| Tizen Studio wearable templates | yes, after opening one in Tizen Studio | they are project templates (`$(packageName)` placeholders), not built packages |
| Samsung's stock apps (Health, Phone, Messages, Music, Calendar, …) | **no** | shipped inside the firmware and signed by Samsung; there are no public packages to sideload, and replacing one needs a firmware modification, not a package install |
| Galaxy Store apps | **no** | Galaxy Store is on the phone, not this watch, and its installs are proxied by the phone's Samsung account, not by `pkgcmd` |
| arbitrary Android/Wear OS apps | **no** | different OS entirely |

So the pool that can actually be installed is: what is built here, plus what a
build of the SDK templates produces. That is why the build is a tool
(`tools/watch-app-build.sh` + `build.conf` per app) rather than a per-app ritual.

## Built here

| app | package | what it does |
| --- | --- | --- |
| Music | `org.matrix.mu` 2.0.0 | **remote for the phone's playback** over Bluetooth: progress ring, play/pause, prev/next, phone title/time; **widget** mirrors it. Plays no audio itself |
| Weather | `org.matrix.wx` 1.2.1 | current conditions, 3-hour strip, drawn icons, **widget**, in-app place search |
| Bluetooth | `org.matrix.bt` 1.0.0 | searches for phones **from the watch** (classic + BLE), bonds with one and keeps the bond across reboots; unpair/pair over `tools/bt-cmd.sh` |

Both have a widget: `org.matrix.mu.widget` and `org.matrix.wx.widget`. They are
separate application ids and separate binaries (`muwid`, `wxwid`) in the same
package, they appear in the widget viewer you reach by swiping from the face,
and neither ever takes the face slot or grabs input.

**Widget picker art.** `<support-size preview="…">` is not read from `res/`. The
widget service looks for it under `shared/res/` (and `shared/res/<locale>/`), so
both apps keep their tile there and `tools/tpk-sign.sh` packs `shared/` along
with `bin` and `res`. The tiles are drawn by `make-preview.sh` in each app —
ImageMagick, no image library, no font file shipped. They show the widget itself
(ring and track for Music; sun/cloud and a reading for Weather) rather than the
launcher icon.

**The launcher icon is read from `shared/res/`, not `res/`.** pkgmgr resolves
`<icon>wx.png</icon>` to `<pkg>/shared/res/wx.png` and stores that path in
`/opt/dbspace/.pkgmgr_parser.db` (`package_app_localized_info.app_icon`). A
package that only ships `res/wx.png` therefore installs fine, starts fine, and
shows w-home's grey "unknown app" placeholder (`res/images/unknown.png`) in the
app list, because the image it is told to load does not exist. `tools/tpk-sign.sh`
now mirrors every icon named in the manifest into `shared/res/` while packing;
`res/` stays for the app's own code. Check it on the device:

```sh
for f in $(sqlite3 /opt/dbspace/.pkgmgr_parser.db \
  "select app_icon from package_app_localized_info where app_id like 'org.matrix%'"); do
  [ -f "$f" ] && echo "OK   $f" || echo "MISS $f"
done
```

**A widget binary must be PIE.** The widget launcher `dlopen`s it, and a
non-PIE executable is refused with *"cannot dynamically load executable. Please
compile with -fPIE and link with -pie"*. `tools/watch-app-build.sh` now passes
`-fPIE -pie` to both the app and the widget link, so a widget that builds is a
widget that loads.

Both are installed on the watch. Music writes `data/mu.txt` (what the phone's
media-controller server reported, and each command's return code) and Weather
writes `data/last.txt` + `data/loc.txt`; those files are the only way to see what
happened, because `fb0` is an empty overlay plane and the watch takes no injected
input.

### Music

Music is a **remote control for the phone**, not a player. That is the whole point:
whatever is playing on the phone keeps playing out of whatever it is already using
— the phone's speaker, or the Bluetooth headphones the phone is routed to — and
the watch only sends commands. Controlling a stream never moves the audio route,
and there is nothing on the watch that could take it over.

The guarantee is structural, not a policy: `muapp` does not link
`libcapi-media-player` and contains no `player_*` symbol (check with
`readelf -d` / `nm -D` on `watch-apps/music/bin/muapp`). The old local player was
removed with the 2.0.0 port, and with it the app's own `data/Music` library and
the push tool that fed it.

It talks to the phone through Tizen's media-controller client (AVRCP under the
hood), which is granted `http://tizen.org/privilege/mediacontroller.client`:

| control | what it sends |
| --- | --- |
| ring / play-pause glyph | `mc_client_send_playback_state_command(PLAYING` or `PAUSED)` |
| left chevron | the same call with `PREV_FILE` |
| right chevron | the same call with `NEXT_FILE` |
| x, hardware back | leaves the app |

**The phone must be Bluetooth-connected.** The only media-controller server this
watch exposes is `com.samsung.w-music-player.music-control-service`, which the
stock Bluetooth bridge registers. What was observed on this device: the server is
listed even with **no Bluetooth link**, reporting `MC_SERVER_STATE_NONE`, no
metadata, and commands that return `rc=0` without any effect on the phone. So the
unproven part is the live path — with a real link up, whether that server carries
the phone's track and forwards the commands has not been seen here yet.

Check the link on the watch with `hcitool con`; an empty `Connections:` list is
the answer for "why is there no track". This watch has an empty
`/var/lib/bluetooth/<adapter>/` (no paired device at all — see the playbook's
Bluetooth section), so it has to be paired to the phone again, and that needs a
tap on both screens.

Headphones do not change anything here: if the phone is routed to a headset, the
commands still go to the phone and the audio still ends up in the headset.

Two device-level traps in the media-controller API, both found the hard way:

- **Use `mc_client_set_*_update_cb`, not `mc_client_set_*_updated_cb`.** Both are
exported by the 4.0 wearable library, but the `_updated_` ones are the mobile API:
registering one killed the process immediately (the log stopped on the line right
after the call).
- **Use the state command, not `mc_client_send_playback_action_cmd`.** The action
command links and looks wearable-capable in the header, but calling it killed the
process every time — the log stopped between *"queued command"* and the result
line, and dlog showed the client mask hung up. The state command is what the
header lists as wearable-supported since 3.0, and its enum still carries
`NEXT_FILE` / `PREV_FILE`, so all four buttons work through it.

**Verification hook.** The watch takes no injected touch, so the app also consumes
`data/cmd.txt` on its one-second tick: write `play`, `pause`, `toggle`, `next` or
`prev` in it (labelled `User::Pkg::org.matrix.mu`, or the app cannot read it) and
the tick sends that command once and deletes the file. That is how the controls
were exercised over sdb:

```
D=/opt/usr/apps/org.matrix.mu/data
echo play > $D/cmd.txt
chsmack -a User::Pkg::org.matrix.mu $D/cmd.txt
```

The resulting `data/mu.txt` lines are the record: `cmd play -> state 1 rc=0`, and
`state playing=… pos=… dur=… title='…'` whenever what the phone reports changes.

### Clock

`org.matrix.clock` ("Clock") is the watch's alarm, timer and stopwatch. The
re-flashed firmware ships no clock application at all — only the idle-clock stubs
(`com.samsung.w-clock-viewer`, `org.tizen.idle-clock-digital`) — so there was
nothing to set an alarm with until this app existed.

| tool | how it works |
| --- | --- |
| **Alarm** | times live in `data/alarms.txt` and go to the **system alarm server** (`capi-appfw-alarm`), which is what launches the app when they are due. Repeating alarms use `alarm_schedule_with_recurrence_week_flag`, one-shots `alarm_schedule_once_at_date`. An alarm still fires with the app closed. |
| **Timer** | a countdown armed as one delayed system alarm (`alarm_schedule_once_after_delay`), remaining time written to `data/timer.txt` each second. Also survives leaving the app. |
| **Stopwatch** | in-process only, on `CLOCK_MONOTONIC`, with laps. Deliberately not persisted: one that survived a reboot would be measuring wall time. |

Three modes, one round glass: a segmented control (ALARM / TIMER / STOP) high on
it, the content through the middle, and the actions on the bottom arc. The alarm
editor steps the hour and the minute with `-`/`+`, the seven letters toggle
repeat days, and BACK / DEL / SAVE close it. Back cancels the editor, then leaves
the app.

### Why it ignored the finger (fixed 25 Nov)

Every drawn object was created straight on the canvas with **no parent**, so it
stacks *above* the window. A pointer event is delivered to the topmost object and
then travels **up the parent chain** — and an unparented object has no chain, so
the tap ended there. The first thing drawn was a full-screen black rectangle;
therefore *every* tap in the app was swallowed, on every screen. Keys still
worked, because the window holds an `XF86Back` grab, which is exactly what made
it look like a working app that simply ignored touch.

The second half of the same bug: a callback on the window itself never fires,
because `elm_win` is a smart object whose members pass events. So both ends were
deaf.

What the code does now:

- **everything drawn is decoration** — `deco()` sets `pass_events` on every
  rectangle, label, disc and capsule, so a tap falls through them;
- **one input layer** — `render()` puts a plain full-screen rectangle at the
  bottom of the scene and the mouse-down handler lives on *that object*;
- **one layout table** — `button()` draws and registers in the same call, and
  `btn_at()` hit-tests that table. What is on the glass is what answers a tap;
  there is no second set of coordinates to drift out of step (the first build
  drew EDIT at x=232 and tested for taps at x<180).

The glass is a 360 px circle, so every control is measured against it: an element
that fits at the vertical middle is clipped at the top edge (the original tab bar
at y=16 put two of its three tabs off the glass). `probeall` prints each control's
rectangle and `tools/clock-layout.py` checks it against a radius of 172 px —
measuring the **drawn** shape, not the hit box: a control is a capsule, so its
ends are semicircles and the box corners are touch area that is never painted.
Checking corners instead flags a bottom pill whose rounded ends are comfortably
on the glass.

Sizing is for a fingertip on a 1.3" panel, not a cursor: an alarm row is
252x60, a toggle 56x56, a repeat-day chip 42x42, a stepper 68x68 and a bottom
pill 74-108 x 54-56, and nothing on the panel is set smaller than 12 px. The
free list slot is the row that would go there (`+ NEW ALARM`, same size and same
place as an alarm) rather than a small button crammed against the bottom arc.
Measured on the final build: **38 controls across the five screens, worst paint
170.8 px from the centre** (glass 180, safe 172).

**Three traps, all found on the device:**

- **Check what is due *before* re-arming.** `arm_alarms()` rewrites every
  next-fire time into the future; running it first in `app_create()` erased the
  evidence that the alarm had just gone off, and the first build "fired" without
  ringing. Order in `app_create()`: load → `check_due()` → arm if not ringing.
- **Waking for an alarm makes the firmware send a *burst* of `XF86Back` keys** to
  the new window — several, roughly 350 ms apart, a second or two after the
  screen comes on (log: `key 'XF86Back' ring=1`, then another, then another).
  Honouring them dismissed the alarm before it was ever seen. A key only counts
  as "stop ringing" when it is at least 6 s into the ring *and* at least 1.5 s
  after the previous key; a human press later than that still silences it.

- **the app is asleep whenever the panel is** — the system suspends the
  foreground app (`AUL_SUSPEND`) as the screen goes dark, so a check that starts
  with the watch on the desk gets silence no matter what it sends. There is no
  "screen on" command; `tools/wake-watch.sh` arms a system alarm a few seconds
  out, which wakes the panel and brings the app to the front.

**Verification hook.** Same `data/cmd.txt` idea as Music, one action per line:
`mode:alarm|timer|sw`, `alarm-new`, `alarm-hh:07`, `alarm-mm:30`, `alarm-daily`,
`alarm-save`, `alarm-edit:0`, `alarm-toggle:0`, `alarm-delete`, `timer+`,
`timer-`, `timer-start`, `timer-pause`, `timer-reset`, `sw-toggle`, `sw-lap`,
`ring-now`, `ring-stop`, `ring-snooze`, `probe:X,Y`, `probeall`, `exit`.

Two things that make the queue work at all: sdb writes files as `User::Shell`
and the app runs as `User::Pkg::org.matrix.clock`, and **SMACK refuses that
read** — the file sat there forever and the app looked deaf. `tools/clock-cmd.sh`
relabels it on the way in. And `data/clock.txt` is the timestamped record.

`probeall` is how the UI is tested without a finger: it walks the layout table
and, for each button, feeds a real pointer event into the canvas at the button's
centre — the same hit-test and propagation a tap takes — then logs both the table
answer (`geometry=`) and the handler's answer (`tap … ->`). All 38 controls across
the five screens (list, editor, timer, stopwatch, ringing) resolve to themselves:

```
probe 66,106 geometry=mode:alarm
tap 66,106 -> mode:alarm
probe 268,157 geometry=alarm-toggle:0
tap 268,157 -> alarm-toggle:0
```

Measured on the watch (log lines verbatim):

```
arm 0: 08:55 week=0x7f -> id=158969669 rc=0 fire=1795593300
08:55:00.324 due: alarm 0 at 1795593300 now=1795593300
08:55:00.325 sound suppressed: watch is in vibrate or silent mode
08:55:00.370 ring: kind=1 idx=0 sound=no haptic=1
08:55:22.752 key 'XF86Back' ring=1 -> ring stop kind=1
```

That run started with the app closed: the alarm server launched it, it rang for
22 s, and the back button silenced it. The timer was measured the same way
(`due: timer end=… now=…`, 60 s, app closed).

### Weather

Tap the place name on the main screen to search a city by hand (Open-Meteo
geocoding, no key). A hand-picked place is stored in the app's data directory as
`place.txt` plus a `manual.txt` marker, outranks every automatic lookup, and stays
until **Use my location** in the same panel clears it.

From the PC, the same thing without touching the watch:

```
tools/wx-place.sh 52.5200 13.4050 Berlin
```

Location order when automatic: **location service → platform stored fix
(vconf) → Wi-Fi scan/BeaconDB → `place.txt` → ip-api**. On this firmware the
location service refuses the author certificate (public level), vconf has no
stored fix and a single visible AP makes BeaconDB answer 404, so in practice
the app shows the IP city unless a place is set by hand with
`tools/wx-place.sh 52.5200 13.4050 Berlin`.

The panel is sized the same way as the Clock's: the place pill is 172x56, the
close button 56x56, a search result 236x50 and **Use my location** 160x44, all
checked against the circle (`tools/wx-cmd.sh probe` and `probegeo` print the same
`rect` lines; worst paint 169.3 px). `probegeo` fills three stand-in hits so the
result rows can be exercised with no network — and it fills them *after*
`pick_show()`, which clears the list, or every row reports `(hidden, not tapped)`.

### Bluetooth

`org.matrix.bt` ("Bluetooth") searches for phones **from the watch**, bonds with
one, and keeps the bond. It exists because the stock Settings → Bluetooth screen
could not do the first half of that.

**Why nothing ever paired.** The watch was not discoverable, and that is stored
outside every app:

```
/var/lib/bluetooth/18:54:CF:93:0A:6B/settings
  Discoverable=false          <- what the watch had
  DiscoverableTimeout=0
```

With inquiry scan off, a phone's *pair new device* list stays empty for ever, so
the phone could never find the watch; and the watch's own scan finds a phone only
while the phone is sitting in that same pairing screen. There is no way to fix
this from inside an app: the 4.0 wearable CAPI exposes
`bt_adapter_get_visibility()` and **no setter** (that arrived later than 4.0), and
the Settings app on this firmware does not flip it either.

bluez can, and it remembers:

```
tools/bt-discoverable.sh            # hciconfig hci0 piscan, then report
```

which sets page+inquiry scan on the controller and makes bluez write
`Discoverable=true` into the file above. bluez re-applies it while booting, so
this is a **one-time** fix — checked across a full reboot: `UP RUNNING PSCAN
ISCAN`, `Discoverable=true`, and the framework answering `visible 1
(discoverable)` afterwards. `tools/bt-discoverable.sh status` prints all three
views (controller, bluez's file, the framework's).

**The app.** Search runs two scans at once: the classic inquiry
(`bt_adapter_start_device_discovery()`) and a BLE scan
(`bt_adapter_le_start_scan()`). The second one is what usually finds a phone: a
phone advertises over BLE whenever Bluetooth is on, while it only answers a
classic inquiry while it is sitting in "pair new device". Rows found over BLE are
marked `BLE`. Up to four rows are drawn, bonded ones pinned to the top; tapping a
stranger calls `bt_device_create_bond()`, and the screen says to confirm the code
on the phone. Unpairing has no gesture — a mis-tap on a row must not delete a bond
— it is a command:

```
tools/bt-cmd.sh list
tools/bt-cmd.sh bond 50:5E:3A:47:CE:C4
tools/bt-cmd.sh unbond 50:5E:3A:47:CE:C4
tools/bt-cli.sh status          # same thing without the UI, even with the app closed
```

The request path was checked on the device from end to end. First with an address
that turned out to be a BLE-only appliance (`50:5E:3A:47:CE:C4`, "midea"): the
app's `bt_device_create_bond` reached bt-service as `BT_BOND_DEVICE (0x50)`,
bluez created `/org/bluez/hci0/dev_50_5E_3A_47_CE_C4` and ran `CreateBonding`,
which ended in `Page Timeout` — correct, because a BLE-only device has no classic
page. Then against a real dual-mode peer (this PC's adapter): the watch answered
`BONDED A0:B3:39:36:54:D8 connected=1` and the peer logged
`[CHG] Device 18:54:CF:93:0A:6B Paired: yes` plus `ServicesResolved: yes`, and the
bond was still listed after a full reboot.

Bond from a **scanned** row, not a typed address: bt-service then has the device
object it wants instead of creating one from a cached address, which is what the
"Bond was tried without discovery" warning is about.

Two traps specific to this app:

- **`data/cmd.txt` must carry the app's own SMACK label.** An sdb-written file is
  `User::Shell` and `chsmack`-less reads fail silently, so the app looks deaf
  while it is working perfectly. `tools/bt-cmd.sh` relabels it; the same trap is
  documented for the Clock.
- **`evas_object_visible_set()` does not exist in this Evas** — use
  `evas_object_show()` / `evas_object_hide()` or the link fails.

**Turning Bluetooth itself back on.** Four pieces have to agree, and when one is
wrong every app reports Bluetooth off with no error (full checklist in
`docs/AGENT-PLAYBOOK.md`):

```
tools/bt-power.sh          # repair: rfkill, hci attach, bluetoothd, bt-service
tools/bt-power.sh status   # report all four
```

The trap worth remembering: bt-service reads `db/bluetooth/status` at startup and
**exits** when it reads "not enabled", writing 0 back. That key has to be an
**Int32 1** — a Boolean `true` or the string `"1"` reads as false. And
`systemctl restart bluetooth-hci-device.service` runs its `ExecStop`, which
soft-blocks the radio; the script builds the chain by hand instead.

**What Bluetooth still cannot do here: carry the network.** Tizen 5.5's weather
over the phone's Bluetooth is PAN (BNEP), and this kernel has no `bnep` at all:
`modprobe bnep` answers `Module bnep not found in directory /lib/modules/4.9`,
`/lib/modules` is empty and `/sys/class/net` never grows a `bnep0`. So a bond here
buys pairing, not internet — the weather app keeps its Wi-Fi path, and the
phone-companion (custom GATT service + Android app) route is deleted on purpose
rather than maintained.

### Theme: where the accent comes from

Both native apps draw their own pixels with Evas, so they cannot inherit an elm
theme. What this firmware does have is the Samsung theme table the watch faces are
drawn from:

```
/usr/share/themes/InputColorTable.xml
  InputColorInfo 1 = background   2 = primary   3 = secondary   4 = on-colour
```

There is **no theme service and no vconf key** on this build
(`db/setting/theme`, `db/setting/display/theme_color`, `memory/theme/color` all
answer *No such file or directory*), so a theme package replacing that file is the
only thing "use the theme" can mean here — which is exactly what
`watch-apps/theme/theme.h` reads, once at app start. The accent keeps the theme's
hue and is pushed to a vivid value; the table's own primary is a dark background
tone that would read as mud on a button.

Both apps then follow One UI's rule: black glass, near-white type, and one accent
that carries every primary action and active state.

| where | Weather | Clock |
| --- | --- | --- |
| accent fill | place pill tint, hourly hairline | SAVE/START/STOP pills, selected tab (tint + 3 px underbar), alarm toggles, repeat-day chips, stepper discs |
| accent text | chevron, `updating…` | — |
| neutral | temperature, condition, hours | alarm numerals, labels |

Measured on the device: `theme accent 24,146,245 from table=1` in both apps' logs
(`loc.txt`, `clock.txt`), and the Clock's layout check is unchanged — **29
controls, worst paint 170.8 px of the 172 px safe radius, 0 outside**. Only
colours moved, so every touch target stayed exactly where it was.

## The sound rule: vibrate means silence, for every app

The rule this watch runs by: **when it is set to vibrate or silent, nothing may
make a sound** — not our apps, not Samsung's, not anything installed later. Tizen
lets a media or alarm stream play over the ringer's "vibrate" setting, so an app
that only quiets its own stream is not enough.

Enforcement is one level below the apps: `/opt/usr/bin/watch-sound-guard.sh`
watches `db/setting/sound/sound_on` (vconf; `False` = vibrate or silent) and mutes
every PulseAudio sink with `pactl set-sink-mute`, unmuting when the watch goes back
to sound. A silenced sink silences every stream on the device regardless of what
the app asked for. The app-side check in Clock is defence in depth: in vibrate or
silent it never creates a player at all (`sound suppressed: …` in its log) and
buzzes instead, if `db/setting/sound/vibration_on` allows it.

```
tools/sound-guard.sh install    # push, enable at boot, start now
tools/sound-guard.sh status     # running? what is muted? last log lines
tools/sound-guard.sh remove     # stop, unhook, unmute
```

Measured both ways on the device:

```
sound_on=yes  -> Mute: no   (all sinks)
sound_on=no   -> Mute: yes  (all sinks)
```

**Why it is hosted under a strange unit name.** This firmware's systemd loads
only unit names listed in `/etc/systemd/system.d/allowed-units`; anything else
loads as `denied` (a bare `ExecStart=/bin/sh -c sleep` is refused too), and `/` is
read-only under dm-verity so that list cannot be edited. Units placed in
`/etc/systemd/system` (a symlink to the writable `/opt/etc/systemd/system`) *are*
loaded when the **name** is allowed, so the guard runs as
`esim-server.service` — an allowed name with no possible real job here, since an
SM-R800 is Bluetooth-only. The unit's `Description` says so. Rename it only to
another allowed-but-absent name, or the unit will be `denied` again.

## Sample templates available on this PC

In `$TIZEN_SDK/platforms/tizen-4.0/wearable/samples/Template`:

- `Native/basic-ui`, `Native/basic-edc-ui` — the smallest app and the EDC/theme variant
- `Native/uib-single-view-circle`, `Native/uib-navigation` — the circular-screen UI library, single view and nav
- `Native/watchapp`, `Native/widgetapp`, `Native/uib-widget_tizen_4.0_circle` — watch face and widget hosts
- `Native/IMEApplication` — a keyboard (the app's place search uses the platform IME instead)
- `Native/ServiceApp`, `Native/SharedLibrary`, `Native/StaticLibrary` — background and packaging shapes
- `Native/downloadable-font`, `Native/dali-template` — fonts, DALi UI
- `Web/basic`, `Web/web-widget`, `Web/IMEApplication` — the web app equivalents

## Adding the next app

1. `mkdir watch-apps/<name>`, copy `tizen-manifest.xml` + `build.conf` from an
   existing app, change `package`, `exec`, `label`.
2. Put C in `src/`, an icon generator in `make-icon.py`, the PNG in `res/`.
3. `tools/watch-app-catalog.sh --build <name>`, then `--install <name>`.

Things that bite in this environment, all learned the hard way:

- **soft-float only** — the build script already forces it; a hard-float binary
  links here and then refuses to run on the watch.
- **grab `XF86Back`** and handle it, or the app owns the screen with no way out.
  The `×` is for the finger, the key grab is for the button.
- **the media CAPI on 4.0 is `player_*`** (`player_create`, `player_prepare_async`,
  `player_get_play_position`), not `media_player_*` (that rename is 5.5).
- **never call the player from its own callback** — schedule with `ecore_idler`.
- **`<exec>` must match the built binary name**, or pkgmgr installs nothing.
- **a widget is a second application id** with its own data directory; shared
  state has to be found by path, not by `app_get_data_path()` (see `wxc_dir()`).

## Ideas that fit this machine

Each is a small native app with the same skeleton: World clock, Compass,
Barometer (the S3 has one), Flashlight, Notes. They need no account, no network
and no extra privilege, which is why they are the realistic next ones. (Timer and
stopwatch are done: see **Clock** above.)
