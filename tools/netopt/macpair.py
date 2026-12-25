#!/usr/bin/env python3
"""macpair.py NET.pkl NET.vqm OUT.vqm [BLOCKS]: two DSP atoms that use one 18x18 multiplier each become one atom, until the netlist
has at most BLOCKS (66, the 5CEBA4's) DSP atoms.

A DSP block holds two independent 18x18 multipliers (operation_mode M18X18_FULL): ax * ay -> resulta and bx * by -> resultb, each with
its own signs, widths and pre-adder. quartus_map writes an atom per multiplier, and the fitter joins two of them only where it can do so
after its register packing: in every fit so far just the ARM9's pair (67 atoms, 66 blocks). #4427 had 68 atoms: "Cannot place the
following 1 DSP cells". Here the join is made in the netlist. No logic, no register and no net changes: the second atom's a half
becomes the first one's b half, with the same nets on it.

Only two multipliers of the same module instance (far apart, a pair would tie two units together), and only atoms without anything the
two halves share: no clock, clear or enable, no chain, no scan path, sub and negate at 0, no coefficients; no pre-adder either (whether
one half may have it alone is not known). The product's bits above 36, which the b half does not have, must be read by nothing.
Order: by name, so the ARM7's pair (nowhere near a timing limit) goes before the ARM9's, whose two products are registered in the same
clock under the same enable and so may still move into the block's one output register. If atoms are left over, the fitter has to join
them itself, as before. OUT.vqm is written only if something was joined. macpairchk.py checks the result on its own."""
import sys, re, pickle
CLK = ('ax_clock', 'ay_scan_in_clock', 'az_clock', 'bx_clock', 'by_clock', 'bz_clock', 'coef_sel_a_clock', 'coef_sel_b_clock',
       'sub_clock', 'negate_clock', 'accumulate_clock', 'load_const_clock', 'output_clock')
def single(cells, alias, used, n):
    """the reason why atom n cannot be one of a pair, or None"""
    c = cells[n]; P = c['ports']; Q = {k: v.strip('"').upper() for k, v in c['params'].items()}
    if Q.get('OPERATION_MODE', Q.get('operation_mode')) != 'M18X18_FULL': return 'not two independent multipliers'
    if set(P) - {'sub', 'negate', 'ax', 'ay', 'resulta'}: return 'other ports: ' + ' '.join(sorted(set(P) - {'sub', 'negate', 'ax', 'ay', 'resulta'}))
    if any(P.get(p, ['gnd']) != ['gnd'] for p in ('sub', 'negate')): return 'sub or negate used'
    if any(Q.get(k, 'NONE') != 'NONE' for k in CLK): return 'a clock'
    if any(Q.get(k, 'FALSE') != 'FALSE' for k in ('use_chainadder', 'enable_double_accum', 'ay_use_scan_in', 'by_use_scan_in', 'delay_scan_out_ay',
                                                  'delay_scan_out_by', 'preadder_subtract_a', 'preadder_subtract_b')): return 'chain, scan or pre-adder'
    if any(Q.get(k, 'INPUT') != 'INPUT' for k in ('operand_source_max', 'operand_source_may', 'operand_source_mbx', 'operand_source_mby')): return 'an operand from elsewhere'
    if any(v != '0' for k, v in Q.items() if k.startswith('coef_a_') or k.startswith('coef_b_') or k in ('mode_sub_location', 'load_const_value')): return 'a coefficient'
    if int(Q['ax_width']) > 18 or int(Q['ay_scan_in_width']) > 19: return 'too wide'
    if any(x in used for x in P['resulta'][:-37]): return 'a product bit above 36 is read'
    return None
def readers(cells, alias):
    """every net that something reads: a cell's input, or the right side of an assignment"""
    out = {'cyclonev_lcell_comb': ('combout', 'sumout', 'cout', 'shareout'), 'dffeas': ('q',), 'cyclonev_mac': ('resulta', 'resultb', 'scanout', 'chainout', 'dftout')}
    u = set()
    for c in cells.values():
        for p, s in c['ports'].items():
            if p not in out.get(c['type'], ()): u.update(s)          # (an unknown type's outputs count as read: on the safe side)
    u.update(b for b, _ in alias.values())
    return u
