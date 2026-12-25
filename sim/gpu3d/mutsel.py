#!/usr/bin/env python3
"""mutsel.py SRC LIST: in a COPY of the source, every planted bug (`ifdef NAME) becomes a run-time choice, +mut=N (N: its line in LIST, from 1;
0 or none: no bug), so one build holds them all. Simulation only."""
import re, sys, glob
src, names = sys.argv[1], [l.strip() for l in open(sys.argv[2]) if l.strip()]
N = {n: i + 1 for i, n in enumerate(names)}; done = set()
S = lambda n: f'(gxmut::sel == {N[n]})'
code = lambda b: '\n'.join(b)
def strip(b): return '\n'.join(re.sub(r'\s*//.*$', '', l) for l in b if re.sub(r'\s*//.*$', '', l).strip())
def sub(t, a, b):
    assert t.count(a) == 1, (a, t); return t.replace(a, b)
def manual(n, m, g, k):   # m: the bug's lines, g: the good ones, k: which of its places in the file
    s = S(n); G = strip(g)
    if n == 'GXENG_BEGF_LM_MUT': return sub(G, "e_hidx == 6'd23)", f"e_hidx == 6'd23 && (!{s} || e_data[4]))")
    if n == 'GXENG_BEGF_OPEN_MUT' and k == 1: return sub(G, 'k_beg && (BGS || !e_data[1]) && go_beg) || fpm;', f'k_beg && ({s} ? !e_data[1] && go_tok && !lu_busy && !pu_strip : (BGS || !e_data[1]) && go_beg)) || fpm;')
    if n == 'GXENG_LSM_MUT' and k == 0: return sub(G, 'wire ready = ', f"wire ready = {s} && k_mat ? 1'b1 : ")
    if n == 'GXENG_VMM_AFF_MUT': return sub(strip(m), 'else if (', f'else if (!{s} && ')
    if n == 'GXENG_VMM_ROW_MUT': return sub(G, 'always_comb if (s_m12)', f'always_comb if ({s}) {{sm_r, sm_c}} = wa_m[3:0]; else if (s_m12)')
    if n == 'GXENG_MXF_MUT' and 'GXENG_MXH_MUT' in N:      # (the other bug is inside its good branch)
        G = re.sub(r'`ifdef GXENG_MXH_MUT.*?`else\n(.*?)`endif\n', r'\1', G, flags=re.S); done.add('GXENG_MXH_MUT')
        G = sub(G, 'mrun && a_nx != NX_DISP', f"mrun && ({S('GXENG_MXH_MUT')} || a_nx != NX_DISP)")
    if n == 'GXENG_MXF_MUT': return sub(G, '(k_m || (dirty || mrun)', f'(k_m || {s} && dirty || (dirty || mrun)')
    if n == 'GXENG_TGN_MUT': return sub(G, "signed'(tx_nz)", f"signed'({s} ? Pf[29:20] : tx_nz)")
    if n == 'GXFU_EPDIRTY_MUT': return sub(strip(m), 'if (', f'if ({s} || ')
    if n == 'GXFU_EPK_MUT': return sub(G, '&& !kill', f'&& ({s} || !kill)')
    if n == 'GXFU_EPVS_MUT': return sub(G, '{eg, ak}', f'{{eg, {s} ? kb_ : ak}}')
    if n == 'GXL3_DD_MUT': return sub(G, 'if (dl6)', f'if ({s} ? dl5 : dl6)')
    if n == 'GXL3_LI_MUT' and "li1, 4'(LAL)}" in G: return sub(sub(G, "li1, 4'(LAL)}", f"{s} ? li0 : li1, 4'(LAL)}}"), "li2, 4'(LAL)", f"{s} ? li1 : li2, 4'(LAL)")
    if n == 'GXL3_LI_MUT': return sub(G, 'if (!LST) lra =', f"if ({s}) lra = LST ? {{2'b00, li0, 1'b0, sl}} : {{2'b10, li1, 4'(LAL) + {{2'd0, sl[1:0]}}}}; else if (!LST) lra =")
    if n == 'GXL3_Z_MUT': return sub(G, 'if (z1p)', f'if (z1p && !{s})')
    if n == 'GXENG_M32_SEQ_MUT': return sub(G, 'cond = M3X ? s_seq', f'cond = M3X ? ({s} || s_seq)')
    if n == 'GXENG_M32_LN0_MUT': return sub(G, "!(M3X && vsel == 2'd0)", f"({s} || !(M3X && vsel == 2'd0))")
    if n == 'GXENG_TG3_KEEP_MUT': return sub(G, '|| t3_r)', f'|| t3_r && !{s})')
    if n == 'GXL3_LVW_MUT': return sub(G, 'lv_bz = LST', f'lv_bz = !{s} && LST')
    if n == 'GXENG_BEGS_LK_MUT':    # (the other amask bug is inside its good branch)
        a = re.findall(r'amask = (.*?);', strip(g), re.S); b = re.search(r'amask = (.*?);', strip(m), re.S)[1]; assert len(a) == 2
        done.add('GXENG_AMASK_MUT'); return f"wire [7:0] amask = {s} ? ({b}) : {S('GXENG_AMASK_MUT')} ? ({a[0]}) : ({a[1]});"
    if n == 'GXCULL1_FIT_MUT': return sub(G, 'm[j] = cl &&', f'm[j] = cl && ({s} ? j != 0 : 1) &&')
    if n == 'GXCULL1_KILL_MUT': return sub(G, 'nv && !kill', f'nv && ({s} || !kill)')
    if n == 'GXCULL1_NF_MUT': return sub(G, '|| acc[31', f'|| ({s} ? j != 4 : 1) && acc[31')
    if n == 'GXCULL1_SX_MUT': return sub(G, '{2{acc[24]}}', f'{{2{{acc[24] && !{s}}}}}')
    if n == 'GXCLIP1_W24_MUT': return sub(sub(G, 'wa24 = w2v ?', f'wa24 = {s} ? w2v && gc[5] : w2v ?'), 'wb24 = !w2v', f'wb24 = !{s} && !w2v')
    if n == 'GXCLIP1_BYP_MUT': return f'if (!{s}) begin\n{strip(g)}\nend'
    if n == 'GXROM_IMT_MUT': return f'begin int s; if ($value$plusargs("mut=%d", s) && s == {N[n]}) {strip(m).strip()} end'
