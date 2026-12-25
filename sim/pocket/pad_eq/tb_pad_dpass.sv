// psx_pocket_pad's dpad_pass: with it 0 every output as REF's on every clock; with it 1 a plain model of what the game must see (SELECT
// + a D-pad direction at once, every combo of the core as before)
`timescale 1ns/1ps
module tb_pad_dpass;
    logic clk = 0; always #5 clk = !clk;
    logic reset_n = 0, den = 0; logic [15:0] keys = 0; logic [4:0] div = 0; logic [5:0] cen = 6'h3F;
    wire tick = &div; always @(posedge clk) div <= div + 1'b1;
    wire [15:0] b0, br, b1; wire [5:0] c0, cr, c1; wire [3:0] d0, dr, d1, k0, kr, k1; wire s0, sr, s1;
    psx_pocket_pad     u0 (.clk1x(clk), .reset_n, .apf_keys(keys), .tick, .combo_enable(cen), .dpad_combo_enable(den), .dpad_pass(1'b0), .buttons(b0), .combos(c0), .dpad_combos(d0), .start_combo(s0), .docked(k0));
    psx_pocket_pad_ref ur (.clk1x(clk), .reset_n, .apf_keys(keys), .tick, .combo_enable(cen), .dpad_combo_enable(den), .buttons(br), .combos(cr), .dpad_combos(dr), .start_combo(sr), .docked(kr));
    psx_pocket_pad     u1 (.clk1x(clk), .reset_n, .apf_keys(keys), .tick, .combo_enable(cen), .dpad_combo_enable(den), .dpad_pass(1'b1), .buttons(b1), .combos(c1), .dpad_combos(d1), .start_combo(s1), .docked(k1));
    int unsigned rs = 32'd777; function automatic int rnd(int m); rs = rs * 32'd1664525 + 32'd1013904223; return (rs >> 8) % m; endfunction
    longint n = 0, bad0 = 0, bad1 = 0, early = 0, walk = 0, after = 0, both = 0;
    // the model, once a frame: SELECT's press, let through by a new direction unless a combo came first
    logic [15:0] kq = 0; logic thru = 0, cmb = 0, kick;
    logic [15:0] nk;
    task automatic frame;
        logic sel, ck; logic [3:0] fresh;
        nk = keys;
        if (rnd(3) == 0) nk[14] = keys[14] ? rnd(5) != 0 : rnd(2) == 0;
        if (rnd(4) == 0) nk[3:0] = rnd(2) == 0 ? 4'd0 : 4'(1 << rnd(4));
        if (rnd(6) == 0) nk[9:4] = rnd(2) == 0 ? 6'd0 : 6'(1 << rnd(6));
        nk[15] = rnd(40) == 0;
        if (rnd(300) == 0 && !nk[14] && !keys[14]) begin den = !den; cen = rnd(3) == 0 ? 6'h3C : 6'h3F; end
        keys = nk;
        repeat (6) @(negedge clk);
        fresh = nk[3:0] & ~kq[3:0]; sel = nk[14];
        ck = |({nk[5], nk[6], nk[4], nk[7], nk[9], nk[8]} & cen) || den && (|nk[3:0] || nk[15]);
        if (!sel) begin thru = 0; cmb = 0; end
        else begin
            if (!kq[14]) begin thru = 0; cmb = 0; end
            kick = |fresh && !ck && !cmb && !den;
            if (kick) thru = 1;
            if (kick && kq[14]) early++; if (kick && !kq[14]) both++;
            if (ck && !thru) cmb = 1;
            // let through: the game has SELECT and the D-pad; not: as REF, which knows nothing of the direction
            if (thru && (!b1[14] || b1[3:0] != nk[3:0])) begin bad1++; if (bad1 < 6) $display("frame %0d: keys %h buttons %h", n, nk, b1); end
            if (!thru && !b0[14] && b1[14]) begin bad1++; if (bad1 < 6) $display("frame %0d: SELECT too early, keys %h", n, nk); end
            if (!thru && !b0[14] && (c1 != c0 || d1 != d0 || s1 != s0)) begin bad1++; if (bad1 < 6) $display("frame %0d: combos %h/%h", n, c1, c0); end
            if (!thru && |c1 && |nk[3:0]) walk++;
            if (cmb && |fresh) after++;
        end
        kq = nk; n++;
    endtask
    always @(negedge clk) if (reset_n && {b0, c0, d0, s0, k0} !== {br, cr, dr, sr, kr}) bad0++;
    initial begin
        repeat (4) @(negedge clk); reset_n = 1;
        while (n < 300000) begin wait (div == 2); @(negedge clk); frame; wait (div > 20); end
        $display("%s: %0d frames; off against REF %0d, on against the model %0d; let through %0d (same frame %0d), combos while walking %0d, a direction after a combo %0d",
                 bad0 == 0 && bad1 == 0 && early > 0 && both > 0 && walk > 0 && after > 0 ? "PASS" : "FAIL", n, bad0, bad1, early, both, walk, after);
        $finish;
    end
endmodule
