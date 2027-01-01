#!/usr/bin/env python3
"""sim/ds/room2_fe.py [bug]: gpu3d_lram in an M10K read on the falling edge (FE 1) gives at every rising edge the word its MLAB form (FE 0) gives, for the two memories
moved on 2026-12-30 (docs/results/room-mlab2-20261230): 8 words (nds_g3d_tcp u_bb) and 2 (gpu3d_gxeng u_pcd). By Yosys, induction, a step being half a clock: what the source
does at a rising edge is done at the end of the second half (h 1), what it does at a falling edge at the end of the first. The write port and the read address come from
registers of the same clock. From equal contents of both.
bug: the block's address is taken at the rising edge instead, which must not hold."""
import os, re, subprocess, sys
ROOT = os.path.abspath(os.path.dirname(os.path.abspath(__file__)) + '/../..'); OUT = ROOT + '/build/room2_fe'
YOSYS = os.environ.get('YOSYS', os.path.expanduser('~/Git/openfpga-PlayStation/build/tools/oss-cad-suite/bin/yosys'))
TOP = """
module both #(parameter int W = 4, AW = 3) (input logic t, input logic rst, input logic we_i, input logic [AW-1:0] wa_i, ra_i, input logic [W-1:0] wd_i, output logic ok);
    logic h; always_ff @(posedge t) h <= !rst && !h;                               // the clock's second half
    logic we; logic [AW-1:0] wa, ra; logic [W-1:0] wd, a, b;                       // the registers before the memory
    always_ff @(posedge t) if (h) begin we <= we_i; wa <= wa_i; ra <= ra_i; wd <= wd_i; end
    gpu3d_lram #(.W(W), .AW(AW), .FE(1'b1)) f (.t, .h, .we, .waddr(wa), .wdata(wd), .raddr(ra), .rdata(a));
    gpu3d_lram #(.W(W), .AW(AW), .FE(1'b0)) m (.t, .h, .we, .waddr(wa), .wdata(wd), .raddr(ra), .rdata(b));
    logic same; always_comb begin same = 1'b1; for (int i = 0; i < (1 << AW); i++) same &= f.g_fe.mem[i] == m.g_ml.mem[i]; end
    assign ok = rst || same && (!h || a == b);                                     // all through the second half: what a register takes at its end
endmodule
"""
def main():
    os.makedirs(OUT, exist_ok=True); bug = sys.argv[1:] == ['bug']; bad = 0; src = open(ROOT + '/rtl/gpu3d/gpu3d_ram.sv').read()
    i = src.index('module gpu3d_lram'); src = src[i:src.index('endmodule', i) + 9]
    a = 'always_ff @(negedge clk) rdata <= mem[raddr];'; assert src.count(a) == 1 and src.count('negedge') == 1 and src.count('always_ff @(posedge clk)') == 5
    if bug: src = src.replace(a, a.replace('negedge', 'posedge'))
    src = src.replace('@(posedge clk)', '@(posedge t) if (h)').replace('@(negedge clk)', '@(posedge t) if (!h)').replace('    input  logic          clk,', '    input  logic          t, h,'); assert 'clk' not in src
    open(OUT + '/dut.sv', 'w').write(src + TOP)
    for aw in (3, 1):
        y = ['plugin -i slang', 'read_slang --top both -G AW=%d %s/dut.sv' % (aw, OUT), 'prep -top both -flatten', 'memory_map', 'opt -full', 'setundef -undriven -anyseq', 'opt_clean',
             'sat -tempinduct -maxsteps 8 -set-at 1 rst 1 -set-at 1 same 1 -prove ok 1 -verify']
        open('%s/%d.ys' % (OUT, aw), 'w').write('\n'.join(y) + '\n'); p = subprocess.run([YOSYS, '-q', '-l', '%s/%d.log' % (OUT, aw), '%s/%d.ys' % (OUT, aw)], capture_output=True, text=True)
        log = open('%s/%d.log' % (OUT, aw)).read(); held = 'Induction step proven: SUCCESS!' in log and p.returncode == 0; fail = 'proof did fail' in log + p.stderr; bad |= not (fail if bug else held)
        print('%d words: %s' % (1 << aw, 'the same word at every rising edge, proven' if held else 'not the same word' if fail else 'not decided: ' + (p.stderr or log)[-300:]))
    print('FAIL' if bad else 'PASS'); return bad
if __name__ == '__main__': sys.exit(main())
