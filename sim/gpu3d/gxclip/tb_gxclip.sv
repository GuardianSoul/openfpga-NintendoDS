// gpu3d_gxclip against ucode.py's clip (gen.py): the register file, the scalar MAC and the divider as gpu3d_gxeng gives them.
// -DCLU1: the small unit, gpu3d_gxclip1 (its mutants: GXCLIP1_x_MUT; the clocks by new vertices print at the end, compare with a run without)
// -DCLTU: gpu3d_gxclip1 CLTU, on cases of gen.py ... up; -DCLRF: CLRF, on cases of gen.py ... red; -DCLXY: CLXY, ... xyw
// -DROWS: the divider is gpu3d_gxfin's rows (gpu3d_gxeng FDIV): asked for (dr), 11 clocks a division, a vertex on them now and then
`timescale 1ns/1ps
module tb;
    logic clk = 0, rst = 1; always #5 clk = !clk;
    localparam [10:0] A_LA = 11'h171, A_LN = 11'h0E8, A_POOL = 11'h0E9, A_OCM = 11'h0EA, A_CATTR = 11'h0D3;
    logic [31:0] rf [0:2047];
    logic we = 0; logic [10:0] wa = 0; logic [31:0] wd = 0;
    logic [19:0] l_la = 0; logic [3:0] l_ln = 0; logic [1:0] l_cs = 0;
    logic run = 0, box = 0, fin, none, ovf, rd, cw, cw_n, mo, dr, dt, ds, dbusy;
    logic [10:0] ra, cwa; logic [9:0] rb; logic [31:0] qa, qb, cwd, mao, mbo, dden, dq; logic [63:0] acc, dnum;
    wire        rwe = we || cw;
    wire [10:0] rwa = cw ? cwa : wa;
    wire [31:0] rwd = cw ? cwd : wd;
`ifdef CLU1
    gpu3d_gxclip1
`else
    gpu3d_gxclip
`endif
        #(
`ifdef CLRF
        .CLRF(1'b1),
`endif
`ifdef CLXY
        .CLXY(1'b1),
`endif
`ifdef CLTU
        .CLTU(1'b1),
`endif
        .A_LA(A_LA), .A_LN(A_LN), .A_POOL(A_POOL), .A_OCM(A_OCM), .A_CATTR(A_CATTR)) u (
        .clk, .rst, .we(rwe), .wa(rwa), .wd(rwd), .l_la, .l_ln, .l_cs, .run, .box, .can(!we && !cw), .fin, .none, .ovf,
        .rd, .ra, .rb, .qa, .qb, .cw, .cw_n, .cwa, .cwd, .mo, .mao, .mbo, .acc, .dr, .dt, .ds, .dnum, .dden, .dbusy, .dq);
`ifdef ROWS
    logic own = 0, dst = 0; integer vx = 0, dn = 0, rs = 1;
    assign dbusy = dst ? dn != 0 : vx != 0 || !own;
    always @(posedge clk) begin
        if (vx != 0) vx <= vx - 1; else if (!own && !dr && $random(rs) % 8 == 0) vx <= 14;
        own <= !rst && (ds || dr || (dst ? !dt : own)); dst <= !rst && (ds || dst && !dt);
        if (ds) begin dn <= 11; dq <= dnum / {32'd0, dden}; end else if (dn != 0) dn <= dn - 1;
        if (!rst && ds && (!own || vx != 0)) begin $display("FAIL: operands on rows in use"); $finish; end
    end
`else
    gpu3d_gxdiv #(.SMALL(1'b1), .R4(1'b1)) d (.clk, .clk2(1'b0), .rst, .start(ds), .qb(2'd2), .num(dnum), .den(dden), .busy(dbusy), .q(dq));
