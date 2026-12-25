#!/usr/bin/env python3
"""macpairchk.py BEFORE.pkl AFTER.pkl: is AFTER the netlist BEFORE with nothing changed but which multipliers share a DSP atom?
Shares no code with macpair.py. Every cell that is no DSP atom, every assignment and every DSP atom that is not in the mode of two
independent 18x18 multipliers must be the same in both, under the same name. Each atom of that mode is taken apart into its products:
operand nets as far as the widths go, signs, pre-adder, sources of the operands, coefficients, clocks, enables, clears, sub and negate,
and the nets of the result's 37 bits. The two lists of products must be equal, whatever atom a product is in. A result net that is gone
must be read by nothing. macpairchk.py --bugs BEFORE.pkl AFTER.pkl plants bugs in AFTER, each of which the check has to catch.
Exit 1 on any difference (or a bug that passes)."""
import sys, pickle, collections
SHARED = ('sub_clock', 'negate_clock', 'accumulate_clock', 'load_const_clock', 'output_clock', 'use_chainadder', 'enable_double_accum', 'mode_sub_location', 'load_const_value')
HALF = {'a': dict(x='ax', y='ay', z='az', r='resulta', wx='ax_width', wy='ay_scan_in_width', wz='az_width', sx='signed_max', sy='signed_may', pre='preadder_subtract_a',
                  ox='operand_source_max', oy='operand_source_may', cx='ax_clock', cy='ay_scan_in_clock', cz='az_clock', cc='coef_sel_a_clock', scan='ay_use_scan_in', dly='delay_scan_out_ay', co='coef_a_'),
        'b': dict(x='bx', y='by', z='bz', r='resultb', wx='bx_width', wy='by_width', wz='bz_width', sx='signed_mbx', sy='signed_mby', pre='preadder_subtract_b',
                  ox='operand_source_mbx', oy='operand_source_mby', cx='bx_clock', cy='by_clock', cz='bz_clock', cc='coef_sel_b_clock', scan='by_use_scan_in', dly='delay_scan_out_by', co='coef_b_')}
KNOWN = {'sub', 'negate', 'ax', 'ay', 'az', 'bx', 'by', 'bz', 'clk', 'aclr', 'ena', 'resulta', 'resultb'}
OUT = {'cyclonev_lcell_comb': {'combout', 'sumout', 'cout', 'shareout'}, 'dffeas': {'q'}, 'cyclonev_mac': {'resulta', 'resultb', 'scanout', 'chainout', 'dftout'}}
def filler(s): return '_unconnected_wire_' in s
def full(c): return c['type'] == 'cyclonev_mac' and c['params'].get('operation_mode', '').upper() == 'M18X18_FULL'
def macs(cells): return [c for c in cells.values() if c['type'] == 'cyclonev_mac']
def products(cells, no):
    out = collections.Counter(); where = {}
    for n, c in cells.items():
        if not full(c): continue
        P, Q = c['ports'], c['params']
        if set(P) - KNOWN: no('atom', n, 'has a port this check does not know:', sorted(set(P) - KNOWN))
        # what the two halves share; an absent sub, negate or clear is one that is tied off
        sh = tuple(Q.get(k) for k in SHARED) + tuple(tuple(P.get(p, ())) for p in ('clk', 'ena')) + tuple(tuple(x for x in P.get(p, ()) if x != 'gnd') for p in ('aclr', 'sub', 'negate'))
        k = 0
        for h, m in HALF.items():
            r = tuple('open' if filler(x) else x for x in P.get(m['r'], [])[-37:])
            if set(r) <= {'open'}: continue
            op = []
            for port, w in ((m['x'], m['wx']), (m['y'], m['wy']), (m['z'], m['wz'])):
                if port not in P: op.append(None); continue
                u = tuple(P[port][-int(Q.get(w, 0)):])
                if w not in Q or any(filler(x) for x in u): no('atom', n, 'half', h, port, 'has an open operand bit or no width')
                op.append(u)
            t = tuple(Q.get(m[q]) for q in ('sx', 'sy', 'pre', 'ox', 'oy', 'cx', 'cy', 'cz', 'cc', 'scan', 'dly')) + tuple(Q.get(m['co'] + str(i)) for i in range(8))
            out[(tuple(op), t, sh, r)] += 1; where[r] = n + ' ' + h; k += 1
        if k == 0: no('atom', n, 'has no result')
    return out, where
def check(A, aa, B, ab):
    bad = []
    def no(*x): bad.append(' '.join(str(y) for y in x))
    if aa != ab: no('the assignments differ')
    for n in set(A) | set(B):
        a, b = A.get(n), B.get(n)
        if a is not b and a != b and not (a and full(a) or b and full(b)): no('cell', n, 'is new' if a is None else 'is gone' if b is None else 'differs')
        elif a and b and full(a) != full(b): no('atom', n, 'changed its mode')
    pa, wa = products(A, no); pb, wb = products(B, no)
    for t in pa - pb: no('a product of BEFORE is not in AFTER:', wa[t[3]])
    for t in pb - pa: no('a product of AFTER is not in BEFORE:', wb[t[3]])
    nets = lambda cells: collections.Counter(x for c in macs(cells) for p in OUT['cyclonev_mac'] for x in c['ports'].get(p, ()) if not filler(x))
    na, nb = nets(A), nets(B); gone = set(na) - set(nb)
    if set(nb) - set(na): no('a DSP atom drives a net it did not:', sorted(set(nb) - set(na))[:3])
    if any(k > 1 for k in nb.values()): no('a net with two DSP drivers:', [x for x, k in nb.items() if k > 1][:3])
    for n, c in B.items():
        for p, s in c['ports'].items():
            if p not in OUT.get(c['type'], ()) and not gone.isdisjoint(s): no('cell', n, 'reads', sorted(gone & set(s))[0], 'which nothing drives any more')
    for a, (b, _) in ab.items():
        if b in gone: no('an assignment reads', b, 'which nothing drives any more')
    return bad, sum(pb.values()), sum(not full(c) for c in B.values()), len(gone)
