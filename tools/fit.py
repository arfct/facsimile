#!/usr/bin/env python3
"""Fit one line of Roboto Flex to a width in dots and write it as an SVG outline.

The rule is in docs/design/cover-sheets.md, "A fitted line is solved, not scaled".
Needs fontTools and uharfbuzz, and the Roboto Flex variable font (OFL, in the
google/fonts repository under ofl/robotoflex), passed with --font.

    tools/fit.py MIKE --width 320 --wght 1000 --max-wdth 90 --grow 220 \
        --font RobotoFlex.ttf -o mike.svg
"""
import argparse
import json
import sys

import uharfbuzz as hb
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen

CAP = 0.712  # Roboto Flex cap height / em at the default YTUC


class Fitter:
    def __init__(self, font_path):
        self.face = hb.Face(hb.Blob.from_file_path(font_path))
        self.upm = self.face.upem

    def shape(self, text, var):
        font = hb.Font(self.face)
        font.set_variations(var)
        buf = hb.Buffer()
        buf.add_str(text)
        buf.guess_segment_properties()
        hb.shape(font, buf, {"kern": True})
        return font, buf

    def run(self, text, size, var, track=0.0):
        """Glyph placements in dots, shifted so the ink starts at x=0.
        Returns (font, [(glyph, x, y)], ink width)."""
        font, buf = self.shape(text, var)
        s = size / self.upm
        items, x = [], 0.0
        for info, pos in zip(buf.glyph_infos, buf.glyph_positions):
            items.append((info.codepoint, x + pos.x_offset * s, pos.y_offset * s))
            x += pos.x_advance * s + track
        first = font.get_glyph_extents(items[0][0])
        last = font.get_glyph_extents(items[-1][0])
        left = items[0][1] + first.x_bearing * s
        right = items[-1][1] + (last.x_bearing + last.width) * s
        return font, [(g, gx - left, gy) for g, gx, gy in items], right - left

    def ink(self, text, size, var, track=0.0):
        return self.run(text, size, var, track)[2]

    def solve(self, text, target, size, wght, opsz, lo, hi):
        """Width-axis value that sets the ink of `text` to `target` dots."""
        var = lambda w: {"wght": wght, "wdth": w, "opsz": opsz}
        if self.ink(text, size, var(lo)) > target:
            return lo, "wide"
        if self.ink(text, size, var(hi)) < target:
            return hi, "narrow"
        for _ in range(24):
            mid = (lo + hi) / 2
            if self.ink(text, size, var(mid)) < target:
                lo = mid
            else:
                hi = mid
        return lo, "ok"

    def fit(self, text, target, size, wght, opsz=144, lo=25.0, hi=151.0, grow=None, fill="#000"):
        wd, state = self.solve(text, target, size, wght, opsz, lo, hi)
        while state == "wide" and size > 8:           # step 2: too wide at the floor
            size -= 1
            wd, state = self.solve(text, target, size, wght, opsz, lo, hi)
        while state == "narrow" and grow and size < grow:  # step 3: too narrow at the cap
            size += 1
            wd, state = self.solve(text, target, size, wght, opsz, lo, hi)
        var = {"wght": wght, "wdth": wd, "opsz": opsz}
        track = 0.0
        if state == "narrow" and len(text) > 1:        # step 4: letterspace the rest
            track = (target - self.ink(text, size, var)) / (len(text) - 1)
        font, items, ink = self.run(text, size, var, track)
        s = size / self.upm
        height = round(size * CAP) + 2                 # 1 dot above and below for overshoot
        base = height - 1
        pen = SVGPathPen(None, ntos=lambda v: ("%.1f" % v).rstrip("0").rstrip("."))
        for g, gx, gy in items:
            font.draw_glyph_with_pen(g, TransformPen(pen, (s, 0, 0, -s, gx, base - gy)))
        name = f"{text} / fit wght {wght:g} wdth {wd:.1f} opsz {opsz:g} size {size}"
        if track:
            name += f" track {track:.2f}"
        svg = (f'<svg xmlns="http://www.w3.org/2000/svg" width="{target:g}" height="{height}" '
               f'viewBox="0 0 {target:g} {height}"><path d="{pen.getCommands()}" fill="{fill}"/></svg>')
        return dict(name=name, text=text, width=target, height=height, size=size, wght=wght,
                    wdth=round(wd, 1), opsz=opsz, track=round(track, 2), ink=round(ink, 2)), svg


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    p.add_argument("text")
    p.add_argument("--font", required=True, help="path to the Roboto Flex variable TTF")
    p.add_argument("--width", type=float, default=368, help="target ink width in dots (default 368)")
    p.add_argument("--size", type=int, default=96, help="starting size in dots (default 96)")
    p.add_argument("--wght", type=float, default=700)
    p.add_argument("--opsz", type=float, default=144)
    p.add_argument("--min-wdth", type=float, default=25)
    p.add_argument("--max-wdth", type=float, default=151)
    p.add_argument("--grow", type=int, help="largest size to step up to when the line is too narrow")
    p.add_argument("--white", action="store_true", help="white fill, for a line on a black band")
    p.add_argument("-o", "--out", help="write the SVG here; without it only the settings print")
    a = p.parse_args()
    info, svg = Fitter(a.font).fit(a.text, a.width, a.size, a.wght, a.opsz, a.min_wdth, a.max_wdth,
                                   a.grow, "#fff" if a.white else "#000")
    if a.out:
        with open(a.out, "w") as f:
            f.write(svg)
    json.dump(info, sys.stdout)
    print()


if __name__ == "__main__":
    main()
