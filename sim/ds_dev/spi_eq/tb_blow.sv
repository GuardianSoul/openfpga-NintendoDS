// nds_spi with BLOW against an earlier revision, the same random register traffic (also back to back and while busy) and memory timing for
// both. blow low: every output the same on every clock. blow on and off at random (+blow): the same (a flash read's unused write data aside) but for the microphone's answers, which
// are silent (800h) or, blowing, one of the noise's. Then a game's sampling at five rates in 12 and 8 bits: each answer near a limit, never
// the one before again, the side's changes a second. blow.sh; +dump=FILE writes the samples (blow_noise.py)
module tb_blow #(parameter int SEED = 1, parameter int N = 4000000);
    logic clk = 0; always #5 clk = !clk;
    logic rst = 1, tick = 0, io_req = 0, io_we = 0, boot = 0, half = 0, ack = 0, pen = 0, on = 0, line = 0;
    logic [3:0] be = 0; logic [31:0] wd = 0, fd = 0; logic [7:0] tx = 0, ty = 0; logic [13:0] kx = 14'h1000, ky = 14'h1000, ox = 8, oy = 8;
    logic [31:0] ra, rb; logic ia, ib, oa, ob, qa, qb, wa, wb, pa, pb; logic [1:0] ba, bb; logic [17:2] aa, ab; logic [7:0] da, db; logic [3:0] ea, eb;
    nds_spi_ref #(.FWR(1'b1), .TCQ(1'b1), .RDZ(1'b0)) u_a (.clk, .rst, .tick, .io_req, .io_we, .io_be(be), .io_wdata(wd), .io_rdata(ra), .irq(ia), .pwr_off(oa), .bl_off(ba), .fw_req(qa), .fw_addr(aa), .boot, .fw_half(half),
        .fw_ack(ack), .fw_rdata(fd), .fw_we(wa), .fw_wd(da), .fw_be(ea), .pen, .tx, .ty, .kx, .ky, .ox, .oy, .pen_down(pa));
    nds_spi #(.BLOW(1'b1), .FWR(1'b1), .TCQ(1'b1), .RDZ(1'b0)) u_b (.clk, .rst, .tick, .io_req, .io_we, .io_be(be), .io_wdata(wd), .io_rdata(rb), .irq(ib), .pwr_off(ob), .bl_off(bb), .fw_req(qb), .fw_addr(ab), .boot, .fw_half(half),
        .fw_ack(ack), .fw_rdata(fd), .fw_we(wb), .fw_wd(db), .fw_be(eb), .line, .blow(on), .pen, .tx, .ty, .kx, .ky, .ox, .oy, .pen_down(pb));
    int unsigned rng = 32'(SEED) * 2654435761 + 1;
    function automatic int unsigned rnd(); rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5; return rng; endfunction
    bit play = 0, samp = 0; initial play = $test$plusargs("blow");
    int cyc = 0, errs = 0, lat = 0, wt = 0, mics = 0, noisy = 0, reads = 0, writes = 0, xs = 0, ln = 0; logic [1:0] dev = 0, baud = 0; int left = 0, k = 0; logic [7:0] b;
    // the answer byte in the shift register is the microphone's: 1 its first, 2 its second (from the reference's own state)
    logic [1:0] ma = 0, mn = 0;             // (the read register is a clock behind)
    always @(posedge clk) ma <= mn;
    // (a power manager write and a flash byte on its way leave the shift register as it is)
    always @(posedge clk) if (u_a.f_take && !wa) mn <= 0;
        else if (u_a.go && !(u_a.n_dev == 0 && u_a.p_hold && !u_a.p_rd) && !(u_a.n_dev == 1 && u_a.f_hold) && u_a.n_dev != 3) mn <= u_a.n_dev == 2 && u_a.t_ctl[3:1] == 6 && u_a.t_pos inside {1, 2} ? u_a.t_pos : 0;
    always @(posedge clk) begin
        cyc++; tick <= !tick; ack <= 0; ln <= ln == 4259 ? 0 : ln + 1; line <= ln == 0;
        rst <= cyc < 8 || !samp && cyc % 1000003 < 3;
        if (qa && !ack) begin if (lat == 0) begin ack <= 1; fd <= rnd(); lat <= int'(rnd() % 300) * int'(rnd() % 4 == 0) + int'(rnd() % 30); if (wa) writes++; else reads++; end else lat <= lat - 1; end
        if (!samp) begin
            io_req <= 0; if (play && rnd() % 20000 == 0) on <= !on;
            if (wt != 0) wt--; else begin
                wt = int'(rnd() % 6);
                if (ra[7] && rnd() % 16 != 0) begin io_req <= 1; io_we <= 0; be <= 4'hF; end        // (busy: mostly polled, now and then written over)
                else begin
                    if (left == 0) begin left = 1 + int'(rnd() % 9); k = 0; dev = 2'(rnd() % 4); baud = 2'(rnd() % 4 == 0 ? rnd() : 0); boot <= rnd() % 4 == 0; half <= rnd() % 4 == 0; pen <= rnd() % 4 != 0; tx <= 8'(rnd()); ty <= 8'(rnd()); kx <= 14'(rnd()); oy <= 14'(rnd()); end
                    left--; k++;
                    b = 8'(rnd());
                    if (dev == 1 && k == 1) begin b = rnd() % 3 == 0 ? 8'h06 : rnd() % 2 == 0 ? 8'h0A : 8'h03; if (b == 8'h06) left = 0; end
                    if (dev == 1 && k == 2) b = 8'h03;
                    if (dev == 1 && k == 3) b = 8'hFE;
                    if (dev == 2 && rnd() % 2 == 0) b = rnd() % 2 == 0 ? 8'hE4 : 8'h80 | b;
                    if (dev == 2 && b[7:4] == 4'hE) mics++;
                    io_req <= 1; io_we <= 1; be <= rnd() % 32 == 0 ? 4'(rnd()) : 4'b0111; wd <= {8'd0, b, rnd() % 64 != 0, 1'(rnd()), 2'd0, left != 0, 1'b0, dev, 6'd0, baud}; xs++;
                end
            end
        end
        if ({ra[31:24], ra[15:0], ia, oa, ba, qa, wa, pa} !== {rb[31:24], rb[15:0], ib, ob, bb, qb, wb, pb} || (qa && ({aa, ea} !== {ab, eb} || (wa || !play && !samp) && da !== db))
            || ra[23:16] !== rb[23:16] && !((play || samp) && (ma == 1 && rb[23:16] inside {[8'h00:8'h07], [8'h78:8'h7F]} || ma == 2 && rb[18:16] == 0))) begin
            errs++; if (errs == 1) $display("ERROR first at clock %0d: %h %h", cyc, ra, rb); if (errs == 20) begin $display("BLOW FAIL"); $finish; end end
        if (ra[23:16] !== rb[23:16]) noisy++;
    end
    task put(input logic [31:0] d); @(posedge clk) begin io_req <= 1; io_we <= 1; be <= 4'b0111; wd <= d; end @(posedge clk) io_req <= 0; endtask
    task xfer(input logic [7:0] v, input bit hold, output logic [7:0] r);
        put({8'd0, v, 16'h8201 | 16'(hold) << 11}); repeat (3) @(posedge clk);
        while (rb[7]) begin @(posedge clk) begin io_req <= 1; io_we <= 0; end @(posedge clk) io_req <= 0; repeat (3) @(posedge clk); end
        r = rb[23:16];
    endtask
    task conv(input bit b8, output logic [11:0] r); logic [7:0] h, l; xfer(b8 ? 8'hEC : 8'hE4, 1, h); xfer(0, 1, h); xfer(0, 0, l); r = {h[6:0], l[7:3]}; endtask
    initial begin
        int rate [5] = '{60, 4000, 8000, 16000, 32000}; logic [11:0] v, q; int same, mid, turns, per, t0, n, fh; string f;
        wait (cyc >= N); @(posedge clk) samp = 1; io_req <= 0; repeat (3000) @(posedge clk); on = 0; fh = 0;
        put(32'h0000_0201); repeat (600) @(posedge clk);
        for (int i = 0; i < 40; i++) begin conv(i[0], v); if (v != 12'h800) begin errs++; $display("ERROR %h with no blow", v); end end
        on = 1; if ($value$plusargs("dump=%s", f)) fh = $fopen(f, "w");
        for (int m = 0; m < 2; m++) for (int i = 0; i < 5; i++) begin
            per = 67027964 / rate[i]; n = rate[i] < 100 ? 30 : rate[i] / 4; same = 0; mid = 0; turns = 0; conv(1'(m), q);
            for (int j = 0; j < n; j++) begin
                t0 = cyc; conv(1'(m), v); if (fh != 0) $fdisplay(fh, "%0d %0d %0d", m, rate[i], v);
                if (v == q) same++; if (v[11] != q[11]) turns++; q = v;
                if (!(v[11:8] inside {4'h0, 4'hF}) || m == 1 && v[3:0] != 0) mid++;
                while (cyc - t0 < per) @(posedge clk);
            end
            if (same != 0 || mid != 0) errs++;
            if (rate[i] >= 8000 && (turns * 4 < 600 || turns * 4 > 1300) || turns < 7) begin errs++; $display("ERROR the side"); end
            $display("  %0d bits at %0d Hz: %0d answers, %0d the same as the one before, %0d away from the limits, the side changes %0d times", m ? 8 : 12, rate[i], n, same, mid, turns);
        end
        on = 0; for (int i = 0; i < 40; i++) begin conv(i[0], v); if (v != 12'h800) begin errs++; $display("ERROR %h with no blow", v); end end
        if (play && noisy == 0) errs++;
        $display("BLOW %s: %0d clocks, %0d random transfers, %0d microphone conversions, %0d flash reads, %0d flash writes%s", errs == 0 ? "PASS" : "FAIL", N, xs, mics, reads, writes, play ? ", blowing on and off" : ", no blow"); $finish;
    end
endmodule
