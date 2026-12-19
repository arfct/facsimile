"""Draws the comparison sheets. Pixel faces are drawn from their bitmaps at whole dots; vector type is the
browser capture thresholded at 50%. Every panel is enlarged by nearest neighbour to 1152 px wide."""
import json, os, sys
from PIL import Image, ImageDraw, ImageFont
from lib import *

OUT = sys.argv[1] if len(sys.argv) > 1 else "out"
os.makedirs(OUT, exist_ok=True)
W = 1152
UI = ImageFont.truetype("/System/Library/Fonts/SFNSMono.ttf", 13)
TTI = "12 DEC 2026 09:14  FROM: MARGOT  +1 510 555 0188  P.01/03"
MSG = "Saturday, 7pm. Bring the good olive oil and nothing else."
ROWS = [("label", "TO   FROM   RE   URGENT"), ("notice", "READ AND KEEP   NO REPLY NEEDED"), ("value", "MARGOT 12 DEC 2026"),
        ("trow", "PAGES 01/03   0123456789"), ("trow", "S5 B8 O0 Il1"), ("message", MSG), ("caption", "END OF COVER")]
WIDTHS = (100, 75, 62, 50, 38, 25)
log = []

def fit_tti(D, grids, weight="regular"):
    """Largest grid, then widest width step, whose natural width fits. Leftover dots go into the word gaps."""
    room = D - 2 * round(8 * D / 384)
    for g in grids:
        for w in WIDTHS:
            s = IFO(g, weight, w)
            if s.width(TTI) <= room: return s, room
    return IFO(grids[-1], weight, 25), room

def justify(img, x, y, text, s, room, k=1):
    """Whole-dot fitting: the remainder after the width step is shared out among the spaces, left to right."""
    spare = room - s.width(text) * k
    gaps = text.count(" ")
    each, extra = (divmod(spare, gaps) if spare > 0 and gaps else (0, 0))
    n = 0
    for part in text.split(" "):
        x = draw(img, x, y, part, s, k)
        n += 1
        if n <= gaps: x += s.glyphs[" "][1] * k + each + (1 if n <= extra else 0)
    return spare

def wrap(text, s, room, k=1, track=0):
    lines, cur = [], ""
    for word in text.split(" "):
        t = (cur + " " + word).strip() if cur else word
        if cur and s.width(t, track) * k > room: lines.append(cur); cur = word
        else: cur = t
    return lines + [cur]

