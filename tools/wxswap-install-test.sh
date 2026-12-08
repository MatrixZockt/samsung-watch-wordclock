#!/bin/sh
# Prove the unit-name selection in tools/wxswap-install.device.sh, without a watch.
#
#   tools/wxswap-install-test.sh
#
# The device installer exists because this firmware's systemd refuses any unit
# name that is not in /etc/systemd/system.d/allowed-units -- silently: `enable`
# and `start` both look fine and nothing ever runs. So the things that must be
# right are the choice of name (never one the firmware ships, never the sound
# guard's host, a fallback when a name will not stay active) and the refusal to
# report success when no name works.
#
# This runs the real script against a sandbox: a fake allow-list, fake firmware
# unit directories, and a stub `systemctl` whose will is chosen per name. No
# watch, no root, no sleeping.
set -u
cd "$(dirname "$0")/.."

SANDBOX=tmp/wxinstall-test
ART="$SANDBOX/art"
UNITS="$SANDBOX/units"
ALLOW="$SANDBOX/allowed-units"
LIBDIRS="$SANDBOX/libdirs"
STATE="$SANDBOX/state"
BIN="$SANDBOX/bin"

rm -rf "$SANDBOX"
mkdir -p "$ART" "$UNITS" "$LIBDIRS" "$STATE" "$BIN"

# An allow-list shaped like the watch's: names the firmware owns, the sound
# guard's host, and free ones. Order is the order the installer will try.
cat > "$ALLOW" <<'EOF'
wifi-direct.service
esim-manager.service
mms.service
esim-server.service
systemd-journald.service
wpa-supplicant.service
EOF
: > "$LIBDIRS/systemd-journald.service"
: > "$LIBDIRS/wpa-supplicant.service"

# Names in `deny` "start" and are then never active, the way an allow-listed name
# that the firmware will not run behaves.
printf 'wifi-direct.service\nesim-manager.service\n' > "$STATE/deny"

cat > "$BIN/systemctl" <<'EOF'
#!/bin/sh
S="$FAKE_STATE"
case "$1" in
  daemon-reload) exit 0 ;;
  enable) mkdir -p "$S/wants"; ln -sfn "/x/$2" "$S/wants/$2"; exit 0 ;;
  disable)
    n="$2"; [ "$n" = --now ] && n="$3"
    rm -f "$S/wants/$n"
    [ "$(cat "$S/active" 2>/dev/null)" = "$n" ] && rm -f "$S/active"
    exit 0 ;;
  restart|start)
    n="$2"
    echo "$n" >> "$S/restarted"
    if grep -qx "$n" "$S/deny" 2>/dev/null; then
      # A refused start takes the unit down: it is not active afterwards, and
      # leaving a stale "active" behind is the exact lie these tests are for.
      [ "$(cat "$S/active" 2>/dev/null)" = "$n" ] && rm -f "$S/active"
      exit 5
    fi
    printf '%s\n' "$n" > "$S/active"; exit 0 ;;
  is-active) [ "$(cat "$S/active" 2>/dev/null)" = "$2" ] && echo active || echo inactive; exit 0 ;;
  is-enabled) echo enabled; exit 0 ;;
esac
exit 0
EOF
chmod 755 "$BIN/systemctl"

: > "$ART/wxswap.sh"
: > "$ART/wxswapd.sh"
: > "$ART/.wxswap.log"

# A dead pair from the old design, to check it is cleared out.
: > "$UNITS/wxswap.timer"
: > "$UNITS/wxswap.service"

pass=0; fail=0
check() {
  if [ "$2" = "$3" ]; then pass=$((pass + 1)); printf 'PASS  %-52s %s\n' "$1" "$2"
  else fail=$((fail + 1)); printf 'FAIL  %-52s got %s, wanted %s\n' "$1" "$3" "$2"; fi
}

run() {
  ART="$ART" UNITS="$UNITS" ALLOW="$ALLOW" LIBDIRS="$LIBDIRS" SETTLE=0 \
  FAKE_STATE="$STATE" PATH="$BIN:$PATH" \
  sh tools/wxswap-install.device.sh
}

OUT="$(run 2>&1)"; RC=$?
echo "$OUT" | sed 's/^/      /'

# Two allowed names were refused, so it must land on the next that is allowed,
# absent from the firmware, and not already hosting a unit.
check "a good run exits 0"                             0 "$RC"
check "chosen unit is the first name that really runs" mms.service "$(cat "$ART/.unit" 2>/dev/null)"
check "only that one unit was written"                 1 "$(ls "$UNITS" | grep -c '\.service$')"
check "the unit file is the one named"                 mms.service "$(ls "$UNITS" | grep '\.service$')"
check "the names that would not run were cleaned up"   0 "$(ls "$UNITS" | grep -cE '^(wifi-direct|esim-manager)\.service$')"
check "the dead wxswap.timer is gone"                  0 "$(ls "$UNITS" | grep -c '^wxswap\.timer$')"
check "the dead wxswap.service is gone"                0 "$(ls "$UNITS" | grep -c '^wxswap\.service$')"
check "the sound guard's host was left alone"          0 "$(ls "$UNITS" | grep -c '^esim-server\.service$')"
check "a name the firmware ships was not taken"        0 "$(ls "$UNITS" | grep -cE '^(systemd-journald|wpa-supplicant)\.service$')"
# -L, not -e: a symlink whose target the stub never materialised is still a real
# enable link.
check "it is enabled for boot"                         "yes" "$([ -L "$STATE/wants/mms.service" ] && echo yes || echo no)"
check "it reports itself as running"                   "yes" "$(echo "$OUT" | grep -q 'unit=mms.service active=active' && echo yes || echo no)"
check "the unit says what it really is"                "yes" "$(grep -q 'Word clock weather' "$UNITS/mms.service" && echo yes || echo no)"
check "the unit restarts itself"                       "yes" "$(grep -q '^Restart=always' "$UNITS/mms.service" && echo yes || echo no)"
check "the unit runs the on-watch loop"                "yes" "$(grep -q "ExecStart=/bin/sh $ART/wxswapd.sh" "$UNITS/mms.service" && echo yes || echo no)"

# A rerun must repair, not migrate: same name, restarted, still one unit file.
OUT="$(run 2>&1)"; RC=$?
check "a rerun keeps the chosen name"                  mms.service "$(cat "$ART/.unit" 2>/dev/null)"
check "a rerun restarts rather than re-picks"          "yes" "$(echo "$OUT" | grep -q 'hosted as mms.service (restarted)' && echo yes || echo no)"
check "a rerun does not add a second unit"             1 "$(ls "$UNITS" | grep -c '\.service$')"

# Nothing in the allow-list will run: say so, and leave no stamp claiming a
# working install -- the failure this whole script exists to stop.
printf 'wifi-direct.service\nesim-manager.service\nmms.service\n' > "$STATE/deny"
rm -f "$ART/.unit"
OUT="$(run 2>&1)"; RC=$?
check "a hopeless install exits nonzero"               1 "$RC"
check "and says why"                                   "yes" "$(echo "$OUT" | grep -q 'FAILED: no allowed unit name' && echo yes || echo no)"
check "and leaves no stamp behind"                     "" "$(cat "$ART/.unit" 2>/dev/null)"
check "and no half-written unit"                       0 "$(ls "$UNITS" | grep -c '\.service$')"

printf '%s of %s passed, %s failed\n' "$pass" "$((pass + fail))" "$fail"
[ "$fail" = 0 ] || exit 1
