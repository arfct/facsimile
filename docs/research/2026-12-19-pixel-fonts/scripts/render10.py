"""Sheets for the hand-made bitmap faces: one sheet per face (192, 384, 576 heads) and one comparison sheet at 384.
Each role takes the strike and whole-number multiple whose cap height in dots is nearest the role's target."""
import sys, os, json
sys.argv = [sys.argv[0]] + sys.argv[1:2]
from mh import *
import render as R
from render import panel, sheet, strip, up, ROWS, TTI, MSG, W
from PIL import Image

def pools():
    P = {}
    P["Terminus"] = ([T(n) for n in (12, 14, 16, 18, 20, 22, 24)], [T(n, True) for n in (12, 14, 16, 18, 20, 22, 24)])
    P["ChiKareGo2"] = ([CKG()], [])
    P["FindersKeepers"] = ([FK()], [])
    P["Pixel Operator"] = ([PO(8), PO(16)], [PO(8, True), PO(16, True)])
    P["Galmuri"] = ([GAL(7), GAL(9), GAL(11), GAL(14)], [GAL(11, "-Bold")])
    P["Cozette"] = ([COZ()], [])
    P["Tamzen"] = ([TAM(n) for n in ("5x9", "6x12", "7x13", "7x14", "8x15", "8x16", "10x20")], [TAM(n, True) for n in ("5x9", "6x12", "7x13", "7x14", "8x15", "8x16", "10x20")])
    P["ProFont"] = ([PF(n) for n in (10, 11, 12, 15, 22, 29)], [])
    P["Fairfax"] = ([FF()], [FF(True)])
    P["Gohufont"] = ([GOHU(11), GOHU(14)], [GOHU(11, True), GOHU(14, True)])
    return P

# target cap height in dots at the 384 head, scaled by head / 384
TARGET = {"tti": 8, "label": 8, "notice": 8, "value": 11, "trow": 8, "message": 10, "caption": 8}
def pick(pool, target, kmax=3):
    best = None
    for s in pool:
        for k in range(1, kmax + 1):
            err = abs(s.cap * k - target) + 0.01 * k + 0.001 * s.cap
            if best is None or err < best[0]: best = (err, s, k)
    return best[1], best[2]

def spec(face, D):
    reg, bold = pools()[face]
    sp = {}
    for r, t in TARGET.items():
        pool = bold if (r in ("label", "notice") and bold) else reg
        s, k = pick(pool, t * D / 384, kmax=max(1, D // 192) if face in () else 3)
        sp[r] = (s, k, 1 if (r in ("label", "notice") and D >= 384) else 0)
    return sp

def line_block(face, D, k_img):
    reg, bold = pools()[face]
    sp = spec(face, D)
    m = round(8 * D / 384); room = D - 2 * m
    img = Image.new("1", (D, 400), 1); y = 3
    from lib import draw
    for role, text in (("tti", TTI), ("label", ROWS[0][1]), ("message", MSG), ("trow", ROWS[4][1])):
        s, k, tr = sp[role]
        for l in (R.wrap(text, s, room, k, tr) if role in ("message", "tti") else [text]):
            draw(img, m, y, l, s, k, tr); y += s.height * k
        y += 4
    return img.crop((0, 0, D, y))

if __name__ == "__main__":
    out = sys.argv[1] if len(sys.argv) > 1 else "out"
    R.OUT = out; os.makedirs(out, exist_ok=True)
    slug = lambda f: f.lower().replace(" ", "-")
    note = {}
    HEADS = (384, 576, 360, 512)
    for face in pools():
        ps = []
        for D in HEADS:
            sp = spec(face, D)
            ps.append(panel(D, sp, f"{face}"))
            note[(face, D)] = {r: (sp[r][0].name, sp[r][1], sp[r][0].cap * sp[r][1]) for r in sp}
        sp = spec(face, 192); note[(face, 192)] = {r: (sp[r][0].name, sp[r][1], sp[r][0].cap * sp[r][1]) for r in sp}
        ps.append(strip(up(line_block(face, 192, 6), 6), f"{face}   192 dots REFERENCE ONLY, 1 dot = 6 px   not used for ranking"))
        sheet(f"10-handmade-{slug(face)}.png", ps, f"{face}: 2x (384) and 3x (576), then 360 and 512, then a 192 reference row. Nearest strike and whole multiple per role")
    for D in (384, 576):
        blocks = [strip(up(line_block(face, D, 1), W // D), f"{face}   {D} dots, 1 dot = {W // D} px") for face in pools()]
        sheet(f"10-handmade-compare-{D}.png", blocks, f"Hand-made bitmap faces on the {D} head: TTI line, label, message, ID row. Strike and multiple nearest each role's cap height")
    blocks = [strip(up(line_block(face, D, 1), W // D), f"{face}   {D} dots, 1 dot = {W // D} px") for D in (360, 512) for face in pools()]
    sheet("10-handmade-compare-360-512.png", blocks, "Hand-made bitmap faces on the 360 and 512 heads (dots / 192 is 1.875 and 2.667): nearest strike, no fractional scaling")
    json.dump({f"{k[0]}|{k[1]}": v for k, v in note.items()}, open(os.path.join(out, "roles10.json"), "w"), indent=1)
    for k, v in note.items(): print(k, v)