def panel(D, spec, title):
    """spec: role -> (strike, multiple, tracking). Returns the enlarged panel with a caption strip."""
    k = W // D
    m = round(8 * D / 384); room = D - 2 * m
    img = Image.new("1", (D, 400 * D // 384 + 60), 1)
    y = round(4 * D / 384); gap = max(2, round(5 * D / 384)); notes = []
    s, mult, tr = spec["tti"]
    if spec.get("fit"):
        spare = justify(img, m, y, TTI, s, room, mult); notes.append(f"tti {s.name.replace('Integer Flex ', '')}, {s.width(TTI)} of {room} dots, {spare} spare")
        y += s.height * mult + gap
    else:
        parts = [TTI] if s.width(TTI, tr) * mult <= room else wrap(TTI.replace("  ", "\u00a0"), s, room, mult, tr)
        parts = [p.replace("\u00a0", "  ") for p in parts]
        if len(parts) > 1: parts = [l for p in TTI.split("  ") for l in [p]]; parts = [" ".join(parts[:2]) if False else p for p in parts]
        if len(parts) > 1:  # break at the field gaps
            fields, parts, cur = TTI.split("  "), [], ""
            for f in fields:
                t = cur + "  " + f if cur else f
                if cur and s.width(t, tr) * mult > room: parts.append(cur); cur = f
                else: cur = t
            parts.append(cur)
        for p in parts:
            draw(img, m, y, p, s, mult, tr); y += s.height * mult
        y += gap
        notes.append(f"tti {s.width(TTI, tr) * mult} of {room} dots" + (f", {len(parts)} lines" if len(parts) > 1 else ""))
    for role, text in ROWS:
        s, mult, tr = spec[role]
        lines = wrap(text, s, room, mult, tr) if role == "message" else [text]
        for l in lines:
            if s.width(l, tr) * mult > room: notes.append(f"{role} overflows")
            draw(img, m, y, l, s, mult, tr); y += s.height * mult + (round(2 * D / 384) if role == "message" else 0)
        y += gap
    img = img.crop((0, 0, D, y))
    caps = "  ".join(f"{r} {spec[r][0].cap * spec[r][1]}" for r in ("tti", "label", "value", "trow", "message", "caption"))
    log.append((title, D, caps, notes))
    return strip(up(img, k), f"{title}   {D} dots, 1 dot = {k} px   cap height in dots: {caps}   " + "; ".join(notes))

def strip(img, text):
    out = Image.new("RGB", (W, img.height + 24), (255, 255, 255))
    d = ImageDraw.Draw(out); d.rectangle((0, 0, W, 21), fill=(232, 232, 232)); d.text((6, 3), text[:140], font=UI, fill=(0, 0, 0))
    out.paste(img.convert("RGB"), (0, 24)); return out

def sheet(name, panels, head):
    h = sum(p.height for p in panels) + 8 * len(panels) + 30
    out = Image.new("RGB", (W, h), (255, 255, 255)); d = ImageDraw.Draw(out)
    d.rectangle((0, 0, W, 29), fill=(0, 0, 0)); d.text((6, 7), head, font=UI, fill=(255, 255, 255))
    y = 30
    for p in panels: out.paste(p, (0, y)); y += p.height + 8
    out.save(os.path.join(OUT, name), optimize=True); print(name, out.size)

def vector(key, D, title, reduce=1):
    im = Image.open(f"cur/sample-{key}-{D}.png").convert("L")
    if reduce > 1: im = im.resize((im.width // reduce, im.height // reduce), Image.BOX)
    bw = im.point(lambda v: 0 if v < 128 else 255).convert("1")
    return strip(up(bw, W // D), f"{title}   {D} dots, 1 dot = {W // D} px   50% threshold")

sc = lambda D, n: n * D / 384
def integer_spec(D):
    g = lambda n, lo=7, hi=24: max(lo, min(hi, int(sc(D, n) + 0.5)))
    s, _ = fit_tti(D, [x for x in (26, 22, 20, 17, 15, 13, 12, 10, 8) if x <= max(8, round(sc(D, 17) * 1.02))])
    lab = IF(g(10, hi=26), "bold" if D >= 360 else "regular")
    return {"fit": True, "tti": (s, 1, 0), "label": (lab, 1, 1 if D >= 360 else 0), "notice": (lab, 1, 1 if D >= 360 else 0), "value": (IM(g(15)), 1, 0),
            "trow": (IM(g(11)), 1, 0), "message": (IM(g(13)), 1, 0), "caption": (IM(g(10)), 1, 0)}
def sans_spec(D):
    g = lambda n: max(7, min(48, int(sc(D, n) + 0.5)))
    lab = IS(g(10), "bold" if D >= 360 else "regular")
    return {"tti": (IS(max(7, g(11))), 1, 0), "label": (lab, 1, 1 if D >= 360 else 0), "notice": (lab, 1, 1 if D >= 360 else 0), "value": (IS(g(15)), 1, 0),
            "trow": (IS(g(11)), 1, 0), "message": (IS(g(13)), 1, 0), "caption": (IS(g(10)), 1, 0)}
def strikes_spec(D):
    if D < 300: s = SP("5x8"); return {r: (s, 1, 0) for r in ("tti", "label", "notice", "value", "trow", "message", "caption")}
    if D < 500: return {"tti": (T(12), 1, 0), "label": (T(12, True), 1, 1), "notice": (T(12, True), 1, 1), "value": (T(18), 1, 0), "trow": (T(12), 1, 0), "message": (T(14), 1, 0), "caption": (T(12), 1, 0)}
    return {"tti": (T(20), 1, 0), "label": (T(16, True), 1, 1), "notice": (T(16, True), 1, 1), "value": (T(24), 1, 0), "trow": (T(18), 1, 0), "message": (T(20), 1, 0), "caption": (T(16), 1, 0)}
def fixed_spec(D):
    if D < 300: s = F("5x7"); t = bdf("tomthumb.bdf", "Tom Thumb 4x6"); return {"tti": (t, 1, 0), **{r: (s, 1, 0) for r in ("label", "notice", "value", "trow", "message", "caption")}}
    if D < 500: return {"tti": (F("6x10"), 1, 0), "label": (F("6x13B"), 1, 1), "notice": (F("6x13B"), 1, 1), "value": (F("9x15"), 1, 0), "trow": (F("6x10"), 1, 0), "message": (F("7x13"), 1, 0), "caption": (F("6x10"), 1, 0)}
    return {"tti": (F("9x15"), 1, 0), "label": (F("9x15B"), 1, 1), "notice": (F("9x15B"), 1, 1), "value": (F("10x20"), 1, 0), "trow": (F("9x15"), 1, 0), "message": (F("10x20"), 1, 0), "caption": (F("9x15"), 1, 0)}
def unit_spec(D):
    k = D // 192
    t5 = ttf("Tiny5-Regular.ttf", 8, "Tiny5") if os.path.exists(os.path.join(DL, "Tiny5-Regular.ttf")) else ttf("Tiny5.ttf", 8, "Tiny5")
    sp = SP("5x8")
    return {"tti": (t5, k, 0), "label": (t5, k, 1), "notice": (t5, k, 1), "value": (DEP, k, 0), "trow": (sp, k, 0), "message": (sp, k, 0), "caption": (t5, k, 0)}


def one(strike): return {r: (strike, 1, 0) for r in ("tti", "label", "notice", "value", "trow", "message", "caption")}

def zoom(rows, name, head, k=12):
    """rows: (title, 1-bit image). Enlarged k times."""
    ps = []
    for title, im in rows:
        kk = min(k, W // im.width)
        ps.append(strip(up(im, kk).crop((0, 0, W, im.height * kk)) if im.width * kk == W else up(im, kk), f"{title}   1 dot = {kk} px"))
    sheet(name, ps, head)

def line(text, s, mult=1, tr=0, pad=1):
    im = Image.new("1", (s.width(text, tr) * mult + 2 * pad, s.height * mult + 2 * pad), 1)
    draw(im, pad, pad, text, s, mult, tr); return im

def vcrop(key, D, box, reduce=1):
    im = Image.open(f"cur/sample-{key}-{D}.png").convert("L")
    if reduce > 1: im = im.resize((im.width // reduce, im.height // reduce), Image.BOX)
    return im.point(lambda v: 0 if v < 128 else 255).convert("1").crop(box)

if __name__ == "__main__":
    DEP = ttf("departure/DepartureMono-1.500/DepartureMono-Regular.otf", 11, "Departure Mono 11px")
    T5 = ttf("Tiny5.ttf", 8, "Tiny5")
    print("tiny5 cap", T5.cap, T5.adv, T5.height, "departure", DEP.cap, DEP.adv, DEP.height)
    H = (192, 384, 576)
    sheet("01-current-vector.png",
          [vector("chromium-dsf1", D, "Roboto Flex + Roboto Mono, Chromium, captured at 1 px per dot") for D in H] +
          [vector("webkit-dsf1", D, "Roboto Flex + Roboto Mono, WebKit, captured at 1 px per dot") for D in H] +
          [vector("webkit-dsf3", D, "Roboto Flex + Roboto Mono, WebKit, captured at 3 px per dot, box-reduced to 1", 3) for D in H],
          "Current type: vector Roboto Flex and Roboto Mono at the sizes in forms/*.css, thresholded at 50%")
    sheet("02-integer-flex.png", [panel(D, integer_spec(D), "Integer Flex + Integer Mono, one strike per head") for D in H] +
          [panel(384, sans_spec(384), "Integer Sans (Inter), the existing family, same grids")],
          "Integer pipeline run on Roboto Flex and Roboto Mono: every size is its own bitmap, 1 font pixel = 1 dot")
    sheet("03-bitmap-strikes.png", [panel(D, strikes_spec(D), "Terminus (Spleen 5x8 at 192)") for D in H] + [panel(D, fixed_spec(D), "X11 misc-fixed (Tom Thumb 4x6 TTI at 192)") for D in H],
          "Hand-drawn bitmap families with several strikes: one strike per head, 1 font pixel = 1 dot")
    sheet("04-unit-grid.png", [panel(D, unit_spec(D), "Tiny5 labels, Departure Mono value, Spleen 5x8 rows") for D in H],
          "One strike drawn on the 192 unit grid, enlarged by whole multiples: x1 at 192, x2 at 384, x3 at 576")
    O = (360, 512)
    def unit_odd(D, k):
        sp = SP("5x8"); return {"tti": (T5, k, 0), "label": (T5, k, 1), "notice": (T5, k, 1), "value": (DEP, k, 0), "trow": (sp, k, 0), "message": (sp, k, 0), "caption": (T5, k, 0)}
    def strikes_odd(D):
        if D == 360: return strikes_spec(384)
        return {"tti": (T(18), 1, 0), "label": (T(14, True), 1, 1), "notice": (T(14, True), 1, 1), "value": (T(22), 1, 0), "trow": (T(16), 1, 0), "message": (T(18), 1, 0), "caption": (T(14), 1, 0)}
    sheet("05-heads-360-512.png",
          [vector("chromium-dsf1", D, "Roboto Flex + Roboto Mono, Chromium") for D in O] +
          [panel(D, integer_spec(D), "Integer Flex + Integer Mono") for D in O] +
          [panel(D, strikes_odd(D), "Terminus, nearest strike") for D in O] +
          [panel(360, unit_odd(360, 1), "Unit-grid strike at x1 (x1.875 is not whole)"), panel(360, unit_odd(360, 2), "Unit-grid strike at x2"),
           panel(512, unit_odd(512, 2), "Unit-grid strike at x2 (x2.67 is not whole)"), panel(512, unit_odd(512, 3), "Unit-grid strike at x3")],
          "The 360-dot and 512-dot heads, where dots / 192 is 1.875 and 2.667")
    sp16 = spandsp(); ef = efax_strike()
    print("spandsp", sp16.cap, sp16.adv, sp16.height, "efax", ef.cap, ef.adv, ef.height)
    sheet("06-fax-software-fonts.png",
          [panel(D, one(sp16), "spandsp header_font, 16 x 16 cell (LGPL 2.1)") for D in (384, 576)] +
          [panel(D, one(ef), "efax built-in stdfont, 8 x 16 cell (GPL)") for D in H],
          "Fonts that open fax software stamps the header line with, at 1 font pixel per dot. No fax maker's own font was found.")
    # the label that issue 9 reports, at 12 px per dot
    b = lambda D: (round(8 * D / 384), round(22 * D / 384), round(8 * D / 384) + 150 * D // 384, round(37 * D / 384))
    rows = [("Roboto Flex 700 at 10 dots, Chromium, 384 head", vcrop("chromium-dsf1", 384, b(384))),
            ("Roboto Flex 700 at 10 dots, WebKit, 384 head", vcrop("webkit-dsf1", 384, b(384))),
            ("Roboto Flex 700 at 10 dots, WebKit at 3 px per dot reduced to 1, 384 head", vcrop("webkit-dsf3", 384, b(384), 3)),
            ("Integer Sans (Inter) 10 bold, cap 7, tracking 1", line("TO   FROM   RE   URGENT", IS(10, "bold"), 1, 1)),
            ("Integer Flex 10 bold, cap 7, tracking 1", line("TO   FROM   RE   URGENT", IF(10, "bold"), 1, 1)),
            ("Integer Flex 10 regular, cap 7, tracking 1", line("TO   FROM   RE   URGENT", IF(10), 1, 1)),
            ("Terminus 12 bold, cap 8, tracking 1", line("TO   FROM   RE   URGENT", T(12, True), 1, 1)),
            ("misc-fixed 6x13B, cap 9, tracking 1", line("TO   FROM   RE   URGENT", F("6x13B"), 1, 1)),
            ("Tiny5 x2, cap 10, tracking 1", line("TO   FROM   RE   URGENT", T5, 2, 1)),
            ("Roboto Flex 700 at 5 dots, Chromium, 192 head", vcrop("chromium-dsf1", 192, b(192))),
            ("Integer Flex 7 regular, cap 5, 192 head", line("TO   FROM   RE   URGENT", IF(7))),
            ("Tiny5 x1, cap 5, 192 head", line("TO   FROM   RE   URGENT", T5, 1, 1)),
            ("Tom Thumb 4x6, cap 5, 192 head", line("TO   FROM   RE   URGENT", bdf("tomthumb.bdf", "Tom Thumb")))]
    zoom(rows, "07-label-urgent-zoom.png", "The label line from issue 9: TO FROM RE URGENT, enlarged by nearest neighbour")
    # fitted TTI at whole dots
    rows = []
    for D, g in ((192, 8), (384, 17), (576, 22)):
        room = D - 2 * round(8 * D / 384)
        for w in (25, 38, 50, 62, 75, 100):
            s = IFO(g, "regular", w); n = s.width(TTI)
            im = Image.new("1", (D, s.height + 2), 1); draw(im, round(8 * D / 384), 1, TTI, s)
            rows.append(strip(up(im, W // D), f"{D} head, grid {g}, wdth {w}: natural width {n} dots, room {room}" + (" FITS" if n <= room else " too wide")))
        s, room = fit_tti(D, [g]); im = Image.new("1", (D, s.height + 2), 1); spare = justify(im, round(8 * D / 384), 1, TTI, s, room)
        rows.append(strip(up(im, W // D), f"{D} head, solved: {s.name}, {spare} spare dots shared among the {TTI.count(' ')} spaces"))
        rows.append(vector("chromium-dsf1", D, "vector Roboto Flex, continuous wdth 38.2").crop((0, 0, W, 24 + round(22 * D / 384) * (W // D))))
    sheet("08-fitted-line-width-steps.png", rows, "Fitting the TTI line with a stepped width axis: Integer Flex at opsz 30, wdth 25 to 100, whole-dot advances")
    json.dump(log, open(os.path.join(OUT, "log.json"), "w"), indent=1)
    for l in log: print(l)
    def vf(key, title, reduce=1):
        im = Image.open(f"cur/vf-{key}.png").convert("L")
        if reduce > 1: im = im.resize((im.width // reduce, im.height // reduce), Image.BOX)
        bw = im.point(lambda v: 0 if v < 128 else 255).convert("1").crop((0, 0, 384, 190))
        return strip(up(bw, 3), title)
    sheet("09-integer-flex-vf-in-browsers.png",
          [vf("chromium-dsf1", "IntegerFlex-VF.woff2 as DOM text, Chromium, 1 px per dot. Rows: 7, 10 bold, 10, 13, 15 bold, 20, 10.5, 12.75 px"),
           vf("webkit-dsf1", "Same page, WebKit, 1 px per dot"),
           vf("webkit-dsf3", "Same page, WebKit at 3 px per dot, box-reduced to 1, 50% threshold", 3)],
          "The scratch Integer Flex variable font set as DOM text. Whole-px sizes match the source bitmaps; 10.5 and 12.75 px do not")