def plan(cells, alias, blocks):
    macs = [n for n, c in cells.items() if c['type'] == 'cyclonev_mac']; used = readers(cells, alias)
    why = {n: single(cells, alias, used, n) for n in macs}
    free = sorted(n for n in macs if why[n] is None); got = []
    for a, b in zip(free, free[1:]):                                              # (sorted: an instance's atoms are neighbors)
        if len(macs) - len(got) <= blocks: break
        if a.rsplit('|', 1)[0] == b.rsplit('|', 1)[0] and not (got and got[-1][1] == a): got.append((a, b))
    return macs, free, got
def tokens(body, port):
    """the raw text of a port's signals, most significant first"""
    m = re.search(r'\.%s\(\{(.*?)\}\)' % port, body, re.S)
    if not m: sys.exit('macpair: no %s({...}) in the atom' % port)
    t = m.group(1); out = []; i = 0
    while i < len(t):
        if t[i] in ' ,\n\t': i += 1; continue
        if t[i] == '\\': j = t.index(' ', i) + 1 if ' ' in t[i:] else len(t)     # an escaped name ends at a blank
        else:
            j = i
            while j < len(t) and t[j] not in ', \n\t': j += 1
        out.append(t[i:j]); i = j
    return out
def main():
    pkl, src, dst = sys.argv[1:4]; blocks = int(sys.argv[4]) if len(sys.argv) > 4 else 66
    cells, alias = pickle.load(open(pkl, 'rb'))
    macs, free, got = plan(cells, alias, blocks)
    for n in free: print('one multiplier, nothing shared: ' + n)
    if not got:
        print('macpair: %d DSP atoms, none joined (at most %d wanted)' % (len(macs), blocks)); return
    L = open(src, errors='surrogateescape').read().split('\n')
    at = {}; par = {}; want = {n for p in got for n in p}
    for i, l in enumerate(L):
        if l.startswith('cyclonev_mac '):
            n = l[len('cyclonev_mac '):].rsplit(' (', 1)[0].strip().lstrip('\\')
            if n in want: at[n] = i
        elif l.startswith('defparam '):
            m = re.match(r'defparam (\S+) \.(\w+) = ', l)
            if m and m.group(1).lstrip('\\') in want: par.setdefault(m.group(1).lstrip('\\'), {})[m.group(2)] = i
    if set(at) != want or set(par) != want: sys.exit('macpair: an atom of the pickle is not in the netlist text')
    drop = set(); put = {}
    for a, b in got:
        T = {}
        for n in (a, b):
            e = at[n]
            while not L[e].endswith(');'): e += 1
            T[n] = (e, '\n'.join(L[at[n]:e + 1]))
        ea, ta = T[a]; eb, tb = T[b]
        ax, ay, r = tokens(tb, 'ax'), tokens(tb, 'ay'), tokens(tb, 'resulta')
        if (len(ax), len(ay), len(r)) != (27, 27, 64): sys.exit('macpair: unexpected widths %d %d %d' % (len(ax), len(ay), len(r)))
        i = ta.index('\t.resulta('); j = ta.rindex(');')
        join = lambda p, s: '\t.%s({%s})' % (p, ',\n'.join(','.join(s[k:k + 4]) for k in range(0, len(s), 4)))
        put[at[a]] = ta[:i] + join('bx', ax[-18:]) + ',\n' + join('by', ay[-19:]) + ',\n' + ta[i:j] + ',\n' + join('resultb', r[-37:]) + ta[j:]
        drop |= set(range(at[a] + 1, ea + 1)) | set(range(at[b], eb + 1)) | set(par[b].values())
        val = lambda k: L[par[b][k]].split(' = ', 1)[1]
        head = L[par[a]['signed_mbx']].split('.signed_mbx')[0]
        for k, v in (('signed_mbx', val('signed_max')), ('signed_mby', val('signed_may'))): put[par[a][k]] = head + '.%s = %s' % (k, v)
        put[par[a]['ay_scan_in_width']] = '\n'.join([L[par[a]['ay_scan_in_width']], head + '.bx_width = ' + val('ax_width'), head + '.by_width = ' + val('ay_scan_in_width')])
        put[par[a]['result_a_width']] = '\n'.join([L[par[a]['result_a_width']], head + '.result_b_width = 37;'])
        print('joined: ' + a + '\n     +  ' + b)
    open(dst, 'w', errors='surrogateescape').write('\n'.join(put.get(i, l) for i, l in enumerate(L) if i in put or i not in drop))
    left = len(macs) - len(got)
    print('macpair: %d DSP atoms, %d pairs of single multipliers joined: %d%s' % (len(macs), len(got), left, '' if left <= blocks else ' (%d too many: the fitter has to join them)' % (left - blocks)))
if __name__ == '__main__': main()
