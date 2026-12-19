import glob, os, sys
from bdf import BDF
from fontTools.ttLib import TTFont
L1 = [c for c in range(0x20, 0x7F)] + [c for c in range(0xA0, 0x100)]
def cov(have):
    miss = [c for c in L1 if c not in have]
    return f"L1 {len(L1)-len(miss)}/{len(L1)}" + (" missing " + "".join(chr(c) for c in miss[:12]) if miss else "")
bd = sorted(glob.glob("dl/terminus-font-4.49.1/ter-u*[nb].bdf")) + sorted(glob.glob("dl/spleen-2.3.0/*.bdf")) + ["dl/ucs/%s.bdf" % n for n in "4x6 5x7 5x8 6x9 6x10 6x12 6x13 6x13B 7x13 7x13B 7x14 7x14B 8x13 8x13B 9x15 9x15B 9x18 9x18B 10x20".split()] + ["dl/tomthumb.bdf"]
for p in bd:
    if not os.path.exists(p): print("MISSING", p); continue
    f = BDF(p)
    print(f"{os.path.basename(p):22s} cell {f.g[65]['dw']}x{f.height} cap {f.cap()} x {f.xh()} stem {f.stem()} asc {f.asc} desc {f.desc} glyphs {len(f.g)} {cov(f.g)}")
print()
for p in sorted(glob.glob("dl/*.ttf")) + glob.glob("dl/departure/*/*.otf") + glob.glob("dl/spleen-2.3.0/*.otf")[:1]:
    t = TTFont(p); upm = t["head"].unitsPerEm; os2 = t["OS/2"]; cmap = t.getBestCmap(); hm = t["hmtx"]
    gs = t.getGlyphSet()
    from fontTools.pens.boundsPen import BoundsPen
    def b(ch):
        bp = BoundsPen(gs); gs[cmap[ord(ch)]].draw(bp); return bp.bounds
    # find pixel unit: gcd of coordinates of H, E, a
    from math import gcd
    from fontTools.pens.recordingPen import RecordingPen
    g = 0
    for ch in "HEag5":
        rp = RecordingPen(); gs[cmap[ord(ch)]].draw(rp)
        for op, args in rp.value:
            for pt in args:
                g = gcd(g, int(round(pt[0]))); g = gcd(g, int(round(pt[1])))
    H = b("H"); x = b("x")
    adv = sorted({hm[cmap[ord(c)]][0] for c in "HiMW.1 "})
    axes = [a.axisTag for a in t["fvar"].axes] if "fvar" in t else []
    print(f"{os.path.basename(p):28s} upm {upm} pixel {g} em {upm/g if g else 0:.2f}px cap {H[3]/g:.1f} xh {x[3]/g:.1f} asc {t['hhea'].ascent/g:.1f} desc {t['hhea'].descent/g:.1f} adv(px) {[a/g for a in adv]} axes {axes} {cov(cmap)}")
