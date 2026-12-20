"""Write splits.json: the fixed dev / test split (commit the output).

    python3 tools/dither-eval/make_splits.py

Rule (deterministic, independent of any method):
  photos: Kodak odd-numbered (kodim01, 03, ..., 23) -> dev (12);
          Kodak even-numbered + astronaut -> test (13).
  faces:  every face id in faces_manifest.json (including ones the detector
          skips on the original), sorted by sha256("dither-eval-split:" + id);
          the first half -> dev, the rest -> test (11 / 11).
Synthetic tests (ramps, wedges, flats, text, extreme-tone set) are shared by
both splits: they are fixed targets, not samples.
"""

from __future__ import annotations

import hashlib
import json
from pathlib import Path

HERE = Path(__file__).resolve().parent


def main() -> None:
    kodak = [f"kodim{k:02d}" for k in range(1, 25)]
    photos = {"dev": [n for n in kodak if int(n[5:]) % 2 == 1], "test": [n for n in kodak if int(n[5:]) % 2 == 0] + ["astronaut"]}
    ids = [f["id"] for f in json.loads((HERE / "faces_manifest.json").read_text())["faces"]]
    order = sorted(ids, key=lambda i: hashlib.sha256(f"dither-eval-split:{i}".encode()).hexdigest())
    h = len(order) // 2
    faces = {"dev": sorted(order[:h]), "test": sorted(order[h:])}
    out = {"rule": (__doc__ or "").split("Rule (deterministic, independent of any method):")[1].strip(), "photos": photos, "faces": faces}
    (HERE / "splits.json").write_text(json.dumps(out, indent=1) + "\n")
    for k in ("dev", "test"):
        print(k, len(photos[k]), "photos,", len(faces[k]), "faces")


if __name__ == "__main__":
    main()
