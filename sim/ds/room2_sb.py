#!/usr/bin/env python3
"""sim/ds/room2_sb.py [CASE...]: the ARM7 port's store buffer (nds_arm7_port g_sb, two entries) with its bytes' marks in the block RAM beside the bytes, against the block of OLD
(env, the source before: a register a mark, the bytes in four small memories). Both blocks are cut from the sources and stand side by side under the same free inputs; Yosys + slang prove by
induction over one clock (power-up: all zero, in reset), unbounded:

  every output the same in every clock (sb_ok, sb_om, sb_flm, sb_go, the write's address and byte enables), and all registers both have;
  the write's bytes the same, but a byte stored into again after its write started: the old block shows the new byte on the pins, the new one the old byte, and in both it is written once more.

Taken for granted: a store has at least one byte (a check in the source watches it in every simulation). bug-* are the source's planted bugs; each must break the proof."""
import os, re, subprocess, sys
ROOT = os.path.abspath(os.path.dirname(os.path.abspath(__file__)) + '/../..')
OUT = ROOT + '/build/room2_sb'; OLD = os.environ.get('OLD', '882c12b4e5cc0c2d58bbf826db356ce03d370729')
YOSYS = os.environ.get('YOSYS', os.path.expanduser('~/Git/openfpga-PlayStation/build/tools/oss-cad-suite/bin/yosys'))
CASES = {'sb': '', 'bug-old': 'ARM7_SBOLD_MUT', 'bug-two': 'ARM7_SBTWO_MUT', 'bug-go': 'ARM7_SBGO_MUT', 'bug-lane': 'ARM7_SBLANE_MUT', 'bug-new': 'RAM_BE9_NEW_MUT'}
IN = [('su_v', 1), ('da_xa', 18), ('su_be', 4), ('su_d', 32), ('xs_busy', 1), ('xs_w', 1), ('x_done', 1), ('fl_v', 1), ('fl_k', 2), ('fl_a', 14), ('fl_wi', 2), ('dxa', 18), ('o_req', 1), ('o_addr', 14),
      ('o_done', 1), ('d_req', 1), ('d_we', 1)]
LOW = {'fl_a': 4, 'o_addr': 4}
OUTS = [('sb_ok', 1), ('sb_om', 1), ('sb_flm', 1), ('sb_go', 1), ('x_addr', 16), ('x_be', 4), ('x_wdata', 32)]
REGS = [('tg0', 'tg[0]', 14), ('tg1', 'tg[1]', 14), ('mru', 'mru', 1), ('su_e', 'su_e', 1), ('pe', 'pe', 1), ('we_q', 'we_q', 1), ('we_w', 'we_w', 2), ('pv', 'pv', 1), ('pf', 'pf', 1), ('o_w', 'o_w', 1),
        ('we_be', 'we_be', 4)]

def block(name, s, sf, extra):
    i = s.index('    localparam int SBN = SB == 0'); j = s.index('    generate if (CL != 0) begin : g_cl', i); t = s[i:j]
    a = t.index('    end else begin : g_sb\n'); body = t[a + len('    end else begin : g_sb\n'):t.rindex('    end endgenerate')]
    body = body.replace("assign sf_q = '0; assign sf_payload = '0; assign sf_meta = '0;", '')
    port = ['input logic clk, rst'] + ['input logic [%d:%d] %s' % (w - 1 + LOW.get(n, 0), LOW.get(n, 0), n) if w > 1 else 'input logic ' + n for n, w in IN]
    port += ['output logic [%d:0] %s' % (w - 1, n) if w > 1 else 'output logic ' + n for n, w in OUTS] + ['output logic [%d:0] r_%s' % (w - 1, n) for n, _, w in REGS]
    port += ['output logic [31:0] marks', 'output logic [255:0] bytes', 'output logic push_o', 'output logic [1:0] pw_o', 'output logic [7:0] words']
    return ('module %s import gpu3d_pkg::*; (%s);\n    localparam int SB = 2, SF_M10K = %d; localparam bit XB = 1, PH0 = 1;\n    localparam int SBN = 2, SBI = 1;\n' % (name, ', '.join(port), sf) + body +
            ''.join('    assign r_%s = %s;\n' % (n, x) for n, x, _ in REGS) + '    assign push_o = push; assign pw_o = pw; assign words = {dw[1], dw[0]};\n' + extra + 'endmodule\n').replace(' import gpu3d_pkg::*;', '')

