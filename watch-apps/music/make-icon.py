#!/usr/bin/env python3
"""Draw the Music launcher icon, with no image library.

The Music app's own screen draws a thin progress ring around a play glyph on
black, so the icon is the same idea, in one colour: a disc, a hairline ring and
a quarter note. Drawn on a transparent canvas because the launcher masks icons
into a circle -- a square plate shows up as a dark disc.

    python3 watch-apps/music/make-icon.py
"""
import math
import os
import struct
import zlib

SIZE = 512
SS = 3                     # supersamples per axis, for anti-aliased edges

DISC_OUT = (58, 74, 140)
DISC_IN = (86, 105, 184)
NOTE = (242, 246, 252)

CENTRE = (256.0, 256.0)


def inside_disc(x, y, cx, cy, r):
    return (x - cx) ** 2 + (y - cy) ** 2 <= r * r


def in_note_head(x, y):
    # a slightly tilted ellipse reads as a real note head, an axis-aligned one
    # reads as a blob
    cx, cy = 218.0, 344.0
    ang = math.radians(-20)
    dx, dy = x - cx, y - cy
    rx = dx * math.cos(ang) - dy * math.sin(ang)
    ry = dx * math.sin(ang) + dy * math.cos(ang)
    return (rx / 66.0) ** 2 + (ry / 48.0) ** 2 <= 1.0


def in_stem(x, y):
    # leans right to line up with the inner edge of the head
    if not (186.0 <= y <= 356.0):
        return False
    lean = (356.0 - y) * 0.06
    return 276.0 + lean <= x <= 294.0 + lean


def in_ring(x, y):
    """A hairline ring inside the disc: the app's own progress circle."""
    d = math.hypot(x - CENTRE[0], y - CENTRE[1])
    return 216.0 <= d <= 221.0


def sample(x, y):
    """Colour at one point: (r, g, b, a)."""
    if in_note_head(x, y) or in_stem(x, y):
        return NOTE[0], NOTE[1], NOTE[2], 255
    if in_ring(x, y):
        return NOTE[0], NOTE[1], NOTE[2], 70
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
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "res", "mu.png")
    write_png(path, render())
    print("wrote %s" % path)


if __name__ == "__main__":
    main()
