"""Animate a cover sheet coming out of the printer, for the site's first picture.

Takes a sheet the renderer drew at 384 dots (server/public/render, captured at
one pixel per dot) and draws it on a strip of paper rising out of a slot, in
the look of site/img/printing.png: a dot screen behind, a black slot with a
serrated tear bar. The paper feeds in bursts with brief pauses between them,
as a thermal head prints a band and stops, and settles to a stop at the
landing in fax-receive.wav (2.77 s). Everything is drawn at one pixel per
dot and scaled up 2x nearest neighbour to 928 px wide, like the other images.

    uv run --with pillow python tools/incoming-fax.py SHEET.png site/img/incoming

Writes incoming.gif and incoming.png (the last frame, for no script and for
reduced motion). There is no dark copy: the site shows the fax as white paper
in both appearances. The GIF plays once and holds its last frame.
"""

import argparse
import random
from pathlib import Path

from PIL import Image, ImageDraw

SCALE = 2
W = 464  # 928 / 2
PAPER_X = 16  # paper is W - 2 * PAPER_X wide
PAPER_W = W - 2 * PAPER_X
TOP = 20  # where the paper's top edge stops
SLOT_H = 56
# fax-receive.wav, measured as RMS in 50 ms windows: handshake to 1.15 s,
# the page signal from 1.25 s, touchdown at 2.38 s.
HANDSHAKE = 1.15
TOUCHDOWN = 2.38
CREEP = 0.1  # share of the paper out by the end of the handshake
FPS = 25
# The head prints in bursts: moves and pauses of these lengths, in seconds,
# drawn from a fixed seed so every run makes the same GIF.
MOVE = (0.10, 0.26)
PAUSE = (0.08, 0.20)
SEED = 1999


def screen(w: int, h: int) -> Image.Image:
    # A 50% checker every other dot, as in printing.png.
    im = Image.new("1", (w, h), 1)
    px = im.load()
    for y in range(0, h, 2):
        for x in range(0, w, 2):
            px[x, y] = 0
    return im


def frame(paper: Image.Image, shown: int, height: int, slot_y: int) -> Image.Image:
    im = screen(W, height)
    if shown > 0:
        top = slot_y - shown
        crop = paper.crop((0, 0, PAPER_W, shown))
        im.paste(crop, (PAPER_X, top))
    d = ImageDraw.Draw(im)
    # Slot: a black bar with rounded top corners, and a serrated tear bar on it.
    d.rounded_rectangle((0, slot_y, W - 1, height + 20), radius=14, fill=0)
    for x in range(PAPER_X - 8, W - PAPER_X + 8, 4):
        d.polygon([(x, slot_y + 1), (x + 2, slot_y - 3), (x + 4, slot_y + 1)], fill=0)
    return im


def fed(t: float) -> float:
    """Share of the paper out of the slot at t seconds."""
    if t <= HANDSHAKE:
        return CREEP * t / HANDSHAKE
    u = min(1.0, (t - HANDSHAKE) / (TOUCHDOWN - HANDSHAKE))
    # Quadratic ease-out from the creep's speed: settles to a stop like the landing.
    return CREEP + (1 - CREEP) * (1 - (1 - u) ** 2)


def bursts(end: float) -> list[tuple[float, float]]:
    """(start, stop) of each burst of feeding, ending at end with a move."""
    rng = random.Random(SEED)
    spans, t = [], 0.0
    while t < end:
        move = rng.uniform(*MOVE)
        spans.append((t, min(end, t + move)))
        t += move + rng.uniform(*PAUSE)
    return spans


def stutter(t: float, spans: list[tuple[float, float]], end: float) -> float:
    """Time on the smooth curve at real time t: it advances only during bursts,
    and faster, so it still reaches end at end."""
    moving = sum(b - a for a, b in spans)
    done = sum(max(0.0, min(t, b) - a) for a, b in spans)
    return end * done / moving


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("sheet")
    ap.add_argument("out", help="path without extension, such as site/img/incoming")
    ap.add_argument("--show", type=int, default=0, help="dots of sheet to show at rest (default: all)")
    a = ap.parse_args()

    sheet = Image.open(a.sheet).convert("L").point(lambda v: 0 if v < 128 else 255).convert("1")
    if sheet.width != 384:
        raise SystemExit(f"sheet is {sheet.width} dots wide, not 384")
    margin = (PAPER_W - 384) // 2
    lead = 12  # blank paper above the first printed line
    show = a.show or sheet.height
    paper = Image.new("1", (PAPER_W, lead + show), 1)
    paper.paste(sheet.crop((0, 0, 384, show)), (margin, lead))

    slot_y = TOP + paper.height
    height = slot_y + SLOT_H

    frames = []
    # Frame 0 is the empty slot, shown as the sound starts.
    n = round(TOUCHDOWN * FPS)
    spans = bursts(TOUCHDOWN)
    for i in range(n + 1):
        shown = round(paper.height * fed(stutter(i / FPS, spans, TOUCHDOWN)))
        frames.append(frame(paper, shown, height, slot_y))

    def big(im: Image.Image) -> Image.Image:
        return im.resize((im.width * SCALE, im.height * SCALE), Image.NEAREST)

    out = Path(a.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    for suffix, conv in (("", lambda im: im),):
        seq = [big(conv(f)).convert("P") for f in frames]
        durations = [round(1000 / FPS)] * len(seq)
        durations[-1] = 1000  # GIF has no "hold forever"; it plays once and stops here
        gif = out.with_name(out.name + suffix + ".gif")
        seq[0].save(gif, save_all=True, append_images=seq[1:], duration=durations, optimize=True, disposal=1)
        big(conv(frames[-1])).save(out.with_name(out.name + suffix + ".png"), optimize=True)
        print(gif, f"{len(seq)} frames", gif.stat().st_size, "bytes", f"{W * SCALE}x{height * SCALE}")


if __name__ == "__main__":
    main()