TOP = """
module gpu2d_mlab #(parameter int W = 8, AW = 3, parameter STYLE = "") (input logic clk, we, input logic [AW-1:0] waddr, input logic [W-1:0] wdata, input logic [AW-1:0] raddr, output logic [W-1:0] rdata,
    output logic [(W << AW)-1:0] m);
    logic [W-1:0] mem [0:(1 << AW) - 1];
    always_ff @(posedge clk) begin if (we) mem[waddr] <= wdata; rdata <= mem[raddr]; end
    always_comb for (int i = 0; i < (1 << AW); i++) m[i * W +: W] = mem[i];
endmodule
%(ram)s
module both (input logic clk, rst, %(ins)s);
    %(wires)s
    sb_old o (.clk, .rst, %(pins)s, %(oo)s);
    sb_new n (.clk, .rst, %(pins)s, %(no)s);
    logic [3:0] again;                      // a byte of the write under way stored into since the write started, or at that edge
    wire  [2:0] wa = {o_r_su_e, da_xa[3:2]}, at = {o_r_we_q, o_r_we_w}, go = {o_r_pe, o_pw_o};
    logic gone;                             // a reset since the last write's start: nothing waits any more, and nobody reads that write's bytes
    always_ff @(posedge clk) begin again <= (o_sb_go ? 4'd0 : again) | (o_push_o && wa == (o_sb_go ? go : at) ? su_be : 4'd0); gone <= rst || gone && !o_sb_go; end
    logic rs = 1'b1; always_ff @(posedge clk) rs <= 1'b0;       // power-up is in reset
    always_comb begin
        assume (!rs || rst); assume (!(o_push_o && su_be == 4'd0));
        %(same)s
        for (int b = 0; b < 4; b++) begin
            assert (!o_x_be[b] || !xs_w || again[b] || o_x_wdata[b * 8 +: 8] == n_x_wdata[b * 8 +: 8]);
            assert (!again[b] || gone || o_marks[{at, 2'(b)}]);                                                           // it is written once more
            assert (!o_r_we_be[b] || again[b] || o_bytes[{at, 2'(b), 3'd0} +: 8] == n_x_wdata[b * 8 +: 8] && o_x_wdata[b * 8 +: 8] == n_x_wdata[b * 8 +: 8]);
        end
        assert (!o_r_pv || |o_marks[{o_r_pe, 4'd0} +: 16]);
        for (int k = 0; k < 32; k++) begin
            assert (o_marks[k] == n_marks[k]);
            assert (!o_marks[k] || o_bytes[k * 8 +: 8] == n_bytes[k * 8 +: 8]);
        end
    end
endmodule
"""

