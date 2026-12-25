#!/usr/bin/env python3
# rdz_eq's fabric bench from fab_tm's (card parameters): both sides with the same parameters, the new one also with RDZ. Its I/O words are 0 but in the clock an I/O access is answered (nds_io's
# contract, checked there). An answer is by turns a WiFi read whose halves (wv) are nds_vram's word, one of the 3D engine (gxp_rdata), or
# a plain word whose lower half comes in io_rdlo, in io_rdata or in both: the reference gets each in io_rdata
import re, sys
s = open(sys.argv[1]).read()
def rep(a, b, n=1):
    global s
    assert s.count(a) == n, (s.count(a), a)
    s = s.replace(a, b)
i = s.index(' u_b (.clk'); j = s.index(');', i)
u = s[i:j]
assert u.count('.io_rdata,') == 1 and u.count('.gb_rdata,') == 1
u = u.replace('.io_rdata,', '.io_rdata(n_io),').replace('.gb_rdata,', '.gb_rdata, .wf_vr(n_wv), .gx_on(n_gx), .io_rdlo(n_lo),')
s = s[:i] + u + s[j:]
# (the parameters of the new side on both; the ARM9's geometry flag too)
i = s.index('    nds_fabric #('); j = s.index(' u_b (', i); par = s[i + len('    nds_fabric #('):j]
a = s.index('    nds_fabric_ref #('); b = s.index(' u_a (', a); s = s[:a] + '    nds_fabric_ref #(' + par + s[b:]
i = s.index('    nds_fabric #('); s = s[:i] + '    nds_fabric #(.RDZ(1), ' + s[i + len('    nds_fabric #('):]
i = s.index(' u_b ('); m = re.search(r"\.a9_gx\(.*?a9_addr\[31\]\),", s[i:]); gx = m.group(0)
i = s.index(' u_a ('); assert s[i:s.index(');', i)].count('.a9_tmr,') == 1; s = s[:i] + s[i:].replace('.a9_tmr,', '.a9_tmr, ' + gx, 1)
i = s.index(' u_a (.clk'); j = s.index(');', i)
u = s[i:j]; assert u.count('.io_rdata,') == 1
s = s[:i] + u.replace('.io_rdata,', '.io_rdata(o_io),') + s[j:]
rep('    logic [31:0] vr_rdata;', '''    logic [31:0] vr_rdata;
    logic [2:0]  wvr;                                       // the kind of answer: a WiFi read (4..7: bits 1:0 its halves from nds_vram)
    logic [15:0] lom;                                       // a plain word's lower half: the bits that come in io_rdlo
    logic        gxr;                                       // one of the 3D engine
    wire  [1:0]  wv   = wvr[2] && !gxr ? wvr[1:0] : 2'd0;
    wire  [31:0] pl   = {wv[1] ? 16'd0 : io_rdata[31:16], wv[0] ? 16'd0 : io_rdata[15:0]};
    wire  [31:0] o_io = gxr ? gxp_rdata : pl | {{16{wv[1]}} & vr_rdata[31:16], {16{wv[0]}} & vr_rdata[15:0]};
    wire         n_an = io_ack && u_b.st == 3'd5 && u_b.tgt_q == 4'd7;
`ifdef TB_RDZ_BAD                                           // (the contract broken: the I/O word stays on; must DIFFER)
    wire         n_ok = 1'b1;
`else
    wire         n_ok = n_an;
`endif
    wire  [31:0] n_io = {32{n_ok && !gxr}} & {pl[31:16], pl[15:0] & ~lom};
    wire  [15:0] n_lo = {16{n_ok && !gxr}} & pl[15:0] & lom;
    wire         n_gx = n_an && gxr;
    wire  [1:0]  n_wv = {2{n_an}} & wv;
    longint      n_gn = 0;
    always @(posedge clk) if (!rst && u_b.rd_ld && n_gx) n_gn <= n_gn + 1;
    longint      n_wf = 0;
    always @(posedge clk) if (!rst && u_b.rd_ld && n_an && wv != 2'd0) n_wf <= n_wf + 1;''')
rep("        io_rdata <= 32'($urandom);", "        io_rdata <= 32'($urandom); wvr <= {($urandom % 4) == 0, 2'($urandom)}; lom <= 16'($urandom); gxr <= ($urandom % 4) == 0;")
rep('module tb_fab_tm #(', 'module tb_rdz_fab #('); rep('$display("fab_tm: %0d cycles,', '$display("rdz_fab: %0d cycles,')
rep('        $display("fab_tm loads:', '        $display("rdz_fab WiFi halves from nds_vram: %0d loads, the 3D engine: %0d", n_wf, n_gn);\n        $display("rdz_fab loads:')
sys.stdout.write(s)
