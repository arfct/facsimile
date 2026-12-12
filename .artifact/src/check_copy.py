#!/usr/bin/env python3
"""Count every limited field in the two listings.

    uv run python .artifact/src/check_copy.py          # check
    uv run python .artifact/src/check_copy.py --write  # write the counts into the headings

A limited field is a heading that ends `— N / LIMIT`, followed by a fenced
block. The count is of the block's characters, without the fence lines. Also
fails on an exclamation mark anywhere in a counted block, and on keywords with
a space after a comma.
"""
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
FILES = [HERE / "app-store/listing.md", HERE / "app-store/review-notes.md", HERE / "play/listing.md"]
FIELD = re.compile(r"^(#+ [^\n]*? — )(\S+)( / )(\d+)[ \t]*\n+```[^\n]*\n(.*?)\n```", re.S | re.M)

bad = False
for path in FILES:
    text = path.read_text()

    def check(m):
        global bad
        body, limit = m.group(5), int(m.group(4))
        n = len(body)
        label = m.group(1).strip("# —").strip()
        flags = []
        if n > limit:
            flags.append("OVER")
        if "!" in body:
            flags.append("EXCLAMATION")
        if label.lower().startswith("keywords") and ", " in body:
            flags.append("SPACE AFTER COMMA")
        if m.group(2) != str(n) and "--write" not in sys.argv:
            flags.append(f"HEADING SAYS {m.group(2)}")
        bad = bad or bool(flags)
        print(f"{path.parent.name}/{path.name}: {label}: {n} / {limit} {' '.join(flags)}")
        return m.group(0).replace(m.group(1) + m.group(2) + m.group(3), m.group(1) + str(n) + m.group(3), 1)

    new = FIELD.sub(check, text)
    if "--write" in sys.argv and new != text:
        path.write_text(new)
sys.exit(1 if bad else 0)