`endif
    logic signed [31:0] ma, mb; logic signed [63:0] pr; logic m1 = 0, m2 = 0, cn = 0;
    always @(posedge clk) begin
        if (rwe) rf[rwa] <= rwd;
        qa <= rd ? rf[ra] : 32'hxxxxxxxx; qb <= rd ? rf[{1'b0, rb}] : 32'hxxxxxxxx;
        m1 <= mo; m2 <= m1; ma <= mao; mb <= mbo; pr <= ma * mb;
        if (m2) acc <= pr; else acc <= 64'hxxxxxxxxxxxxxxxx;
        cn <= cw_n;
        if (!rst && cw && !cn) begin $display("FAIL: a write not announced"); $finish; end
        if (ds && dbusy) begin $display("FAIL: a division beside another"); $finish; end
    end
    integer f, r, c = 0, bad = 0, i, k, n; integer cyc, tot [0:31], cnt [0:31];
    logic [31:0] h [0:8], v, w [0:8], e;
    task wr(input [10:0] a, input [31:0] x); begin @(negedge clk); we = 1; wa = a; wd = x; @(negedge clk); we = 0; end endtask
    function [3:0] kw(input integer s); kw = s < 4 ? 4'(s) : s < 7 ? 4'(s) : 4'(s + 1); endfunction
    initial begin
        for (i = 0; i < 32; i = i + 1) begin tot[i] = 0; cnt[i] = 0; end
        f = $fopen("cases.txt", "r");
        repeat (4) @(negedge clk); rst = 0;
        while (!$feof(f)) begin
            r = 0; for (i = 0; i < 9; i = i + 1) r = r + $fscanf(f, "%h", h[i]);
            if (r == 9) begin
                for (i = 0; i < 8; i = i + 1) for (k = 0; k < 9; k = k + 1) begin r = $fscanf(f, "%h", v); wr({2'b01, 5'(i), kw(k)}, v); end
                wr(A_OCM, h[4]); wr(A_CATTR, h[3] << 12); wr(A_LN, h[0]);
                l_ln = h[0]; l_cs = h[1]; box = h[2][0]; l_la = {h[8][4:0], h[7][4:0], h[6][4:0], h[5][4:0]};
                for (i = 0; i < 4; i = i + 1) wr(A_LA + 11'(i), {21'd0, 2'b01, h[5 + i][4:0], 4'd0});
                @(negedge clk); run = 1; cyc = 0;
                #1; while (!fin && cyc < 2000) begin @(negedge clk); cyc = cyc + 1; #1; end
                if (cyc >= 2000) begin $display("FAIL: case %0d hangs", c); $finish; end
                @(negedge clk); run = 0;
                r = $fscanf(f, "%h %h %h %h", w[0], w[1], w[2], w[3]);
                e = 0;
                if (none !== w[0][0] || ovf !== w[1][0]) begin e = 1; $display("case %0d: none %b ovf %b, want %b %b", c, none, ovf, w[0][0], w[1][0]); end
                n = w[2];
                if (!w[0][0] && !w[1][0]) begin
                    if (rf[A_LN] !== n || (rf[A_POOL] !== {21'd0, 2'b01, w[3][4:0], 4'd0})) begin
                        e = 1; $display("case %0d: ln %0d pool %h, want %0d %h", c, rf[A_LN], rf[A_POOL], n, w[3]); end
                    for (i = 0; i < n; i = i + 1) begin
                        r = $fscanf(f, "%h", v);
                        if (rf[A_LA + i][8:4] !== v[4:0]) begin e = 1; $display("case %0d: la %0d %h, want %h", c, i, rf[A_LA + i], v); end
                        for (k = 0; k < 9; k = k + 1) begin
                            r = $fscanf(f, "%h", w[k]);
                            // (the colors count from bit 12; a reused vertex keeps its own w)
                            if (k >= 4 && k < 7 ? rf[{2'b01, v[4:0], kw(k)}][31:12] !== w[k][31:12]
                                                : v[4:0] >= 8 && rf[{2'b01, v[4:0], kw(k)}] !== w[k]) begin
                                e = 1; $display("case %0d: entry %0d group %0d word %0d: %h, want %h", c, i, v, k, rf[{2'b01, v[4:0], kw(k)}], w[k]); end
                        end
                    end
                    i = rf[A_POOL][8:4] - (box ? 16 : 8); if (!h[2][0]) begin tot[i] = tot[i] + cyc; cnt[i] = cnt[i] + 1; end
                end
                bad = bad + e; c = c + 1;
                if (bad > 5) begin $display("FAIL"); $finish; end
            end
        end
        for (i = 0; i < 32; i = i + 1) if (cnt[i]) $display("%0d new vertices: %0d cases, %0d clocks", i, cnt[i], tot[i] / cnt[i]);
        $display("%0s: %0d cases, %0d differ", bad ? "FAIL" : "PASS", c, bad); $finish;
    end
endmodule
