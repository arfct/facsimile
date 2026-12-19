"""Hand-made bitmap faces: loaders for the files in dl/hm, and a measuring pass."""
import os, glob
from lib import *
from lib import _cache
from bdf import BDF
from fontTools.ttLib import TTFont

def HB(rel, name): return bdf("hm/" + rel, name)
def HT(rel, em, name, asc=None, desc=None): return ttf("hm/" + rel, em, name, asc, desc)

def prof(n):
    s = pcf(os.path.join(DL, "hm/profontx11/profont-x11", f"ProFont_r400-{n}.pcf"), f"ProFont {n}")
    return s

def l1_bdf(p):
    f = BDF(p); return sum(1 for c in L1 if c in f.g)
def l1_ttf(p):
    cm = TTFont(p).getBestCmap(); return sum(1 for c in L1 if c in cm)
L1 = list(range(0x20, 0x7F)) + list(range(0xA0, 0x100))

def stat(s):
    xs = [y for x, y in s.glyphs["x"][0]]
    xh = max(xs) - min(xs) + 1
    ws = {s.glyphs[c][1] for c in "iIlmMW0.1" if c in s.glyphs}
    return dict(name=s.name, cap=s.cap, xh=xh, h=s.height, asc=s.asc, desc=s.desc, adv=s.adv, prop=len(ws) > 1, advs=sorted(ws))

def pcf2(path, name):
    """PCF by character code (lib.pcf offsets by 0x20, which is right for the HylaFAX file only)."""
    from PIL import PcfFontFile
    f = PcfFontFile.PcfFontFile(open(path, "rb"))
    asc = max(-f.glyph[i][1][1] for i in range(0x21, 0x5F) if f.glyph[i]); desc = max(f.glyph[i][1][3] for i in range(256) if f.glyph[i])
    g = {}
    for ch in CHARS:
        e = f.glyph[ord(ch)] if ord(ch) < 256 else None
        if not e: continue
        (dw, _), (x0, y0, x1, y1), _, im = e
        g[ch] = ({(x + x0, y + y0 + asc) for y in range(im.height) for x in range(im.width) if im.getpixel((x, y))}, dw)
    return Strike(name, g, asc, desc)
def prof(n): return pcf2(os.path.join(DL, "hm/profontx11/profont-x11", f"ProFont_r400-{n}.pcf"), f"ProFont {n}")
def l1_pcf(p):
    from PIL import PcfFontFile
    f = PcfFontFile.PcfFontFile(open(p, "rb")); return sum(1 for c in L1 if c < 256 and f.glyph[c])

# ---- catalogue ---------------------------------------------------------------
G = lambda *a: HB(*a)
def TAM(n, b=False): return HB(f"tamzen/bdf/Tamzen{n}{'b' if b else 'r'}.bdf", f"Tamzen {n}{' Bold' if b else ''}")
def GAL(n, v=""): return HB(f"galmuri-x/Galmuri{n}{v}.bdf", f"Galmuri{n}{v}")
def GOHU(n, b=False): return HB(f"gohufont/gohufont-{n}{'b' if b else ''}.bdf", f"Gohufont {n}{' Bold' if b else ''}")
def COZ(): return HB("cozette-rel/cozette.bdf", "Cozette 13")
def PO(n=16, b=False, mono=False):
    f = f"pixop/PixelOperator{'Mono' if mono else ''}{'8' if n == 8 else ''}{'-Bold' if b else ''}.ttf"
    return HT(f, n, f"Pixel Operator{' Mono' if mono else ''} {n}{' Bold' if b else ''}", 13 if n == 16 else 7, 3 if n == 16 else 1)
def CKG(): return HT("ChiKareGo2.ttf", 16, "ChiKareGo2", 12, 3)
def FK(): return HT("FindersKeepers.ttf", 16, "FindersKeepers", 11, 2)
def FF(b=False): return HT(f"open-relay/Fairfax/Fairfax{'Bold' if b else ''}.ttf", 12, f"Fairfax{' Bold' if b else ''}", 9, 3)
def UNI(): return HB("unifont/unifont-18.0.02.bdf", "Unifont 16")
def PF(n): return prof(n)
