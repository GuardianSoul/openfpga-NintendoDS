#!/usr/bin/env python3
"""pllrtl.py IN.vqm OUT.vqm [B1|B2]: take the PLL atoms out of a post-map VQM and instantiate the design's own PLL
modules (RTL) in their place, so the PLL is elaborated from source exactly as in the normal flow. (quartus_map cannot
read back the fractional PLL's 32-bit division from a VQM: it takes the number as signed and refuses it, and with any
substitute the PLL would run at another frequency.)"""
import re, sys
fin, fout = sys.argv[1:3]; style = sys.argv[3] if len(sys.argv) > 3 else 'B2'
src = open(fin, errors='replace').read()
CORE = 'core_top:ic|nds_pll_ds:core_pll|altera_pll:pll|'
AUD = 'core_top:ic|mf_audio_pll:audio_pll|mf_audio_pll_0002:mf_audio_pll_inst|altera_pll:altera_pll_i|'
lines = src.split('\n'); out = []; i = 0; npll = 0; vid2x = None
pllnames = set()
while i < len(lines):
    l = lines[i]
    m = re.match(r'^(cyclonev_pll_\w+|cyclonev_fractional_pll) (\S+)', l)
    if m:
        pllnames.add(m.group(2)); npll += 1
        while not lines[i].endswith(');'): i += 1
        i += 1; continue
    if l.startswith('defparam '):
        nm = l.split()[1]
        if nm in pllnames:
            if 'general[3].gpll~PLL_OUTPUT_COUNTER' in nm and '.output_clock_frequency' in l and CORE in nm: vid2x = '33.513982' in l
            i += 1; continue
    out.append(l); i += 1
assert npll == 16 and vid2x is not None, (npll, vid2x)
src = '\n'.join(out)
# the nets the PLLs drive get plain names of their own (a net of the instance must not share a name with one outside)
ren = {}
for k in range(9): ren['\\' + CORE + 'outclk_wire[%d]' % k] = '\\core_top:ic|pll_core_clk%d' % k
ren['\\' + CORE + 'locked_wire[0]'] = '\\core_top:ic|pll_core_locked'
for k in range(2): ren['\\' + AUD + 'outclk_wire[%d]' % k] = '\\core_top:ic|pll_audio_clk%d' % k
used = {}
def sub(m):
    t = m.group(0)
    if t in ren: used[t] = used.get(t, 0) + 1; return ren[t]
    return t
src = re.sub(r'\\\S+', sub, src)
def net(k): return ren[k] + ' ' if k in used else ''
cn = '\\core_top:ic|nds_pll_ds:core_pll ' if style == 'B1' else '\\core_top:ic|core_pll '
an = '\\core_top:ic|mf_audio_pll:audio_pll ' if style == 'B1' else '\\core_top:ic|audio_pll '
P = ['clk_bus', 'clk_mem', 'clk_cram', 'clk_vid', 'clk_vid90', 'clk_sys', 'clk_cpu', 'clk_2x', 'clk_sys_e']
inst = ['nds_pll_ds ' + cn + '(', '\t.refclk(\\clk_74a~input ),', '\t.rst(\\core_top:ic|__ALT_INV__power_reset_n ),']
for k, p in enumerate(P): inst.append('\t.%s(%s),' % (p, net('\\' + CORE + 'outclk_wire[%d]' % k)))
inst.append('\t.locked(%s));' % net('\\' + CORE + 'locked_wire[0]'))
inst.append('defparam ' + cn + '.VID2X = %d;' % (1 if vid2x else 0))
inst += ['', 'mf_audio_pll ' + an + '(', '\t.refclk(\\clk_74b~input ),', '\t.rst(\\core_top:ic|__ALT_INV__power_reset_n ),',
         '\t.outclk_0(%s),' % net('\\' + AUD + 'outclk_wire[0]'), '\t.outclk_1(%s),' % net('\\' + AUD + 'outclk_wire[1]'), '\t.locked());', '']
k = src.rindex('endmodule')
src = src[:k] + '\n'.join(inst) + '\n' + src[k:]
open(fout, 'w').write(src)
print('PLL atoms removed: %d; nets renamed: %s; VID2X %s' % (npll, {k[-14:]: v for k, v in used.items()}, vid2x))
