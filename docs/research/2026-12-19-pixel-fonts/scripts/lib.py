"""Strikes (bitmap fonts at one size) and 1-bit drawing at whole-number scales."""
import os
from PIL import Image, ImageFont, ImageDraw
from bdf import BDF
DL = os.path.join(os.path.dirname(os.path.abspath(__file__)), "dl")
CHARS = [chr(c) for c in list(range(0x20, 0x7F)) + list(range(0xA0, 0x100))]

class Strike:
    """glyphs: ch -> (set of (x, y) from pen and line top, advance). asc/desc/height in font pixels."""
    def __init__(self, name, glyphs, asc, desc):
        self.name, self.glyphs, self.asc, self.desc = name, glyphs, asc, desc
        self.height = asc + desc
        ys = [y for x, y in glyphs["H"][0]]
        self.cap = max(ys) - min(ys) + 1
        self.base = max(ys) + 1  # rows from line top to baseline
        self.adv = glyphs["0"][1]
    def width(self, text, track=0):
        return sum(self.glyphs.get(c, self.glyphs["?"])[1] + track for c in text) - (track if text else 0)

_cache = {}
def bdf(rel, name=None):
    if rel not in _cache:
        f = BDF(os.path.join(DL, rel))
        g = {}
        for ch in CHARS:
            if ord(ch) in f.g:
                px, dw = f.pixels(ord(ch)); g[ch] = (set(px), dw)
        _cache[rel] = Strike(name or os.path.basename(rel)[:-4], g, f.asc, f.desc)
    return _cache[rel]

def ttf(rel, em, name=None, asc=None, desc=None):
    """Rasterize an outline pixel font at its design size, 1 font pixel per image pixel, no antialiasing."""
    key = (rel, em)
    if key not in _cache:
        font = ImageFont.truetype(os.path.join(DL, rel), em)
        a, d = font.getmetrics()
        a = asc if asc is not None else a; d = desc if desc is not None else d
        g = {}
        for ch in CHARS:
            im = Image.new("1", (em * 3, em * 4), 0)
            ImageDraw.Draw(im).text((em, em), ch, font=font, fill=1)  # default anchor "la": y is the ascender line
            fa, _ = font.getmetrics()
            px = set()
            pix = im.load()
            for y in range(im.height):
                for x in range(im.width):
                    if pix[x, y]: px.add((x - em, y - em - fa + a))
            adv = font.getlength(ch)
            assert abs(adv - round(adv)) < 1e-6, (rel, ch, adv)
            g[ch] = (px, int(round(adv)))
        _cache[key] = Strike(name or os.path.basename(rel).split(".")[0].split("-")[0] + f" {em}px", g, a, d)
    return _cache[key]

def T(n, b=False): return bdf(f"terminus-font-4.49.1/ter-u{n}{'b' if b else 'n'}.bdf", f"Terminus {n}{' Bold' if b else ''}")
def F(n): return bdf(f"ucs/{n}.bdf", f"Fixed {n}")
def SP(n): return bdf(f"spleen-2.3.0/spleen-{n}.bdf", f"Spleen {n}")

def draw(img, x, y, text, strike, k=1, track=0, color=0):
    """Draw text with the line top at y. Each font pixel is a k by k block. Returns the end x."""
    pix = img.load(); W, H = img.size
    for ch in text:
        px, adv = strike.glyphs.get(ch, strike.glyphs["?"])
        for gx, gy in px:
            for dy in range(k):
                for dx in range(k):
                    X, Y = x + gx * k + dx, y + gy * k + dy
                    if 0 <= X < W and 0 <= Y < H: pix[X, Y] = color
        x += (adv + track) * k
    return x

def up(img, k):
    return img.resize((img.width * k, img.height * k), Image.NEAREST)

