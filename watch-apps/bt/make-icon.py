#!/usr/bin/env python3
"""Draw the Bluetooth launcher icon, with no image library.

The launcher draws app icons inside a circle, so the rune is drawn on a
transparent canvas and kept inside the safe circle -- the same rule the Weather
and Music icons follow.

    python3 watch-apps/bt/make-icon.py
"""
import math
import os
import struct
import zlib

SIZE = 512
SS = 3                     # supersamples per axis, for anti-aliased edges

INK = (236, 242, 250)
STROKE = 30.0              # half-width of the rune's lines

# The rune, as the classic Bluetooth mark: a vertical stem with a cross at the
# bottom and the two diagonals up to the stem's head.
STEM = ((256.0, 96.0), (256.0, 416.0))
HEAD = ((256.0, 96.0), (352.0, 172.0))
FOOT = ((256.0, 416.0), (352.0, 340.0))
LEG_A = ((352.0, 172.0), (160.0, 340.0))   # upper diagonal, down to the left
LEG_B = ((160.0, 172.0), (352.0, 340.0))   # lower diagonal, up to the right


def seg_dist(px, py, a, b):
    ax, ay = a
    bx, by = b
    dx, dy = bx - ax, by - ay
    L = dx * dx + dy * dy
    t = 0.0 if L == 0 else ((px - ax) * dx + (py - ay) * dy) / L
    t = max(0.0, min(1.0, t))
    cx, cy = ax + t * dx, ay + t * dy
    return math.hypot(px - cx, py - cy)


def on_rune(x, y):
    for a, b in (STEM, HEAD, FOOT, LEG_A, LEG_B):
        if seg_dist(x, y, a, b) <= STROKE:
            return True
    return False


def sample(x, y):
    if on_rune(x, y):
        return INK[0], INK[1], INK[2], 255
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
    out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "res")
    os.makedirs(out, exist_ok=True)
    path = os.path.join(out, "bt.png")
    write_png(path, render())
    print("wrote %s" % path)


if __name__ == "__main__":
    main()
