#!/usr/bin/env python3
"""Draw the placeholder app icon. Stdlib only, deterministic.

    python3 ios/scripts/make-icon.py

A strip of receipt paper coming out of a black slot, with a few rows of
print on it, black and white, 1024 x 1024, no alpha. Written to
ios/Facsimile/Assets.xcassets/AppIcon.appiconset/AppIcon.png.
"""

import os
import struct
import zlib

SIZE = 1024
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "Facsimile", "Assets.xcassets", "AppIcon.appiconset", "AppIcon.png")


def draw():
    white, black = 255, 0
    px = [[black] * SIZE for _ in range(SIZE)]

    def rect(x0, y0, x1, y1, v):
        for y in range(max(0, y0), min(SIZE, y1)):
            row = px[y]
            for x in range(max(0, x0), min(SIZE, x1)):
                row[x] = v

    # The paper: a strip from the top edge down into the slot.
    rect(312, 0, 712, 760, white)
    # Torn edge at the top: a zigzag of 16 px teeth.
    for x in range(312, 712):
        depth = 16 - abs((x - 312) % 32 - 16)
        rect(x, 0, x + 1, 40 + depth, black)
    # Print: a heavy title row, then lines of text of differing lengths.
    rect(352, 110, 672, 210, black)
    for i, length in enumerate([300, 240, 290, 180, 260, 220, 120]):
        y = 260 + i * 56
        rect(352, y, 352 + length, y + 22, black)
    # The slot: a white bar across the bottom with the paper going in.
    rect(200, 760, 824, 784, white)
    return px


def png(px):
    raw = b"".join(b"\x00" + bytes(row) for row in px)
    def chunk(kind, data):
        c = struct.pack(">I", len(data)) + kind + data
        return c + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    header = struct.pack(">IIBBBBB", SIZE, SIZE, 8, 0, 0, 0, 0)  # 8-bit greyscale
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")


def main():
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "wb") as f:
        f.write(png(draw()))
    print(os.path.normpath(OUT))


if __name__ == "__main__":
    main()
