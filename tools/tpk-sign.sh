#!/bin/sh
# Package and sign a native watch app into an installable TPK.
#
#   TIZEN_CERT_PASSWORD='...' tools/tpk-sign.sh watch-apps/weather watch-apps/weather/org.matrix.wx-1.0.0-arm.tpk
#
# The app directory must already contain a built binary and the manifest:
#   tizen-manifest.xml, bin/<exec>, res/<icon>.png
# Build it first with tools/watch-app-build.sh.
#
# Two signatures are mandatory (pkgmgr: "Author or distribuor signature is
# missing"):
#   author       -> the real Samsung author certificate, chain roots at
#                   Tizen_Developers_Root_Class.pem, which the watch trusts.
#   distributor  -> the local distributor identity from tools/watch-trust.sh,
#                   because Samsung's VD distributor chain roots at a CA this
#                   firmware does not ship.
#
# TIZEN_CERT_PASSWORD is the author keystore password. It is read from the
# environment, or from <cert-dir>/password (0600, under tmp/, which is
# gitignored), and written to a 0600 file under tmp/ that is deleted on exit, so
# it never lands in the repo.
#
# Author keystore: the certificate the watch trusts. The Samsung Certificate
# Extension keystore in ~/SamsungCertificate cannot be opened any more (its
# password was never written down), and pkgmgr identifies a package by its author
# certificate, so an update signed by a different one is refused with
# "Package with the same id and different certificate has been already
# installed". The working keystore is tmp/certs/author.p12: leaf CN=matrix issued
# by Tizen Developers CA, root Tizen Developers Root Class, which this firmware
# trusts (proved by installing a throwaway package id with it). Packages signed
# with it need `pkgcmd -u` before the first install, because the currently
# installed build carries the old certificate.
set -eu
cd "$(dirname "$0")/.."

APP="${1:-}"; OUT="${2:-}"
[ -n "$APP" ] && [ -n "$OUT" ] || { echo "usage: $0 <app-dir> <out.tpk>" >&2; exit 2; }
[ -f "$APP/tizen-manifest.xml" ] || { echo "$APP: no tizen-manifest.xml" >&2; exit 1; }

SDK="${TIZEN_SDK:-$HOME/tizen-studio}"
# The local developer-chain keystore is preferred when present (see the header:
# the Samsung Certificate Extension keystore's password is not recoverable).
if [ -z "${TIZEN_CERT_DIR:-}" ] && [ -f tmp/certs/author.p12 ]; then
  TIZEN_CERT_DIR="$PWD/tmp/certs"
fi
CERT="${TIZEN_CERT_DIR:-$HOME/SamsungCertificate/tizen_watch}"
AUTH="$CERT/author.p12"
DIST="${TIZEN_DIST_P12:-/tmp/wxtrust/dist3.p12}"
# The password may come from the environment, or from the 0600 file beside the
# keystore (tmp/ is gitignored, so it never reaches the repo).
if [ -z "${TIZEN_CERT_PASSWORD:-}" ] && [ -f "${CERT%/}/password" ]; then
  TIZEN_CERT_PASSWORD="$(tr -d '\r\n' < "${CERT%/}/password")"
fi
: "${TIZEN_CERT_PASSWORD:?set TIZEN_CERT_PASSWORD, or put the keystore password in <cert-dir>/password}"
[ -f "$AUTH" ] || { echo "no author keystore: $AUTH" >&2; exit 1; }
[ -f "$DIST" ] || { echo "no local distributor keystore: $DIST (run tools/watch-trust.sh first)" >&2; exit 1; }

