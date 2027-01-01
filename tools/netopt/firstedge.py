#!/usr/bin/env python3
"""Are the two-clock constraints true? Every capture pin behind one must ignore its launch registers at the first edge.

firstedge.py RTL.pkl EXC.txt ZEROS SETTLE.pkl [OUT]

"set_multicycle_path -setup 2 -hold 1" tells the timing analysis that what the launch registers send may take two clocks. The capture
registers are clocked at the edge in between all the same, so there they must keep or take a value that does not depend on it: an
enable that is 0, a selector that points elsewhere. The analysis believes the constraint and never reports a path it gets wrong, and
a simulation without delays shows nothing either. NDSPlay082 was fitted twice (#4505, #4506) with two clocks from the fabric's request into
the VRAM unit, although DMA_VRP asks that unit in the request's first clock. xrob.py does not see such a thing: it compares the
finished netlist with the RTL synthesis and takes the constraints as they are.

RTL.pkl is the netlist after the RTL synthesis (the route's rtl0.pkl), EXC.txt the constraints as the timing analyzer read them, ZEROS
and SETTLE.pkl the registers proven 0 and settle.py's witnesses. For every register, and every pin of a memory or DSP block, behind a
multicycle constraint within one clock that moves the hold check, the netlist is evaluated with three values (xrob.py's evaluation): every
launch register the constraint relaxes may be changing (unknown) or not, each by itself; every other register is a variable; the states
in which a witness says that none of them changed at the edge before are left out. The register as a whole must keep or take a known
value, a pin must be known (a write port's data and address only where its enable is not known 0).
A register that is a launch register of the constraint itself, and keeps its value through a cell or two in front of its own input, is
known there when only its own output is unknown: that way is some nanoseconds long at most. The check counts its cells (SHORT).
FACTS lists the states that settle.py cannot prove by itself and that are settled as well, each with the reason; facts.py proves them.
ONE names state machines with one register a state: that at most one state is on is proven here first (by induction, ABC), and then the states
with two on, which would need no answer, are left out.
IDLE names registers that load in every clock, asked or not, and may take anything at such an edge because nothing reads them then. That is not
taken as given but proven: while none of the states that read them is on, every other register and pin takes a known value although these
are unknown; and a state that reads them can only come on at an edge at which they take a known value.
Exit 1 with the registers that can take an unknown value, by name, and one such state for each. What is not decided counts as one of them: over the
size limits, over a worker's memory (xrob.py small), or not looked at after NETOPT_FIRST_SECONDS (900) of looking at registers one by one."""
import sys, os, re, time, collections, pickle
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import xrob
from xrob import Side, Rules, Eval, Consts, whole, offnet, unread, after, readzeros, short, CLOCK_PORTS, ASYNC_PORTS
from nl import BDD, Over, OUTS, LOUT, CONST
from aigcec import AIG, ABC, cec
import subprocess, tempfile
SHORT = 12
def bdd(lim):
    """a BDD whose cache is held to six million entries, about 1 GB: BDD's own limit, eight for each node, let a worker grow to 4 GB"""
    B = BDD(lim); B.mlimit = min(B.mlimit, 6000000); return B
