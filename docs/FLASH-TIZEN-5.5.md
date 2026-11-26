# Flashing Tizen 5.5 onto the SM-R800

## Why this is the plan

This watch is an **engineering image**, not a retail one:

```
Tizen4/Unified 4.0.0 (arm)
BUILD_ID=PLATFORM-FACTORY_FtrR800XX_20180908.001     # September 2018 factory build
```

`/usr/apps` holds 98 packages and they are the plumbing — `w-home`, `w-call`,
`w-watchface`, `w-taskmanager`, `bluetooth`, `wifi`, factory and unit-test modes.
What a retail watch ships with is **missing**:

| Missing package | What it is |
|---|---|
| `com.samsung.w-music-player` | Music (and the controller the phone streams to) |
| weather app / widget | Weather |
| `com.samsung.w-notification` | the app that *displays* notifications |
| `com.samsung.shealth` | Samsung Health |
| `w-message`, `w-contacts`, `w-calendar` | Messages, Contacts, Calendar |

`com.samsung.w-notification` is the important one: the Gear plugin can forward a
notification perfectly and there is still nothing on the watch that can render
it. That is why both notification stores stayed empty while the Wearable app
reported "3 notifications" — the message arrived and had nowhere to go.

The other two routes are dead ends, verified rather than assumed:

* **Porting 5.5 apps onto 4.0** — they are Samsung-signed and built against the
  5.5 framework. Tizen checks both at install; a repacked 5.5 app cannot run.
* **Installing the 4.0 Music/Weather packages** — they are not downloadable
  packages at all, they are part of the consumer firmware. There are exactly 34
  `.tpk` files on this device and every one is our own build.

## Target

| | |
|---|---|
| Model | SM-R800 (Galaxy Watch 46 mm) |
| Final firmware | `R800XXU1GWE2`, Tizen **5.5.0.2**, built 2023-05-17 |
| Full package | e.g. `R800OXA1GWE2` (OXA = multi-CSC Europe), ~763 MiB |
| Bootloader binary | 1 (upgrade from the 2018 image; anti-rollback only blocks going lower) |

Samsung's own update log confirms the line: `R800XXU1FUB6` (Tizen 5.5.0.1,
2021-02-25) → `R800XXU1FUD1` → `R800XXU1GUJ3` → `R800XXU1GWE2` (5.5.0.2).

**Upstream `samloader` can no longer fetch it, but the build is still served.**
Samsung moved FUS to the "Smart FUS" nonce protocol, so the stock client fails
with `403`; the `Azkali/samloader` fork speaks the new protocol and returns the
package with `S00` and no account, no mirror and nothing paid. For this model the
inform call resolves to:

```
SM-R800_1_20230517135810_qq3w5s7exh_fac.zip.enc4      800,307,504 bytes
```

decrypted with the v4 key and untarred. The mirrors (SamMobile / samfirm.shop /
XDA) are the fallback when the nonce endpoint moves again. Either way the result
is dropped here:

```
tools/R800XXU1GWE2/          # BL / AP / CSC .tar.md5, 38 MB + 1.6 GB + 101 MB
```

`tools/*.zip` and `tools/combo/` are gitignored, so firmware never enters the
repository.

## Before flashing

1. **Snapshot the device state** (this is the "don't do it all again" step):

   ```
   tools/restore-watch.sh --snapshot
   ```

   Writes `backups/watch-snapshot-<date>/` with all 1823 vconf keys, the package
   list, the theme's `InputColorTable.xml`, and the Wi-Fi profiles. `backups/` is
   gitignored — it is this device's state, not the project.

2. **Make sure the repository is current** — everything we built lives there:

   ```
   git status && git push
   ```

3. The flashing tools are already on this machine: `tools/netodin/NetOdin3.exe`
   (runs under Wine at `~/.wine-netodin`), `tools/flash-combo.sh`, and a
   combination image `tools/combo/COMBINATION-FT40_R800XXU1ARI2.tar.md5` as the
   recovery path.

## Flashing

The one step that has no software path: **putting the watch into download mode**.
It is a physical button hold.

1. On the watch, hold **both side buttons** for about 7–10 seconds until the
   bootloader screen appears.
2. Choose **Download (wireless)**. The watch starts an access point named
   `SM-R800-…` and shows an address.
