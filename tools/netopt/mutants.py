#!/usr/bin/env python3
"""mutants.py DIR: do the three checkers catch a wrong netlist? DIR is the netopt/ directory of a run made with
NETOPT_KEEP=1 (it holds i0.pkl, d1.pkl, m1.pkl, m1.vqm.steps, proven.pkl, back.pkl, and r.pkl with the last m*.pkl
when the restructuring step ran). Each mutant is a real change of behavior; every one must end in RESULT FAIL or
INCOMPLETE. Exit 1 if a checker passes a mutant.
  merge      one logic cell that drives a register is inverted in the merged netlist            (seqeq.py)
  absorb     a cell that took in the cell below it is inverted                                  (seqeq.py)
  shared     a new shared cell is inverted                                                      (seqeq.py)
  narrowed   one mask bit of a cell that now reads a shared cell differs                        (seqeq.py)
  reused     a cell that now reads an existing cell in place of two or three inputs is inverted (seqeq.py)
  other net  a restructured cell reads another net at one input                                 (seqeq.py)
  simplify   a simplified cell is inverted in the step log and in the result alike              (replay.py)
and for a run with NETOPT_CONTROLS=1 (it holds ctl.pkl):
  no clear   a register does not get the clear its data cell now counts on                      (seqeq.py)
  no enable  the same for an enable                                                             (seqeq.py)
  load data  two registers of one load exchange their load data                                 (seqeq.py)
  load on    a register loads when it should not, and the other way round                       (seqeq.py)
  ctl glitch a control ctl.py gave a register is rebuilt as (s and x) or (s and not x), x a launch register of a
             two-clock constraint: the same function, unknown while x changes                   (xrob.py)
and for a run with NETOPT_SPLIT=1 (it holds s3.pkl, s3.vqm.kinds, s3.vqm.cuts, s3.base):
  split      a cone's root is inverted after the split                                          (seqeq.py)
  part       a new cell of a split cone is inverted                                             (seqeq.py)
  part net   a new cell of a split cone reads another net at one input                           (seqeq.py)
and for a run with NETOPT_FOGSAT=1 (it holds f1.pkl, f1.vqm.kinds, f1.base):
  fog zero   the fog density's new clear does not know that a fraction of 0 gives T0                     (fogsat.py prove)
  fog T1     the same for T1 = 127                                                              (fogsat.py prove)
  fog bit    the new clear looks at one bit of the fraction too few                                (fogsat.py prove)
  fog rest   a cell elsewhere in the fog block is inverted: the netlists with the clear cut       (seqeq.py)
and for a run with NETOPT_SOON=1 (it holds e1.pkl, e1.vqm.kinds, e1.vqm.cuts, e1.base) the same three on what sooner.py changed:
  late split, late part, late part net                                                          (seqeq.py)
and for a run with NETOPT_REMAP=1 (it holds k1.pkl, k1.vqm.kinds, k1.base), on the windows remap.py mapped again:
  map out    a window's output is inverted                                                        (wholeeq.py)
  map bit    one mask bit of a cell between registers differs                                     (wholeeq.py)
  map part   a new cell inside a window is inverted                                               (wholeeq.py)
  map net    a new cell reads another net at one input                                            (wholeeq.py)
and in every run:
  mask       one mask bit of a six-input cell differs in what quartus_map holds                 (rtcheck.py)
  enable     a register has lost its clock enable in what quartus_map holds                     (rtcheck.py)
  data       a register's data input comes from another net in what quartus_map holds           (rtcheck.py)
and for a run with NETOPT_NEVER=1 (it holds pairs.pkl):
  pair       a pair of registers that can be 1 together is added to the list                    (pairscheck.py)
  half       every second pair is taken off the list: what is left does not prove itself        (pairscheck.py)
  no pairs   the steps of pass 1 are proven without the list                                    (replay.py)
and for a run that kept the constraints the timing analyzer read (sdc_exc_rtl.txt), netlists with the same function
as the proven one, built so that they can glitch where the timing analysis does not look:
  two-clock  the enable e of a register behind a two-clock constraint is rebuilt as (e or x) and (e or not x), x a
             launch register of that constraint: e is 0 while x changes, the rebuilt one is not known    (xrob.py)
  crossing   a register's data d is rebuilt as (d and x) or (d and not x), x a register of another clock (xrob.py)
  bus        the same on a register that only captures from another clock, x a second register of that clock: d may be
             stable while x changes (a glitch into a synchronizer)                                       (xrob.py)
  memory     two or more pins of one memory rebuilt like that, each with its own net: every one of them must be in
             the list restore.py gets, not only the first                                                (xrob.py)
  read       a register that may take an unknown value because nothing reads it at the next edge, and in both
             netlists something does                                                                      (xrob.py)
  witness    a launch register can load at one more edge: what told that it is settled must be gone      (settle.py)
  states     a state machine can be in two states at once: it must not be taken as one that cannot       (settle.py)
  async      an asynchronous input gets one more cell in its logic                                (xrob.py)
  constraint one object of a constraint is missing in the netlist's constraints view              (sdcview.py)
  first edge a register behind a two-clock constraint loads at every edge, not only when its enable says so   (firstedge.py)
  first more a register that copies a launch register at every edge is named in its two-clock constraint too   (firstedge.py)
  first held the states settle.py proves settled are not left out for one register: it must fail then        (firstedge.py)
  loads late an operand of a path given two clocks loads while the divider runs                  (twoclock.py)
  starts soon the divider starts a state earlier than the operands' last load                    (twoclock.py)
  one more   the constraint also names a register that changes in every step                     (twoclock.py)
  clock      a clock has another period in the netlist's constraints view                         (sdcview.py)"""
