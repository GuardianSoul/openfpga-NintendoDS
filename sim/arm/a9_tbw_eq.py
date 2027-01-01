#!/usr/bin/env python3
"""sim/arm/a9_tbw_eq.py [CASE...]: arm9_core's TBW and KIM (A9_CUT 256, 512) at the card's parameters, for every state that can be reached from any state before the reset (ABC's pdr,
unbounded). arm9_core with arm9_mem's W address register (w_addr: it takes d_addr where d_ld is up) and, beside it, the running address as the core without TBW keeps it (o_tb), and the
address that core sends (o_addr). The register file's answers, the products and all pins may be anything. k_e: "W's address is that running address", followed from uop to uop.
Never, in any clock:
  bad_e   k_e says so and the two registers differ (32 bits against 32; by plain induction)
  bad_a   a request at the running address without k_e or with another + 4, or M's request again with another address in W
  bad_c   such a request in a transfer whose uop before did not pass its condition (o_tb was not loaded then)
  bad_s   a stall while W holds an address that is not the old core's (that of a clock without a request; W loads again right behind it, so nobody uses it)
  bad_l   a load in M that executes, its byte offset from such a clock
  bad_r   the running address steps in a clock without a request
  bad_k   KIM: the constant's register is not the immediate where the immediate is read (a_imm, a branch's target)
  bad_b   KIM: a uop with an immediate target makes something of port B, whose constant is now that target (a result but the link, flags, an address, a product, the PSR)
In a clock without a request the address may differ: that arm9_mem then behaves the same whatever it is, is the case "mem" of a9_adr1_eq.py (eq_u: any clock without one).
  both               all proven
  bug-*              a planted bug (`ifdef in the source): a counterexample
Logs: build/a9_tbw/."""
import os, re, subprocess, sys, time

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
OUT = ROOT + '/build/a9_tbw'
BIN = os.path.expanduser('~/Git/openfpga-PlayStation/build/tools/oss-cad-suite/bin')
DEP = ('rtl/arm/arm_pkg.sv rtl/arm/arm_mul.sv rtl/arm/arm_thumb.sv rtl/arm/arm9_ram.sv rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv '
       'rtl/sys/sys_ram.sv rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv').split()
CASES = {'both': ([], 0), 'bug-step': (['ARM9_TBW_MUT'], 1), 'bug-wb': (['ARM9_TBW2_MUT'], 1), 'bug-imm': (['ARM9_KIM_MUT'], 1)}


def params():
    """arm9_core's parameters as arm_cpu sets them from the card's (core_top_ds)"""
    top = open(ROOT + '/rtl/pocket/core_top_ds.sv').read(); cpu = open(ROOT + '/rtl/arm/arm_cpu.sv').read()
    v = {'A9_CORE': 1, 'A9_CUT': 1023, 'A9_RF': '"M10K_BMLAB"'}
    for n, k in (('CPU_TM', 'CPU_TM'), ('A9_RDP', 'ARM9_RDP')): v[k] = int(re.search(r'parameter integer %s = (\d+)' % n, top)[1])
    i = cpu.index('  arm9_core #(') + 14; s = cpu[i:cpu.index(') u_core9', i)]; r = {}
    for m in re.finditer(r'\.(\w+)\(((?:[^()]|\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\))*)\)', s):
        e = m[2].replace('&&', ' and ').replace('||', ' or '); r[m[1]] = eval(e, {}, v)
    return {k: x if isinstance(x, str) else int(x) for k, x in r.items()}


