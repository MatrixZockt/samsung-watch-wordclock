#!/usr/bin/env python3
"""Check the Clock app's button rectangles against the round 360 px panel.

    tools/clock-layout.py tmp/clock-log.txt

Reads the `rect <action> X,Y WxH` lines that `probeall` writes (see
tools/clock-cmd.sh) and reports any whose corners fall outside the glass. The
circle is the whole point: a rectangle that fits comfortably at the vertical
middle is clipped at the top or bottom edge, and there is no way to notice that
from the code alone.
"""
import re
import sys

RADIUS = 180.0        # the panel is a 360 px circle
SAFE = 172.0          # what we hold the layout to: 8 px in from the glass
CX = CY = 180.0

LINE = re.compile(r"rect (\S+) (-?\d+),(-?\d+) (\d+)x(\d+)")


def drawn(x, y, w, h):
    """Farthest painted point of the control, not of its hit box.

    Every control in the app is drawn as a capsule (panel()) or a disc
    (round_button()), so its outline is a stadium: two semicircles of radius
    h/2 joined by straight sides. The box corners are hit area only and are
    never painted, so measuring them flags a pill whose ends are comfortably on
    the glass. The disc is reported as a square hit box, which this treats as a
    slightly larger capsule -- a 4 px conservative margin, not a wrong answer.
    """
    r = min(h / 2.0, w / 2.0)
    return max(((cx - CX) ** 2 + (cy - CY) ** 2) ** 0.5 + r
               for cx, cy in ((x + r, y + h / 2.0), (x + w - r, y + h / 2.0)))


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    text = open(sys.argv[1], encoding="utf-8", errors="replace").read()

    seen, worst, bad = [], 0.0, 0
    for act, x, y, w, h in LINE.findall(text):
        x, y, w, h = int(x), int(y), int(w), int(h)
        key = (act, x, y, w, h)
        if key in seen:
            continue
        seen.append(key)

        far = drawn(x, y, w, h)
        worst = max(worst, far)
        flag = "" if far <= SAFE else "  <-- outside the safe circle"
        if far > SAFE:
            bad += 1
        print(f"{act:<22} {x:>3},{y:>3} {w:>3}x{h:<3} farthest paint {far:6.1f} px{flag}")

    print(f"\n{len(seen)} controls, worst paint {worst:.1f} px from centre "
          f"(glass {RADIUS:.0f}, safe {SAFE:.0f}), {bad} outside")
    return 0 if bad == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
