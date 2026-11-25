#!/usr/bin/env python3
"""Draw the Weather launcher icon, with no image library.

The watch launcher shows app icons inside a circle, so the icon is drawn on a
transparent canvas with everything inside the safe circle: the old square black
plate showed as a dark disc on the watch.

The shapes match what the app draws at runtime (src/wxdraw.h): a warm sun with
rays behind a soft white cloud.

    python3 watch-apps/weather/make-icon.py
"""
import math
import os
import struct
import zlib

SIZE = 512
SS = 3                     # supersamples per axis, for anti-aliased edges

SUN = (255, 196, 92)
SUN_RAY = (255, 176, 64)
CLOUD = (234, 240, 246)

SUN_C = (300.0, 196.0)
SUN_R = 96.0
RAY_R1 = SUN_R + 14.0
RAY_R2 = SUN_R + 52.0
RAY_HALF_WIDTH = 9.0       # px, at the middle of the ray


def inside_disc(x, y, cx, cy, r):
    return (x - cx) ** 2 + (y - cy) ** 2 <= r * r


def on_ray(x, y):
    dx, dy = x - SUN_C[0], y - SUN_C[1]
    d = math.hypot(dx, dy)
    if not (RAY_R1 <= d <= RAY_R2):
        return False
    # Only the upper three rays. The side rays sat level with the sun's middle
    # and read as detached orange dashes, and the lower ones were covered by the
    # cloud anyway.
    up = math.degrees(math.atan2(dx, -dy))   # 0 = straight up, 90 = right
    if not (-55.0 <= up <= 55.0):
        return False
    a = math.degrees(math.atan2(dy, dx)) % 45.0
    return min(a, 45.0 - a) * math.pi / 180.0 * d <= RAY_HALF_WIDTH


def in_cloud(x, y):
    """Three lobes and a wide base disc: a cloud with no straight edges."""
    return (inside_disc(x, y, 292, 352, 108) or
            inside_disc(x, y, 206, 342, 70) or
            inside_disc(x, y, 392, 348, 64))


def sample(x, y):
    """Colour at one point: (r, g, b, a)."""
    if in_cloud(x, y):
        return CLOUD[0], CLOUD[1], CLOUD[2], 255
    if inside_disc(x, y, SUN_C[0], SUN_C[1], SUN_R):
        return SUN[0], SUN[1], SUN[2], 255
    if on_ray(x, y):
        return SUN_RAY[0], SUN_RAY[1], SUN_RAY[2], 255
    return 0, 0, 0, 0


def render():
    rows = []
    offs = [ (i + 0.5) / SS for i in range(SS) ]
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
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "res", "wx.png")
    write_png(path, render())
    print("wrote %s" % path)


if __name__ == "__main__":
    main()
