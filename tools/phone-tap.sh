#!/bin/sh
# Tap a control on the USB-attached phone by its visible label.
#
#   tools/phone-tap.sh Connect
#   tools/phone-tap.sh "App notifications"
#
# Blind coordinates are what made earlier attempts land in the wrong app: the
# screens scroll, keyboards appear and a foreground app can take over between
# the screenshot and the tap. This resolves the label to its real bounds through
# uiautomator and taps the centre, re-dumping first so the numbers are current.
set -eu
cd "$(dirname "$0")/.."

ADB="${ADB:-${ANDROID_HOME:-$HOME/Android/Sdk}/platform-tools/adb}"
[ -x "$ADB" ] || ADB="$(command -v adb)"
LABEL="${1:?usage: $0 <label>  (matches text or content-desc, substring)}"

"$ADB" shell 'uiautomator dump /sdcard/ui.xml >/dev/null 2>&1' >/dev/null 2>&1
"$ADB" shell 'cat /sdcard/ui.xml' 2>/dev/null | tr -d '\r' > tmp/ui.xml

XY=$(python3 - "$LABEL" <<'PY'
import re, sys
want = sys.argv[1].lower()
data = open('tmp/ui.xml', encoding='utf-8', errors='replace').read()
best = None
for m in re.finditer(r'<node[^>]*>', data):
    tag = m.group(0)
    def attr(name):
        a = re.search(r'%s="([^"]*)"' % name, tag)
        return a.group(1) if a else ''
    label = (attr('text') or attr('content-desc')).strip()
    if not label or want not in label.lower():
        continue
    b = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', tag)
    if not b:
        continue
    x1, y1, x2, y2 = map(int, b.groups())
    if x2 <= x1 or y2 <= y1:
        continue
    # the tightest match wins, so a row inside a list beats the whole list
    area = (x2 - x1) * (y2 - y1)
    if best is None or area < best[0]:
        best = (area, (x1 + x2) // 2, (y1 + y2) // 2, label)
if best:
    print(best[1], best[2], best[3])
PY
)

[ -n "${XY:-}" ] || { echo "no control matching '$LABEL' on screen" >&2; exit 1; }
set -- $XY
echo "tap '$3' at $1,$2"
"$ADB" shell "input tap $1 $2" >/dev/null 2>&1
