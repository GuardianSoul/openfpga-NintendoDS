#!/usr/bin/env python3
"""Apply proven netlist simplifications to a quartus_cdb --vqm netlist (text in, text out).
  dup : merge nets proven equal as functions (PKL.proven, from feq4.py): every reader of a duplicate reads the kept
        net; a LUT input takes either polarity, any other input only the same polarity. Cells left unread are removed.
  edc : constants and wires found under enable don't-cares (PKL.edc, from edc1.py). Sound alone; NOT to be mixed
        with dup without analysing again (a merged cell gains readers the don't-care analysis did not see).
usage: netopt.py PKL IN.vqm OUT.vqm dup|edc"""
import os
import pickle, re, sys, collections
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from vqm import sigs, CELL, PORT
pkl, fin, fout, mode = sys.argv[1:5]
cells, alias = pickle.load(open(pkl, 'rb'))
OUTS = {'cyclonev_lcell_comb': ('combout', 'sumout', 'cout', 'shareout'), 'dffeas': ('q',),
        'cyclonev_ram_block': ('portadataout', 'portbdataout'), 'cyclonev_mlab_cell': ('portbdataout',),
        'cyclonev_mac': ('resulta', 'resultb', 'scanout', 'chainout', 'dftout'), 'cyclonev_io_obuf': ('o', 'obar'),
        'cyclonev_ddio_out': ('dataout', 'dfflo', 'dffhi')}
SKIP = ('cyclonev_pll_output_counter', 'cyclonev_pll_refclk_select', 'cyclonev_pll_reconfig', 'cyclonev_fractional_pll')
DIN = ('dataa', 'datab', 'datac', 'datad', 'datae', 'dataf', 'datag')
LOUT = OUTS['cyclonev_lcell_comb']
lc = {n: c for n, c in cells.items() if c['type'] == 'cyclonev_lcell_comb'}
drv = {}
for n, c in lc.items():
    for o in LOUT:
        if o in c['ports']: drv[c['ports'][o][0]] = (n, o)
def res(s):
    inv = False; k = 0
    while s in alias and k < 16:
        s, i = alias[s]; inv ^= i; k += 1
    return s, inv
inv_alias = {}
for a, (b, i) in alias.items():
    if i and (b not in inv_alias or '__ALT_INV__' in a): inv_alias[b] = a
rep = {}; econst = {}; ewire = {}
if mode == 'dup':
    proven, unknown = pickle.load(open(pkl + '.proven', 'rb'))
    depth = {}
    def dep(b):
        st = [b]
        while st:
            x = st[-1]
            if x in depth: st.pop(); continue
            if x not in drv: depth[x] = 0; st.pop(); continue
            c = lc[drv[x][0]]; ins = [res(c['ports'][p][0])[0] for p in DIN + ('cin', 'sharein') if p in c['ports']]
            need = [i for i in ins if i not in depth]
            if need: st.extend(need); continue
            depth[x] = 1 + max([depth[i] for i in ins] or [0]); st.pop()
        return depth[b]
    for g in proven:
        if any(x[0] not in drv for x in g): print('group skipped (net not in this parse):', g[0][0][-60:]); continue
        g = [x for x in g if drv[x[0]][1] in ('combout', 'sumout')]   # a carry or share output feeds only its chain
        if len(g) < 2: continue
        # the shallowest member is kept: it cannot depend on a deeper member, so no merge closes a loop
        g = sorted(g, key=lambda x: (dep(x[0]), drv[x[0]][1] != 'combout', x[0]))
        k0, i0 = g[0]
        for net, inv in g[1:]: rep[net] = (k0, inv ^ i0)
elif mode == 'edc':
    result = pickle.load(open(pkl + '.edc', 'rb'))
    for n, r in result.items():
        if n not in lc or r[0] not in ('const', 'wire'): continue
        net = lc[n]['ports']['combout'][0]
        if r[0] == 'const': econst[net] = bool(r[1])
        elif r[0] == 'wire': ewire[net] = (lc[n]['ports'][r[1]][0], bool(r[2]))