# --- Integer glyph sources (the .txt drawings the Integer importer writes) ---
def integer(root, grid, weight="regular", name=None):
    key = (root, grid, weight)
    if key in _cache: return _cache[key]
    hdr, g, cur, rows = {}, {}, None, []
    def flush():
        if cur is None: return
        px = {(x + cur.get("left", 0), y) for y, r in enumerate(rows) for x, c in enumerate(r) if c == "#"}
        g[chr(cur["cp"])] = (px, cur["adv"])
    for line in open(os.path.join(root, str(grid), weight + ".txt")):
        line = line.rstrip("\n")
        if line.startswith("# ") and ":" in line and line[2:].split(":")[0] in ("grid", "ascent", "descent", "above", "cap", "xheight"):
            k, v = line[2:].split(":"); hdr[k] = int(v)
        elif line.startswith("name:"):
            flush(); cur = {}; rows = []
        elif line.startswith("unicode:"): cur["cp"] = int(line.split("U+")[1], 16)
        elif line.startswith("advance:"): cur["adv"] = int(line.split(":")[1])
        elif line.startswith("left:"): cur["left"] = int(line.split(":")[1])
        elif line and set(line) <= {".", "#"}: rows.append(line)
    flush()
    ab = hdr.get("above", 0)
    g = {c: ({(x, y - ab) for x, y in px}, a) for c, (px, a) in g.items()}
    s = Strike(name or f"Integer {grid} {weight}", g, hdr["ascent"], hdr["descent"])
    s.grid = grid
    _cache[key] = s
    return s

FLEX = os.path.expanduser("~/.hermes/cache/scratch/integer-flex")
def IF(grid, weight="regular", wdth=100): return integer(f"{FLEX}/glyphs-flex-{wdth}", grid, weight, f"Integer Flex {grid} {weight}" + ("" if wdth == 100 else f" wdth {wdth}"))
def IM(grid, weight="regular", nd=False): return integer(f"{FLEX}/glyphs-mono" + ("-nd" if nd else ""), grid, weight, f"Integer Mono {grid} {weight}")
def IS(grid, weight="regular"): return integer("/Users/artifact/Code/integer/glyphs", grid, weight, f"Integer Sans {grid} {weight}")

# --- Fonts that fax software draws its page header with ---------------------
def spandsp():
    import re
    s = open(os.path.join(DL, "..", "fax", "faxfont.h")).read()
    v = [int(x, 16) for x in re.findall(r"0x[0-9A-Fa-f]+", s[s.index("header_font"):])]
    g = {}
    for ch in CHARS:
        c = ord(ch)
        if c < 256:
            rows = v[c * 16:c * 16 + 16]
            g[ch] = ({(15 - b, y) for y, r in enumerate(rows) for b in range(16) if r >> b & 1}, 16)
    return Strike("spandsp header_font 16x16", g, 12, 4)

def efax():
    import re
    s = open(os.path.join(DL, "..", "fax", "efaxlib.c")).read()
    body = s[s.index("uchar stdfont"):]; body = body[body.index("{") + 1:body.index("}")]
    v = [int(x) for x in re.findall(r"\d+", body)]
    buf, i = [], 0
    while i < len(v):
        if v[i] == 0: buf += [0] * v[i + 1]; i += 2
        else: buf.append(v[i]); i += 1
    return buf

def pcf(path, name):
    from PIL import PcfFontFile
    f = PcfFontFile.PcfFontFile(open(path, "rb"))
    g = {}
    asc = max(-f.glyph[i][1][1] for i in range(0x21, 0x5F) if f.glyph[i]); desc = max(f.glyph[i][1][3] for i in range(256) if f.glyph[i])
    for ch in CHARS:
        e = f.glyph[ord(ch) - 0x20] if 0x20 <= ord(ch) < 256 else None  # PIL indexes by the encoding table
        if not e: continue
        (dw, _), (x0, y0, x1, y1), _, im = e
        px = {(x + x0, y + y0 + asc) for y in range(im.height) for x in range(im.width) if im.getpixel((x, y))}
        g[ch] = (px, dw)
    return Strike(name, g, asc, desc)

def IFO(grid, weight="regular", wdth=38): return integer(f"{FLEX}/glyphs-flex-o30-{wdth}", grid, weight, f"Integer Flex {grid} {weight} opsz 30 wdth {wdth}")

def efax_strike(layout="rows"):
    b = efax(); g = {}
    for ch in CHARS:
        c = ord(ch)
        if c < 256:
            rows = [b[r * 256 + c] for r in range(16)] if layout == "rows" else b[c * 16:c * 16 + 16]
            g[ch] = ({(7 - bit, y) for y, v in enumerate(rows) for bit in range(8) if v >> bit & 1}, 8)
    return Strike("efax stdfont 8x16", g, 12, 4)