def source():
    s = open(ROOT + '/rtl/arm/arm9_core.sv').read().replace('$error(', '$display(').replace('$fatal(1, ', '$display(')
    s, n = re.subn(r'`ifndef SYNTHESIS\n(  // simulation: b_v as E\'s.*?\n)`endif\n', r'\1', s, flags=re.S); assert n == 1
    h, b = s[:s.index('\n);')], s[s.index('\n);'):]
    h, n = re.subn(r'  input  logic \[31:0\] d_wa,.*\n', '', h); assert n == 1
    h, n = re.subn(r'  input  logic        rst,\n', '  input  logic        rst_p,\n  output logic        bad_a, bad_b, bad_c, bad_e, bad_k, bad_l, bad_r, bad_s,\n', h); assert n == 1
    s = h + b; i = s.rindex('\nendmodule')
    return s[:i] + '''
  // ---- the proof's part
  logic [1:0] k_rst = 2'd0; logic rst_q;                            // two clocks of reset first; and never one of a single clock (nds_top's cpu_rst9_q)
  always_ff @(posedge clk) begin rst_q <= rst_p; if (k_rst != 2'd3) k_rst <= k_rst + 2'd1; end
  wire rst = rst_p || rst_q || k_rst != 2'd3;
  logic [31:0] d_wa, o_wa, o_tb;                                    // arm9_mem's W address; the same and temp_base as without TBW
  wire [31:0] o_addr = m_rq ? {o_tb[31:15], o_wa[14:2], o_tb[1:0]} : a_on ? a_sum : eu.maddr == MA_TADDR ? o_tb + {29'd0, temp_inc, 2'b00} : e_a;
  always_ff @(posedge clk) begin
    if (d_ld) begin d_wa <= d_addr; o_wa <= o_addr; end
    if (!rst && e_live && (eu.taddr == TA_NEXT || eu.taddr == TA_BLOCK || eu.taddr == TA_ADDR)) o_tb <= o_addr;
  end
  wire k_req = d_req || cp_req;
  // (for looking at a counterexample: yosys sat -show x_...)
  (* keep *) wire x_val = eu.valid, x_bimm = eu.b_imm, x_bpc = eu.b_pc, x_wen = eu.wen, x_exec = e_exec, x_pass = e_pass, x_last = eu.last, x_exc = eu.exc, u_bpc = u.b_pc, u_bimm = u.b_imm;
  (* keep *) wire [31:0] x_da = d_addr, x_oa = o_addr; (* keep *) wire x_dl = d_ld, x_dr = d_req, x_cr = cp_req, x_fl = |eu.flags, x_rq = m_rq, x_st = stall;
  (* keep *) wire [7:0] x_rdr = eu.rdr, x_alu = eu.alu, x_wsrc = eu.wsrc, x_maddr = eu.maddr, x_taddr = eu.taddr, x_mem = eu.mem, u_rdr = u.rdr, u_maddr = u.maddr, u_taddr = u.taddr, u_mem = u.mem;
  // W's address and the running address
  logic k_e, k_x, k_u, k_m;
  wire k_ta = eu.taddr != TA_NONE, k_lv = eu.valid && !m_rdr && !w_rdr && !stall;      // (a uop leaves E, whether its condition holds or not)
  wire k_t = eu.maddr == MA_TADDR && !m_rq;
  wire k_same = !m_rq && (k_t ? k_e && a_inc == temp_inc : !a_inc && eu.maddr != 2'd3);      // the two cores' addresses are the same (m_rq: not said here)
  wire k_wb = eu.wsrc == WS_TWB && eu.mem == MO_NONE;                                  // the write-back's own uop has TBW's select, not the old core's
  always_ff @(posedge clk) begin
    if (rst) begin k_e <= 1'b0; k_x <= 1'b0; k_m <= 1'b0; k_u <= 1'b0; end
    else begin
      if (d_ld) begin k_e <= k_lv && k_ta ? k_same && !(e_exec && k_t && !k_x) : k_t && !a_inc && k_e; k_u <= !k_same || k_wb; end
      if (k_lv && k_ta) k_x <= e_exec;
      if (!stall) k_m <= !k_same || k_wb;
    end
  end
  assign bad_e = !rst && k_e && k_x && d_wa != o_tb;
  assign bad_a = !rst && k_req && (m_rq ? k_u : !k_same);
  assign bad_c = !rst && k_req && k_t && !k_x;
  assign bad_s = !rst && k_u && stall;
  assign bad_l = !rst && k_m && m_v && m_exec && m_ld;
  assign bad_r = !rst && e_live && eu.taddr == TA_NEXT && eu.maddr == MA_TADDR && !k_req;
  assign bad_k = !rst && eu.valid && (a_imm || eu.rdr == RD_IMM) && kconst != eu.imm;
  assign bad_b = !rst && eu.valid && eu.rdr == RD_IMM && !eu.b_imm && (eu.wen && eu.wsrc != WS_LINK || eu.flags != 2'd0 && !eu.exc || eu.mem != MO_NONE || eu.taddr != TA_NONE || eu.rdx || eu.mul_start || eu.mulw ||
                 eu.msr || eu.bwen);            // (amt_save, st_save, st_temp: port C)
''' + s[i:]


