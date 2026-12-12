#!/usr/bin/env python3
"""Write the expected CTP500 print jobs that the iOS and Android encoders are tested against.

The reference encoders are CTP500-Print-Server's (https://github.com/jamesccupps/CTP500-Print-Server,
MIT, copyright 2026 James Cupps). Point CTP500_REF at a checkout of it:

    CTP500_REF=~/Code/_ref/CTP500-Print-Server python3 tools/printer-fixtures.py

For each fixture this writes, under tools/printer-fixtures/:

    <name>.rows      packed rows, 48 bytes a row, MSB = leftmost dot, 1 = black
    <name>.cat       catproto.build_job(rows, height) with darkness "normal" and 96 feed dots
    <name>.escpos    protocol.build_job(rows, height) with darkness "normal" and 4 feed lines

and fixtures.json listing each fixture's name and height.
"""

import json
import os
import random
import sys
from pathlib import Path

ref = Path(os.environ.get("CTP500_REF", "~/Code/_ref/CTP500-Print-Server")).expanduser()
sys.path.insert(0, str(ref))
from ctp500 import catproto, protocol  # noqa: E402

ROW = protocol.ROW_BYTES
OUT = Path(__file__).with_name("printer-fixtures")


def rows_of(height, fn):
    return b"".join(bytes(fn(y, x) for x in range(ROW)) for y in range(height))


def fixtures():
    rnd = random.Random(14)
    yield "blank", 3, rows_of(3, lambda y, x: 0)
    yield "black", 2, rows_of(2, lambda y, x: 0xFF)
    yield "stripes", 4, rows_of(4, lambda y, x: 0xFF if (x // 6) % 2 == y % 2 else 0x00)
    yield "checker", 2, rows_of(2, lambda y, x: 0xAA if y % 2 else 0x55)
    yield "edges", 3, rows_of(3, lambda y, x: 0x80 if x == 0 else 0x01 if x == ROW - 1 else 0)
    yield "noise", 5, bytes(rnd.getrandbits(8) for _ in range(5 * ROW))
    # Long enough to cross the cat dialect's 200-row speed packet and the ESC/POS 256-line blocks.
    yield "long", 300, rows_of(300, lambda y, x: 0xF0 if (x + y) % 9 == 0 else 0)


def main():
    OUT.mkdir(exist_ok=True)
    index = []
    for name, height, rows in fixtures():
        (OUT / f"{name}.rows").write_bytes(rows)
        (OUT / f"{name}.cat").write_bytes(catproto.build_job(rows, height, "normal", 96))
        (OUT / f"{name}.escpos").write_bytes(protocol.build_job(rows, height, "normal", 4))
        index.append({"name": name, "height": height})
    (OUT / "fixtures.json").write_text(json.dumps(index, indent=2) + "\n")
    (OUT / "state-request.cat").write_bytes(catproto.state_request())
    print(f"wrote {len(index)} fixtures to {OUT}")


if __name__ == "__main__":
    main()
