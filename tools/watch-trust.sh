#!/bin/sh
# Make the watch accept our own distributor signature, then keep it that way
# across reboots.
#
#   tools/watch-trust.sh           # create/refresh the trust and mount it
#   tools/watch-trust.sh --status  # show whether the mounts are live
#
# Why this exists: pkgmgr demands TWO signatures — author and distributor — and
# the distributor chain must root at a CA the device already carries
# (/usr/share/ca-certificates/tizen). Samsung's distributor certificate issued
# through Certificate Extension roots at "VD DEVELOPER Public Root Class", which
# this eng firmware does NOT ship, so a Samsung-signed TPK fails with
# "Invalid certificate chain <-3>". The Tizen test distributor keystores in the
# SDK are password-protected by Tizen and cannot be opened.
#
# So we mint our own root + CA + distributor leaf and make the device trust that
# root. /usr is read-only, so the store and its fingerprint lists are shadowed
# with bind mounts from /opt (writable, survives reboots).
#
# What it changes on the device, and how to undo it:
#   mount --bind /opt/usr/media/wxtrust/store /usr/share/ca-certificates/tizen
#   mount --bind /opt/usr/media/wxtrust/fp    /usr/share/ca-certificates/fingerprint
# Undo: umount both paths (also undone by a reboot). Nothing is overwritten on
# disk: the originals are copied into /opt/usr/media/wxtrust before mounting.
# The only extra trusted root is tmp/wxtrust/root.pem, a local key that never
# leaves this machine and the watch.
#
# The author signature still uses the real Samsung author certificate, whose
# chain roots at Tizen_Developers_Root_Class.pem — already trusted, so the
# author side needs no help.
set -eu
cd "$(dirname "$0")/.."

W=/tmp/wxtrust
REMOTE=/opt/usr/media/wxtrust
FP_DIR=/usr/share/ca-certificates/fingerprint
STORE_DIR=/usr/share/ca-certificates/tizen

DEV="${WATCH_DEV:-$(timeout 20 sdb devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')}"
[ -n "$DEV" ] || { echo "no watch on sdb: run tools/watch-relay.sh first" >&2; exit 1; }
d() { timeout 60 sdb -s "$DEV" "$@"; }

if [ "${1:-}" = "--status" ]; then
  d shell "mount | grep -c 'ca-certificates'" 2>/dev/null | tr -d '\r'
  exit 0
fi

mkdir -p "$W/store" "$W/fp"
d shell "mkdir -p $REMOTE/store $REMOTE/fp" >/dev/null 2>&1

# 1. Our distributor identity (kept in /tmp: it is a throwaway local trust anchor).
if [ ! -f "$W/dist3.p12" ]; then
  ( cd "$W"
    openssl genrsa -out root.key 2048 2>/dev/null
    openssl req -x509 -new -key root.key -sha256 -days 3650 -out root.pem \
      -subj "/C=KR/O=Matrix Local Trust/CN=Matrix Watch Trust Root" \
      -addext "basicConstraints=critical,CA:TRUE" \
      -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null
    openssl genrsa -out ca.key 2048 2>/dev/null
    openssl req -new -key ca.key -out ca.csr -subj "/C=KR/O=Matrix Local Trust/CN=Matrix Watch Distributor CA" 2>/dev/null
    printf 'basicConstraints=critical,CA:TRUE,pathlen:0\nkeyUsage=critical,keyCertSign,cRLSign\n' > ca.ext
    openssl x509 -req -in ca.csr -CA root.pem -CAkey root.key -CAcreateserial \
      -out ca.pem -days 3650 -sha256 -extfile ca.ext 2>/dev/null
    openssl genrsa -out leaf.key 2048 2>/dev/null
    openssl req -new -key leaf.key -out leaf.csr -subj "/C=KR/O=Matrix Local Trust/CN=Matrix Watch Distributor" 2>/dev/null
    printf 'basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=codeSigning\n' > leaf.ext
    openssl x509 -req -in leaf.csr -CA ca.pem -CAkey ca.key -CAcreateserial \
      -out leaf.pem -days 3000 -sha256 -extfile leaf.ext 2>/dev/null
    cat leaf.pem ca.pem root.pem > chain3.pem
    # 3-cert chain: the leaf, our CA and the root itself. Shipping the root in the
    # signature means pkgmgr does not have to find it in its system store to build
    # the chain, which is what kept failing before.
    openssl pkcs12 -export -legacy -inkey leaf.key -in leaf.pem -certfile chain3.pem \
      -out dist3.p12 -passout pass:${TIZEN_DIST_PASSWORD:-localdev} -name localwatch 2>/dev/null
  )
  echo "minted local distributor identity in $W"
fi

# 2. Shadow the CA store: every system root plus ours.
if [ "$(ls "$W/store" | wc -l)" -lt 30 ]; then
  for f in $(d shell "ls $STORE_DIR" 2>/dev/null | tr -d '\r'); do
    [ -f "$W/store/$f" ] || d pull "$STORE_DIR/$f" "$W/store/$f" >/dev/null 2>&1
  done
fi
cp -f "$W/root.pem" "$W/store/root.pem"

# 3. Shadow the fingerprint lists, adding our root to every distributor-capable
#    domain. tizen-developer is deliberately left alone: pkgmgr rejects a
#    distributor signature whose root sits in the developer domain.
if [ ! -f "$W/fp/fingerprint_list.xml" ]; then
  for f in fingerprint_list.xml fingerprint_list_ext.xml fingerprint_list.xsd; do
    d pull "$FP_DIR/$f" "$W/fp/$f" >/dev/null 2>&1
  done
fi
SHA1="$(openssl x509 -in "$W/root.pem" -outform DER | openssl dgst -sha1 -hex | sed 's/.*= //; s/\(..\)/\1:/g; s/:$//' | tr 'a-f' 'A-F')"
printf '%s\n' "$SHA1" > "$W/root.sha1"
python3 - "$W" "$SHA1" <<'EOF'
import sys, os
w, sha1 = sys.argv[1], sys.argv[2]
for name in ('fingerprint_list.xml', 'fingerprint_list_ext.xml'):
    p = os.path.join(w, 'fp', name)
    t = open(p).read()
    for dom in ('tizen-distributor', 'tizen-public', 'tizen-partner', 'tizen-platform'):
        tag = '<CertificateDomain name="%s">' % dom
        if tag in t and sha1 not in t.split(tag)[1].split('</CertificateDomain>')[0]:
            t = t.replace(tag, tag + '<FingerprintSHA1>%s</FingerprintSHA1>' % sha1, 1)
        elif tag not in t:
            t = t.replace('</CertificateSet>', '    %s<FingerprintSHA1>%s</FingerprintSHA1></CertificateDomain>\n</CertificateSet>' % (tag, sha1))
    open(p, 'w').write(t)
EOF

# 4. Push and mount. The xsd matters: without it vcore fails with "Unknown error".
d push "$W/store/." "$REMOTE/store" >/dev/null 2>&1
d push "$W/fp/." "$REMOTE/fp" >/dev/null 2>&1
d shell "umount $STORE_DIR 2>/dev/null; umount $FP_DIR 2>/dev/null; \
         mount --bind $REMOTE/store $STORE_DIR && mount --bind $REMOTE/fp $FP_DIR && \
         echo mounted: \$(ls $STORE_DIR | wc -l) roots, \$(grep -c $SHA1 $FP_DIR/fingerprint_list.xml) fingerprint refs" 2>&1 | tr -d '\r'