import sys, os, re, pickle, copy, subprocess
D = sys.argv[1]; T = os.path.dirname(os.path.abspath(__file__)); LC = 'cyclonev_lcell_comb'
XT = os.environ.get('NETOPT_MUT_XROB', T)          # another directory's xrob.py: does this harness notice a weaker one?
WANT = set(os.environ.get('NETOPT_MUT_ONLY', 'two-clock,crossing,bus,memory,ctl glitch,read,witness,states,first edge,first more,first held,async,constraint,clock').split(','))
FIRST = 'NETOPT_MUT_ONLY' not in os.environ        # NETOPT_MUT_ONLY=NAME,...: only these of the second list
DATA = ('dataa', 'datab', 'datac', 'datad', 'datae', 'dataf', 'datag')
def load(f): return pickle.load(open(os.path.join(D, f), 'rb'))
def save(o, f): pickle.dump(o, open(os.path.join(D, f), 'wb'))
def inv(c): c['params']['lut_mask'] = '%016X' % (int(c['params']['lut_mask'], 16) ^ (2 ** 64 - 1))
def plain(c): return c['type'] == LC and 'combout' in c['ports'] and not any(p in c['ports'] for p in ('sumout', 'cout', 'shareout', 'cin', 'sharein'))
def run(tool, *a):
    r = subprocess.run([sys.executable, os.path.join(T, tool)] + [x if x == '-' else os.path.join(D, x) for x in a], capture_output=True, text=True)
    out = (r.stdout + r.stderr).strip().splitlines()
    return r.returncode, (out[-1] if out else '')
res = []
def verdict(name, rc, last, what):
    ok = rc != 0 and 'PASS' not in last and ('FAIL' in last or 'INCOMPLETE' in last)
    res.append(ok); print('%-9s %s  (%s)  %s' % (name, 'caught' if ok else 'NOT CAUGHT', what[-70:], last[-60:])); sys.stdout.flush()