def run(case):
    p = 'rtl/ds/nds_arm7_port.sv'; old = subprocess.check_output(['git', '-C', ROOT, 'show', '%s:%s' % (OLD, p)], text=True); new = open(ROOT + '/' + p).read()
    assert old.count('.raddr(ra), .rdata(ql));') == 1
    old = old.replace('.raddr(ra), .rdata(ql));', '.raddr(ra), .rdata(ql), .m(om[b]));').replace('        logic [31:0]   q;\n        genvar b;', '        logic [31:0]   q;\n        logic [63:0]   om [4];\n        genvar b;')
    old = old.replace('            dy[k] = |mk[k];\n', '            dy[k] = |mk[k]; for (int w = 0; w < 4; w++) dw[k][w] = |mk[k][w];\n').replace('        logic [3:0][3:0] mk [SBN];  ', '        logic [3:0] dw [SBN];\n        logic [3:0][3:0] mk [SBN];  ')      # (a view, for the comparison)
    a = block('sb_old', old, 1, '    always_comb for (int e = 0; e < 2; e++) for (int w = 0; w < 4; w++) for (int k = 0; k < 4; k++) begin marks[{1\'(e), 2\'(w), 2\'(k)}] = mk[e][w][k]; bytes[{1\'(e), 2\'(w), 2\'(k), 3\'d0} +: 8] = om[k][{1\'(e), 2\'(w), 3\'d0} +: 8]; end\n')
    n = new.replace('            assign we_be = {lq[3][8]', '            always_comb for (int e = 0; e < 2; e++) for (int w = 0; w < 4; w++) for (int k = 0; k < 4; k++) begin marks[{1\'(e), 2\'(w), 2\'(k)}] = dw[e][w] && lw[{1\'(e), 2\'(w)}][k][8]; '
                    'bytes[{1\'(e), 2\'(w), 2\'(k), 3\'d0} +: 8] = lw[{1\'(e), 2\'(w)}][k][7:0]; end\n            assign we_be = {lq[3][8]')
    if 'u_lw (' in n:       # (its memory by name, gpu2d_ram_be9_old: the simulation's body, with its contents on a port)
        n = n.replace('lw[{1\'(e), 2\'(w)}]', 'lwm[{1\'(e), 2\'(w)}]').replace('            logic [3:0][8:0] lq;', '            logic [3:0][8:0] lq;\n            logic [7:0][3:0][8:0] lwm;', 1).replace('.rdata(lq));', '.rdata(lq), .m(lwm));', 1)
    ram = open(ROOT + '/rtl/gpu2d/gpu2d_ram.sv').read(); ram = ram[ram.index('module gpu2d_ram_be9_old'):]; ram = ram[:ram.index('endmodule') + 9] + '\n'
    ram = ram[:ram.index('`ifdef ALTERA_RESERVED_QIS')] + ram[ram.index('`else') + 5:]; k = ram.rindex('`endif'); ram = ram[:k] + '    always_comb for (int i = 0; i < 8; i++) m[i * 36 +: 36] = mem[i];' + ram[k + 6:]
    ram = ram.replace('output logic [35:0]   rdata', 'output logic [35:0]   rdata, output logic [287:0] m')
    ram = re.sub(r'    initial for .*\n', '', ram)
    b = block('sb_new', n, 2, ''); b = b[:b.index('        end else begin : g_mk')] + '        end\n' + b[b.index('        assign x_addr  = xs_w'):]
    names = [x for x, _ in OUTS] + ['r_' + x for x, _, _ in REGS] + ['marks', 'bytes', 'push_o', 'pw_o', 'words']; width = dict(OUTS); width.update({'r_' + x: w for x, _, w in REGS}); width.update(marks=32, bytes=256, push_o=1, pw_o=2, words=8)
    top = TOP % dict(ram=ram, ins=', '.join('input logic [%d:%d] %s' % (w - 1 + LOW.get(x, 0), LOW.get(x, 0), x) for x, w in IN), wires='\n    '.join('logic [%d:0] o_%s, n_%s;' % (width[x] - 1, x, x) for x in names),
        pins=', '.join('.' + x for x, _ in IN), oo=', '.join('.%s(o_%s)' % (x, x) for x in names), no=', '.join('.%s(n_%s)' % (x, x) for x in names),
        same='\n        '.join('assert (o_%s == n_%s);' % (x, x) for x in names if x not in ('x_wdata', 'marks', 'bytes')))
    f = '%s/%s.sv' % (OUT, case); open(f, 'w').write(a + b + top); log = '%s/%s.log' % (OUT, case)
    y = ['plugin -i slang', 'read_slang -DSYNTHESIS -DALTERA_RESERVED_QIS %s --top both --allow-use-before-declare %s' % ('-D' + CASES[case] if CASES[case] else '', f), 'hierarchy -top both', 'proc', 'flatten', 'opt -full', 'memory -nomap', 'memory_map',
         'async2sync', 'dffunmap', 'chformal -lower', 'opt -full', 'sat -tempinduct -set-init-zero -set-assumes -prove-asserts -seq 1 -maxsteps 2 -verify']
    open('%s/%s.ys' % (OUT, case), 'w').write('\n'.join(y) + '\n'); r = subprocess.run(['timeout', '3000', YOSYS, '-q', '-l', log, '%s/%s.ys' % (OUT, case)], stdout=open(log + '.out', 'w'), stderr=subprocess.STDOUT, cwd=ROOT)
    t = open(log, errors='replace').read(); ok = 'Induction step proven: SUCCESS!' in t and r.returncode == 0; bad = 'proof did fail' in t or 'proof failed' in t.lower() or 'Reached maximum number of time steps' in t
    return ok, bad, ' '.join(re.findall(r'ERROR.*', t + open(log + '.out').read())[:1])[:200]

def main():
    os.makedirs(OUT, exist_ok=True); fail = 0
    for c in sys.argv[1:] or list(CASES):
        ok, bad, e = run(c); good = (bad and not ok) if CASES[c] else ok; fail |= not good
        print('%-10s %-4s %s %s' % (c, 'ok' if good else 'FAIL', 'proven' if ok else 'not proven' if bad else 'no result', '' if good else e), flush=True)
    print('FAIL' if fail else 'PASS'); return fail
if __name__ == '__main__': sys.exit(main())