FAB = r'\|u_fab\|(addr|be|wdata|we|cpu)\b'
FACTS = [                                                                 # launch registers, state (by each set of names it can have; the first that is there), why they stood still at the edge before
    (FAB, [{'u_fab|st.S_DONE': 1, 'u_fab|mst.00': 0}, {'u_fab|st.S_DONE': 1, 'u_fab|mst[1]': 0, 'u_fab|mst[0]': 0}], "a DMA unit's access in S_DONE: its request loaded on the way into S_GO at the latest (only a "
     "CPU's block read of palette or OAM, nds_fabric bs_po, moves addr on the way into S_DONE)"),
    (FAB, [{'u_io|vc_wait': 1}], "a write of VRAMCNT that nds_io holds until the VRAM's write buffer is empty: the fabric waits for the answer in S_WAIT"),
    (FAB, [{'u_io|snd_wait': 1}], "nds_io waits for the sound unit's or the WiFi block's answer, and the fabric for nds_io's in S_WAIT"),
    (FAB, [{'u_io|gx_wait': 1, 'u_fab|pk': 0}], "nds_io waits for the 3D engine's answer, and the fabric for nds_io's in S_WAIT (pk: a parked read, which it does not wait for)"),
    (r'\|u_front\|(ep_sx|ep_neg|ep_sub|ep_ylen|ed_den|ps_neg|ps_ylen|ps_xlen)\b', [{'u_front|g_dsep.%su_epdiv|busy' % x: 1} for x in ('', 'g_epd.', 'g_epc.')], "the coverage divider runs: its operands were taken two clocks "
     "ago or more and hold until it is done (twoclock.py proves it in every netlist build)"),
    (FAB, [{'u_vram|st.S_CRES': 1}], "the VRAM unit works on a CPU's or a DMA unit's request: the fabric waits for its answer in S_WAIT"),
    (FAB, [{'g_wifi_store.wl_busy': 1}], "a WiFi access is on its way to its words behind the VRAM's port: the fabric waits for its answer in S_WAIT"),
    (FAB, [{'g_gba.u_gba|st.G_SV': 1}], "a GBA slot access is on its way to the save behind the VRAM's port: the fabric waits for its answer in S_WAIT"),
    (FAB, [{'g_gba.u_gba|st.G_ER': 1}], "the slot's flash erases a sector of that save: the fabric waits for its answer in S_WAIT"),
]
ONE = [('u_vram|st.', 'S_IDLE'), ('u_fab|st.', 'S_IDLE'), ('g_gba.u_gba|st.', 'G_IDLE'), ('g_gba.u_gba|fs.', 'F_IDLE')]                                         # state machines (their registers' prefix, the state stored inverted), proven below
IDLE = [                                                                  # registers, block outputs, the states in which they are read, why
    (r'\|u_vram\|(res_q|rb_col)\b', r'\|u_vram\|rb_rtl_0\|', ('u_vram|st.S_GRES', 'u_vram|st.S_CRES', 'u_vram|st.S_WRES', 'u_vram|st.S_POST', 'u_vram|st.S_RBLK', 'u_vram|st.S_RFIL'),
     "the VRAM's address resolver and the read line's word load in every clock of S_IDLE, asked or not"),
    (r'\|u_sys\|(ff_or|lane_q|rw_g)\b', None, ('u_io|io_ack',), "nds_sys loads its read word in every clock, asked or not"),
]
def plain(n): return short(n)
def shortnames(N):
    """{short name: output net} of every register"""
    return {re.sub(r'~I$', '', plain(n)): N.res(c['ports']['q'][0])[0] for n, c in N.cells.items() if c['type'] == 'dffeas'}
def net(named, t):
    """the output net of the one register whose name ends in t"""
    x = [q for n, q in named.items() if n == t or n.endswith('|' + t)]; return x[0] if len(x) == 1 else None
class Still:
    """no launch register is changing"""
    def unknown(self, S, b, sig): return False
