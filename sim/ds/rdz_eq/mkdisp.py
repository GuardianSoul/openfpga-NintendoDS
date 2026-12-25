#!/usr/bin/env python3
# mkdisp.py NEW OLD: rdz_eq's bench of nds_disp's register read (the text between "logic [31:0] io_r;" and "io_r <= r;" of both versions of
# nds_disp.sv): every register index, engine, CPU, read and write, the RAM's word and the flip-flops' random; the word must be the same every clock
import sys
def cut(f):
    t = open(f).read(); a = '    logic [31:0] io_r;\n'; b = '        io_r <= r;\n    end\n'; assert t.count(a) == 1 and t.count(b) == 1
    return t[t.index(a):t.index(b) + len(b)]
D = 'logic [31:0] dispcnt [2]; logic [15:0] bgcnt [2][4]; logic [7:0] wincnt [2][4]; logic [12:0] bldalpha [2]; logic [13:0] bldcnt [2]; logic [31:0] capcnt; logic [15:0] mbright [2]; logic [15:0] dstat [2]; logic [8:0] vc;'
for k, f in (('new', sys.argv[1]), ('old', sys.argv[2])):
    x = cut(f)
    print(f'module disp_{k} (input clk, rst, io_req, io_we, io_cpu, e, input [4:0] w, input [31:0] rb_q, r0, r1, output [31:0] io_rdata);\n    localparam bit AR_RAM = 1, RDZ = 1; logic rb_sel, rb_hi; {D}\n'
          + '    always_ff @(posedge clk) begin capcnt <= r0; vc <= r1[8:0]; dstat[0] <= r1[31:16]; dstat[1] <= r1[15:0]; end\n' + x + 'endmodule')
print('''module tb_rdz_disp;
    logic clk = 0, rst = 1, io_req = 0, io_we = 0, io_cpu = 0, e = 0; logic [4:0] w = 0; logic [31:0] rb_q = 0, r0 = 0, r1 = 0; wire [31:0] a, b; longint n = 0, nz = 0, bad = 0, cycles = 1000000; int seed = 1; logic [127:0] seen = 0;
    disp_new n_ (.clk, .rst, .io_req, .io_we, .io_cpu, .e, .w, .rb_q, .r0, .r1, .io_rdata(a)); disp_old o_ (.clk, .rst, .io_req, .io_we, .io_cpu, .e, .w, .rb_q, .r0, .r1, .io_rdata(b));
    initial begin void'($value$plusargs("cycles=%d", cycles)); void'($value$plusargs("seed=%d", seed)); void'($urandom(seed)); forever #5 clk = !clk; end
    always @(negedge clk) begin rst <= n < 4; io_req <= 1'($urandom); io_we <= $urandom % 4 == 0; io_cpu <= $urandom % 4 == 0; e <= 1'($urandom); w <= 5'($urandom); rb_q <= $urandom; r0 <= $urandom; r1 <= $urandom; end
    always @(posedge clk) begin n <= n + 1; if (n > 6) begin if (a !== b) begin bad <= bad + 1; if (bad < 5) $display("DIFF clock %0d: %08x, not %08x", n, a, b); end if (b != 0) nz <= nz + 1; end
        if (io_req && !io_we) seen[{io_cpu, e, w}] <= 1'b1;
        if (n == cycles) begin $display("%s: nds_disp's read word, %0d clocks, %0d of them not 0, %0d of 128 kinds of read, %0d differing", bad == 0 ? "PASS" : "FAIL", n, nz, $countones(seen), bad); $finish; end end
endmodule''')
