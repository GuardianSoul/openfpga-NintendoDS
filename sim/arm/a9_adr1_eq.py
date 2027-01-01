#!/usr/bin/env python3
"""sim/arm/a9_adr1_eq.py [OLD_REF] [CASE...]: arm9_core's ADR1 against OLD_REF's core at NDSPlay093's parameters (Yosys, by induction, unbounded).

  off    ADR1 off: the old core, register by register and output by output
  core   ADR1 on, in a system. Two things differ inside, and both must stay without effect:
         - a uop that asks for nothing ("u") sends another address: a block transfer's first one, as its temporary base comes from the address
           adder (its select, eu.maddr, is what the base is), and an exception's in its place, which keeps the select. So in the next clock arm9_mem answers from another address (d_rdata, d_lw_*, d_ls_*,
           d_ok*, d_abort), and M's byte offset of a load (m_alo) and arm9_mem's W registers (d_wa) are that uop's until the next one is taken
         - while M's request goes out again, only the address bits that the RAMs read are M's
         The new core gets any value at all for those answers there; everything else must be equal, d_addr and d_be except in "u" and, but for
         the RAMs' bits 14:2, except where arm9_mem does not take them (stall)
  mem    arm9_mem against itself, given any address and any RAM answer in the clocks that "core" leaves out: all state and all outputs are
         equal but the answers of the clock after "u" and the W registers of "u" itself
  core and mem use the same "u", so together: nds behaves the same. What mem needs of the core (after "u" the W registers load again: M's uop
  waits for nothing) is proven in core with the rest (eq_i).
  bug-*  a planted bug in one of the two, which must leave points unproven
Logs and scripts: build/a9_adr1/. The ARM9's RAMs stay outside of arm9_mem (same inputs, any outputs)."""
import os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
OUT = ROOT + '/build/a9_adr1'
YOSYS = os.environ.get('YOSYS', os.path.expanduser('~/Git/openfpga-PlayStation/build/tools/oss-cad-suite/bin/yosys'))
CORE = ('BLK1=3 BB=1 MULH=1 REQ1=1 TMX=1 BLT=1 OHB=1 VIS=1 ROT=1 FLR=1 BAE=1 SPS=1 RSC=1 TLX=0 BRL=1 BTG=1 SLC=1 RF_STYLE="M10K_BMLAB"').split()
MEM = ('RESET_CTRL=120 WAYS=2 IWAYS=4 BURST=1 SLOW=1 A9C_RETURN=1 EVB=1 EVBW=0 EARLYD=1 XD=1 XI=1 I_HINT=1 OPT=1711268835 RDP=7 PACE=0 CMOK=1 REQ1=1 '
       'RBS=1 TMX=1 RMK=1 SBF=1 FTG=1 ITAG_ECLK=1 WCB=1 STF=1 DOK=1 N8R=1 RG2=1 DE3=1 WBB=1').split()
DEP = ('rtl/arm/arm_pkg.sv rtl/arm/arm_mul.sv rtl/arm/arm_thumb.sv rtl/arm/arm9_ram.sv rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv '
       'rtl/sys/sys_ram.sv rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv').split()
LEAVE = {
    'core': 'm_alo d_be d_addr load_word m_ldv lsrc_p lmode_p m_lsgn lw_it lw_dt lw_rs d_ok u'.split(),
    'mem': ('d_wa w_addr w_pg w_ra w_be dp_a d_rdata_h d_rdata_f wb_new g_de3.c g_de3.c_l g_de3.m_l g_de3.m_h g_de3.g_l g_de3.g_h hsv wd_thit wd_buf '
            'tm_il tm_ih rd_dtcm_r rb_hit ok_mm b_addr d_hs d_ls_dt d_ls_it d_lw_rs d_lw_it d_lw_dt wd_hit wd_cach sc_h rd_itcm rd_dtcm ok_t g_top.ok0 g_top.ok_0 g_top.ok_1 g_top.a g_top.x g_top.y g_top.a_hi g_top.x_hi g_top.x_lo g_top.y_hi g_top.y_lo sc_d sc_w g_de3.c_a u_dtag.a_d dts_ad dt_ad d_ok_t u_dtcm.a_addr xw_a w_rm w_region d_hum_hit dc_aa dt_aa dset dirt_wa dirt_rq dirt_h dirt_q dirt_we dway[0].u_d.a_addr dway[1].u_d.a_addr u_dtag.a_addr').split() + ['g_rg2.g_n[%d].pm' % q for q in range(8)]}