def onestate(R, named, t0):
    """the state machines of ONE of which at most one state is on, proven from power-up on: [{register: its value when on}]. All are assumed before an edge
    and each is looked at after it (the GBA slot's goes by its flash's state); one that fails is taken off and the rest is asked again"""
    N = R.N; got = []; cells = {N.res(c['ports']['q'][0])[0]: n for n, c in N.cells.items() if c['type'] == 'dffeas'}
    for pre, r0 in ONE:
        G = {q: 0 if n.endswith('|' + pre + r0) else 1 for n, q in named.items() if ('|' + n).rsplit('|' + pre, 1)[0] != '|' + n and '|' not in ('|' + n).rsplit('|' + pre, 1)[1]}
        if len(G) < 2 or list(G.values()).count(0) != 1: print('  (no state machine %s in this netlist)' % pre); continue
        clear = {tuple(N.res(N.cells[cells[q]]['ports'][p][0]) for p in ASYNC_PORTS['dffeas'] if p in N.cells[cells[q]]['ports'] and N.res(N.cells[cells[q]]['ports'][p][0])[0] not in CONST) for q in G}
        got.append((pre, G, len(clear) == 1 and {N.cells[cells[q]]['params'].get('power_up', 'low') for q in G} <= {'low'}))
    good = [(pre, G) for pre, G, ok in got if ok]
    while good:
        A = AIG(); e = Eval(R, Still(), None, A, {}, frozenset(), frozenset(), False, None, None); f = 1; bad = []
        def pairs(x): return [(x[i], x[j]) for i in range(len(x)) for j in range(i)]
        for pre, G in good:
            for a, b in pairs([e.var(q)[0 if v else 1] for q, v in G.items()]): f = A.AND(f, A.NOT(A.AND(a, b)))
        for pre, G in good:
            two = 0
            for a, b in pairs([whole(e, R, cells[q])[0 if v else 1] for q, v in G.items()]): two = A.OR(two, A.AND(a, b))
            g = A.AND(f, two)
            if g != 0 and cec(A, g, 0, 300) is not True: bad.append(pre)
        if not bad: break
        good = [x for x in good if x[0] not in bad]
    for pre, G, ok in got: print('  %s: %d states, at most one of them on: %s, %.0fs' % (pre, len(G), 'proven' if pre in dict(good) else 'NOT proven', time.time() - t0), flush=True)
    return [G for pre, G in good]
def names():
    """what the check goes by, for names.py: (text, the sets of registers of which one must be there: ends of names)"""
    return [('state: ' + why.split(':')[0], [list(cube) for cube in cubes]) for rx, cubes, why in FACTS] + [('state machine', [[pre + r0]]) for pre, r0 in ONE] + \
           [('reading states: ' + why, [list(st)]) for rx, bl, st, why in IDLE]
def model(A, f):
    """values of the variables that make f 1, found by ABC's SAT solver, without those that f does not need then: {variable's literal: 0 or 1}"""
    ins = sorted(A.support(f)); st = [f >> 1]; seen = set(); order = []
    with tempfile.TemporaryDirectory() as t:
        A.blif(f, t + '/a.blif', ins)
        try: subprocess.run([ABC, '-c', 'read_blif %s/a.blif; strash; sat -C 5000000; write_cex -n %s/x' % (t, t)], cwd=t, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=300); x = open(t + '/x').read()
        except (OSError, subprocess.TimeoutExpired): return {}
    val = {2 * int(n): int(v) for n, v in re.findall(r'n(\d+)=([01])', x)}
    while st:
        n = st[-1]; ch = [y >> 1 for y in A.n[n] if y >> 1 not in seen] if A.n[n] is not None and n not in seen else []
        if ch: st.extend(ch); continue
        st.pop()
        if n not in seen: seen.add(n); order.append(n)
    def at(val):
        w = {0: 0}                                                        # node -> 0, 1 or None (literal 0 is false)
        for n in order:
            if A.n[n] is None: w[n] = val.get(2 * n) if n else 0; continue
            a, b = [None if w[y >> 1] is None else w[y >> 1] ^ (y & 1) for y in A.n[n]]; w[n] = 0 if a == 0 or b == 0 else 1 if a == 1 and b == 1 else None
        r = w[f >> 1]; return None if r is None else r ^ (f & 1)
    if at(val) != 1: return {}
    end = time.time() + 60
    for v in sorted(val, reverse=True):
        if time.time() > end: break
        less = {k: x for k, x in val.items() if k != v}
        if at(less) == 1: val = less
    return val
