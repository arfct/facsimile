"""Scratch: subset a source variable font to Integer's charset and give its glyphs the names the importer expects."""
import io, sys
from fontTools import subset
from fontTools.ttLib import TTFont
src, out = sys.argv[1], sys.argv[2]
inter = TTFont('/Users/artifact/Code/integer/vendor/inter/InterVariable.ttf')
icmap = inter.getBestCmap()
charset = sorted({int(l.strip()[2:], 16) for l in open('charset.txt') if l.strip().startswith('U+')})
f = TTFont(src)
have = [cp for cp in charset if cp in f.getBestCmap()]
s = subset.Subsetter(subset.Options(layout_features=[], name_IDs=['*'], notdef_outline=True, recalc_bounds=True, glyph_names=True))
s.populate(unicodes=have); s.subset(f)
buf = io.BytesIO(); f.flavor = None; f.save(buf); f = TTFont(io.BytesIO(buf.getvalue()))
for t in ('HVAR', 'MVAR', 'GDEF', 'GPOS', 'GSUB', 'STAT'):
    if t in f: del f[t]
for t in list(f.keys()):
    if t != 'GlyphOrder': f[t]
cmap = f.getBestCmap()
ren = {}
used = set()
for cp, g in cmap.items():
    n = icmap.get(cp)
    if n and g not in ren and n not in used:
        ren[g] = n; used.add(n)
order = f.getGlyphOrder()
m = {g: ren.get(g, g if g not in used else g + '.src') for g in order}
glyf = f['glyf']
for g in order: glyf[g]
gv = {k: f['gvar'].variations[k] for k in order if k in f['gvar'].variations}
for g in glyf.glyphs.values():
    if g.isComposite():
        for c in g.components: c.glyphName = m[c.glyphName]
glyf.glyphs = {m[k]: v for k, v in glyf.glyphs.items()}
f['hmtx'].metrics = {m[k]: v for k, v in f['hmtx'].metrics.items()}
f['gvar'].variations = {m[k]: v for k, v in gv.items()}
for t in f['cmap'].tables: t.cmap = {cp: m[g] for cp, g in t.cmap.items()}
new = [m[g] for g in order]
f.setGlyphOrder(new); glyf.glyphOrder = new
post = f['post']; post.formatType = 2.0; post.extraNames = []; post.mapping = {}
f.save(out)
g = TTFont(out); c = g.getBestCmap()
print(out, len(g.getGlyphOrder()), 'glyphs;', [c[ord(x)] for x in 'IHx0é:'], 'not in source:', [f'U+{cp:04X}' for cp in charset if cp not in c])