ANS = [('d_rdata', 32), ('d_lw_it', 32), ('d_lw_dt', 32), ('d_lw_rs', 32), ('d_ls_it', 1), ('d_ls_dt', 1), ('d_ok_e', 1), ('d_ok_t', 1), ('d_abort', 1)]


def sub(s, a, b, n=1):
    assert s.count(a) == n, (s.count(a), a)
    return s.replace(a, b)


def common(s):      # the simulation checks' $error, which the front end refuses, as $display
    return s.replace('$error(', '$display(').replace('$fatal(1, ', '$display(')


def end(s, text):
    i = s.rindex('\nendmodule')
    return s[:i] + '\n' + text + s[i:]


def core(s, new, masked):
    s = common(s)
    s, n = re.subn(r'`ifndef SYNTHESIS\n(  // simulation: b_v as E\'s.*?\n)`endif\n', r'\1', s, flags=re.S); assert n == 1      # (b_ev: fwd reads it)
    if not masked: return s
    # the answers and d_wa come in under another name; the new core gets any value for them where they must not matter
    head, body = s[:s.index('\n);')], s[s.index('\n);'):]
    head = sub(head, '  input  logic [31:0] d_rdata,\n', '')
    head, n = re.subn(r'  input  logic \[31:0\] d_lw_it, d_lw_dt, d_lw_rs,.*\n  input  logic        d_ls_it, d_ls_dt,\n  input  logic        d_ok,\n'
                      r'  input  logic        d_ok_e, d_ok_t,.*\n  input  logic        d_abort,\n',
                      '  input  logic [132:0] eq_ans_p, eq_rnd,\n  input  logic [31:0] eq_wa_p, eq_wa_r,\n', head); assert n == 1
    head, n = re.subn(r'  input  logic \[31:0\] d_wa,.*\n', '', head); assert n == 1
    # a reset takes two clocks or more (nds_top's cpu_rst9_q: the whole load of a game): in one of a single clock M would keep an old load's
    # select, and W would take the answer of the clock after "u", without a use for it
    head = sub(head, '  input  logic        rst,\n', '  input  logic        rst_p,\n')
    s = head + body
    s = sub(s, '  logic [1:0]  m_pct, m_msize, m_alo;', '  logic [1:0]  m_pct, m_msize; (* keep *) logic [1:0] m_alo;')      # (it keeps its name)
    names = ', '.join(a for a, w in ANS)
    s = end(s, '''  logic [31:0] d_rdata, d_lw_it, d_lw_dt, d_lw_rs; logic d_ls_it, d_ls_dt, d_ok_e, d_ok_t, d_abort;
  wire d_ok = d_ok_e || d_ok_t;
  logic rst_q; always_ff @(posedge clk) rst_q <= rst_p;
  wire rst = rst_p || rst_q;
  (* keep *) wire eq_v = (eu.taddr == TA_BLOCK || eu.exc && eu.taddr == TA_NONE) && eu.mem == MO_NONE;
  (* keep *) wire eq_u = eq_v && !m_rq;
  (* keep *) logic eq_g1, eq_g2;
  always_ff @(posedge clk) begin eq_g1 <= eq_u; if (!stall) eq_g2 <= eq_u; end        // (in reset, too: what they follow loads then)
  assign {%s} = %s;
  wire [31:0] d_wa = %s;
  (* keep *) wire [31:0] eq_a = {d_addr[31:15] & {17{!stall && !eq_u}}, d_addr[14:2] & {13{!eq_u}}, d_addr[1:0] & {2{!stall && !eq_u}}};
  (* keep *) wire [3:0] eq_be = d_be & {4{!stall && !eq_u}};
  (* keep *) wire [1:0] eq_ms = eu.maddr & {2{!eq_v}};
  (* keep *) logic eq_g4;                                        // m_alo is "u"'s: it holds in reset, where M is empty
  always_ff @(posedge clk) if (!rst && !stall) eq_g4 <= eq_u;
  (* keep *) wire [1:0] eq_al = m_alo & {2{!eq_g4}};
  (* keep *) wire eq_i = %s;
  (* keep *) wire eq_j = %s;
  (* keep *) wire eq_k = %s;
  (* keep *) wire eq_l = %s;
  (* keep *) wire eq_n = %s;                                     // (the decode's three selects: the fourth value never occurs)
  (* keep *) wire eq_o = %s;
''' % (names, 'eq_g1 ? eq_rnd : eq_ans_p' if new else 'eq_ans_p', 'eq_g2 ? eq_wa_r : eq_wa_p' if new else 'eq_wa_p',
       "eu.taddr != TA_BLOCK || (eu.maddr == (eu.blk_u ? MA_A : MA_SUM) && eu.blk_u == (eu.alu != AL_SUB) && a_imm && eu.imm[1:0] == 2'b00)" if new else "1'b1",
       '!(eq_g2 && stall)' if new else "1'b1", '!m_rq || stall' if new else "1'b1", '!(eq_u && (d_req || cp_req))' if new else "1'b1", "eu.maddr != 2'd3" if new else "1'b1", '!(eq_g4 && m_ld)' if new else "1'b1"))
    return s