WORK="$(mktemp -d "$PWD/tmp/tpksign.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# Fresh copy, so an older signature in the app dir can never travel along. A
# stale signature is what "An unsigned file was found <-5>" looks like: the
# signature no longer covers what is in the zip.
mkdir -p "$WORK/pkg"
# shared/ carries the widget picker art: widget_service looks for the preview at
# <pkg>/shared/res/<locale>/<preview> (and falls back to shared/res), not in res/.
( cd "$APP" && tar cf - tizen-manifest.xml bin res shared 2>/dev/null ) | ( cd "$WORK/pkg" && tar xf - )
# An icon named in the manifest has to exist at shared/res/, not only at res/.
# pkgmgr resolves <icon>wx.png</icon> to <pkg>/shared/res/wx.png and stores that
# path in /opt/dbspace/.pkgmgr_parser.db; if the file is not there the launcher's
# image load fails and it draws its grey "unknown app" placeholder (w-home's
# res/images/unknown.png) in the app list -- the icon looks blank or wrong while
# the file sits in the package all along. res/ stays, because the app's own code
# and older tooling read it from there.
for icon in $(sed -n 's|.*<icon>\([^<]*\)</icon>.*|\1|p' "$APP/tizen-manifest.xml"); do
  case "$icon" in */*) continue ;; esac
  [ -f "$APP/res/$icon" ] || continue
  mkdir -p "$WORK/pkg/shared/res"
  cp "$APP/res/$icon" "$WORK/pkg/shared/res/$icon"
done

# watch-app-build.sh leaves the binary in build/, so accept either layout.
if [ ! -d "$WORK/pkg/bin" ] && [ -f "$APP/build/wxapp" ]; then
  mkdir -p "$WORK/pkg/bin"
  cp "$APP/build/wxapp" "$WORK/pkg/bin/wxapp"
fi
[ -x "$WORK/pkg/bin/$(ls "$WORK/pkg/bin" 2>/dev/null | head -1)" ] || chmod +x "$WORK/pkg/bin/"* 2>/dev/null || true

cat > "$WORK/profiles.xml" <<EOF
<?xml version="1.0" encoding="UTF-8" standalone="no"?>
<profiles active="local" version="3.1">
<profile name="local">
<profileitem ca="" distributor="0" key="$AUTH" password="$TIZEN_CERT_PASSWORD" rootca=""/>
<profileitem ca="" distributor="1" key="$DIST" password="${TIZEN_DIST_PASSWORD:-localdev}" rootca=""/>
<profileitem ca="" distributor="2" key="" password="" rootca=""/>
</profile>
</profiles>
EOF
chmod 600 "$WORK/profiles.xml"

# The signer is a Tizen Studio library, so it needs that JDK and its jars.
JAVA="$SDK/jdk/bin/java"; JAVAC="$SDK/jdk/bin/javac"
LIBS="$SDK/tools/ide/lib-ncli"
[ -x "$JAVA" ] || { echo "no JDK at $JAVA" >&2; exit 1; }
mkdir -p "$WORK/classes"
"$JAVAC" -cp "$(ls "$LIBS"/*.jar | tr '\n' ':')" -d "$WORK/classes" tools/signer/SignTpk.java
mkdir -p "$WORK/out"
( cd "$WORK" && "$JAVA" -cp "$(ls "$LIBS"/*.jar | tr '\n' ':')$WORK/classes" SignTpk \
  "$WORK/pkg" "$WORK/pkg" "$WORK/out" "$WORK/profiles.xml" local >"$WORK/sign.log" 2>&1 ) || {
    echo "signing failed:" >&2; grep -vE 'DEBUG|TRACE|INFO' "$WORK/sign.log" | tail -5 >&2; exit 1; }

# The Tizen signer also writes a hidden .sign/ copy of both signatures; pkgmgr
# rejects the package as "unsigned file" if it is present in the zip.
python3 - "$WORK/pkg" "$OUT" <<'EOF'
import os, sys, zipfile
pkg, out = sys.argv[1], sys.argv[2]
files = []
for root, dirs, names in os.walk(pkg):
    dirs[:] = [d for d in dirs if not d.startswith('.')]
    for n in names:
        p = os.path.relpath(os.path.join(root, n), pkg)
        if not p.startswith('.'):
            files.append(p)
files.sort()
for need in ('author-signature.xml', 'signature1.xml'):
    if need not in files:
        sys.exit('signer produced no %s' % need)
with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
    for p in files:
        z.write(os.path.join(pkg, p), p)
print('signed %s (%d files, %d bytes)' % (out, len(files), os.path.getsize(out)))
EOF
