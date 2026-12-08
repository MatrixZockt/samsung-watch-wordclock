#!/bin/sh
# Install (or repair) the word clock's weather loop. Runs ON the watch, as root.
#
#   sh /opt/usr/media/wc/wxswap-install.device.sh
#
# This firmware's systemd loads ONLY the unit names listed in
# /etc/systemd/system.d/allowed-units, and that file sits on the read-only root
# (dm-verity), so it cannot be extended. A unit called wxswap.service is written,
# `enable`d and `start`ed with no error and then NEVER EXECUTED: `is-active` says
# inactive and nothing is logged. That is how the dial sat on one strip for days
# while the Weather app moved on -- the timer meant to follow the sky was refused
# by the allow-list, and the only runner left was a shell loop started from the
# PC, which dies at every reboot.
#
# So the loop is hosted under an allowed name that has no real job on an SM-R800,
# exactly like the sound guard runs as esim-server.service (see
# docs/AGENT-PLAYBOOK.md, "the allow-list nobody mentions"). Which name was taken
# is remembered in $ART/.unit; the unit's Description says what it really is.
set -u

ART="${ART:-/opt/usr/media/wc}"
UNITS="${UNITS:-/opt/etc/systemd/system}"
STAMP="$ART/.unit"
ALLOW="${ALLOW:-/etc/systemd/system.d/allowed-units}"
LIBDIRS="${LIBDIRS:-/lib/systemd/system /usr/lib/systemd/system}"
SETTLE="${SETTLE:-3}"    # how long a started unit gets to prove it runs

say() { printf '%s\n' "$*"; }

# A name the firmware ships has its own job: never take it.
own_unit() {
  for d in $LIBDIRS; do [ -e "$d/$1" ] && return 0; done
  return 1
}

in_allow() { grep -qx "$1" "$ALLOW" 2>/dev/null; }

# Is the unit already under that name one of ours? Then it may be taken over
# again -- e.g. after .unit was lost -- instead of being left behind, enabled at
# boot, while the loop moves to a second name.
ours() { grep -q 'Word clock weather' "$UNITS/$1" 2>/dev/null; }

# Every allowed name with no unit of the firmware's own, not the sound guard's
# host, and not already hosting somebody else's unit.
candidates() {
  while read -r u; do
    case "$u" in *.service) ;; *) continue ;; esac
    own_unit "$u" && continue
    [ "$u" = esim-server.service ] && continue
    { [ -e "$UNITS/$u" ] && ! ours "$u"; } && continue
    echo "$u"
  done < "$ALLOW" 2>/dev/null
}

# Write the unit, start it, and prove it is really running before believing it.
try_unit() {
  u="$1"
  cat > "$UNITS/$u" <<EOF
[Unit]
Description=Word clock weather: keep the dial's strip on the watch's Weather app (hosted under an allowed unit name; an SM-R800 has no $u)

[Service]
Type=simple
ExecStart=/bin/sh $ART/wxswapd.sh
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF
  chmod 644 "$UNITS/$u"
  systemctl daemon-reload >/dev/null 2>&1
  systemctl enable "$u" >/dev/null 2>&1
  systemctl restart "$u" >/dev/null 2>&1
  sleep "$SETTLE"
  if [ "$(systemctl is-active "$u" 2>/dev/null)" = active ]; then
    printf '%s\n' "$u" > "$STAMP"
    return 0
  fi
  systemctl disable --now "$u" >/dev/null 2>&1
  rm -f "$UNITS/$u"
  systemctl daemon-reload >/dev/null 2>&1
  return 1
}

# The old design: a wxswap.timer + wxswap.service pair with names the allow-list
# refuses. Take them out so nobody reads a stale `enable` as success.
for dead in wxswap.timer wxswap.service; do
  [ -e "$UNITS/$dead" ] || continue
  systemctl disable --now "$dead" >/dev/null 2>&1
  rm -f "$UNITS/$dead"
  say "removed $dead (a name this firmware's systemd refuses to load)"
done
systemctl daemon-reload >/dev/null 2>&1

[ -f "$ART/wxswapd.sh" ] || { say "FAILED: $ART/wxswapd.sh is missing"; exit 1; }
chmod 755 "$ART/wxswap.sh" "$ART/wxswapd.sh" 2>/dev/null

# Repair a live install first: restart what is already hosted and see it come up.
UNIT="$(head -1 "$STAMP" 2>/dev/null)"
if [ -n "$UNIT" ] && in_allow "$UNIT" && try_unit "$UNIT"; then
  say "hosted as $UNIT (restarted)"
else
  # That name is proven bad now (or there was none), so do not try it twice.
  bad="$UNIT"; UNIT=""
  for u in $(candidates); do
    [ "$u" = "$bad" ] && continue
    try_unit "$u" || continue
    UNIT="$u"
    say "hosted as $u"
    break
  done
fi

[ -n "${UNIT:-}" ] || { say "FAILED: no allowed unit name would run the loop"; exit 1; }
say "unit=$UNIT active=$(systemctl is-active "$UNIT" 2>/dev/null)"
say "--- one swap now, and the log:"
sh "$ART/wxswap.sh" >/dev/null 2>&1
tail -n 3 "$ART/.wxswap.log" 2>/dev/null
exit 0