def auto(n, m, g):
    s, a, b = S(n), strip(m), strip(g); r = re.compile(r'\s*((?:always_ff @\(posedge clk\) \w+\s*<=)|(?:assign\s+\w+\s*=)|(?:wire\s+(?:signed\s+)?(?:\[[^\]]*\]\s*)?\w+\s*=))(.*);\s*$', re.S)
    x, y = r.match(a), r.match(b)
    if x and y and ';' not in x[2] + y[2]:
        assert re.sub(r'\s', '', x[1]) == re.sub(r'\s', '', y[1]); return f'{y[1]} {s} ? ({x[2]}) : ({y[2]});'
    assert not re.search(r'\b(wire|assign|always\w*|logic)\b', a + b) and not re.match(r'\s*else', a + b), (n, a, b)
    return (f'if ({s}) begin\n{a}\nend else begin\n{b}\nend' if a and b else f'if ({s}) begin\n{a}\nend' if a else f'if (!{s}) begin\n{b}\nend')
for f in sorted(glob.glob(src + '/rtl/gpu3d/*.sv')):
    L = open(f).read().split('\n'); o = []; i = 0; seen = {}; ch = False
    while i < len(L):
        h = re.match(r'\s*`(ifdef|ifndef) (\w+)\s*$', L[i])
        if not h or h[2] not in N: o.append(L[i]); i += 1; continue
        d = 1; j = i + 1; a, b = [], []; cur = a
        while True:
            l = L[j]
            if re.match(r'\s*`if', l): d += 1
            if re.match(r'\s*`endif', l):
                d -= 1
                if d == 0: break
            if d == 1 and re.match(r'\s*`else', l): cur = b
            else: cur.append(l)
            j += 1
        n = h[2]; m, g = (a, b) if h[1] == 'ifdef' else (b, a)
        if n in ('GXENG_VMM_AFF_MUT', 'GXFU_EPDIRTY_MUT'): m = g      # (ifndef: only a good branch)
        k = seen.get(n, 0); seen[n] = k + 1
        t = manual(n, m, g, k) or auto(n, m, g); o += t.split('\n'); done.add(n); ch = True; i = j + 1
        print(f'--- {n}\n{t}')
    if ch: open(f, 'w').write('\n'.join(o))
p = src + '/rtl/gpu3d/gpu3d_gxu_pkg.sv'; t = open(p).read(); open(p, 'w').write('package gxmut;\n    int sel /*verilator public*/ = 0;\nendpackage\n' + t)
p = src + '/rtl/gpu3d/gpu3d_geom.sv'; t = open(p).read(); i = t.rindex('endmodule')
open(p, 'w').write(t[:i] + '    initial if (!$value$plusargs("mut=%d", gxmut::sel)) gxmut::sel = 0;\n' + t[i:])
assert done == set(names), set(names) - done; print(len(done), 'bugs')