def bugs(A, aa, B, ab):
    """each entry: what is planted, and a function that changes the copy of a joined atom (or another cell) in place"""
    new = [n for n in B if full(B[n]) and 'bx' in B[n]['ports'] and 'bx' not in A[n]['ports']]; n, m = new[0], new[-1]
    lc = next(k for k, c in B.items() if c['type'] == 'cyclonev_lcell_comb' and 'dataa' in c['ports'])
    gone = sorted({x for c in macs(A) for x in c['ports'].get('resulta', ())} - {x for c in macs(B) for p in ('resulta', 'resultb') for x in c['ports'].get(p, ())} )
    gone = [x for x in gone if not filler(x)]
    def p(c, port, f): c[n]['ports'][port] = f(list(c[n]['ports'][port]))
    def q(c, k, v): c[n]['params'][k] = v
    def swapres(c): c[n]['ports']['resultb'], c[m]['ports']['resultb'] = c[m]['ports']['resultb'], c[n]['ports']['resultb']
    def noclk(c): c[n]['params']['output_clock'] = '0'; c[n]['ports']['clk'] = ['gnd', 'gnd', 'clk_x']
    def drop(c):
        for k in ('bx', 'by', 'resultb'): del c[n]['ports'][k]
    L = [('two operand bits of the b half exchanged', lambda c: p(c, 'bx', lambda s: s[:-2] + [s[-1], s[-2]])),
         ('the b half multiplies the a half\'s operand', lambda c: p(c, 'by', lambda s: c[n]['ports']['ay'][-19:])),
         ('the two operands of the b half exchanged', lambda c: (lambda x, y: (p(c, 'bx', lambda s: s[:2] + y[-16:]), p(c, 'by', lambda s: s[:3] + x[-16:])))(c[n]['ports']['bx'], c[n]['ports']['by'])),
         ('the first operand\'s sign', lambda c: q(c, 'signed_mbx', {'true': 'false', 'false': 'true'}[c[n]['params']['signed_mbx']])),
         ('the second operand\'s sign', lambda c: q(c, 'signed_mby', {'true': 'false', 'false': 'true'}[c[n]['params']['signed_mby']])),
         ('the operand one bit short', lambda c: q(c, 'bx_width', str(int(c[n]['params']['bx_width']) - 1))),
         ('the operand one bit too wide', lambda c: q(c, 'by_width', str(int(c[n]['params']['by_width']) + 1))),
         ('the product a bit too high', lambda c: p(c, 'resultb', lambda s: s[1:] + s[:1])),
         ('the results of two joined atoms exchanged', swapres), ('the second product lost', drop),
         ('a result register that was not there', noclk), ('the b half through the pre-adder', lambda c: q(c, 'operand_source_mby', 'PREADDER')),
         ('the b half subtracts', lambda c: q(c, 'preadder_subtract_b', 'true')),
         ('a cell reads a product bit that is gone', lambda c: c[lc]['ports'].update(dataa=[gone[0]])),
         ('a logic cell\'s table', lambda c: c[lc]['params'].update(lut_mask='0000000000000001')),
         ('the atom that went is still there', lambda c: c.update({k: v for k, v in A.items() if k not in B}))]
    if n == m: L = [x for x in L if x[1] is not swapres]
    ok = 0
    for what, f in L:
        C = dict(B)
        for k in {n, m, lc}: C[k] = dict(B[k], ports={x: list(y) for x, y in B[k]['ports'].items()}, params=dict(B[k]['params']))
        f(C); r = check(A, aa, C, ab)[0]; ok += bool(r)
        print('%-48s %s' % (what, 'caught: ' + r[0][:60] + ' ... ' + r[0][-60:] if r else 'NOT CAUGHT'))
    print('macpairchk: %d of %d planted bugs caught' % (ok, len(L)))
    return ok == len(L)
if __name__ == '__main__':
    arg = [x for x in sys.argv[1:] if x != '--bugs']
    (A, aa), (B, ab) = (pickle.load(open(p, 'rb')) for p in arg[:2])
    if '--bugs' in sys.argv: sys.exit(0 if bugs(A, aa, B, ab) else 1)
    bad, k, others, g = check(A, aa, B, ab)
    for x in bad[:20]: print(x[:400])
    print('macpairchk: %d DSP atoms before, %d after; %d products of two-multiplier atoms with the same nets, signs and settings, %d other cells the same, %d unread product bits gone; %d differences  RESULT %s' % (
        len(macs(A)), len(macs(B)), k, others, g, len(bad), 'FAIL' if bad else 'PASS'))
    sys.exit(1 if bad else 0)
