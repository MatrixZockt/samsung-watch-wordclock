#!/bin/sh
# Try a different look for the quick-panel icons, with a one-switch way back.
#
#   tools/quickpanel-skin.sh find       # read-only: where do the panel icons live?
#   tools/quickpanel-skin.sh snapshot   # record the stock set (names, md5, label)
#   tools/quickpanel-skin.sh seed       # copy the stock set into the skin dir to edit
#   tools/quickpanel-skin.sh on         # one switch: mount the skin over the icons
#   tools/quickpanel-skin.sh off        # one switch: unmount, back to stock
#   tools/quickpanel-skin.sh status     # mounted? which bytes are visible?
#
# Nothing here writes to the root filesystem. The stock icon files stay exactly
# where they are; the skin is a bind mount from /opt (the same model as the watch
# face), so `off` — or a reboot — puts the watch back with no copying back and
# nothing to restore. `off` finds its own mounts, so it still works if this
# checkout's env file is gone.
#
# The first run needs the watch reachable through the phone (tools/watch-relay.sh)
# and root, like every other tool here. `find` is read-only and safe to run first;
# it decides whether the icons are plain images (bind-able per file) or a compiled
# theme bundle, in which case only a whole-file bind makes sense and the design
# step is a different job.
set -u
cd "$(dirname "$0")/.."

ENV_FILE=tmp/quickpanel-skin.env
STOCK=tmp/quickpanel-stock
SKIN="${QP_SKIN_DIR:-quickpanel/skin}"
STAGE=/opt/usr/media/quickpanel-skin

DEV=""
state() { timeout 20 sdb -s "$DEV" shell "$1" 2>/dev/null | tr -d '\r'; }
connect() {
  i=0
  while [ "$i" -lt 2 ]; do
    DEV="$(sh tools/watch-relay.sh 2>/dev/null)" || DEV=""
    if [ -n "$DEV" ] && [ "$(state 'id -u')" = "0" ]; then return 0; fi
    i=$((i + 1)); sleep 2
  done
  return 1
}
die() { echo "$*" >&2; exit 1; }

need_env() {
  [ -f "$ENV_FILE" ] || die "no $ENV_FILE — run 'tools/quickpanel-skin.sh find' then 'snapshot' with the target path first"
  . "$ENV_FILE"
  [ -n "${QP_TARGET:-}" ] || die "$ENV_FILE has no QP_TARGET"
}

# A path we are willing to mount over: system resource dirs only. Anything else
# is a mistake, and a bind in the wrong place is how a watch stops booting.
guard_path() {
  case "$1" in
    /usr/apps/*|/usr/share/*|/opt/usr/apps/*) return 0 ;;
    *) die "refusing to touch $1: not under /usr/apps, /usr/share or /opt/usr/apps" ;;
  esac
}

md5_device() { state "md5sum $1 2>/dev/null" | awk '{print $1}' | head -1; }
mounts_of_stage() {
  state "mount | grep '$STAGE' 2>/dev/null | sed 's/.* on \\(.*\\) type.*/\\1/'" | grep -v '^$'
}
is_mount() { [ "$(state "mountpoint -q $1 >/dev/null 2>&1 && echo yes")" = "yes" ]; }
reload() {
  echo "reloading home (the panel redraws in ~10 s)"
  state 'kill -KILL $(pidof w-home) 2>/dev/null; true' >/dev/null
  i=0
  while [ "$i" -lt 15 ] && [ -z "$(state 'ps -ef | grep "[w]atchface-loader"')" ]; do sleep 1; i=$((i + 1)); done
  sleep 2
}

# The quick panel is a flat directory of images. A nested file would be staged
# over an empty directory and show as a blank tile, so it is refused instead.
skin_flat() {
  [ -z "$(cd "$SKIN" && find . -mindepth 1 -type d 2>/dev/null)" ] \
    || die "$SKIN has subdirectories; the panel assets are a flat set, flatten it first"
}

