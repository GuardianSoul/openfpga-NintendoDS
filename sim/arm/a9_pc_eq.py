#!/usr/bin/env python3
"""sim/arm/a9_pc_eq.py [CASE...]: arm9_core's FPR, BLS, PCK and LNK (docs/results/room-a9pc-20261227) at the card's parameters, by Yosys, by induction, unbounded. Both sides are this tree's
core with ADR1 on, whose own proof is a9_adr1_eq.py; every register and output is compared by name.

  fpr    FPR on against off: nothing is left out
  bls    BLS on against off. eu.pcv differs behind a BL suffix (the call's target stands there), so it is compared where port A takes it (oh_a's bit 4),
         and the shared adder's sum and the uop in front of its register (pc8_h, c_bl2t, u, u0) only by the registers they load
  both   the two together
  pck    PCK on against off. Behind a Thumb shift by a register eu.pcv and kconst hold PC + 4, not + 12, so they are compared where port A and port B take the PC or an
         immediate (bit 4 of oh_a and oh_b)
  lnk    LNK on against off: eu.pcv and kconst as for pck (behind a BL prefix they hold its sum; it takes neither)
  all    the four together, as on the card
  inv    what the harness takes for granted, by induction from power-up: a Thumb entry's word, class, kind and PC alignment are what its halfword makes them; an ARM entry's kind is TK_ARM and its
         alignment 0
  bug-*  a planted bug (the source's own mutants; bug-inv: the ring's raw bits claimed, too), which must leave points unproven
A Thumb head's word, class, kind and alignment come from its halfword here, on both sides ("inv" proves the queue keeps them so): arm9_mem decodes them from the same way as the halfword (a miss gives halfword 0, class 0, kind 0; checked in
simulation, arm9_core i_rcls). equiv_induct takes all points as equal in the clocks before, open ones too: only a result with none open is a proof.
Undefined constants in the source (don't-care bits) are inputs with any value, the same in both (told apart by their widths); every register is 0 or 1. (Yosys's own undefined values make a whole sum undefined where
one input is, but not a choice between two sums, so they show differences that no register can have.)"""
import os, re, subprocess, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import a9_adr1_eq as A
OUT = A.ROOT + '/build/a9_pc'

WIRES = 'pc8_h c_bl2t u u0'.split()          # BLS: the shared adder's sum and the uop in front of its register differ where nobody reads them; what they load is compared

def field(s, pkg, name):
    """the bits of one field in the packed uop"""
    t = s[:s.index('} uop9_t;')]; t = t[t.rindex('typedef struct packed'):]
    def width(ty):
        m = re.match(r'logic\s*(?:\[(\d+):(\d+)\])?$', ty) or re.search(r'typedef enum logic\s*(?:\[(\d+):(\d+)\])?\s*\{[^}]*\}\s*' + ty + r'\s*;', s + pkg)
        return int(m[1]) - int(m[2]) + 1 if m[1] else 1
    f = []
    for l in t.split('\n')[1:]:
        for d in l.split('//')[0].split(';'):
            m = re.match(r'\s*((?:logic|\w+_t)\s*(?:\[[^\]]*\])?)\s*(\w.*)$', d)
            if m: f += [(n.strip(), width(re.sub(r'\s+', ' ', m[1].strip()))) for n in m[2].split(',')]
    pos = 0
    for n, k in reversed(f):
        if n == name: return range(pos, pos + k)
        pos += k

def invariant(s):
    s = A.core(s, 0, 0); s, n = re.subn(r'  input  logic \[4:0\]  i_rcls,.*\n', '', s); assert n == 1; s, n = re.subn(r'  input  logic \[6:0\]  i_rtop,.*\n', '', s); assert n == 1
    s = A.sub(s, '\n);\n', ',\n  output logic eq_ok\n);\n  wire [4:0] i_rcls = thumb_class(i_rhw); wire [6:0] i_rtop = thumb_top(i_rhw);      // (what arm9_mem gives beside the halfword)\n') if s.count('\n);\n') == 1 else None
    return A.end(s, '''  wire [2:0] eq_s;
  generate for (genvar q = 0; q < 3; q++) begin : eqt            // (the ring's two slots keep bits 13:12, 6 and 1 raw, the head 13:12: rebuilt from the halfword where they are used)
    wire [31:0] a; wire [2:0] k; wire p; localparam logic [31:0] M = q == 0 ? 32'hFFFFCFFF : 32'hFFFFCFBD;
    arm_thumb u (.hw(q_hw[q]), .v5(1'b1), .arm(a), .kind(k), .boff(), .pcalign(p));
    assign eq_s[q] = q_th[q] ? {q_w[q] & M, q_kind[q], q_cls[q], q_pa[q]} == {a & M, k, thumb_class(q_hw[q]), p} : !q_pa[q] && q_kind[q] == TK_ARM;
  end endgenerate
  assign eq_ok = &eq_s;
''')

