#!/usr/bin/env python3
"""sim/ds/room2_eq.py [CASE...]: the logic cuts of docs/results/room-mlab2-20261230, each block of this tree against the same block of OLD (env, the source before), at the card's
parameters, by Yosys, unbounded: every register's next value and every output, compared by name, from any state (equiv_simple: all registers and inputs free, the same in both).

  front      gpu3d_gxfront: CycleCount, the polygon's time, the FIFO's level, the stack pointer, the full test. From any state with the FIFO's level at most 256 and a head entry
             whose mark for 8 more cycles stands beside index 0, 5 or 14 only
  front-f    ... that the level stays at most 256, by induction from reset
  front-hd   ... that every entry written keeps the rule for the mark, from any state
  fin        gpu3d_gxfin: the viewport's width
  mem9       arm9_mem: its two counts of the clocks the DS would still need; the caches and tightly coupled memories left out, their ports compared (bug-mem9-tag
             and -itcm: a planted bug that only a memory's write port shows)
  host, hold nds_apf_host, nds_fetch_hold: "a count + 1 is the length" without the adder
  p7         nds_arm7_port without the copies of the missed load's address (LDH) and of others' write (IVH), against P7OLD (the store buffer's own proof: room2_sb.py), from any state in
             which the copies are what they are copies of. The caches, tag stores and the fetch lines' words left out. Three claims carry that:
  p7-arb     nds_fr_arb: inv_addr stands in the clock after inv, by induction
  p7-dm      the port before: while d_addr and WRAMCNT stand, the kept address is the last request's and fd_mm is fd_dm, by induction
  p7-core    arm7_ds: a refused load's address, byte enables and direction stand until it is answered, and every fetch asked meanwhile is asked with it, by induction
             (that such a load is not answered before its fill starts: a check in the source, on in every simulation)
  bug-*      the source's planted bugs, which must leave points unproven, or a claim made too strong, which must not be provable

The memories are registers here, each bit compared as the others."""
import os, re, subprocess, sys
ROOT = os.path.abspath(os.path.dirname(os.path.abspath(__file__)) + '/../..')
OUT = ROOT + '/build/room2_eq'; OLD = os.environ.get('OLD', '882c12b4e5cc0c2d58bbf826db356ce03d370729')
YOSYS = os.environ.get('YOSYS', os.path.expanduser('~/Git/openfpga-PlayStation/build/tools/oss-cad-suite/bin/yosys'))
P7OLD = os.environ.get('P7OLD', '089e3c494'); NEW = os.environ.get('NEW')      # (NEW: the block of that commit, not of this tree)
NQ = '!(%s[10:8] == 3\'d0 && %s[0] && %s[3]) || %s[18:15] == 4\'d0 || %s[18:15] == 4\'d5 || %s[18:15] == 4\'d14'
B = {   # top, file, other sources, the card's parameters, memories, names left out, what the states are held to (text put in for text, in both sources)
    'front': ('gpu3d_gxfront', 'rtl/gpu3d/gpu3d_gxfront.sv', 'rtl/gpu3d/gpu3d_pkg.sv rtl/gpu3d/gpu3d_gxu_pkg.sv rtl/gpu3d/gpu3d_ram.sv',
              'GAT_FE=0 CHEAP=1 DSCOST=1 BOXO=1 PTM=1 CM3=1 PRE=1 SRCH1=1 SPILL=0 SP_AW=16 SP_ON=512 GATH16=1 SP_LEAN=1 EAW=10', 'gpu3d_ram gpu3d_lram', 'x_num sh_num s_next s_ex s_add s_pre s_fin s0',
              [('    logic [8:0]  f;                    // CmdFIFO level', "    logic [8:0]  f_0; wire [8:0] f = f_0 > 9'd256 ? 9'd256 : f_0;", 1), ("oc_skip <= 2'd0; f <= 9'd0;", "oc_skip <= 2'd0; f_0 <= 9'd0;", 1),
               ('            f <= cn.f;', '            f_0 <= cn.f;', 1), ('        logic [19:0] nq;', "        logic [19:0] nq_0; wire [19:0] nq = %s ? nq_0 : 20'd0;" % ('(' + NQ % (('nq_0',) * 6) + ')'), 1),
               ('.raddr(mx_n[8:0]), .rdata(nq));', '.raddr(mx_n[8:0]), .rdata(nq_0));', 1)]),
    'fin': ('gpu3d_gxfin', 'rtl/gpu3d/gpu3d_gxfin.sv', 'rtl/gpu3d/gpu3d_pkg.sv rtl/gpu3d/gpu3d_gxu_pkg.sv rtl/gpu3d/gpu3d_ram.sv',
            'A_LA=369 A_LN=230 A_CS=237 A_FATTR=221 A_VP=359 A_TEXPAL=214 A_FACING=234 A_CATTR=211 A_TEXP=212 A_TRT=226 A_TRA=227 A_KEY=96 A_VNIP=216 FDIV=1 TSP=1 DV0=1 TRAC=1 VPR=1 TRTT=1 FACI=1 BGF=1 HLD2=1', '', '', []),
    'mem9': ('arm9_mem', 'rtl/arm/arm9_mem.sv', '--blackboxed-module arm9_ram --blackboxed-module arm9_itag3 rtl/arm/arm_pkg.sv ~rtl/arm/arm9_ram.sv',
             'RESET_CTRL=120 WAYS=4 IWAYS=4 BURST=1 SLOW=1 A9C_RETURN=1 EVB=1 EVBW=0 EARLYD=1 XD=0 XI=0 I_HINT=1 OPT=1711268835 RDP=7 PACE=15 VPC=3 DS5=1 VPA=1 VDW=1 FWE=1 SNH=1 IFW=1 CMOK=1 REQ1=1 RBS=1 TMX=1 RMK=1 SBF=1 FTG=1 WCB=1 STF=1 DOK=1 N8R=1 RG2=1 DE3=1 WBB=1 WB10=1 RRG=1 ITAG_ECLK=1', '', '', []),
    'p7': ('nds_arm7_port', 'rtl/ds/nds_arm7_port.sv', '--blackboxed-module nds_tdp40 --blackboxed-module nds_lcache --blackboxed-module nds_sdp_ram --blackboxed-module gpu2d_mlab '
           '--blackboxed-module gpu3d_ram ~rtl/ds/nds_lcache.sv ~rtl/ds/nds_ram.sv ~rtl/gpu2d/gpu2d_ram.sv ~rtl/gpu3d/gpu3d_ram.sv',
           'IL=9 DL=7 BOOT_FAB=1 TAG_WLATE=1 TPUMP=1 IW=4 XB=1 ER=1 XH=1 ERD=1 DW=2 DPK=1 ITD=1 PH0=1 TDROP=1 LDH=1 SF_M10K=2 SB=2 CL=3', '', '',
           [('.inv_idx(ckd_a[DL+3:4]), .inv_tag({2{1\'b1, ckd_a[17:DL+4]}})', '.inv_idx(ckd_v ? ckd_a[DL+3:4] : \'0), .inv_tag({2{1\'b1, ckd_v ? ckd_a[17:DL+4] : \'0}})', 1),   # (read with ckd_v only: dc_inv)
            ('    input  logic [31:0] wr_addr\n);', '    input  logic [31:0] wr_addr, input logic [49:0] eq_fr\n);', 1),     # (free: what the copies hold while nothing may read them)
            ('    logic [17:4]  dm_a;', "    wire [17:4] dm_a = dm_v ? da_xa[17:4] : {1'b0, eq_fr[12:0]};", 1, 'old'), ('    logic [1:0]   dm_w; ', "    wire [1:0] dm_w = dm_v ? da_xa[3:2] : eq_fr[15:14]; ", 1, 'old'),
            ('fd_im, fd_dm, fd_mm;', "fd_im, fd_dm; wire fd_mm = dm_v && fd_v ? fd_dm : eq_fr[16];", 1, 'old'), ('dm_a <= da_xa[17:4]; dm_w <= da_xa[3:2];', '', 1, 'old'),
            ('        fd_mm <= !fl_i && (dm_set ? dx_fl : fl_a == dm_a);', '', 1, 'old'),
            ('cki_a, ckd_a, ck_ha, cki_ra;', "cki_a, cki_ra; wire [17:4] ckd_a = ckd_v ? inv_addr[17:4] : eq_fr[33:20], ck_ha = ck_h ? inv_addr[17:4] : eq_fr[47:34];", 1, 'old'),
            ('cki_w, ck_hw; ', 'cki_w; wire [3:2] ck_hw = ck_h ? inv_addr[3:2] : eq_fr[49:48]; ', 1, 'old'), ('if (su_v && inv) begin ck_ha <= inv_addr[17:4]; ck_hw <= inv_addr[3:2]; end', '', 1, 'old'),
            (' ckd_a <= inv_addr[17:4];', '', 1, 'old')]),
    'host': ('nds_apf_host', 'rtl/pocket/nds_apf_host.sv', 'rtl/pocket/nds_sig.sv', 'FC_RAM=1 LOG_POS=4 LOG_BYTES=16 MS_CLOCKS=74250 PASS_A=0 SAVE_FLUSH=1 GBA_ID=13 SV_DRY=1 LINK_FIX=32639', '', '', []),
    'hold': ('nds_fetch_hold', 'rtl/pocket/nds_fetch_hold.sv', 'rtl/pocket/nds_cdc.sv', 'FIX=7 SQ=1', '', '', []),
    'arb': ('nds_fr_arb', 'rtl/ds/nds_fr_arb.sv', '', 'HS=1 SNP=1', '', '', []),
    'core7': ('arm7_ds', 'rtl/arm/arm7_ds.sv', 'rtl/arm/arm_pkg.sv rtl/arm/arm_thumb.sv rtl/arm/arm_mul.sv', 'RHW=1', '', '', []),
}
MORE = {'p7': 'IVH=1'}                      # the new side's further parameters
FW = '{wd_np7, wd.k[3:0], wd.flush, wd.pushpop, wd.ntest, wd.stk, wd.mmode, wd.hp}'
CLAIMS = {   # case: block, planted bug, the claim, how many steps of induction (0: from any state, no history)
    'front-f': ('front', '', "f <= 9'd256", 1), 'front-hd': ('front', '', NQ % (('eq_w',) * 6), 0),
    'bug-front-f': ('front', '', "f <= 9'd255", 1), 'bug-front-hd': ('front', '', (NQ % (('eq_w',) * 6)).replace(" || eq_w[18:15] == 4'd14", ''), 0)}
