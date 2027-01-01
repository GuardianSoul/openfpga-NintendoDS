#!/usr/bin/env python3
"""sim/ds/addreg_eq.py [CASE...]: the loads that go through an adder (docs/results/room-addreg-20261227), each block of this tree against the same block of OLD (env, the source before),
at the card's parameters, by Yosys, unbounded: every register's next value and every output, compared by name, from any state (equiv_simple: all registers and inputs free, the same in both).

  dma    sys_dma: e_rem and e_chunk. From any state in which no read lands (rtag) while a unit is out (E_MRD, E_MWR); "dma-inv" proves that by induction from reset
  cart   nds_cart: sp_cq
  spi    nds_spi: tmr
  snd    sound: w6's word offset and w5's position. posi is left out by name, with the wires made of it (cword, it_act, it_pre): S_CH's sum differs, and no register or output but w5 takes it there
  bg     gpu2d_bg: c_map. t_map is left out by name (the row's other kinds pass it now)
  bug-*  the source's planted bugs, which must leave points unproven (bug-dma-inv: the claim with E_RSD's landing left in)

The memories are cut out: what goes into them is compared, what comes out is any value, the same in both."""
import os, re, subprocess, sys
ROOT = os.path.abspath(os.path.dirname(os.path.abspath(__file__)) + '/../..')
OUT = ROOT + '/build/addreg_eq'; OLD = os.environ.get('OLD', '07c34d046bef645133415e2e3eac7e059e27d0c6')
YOSYS = os.environ.get('YOSYS', os.path.expanduser('~/Git/openfpga-PlayStation/build/tools/oss-cad-suite/bin/yosys'))
DSP = 'rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv'
B = {   # top, file, other sources, the card's parameters, memories, names left out
    'dma': ('sys_dma', 'rtl/sys/sys_dma.sv', DSP + ' rtl/sys/sys_ram.sv', 'FAST=1 FILL1=1 UALL=1 PAIR=1 HBA=0 RDL=1 HBM=0', 'sys_ram sys_ram_l10', 'rem_m1 rem_dec'),
    'cart': ('nds_cart', 'rtl/ds/nds_cart.sv', DSP + ' rtl/gpu3d/gpu3d_ram.sv', 'QFE=0 KEY1=1 WARM=1', 'gpu3d_lram', ''),
    'spi': ('nds_spi', 'rtl/ds/nds_spi.sv', DSP, 'FWR=1 TCQ=1 RDZ=1', '', ''),
    'snd': ('sound', 'rtl/sound/sound.sv', DSP + ' rtl/sound/sound_ram.sv', "CLEAR_REGS=0 CAPTURE=1 CAP_DS=1 HOLD_DS=1 PAN_W0=1 BUSY_RAM=1 TM=31", 'sound_cpu_ram sound_run_ram sound_capbuf sound_ram', 'posi ps_const cword it_act it_pre'),
    'bg': ('gpu2d_bg', 'rtl/gpu2d/gpu2d_bg.sv', DSP + ' rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/gpu2d/gpu2d_cache.sv',
           'ER=0 PERSIST=1 CFL=1 THASH=4 ESPLIT=0 VOL=1 VRL=16 AMF=0 MAP_IDXW=6 TEX_IDXW=8 EXT_IDXW=6 EHASH=1 EXT_TAG_MLAB=1 PREFETCH=1 WST_RF=1 MOSAIC=1 CAPTURE=1 SZR=1 PFN=1 CBQ=1 LBX=1 CBD=1', 'gpu2d_ram gpu2d_ram_as', 't_map'),
}
CASES = {   # block, planted bug, the register that must show it
    'dma': ('dma', '', ''), 'dma-inv': ('dma', '', ''), 'cart': ('cart', '', ''), 'spi': ('spi', '', ''), 'snd': ('snd', '', ''), 'bg': ('bg', '', ''),
    'bug-dma': ('dma', 'DMA_REMA_MUT', 'e_rem.d'), 'bug-dma-inv': ('dma', '', 'inv'), 'bug-cart': ('cart', 'CART_SPGO_MUT', 'sp_cq.d'), 'bug-spi': ('spi', 'SPI_TMR_MUT', 'tmr.d'),
    'bug-snd6': ('snd', 'SND_W6_MUT', 'f_roff.d'), 'bug-snd5': ('snd', 'SND_PSCH_MUT', 'f_pos.d'), 'bug-bg': ('bg', 'G2D_MBASE_MUT', 'c_map')}

def yosys(tag, lines):
    open('%s/%s.ys' % (OUT, tag), 'w').write('\n'.join(lines) + '\n'); log = '%s/%s.log' % (OUT, tag)
    if os.path.exists(log): os.remove(log)
    r = subprocess.run(['timeout', os.environ.get('LIMIT', '3600'), YOSYS, '-q', '-l', log, '%s/%s.ys' % (OUT, tag)], stdout=open('%s/%s.out' % (OUT, tag), 'w'), stderr=subprocess.STDOUT, cwd=ROOT)
    text = open(log, errors='replace').read() if os.path.exists(log) else ''
    return r.returncode, text, ' '.join(re.findall(r'(?:ERROR|error:).*', text + open('%s/%s.out' % (OUT, tag)).read())[:2])[:400]

