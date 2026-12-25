// The phase of the double-pumped RAMs taken on clk_2x's falling edge (PHN) against the modules before that change, side by side
// (phn.sh makes their sources with the ending _old). Everything the change touches and every output is compared at the end of every
// quarter of a clk period, so at each edge of both clocks and between them.
//   +seed=N +clocks=N +start=Q      the first quarter: 0 or 3 both clocks' edge, 2 clk_2x's middle edge (1 would be an edge of clk alone, which
//                                   two outputs of one PLL never have)
//   +skew=PS                        clk_2x comes PS later than clk (negative: earlier): only the phase itself is looked at then
`timescale 1ps/1ps
module gxrf_pair #(parameter bit W2 = 0, parameter bit A2 = 0, parameter bit PHN = 1) (input clk, clk2, input [31:0] r0, r1, r2, r3, r4, output bit diff, output mid_o, mid_n);
    // addresses from 64 words, so that reads meet writes; the two writes of a clock have different addresses (gpu3d_gxeng)
    logic [10:0] ra, rb, wa, wa2; logic we, we2; logic [31:0] wd, wd2;
    initial begin ra = 0; rb = 0; wa = 0; wa2 = 1; we = 0; we2 = 0; wd = 0; wd2 = 0; end
    always_ff @(posedge clk) begin
        ra <= {r0[31:30] == 0 ? r0[10:6] : 5'd0, r0[5:0]}; rb <= {r0[29:28] == 0 ? r0[21:17] : 5'd0, r0[16:11]};
        wa <= {5'd0, r1[5:0]}; wa2 <= {5'd0, r1[5:0] ^ (r1[11:6] == 0 ? 6'd1 : r1[11:6])}; we <= r1[12]; we2 <= r1[13] | r1[14]; wd <= r2; wd2 <= r3 ^ r4;
    end
    wire [31:0] qao, qbo, qan, qbn;
    gpu3d_gxrf_old #(.W2(W2), .A2(A2)) o (.clk, .clk_2x(clk2), .ra, .rb, .we, .wa, .wd, .we2, .wa2, .wd2, .qa(qao), .qb(qbo));
    gpu3d_gxrf #(.W2(W2), .A2(A2), .PHN(PHN)) n (.clk, .clk_2x(clk2), .ra, .rb, .we, .wa, .wd, .we2, .wa2, .wd2, .qa(qan), .qb(qbn));
    assign mid_o = o.mid; assign mid_n = n.mid;
    assign diff = {qao, qbo} !== {qan, qbn} || {o.sys_phase, o.phase_q, o.mid_a, o.mid, o.a_addr2, o.a_write2, o.a_read2} !== {n.sys_phase, n.phase_q, n.mid_a, n.mid, n.a_addr2, n.a_write2, n.a_read2};
endmodule

module lcache_pair #(parameter int LB = 5, TW = 14, G = 0, CQ = 1, WAYS = 2, parameter bit WLATE = 1, TAGGED = 1, TDROP = 1, PHN = 1)
        (input clk, clk2, input [31:0] r0, r1, r2, output bit diff, output bit hit);
    // few tags, so that lookups and checks hit
    localparam int WT = TW / WAYS;
    function automatic [TW-1:0] tag(input [31:0] r); for (int w = 0; w < WAYS; w++) tag[w * WT +: WT] = {1'b1, {(WT - 3){1'b0}}, r[2 * w +: 2]}; endfunction
    logic rst, l_en, f_busy, f_end, f_ok, inv_all, iv; logic [LB-1:0] l_idx, c_idx, f_idx, cq; logic [TW-1:0] f_tag, ctag; logic [2:0] left;
    initial begin rst = 0; l_en = 0; f_busy = 0; f_end = 0; f_ok = 0; inv_all = 0; iv = 0; l_idx = 0; c_idx = 0; f_idx = 0; cq = 0; f_tag = 0; ctag = 0; left = 0; end
    always_ff @(posedge clk) begin
        rst <= r2[31:19] == 0; inv_all <= r2[18:9] == 0 && G != 0; l_en <= r0[31] | r0[30];
        l_idx <= LB'(r0[2:0]); c_idx <= LB'(r0[5:3]); cq <= c_idx; ctag <= tag(r0[13:6]); iv <= r0[14];
        // a fill: some clocks of f_busy, f_end in the last
        f_end <= 0;
        if (f_busy) begin left <= left - 1'b1; if (left == 1) begin f_end <= 1; f_ok <= r1[3:0] != 0; end if (f_end) f_busy <= 0; end
        else if (r1[5:4] == 0) begin f_busy <= 1; left <= 3'(r1[7:6]) + 3'd1; f_idx <= LB'(r1[10:8]); f_tag <= tag(r1[18:11]); end
    end
    wire lvo, lmo, lno, cvo, cho, bo, lvn, lmn, lnn, cvn, chn, bn; wire [TW-1:0] lto, cto, ltn, ctn;
    // the caller invalidates the line that its last check found (both get the old one's answer)
    wire inv = iv && (TAGGED ? cho : cvo);
    nds_lcache_old #(.LB(LB), .TW(TW), .G(G), .CHECK(1), .CQ(CQ), .WLATE(WLATE), .MATCH_ONLY(TAGGED), .INV_TAGGED(TAGGED), .PUMP(1), .WAYS(WAYS), .TDROP(TDROP)) o (.clk, .clk2, .rst, .l_en, .l_idx,
        .l_v(lvo), .l_m(lmo), .l_vn(lno), .l_tag(lto), .c_idx, .c_v(cvo), .c_tag(cto), .c_hit(cho), .f_busy, .f_idx, .f_end, .f_ok, .f_tag, .inv, .inv_idx(cq), .inv_tag(ctag), .inv_all, .busy(bo));
    nds_lcache #(.LB(LB), .TW(TW), .G(G), .CHECK(1), .CQ(CQ), .WLATE(WLATE), .MATCH_ONLY(TAGGED), .INV_TAGGED(TAGGED), .PUMP(1), .WAYS(WAYS), .TDROP(TDROP), .PHN(PHN)) n (.clk, .clk2, .rst, .l_en, .l_idx,
        .l_v(lvn), .l_m(lmn), .l_vn(lnn), .l_tag(ltn), .c_idx, .c_v(cvn), .c_tag(ctn), .c_hit(chn), .f_busy, .f_idx, .f_end, .f_ok, .f_tag, .inv, .inv_idx(cq), .inv_tag(ctag), .inv_all, .busy(bn));
    assign hit = cho;
    assign diff = {lvo, lmo, lno, lto, cvo, cto, cho, bo} !== {lvn, lmn, lnn, ltn, cvn, ctn, chn, bn}
        || {o.g_pump.tg, o.g_pump.tq, o.g_pump.ph, o.g_pump.hb, o.g_pump.hm, o.g_pump.qb} !== {n.g_pump.tg, n.g_pump.tq, n.g_pump.ph, n.g_pump.hb, n.g_pump.hm, n.g_pump.qb};
endmodule

module tb_phn;
    int seed = 1, seed0, clocks = 100000, start = 0, skew = 0, q, quarters = 0, bad = 0, first = -1, hits [3] = '{0, 0, 0}, mids = 0, wrong_o = 0, wrong_n = 0;
    logic clk = 0, clk2 = 0; logic [31:0] r [5];
    localparam int N = 9;
    wire [N-1:0] d; wire [5:0] mo, mn; wire [2:0] h;
    gxrf_pair #(0, 0)    g0 (.clk, .clk2, .r0(r[0]), .r1(r[1]), .r2(r[2]), .r3(r[3]), .r4(r[4]), .diff(d[0]), .mid_o(mo[0]), .mid_n(mn[0]));
    gxrf_pair #(1, 0)    g1 (.clk, .clk2, .r0(r[0]), .r1(r[1]), .r2(r[2]), .r3(r[3]), .r4(r[4]), .diff(d[1]), .mid_o(mo[1]), .mid_n(mn[1]));
    gxrf_pair #(1, 1)    g2 (.clk, .clk2, .r0(r[0]), .r1(r[1]), .r2(r[2]), .r3(r[3]), .r4(r[4]), .diff(d[2]), .mid_o(mo[2]), .mid_n(mn[2]));    // the release's
    gxrf_pair #(0, 0, 0) z0 (.clk, .clk2, .r0(r[0]), .r1(r[1]), .r2(r[2]), .r3(r[3]), .r4(r[4]), .diff(d[3]), .mid_o(mo[3]), .mid_n(mn[3]));    // PHN = 0: the old way
    gxrf_pair #(1, 1, 0) z2 (.clk, .clk2, .r0(r[0]), .r1(r[1]), .r2(r[2]), .r3(r[3]), .r4(r[4]), .diff(d[4]), .mid_o(mo[4]), .mid_n(mn[4]));
    lcache_pair #(.LB(5), .TW(14), .G(0), .CQ(1), .WAYS(2), .WLATE(1), .TAGGED(1), .TDROP(1)) l0 (.clk, .clk2, .r0(r[1]), .r1(r[2]), .r2(r[3]), .diff(d[5]), .hit(h[0]));  // the ARM7's data tags (A7_DW 3)
    lcache_pair #(.LB(5), .TW(20), .G(0), .CQ(2), .WAYS(4), .WLATE(1), .TAGGED(1), .TDROP(0)) l1 (.clk, .clk2, .r0(r[2]), .r1(r[3]), .r2(r[4]), .diff(d[6]), .hit(h[1]));
    lcache_pair #(.LB(4), .TW(9), .G(3), .CQ(4), .WAYS(1), .WLATE(0), .TAGGED(0), .TDROP(0)) l2 (.clk, .clk2, .r0(r[3]), .r1(r[4]), .r2(r[0]), .diff(d[7]), .hit(h[2]));    // the texture caches' tags
    lcache_pair #(.LB(5), .TW(14), .G(0), .CQ(1), .WAYS(2), .WLATE(1), .TAGGED(1), .TDROP(1), .PHN(0)) l3 (.clk, .clk2, .r0(r[1]), .r1(r[2]), .r2(r[3]), .diff(d[8]), .hit());
    assign mo[5] = 0, mn[5] = 0;
    logic [N-1:0] seen = 0;
    // one clock's edges and the other's from one assignment: coincident edges are one event, unless the skew is asked for
    task edges(input int k);
        if (skew == 0) {clk, clk2} = {k < 2, k == 0 || k == 2};
        else if (skew > 0) begin clk = k < 2; #(skew) clk2 = k == 0 || k == 2; #(3729 - skew); end
        else begin clk2 = k == 0 || k == 2; #(-skew) clk = k < 2; #(3729 + skew); end
    endtask
    initial begin
        void'($value$plusargs("seed=%d", seed)); void'($value$plusargs("clocks=%d", clocks)); void'($value$plusargs("start=%d", start)); void'($value$plusargs("skew=%d", skew));
        q = start; seed0 = seed;
        for (int k = 0; k < 5; k++) r[k] = $random(seed);
        #1000;
        for (int c = 0; c < 4 * clocks; c++) begin
            // the ideal phase just before clk_2x's edges: the middle one of a clk period is the write's
            if (skew != 0 && c > 8 && (q == 0 || q == 2)) begin mids++; if (mo[2] != (q == 2)) wrong_o++; if (mn[2] != (q == 2)) wrong_n++; end
            if (q == 0) for (int k = 0; k < 5; k++) r[k] = $random(seed);      // (taken by the pairs' registers at this edge)
            edges(q);
            if (skew == 0) begin #3729; quarters++; for (int k = 0; k < 3; k++) hits[k] += h[k]; if (d != 0) begin bad++; seen |= d; if (first < 0) begin first = c; $display("first difference in quarter %0d (%0d of its clock), pairs %b", c, q, d); end end end
            q = (q + 1) & 3;
        end
        if (skew != 0) $display("RESULT skew %0d ps: the phase was wrong at %0d of %0d edges of clk_2x with the old way, at %0d with the new", skew, wrong_o, mids, wrong_n);
        else $display("RESULT %s: seed %0d, start %0d: %0d of %0d quarters differ (pairs %b); the tag checks hit in %0d, %0d, %0d", bad ? "DIFFERENT" : "     SAME", seed0, start, bad, quarters, seen, hits[0], hits[1], hits[2]);
        $finish(0);
    end
endmodule