# text put in before a claim's module ends: what the claim speaks of
H7 = ("  reg eq_q = 0, eq_l = 0, eq_p = 0, eq_r = 1; reg [31:0] eq_a = 0; reg [3:0] eq_b = 0; wire eq_w = eq_q ? eq_l : eq_p;\n"
               "  always @(posedge clk) begin eq_r <= rst; eq_q <= d_req && !rst; eq_l <= d_req && !d_we && !rst; eq_p <= !rst && eq_w && !(eq_q && d_ok); eq_a <= d_addr; eq_b <= d_be; end")
HIST = {
    'p7-arb': "  reg eq_i = 0; reg [17:2] eq_a = 0; always @(posedge clk) begin eq_i <= inv; eq_a <= inv_addr; end",
    'p7-dm': "  reg [31:0] eq_a = 0; reg [1:0] eq_w = 0; reg eq_k = 0; wire eq_s = d_addr == eq_a && wramcnt == eq_w; wire [17:0] eq_x = xa_of(eq_a, eq_w);\n"
             "  always @(posedge clk) begin eq_a <= d_addr; eq_w <= wramcnt; eq_k <= eq_s && (dm_v ? eq_k : 1'b1); end",
    'p7-core': H7, 'bug-p7-core': H7}
CORE7 = "(!haltst || eq_r || e_v && e_ldst && d_we) && (!eq_r || !e_v && !eq_q && !eq_p) && (!(halted && e_v && e_ldst) || d_we) && (!eq_l || ph) && (!x || !e_v) && (!eq_w || e_v && es == ES_MEM && !halted && !haltst && !x && !d_we && d_addr == eq_a && d_be == eq_b && (!i_req || d_req) && (eq_q || !ph))"
CLAIMS.update({
    'p7-arb': ('arb', '', "(!inv || own == O_NONE) && (!eq_i || inv_addr == eq_a)", 1),
    'p7-dm': ('p7', '', "da_xr[17:14] == eq_x[17:14] && (!(dm_v && eq_k && eq_s) || dm_a == da_xa[17:4] && dm_w == da_xa[3:2] && (!fd_v || fd_mm == fd_dm))", 1),
    'p7-core': ('core7', '', CORE7, 1), 'bug-p7-core': ('core7', 'A7_HOLD_MUT', CORE7, 1)})