def read(top, par, files, define='', ram=''):
    d = 'read_slang -DSYNTHESIS -DALTERA_RESERVED_QIS %s --top %s --allow-use-before-declare %s %s' % ('-D' + define if define else '', top, ' '.join('-G ' + p for p in par.split()), files)
    return [d, 'hierarchy -top ' + top, 'proc', 'delete */t:$print */t:$check', *(['select -set mem ' + ' '.join('A:hdlname=%s' % r for r in ram.split())] if 0 else [])]

def run(case):
    b, define, _ = CASES[case]; top, f, dep, par, ram, leave = B[b]; tag = case; dep = ' '.join('build/addreg_eq/' + os.path.basename(p) for p in dep.split())
    def put(name, s):
        if b == 'dma':      # (no read lands while a unit is out: dma-inv)
            for x, y in (('    logic        rtag;\n', '    logic        rtag0; wire rtag = rtag0 && !(est == E_MRD || est == E_MWR);\n'), ("lr_v <= 1'b0; rtag <= 1'b0;", "lr_v <= 1'b0; rtag0 <= 1'b0;"), ('rtag <= eng_rgo;', 'rtag0 <= eng_rgo;')):
                assert s.count(x) == 1, x; s = s.replace(x, y)
        open('%s/%s.%s.sv' % (OUT, tag, name), 'w').write(s.replace('`ifdef ALTERA_RESERVED_QIS', '`ifdef NEVER'))     # (DSP blocks: the source's own plain sums)
    put('old', subprocess.check_output(['git', '-C', ROOT, 'show', '%s:%s' % (OLD, f)], text=True)); put('new', open(ROOT + '/' + f).read())
    open('%s/%s.leave' % (OUT, tag), 'w').write(''.join(x + '\n' for x in leave.split()))
    if 'inv' in case:       # rtag and a unit's state never together, from reset
        s = open(ROOT + '/' + f).read(); i = s.rindex('endmodule')
        claim = 'rtag && (est == E_MRD || est == E_MWR)' if not define and case == 'dma-inv' else 'rtag && (est == E_MRD || est == E_MWR || est == E_SETUP)'
        open('%s/%s.sv' % (OUT, tag), 'w').write(s[:i] + '  (* keep *) wire eq_ok = !(%s);\n' % claim + s[i:])
        rc, log, err = yosys(tag, ['plugin -i slang', *read(top, par, '%s/%s.sv %s' % (OUT, tag, dep)), 'flatten', 'opt -full', 'memory -nomap', 'memory_map', 'opt -full', 'async2sync', 'setundef -undriven -anyseq', 'opt_clean',
                                   'sat -tempinduct -maxsteps 4 -seq 1 -set-at 1 rst 1 -prove eq_ok 1 -verify'])
        ok = 'Induction step proven: SUCCESS!' in log and not rc
        return (0, 'proven by induction') if ok else (1, 'not inductive') if 'proof failed' in log or 'model found: FAIL' in log else (None, 'rc %d %s' % (rc, err))
    cut = ['setattr -mod -set keep_hierarchy 1 ' + ' '.join('*%s*' % r for r in ram.split())] if ram else []
    def side(name, src, d): return read(top, par, '%s %s' % (src, dep), d) + cut + ['flatten', 'opt -full', 'memory -nomap', 'memory_map', 'opt -full', 'async2sync', 'dffunmap', 'opt_clean -purge', 'expose -evert-dff t:$*ff*',
                                    *(['blackbox ' + ' '.join('*%s*' % r for r in ram.split()), 'expose -evert t:*%s*' % 0] if 0 else []), 'opt -full', 'rename %s %s' % (top, name), 'design -stash ' + name]
    y = ['plugin -i slang'] + side('gold', '%s/%s.old.sv' % (OUT, tag), '') + side('gate', '%s/%s.new.sv' % (OUT, tag), define) + ['design -copy-from gold -as gold gold', 'design -copy-from gate -as gate gate', 'equiv_make -blacklist %s/%s.leave gold gate eq' % (OUT, tag),
         'hierarchy -top eq', 'opt_clean', 'equiv_struct', 'equiv_simple', 'equiv_induct -seq 1', 'equiv_status']      # (equiv_induct: a register with constant bits stays a register)
    rc, log, err = yosys(tag, y); m = re.findall(r'Of those cells (\d+) are proven and (\d+) are unproven', log)
    if rc or not m: return None, 'rc %d %s' % (rc, err)
    left = sorted(set(re.sub(r'_gold$', '', x) for x in re.findall(r'Unproven \$equiv \S+: \\?(\S+)', log)))
    if CASES[case][2] and CASES[case][2] not in left: return 0, 'not seen in %s: %s' % (CASES[case][2], ' '.join(left[:14]))
    return int(m[-1][1]), '%s proven, %s unproven %s' % (m[-1][0], m[-1][1], ' '.join(left[:14]))

def main():
    os.makedirs(OUT, exist_ok=True); bad = 0
    for p in {p for b in B.values() for p in b[2].split()}: open('%s/%s' % (OUT, os.path.basename(p)), 'w').write(open('%s/%s' % (ROOT, p)).read().replace('`ifdef ALTERA_RESERVED_QIS', '`ifdef NEVER'))
    for case in sys.argv[1:] or list(CASES):
        r = run(case); ok = r[0] is not None and (r[0] > 0) == bool(CASES[case][2]); bad |= not ok; print('%-12s %-4s %s' % (case, 'ok' if ok else 'FAIL', r[1]), flush=True)
    print('FAIL' if bad else 'PASS'); return bad
if __name__ == '__main__': sys.exit(main())