def harness(s):
    s = A.core(s, 0, 0)
    s = A.sub(s, '  assign h_w = {q_w[0][31:14], h_th ? head_thumb[13:12] : q_w[0][13:12], q_w[0][11:0]};', '  assign h_w = h_th ? head_thumb : q_w[0];')
    s = A.sub(s, 'u.pcv   = q_pa[0] ?', 'u.pcv   = eq_pa ?')
    s = A.sub(s, '    c_kind = q_kind[0];\n    c_cls  = q_cls[0];\n', '    c_kind = h_th ? eq_top[6:4] : TK_ARM;\n    c_cls  = h_th ? thumb_class(f_hw) : q_cls[0];\n')
    return A.end(s, '  wire [6:0] eq_top = thumb_top(f_hw);\n  (* keep *) wire [31:0] eq_pcv = eu.pcv & {32{oh_a[4]}};\n  (* keep *) wire [31:0] eq_kc = kconst & {32{oh_b[4]}};\n'
                 '  wire eq_pa0; wire eq_pa = h_th && eq_pa0; arm_thumb eq_th (.hw(f_hw), .v5(1\'b1), .arm(), .kind(), .boff(), .pcalign(eq_pa0));\n')

def run(tag, s, bits, gate, defs=''):
    par = ' '.join('-G ' + p for p in A.CORE + ['ADR1=1']); mask = any(c + '=1' in gate for c in ('BLS', 'PCK', 'LNK'))
    open('%s/%s.sv' % (OUT, tag), 'w').write(s); open('%s/%s.leave' % (OUT, tag), 'w').write(''.join(x + '\n' for x in (WIRES + ['kconst'] * ('PCK=1' in gate or 'LNK=1' in gate) + ['eu_%d_' % b for b in bits] if mask else [])))
    pre = 'hierarchy -top arm9_core; proc; delete */t:$print */t:$check; flatten; opt -full; memory -nomap; memory_map; opt -full; async2sync; opt_clean -purge; expose w:eq_pcv w:eq_kc'
    def side(name, more): return ['read_slang -DSYNTHESIS %s --top arm9_core --allow-use-before-declare %s %s %s %s/%s.sv' % (defs if more else '', par, more, ' '.join(A.DEP), OUT, tag), pre, 'splitnets -format __v w:eu', 'opt -full',
                                  'opt_clean -purge',
                                  'setundef -anyseq', 'opt_clean -purge', 'select -set x t:$anyseq %x:+[Y] w:* %i', 'delete t:$anyseq', *[t for n in range(1, 65) for t in ('select -set y @x s:%d %%i' % n, 'rename -enumerate -pattern eq_x%d_%% @y' % n)], 'expose -input w:eq_x*_*', 'tee -o %s/%s.%s.x dump w:eq_x*_*' % (OUT, tag, name),
                                  'rename arm9_core ' + name, 'design -stash ' + name]
    y = ['plugin -i slang'] + side('gold', '') + side('gate', gate) + ['design -copy-from gold -as gold gold', 'design -copy-from gate -as gate gate', 'equiv_make -blacklist %s/%s.leave gold gate eq' % (OUT, tag),
         'hierarchy -top eq', 'opt_clean', 'equiv_struct', 'equiv_simple', 'equiv_struct', 'equiv_induct', 'equiv_status']
    open('%s/%s.ys' % (OUT, tag), 'w').write('\n'.join(y) + '\n')
    r = subprocess.run(['timeout', os.environ.get('LIMIT', '3600'), A.YOSYS, '-q', '-l', '%s/%s.log' % (OUT, tag), '%s/%s.ys' % (OUT, tag)], stdout=open('%s/%s.out' % (OUT, tag), 'w'), stderr=subprocess.STDOUT, cwd=A.ROOT)
    log = open('%s/%s.log' % (OUT, tag), errors='replace').read() if os.path.exists('%s/%s.log' % (OUT, tag)) else ''
    m = re.findall(r'Of those cells (\d+) are proven and (\d+) are unproven', log)
    x = [re.findall(r'wire .*', open('%s/%s.%s.x' % (OUT, tag, n)).read()) if os.path.exists('%s/%s.%s.x' % (OUT, tag, n)) else None for n in ('gold', 'gate')]
    x = [sorted(re.sub(r' (input|output) \d+', '', w) for w in (y or ())) for y in x]
    if m and (x[0] != x[1] or any(not re.search(r'eq_x\d+_0$', w) for w in x[0])): return None, 'the undefined constants of the two versions are not the same: %s / %s' % tuple(x)
    if r.returncode or not m: return None, 'rc %d %s' % (r.returncode, ' '.join(re.findall(r'(?:ERROR|error:).*', log + open('%s/%s.out' % (OUT, tag)).read())[:2]))
    left = sorted(set(re.sub(r'_gold$', '', x) for x in re.findall(r'Unproven \$equiv \S+: \\?(\S+)', log)))
    return int(m[-1][1]), '%s proven, %s unproven %s' % (m[-1][0], m[-1][1], ' '.join(left[:14]))