CLAIM_OLD = {'p7-dm': P7OLD}                # claims on the source before
CASES = {   # block, planted bug, a name that must show it
    'host': ('host', '', ''), 'bug-host': ('host', 'APF_WNEXT_MUT', 'last'), 'hold': ('hold', '', ''), 'bug-hold': ('hold', 'FHOLD_PAGE_MUT', 'last'),
    'p7': ('p7', '', ''), 'bug-p7-dm': ('p7', 'A7P_LDHM_MUT', 'fl_a'), 'bug-p7-iv': ('p7', 'A7P_IVH_MUT', 'ckd_a'),
    'mem9': ('mem9', '', ''), 'bug-mem9-pc': ('mem9', 'ARM9M_PSO_MUT', 'pc'), 'bug-mem9-pcl': ('mem9', 'ARM9M_PCL_MUT', 'pc'), 'bug-mem9-vq': ('mem9', 'ARM9M_VCI_MUT', 'g_vp.vx'), 'bug-mem9-tag': ('mem9', 'ARM9_TAGDC_MUT', 'dt_ad'), 'bug-mem9-itcm': ('mem9', 'ARM9M_XWI_MUT', 'xw_itcm'),
    'fin': ('fin', '', ''), 'bug-fin': ('fin', 'GXFIN_VPR_MUT', 'vr_w'), 'front': ('front', '', ''), 'bug-front-full': ('front', 'GXFRONT_FULL_MUT', 'e_full'), 'bug-front-k8': ('front', 'GXFRONT_K8_MUT', 'pt_dn'), 'bug-front-cin': ('front', 'GXFRONT_CIN_MUT', 'tm'),
    'bug-front-psp': ('front', 'GXFRONT_PSP_MUT', 'psp'), 'bug-front-room': ('front', 'GXFRONT_ROOM_MUT', 'cn_1')}