def main(argv):
    t0 = time.time(); R = Side(argv[1], readzeros(argv[3] if argv[3] != '-' else None)); N = R.N; RU = Rules(argv[2], (R,))
    settle = pickle.load(open(argv[4], 'rb')) if argv[4] != '-' else {}; LIM = int(os.environ.get('NETOPT_XROB_LIMIT', '400000')); ONLY = os.environ.get('FIRSTEDGE_ONLY')
    # only multicycle constraints are asked about, and only launch registers of the capture's own clock
    # (a hold check moved by itself, as for the sound's output registers, says nothing about an edge in between)
    two = {(frozenset(e['from'] or ()), frozenset(e['to'] or ())) for e in RU.exc if e['kind'] == 'multicycle_path' and '-setup' in e['opts'] and (e['val'] or 0) >= 2}
    RU.exc = [e for e in RU.exc if e['kind'] == 'multicycle_path' and (frozenset(e['from'] or ()), frozenset(e['to'] or ())) in two]; old = RU._unknown
    def unknown(S, b, k, sig): return k[0] == 'reg' and k[1] == sig[0] and old(S, b, k, sig)
    RU._unknown = unknown; pins = R.pins(); units = {}; at = {}
    for k, (s, cls, ck) in pins.items():
        if cls != 'sync' or ONLY and ONLY not in k[0]: continue
        sig = RU.sig(R, k[0], ck); own = [b for b in R.cone(s)[1] if RU.unknown(R, b, sig)]
        if not own: continue
        key = (sig, k[0]) if N.cells[k[0]]['type'] == 'dffeas' else (sig, None, N.res(s), offnet(R, k[0], k[1]))
        units.setdefault(key, set()).update(own); at.setdefault(key, []).append(k)
    named = shortnames(N); netof = lambda t: net(named, t); one = onestate(R, named, t0)
    facts = []
    for rx, cubes, why in FACTS:
        got = [c for c in ({netof(t): v for t, v in cube.items()} for cube in cubes) if None not in c]
        if not got: print('  (not in this netlist: %s)' % ' or '.join(', '.join(cube) for cube in cubes)); continue
        facts.append((re.compile(rx), got[0]))
    def case(key):
        """(the witnesses all off, the cubes of the facts that hold for all its launch registers, its own output if that is one of them)"""
        U = units[key]; q = N.res(N.cells[key[1]]['ports']['q'][0])[0] if len(key) == 2 else None; V = [b for b in U if b != q]
        F = frozenset.intersection(*[frozenset(settle.get(b) or ()) for b in V]) if V else frozenset()
        F = frozenset((g, v) for g, v in F if R.launch(g) == ('reg', key[0][0], None) and not RU.unknown(R, g, key[0]))
        return F, tuple(i for i, (rx, c) in enumerate(facts) if V and all(rx.search('|' + plain(b)) for b in V)), q if q in U else None
    cmemo = {}
    def consts(force):
        k = tuple(sorted(force.items()))
        if k not in cmemo: cmemo[k] = Consts(R, force)
        return cmemo[k]
    def unk(e, key, B, fs, held=None):
        if len(key) == 2: w = whole(e, R, key[1], held); off = 0
        else:
            off = 0
            if key[3] is not None:
                p = e.net(key[3][0]); off = p[0] if key[3][1] else p[1]
                if off == 1: return 0
            w = e.net(key[2][0])
        f = B.AND(B.NOT(B.OR(w[0], w[1])), B.NOT(off))
        for i in fs:
            if f == 0: break
            c = 1
            for g, v in facts[i][1].items(): x = B.var(e.vid.setdefault(g, len(e.vid))) if g not in e.force else (1 if e.force[g] else 0); c = B.AND(c, x if v else B.NOT(x))
            f = B.AND(f, B.NOT(c))
        for G in one:                                                     # not two states of a machine at a time
            if f == 0: break
            on = [(B.var(e.vid[q]) if v else B.NOT(B.var(e.vid[q]))) if q not in e.force else int(e.force[q] == v) for q, v in G.items() if q in e.vid or q in e.force]
            for i in range(len(on)):
                for j in range(i): f = B.AND(f, B.NOT(B.AND(on[i], on[j])))
        return f
    def ev(key, cs, B, vid, bitorder=False, more=()):
        F, fs, q = cs; force = {g: 1 - v for g, v in F}; force.update(more)
        return Eval(R, RU, key[0], B, vid, frozenset(), frozenset(), bitorder, (force, frozenset([q]) if q else frozenset()), consts(force))
    def gate(key, cs):
        """the register values the unit's enable needs before it can be anything but known 0: in every other state it holds.
        None when it is known 0 in every state (xrob.py's gate, one netlist)"""
        x = (N.res(N.cells[key[1]]['ports']['ena'][0]) if 'ena' in N.cells[key[1]]['ports'] else None) if len(key) == 2 else key[3]
        more = {}
        if x is None: return more
        for it in range(20):
            B = bdd(LIM // 4); vid = {}; e = ev(key, cs, B, vid, False, more)
            try:
                w = e.net(x[0]); E = B.NOT(w[0] if x[1] else w[1])
                if E == 0: return None
                names = {v: n for n, v in vid.items()}; new = {}
                for v in xrob.support(B, E):
                    if names[v][:2] == 'C:' or R.launch(names[v])[0] != 'reg': continue
                    if B.AND(E, B.NOT(B.var(v))) == 0: new[names[v]] = 1
                    elif B.AND(E, B.var(v)) == 0: new[names[v]] = 0
            except (Over, MemoryError): return more
            if not new: return more
            more.update(new)
        return more
    def longway(cell, q):
        """how many cells the longest way from a register's output back to its own inputs has"""
        memo = {}
        def far(b):
            if b == q: return 0
            if b in memo: return memo[b]
            memo[b] = None; d = N.drv.get(b)
            if d is not None:
                xs = [far(N.res(s)[0]) for p, ss in N.cells[d[0]]['ports'].items() if p not in LOUT for s in ss]; xs = [x for x in xs if x is not None]
                memo[b] = 1 + max(xs) if xs else None
            return memo[b]
        xs = [far(N.res(s)[0]) for p, ss in N.cells[cell]['ports'].items() if p not in CLOCK_PORTS and p != 'q' for s in ss]
        return max([x for x in xs if x is not None], default=0)
    amemo = {}
    def notread(key, cs):
        force = {g: 1 - v for g, v in cs[0]}; k = tuple(sorted(force.items()))
        if k not in amemo: amemo[k] = after(R, force)
        return unread(R, pins, key[1], key[0][0], amemo[k], LIM // 4)
    def alone(key):
        cs = case(key); why = None; more = gate(key, cs)
        if more is None: return key, None
        for lim, bo in ((LIM, False), (LIM, True), (0, False), (10 * LIM, False), (10 * LIM, True)):
            if not lim:                                                   # ABC, before ten times the size
                A = AIG(); vid = {}
                try: e = ev(key, cs, A, vid, False, more); f = unk(e, key, A, cs[1]); r = True if f == 0 else cec(A, f, 0, 120)
                except MemoryError: why = 'not decided: over the memory limit'; A.free(); continue          # (it ended the whole run, and the message said a path had failed)
                if r or (r is False and len(key) == 2 and cs[0] and notread(key, cs)): return key, None
                if r is False:
                    names = {A.vars[v]: n for n, v in vid.items() if v in A.vars}; m = model(A, f); out = ['%s=%d' % (plain(g)[-46:], v) for g, v in sorted(dict(more).items())]
                    out += ['%s=%d' % (plain(names[l])[-46:], v) for l, v in sorted(m.items()) if names[l][:2] != 'C:']
                    return key, 'changing: %s; state (by the SAT solver): %s' % (', '.join(sorted(plain(names[l][2:])[-40:] for l in m if names[l][:2] == 'C:')[:4]), ', '.join(out[:30]) if m else 'not written')
                continue
            try:
                B = bdd(lim); vid = {}; e = ev(key, cs, B, vid, bo, more); f = unk(e, key, B, cs[1])
                if f:
                    if len(key) == 2 and cs[0] and notread(key, cs): return key, None
                    names = {v: n for n, v in vid.items()}; out = ['%s=%d' % (plain(g)[-46:], v) for g, v in sorted(dict(more).items())]; x = f
                    while x >= 2:
                        v, lo, hi = B.n[x]; one = hi != 0; x = hi if one else lo
                        if names[v][:2] != 'C:': out.append('%s=%d' % (plain(names[v])[-46:], one))
                    ch = [plain(names[v][2:])[-40:] for v in xrob.support(B, f) if names[v][:2] == 'C:']
                    return key, 'changing: %s; state: %s' % (', '.join(sorted(ch)[:4]), ', '.join(out[:14]))
                if cs[2] and longway(key[1], cs[2]) > SHORT: return key, 'its own output comes back through %d cells' % longway(key[1], cs[2])
                return key, None
            except (Over, MemoryError): why = 'not decided: over the size limit'; B.free()
        return key, why
    groups = collections.defaultdict(list); left = []
    for key in units: groups[(key[0], case(key)[:2])].append(key)
    print('firstedge: %d registers and %d nets at block pins behind %d two-clock constraints, %d launch registers with a witness, %.0fs' % (
        sum(len(k) == 2 for k in units), sum(len(k) != 2 for k in units), len({i for k in units for i in k[0][1]}), sum(1 for w in settle.values() if w), time.time() - t0), flush=True)
    for (sig, (F, fs)), keys in sorted(groups.items(), key=lambda x: (-len(x[1]), str(x[0][0]), sorted(x[0][1][0]))):
        cs = (F, fs, None); B = BDD(LIM); vid = {}; e = ev(keys[0], cs, B, vid); n = 0
        for key in sorted(keys, key=str):
            try: ok = unk(e, key, B, fs) == 0
            except Over: ok = False; B.free(); B = BDD(LIM); vid = {}; e = ev(key, cs, B, vid)
            if not ok: left.append(key); n += 1
        B.free()
        print('  %d units behind %s (%d witnesses, %d of the facts), %d of them to look at alone, %.0fs' % (len(keys), '|'.join(sorted({re.sub(r'(\[\d+\])+$', '', plain(b))[-24:] for k in keys[:40] for b in units[k]})[:3]), len(F), len(fs), n, time.time() - t0), flush=True)
    class Idle(Eval):
        """an evaluation in which the nets of M are unknown"""
        def net(self, net): return (0, 0) if self.N.res(net)[0] in self.M else Eval.net(self, net)
    def nothing(build):
        """is the function that build(B, vid) makes 0 in every state? None, or why not: a state, or that it is not decided"""
        for lim in (LIM // 4, 0, 10 * LIM):
            B = bdd(lim) if lim else AIG(); vid = {}
            try:
                f = build(B, vid)
                if f == 0: return None
                if lim: B.free(); B = AIG(); vid = {}; f = build(B, vid)  # (the state is easier to read from the solver)
                r = True if f == 0 else cec(B, f, 0, 300)
                if r: return None
                if r is False: names = {B.vars[v]: n for n, v in vid.items() if v in B.vars}; return ', '.join('%s=%d' % (plain(names[l])[-46:], v) for l, v in sorted(model(B, f).items())[:24]) or 'no state written'
            except (Over, MemoryError):
                if lim: B.free()
        return 'not decided'
    def idle(job):
        """IDLE: registers that may take anything because nothing reads them then. Two proofs over the netlist, with the names of IDLE: while
        none of the reading states is on, every other register and pin takes a known value although these are unknown; and a reading
        state can only come on at an edge at which these take a known value (they may be unknown before it only while none is on)"""
        i, what, u, r = job; M, regs, reads = idles[i]; sig = isig[i]
        def make(B, vid, key, force, moving, unknown):
            """an evaluation for the unit key, with launch registers moving or not, and the facts that hold"""
            F, fs, q = case(key) if moving else (frozenset(), (), None); f = {g: 1 - v for g, v in F}; f.update(force)
            for G in one:
                if any(f.get(g) == v for g, v in G.items()): f.update({g: 1 - v for g, v in G.items() if f.get(g) != v})
            e = Idle(R, RU if moving else Still(), key[0], B, vid, frozenset(), frozenset(), False, (f, frozenset([q]) if q else frozenset()), consts(f)); e.M = M if unknown else frozenset(); return e, fs
        if what == 'read':
            for moving in (False, True) if u in units and not any(N.res(N.cells[u[1]]['ports']['q'][0])[0] in idles[j][0] for j in idles if len(u) == 2) else (False,):
                def build(B, vid): e, fs = make(B, vid, u, {g: 0 for g in reads}, moving, True); return unk(e, u, B, fs)
                k = nothing(build)
                if k: return job, '%s reads it in another state: %s' % (plain(u[1] if len(u) == 2 else at.get(u, [(u[2][0],)])[0][0])[-60:], k)
            return job, None
        for moving in (False, True) if u in units else (False,):
            if r is not None and not moving: continue                     # known before, nothing moving: known after
            def build(B, vid):
                e, fs = make(B, vid, u, {g: 0 for g in reads} if r is None else {r: 1}, moving, r is None); f = unk(e, u, B, fs, (0, 0) if r is None else None)
                if f == 0: return 0
                on = 0
                for g in reads: w = whole(e, R, regs[g]); on = B.OR(on, B.NOT(w[1]))
                return B.AND(f, on)
            k = nothing(build)
            if k: return job, '%s may be read in the clock after: %s' % (plain(u[1] if len(u) == 2 else at.get(u, [(u[2][0],)])[0][0])[-60:], k)
        return job, None
    def idlejobs(i):
        rx, blk, names, why = IDLE[i]; regs = {N.res(c['ports']['q'][0])[0]: n for n, c in N.cells.items() if c['type'] == 'dffeas'}; reads = [netof(t) for t in names]
        if None in reads: return None
        M = {q for q, n in regs.items() if re.search(rx, '|' + re.sub(r'~I$', '', plain(n)))}; mem = set()
        if blk:
            for n, c in N.cells.items():
                if c['type'] == 'cyclonev_ram_block' and re.search(blk, '|' + plain(n)) and 'portbdataout' in c['ports']:
                    P = c['params']; tied = lambda p, v: p not in c['ports'] or all(b in CONST and CONST[b] ^ inv == v for b, inv in map(N.res, c['ports'][p]))
                    if P.get('port_b_data_out_clock', 'none') != 'none' or P.get('port_b_address_clock') != 'clock1' or not tied('portbre', 1) or not tied('portbaddrstall', 0) or \
                       any(p[:4] == 'clk1' and 'enable' in p and v != 'none' for p, v in P.items()): return None      # only a read that takes its address at every edge
                    mem.add(n); M |= {N.res(s)[0] for s in c['ports']['portbdataout']}
        ck = {R.launch(q)[1] for q in M}
        if len(ck) != 1: return None
        ck = ck.pop(); isig[i] = None; idles[i] = (frozenset(M), regs, reads); jobs = []; seen = set()
        for k, (s, cls, ckp) in pins.items():
            c = N.cells[k[0]]; reg = c['type'] == 'dffeas'
            if reg and N.res(c['ports']['q'][0])[0] in M or k[0] in mem and k[1] == 'portbaddr':
                key = (RU.sig(R, k[0], ckp), k[0]) if reg else (RU.sig(R, k[0], ckp), None, N.res(s), None); what = 'next'
            elif R.cone(s)[1] & M:
                if cls != 'sync' or ckp != ck: return None                # an asynchronous pin or another clock: not for this proof
                key = (RU.sig(R, k[0], ckp), k[0]) if reg else (RU.sig(R, k[0], ckp), None, N.res(s), offnet(R, k[0], k[1])); what = 'read'
            else: continue
            if (what, key) in seen: continue
            seen.add((what, key)); jobs += [(i, what, key, r) for r in ([None] if what == 'read' else [None] + reads)]
        return jobs
    idles = {}; isig = {}
    NW = int(os.environ.get('NETOPT_WORKERS', '4')); xrob._WORK = alone
    end = time.time() + int(os.environ.get('NETOPT_FIRST_SECONDS', '900')); res = []
    if NW > 1 and len(left) > 1:
        import multiprocessing
        with multiprocessing.get_context('fork').Pool(NW, xrob.small) as pool:
            it = pool.imap_unordered(xrob._call, left, 1)
            try:
                for _ in left: res.append(it.next(max(1, end - time.time())))
            except multiprocessing.TimeoutError: pass                                 # leaving the block ends the workers
    else:
        for key in left:
            if time.time() > end: break
            res.append(alone(key))
    seen = {k for k, w in res}; bad = [(k, w) for k, w in res if w is not None] + [(k, 'not looked at: out of time') for k in left if k not in seen]
    def name(k): return k[1] if len(k) == 2 else at[k][0][0] + ' ' + at[k][0][1]
    for i, (rx, blk, names, why) in enumerate(IDLE):
        mine = [k for k, w in bad if len(k) == 2 and re.search(rx, '|' + re.sub(r'~I$', '', plain(k[1])))]
        if not mine: continue
        jobs = idlejobs(i)
        if jobs is None: print('  (%s: not proven unread, its reading states or its readers are not what the proof needs)' % rx); continue
        t1 = time.time(); xrob._WORK = idle; no = []
        if NW > 1:
            import multiprocessing
            with multiprocessing.get_context('fork').Pool(NW, xrob.small) as pool:
                for job, w in pool.imap_unordered(xrob._call, jobs, 1):
                    if w: no.append((job, w))
        else: no = [(j, w) for j, w in map(idle, jobs) if w]
        print('  %d registers can take a value that is still changing, and nothing reads it: %s. Read in %s alone, %d proofs, %d of them fail, %.0fs' % (
            len(mine), why, ', '.join(n.split('|')[-1] for n in names), len(jobs), len(no), time.time() - t1), flush=True)
        for job, w in no[:12]: print('    fails: %s%s %s' % (job[1], '' if job[3] is None else ' (from ' + plain(job[3])[-24:] + ')', w))
        if not no: bad = [(k, w) for k, w in bad if k not in set(mine)]
    G = collections.OrderedDict()
    for k, w in sorted(bad, key=lambda x: name(x[0])): G.setdefault(re.sub(r'(\[\d+\])+|~I$|~\w+$', '', plain(name(k))), []).append((k, w))
    for g, L in G.items(): print('  CAN CHANGE AT THE FIRST EDGE: %s (%d of them); %s' % (g[-80:], len(L), L[0][1][:1500]))
    if len(argv) > 5:
        with open(argv[5], 'w') as fh:
            for k, w in bad:
                for c, p, i in at[k]: fh.write('%s\t%s\t%d\t%s\n' % (c, p, i, w))
    print('firstedge: %d of %d registers and block pins can take a value that is still changing (%d not decided); %.0fs  RESULT %s' % (len(bad), len(units), sum(w.startswith('not ') for k, w in bad), time.time() - t0, 'FAIL' if bad else 'PASS'))
    return 1 if bad else 0
if __name__ == '__main__':
    if len(sys.argv) < 5: sys.exit(__doc__)
    sys.exit(main(sys.argv))