def induct(s):
    par = ' '.join('-G ' + p for p in A.CORE + ['ADR1=1']); open(OUT + '/inv.sv', 'w').write(s)
    y = ['plugin -i slang', 'read_slang -DSYNTHESIS --top arm9_core --allow-use-before-declare %s %s %s/inv.sv' % (par, ' '.join(A.DEP), OUT),
         'hierarchy -top arm9_core; proc; delete */t:$print */t:$check; flatten; opt -full; memory -nomap; memory_map; opt -full; async2sync',
         'select -set k arm9_core/o:* arm9_core/o:eq_ok %d; delete -port @k; opt_clean -purge; opt -full; setundef -anyseq',
         'sat -tempinduct -maxsteps 3 -set-init-zero -prove eq_ok 1 -verify']      # (an undefined value in the source: any value)
    open(OUT + '/inv.ys', 'w').write('\n'.join(y) + '\n')
    r = subprocess.run(['timeout', os.environ.get('LIMIT', '3600'), A.YOSYS, '-q', '-l', OUT + '/inv.log', OUT + '/inv.ys'], stdout=open(OUT + '/inv.out', 'w'), stderr=subprocess.STDOUT, cwd=A.ROOT)
    log = open(OUT + '/inv.log', errors='replace').read(); ok = 'Induction step proven: SUCCESS!' in log and not r.returncode
    return (0, 'proven by induction') if ok else (1, 'not inductive') if 'Reached maximum number of time steps -> proof failed.' in log else (None, 'rc %d %s' % (r.returncode, ' '.join(re.findall(r'(?:ERROR|error:|FAIL).*', log + open(OUT + '/inv.out').read())[:2])))

CASES = {'fpr': ('-G FPR=1', '', 0), 'bls': ('-G BLS=1', '', 0), 'both': ('-G FPR=1 -G BLS=1', '', 0), 'pck': ('-G PCK=1', '', 0), 'lnk': ('-G LNK=1', '', 0), 'all': ('-G FPR=1 -G BLS=1 -G PCK=1 -G LNK=1', '', 0), 'inv': ('', '', 0), 'bug-inv': ('', '', 1),
         'bug-pck': ('-G PCK=1', '-DARM9_PCK_MUT', 1), 'bug-lnk': ('-G LNK=1', '-DARM9_LNK_MUT', 1), 'bug-fpr': ('-G FPR=1', '-DARM9_FPR_MUT', 1), 'bug-bls': ('-G BLS=1', '-DARM9_BLS_MUT', 1)}
def main():
    os.makedirs(OUT, exist_ok=True); bad = 0; src = open(A.ROOT + '/rtl/arm/arm9_core.sv').read(); s = harness(src); bits = field(src, open(A.ROOT + '/rtl/arm/arm_pkg.sv').read(), 'pcv')
    for case in sys.argv[1:] or list(CASES):
        gate, defs, want = CASES[case]; r = induct(invariant(src) if case == 'inv' else A.sub(invariant(src), "32'hFFFFCFBD", "32'hFFFFCFFF")) if 'inv' in case else run(case, s, bits, gate, defs); ok = r[0] is not None and (r[0] > 0) == bool(want); bad |= not ok
        print('%-10s %-4s %s' % (case, 'ok' if ok else 'FAIL', r[1]), flush=True)
    print('FAIL' if bad else 'PASS'); return bad
if __name__ == '__main__': sys.exit(main())