def mem(s, new):
    s = common(s)
    s = end(s, 'generate for (genvar q = 0; q < 8; q++) begin : eqm (* keep *) wire [71:0] m = wb_m[q]; end endgenerate')      # (the write buffer's entries, to pair)
    s = sub(s, '\n  logic [2:0]  wb_rp, wb_wp;', '\n  (* keep *) logic [2:0]  wb_rp, wb_wp;')
    s = sub(s, '  input  logic [3:0]  d_be,\n  input  logic [31:0] d_addr,\n',
            '  input  logic [3:0]  eq_be_p, eq_be_r,\n  input  logic [31:0] eq_a_p, eq_a_r,\n  input  logic eq_u_p, eq_ld_p,\n  input  logic [255:0] eq_ram,\n')
    s, n = re.subn(r'  input  logic        d_ld, .*\n', '', s); assert n == 1
    any_a = '{eq_u || !d_ld ? eq_a_r[31:15] : eq_a_p[31:15], eq_u ? eq_a_r[14:2] : eq_a_p[14:2], eq_u || !d_ld ? eq_a_r[1:0] : eq_a_p[1:0]}'
    s = end(s, '''  (* keep *) wire eq_u = eq_u_p && !d_req && !cp_req;
  (* keep *) logic eq_g1, eq_g2;
  wire d_ld = eq_ld_p || eq_g2;
  always_ff @(posedge clk) begin eq_g1 <= eq_u; if (d_ld) eq_g2 <= eq_u; end        // (in reset, too: the W registers load then)
  wire [31:0] d_addr = %s;
  wire [3:0] d_be = %s;
  (* keep *) wire [133:0] eq_ans = {d_rdata_f, d_lw_it, d_lw_dt, d_lw_rs, d_ls_it, d_ls_dt, d_ok, d_ok_e, d_ok_t, d_abort} & {134{!eq_g1}};
  (* keep *) wire [77:0] eq_w = {w_addr, w_pg, w_ra, w_be} & {78{!eq_g2}};
  (* keep *) logic eq_g3;                                        // the miss register took W's address of "u" (it loads whenever no miss waits)
  always_ff @(posedge clk) if (!rst && !dp_v) eq_g3 <= eq_g2;     // (as dp_a loads)
  (* keep *) wire [31:0] eq_dp = dp_a & {32{!eq_g3}};
  (* keep *) wire eq_i = %s;
  (* keep *) wire eq_l = %s;                                     // the states that use the miss register's address: a miss waits, or a burst goes on
  (* keep *) wire [31:0] eq_ba = b_addr & {32{!eq_g3}};
  (* keep *) wire [$bits(dts_ad)-1:0] eq_td = dts_ad & {$bits(dts_ad){dt_we != '0}};
  (* keep *) wire [11:0] eq_ta = xw_a[13:2] & {12{dtcm_we != '0}};
  // port A of the D cache: the miss's address in these states, else a store's (only where it writes)
  wire eq_pa = st inside {S_TAG, S_EVRD, S_EVRD2, S_EVWR, S_FILL, S_TAGW};
  (* keep *) wire [$bits(dc_aa)-1:0] eq_dca = dc_aa & {$bits(dc_aa){eq_pa || dc_we[0] != 4'h0 || dc_we[1] != 4'h0}};
  (* keep *) wire [$bits(dt_aa)-1:0] eq_dta = dt_aa & {$bits(dt_aa){eq_pa || dt_we != '0}};
  (* keep *) wire [$bits(dirt_wa)-1:0] eq_dwa = dirt_wa & {$bits(dirt_wa){dirt_en && dirt_we != '0}};
  (* keep *) wire [$bits(dirt_we)-1:0] eq_dwe = dirt_we & {$bits(dirt_we){dirt_en}};
  (* keep *) logic eq_pr;                                        // what port A reads out now was read at the miss's address
  always_ff @(posedge clk) eq_pr <= eq_pa;
  (* keep *) wire [$bits(dirt_rq)-1:0] eq_dr = dirt_rq & {$bits(dirt_rq){eq_pr}};
  (* keep *) wire eq_m = %s;                                     // nobody takes port A's data at another time
''' % (any_a if new else 'eq_a_p', 'eq_u || !d_ld ? eq_be_r : eq_be_p' if new else 'eq_be_p', '!(eq_g3 && dp_v) && !(eq_g2 && (w_req || w_cp))' if new else "1'b1",
       "!(rd_sq && rd_blk) && (st == S_RD1 ? (k == 3'd0 ? dp_v && !(rd_sq && dp_a[4:2] == 3'd7)"
       " : rd_m && !(rd_sq && (rbuf_a[4:2] == 3'd7 || {1'b0, rbuf_a[4:2]} + 4'd1 < {1'b0, k})))"
       " : dp_v || !(st inside {S_TAG, S_FILL, S_TAGW, S_EVRD, S_EVRD2, S_EVWR, S_INV}))"
       " && !(stf && st != S_FILL)" if new else "1'b1",
       "eq_pr || !(((st == S_TAG || st == S_EVRD) && k != 3'd0) || st == S_EVRD2 || st == S_EVWR)" if new else "1'b1"))
    if new:
        s = sub(s, '.b_q(itcm_bq)', '.b_q(eq_it)'); s = sub(s, '.b_q(dtcm_bq)', '.b_q(eq_dt)')
        s = sub(s, '.b_q(dc_bq[gw])', '.b_q(eq_dc[gw])'); s = sub(s, '.b_q(dts_bq)', '.b_q(eq_ts)')
        s = end(s, '''  wire [31:0] eq_it, eq_dt; wire [31:0] eq_dc [0:WAYS-1]; wire [$bits(dts_bq)-1:0] eq_ts;
  assign itcm_bq = eq_g1 ? eq_ram[31:0] : eq_it; assign dtcm_bq = eq_g1 ? eq_ram[63:32] : eq_dt;
  generate for (genvar q = 0; q < WAYS; q++) begin : eqd assign dc_bq[q] = eq_g1 ? eq_ram[64 + 32*q +: 32] : eq_dc[q]; end endgenerate
  assign dts_bq = eq_g1 ? eq_ram[128 +: $bits(dts_bq)] : eq_ts;
''')
    return s