new_alias = {}          # new inverted alias name -> base
def netname(b, inv):
    if not inv: return b
    if b in inv_alias: return inv_alias[b]
    k = b.rfind('|')
    a = b[:k + 1] + '__ALT_INV__' + b[k + 1:]
    assert a not in alias and a not in cells and a not in drv, a
    inv_alias[b] = a; new_alias[a] = b; alias[a] = (b, True)
    return a
nsub = collections.Counter()
def subst(ctype, port, s):
    lutin = ctype == 'cyclonev_lcell_comb' and port in DIN
    if port in ('cin', 'sharein'): return s          # a carry chain keeps its own cells: no hop between chains
    b, inv = res(s); changed = False
    for _ in range(64):
        if b in rep and (lutin or not rep[b][1]):
            k, ri = rep[b]; b = k; inv ^= ri; changed = True; continue
        if b in econst:
            nsub['const'] += 1; return 'vcc' if (econst[b] ^ inv) else 'gnd'
        if b in ewire:
            w, wi = ewire[b]; b, i2 = res(w); inv ^= wi ^ i2; changed = True; continue
        break
    if not changed: return s
    nsub['net'] += 1
    return netname(b, inv)
# 1. substitute in the parsed netlist, then liveness of logic cells
for n, c in cells.items():
    if c['type'] in SKIP: continue
    outs = OUTS[c['type']]
    for p, ss in c['ports'].items():
        if p in outs: continue
        c['ports'][p] = [subst(c['type'], p, s) for s in ss]
for a in list(alias):
    b, i = alias[a]
    if not i and a not in new_alias:
        nb = subst('alias', 'in', b)
        if nb != b: alias[a] = (nb, False)       # a plain alias (an output pin or renamed net) follows too
live = set(); stack = []
def use(sig):
    b, _ = res(sig)
    if b in drv:
        c = drv[b][0]
        if c not in live: live.add(c); stack.append(c)
for n, c in cells.items():
    if n in lc: continue
    outs = OUTS.get(c['type'], ())
    for p, ss in c['ports'].items():
        if p in outs: continue
        for s in ss: use(s)
for a, (b, i) in alias.items():
    if not i: use(b)
while stack:
    c = stack.pop()
    for p, ss in lc[c]['ports'].items():
        if p in LOUT: continue
        for s in ss: use(s)
# no combinational loop may appear: every logic cell must still have a finite depth
def loopcheck():
    state = {}
    for n0 in live:
        if n0 in state: continue
        st = [(n0, 0)]
        while st:
            n, k = st[-1]
            if k == 0:
                if state.get(n) == 2: st.pop(); continue
                state[n] = 1
            ins = [res(s_)[0] for p_, ss in lc[n]['ports'].items() if p_ not in LOUT for s_ in ss]
            ins = [drv[b_][0] for b_ in ins if b_ in drv]
            if k < len(ins):
                st[-1] = (n, k + 1); m = ins[k]
                if state.get(m) == 1: raise SystemExit('LOOP through ' + m)
                if state.get(m) != 2: st.append((m, 0))
            else:
                state[n] = 2; st.pop()
loopcheck()
# a carry chain stays whole or goes whole: quartus_map refuses a chain cut short (shared arithmetic)
par = {n: n for n in lc}
def find(x):
    while par[x] != x:
        par[x] = par[par[x]]; x = par[x]
    return x
for n, c in lc.items():
    for p_ in ('cin', 'sharein'):
        if p_ in c['ports']:
            b_ = res(c['ports'][p_][0])[0]
            if b_ in drv: par[find(n)] = find(drv[b_][0])
members = collections.defaultdict(list)
for n in lc: members[find(n)].append(n)
grew = True; kept = 0
while grew:
    grew = False
    for r_, ms in members.items():
        if len(ms) > 1 and any(m in live for m in ms) and not all(m in live for m in ms):
            for m in ms:
                if m not in live: live.add(m); stack.append(m); kept += 1
            grew = True
    while stack:
        c = stack.pop()
        for p_, ss in lc[c]['ports'].items():
            if p_ in LOUT: continue
            for s_ in ss: use(s_)