def yosys(tag, lines):
    open('%s/%s.ys' % (OUT, tag), 'w').write('\n'.join(lines) + '\n'); log = '%s/%s.log' % (OUT, tag)
    if os.path.exists(log): os.remove(log)
    r = subprocess.run(['timeout', os.environ.get('LIMIT', '3600'), YOSYS, '-q', '-l', log, '%s/%s.ys' % (OUT, tag)], stdout=open('%s/%s.out' % (OUT, tag), 'w'), stderr=subprocess.STDOUT, cwd=ROOT)
    text = open(log, errors='replace').read() if os.path.exists(log) else ''
    return r.returncode, text, ' '.join(re.findall(r'(?:ERROR|error:).*', text + open('%s/%s.out' % (OUT, tag)).read())[:2])[:400]

def read(top, par, files, define=''):
    return ['read_slang -DSYNTHESIS -DALTERA_RESERVED_QIS %s --top %s --allow-use-before-declare %s %s' % ('-D' + define if define else '', top, ' '.join('-G ' + p for p in par.split()), files),
            'hierarchy -top ' + top, 'proc', 'delete */t:$print */t:$check']

def source(name, tag, s, held):
    for x, y, n, *only in held:
        if only and only[0] != name: continue
        assert s.count(x) == n, (name, s.count(x), x); s = s.replace(x, y)
    open('%s/%s.%s.sv' % (OUT, tag, name), 'w').write(s.replace('`ifdef ALTERA_RESERVED_QIS', '`ifdef NEVER')); return '%s/%s.%s.sv' % (OUT, tag, name)     # (DSP blocks: the source's own plain sums)

def deps(tag, dep):      # (~FILE: with its simulation half, the vendor's memory block left out)
    out = []
    for f in dep.split():
        if f[0] == '~':
            g = '%s/%s.%s' % (OUT, tag, os.path.basename(f)); open(g, 'w').write(open(ROOT + '/' + f[1:]).read().replace('`ifdef ALTERA_RESERVED_QIS', '`ifdef NEVER')); f = g
        out.append(f)
    return ' '.join(out)