3. From this PC:

   ```
   tools/flash-combo.sh netodin      # joins the watch AP and starts NetOdin
   ```

4. In NetOdin load the slots — **BL, AP, CSC** — from `tools/R800XXU1GWE2/`,
   then **Start**. **Leave CP empty**: the watch has no modem, so there is no CP
   part and loading nothing there is correct. Do not interrupt it; a dropped
   link mid-flash is the only realistic way to brick this.

   NetOdin's file picker must not be *browsed* under Wine: its shell browser
   faults (`Unhandled page fault on read access to 00000000`) and takes the
   flasher down. `tools/netodin-run.sh` runs NetOdin on a dedicated headless X
   display and types full paths into the picker instead:

   ```
   tools/netodin-run.sh start
   tools/netodin-run.sh slot BL  tools/R800XXU1GWE2/BL_R800XXU1GWE2_usr.tar.md5
   tools/netodin-run.sh slot AP  tools/R800XXU1GWE2/AP_R800XXU1GWE2_usr.tar.md5
   tools/netodin-run.sh slot CSC tools/R800XXU1GWE2/CSC_OXA_R800OXA1GWE2_usr.tar.md5
   tools/netodin-run.sh shot      # confirm 3 ticks, correct Binary Size, ID:IP
   tools/netodin-run.sh start-flash
   ```

   Check the **Options** tab before starting: Auto Reboot and F. Reset Time
   ticked, **Re-Partition off** (wireless download cannot change the PIT).

   Working by hand in the normal desktop session is what failed: the WM steals
   focus from the dialog, so keystrokes never arrive.
5. When it reboots, run:

   ```
   tools/flash-combo.sh restore      # back to the normal Wi-Fi network
   ```

**Observed on 2026-11-25:** NetOdin reported **PASS** after **12:37** for the
full 1760.7 MB (BL+AP+CSC, CP empty), the watch rebooted by itself — its AP
disappeared and `ID:IP` emptied, which is the success signal — and it came back
up advertising over Bluetooth as a factory-reset `Galaxy Watch (xxxx)`. A CSC
wipe removes the watch's Wi-Fi profiles, so it is **not** on the network
afterwards: expect no `sdb` until setup is done again.

## After the flash

1. On the watch: **Settings → About watch → Software**, tap the version five
   times to enable developer mode, then turn on **Debugging**.
2. ```
   tools/watch-connect.sh            # find the watch, connect sdb
   tools/restore-watch.sh            # reinstall every app + Bluetooth power chain
   tools/restore-watch.sh --list     # verify: bt, clock, music, weather all "yes"
   ```
   `restore-watch.sh` also reapplies `tools/watch-trust.sh`, because a flash
   replaces the system partition and with it the distributor chain that lets our
   packages install at all.
3. Re-pair the phone: `tools/bt-cli.sh bond <phone-addr>`, then open Galaxy
   Wearable and use drawer → **Connect**. See the pairing section in
   `docs/AGENT-PLAYBOOK.md` — a bond alone delivers nothing until SAP is up.
4. Re-apply the settings that a wipe takes with it, from the snapshot:
   theme table, Wi-Fi profiles, and any vconf keys noted in `docs/AGENT-PLAYBOOK.md`.

## What a flash does and does not destroy

* **Lost:** every installed app, the theme patch, quick-panel skin, bind-mount
  fixups, Bluetooth/Wi-Fi pairings, all device settings.
* **Kept:** all source. Everything rebuilds from this repository, which is why
  the restore is one command.
* **Recovery if the flash goes wrong:** the combination firmware in
  `tools/combo/` boots the watch into a factory FT40 image over the same
  wireless-download path. Note the *current* 2018 image is not obtainable
  anywhere, so a failed flash cannot be undone back to this exact build — it
  recovers to FT40 and then to 5.5.

## Custom watch faces on 5.5

5.5 adds proper watch-face support (its own changelog entry: "Support the new
Watchfaces"). A third-party face is a TPK whose manifest declares the wearable
profile and the watch-face app type, signed with the same author certificate in
`tmp/certs/author.p12`. Installed with `sdb`, it appears in Galaxy Wearable's
**My watch faces** list — the same picker that already shows the current
Grazifum face — instead of being a hand-drawn Evas app that happens to draw a
clock.
