#!/usr/bin/env bash
# Package the word-clock face into a Tizen .wgt, ready to install.
#
#   tools/build-face.sh            # build wordclock/dist/wordclock.wgt
#   tools/build-face.sh install    # build, then try to install it on the watch
#
# No zip, no Tizen Studio, no signing keys needed to BUILD: the package is a
# plain zip of the manifest, the icon and the face itself.
#
# Installing is the hard part and it is not a bug in this script: Tizen only
# accepts packages carrying a signature Samsung will no longer issue, so the
# watch answers `Check certificate error [-12]` for anything we build here.
# `install` prints exactly that when it happens instead of pretending.

set -uo pipefail

SDB="${SDB:-$HOME/.local/bin/sdb}"
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
FACE="$ROOT/wordclock"
DIST="$FACE/dist"
OUT="$DIST/wordclock.wgt"

log() { printf '%s\n' "$*"; }
die() { log ""; log "FAILED: $*"; exit 1; }

[ -f "$FACE/tizen-manifest.xml" ] || die "missing $FACE/tizen-manifest.xml"
[ -f "$FACE/index.html" ]         || die "missing $FACE/index.html"

mkdir -p "$DIST"
rm -f "$OUT"

python3 - "$FACE" "$OUT" <<'PY'
import html, os, re, sys, zipfile

face, out = sys.argv[1], sys.argv[2]

# ---- the package: only what the watch needs -------------------------------
# The preview page and the build output must not end up inside the .wgt.
include = ["tizen-manifest.xml", "index.html", "icon.png"]
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    for name in include:
        path = os.path.join(face, name)
        if not os.path.isfile(path):
            sys.exit("missing file: " + path)
        z.write(path, name)
print("built %s (%d bytes)" % (out, os.path.getsize(out)))

# ---- the preview: the same face, framed as a round watch -------------------
# The face markup, its scoped style block and its script are lifted straight
# out of index.html and inlined, so preview.html is one self-contained file
# with no iframe and no sibling files to break.
with open(os.path.join(face, "index.html"), encoding="utf-8") as f:
    src = f.read()

styles = re.findall(r"<style>(.*?)</style>", src, re.S)
if len(styles) < 2:
    sys.exit("index.html must keep two <style> blocks: page, then face")
face_style = styles[1]

script = re.search(r"<script>(.*?)</script>", src, re.S)
if not script:
    sys.exit("index.html has no face script")

body = re.search(r"<body>(.*?)</body>", src, re.S).group(1)
body = re.sub(r"<script>.*?</script>", "", body, flags=re.S).strip()

preview = """<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>Word Clock — watch preview</title>
<style>
  html, body {{ margin: 0; padding: 0; min-height: 100%; background: #0a0a0b;
    font-family: "Helvetica Neue", Arial, sans-serif; }}
  body {{ display: flex; flex-direction: column; align-items: center;
    justify-content: center; min-height: 100vh; gap: 40px; }}
  .watch {{ position: relative; width: 360px; height: 360px;
    transform: scale(1.30); transform-origin: center; }}
  .screen {{ position: absolute; inset: 0; border-radius: 50%; overflow: hidden;
    background: #000;
    box-shadow: 0 0 0 9px #17171a, 0 0 0 10px #34343a, 0 0 0 11px #101012,
                0 26px 70px rgba(0, 0, 0, 0.9); }}
  .btn {{ position: absolute; right: -14px; width: 10px; border-radius: 3px;
    background: #232327; box-shadow: inset 0 0 0 1px #33333a; }}
  .btn.one {{ top: 118px; height: 46px; }}
  .btn.two {{ top: 176px; height: 30px; }}
  .caption {{ font-size: 11px; letter-spacing: 0.14em; text-transform: uppercase;
    color: #4a4a50; }}
  {face_style}
</style></head>
<body>
  <div class="watch">
    <div class="screen">{body}</div>
    <div class="btn one"></div><div class="btn two"></div>
  </div>
  <div class="caption">SM-R800 &middot; 360 &times; 360 &middot; word clock</div>
  <script>{script}</script>
</body></html>
""".format(face_style=face_style, body=body, script=script.group(1))

with open(os.path.join(face, "preview.html"), "w", encoding="utf-8") as f:
    f.write(preview)
print("wrote %s (%d bytes)" % (os.path.join(face, "preview.html"), len(preview)))
PY
[ -f "$OUT" ] || die "could not build the package"
python3 -c "import zipfile,sys; print('contents:', ' '.join(zipfile.ZipFile(sys.argv[1]).namelist()))" "$OUT"

if [ "${1:-}" = "install" ]; then
  serial="$("$SDB" devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')"
  [ -n "$serial" ] || die "no authorised watch session — run tools/watch-connect.sh first"

  log ""
  log "pushing to the watch…"
  "$SDB" -s "$serial" push "$OUT" /opt/usr/media/wordclock.wgt >/dev/null 2>&1 \
    || die "push failed"

  log "installing…"
  result="$("$SDB" -s "$serial" shell "pkgcmd -i -t wgt -p /opt/usr/media/wordclock.wgt -w" 2>&1 | tr -d '\r')"
  "$SDB" -s "$serial" shell "rm -f /opt/usr/media/wordclock.wgt" >/dev/null 2>&1
  printf '%s\n' "$result" | grep -E 'processing result|error' || true

  if printf '%s' "$result" | grep -q 'key\[end\] val\[ok\]'; then
    log ""
    log "installed. Long-press the watch face and swipe to "Word Clock"."
  else
    log ""
    log "rejected by the watch — this is the expected result for an unsigned"
    log "package. The .wgt is valid and stays in $OUT; it becomes installable"
    log "only with a Samsung-signed certificate (no longer issued) or root."
  fi
fi