def run(case):
    defs, want = CASES[case]; d = OUT + '/' + case; os.makedirs(d, exist_ok=True); open(d + '/core.sv', 'w').write(source()); t0 = time.time()
    par = ' '.join("-G %s=%s" % x for x in P.items()); bads = 'bad_a bad_b bad_c bad_e bad_k bad_l bad_r bad_s'.split()
    src = source(); outs = re.findall(r'^  output\s+(?:logic|reg|wire)?\s*(?:\[[^\]]*\]\s*)?([^\n/]*)', src[:src.index('\n);')], re.M)
    names = sorted(set(n.strip() for l in outs for n in l.split(',') if n.strip()))
    y = ['plugin -i slang', 'read_slang -DSYNTHESIS %s --top arm9_core --allow-use-before-declare %s %s %s/core.sv' % (' '.join('-D' + x for x in defs), par, ' '.join(DEP), d),
         'hierarchy -top arm9_core', 'proc', 'delete */t:$print */t:$check', 'flatten', 'opt -full', 'memory -nomap', 'cutpoint arm9_core/*rfm0 arm9_core/*rfm1 arm9_core/*rfm2 arm9_core/spsr_m arm9_core/t:$mul arm9_core/t:$macc arm9_core/t:$macc_v2', 'memory_map', 'opt -full',
         'delete -port ' + ' '.join('arm9_core/%s' % n for n in names if n not in bads), 'opt_clean -purge', 'opt -full', 'wreduce', 'opt -full', 'async2sync', 'dffunmap', 'opt_clean -purge',
         'techmap', 'opt -fast -nodffe -nosdff', 'dffunmap', 'simplemap', 'aigmap', 'opt_clean -purge', 'setundef -undriven -anyseq', 'stat', 'write_aiger -zinit -no-startoffset -symbols -map %s/p.map %s/p.aig' % (d, d)]
    open(d + '/p.ys', 'w').write('\n'.join(y) + '\n')
    r = subprocess.run([BIN + '/yosys', '-q', '-l', d + '/yosys.log', d + '/p.ys'], cwd=ROOT, capture_output=True, text=True)
    if r.returncode: return False, 'yosys: ' + (re.findall(r'ERROR.*', r.stdout + r.stderr) or [r.stderr[-300:]])[0]
    lim = os.environ.get('LIMIT', '1800'); names = [l.split()[3] for l in open(d + '/p.map') if l.startswith('output')]; res = {}; log = ''
    for k, n in enumerate(names):
        t1 = time.time()            # (bad_e by plain induction, one step; some of the others are constant 0 once the equal registers are merged: iprove)
        h = 'read_aiger %s/p.aig; cone -O %d; strash; scleanup; ' % (d, k)
        c = h + ('scorr; bmc3 -T %s -F 30' % lim if want else 'print_stats; ind -F 2' if n == 'bad_e' else 'scorr; print_stats; pdr -T %s' % lim)
        o = subprocess.run([BIN + '/yosys-abc', '-c', c], capture_output=True, text=True, cwd=ROOT).stdout; log += '==== %s\n%s\n' % (n, o)
        if not want and re.search(r'lat = +0 +and = +0', o):       # (nothing left once the equal registers are merged: constant 0?)
            o = subprocess.run([BIN + '/yosys-abc', '-c', h + 'scorr; iprove'], capture_output=True, text=True, cwd=ROOT).stdout; log += o
        res[n] = 'proven' if 'Property proved' in o or 'Networks are equivalent' in o or 'UNSATISFIABLE' in o else 'counterexample' if 'was asserted' in o or 'Counter-example' in o else 'open'
        if VERBOSE: print('   %s %s %.0f s' % (n, res[n], time.time() - t1), flush=True)
    open(d + '/abc.log', 'w').write(log)
    ok = 'counterexample' in res.values() if want else all(x == 'proven' for x in res.values())
    return ok, '%.0f s; %s' % (time.time() - t0, ', '.join('%s %s' % x for x in res.items() if not want or x[1] == 'counterexample'))


VERBOSE = os.environ.get('VERBOSE')
P = params()
if __name__ == '__main__':
    print('parameters: ' + ' '.join('%s=%s' % x for x in P.items())); bad = 0
    for c in sys.argv[1:] or CASES:
        ok, t = run(c); bad |= not ok; print('%-9s %s  %s' % (c, 'ok' if ok else 'FAIL', t), flush=True)
    print('FAIL' if bad else 'PASS'); sys.exit(bad)
