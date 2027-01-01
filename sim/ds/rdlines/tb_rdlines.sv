// g3d_rdlines against its spec (rdlines.sh): random frames of composed lines with random leads (late lines
// included: lv_fin below the line), random late/undelivered pulses, frames without 3D. Checks every clock:
// udf_set == late || under, ld_le0 == (lead <= 0), ld_far == (lead > 46); at each frame_go, the next rdl is the frame's minimum lead clamped to 0..46
// (46 for a frame without composed 3D lines).
`timescale 1ns/1ps
module tb_rdlines;
    logic clk = 0, rst = 1, frame_go = 0, lv_go = 0, lv_on = 0, lv_late = 0, lv_under = 0;
    logic [9:0] lv_fin = 0, l3d_line = 0;
    logic [5:0] rdl; logic udf_set, ld_le0, ld_far;
    g3d_rdlines dut (.*);
    always #5 clk = ~clk;
    int seed = 1, frames = 2000, bad = 0, nmin = 0, n0 = 0, n46 = 0, nudf = 0, nfar = 0;
    int exp_min, exp_rdl, ld, c;
    bit on; int mode, base; int seen[47];
    initial begin
        void'($value$plusargs("seed=%d", seed)); void'($value$plusargs("frames=%d", frames));
        void'($urandom(seed));
        repeat (3) @(posedge clk); rst <= 0; exp_rdl = 46; exp_min = 46;
        for (int f = 0; f < frames; f++) begin
            on = $urandom_range(0, 9) != 0; mode = $urandom_range(0, 2); base = $urandom_range(1, 50);
            for (int l = 0; l < 192; l++) begin
                if (mode == 1) ld = base + int'($urandom_range(0, 20));     // a frame with time to spare: minimum near base
                else if (mode == 2) ld = $urandom_range(0, 40) == 0 ? -int'($urandom_range(1, 5)) : int'($urandom_range(10, 40));   // late lines only below 0
                else ld = $urandom_range(0, 3) == 0 ? int'($urandom_range(0, 8)) - 4 : int'($urandom_range(0, 70)) - 2;   // -4..66
                @(negedge clk);
                lv_go = 1; lv_on = on; l3d_line = l; lv_fin = 10'(l + ld);
                lv_late = on && ld < 1 && $urandom_range(0, 1); lv_under = on && $urandom_range(0, 30) == 0;
                if (on) begin c = ld < 0 ? 0 : ld > 46 ? 46 : ld; if (c < exp_min) exp_min = c; end
                @(posedge clk); #1;
                if (udf_set !== (lv_late || lv_under)) begin bad++; if (bad < 5) $display("FAIL udf f%0d l%0d", f, l); end
                if (udf_set) nudf++;
                if (ld_far !== (ld > 46)) begin bad++; if (bad < 5) $display("FAIL ld_far f%0d l%0d lead %0d", f, l, ld); end
                nfar += int'(ld_far);
                if (ld_le0 !== (ld <= 0)) begin bad++; if (bad < 5) $display("FAIL ld_le0 f%0d l%0d lead %0d", f, l, ld); end
                @(negedge clk); lv_go = 0; lv_late = 0; lv_under = 0;
                repeat ($urandom_range(0, 3)) @(posedge clk);
            end
            @(negedge clk); frame_go = 1; @(posedge clk); #1; frame_go = 0;
            exp_rdl = exp_min; exp_min = 46;
            if (rdl !== 6'(exp_rdl)) begin bad++; if (bad < 5) $display("FAIL rdl frame %0d: %0d, expected %0d", f, rdl, exp_rdl); end
            nmin++; if (exp_rdl == 0) n0++; if (exp_rdl == 46) n46++; seen[exp_rdl]++;
        end
        begin int nv = 0; foreach (seen[i]) if (seen[i]) nv++; $display("rdl values seen: %0d of 47", nv); end
        $display("%s: %0d frames (rdl 0 in %0d, 46 in %0d), %0d underflow pulses, %0d lines far ahead, %0d mismatches", bad || nfar < frames ? "FAIL" : "PASS", nmin, n0, n46, nudf, nfar, bad);
        $finish;
    end
endmodule