def maddr_bits(s, pkg):
    """positions of eu.maddr's bits in the packed uop"""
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
        if n == 'maddr': return pos, pos + 1
        pos += k


def run(tag, kind, gold, gate, extra=(), split=None):
    top = 'arm9_core' if kind != 'mem' else 'arm9_mem'
    open('%s/%s.gold.sv' % (OUT, tag), 'w').write(gold); open('%s/%s.gate.sv' % (OUT, tag), 'w').write(gate)
    par = ' '.join('-G ' + p for p in (CORE if top == 'arm9_core' else MEM))
    sl = 'read_slang -DSYNTHESIS --top %s --allow-use-before-declare %s' % (top, par)
    if kind == 'mem': sl += ' --blackboxed-module arm9_ram --blackboxed-module arm9_itag3'
    pre = 'hierarchy -top %s; proc; delete */t:$print */t:$check; flatten; opt -full; memory -nomap%s; memory_map; opt -full; async2sync; opt_clean -purge' % (top, ' -nordff' if kind == 'mem' else '')
    post = []
    if kind == 'mem':
        post = ['expose -evert t:*arm9_ram* t:*arm9_itag3*', 'expose w:eq_ans w:eq_w w:eq_dp w:eq_i w:eq_l w:eq_ba w:eq_td w:eq_ta w:eq_dca w:eq_dta w:eq_dwa w:eq_dwe w:eq_dr w:eq_m'] + ['delete -port %s/%s' % (top, p) for p in 'd_rdata_f d_lw_it d_lw_dt d_lw_rs d_ls_it d_ls_dt d_ok d_ok_e d_ok_t d_abort d_wa b_addr'.split()]
        post += ['delete -port %s/%s' % (top, p) for p in ('u_itcm.b_addr', 'u_dtcm.b_addr', 'dway[*].u_d.b_addr', 'u_dtag.b_addr', 'u_dtag.a_d', 'u_dtcm.a_addr', 'dway?0?.u_d.a_addr', 'dway?1?.u_d.a_addr', 'dway?0?.u_d.b_addr', 'dway?1?.u_d.b_addr', 'u_dtag.a_addr')] + ['opt_clean -purge']
    elif kind == 'core':
        post = ['expose w:eq_a w:eq_be w:eq_ms w:eq_al w:eq_i w:eq_j w:eq_k w:eq_l w:eq_n w:eq_o', 'delete -port %s/d_addr' % top, 'delete -port %s/d_be' % top]
    # not compared by name: the registers that are compared where they matter (eq_*), and wires in between that follow from them or from the answers
    # off and core with unknown values (the uop's don't-cares); mem with 0 and 1 only: there an unknown answer from outside would make the state unknown on both sides, and so what must be 1
    undef = '' if kind == 'mem' else ' -undef'
    leave = {'off': [], 'core': ['eu_%d_' % b for b in split or ()] + LEAVE['core'], 'mem': LEAVE['mem']}[kind]
    open('%s/%s.leave' % (OUT, tag), 'w').write('\n'.join(leave) + '\n')
    y = ['plugin -i slang', '%s %s %s/%s.gold.sv' % (sl, ' '.join(DEP), OUT, tag), pre] + post + ['rename %s gold' % top, 'design -stash gold',
         '%s %s %s %s/%s.gate.sv' % (sl, ' '.join(extra), ' '.join(DEP), OUT, tag), pre] + post + ['rename %s gate' % top] + (['splitnets -format __v gate/w:eu'] if kind == 'core' else []) + ['opt -full', 'opt_clean -purge', 'design -stash gate',
         'design -copy-from gold -as gold gold', 'design -copy-from gate -as gate gate'] + (['splitnets -format __v gold/w:eu'] if kind == 'core' else []) + [
         'equiv_make -blacklist %s/%s.leave gold gate eq' % (OUT, tag), 'hierarchy -top eq', 'opt_clean', 'equiv_struct', 'equiv_simple' + undef, 'equiv_struct', 'equiv_induct' + undef, 'equiv_status']
    open('%s/%s.ys' % (OUT, tag), 'w').write('\n'.join(y) + '\n')
    r = subprocess.run(['timeout', os.environ.get('LIMIT', '5400'), 'nice', '-n', '10', YOSYS, '-q', '-l', '%s/%s.log' % (OUT, tag), '%s/%s.ys' % (OUT, tag)],
                       stdout=open('%s/%s.out' % (OUT, tag), 'w'), stderr=subprocess.STDOUT, cwd=ROOT)
    log = open('%s/%s.log' % (OUT, tag), errors='replace').read() if os.path.exists('%s/%s.log' % (OUT, tag)) else ''
    m = re.findall(r'Of those cells (\d+) are proven and (\d+) are unproven', log)
    if r.returncode or not m: return None, 'rc %d %s' % (r.returncode, ' '.join(re.findall(r'ERROR.*', log + open('%s/%s.out' % (OUT, tag)).read())[:1]))
    left = sorted(set(re.sub(r'_gold$', '', x) for x in re.findall(r'Unproven \$equiv \S+: \\?(\S+)', log)))
    return int(m[-1][1]), '%s proven, %s unproven %s' % (m[-1][0], m[-1][1], ' '.join(left[:14]))


