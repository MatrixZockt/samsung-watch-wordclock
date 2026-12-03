#!/usr/bin/env python3
"""Draw the Share launcher icon, with no image library.

The app's screen is a single word -- TAP -- over a link, so the icon is the
other half of that idea: a dot broadcasting three arcs, the near-universal
"tap here" mark. Drawn on a transparent canvas because the launcher masks
icons into a circle; a square plate would show as a dark disc.

    python3 watch-apps/nfc/make-icon.py
"""
import math
import os
import struct
import zlib

SIZE = 512
SS = 3                     # supersamples per axis, for anti-aliased edges

DISC_OUT = (32, 82, 92)
DISC_IN = (46, 112, 122)
WAVE = (238, 250, 252)

CENTRE = (256.0, 256.0)
SRC = (200.0, 318.0)       # the dot the arcs radiate from
ARC_R = (96.0, 148.0, 200.0)
ARC_W = 15.0
ARC_SPAN = (52.0, 128.0)   # degrees, measured from +x, so the waves face up-right


def inside_disc(x, y, cx, cy, r):
    return (x - cx) ** 2 + (y - cy) ** 2 <= r * r


def in_arc(x, y):
    dx, dy = x - SRC[0], y - SRC[1]
    d = math.hypot(dx, dy)
    for r in ARC_R:
        if abs(d - r) > ARC_W / 2.0:
            continue
        ang = math.degrees(math.atan2(-dy, dx))     # screen y grows downward
        if ang < 0:
            ang += 360.0
        if ARC_SPAN[0] <= ang <= ARC_SPAN[1]:
            return True
    return False


def in_dot(x, y):
    return inside_disc(x, y, SRC[0], SRC[1], 26.0)


def sample(x, y):
    """Colour at one point: (r, g, b, a)."""
    if in_dot(x, y) or in_arc(x, y):
        return WAVE[0], WAVE[1], WAVE[2], 255
    if inside_disc(x, y, CENTRE[0], CENTRE[1], 250.0):
        if inside_disc(x, y, CENTRE[0] - 26.0, CENTRE[1] - 30.0, 196.0):
            return DISC_IN[0], DISC_IN[1], DISC_IN[2], 255
        return DISC_OUT[0], DISC_OUT[1], DISC_OUT[2], 255
    return 0, 0, 0, 0


def render():
    rows = []
    offs = [(i + 0.5) / SS for i in range(SS)]
    for py in range(SIZE):
        row = bytearray()
        for px in range(SIZE):
            r = g = b = a = 0
            for sy in offs:
                for sx in offs:
                    sr, sg, sb, sa = sample(px + sx, py + sy)
                    r += sr * sa
                    g += sg * sa
                    b += sb * sa
                    a += sa
            n = SS * SS
            if a:
                row += bytes((r // a, g // a, b // a, a // n))
            else:
                row += b"\0\0\0\0"
        rows.append(bytes(row))
    return rows


def write_png(path, rows):
    raw = b"".join(b"\0" + row for row in rows)

    def chunk(tag, data):
        c = struct.pack(">I", len(data)) + tag + data
        return c + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", struct.pack(">IIBBBBB", SIZE, SIZE, 8, 6, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(raw, 9))
    png += chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(png)


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    os.makedirs(os.path.join(here, "res"), exist_ok=True)
    path = os.path.join(here, "res", "nf.png")
    write_png(path, render())
    print("wrote %s" % path)


if __name__ == "__main__":
    main()