def claim(case):
    b, define, what, k = CLAIMS[case]; top, f, dep, par, ram, _, held = B[b]; s = open(ROOT + '/' + f).read() if case not in CLAIM_OLD else subprocess.check_output(['git', '-C', ROOT, 'show', '%s:%s' % (CLAIM_OLD[case], f)], text=True); m = re.search(r'\nmodule %s\b' % top, s).end(); i = s.index('\nendmodule', m)
    s = s[:i] + '\n' + HIST.get(case, '  wire [19:0] eq_w = %s;' % FW if 'eq_w' in what else '') + '\n  (* keep *) wire eq_ok = %s;' % what + s[i:]
    src = source('claim', case, s, held if k == 0 else []); dep = deps(case, dep)
    y = ['plugin -i slang', *read(top, par, '%s %s' % (src, dep), define)] + (['setattr -mod -set keep_hierarchy 1 ' + ' '.join('*%s*' % r for r in ram.split())] if ram else [])
    y += ['flatten', 'opt -full', 'memory -nomap', 'memory_map', 'opt -full', 'async2sync', 'setundef -undriven -anyseq', 'opt_clean']
    y += [('sat %s-tempinduct ' % ('-ignore_unknown_cells ' if '--blackboxed-module' in dep else '')) + ('-maxsteps %d -seq 1 -set-at 1 rst 1 -prove eq_ok 1 -verify' % k if k else '-maxsteps 1 -prove eq_ok 1 -verify')]
    rc, log, err = yosys(case, y)
    if ('Induction step proven: SUCCESS!' in log or 'no model found: SUCCESS!' in log) and not rc: return 0, 'the claim is proven'
    return (1, 'the claim does not hold') if 'FAIL' in log or 'proof did fail' in log else (None, 'rc %d %s' % (rc, err))

def run(case):
    b, define, show = CASES[case]; top, f, dep, par, ram, leave, held = B[b]; dep = deps(case, dep); open('%s/%s.leave' % (OUT, case), 'w').write(''.join(x + '\n' for x in leave.split()))
    old = source('old', case, subprocess.check_output(['git', '-C', ROOT, 'show', '%s:%s' % (P7OLD if b == 'p7' else OLD, f)], text=True), held); new = source('new', case, subprocess.check_output(['git', '-C', ROOT, 'show', '%s:%s' % (NEW, f)], text=True) if NEW else open(ROOT + '/' + f).read(), held)
    cut = ['setattr -mod -set keep_hierarchy 1 ' + ' '.join('*%s*' % r for r in ram.split())] if ram else []
    skip = ' -ignore-unknown-cells' if '--blackboxed-module' in dep else ''            # (left out: what they give is free, one and the same where equiv_struct found all they take proven equal)
    def side(name, src, d): return read(top, par + (' ' + MORE.get(b, '') if name == 'gate' else ''), '%s %s' % (src, dep), d) + cut + ['flatten', 'opt -full', 'memory -nomap', 'memory_map', 'opt -full', 'async2sync', 'dffunmap', 'opt_clean -purge', 'expose -evert-dff t:$*ff*', 'opt -full',
                                                                              'rename %s %s' % (top, name), 'design -stash ' + name]
    y = ['plugin -i slang'] + side('gold', old, '') + side('gate', new, define) + ['design -copy-from gold -as gold gold', 'design -copy-from gate -as gate gate', 'equiv_make -blacklist %s/%s.leave gold gate eq' % (OUT, case),
         'hierarchy -top eq', 'opt_clean', 'equiv_struct', 'equiv_simple' + skip, 'equiv_induct -seq 1' + skip, 'equiv_status']      # (equiv_induct: a register with constant bits stays a register)
    rc, log, err = yosys(case, y); m = re.findall(r'Of those cells (\d+) are proven and (\d+) are unproven', log)
    if rc or not m: return None, 'rc %d %s' % (rc, err)
    left = sorted(set(re.sub(r'_gold$', '', x) for x in re.findall(r'Unproven \$equiv \S+: \\?(\S+)', log)))
    if show and not any(x == show or x.startswith(show + '.') or x.startswith(show + '[') for x in left): return 0, 'not seen in %s: %s' % (show, ' '.join(left[:14]))
    return int(m[-1][1]), '%s proven, %s unproven %s' % (m[-1][0], m[-1][1], ' '.join(left[:14]))

def main():
    os.makedirs(OUT, exist_ok=True); bad = 0
    for case in sys.argv[1:] or list(CASES) + list(CLAIMS):
        r = claim(case) if case in CLAIMS else run(case); ok = r[0] is not None and (r[0] > 0) == case.startswith('bug'); bad |= not ok
        print('%-16s %-4s %s' % (case, 'ok' if ok else 'FAIL', r[1]), flush=True)
    print('FAIL' if bad else 'PASS'); return bad
if __name__ == '__main__': sys.exit(main())