BUGS = {      # planted: (kind, text in the new file, what it becomes)
    'bug-inc': ('core', 'assign maddr = a_sum;', 'assign maddr = {a_sum[31:3], a_sum[2] ^ (m_rq && temp_inc), a_sum[1:0]};'),       # M's repeated request 4 too far, sometimes
    'bug-again': ('core', 'm_rq ? d_wa[14:2] : temp_base[14:2]', 'temp_base[14:2]'),                                               # E's temporary base goes out in place of M's address
    'bug-base': ('core', 'if (ADR1) u.maddr = ins[23] ? MA_A : MA_SUM;', 'if (ADR1) u.maddr = MA_SUM;'),                           # an LDMIA's first address takes the offset
    'bug-ghost': ('core', "assign d_ld     = !stall;", "assign d_ld     = !stall && !(m_v && m_alo == 2'd3);"),                    # what M's byte offset is after "u" gets out
    'bug-mem': ('mem', '    w_req   <= d_req;', '    w_req   <= d_req || (d_ld && d_addr[31:28] == 4\'hF);'),                      # an address without a request asks
}


def main():
    args = sys.argv[1:]
    old = args.pop(0) if args and args[0] not in ('off', 'core', 'mem') and not args[0].startswith('bug-') else '99d042b3a'
    os.makedirs(OUT, exist_ok=True); bad = 0
    show = lambda f, ref=None: subprocess.run(['git', '-C', ROOT, 'show', ref + ':' + f], capture_output=True, text=True, check=True).stdout if ref else open(ROOT + '/' + f).read()
    c_old, c_new, m_new = show('rtl/arm/arm9_core.sv', old), show('rtl/arm/arm9_core.sv'), show('rtl/arm/arm9_mem.sv')
    if show('rtl/arm/arm9_mem.sv', old) != m_new: print('note: arm9_mem differs from %s\'s; "mem" is about this tree\'s' % old)
    split = maddr_bits(c_new, show('rtl/arm/arm_pkg.sv'))
    for case in args or ['off', 'core', 'mem'] + list(BUGS):
        want = 0
        if case == 'off': r = run(case, 'off', core(c_old, 0, 0), core(c_new, 1, 0))
        elif case == 'core': r = run(case, 'core', core(c_old, 0, 1), core(c_new, 1, 1), ['-G ADR1=1'], split)
        elif case == 'mem': r = run(case, 'mem', mem(m_new, 0), mem(m_new, 1))
        else:
            kind, a, b = BUGS[case]; want = 1
            if kind == 'core': r = run(case, 'core', core(c_old, 0, 1), core(sub(c_new, a, b), 1, 1), ['-G ADR1=1'], split)
            else: r = run(case, 'mem', mem(m_new, 0), mem(sub(m_new, a, b), 1))
        ok = r[0] is not None and (r[0] > 0) == bool(want); bad |= not ok
        print('%-10s %-4s %s' % (case, 'ok' if ok else 'FAIL', r[1]), flush=True)
    print('FAIL' if bad else 'PASS'); return bad


if __name__ == '__main__': sys.exit(main())