PAIRS = os.path.join(D, 'pairs.pkl')
if FIRST:
    # merge: a plain cell whose only reader is one register's data input, inverted
    d1 = load('d1.pkl'); cells = d1[0]
    rd = {}
    for n, c in cells.items():
        for p, ss in c['ports'].items():
            if p not in ('combout', 'sumout', 'cout', 'shareout', 'q'):
                for s in ss: rd.setdefault(s, []).append((n, p))
    pick = next(n for n in sorted(cells) if plain(cells[n]) and len(rd.get(cells[n]['ports']['combout'][0], ())) == 1
                and cells[rd[cells[n]['ports']['combout'][0]][0][0]]['type'] == 'dffeas' and rd[cells[n]['ports']['combout'][0]][0][1] == 'd')
    m = copy.deepcopy(d1); inv(m[0][pick]); save(m, 'mut_d1.pkl')
    verdict('merge', *run('seqeq.py', 'i0.pkl', 'mut_d1.pkl', 'i0.pkl.proven'), pick)
    # the register pairs of a run with NETOPT_NEVER=1: the step proofs below get them, as in the run
    if os.path.exists(PAIRS): os.environ['NETOPT_PAIRS'] = PAIRS
    # simplify: a step's new cell inverted in the log and in the result
    m1 = load('m1.pkl'); steps, new_alias = load('m1.vqm.steps')
    k = next(i for i in range(len(steps) - 1, -1, -1) if steps[i]['kind'] == 'drop' and steps[i]['cell'] in m1[0] and plain(m1[0][steps[i]['cell']])
             and (m1[0][steps[i]['cell']]['ports'], m1[0][steps[i]['cell']]['params']) == tuple(steps[i]['mods'][steps[i]['cell']]))
    ms = copy.deepcopy(steps); mm = copy.deepcopy(m1); n = steps[k]['cell']
    inv(mm[0][n]); ports, params = ms[k]['mods'][n]; params = dict(params); params['lut_mask'] = mm[0][n]['params']['lut_mask']; ms[k]['mods'][n] = (ports, params)
    save(mm, 'mut_m1.pkl'); save((ms, new_alias), 'mut_steps')
    verdict('simplify', *run('replay.py', 'd1.pkl', 'mut_m1.pkl', 'mut_steps'), 'step %d %s' % (k, n))
    # restructuring: against the passes' result
    if os.path.exists(os.path.join(D, 'r.pkl')):
        import glob, re
        mk = max(glob.glob(os.path.join(D, 'm*.pkl')), key=lambda f: int(re.search(r'm(\d+)\.pkl$', f).group(1)) if re.search(r'm(\d+)\.pkl$', f) else -1)
        # the last restructuring step of the run and the pass result it started from (r.pkl, or r2.pkl after a
        # further round: NETOPT_ROUNDS)
        rt = max([''] + [re.search(r'r(\d+)\.pkl$', f).group(1) for f in glob.glob(os.path.join(D, 'r[0-9]*.pkl'))], key=lambda t: int(t or 1))
        RK = 'r%s.vqm.kinds' % rt
        mk = os.path.basename(mk); old = load(mk)[0]; r = load('r%s.pkl' % rt); rc = r[0]
        def nin(c): return sum(1 for p in DATA if p in c['ports'])
        def flip(c):                           # one mask bit inside the part the connected inputs address
            c['params']['lut_mask'] = '%016X' % (int(c['params']['lut_mask'], 16) ^ sum(1 << (j * (1 << nin(c)) + 1) for j in range(64 >> nin(c))))
        newc = sorted(n for n in rc if n not in old and rc[n]['type'] == LC)
        hn = set(rc[n]['ports']['combout'][0] for n in newc)
        changed = sorted(n for n in rc if n in old and plain(rc[n]) and (rc[n]['ports'], rc[n]['params']) != (old[n]['ports'], old[n]['params']))
        member = [n for n in changed if any(rc[n]['ports'][p][0] in hn for p in DATA if p in rc[n]['ports'])]
        kinds = load(RK) if os.path.exists(os.path.join(D, RK)) else {}
        reused = [n for n in kinds.get('reuse', ()) if n in changed and n not in member]
        took = [n for n in changed if n not in member and n not in reused]
        def mut(name, n, f):
            m = copy.deepcopy(r); f(m[0][n]); save(m, 'mut_r.pkl'); verdict(name, *run('seqeq.py', mk, 'mut_r.pkl'), n)
        if took: mut('absorb', took[len(took) // 2], inv)          # one mask bit can be a combination nothing above can tell (seen on the card)
        if newc: mut('shared', newc[len(newc) // 2], inv)
        if member: mut('narrowed', member[len(member) // 2], flip)
        if reused: mut('reused', reused[len(reused) // 2], inv)
        if changed:
            n = changed[len(changed) // 3]; c = rc[n]; p = next(p for p in DATA if p in c['ports'])
            other = next(x['ports']['q'][0] for k, x in sorted(rc.items()) if x['type'] == 'dffeas' and x['ports']['q'][0] not in [c['ports'][q][0] for q in DATA if q in c['ports']])
            def swap(cc): cc['ports'][p] = [other]
            mut('other net', n, swap)
    # register controls: against the netlist ctl.py started from (the last restructuring step's, or the last pass's)
    if os.path.exists(os.path.join(D, 'ctl.pkl')):
        import re
        base = max((f for f in os.listdir(D) if re.match(r'[mr]\d*\.pkl$', f)), key=lambda f: (f[0], int(f[1:-4] or 1)))
        old = load(base)[0]; ct = load('ctl.pkl'); cc = ct[0]
        def got(port): return [n for n in sorted(cc) if cc[n]['type'] == 'dffeas' and n in old and port in cc[n]['ports'] and port not in old[n]['ports']]
        def cmut(name, f, what): m = copy.deepcopy(ct); f(m[0]); save(m, 'mut_r.pkl'); verdict(name, *run('seqeq.py', base, 'mut_r.pkl'), what)
        def without(n, port):
            def f(cells): del cells[n]['ports'][port]
            return f
        for name, port in (('no clear', 'sclr'), ('no enable', 'ena')):
            g = got(port)
            if g: cmut(name, without(g[len(g) // 2], port), g[len(g) // 2])
        g = [n for n in got('sload') if 'asdata' in cc[n]['ports']]
        pair = next(((a, b) for a in g for b in g if a < b and cc[a]['ports']['sload'] == cc[b]['ports']['sload'] and cc[a]['ports']['asdata'] != cc[b]['ports']['asdata']), None)
        if pair:
            def swap2(cells): A, B = cells[pair[0]]['ports'], cells[pair[1]]['ports']; A['asdata'], B['asdata'] = B['asdata'], A['asdata']
            cmut('load data', swap2, pair[0])
        if g:
            def turned(cells): P = cells[g[len(g) // 3]]['ports']; P['d'], P['asdata'] = P['asdata'], P['d']
            cmut('load on', turned, g[len(g) // 3])
    # cones split again, late nets round the logic: against the netlist the last round of resplit.py, and sooner.py, started from
    for sj, also in ((max([f[:2] for f in os.listdir(D) if re.match(r's\d\.pkl$', f)] or ['']), ''), ('e1', 'late ')):
        if not sj or not os.path.exists(os.path.join(D, sj + '.base')): continue
        base = open(os.path.join(D, sj + '.base')).read().strip(); sp = load(sj + '.pkl'); sc = sp[0]; kd = load(sj + '.vqm.kinds'); ct = load(sj + '.vqm.cuts')
        def smut(name, f, what): m = copy.deepcopy(sp); f(m[0]); save(m, 'mut_r.pkl'); verdict(also + name, *run('seqeq.py', base, 'mut_r.pkl', '-', sj + '.vqm.cuts'), what)
        reads = lambda n: {sc[n]['ports'][q][0] for q in DATA if q in sc[n]['ports']}
        a, b = kd['split'], kd['new']; n = b[len(b) // 3]; other = next(x['ports']['q'][0] for k, x in sorted(sc.items()) if x['type'] == 'dffeas' and x['ports']['q'][0] not in reads(n))
        w = [x for x in a if len(set(ct.get(sc[x]['ports']['combout'][0], ())) - reads(x)) > 3] or a       # roots whose proof looks some levels below
        def net(cells): P = cells[n]['ports']; P[next(q for q in DATA if q in P)] = [other]
        smut('split', lambda cells: inv(cells[w[len(w) // 2]]), w[len(w) // 2]); smut('part', lambda cells: inv(cells[b[len(b) // 2]]), b[len(b) // 2]); smut('part net', net, n)
    # windows mapped again: against the netlist remap.py started from
    if os.path.exists(os.path.join(D, 'k1.base')):
        base = open(os.path.join(D, 'k1.base')).read().strip(); kp = load('k1.pkl'); kc = kp[0]; kd = load('k1.vqm.kinds'); a, b = kd['split'], kd['new']
        def kmut(name, f, what): m = copy.deepcopy(kp); f(m[0]); save(m, 'mut_r.pkl'); verdict('map ' + name, *run('wholeeq.py', base, 'mut_r.pkl'), what)
        regs = {x['ports']['q'][0] for x in kc.values() if x['type'] == 'dffeas'}; to = {x['ports']['d'][0] for x in kc.values() if x['type'] == 'dffeas' and 'd' in x['ports']}
        reads = lambda n: [kc[n]['ports'][q][0] for q in DATA if q in kc[n]['ports']]
        direct = [n for n in a if set(reads(n)) <= regs and kc[n]['ports']['combout'][0] in to]; n = direct[len(direct) // 2]; w = b[len(b) // 3]; other = next(x for x in sorted(regs) if x not in reads(w))
        def bit(cells): m = int(cells[n]['params']['lut_mask'], 16); cells[n]['params']['lut_mask'] = '%016X' % (m ^ sum(1 << j for j in range(64) if j & ((1 << len(reads(n))) - 1) == 1))
        def net(cells): P = cells[w]['ports']; P[next(q for q in DATA if q in P)] = [other]
        kmut('out', lambda cells: inv(cells[a[len(a) // 2]]), a[len(a) // 2]); kmut('bit', bit, n); kmut('part', lambda cells: inv(cells[b[len(b) // 2]]), b[len(b) // 2]); kmut('net', net, w)
    # the fog density's clear: against the netlist fogsat.py started from
    if os.path.exists(os.path.join(D, 'f1.base')):
        base = open(os.path.join(D, 'f1.base')).read().strip(); fp = load('f1.pkl'); fc = fp[0]; kd = load('f1.vqm.kinds'); new = kd['new']
        def fmut(f):
            m = copy.deepcopy(fp); f(m[0]); save(m, 'mut_r.pkl')
            r = subprocess.run([sys.executable, os.path.join(T, 'fogsat.py'), 'prove'] + [os.path.join(D, x) for x in (base, 'mut_r.pkl', 'mut_fa.pkl', 'mut_fb.pkl')], capture_output=True, text=True)
            return r.returncode, ((r.stdout + r.stderr).strip().splitlines() or [''])[-1]
        def never(n): return lambda cells: cells[n]['params'].update(lut_mask='0' * 16)
        def fewer(cells): P = cells[new[1]]['params']; P['lut_mask'] = '%016X' % (int(P['lut_mask'], 16) | 2)      # NOR of six: now also 1 where the first is 1
        verdict('fog zero', *fmut(never(new[0])), new[0]); verdict('fog T1', *fmut(never(new[3])), new[3]); verdict('fog bit', *fmut(fewer), new[1])
        n = next(n for n in sorted(fc) if plain(fc[n]) and '|gpu3d_fpass:u_fpass|' in n and n not in new and n not in kd['head']); rc, last = fmut(lambda cells: inv(cells[n]))
        if rc: verdict('fog rest', 0, last, 'the clear should still be proven with %s inverted' % n)
        else: verdict('fog rest', *run('seqeq.py', 'mut_fa.pkl', 'mut_fb.pkl'), n)
    # what quartus_map holds
    back = load('back.pkl'); bc = back[0]
    six = next(n for n in sorted(bc) if plain(bc[n]) and all(p in bc[n]['ports'] for p in DATA[:6]) and bc[n]['params'].get('extended_lut') != 'on')
    regs = [n for n in sorted(bc) if bc[n]['type'] == 'dffeas' and 'ena' in bc[n]['ports'] and 'd' in bc[n]['ports']]
    m = copy.deepcopy(back); m[0][six]['params']['lut_mask'] = '%016X' % (int(bc[six]['params']['lut_mask'], 16) ^ (1 << 37)); save(m, 'mut_back.pkl')
    verdict('mask', *run('rtcheck.py', 'proven.pkl', 'mut_back.pkl'), six)
    m = copy.deepcopy(back); del m[0][regs[len(regs) // 2]]['ports']['ena']; save(m, 'mut_back.pkl')
    verdict('enable', *run('rtcheck.py', 'proven.pkl', 'mut_back.pkl'), regs[len(regs) // 2])
    a, b = regs[len(regs) // 3], next(r for r in regs[len(regs) // 3 + 1:] if bc[r]['ports']['d'] != bc[regs[len(regs) // 3]]['ports']['d'])
    m = copy.deepcopy(back); m[0][a]['ports']['d'] = list(bc[b]['ports']['d']); save(m, 'mut_back.pkl')
    verdict('data', *run('rtcheck.py', 'proven.pkl', 'mut_back.pkl'), a)
    if os.path.exists(PAIRS):
        pl = pickle.load(open(PAIRS, 'rb'))
        if os.path.exists(PAIRS + '.refuted'):
            bad = pickle.load(open(PAIRS + '.refuted', 'rb')); save(sorted(pl + [bad]), 'mut_pairs.pkl')
            verdict('pair', *run('pairscheck.py', 'i0.pkl', 'mut_pairs.pkl'), bad[0])
        save(pl[1::2], 'mut_pairs.pkl')
        verdict('half', *run('pairscheck.py', 'i0.pkl', 'mut_pairs.pkl'), '%d of %d pairs' % (len(pl[1::2]), len(pl)))
        del os.environ['NETOPT_PAIRS']
        verdict('no pairs', *run('replay.py', 'd1.pkl', 'm1.pkl', 'm1.vqm.steps'), 'the steps of pass 1 without the pairs')
# the paths given two clocks: on the RTL synthesis's netlist
EXC = os.path.join(D, 'sdc_exc_rtl.txt')
if FIRST and os.path.exists(EXC):
    rf = 'rtl0.pkl' if os.path.exists(os.path.join(D, 'rtl0.pkl')) else 'i0.pkl'; rt = load(rf); rc = rt[0]; fe = '|gpu3d_front:u_front|'
    q = {c['ports']['q'][0]: n for n, c in rc.items() if c['type'] == 'dffeas' and fe in c['ports']['q'][0]}; one = lambda t: next((x for x in sorted(q) if x.endswith(fe + t)), None)
    if one('ep_sx[8]') and '|ep_sx[8]' in open(EXC).read():
        def tmut(name, f, what, exc='sdc_exc_rtl.txt'): m = copy.deepcopy(rt); f(m[0]); save(m, 'mut_r.pkl'); verdict(name, *run('twoclock.py', 'mut_r.pkl', exc), what)
        def wired(x, port, net): return lambda cells: cells[q[one(x)]]['ports'].update({port: [one(net)]})
        tmut('loads late', wired('ep_sx[8]', 'ena', 'ss.SS_EPW'), one('ep_sx[8]')); tmut('starts soon', wired('ed_start', 'd', 'ss.SS_EPS'), one('ed_start'))
        t = open(EXC).read().replace(one('ep_sx[8]'), one('gpu3d_div4:g_dsep.u_epdiv|cnt[0]')); open(os.path.join(D, 'mut_exc.txt'), 'w').write(t); tmut('one more', lambda cells: None, 'cnt[0] as an operand', 'mut_exc.txt')
# the paths the timing analysis does not hold to one clock
if os.path.exists(EXC) and WANT:
    sys.path.insert(0, T); import xrob, re, time
    rtlf = 'rtl0.pkl' if os.path.exists(os.path.join(D, 'rtl0.pkl')) else 'i0.pkl'
    zf = os.path.join(D, 'zero.pkl') if rtlf == 'rtl0.pkl' and os.path.exists(os.path.join(D, 'zero.pkl')) else '-'
    R = xrob.Side(os.path.join(D, rtlf), xrob.readzeros(zf)); Z = xrob.Side(os.path.join(D, 'proven.pkl'), xrob.readzeros(zf))
    RU = xrob.Rules(EXC, (R, Z)); pv = load('proven.pkl'); rv = load(rtlf); zc = Z.N.cells; pz = Z.pins(); pr = R.pins()
    plist = PAIRS
    if not os.path.exists(PAIRS): save([], 'mut_pairs.pkl'); plist = os.path.join(D, 'mut_pairs.pkl')
    def runsettle(rtl, out, log):
        r = subprocess.run([sys.executable, os.path.join(T, 'settle.py'), os.path.join(D, rtl), EXC, plist, os.path.join(D, out), zf], capture_output=True, text=True)
        open(os.path.join(D, log), 'w').write(r.stdout + r.stderr); return r.returncode
    if not os.path.exists(os.path.join(D, 'settle.pkl')) or not os.path.exists(os.path.join(D, 'settle.log')): runsettle(rtlf, 'settle.pkl', 'settle.log')
    settle = load('settle.pkl')
    def off(sig):
        """the registers that witness this signature's launch registers, at the values that prove nothing"""
        return {g: 1 - v for b, w in settle.items() if RU.unknown(R, b, sig) for g, v in w}
    def clean(S, net, sig): return not any(RU.unknown(S, b, sig) for b in S.cone(net)[1])
    def xcall(net, cell, rtl=rtlf):
        os.environ['NETOPT_XROB_ONLY'] = cell; t0 = time.time()
        r = subprocess.run([sys.executable, os.path.join(XT, 'xrob.py'), os.path.join(D, rtl), os.path.join(D, net), EXC, os.path.join(D, 'mut_x.fail'), zf, plist, os.path.join(D, 'settle.pkl')],
                           capture_output=True, text=True)
        del os.environ['NETOPT_XROB_ONLY']
        out = (r.stdout + r.stderr).strip().splitlines(); return r.returncode, out[-1] if out else ''
    def xrun(name, m, cell, what, listed=(), rtl=rtlf):
        """listed: the pins (port, index) that must all be in the list of failing pins"""
        save(m, 'mut_x.pkl'); rc, last = xcall('mut_x.pkl', cell, rtl)
        if listed:
            got = {(f[1], int(f[2])) for f in (l.split('\t') for l in open(os.path.join(D, 'mut_x.fail'))) if f[0] == cell} if rc else set()
            miss = [x for x in listed if x not in got]
            if miss: rc = 0; last = '%d of %d rebuilt pins not in the list' % (len(miss), len(listed))
            else: last = 'all %d pins listed; %s' % (len(listed), last[-34:])
        verdict(name, rc, last, what)
    def lut2(cells, net, a, b, mask):
        cells[net + '_I'] = {'type': LC, 'ports': {'dataa': [a], 'datab': [b], 'combout': [net]}, 'params': {'shared_arith': 'off', 'extended_lut': 'off', 'lut_mask': mask * 16}}
    def glitchy(cell, x, pins=(('d', 0),), low=False):
        """each pin's net d becomes (d and x) or (d and not x), with low (d or x) and (d or not x): the same function,
        unknown while x changes where d is 1, with low where d is 0"""
        m = copy.deepcopy(pv); cells = m[0]; f = ('E', 'B', '8') if low else ('8', '2', 'E')
        for i, (port, j) in enumerate(pins):
            d = cells[cell]['ports'][port][j]; p = cell.rsplit('|', 1)[0] + '|mut_x%d' % i
            lut2(cells, p + 'a', d, x, f[0]); lut2(cells, p + 'b', d, x, f[1]); lut2(cells, p + 'o', p + 'a', p + 'b', f[2])
            cells[cell]['ports'][port][j] = p + 'o'
        return m
    def tail(b): return b.split('|')[-1]
    hold = [e for e in RU.exc if e['kind'] == 'multicycle_path' and '-hold' in e['opts'] and (e['val'] or 0) >= 1 and e['fnode'] and e['tnode']]
    def launchof(sig, avoid=()):
        """a launch register of a two-clock constraint that is relaxed for this signature"""
        for e in hold:
            if e['id'] in sig[1]:
                for b in sorted(e['fnode']):
                    if b not in avoid and b in Z.drvany and zc[Z.drvany[b][0]]['type'] == 'dffeas' and RU.unknown(Z, b, sig): return b
        return None
    byclk = {}
    for n in sorted(zc):
        if zc[n]['type'] == 'dffeas': byclk.setdefault(Z.ck(zc[n], 'clk'), Z.N.res(zc[n]['ports']['q'][0])[0])
    dregs = [n for n in sorted(zc) if zc[n]['type'] == 'dffeas' and 'd' in zc[n]['ports'] and n in R.N.cells and 'd' in R.N.cells[n]['ports']]
    # the register with the least logic behind its pins among the first few hundred that qualify: the check then
    # gives a plain verdict on the rebuilt logic, not one about size
    def weight(n): return sum(len(Z.cone(x)[1]) for q, ss in zc[n]['ports'].items() if q not in ('q', 'clk') for x in ss)
    consts = {}; two = cross = None; ntwo = ncross = 0
    def constoff(S, sig):
        k = (id(S), sig)
        if k not in consts: consts[k] = xrob.Consts(S, off(sig))
        return consts[k]
    for n in dregs:
        c = zc[n]; ck = Z.ck(c, 'clk'); sig = RU.sig(Z, n, ck)
        if ntwo < 300 and 'ena' in c['ports'] and 'ena' in R.N.cells[n]['ports']:
            x = launchof(sig)
            if x is not None and constoff(Z, sig).net(c['ports']['ena'][0]) == (0, 1) == constoff(R, sig).net(R.N.cells[n]['ports']['ena'][0]):
                ntwo += 1; w = weight(n)
                if two is None or w < two[2]: two = (n, x, w)
        if ncross < 300 and Z.N.res(c['ports']['d'][0])[0] not in xrob.CONST and clean(Z, c['ports']['d'][0], sig) and clean(R, R.N.cells[n]['ports']['d'][0], sig):
            x = next((q for k, q in sorted(byclk.items(), key=lambda kv: str(kv[0])) if k != ck and RU.unknown(Z, q, sig)), None)
            if x is not None:
                ncross += 1; w = weight(n)
                if cross is None or w < cross[2]: cross = (n, x, w)
    if two and 'two-clock' in WANT: xrun('two-clock', glitchy(two[0], two[1], (('ena', 0),), True), two[0], '%s with %s' % (tail(two[0]), tail(two[1])))
    if cross and 'crossing' in WANT: xrun('crossing', glitchy(*cross[:2]), cross[0], '%s with %s' % (tail(cross[0]), tail(cross[1])))
    # a control only this netlist gives the register: the check then compares the register as a whole
    if 'ctl glitch' in WANT:
        new = None; nnew = 0
        for n in dregs:
            port = next((q for q in ('sclr', 'sload') if q in zc[n]['ports'] and q not in R.N.cells[n]['ports']), None)
            if port is None or nnew >= 300: continue
            sig = RU.sig(Z, n, Z.ck(zc[n], 'clk')); x = launchof(sig)
            if x is None or not all(clean(Z, ss[0], sig) for q, ss in zc[n]['ports'].items() if q not in ('q', 'clk')) or not clean(R, R.N.cells[n]['ports']['d'][0], sig): continue
            if constoff(Z, sig).net(zc[n]['ports'][port][0]) == (0, 1): continue          # known 0 whenever x can change: no glitch there
            nnew += 1; w = weight(n)
            if new is None or w < new[3]: new = (n, x, port, w)
        if new: xrun('ctl glitch', glitchy(new[0], new[1], ((new[2], 0),)), new[0], '%s %s with %s' % (tail(new[0]), new[2], tail(new[1])))
    # a register that only captures from another clock (a synchronizer's first stage, say), and a second register of
    # that clock its logic does not read: with both changing its value is unknown in both netlists, and only the state
    # in which its own signal is stable tells the netlists apart
    bus = None
    for n in dregs:
        ck = Z.ck(zc[n], 'clk'); sig = RU.sig(Z, n, ck); ls = Z.cone(zc[n]['ports']['d'][0])[1]
        if len(ls) > 8 or any(p in S.N.cells[n]['ports'] for S in (R, Z) for p in ('ena', 'sclr', 'sload')) or not all(RU.unknown(Z, b, sig) for b in ls): continue
        L = sorted(b for b in ls if Z.launch(b)[0] == 'reg' and Z.launch(b)[1] != ck and RU.unknown(Z, b, sig))
        if not L: continue
        x = next((b for b in sorted(Z.drvany) if Z.launch(b) == Z.launch(L[0]) and zc[Z.drvany[b][0]]['type'] == 'dffeas' and b not in ls and RU.unknown(Z, b, sig)), None)
        if x is not None: bus = (n, x, L[0]); break
    if bus and 'bus' in WANT: xrun('bus', glitchy(*bus[:2]), bus[0], '%s of %s with %s' % (tail(bus[0]), tail(bus[2]), tail(bus[1])))
    # a memory with two or more pins of their own nets that no write enable guards and that are known whatever the
    # relaxed launch registers do
    mem = None; bycell = {}
    for (n, q, i), (net, cls, ck) in pz.items():
        if zc[n]['type'] in ('cyclonev_ram_block', 'cyclonev_mlab_cell') and cls == 'sync' and xrob.offnet(Z, n, q) is None: bycell.setdefault(n, []).append((q, i, net, ck))
    for n in sorted(bycell):
        got = {}
        for q, i, net, ck in sorted(bycell[n], key=lambda t: (t[0], t[1])):
            if (n, q, i) not in pr or Z.N.res(net)[0] in xrob.CONST: continue
            sig = RU.sig(Z, n, ck)
            if not clean(Z, net, sig) or not clean(R, pr[(n, q, i)][0], sig): continue
            x = launchof(sig)
            if x is not None and Z.N.res(net) not in {Z.N.res(t[2]) for t in got.get(x, ())}: got.setdefault(x, []).append((q, i, net))
        best = max(got.items(), key=lambda kv: len(kv[1])) if got else None
        if best and len(best[1]) >= 2: mem = (n, best[0], [(q, i) for q, i, net in best[1]]); break
    if mem and 'memory' in WANT: xrun('memory', glitchy(*mem), mem[0], '%s, %d pins with %s' % (tail(mem[0]), len(mem[2]), tail(mem[1])), mem[2])
    # a register that passes only because its value is not read after such an edge: then something reads it
    if 'read' in WANT:
        kept = {}; pick = None; ntry = 0
        for n in dregs:
            c = zc[n]; ck = Z.ck(c, 'clk'); sig = RU.sig(Z, n, ck)
            if 'ena' in c['ports'] or clean(Z, c['ports']['d'][0], sig) or not off(sig): continue
            x = launchof(sig, Z.cone(c['ports']['d'][0])[1])
            if x is None: continue
            ntry += 1
            if ntry > 200: break
            if sig not in kept: kept[sig] = xrob.after(Z, off(sig))
            if xrob.unread(Z, pz, n, ck, kept[sig], 100000): pick = (n, x, ck, sig); break
        if pick:
            n, x, ck, sig = pick; m = glitchy(n, x); save(m, 'mut_x.pkl'); rc, last = xcall('mut_x.pkl', n)
            t = next(k for k in dregs if k != n and Z.ck(zc[k], 'clk') == ck and not any(p in zc[k]['ports'] or p in R.N.cells[k]['ports'] for p in ('ena', 'sclr', 'sload'))
                     and clean(Z, zc[k]['ports']['d'][0], RU.sig(Z, k, ck)) and clean(R, R.N.cells[k]['ports']['d'][0], RU.sig(R, k, ck)))
            mr = copy.deepcopy(rv)
            for cells in (m[0], mr[0]):
                net = t.rsplit('|', 1)[0] + '|mut_read'; lut2(cells, net, cells[t]['ports']['d'][0], cells[n]['ports']['q'][0], '6'); cells[t]['ports']['d'] = [net]
            save(mr, 'mut_rtl.pkl')
            if rc: verdict('read', 0, 'fails before anything reads it: ' + last[-30:], tail(n))
            else: xrun('read', m, n, '%s with %s, read by %s' % (tail(n), tail(x), tail(t)), (), 'mut_rtl.pkl')
    # the witnesses: a launch register that can load at one more edge; a state machine that can be in two states
    if WANT & {'witness', 'states'} and any(settle.values()):
        rc0 = R.N.cells; lq = next(b for b in sorted(settle) if settle[b] and 'ena' in rc0[R.drvany[b][0]]['ports']); lcell = R.drvany[lq][0]; lck = Z.launch(lq)[1]
        text = open(os.path.join(D, 'settle.log')).read()
        rest = {}                                      # witness (short name = value) -> the state machines it rests on
        for g, v, ms in re.findall(r'^    (\S+) = (\d)   \(state machines: (.*)\)$', text, re.M): rest['%s = %s' % (g, v)] = ms.split(', ')
        mine = {a for g, v in settle[lq] for a in rest.get('%s = %d' % (xrob.short(g), v), ())}
        mach = next((a for ms in rest.values() for a in ms if a not in mine), None)
        reads = set()
        for g, v in settle[lq]:
            for q, ss in rc0[R.drvany[g][0]]['ports'].items():
                if q not in ('q', 'clk'):
                    for u in ss: reads |= R.cone(u)[1]
        y = next(b for b in sorted(R.drvany) if R.launch(b) == ('reg', lck, None) and rc0[R.drvany[b][0]]['type'] == 'dffeas' and b not in settle and b not in reads and '.' not in tail(b))
        mr = copy.deepcopy(rv); cells = mr[0]; net = lcell.rsplit('|', 1)[0] + '|mut_ena'
        lut2(cells, net, cells[lcell]['ports']['ena'][0], y, 'E'); cells[lcell]['ports']['ena'] = [net]
        members = [b for b in sorted(R.drvany) if mach and xrob.short(b).rsplit('.', 1)[0] == mach and '.' in tail(b) and 'd' in rc0[R.drvany[b][0]]['ports']] if mach else []
        if len(members) >= 2:
            k = R.drvany[members[-1]][0]; net = k.rsplit('|', 1)[0] + '|mut_state'; lut2(cells, net, cells[k]['ports']['d'][0], y, 'E'); cells[k]['ports']['d'] = [net]
        save(mr, 'mut_rtl.pkl'); runsettle('mut_rtl.pkl', 'mut_settle.pkl', 'mut_settle.log'); got = load('mut_settle.pkl'); text = open(os.path.join(D, 'mut_settle.log')).read()
        never = xrob.Consts(R, {})                     # a register that is always loaded with the other value is a witness no change can spoil
        left = [g for g, v in got.get(lq, ()) if xrob.whole(never, R, R.drvany[g][0]) == (0, 0)]
        verdict('witness', 0 if left else 1, '%d of %d witnesses left  RESULT %s' % (len(left), len(settle[lq]), 'PASS' if left else 'FAIL'), '%s also loads with %s' % (tail(lq), tail(y)))
        if len(members) >= 2:
            still = 'state machine %s:' % mach in text or any(mach in ms.split(', ') for ms in re.findall(r'\(state machines: (.*)\)$', text, re.M))
            verdict('states', 0 if still else 1, 'the state machine is %s  RESULT %s' % ('still taken' if still else 'not taken', 'PASS' if still else 'FAIL'), '%s also set with %s' % (tail(members[-1]), tail(y)))
    # firstedge.py: a register that loads too soon, a register too many in a constraint, no states left out
    if WANT & {'first edge', 'first more', 'first held'}:
        rc0 = R.N.cells; two = [e for e in RU.exc if e['kind'] == 'multicycle_path' and '-setup' in e['opts'] and (e['val'] or 0) >= 2 and e['fnode'] and e['tnode']]
        def first(name, net, exc, sf, only, what):
            os.environ['FIRSTEDGE_ONLY'] = only; r = subprocess.run([sys.executable, os.path.join(T, 'firstedge.py'), os.path.join(D, net), exc, zf, sf], capture_output=True, text=True); del os.environ['FIRSTEDGE_ONLY']
            out = (r.stdout + r.stderr).strip().splitlines(); verdict(name, r.returncode, out[-1] if out else '', what)
        regs = [n for n in sorted(rc0) if rc0[n]['type'] == 'dffeas' and 'd' in rc0[n]['ports']]; sf = os.path.join(D, 'settle.pkl'); qof = lambda n: rc0[n]['ports']['q'][0]; ckof = lambda n: R.N.res(rc0[n]['ports']['clk'][0])[0]
        dof = lambda n: R.N.res(rc0[n]['ports']['d'][0])[0]
        def relaxed(n): b = dof(n); k = R.launch(b); return k[0] == 'reg' and k[1] == ckof(n) and any(b in e['fnode'] and qof(n) in e['tnode'] for e in two)
        held = [n for n in regs if 'ena' in rc0[n]['ports'] and relaxed(n)]
        if held and 'first edge' in WANT:
            n = held[len(held) // 2]; m = copy.deepcopy(rv); del m[0][n]['ports']['ena']; save(m, 'mut_rtl.pkl'); first('first edge', 'mut_rtl.pkl', EXC, sf, n, '%s takes %s at every edge' % (tail(qof(n)), tail(dof(n))))
        froms = {b: e for e in two for b in e['fnode']}
        free = [n for n in regs if not any(p in rc0[n]['ports'] for p in ('ena', 'sclr', 'sload')) and dof(n) in froms and qof(n) not in froms[dof(n)]['tnode'] and R.launch(dof(n)) == ('reg', ckof(n), None)]
        if free and 'first more' in WANT:
            n = free[len(free) // 2]; e = froms[dof(n)]; ids = {x['id'] for x in RU.exc if x['kind'] == 'multicycle_path' and x['fnode'] == e['fnode'] and x['tnode'] == e['tnode']}
            L = open(EXC, errors='replace').read().split('\n')
            for i, l in enumerate(L):
                f = l.split('\t')
                if f[0] == 'ARG' and int(f[1]) in ids and f[2] == '-to': L[i] = l + '\treg:' + qof(n)
            open(os.path.join(D, 'mut_exc.txt'), 'w').write('\n'.join(L)); first('first more', rtlf, os.path.join(D, 'mut_exc.txt'), sf, n, '%s takes %s at every edge' % (tail(qof(n)), tail(dof(n))))
        if held and any(settle.values()) and 'first held' in WANT: n = held[len(held) // 2]; first('first held', rtlf, EXC, '-', n, tail(qof(n)) + ' without the witnesses')
    an = next((n for n in sorted(zc) if zc[n]['type'] == 'dffeas' and 'clrn' in zc[n]['ports'] and Z.N.res(zc[n]['ports']['clrn'][0])[0] not in xrob.CONST), None)
    if an and 'async' in WANT:
        m = copy.deepcopy(pv); cells = m[0]; p = an.rsplit('|', 1)[0] + '|mut_xbuf'; sgn = cells[an]['ports']['clrn'][0]
        lut2(cells, p, sgn, sgn, '8'); cells[an]['ports']['clrn'] = [p]
        xrun('async', m, an, an.split('|')[-1] + ' clrn')
    # the constraints view: one object of a constraint missing in the netlist's view
    va, vb = os.path.join(D, 'sdc_rtl.view'), os.path.join(D, 'sdc_net.view')
    if os.path.exists(va) and os.path.exists(vb) and 'constraint' in WANT:
        L = open(vb).read().split('\n'); regset = {x[7:] for x in L if x.startswith('keeper ')}
        for i, l in enumerate(L):
            f = l.split('\t')
            if l.startswith('exc ') and ' ARG' in f[0] and len(f) > 6:
                k = next((j for j in range(3, len(f)) if f[j].split(':', 1)[-1] in regset), None)
                if k is None: continue
                gone = f.pop(k); L[i] = '\t'.join(f); open(os.path.join(D, 'mut_net.view'), 'w').write('\n'.join(L))
                r = subprocess.run([sys.executable, os.path.join(T, 'sdcview.py'), 'cmp'] + [os.path.join(D, x) for x in ('sdc_rtl.view', 'mut_net.view', rtlf, 'back.pkl')],
                                   capture_output=True, text=True)
                out = (r.stdout + r.stderr).strip().splitlines(); verdict('constraint', r.returncode, out[-1] if out else '', gone[-60:]); break
    if os.path.exists(va) and os.path.exists(vb) and 'clock' in WANT:
        L = open(vb).read().split('\n'); i = next(i for i, l in enumerate(L) if l.startswith('exc ') and ' CLOCK\t' in l); l0 = L[i].split('\t')
        f = list(l0); f[2] = '%.3f' % (float(f[2]) * 2); L[i] = '\t'.join(f); open(os.path.join(D, 'mut_net.view'), 'w').write('\n'.join(L))
        r = subprocess.run([sys.executable, os.path.join(T, 'sdcview.py'), 'cmp'] + [os.path.join(D, x) for x in ('sdc_rtl.view', 'mut_net.view', rtlf, 'back.pkl')], capture_output=True, text=True)
        out = (r.stdout + r.stderr).strip().splitlines(); verdict('clock', r.returncode, out[-1] if out else '', '%s: %s ns for %s' % (l0[1][-40:], f[2], l0[2]))
for f in ('mut_d1.pkl', 'mut_m1.pkl', 'mut_steps', 'mut_back.pkl', 'mut_r.pkl', 'mut_pairs.pkl', 'mut_x.pkl', 'mut_x.fail', 'mut_net.view', 'mut_rtl.pkl', 'mut_settle.pkl', 'mut_settle.log'):
    try: os.remove(os.path.join(D, f))
    except OSError: pass
print('mutants: %d of %d caught  RESULT %s' % (sum(res), len(res), 'PASS' if all(res) else 'FAIL'))
sys.exit(0 if all(res) else 1)
