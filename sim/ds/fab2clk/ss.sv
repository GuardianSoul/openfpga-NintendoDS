// The timing exception fabric request -> nds_ss, as a proof: b's request (addr, data, be, we, cpu) arrives a whole clock later than a's. go2 is
// nds_fabric io_go2 (a register), hit its io_req without it (st, tgt: any function of the request and of other registers, h)
module mc(input clk, input rst, input go2, input h, input [23:2] addr, input [31:0] wdata, input [3:0] be, input we, input cpu,
          input vbl, input wake7, input off, input hv, input svw, input c9rst, input k1, input start, input load, input rn, input other, input tsv, input tack, input fls, input prq, input gone, output [41:0] a, output [41:0] b);
    reg [59:0] q; wire [59:0] n = {addr, wdata, be, we, cpu}; reg v = 0;
    always @(posedge clk) begin q <= n; v <= 1; end
    always @* if (!v) assume (!go2);
`ifndef NOSTABLE
    always @* if (go2) assume (q == n);          // checked in every simulation by nds_fabric's mc_* $error
`endif
    // the part of io_req that is made from the request: tgt (addr) and the others; here any function of it, the same in both
    (* keep *) wire ha = h ^ ^(n & 60'h9E3779B97F4A7C1), hb = h ^ ^(q & 60'h9E3779B97F4A7C1);
`ifdef NOGO2
    wire ra = ha, rb = hb;                        // (planted: a request without io_go2)
`else
    wire ra = go2 && ha, rb = go2 && hb;
`endif
    nds_ss #(.CHEATS(1)) ua (.clk, .rst, .chen(1'b1), .io_req(ra), .io_we(n[1]), .io_cpu(n[0]), .io_be(n[5:2]), .io_addr(n[59:38]), .io_wdata(n[37:6]), .rd_bits(a[6:0]),
        .vbl, .wake7, .off, .hv, .svw, .c9rst, .k1, .lid(a[7]), .trap(a[8]), .ctrap(a[9]), .mode(a[10]), .page(a[14:11]), .gxpage(a[21:15]), .pages(a[33:22]), .prog(a[34]),
        .clk_74a(clk), .start, .load, .rn, .other, .tsv, .tack, .fls, .prq, .gone, .rd_run(a[35]), .busy(a[36]), .ok(a[37]), .err(a[38]), .blk(a[39]), .ack(a[40]), .rerun(a[41]));
    nds_ss #(.CHEATS(1)) ub (.clk, .rst, .chen(1'b1), .io_req(rb), .io_we(q[1]), .io_cpu(q[0]), .io_be(q[5:2]), .io_addr(q[59:38]), .io_wdata(q[37:6]), .rd_bits(b[6:0]),
        .vbl, .wake7, .off, .hv, .svw, .c9rst, .k1, .lid(b[7]), .trap(b[8]), .ctrap(b[9]), .mode(b[10]), .page(b[14:11]), .gxpage(b[21:15]), .pages(b[33:22]), .prog(b[34]),
        .clk_74a(clk), .start, .load, .rn, .other, .tsv, .tack, .fls, .prq, .gone, .rd_run(b[35]), .busy(b[36]), .ok(b[37]), .err(b[38]), .blk(b[39]), .ack(b[40]), .rerun(b[41]));
    always @* assert (a == b);
    always @* assert (ua.run == ub.run);
    always @* assert (ua.fin == ub.fin);
    always @* assert (ua.bad == ub.bad);
    always @* assert (ua.slp == ub.slp);
    always @* assert (ua.hvs == ub.hvs);
    always @* assert (ua.con == ub.con);
    always @* assert (ua.size == ub.size);
    always @* assert (ua.lid == ub.lid);
    always @* assert (ua.gxpage == ub.gxpage);
    always @* assert (ua.page == ub.page);
    always @* assert (ua.mode == ub.mode);
    always @* assert (ua.trap == ub.trap);
    always @* assert (ua.ctrap == ub.ctrap);
    always @* assert (ua.prog == ub.prog);
    always @* assert (ua.isl == ub.isl);
    always @* assert (ua.held == ub.held);
    always @* assert (ua.clob == ub.clob);
    always @* assert (ua.tack_d == ub.tack_d);
    always @* assert (ua.go_d == ub.go_d);
    always @* assert (ua.seen == ub.seen);
    always @* assert (ua.blk == ub.blk);
    always @* assert (ua.ack == ub.ack);
    always @* assert (ua.busy == ub.busy);
    always @* assert (ua.ok == ub.ok);
    always @* assert (ua.err == ub.err);
    always @* assert (ua.s_ask.s0 == ub.s_ask.s0);
    always @* assert (ua.s_ask.s1 == ub.s_ask.s1);
    always @* assert (ua.s_fb.s0 == ub.s_fb.s0);
    always @* assert (ua.s_fb.s1 == ub.s_fb.s1);
endmodule