print('chain cells kept to leave chains whole:', kept)
dead = set(n for n in lc if n not in live)
deadnets = set()
for n in dead:
    for o in LOUT:
        if o in lc[n]['ports']: deadnets.add(lc[n]['ports'][o][0])
# a chain whose top cell went: the new top cell's carry and share outputs are read by nobody; drop the ports, as the
# netlist writer does for a chain's last cell (quartus_map refuses a shared-arithmetic chain left open)
used = set()
for n, c in cells.items():
    if n in dead: continue
    outs = OUTS.get(c['type'], ())
    for p_, ss in c['ports'].items():
        if p_ in outs: continue
        for s_ in ss: used.add(res(s_)[0])
for a_, (b_, i_) in alias.items():
    if not i_: used.add(res(b_)[0])
dropped = {}
for n in lc:
    if n in dead: continue
    for o in ('cout', 'shareout'):
        if o in lc[n]['ports'] and lc[n]['ports'][o][0] not in used:
            dropped.setdefault(n, set()).add(o)
print('open carry outputs dropped on', len(dropped), 'cells')
print(mode, 'substitutions', dict(nsub), 'new inverted aliases', len(new_alias), 'logic cells removed', len(dead), 'of', len(lc))
# 2. rewrite the text
PLAIN = re.compile(r'^[A-Za-z_][A-Za-z0-9_$]*(\[\d+\])?$|^\d+\'[bdh][0-9a-fA-F]+$')
src = open(fin, errors='replace').read()
ESCAPED = set(re.findall(r'^wire \\([A-Za-z_][A-Za-z0-9_$]*\[\d+\]) ;$', src, re.M))      # (nl.py's em)
def emit(s): return s if PLAIN.match(s) and s not in ESCAPED else '\\' + s + ' '
src = src.replace('| renamed_net_', '|renamed_net_').replace('__ALT_INV__ renamed_net_', '__ALT_INV__renamed_net_')
src = src.split('\n')
out = []; i = 0; N = len(src); nrew = 0
ASG = re.compile(r'^assign (\S+)\s+= (~ )?(\S+)\s*;$')
while i < N:
    l = src[i]
    m = CELL.match(l)
    if m:
        ctype = m.group(1); name = m.group(2).lstrip('\\').strip()
        j = i
        while not src[j].endswith(');'): j += 1
        if name in dead:
            i = j + 1; continue
        body = '\n'.join(src[i:j + 1])
        if ctype not in SKIP:
            c = cells[name]; outs = OUTS[ctype]
            def fix(pm):
                p = pm.group(1)
                if p in outs: return pm.group(0)
                old = sigs(pm.group(2)); new = c['ports'][p]
                if old == new: return pm.group(0)
                global nrew; nrew += 1
                if pm.group(2).strip().startswith('{'): return '.' + p + '({' + ','.join(emit(s) for s in new) + '})'
                assert len(new) == 1
                return '.' + p + '(' + emit(new[0]) + ')'
            body = PORT.sub(fix, body)
            if name in dropped:
                for o in dropped[name]:
                    body, k = re.subn(r',\n\t\.' + o + r'\(\S+\s*\)', '', body)
                    assert k == 1, (name, o, body)
        out.append(body); i = j + 1; continue
    if l.startswith('defparam '):
        nm = l.split()[1].lstrip('\\')
        if nm in dead: i += 1; continue
    elif l.startswith('assign '):
        m = ASG.match(l)
        if m:
            a = m.group(1).lstrip('\\'); b = m.group(3).lstrip('\\')
            if b in deadnets: i += 1; continue
            if a in alias and not alias[a][1] and alias[a][0] != b:
                l = 'assign ' + emit(a) + ' = ' + emit(alias[a][0]) + ';'; nrew += 1
        if l == "assign vcc = 1'b1;":
            out.append(l)
            for a, b in new_alias.items(): out.append('assign ' + emit(a) + ' = ~ ' + emit(b) + ';')
            i += 1; continue
    elif l == 'wire gnd;':
        for a in new_alias: out.append('wire ' + emit(a) + ';')
    out.append(l); i += 1
open(fout, 'w').write('\n'.join(out))
print('ports rewritten', nrew, 'lines', len(src), '->', len(out))