# Every staged file must have the skin's exact bytes — a half-pushed set is what
# leaves blank tiles.
staged_ok() {
  for f in "$SKIN"/*; do
    [ -f "$f" ] || continue
    want="$(md5sum "$f" | awk '{print $1}')"
    got="$(md5_device "$STAGE/$(basename "$f")")"
    [ "$want" = "$got" ] || return 1
  done
  return 0
}

# What home would actually read: if the mount did not take effect the panel is
# unchanged, and it is better to say so than to leave a half-applied look.
visible_ok() {
  for f in "$SKIN"/*; do
    [ -f "$f" ] || continue
    want="$(md5sum "$f" | awk '{print $1}')"
    got="$(md5_device "$QP_TARGET/$(basename "$f")")"
    [ "$want" = "$got" ] || return 1
  done
  return 0
}

unmount_all() {
  n=0
  for m in $(mounts_of_stage); do
    # A live mount holds the directory open for whatever draws it; a plain umount
    # can then fail. Lazy detach is the fallback, and it is still a full reversal.
    state "umount $m 2>/dev/null || umount -l $m" >/dev/null
    [ "$(state "mountpoint -q $m >/dev/null 2>&1 && echo yes")" = "yes" ] || n=$((n + 1))
  done
  echo "$n"
}

cmd="${1:-}"
case "$cmd" in
  find)
    connect || die "watch not reachable through the phone"
    echo "== what draws the panel =="
    state 'ps -ef | grep -E "[w]-home|[q]uick" | head -5'
    echo
    echo "== candidate quick-panel directories =="
    state 'find /usr/apps /opt/usr/apps /usr/share -maxdepth 7 -type d -iname "*quick*" 2>/dev/null | head -20'
    echo
    echo "== directories holding control icons =="
    state 'find /usr/apps /opt/usr/apps /usr/share -maxdepth 8 -type f \( -iname "*wifi*.png" -o -iname "*brightness*.png" -o -iname "*bluetooth*.png" -o -iname "*bt_*.png" -o -iname "*dnd*.png" -o -iname "*flashlight*.png" \) 2>/dev/null | head -30'
    echo
    echo "== compiled theme bundles (an .edj means per-file PNG binds are out) =="
    state 'find /usr/apps /opt/usr/apps /usr/share -maxdepth 7 -type f -name "*.edj" 2>/dev/null | grep -iE "quick|setting|home|wms" | head -10'
    echo
    echo "Pick the directory that holds the panel's icons, then:"
    echo "  tools/quickpanel-skin.sh snapshot <that path>"
    ;;

  snapshot)
    connect || die "watch not reachable through the phone"
    T="${2:-${QP_TARGET:-}}"
    [ -n "$T" ] || die "usage: tools/quickpanel-skin.sh snapshot <device path>"
    guard_path "$T"
    [ "$(state "test -e $T && echo yes")" = "yes" ] || die "$T does not exist on the watch"
    KIND=file
    [ "$(state "test -d $T && echo yes")" = "yes" ] && KIND=dir

    LABEL="$(state "chsmack $T 2>/dev/null")"
    [ -n "$LABEL" ] || die "could not read the Smack label of $T — the app could not read a copy either"

    rm -rf "$STOCK"; mkdir -p "$STOCK"
    if [ "$KIND" = dir ]; then
      state "tar -czf /opt/usr/media/qp-stock.tgz -C $T ." || die "tar on the watch failed"
      sdb -s "$DEV" pull /opt/usr/media/qp-stock.tgz "$STOCK/stock.tgz" >/dev/null 2>&1 || die "pull failed"
      tar -xzf "$STOCK/stock.tgz" -C "$STOCK" && rm -f "$STOCK/stock.tgz"
      STOCK_MD5="$(state "md5sum $T/* 2>/dev/null" | sort -k2 | md5sum | awk '{print $1}')"
    else
      sdb -s "$DEV" pull "$T" "$STOCK/$(basename "$T")" >/dev/null 2>&1 || die "pull failed"
      STOCK_MD5="$(state "md5sum $T 2>/dev/null" | awk '{print $1}')"
    fi

    cat > "$ENV_FILE" <<EOF
QP_TARGET=$T
QP_KIND=$KIND
QP_LABEL=$LABEL
QP_STOCK_MD5=$STOCK_MD5
EOF
    echo "snapshot: $T ($KIND), label $LABEL"
    echo "stock md5: $STOCK_MD5"
    echo "stock copied to $STOCK/ (gitignored) for the size/format check"
    ;;

  seed)
    need_env
    [ -d "$STOCK" ] || die "nothing in $STOCK — run 'snapshot' first"
    if [ -n "$(ls -A "$SKIN" 2>/dev/null)" ]; then
      die "$SKIN is not empty; nothing overwritten"
    fi
    mkdir -p "$SKIN"
    cp -R "$STOCK"/. "$SKIN"/
    echo "seeded $SKIN from the stock set — edit those copies, keep every name"
    echo "then: tools/quickpanel-skin.sh on"
    ;;

  on)
    connect || die "watch not reachable through the phone"
    need_env; guard_path "$QP_TARGET"
    [ -d "$SKIN" ] || die "no skin at $SKIN — run 'seed' and edit the copies"
    [ "$(state "test -d $QP_TARGET && echo yes")" = "yes" ] || [ "$QP_KIND" = file ] || die "$QP_TARGET is not a directory any more"
    # The skin was built from one snapshot. If the stock bytes moved since (a
    # firmware update, or something wrote there), this skin is no longer a valid
    # replacement for it.
    # (skip that while one of our own mounts is live: then the visible bytes are
    # the skin, by design)
    if [ -n "${QP_STOCK_MD5:-}" ] && [ "$QP_KIND" = dir ] && ! is_mount "$QP_TARGET"; then
      now="$(state "md5sum $QP_TARGET/* 2>/dev/null" | sort -k2 | md5sum | awk '{print $1}')"
      [ "$now" = "$QP_STOCK_MD5" ] || die "stock changed since the snapshot (now $now) — re-run 'snapshot' and 'seed'"
    fi
    if [ "$QP_KIND" = dir ]; then
      skin_flat
      # Same names in, same names out. A missing or extra file is what turns the
      # panel into blank squares, so it is refused rather than tried.
      ( cd "$SKIN" && find . -maxdepth 1 -type f | sort ) > tmp/qp-skin.list
      ( cd "$STOCK" && find . -maxdepth 1 -type f | sort ) > tmp/qp-stock.list
      if ! diff -q tmp/qp-stock.list tmp/qp-skin.list >/dev/null; then
        echo "refusing: the skin's file set differs from the stock set" >&2
        diff tmp/qp-stock.list tmp/qp-skin.list | head -20 >&2
        die "add/remove files until the two lists match exactly"
      fi
    fi

    # Stage on the persistent partition, label it like the stock files, and only
    # then mount. chsmack reads the stock label in snapshot, so this is the app's
    # own label, not a guess.
    state "rm -rf $STAGE; mkdir -p $STAGE" >/dev/null
    if [ "$QP_KIND" = dir ]; then
      tar -czf tmp/qp-skin.tgz -C "$SKIN" .
      sdb -s "$DEV" push tmp/qp-skin.tgz /opt/usr/media/qp-skin.tgz >/dev/null 2>&1 || die "push failed"
      state "tar -xzf /opt/usr/media/qp-skin.tgz -C $STAGE" >/dev/null || die "unpack on the watch failed"
      state "for f in $STAGE/*; do chsmack -a '$QP_LABEL' \"\$f\"; done; chsmack -a '$QP_LABEL' $STAGE" >/dev/null
      staged_ok || die "a staged file does not match the host copy — nothing mounted"
    else
      sdb -s "$DEV" push "$SKIN/$(basename "$QP_TARGET")" "$STAGE/$(basename "$QP_TARGET")" >/dev/null 2>&1 || die "push failed"
      state "chsmack -a '$QP_LABEL' $STAGE/$(basename "$QP_TARGET")" >/dev/null
    fi

    # Repeat binds stack, so clear every earlier one before mounting.
    unmount_all >/dev/null
    state "mount --bind $STAGE $QP_TARGET" >/dev/null || die "mount failed"
    is_mount "$QP_TARGET" || die "mount did not take"

    # Prove what home will read before walking away. If the mount is there but the
    # bytes are not, undo it here rather than leave a panel nobody can explain.
    if [ "$QP_KIND" = dir ] && ! visible_ok; then
      unmount_all >/dev/null
      die "the mount did not show the skin's bytes — unmounted, watch is back on stock"
    fi
    [ "$QP_KIND" = file ] && [ "$(md5_device "$QP_TARGET")" != "$(md5sum "$SKIN/$(basename "$QP_TARGET")" | awk '{print $1}')" ] \
      && { unmount_all >/dev/null; die "the mount did not show the skin's bytes — unmounted, watch is back on stock"; }

    echo "skin mounted over $QP_TARGET"
    echo "stock is untouched; 'tools/quickpanel-skin.sh off' or a reboot puts it back"
    [ "${2:-}" = "--no-reload" ] || reload
    ;;

  off)
    connect || die "watch not reachable through the phone"
    # Find the mounts by their source, not by the env file: the one switch has to
    # work even if this checkout lost its notes.
    found=0
    [ "$(unmount_all)" -gt 0 ] && found=1
    if [ -f "$ENV_FILE" ]; then
      . "$ENV_FILE"
      if [ -n "${QP_TARGET:-}" ] && is_mount "$QP_TARGET"; then
        state "umount $QP_TARGET" >/dev/null; found=1
      fi
      if [ -n "${QP_TARGET:-}" ]; then
        # A patchy unmount is the one thing that would look half-skinned.
        is_mount "$QP_TARGET" && die "still mounted after umount — check 'mount' on the watch"
        if [ -n "${QP_STOCK_MD5:-}" ]; then
          now="$(state "md5sum $QP_TARGET/* 2>/dev/null" | sort -k2 | md5sum | awk '{print $1}')"
          [ "$QP_KIND" = file ] && now="$(md5_device "$QP_TARGET")"
          [ "$now" = "$QP_STOCK_MD5" ] && echo "stock verified: md5 $now" || echo "WARNING: visible md5 $now != stock $QP_STOCK_MD5"
        fi
      fi
    fi
    [ "$found" -eq 1 ] && echo "skin removed" || echo "nothing was mounted"
    [ "${2:-}" = "--no-reload" ] || reload
    ;;

  status)
    connect || die "watch not reachable through the phone"
    [ -f "$ENV_FILE" ] && . "$ENV_FILE"
    [ -n "${QP_TARGET:-}" ] && echo "target: $QP_TARGET (${QP_KIND:-?})" || echo "target: not recorded"
    is_mount "${QP_TARGET:-/nonexistent}" && echo "mounted: yes (skin live)" || echo "mounted: no (stock)"
    m="$(mounts_of_stage)"; [ -n "$m" ] && { echo "mountpoints:"; echo "$m"; }
    if [ -n "${QP_STOCK_MD5:-}" ] && [ -n "${QP_TARGET:-}" ]; then
      now="$(state "md5sum $QP_TARGET/* 2>/dev/null" | sort -k2 | md5sum | awk '{print $1}')"
      [ "$QP_KIND" = file ] && now="$(md5_device "$QP_TARGET")"
      [ "$now" = "$QP_STOCK_MD5" ] && echo "visible: stock" || echo "visible: differs from stock ($now)"
    fi
    ;;

  *)
    sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'
    ;;
esac
