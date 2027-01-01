// tb_gxcull: gpu3d_gxcull (CUL1: gpu3d_gxcull1) against gen.py's polygons, driven as gpu3d_gxeng CULU drives it: the vertices into the groups of a ring
// (0-7, a group taken again once every polygon that uses it has been released), the token queued up to nine clocks before the last vertex's
// first word, the last position word's land; the job of a polygon starts when its words are in and the last job has ended, takes the
// verdict when it comes, or ends without it (dead: the verdict that comes later is dropped).
`timescale 1ns/1ps
module tb_gxcull;
    logic clk = 0, rst = 1; always #5 clk = ~clk;
    logic we1 = 0, we2 = 0, push = 0, land = 0; logic [10:0] wa1 = 0, wa2 = 0; logic [31:0] wd1 = 0, wd2 = 0;
    logic [8:0] pg = 0; logic [1:0] pa = 0; wire vv, rej, fac;
    logic [2:0] owe = 0; logic out = 0, jend = 0, job = 0, st = 0;
    wire v_in = vv && owe == 0 && (out || st), v_new = v_in && !out;
`ifdef CUL1
    wire        w1 = we1 && wa1[10:7] == 4'b0100 && wa1[3:0] < 4'd4, w2 = we2 && wa2[10:7] == 4'b0100 && wa2[3:0] < 4'd4;
    wire [10:0] wa = w2 ? wa2 : wa1;
`ifdef CUF
    gpu3d_gxcull1 #(.FAST(1'b1)) dut (
`else
    gpu3d_gxcull1 dut (
`endif
        .clk, .rst, .we(w1 || w2), .wa({wa[6:4], wa[1:0]}), .wd(w2 ? wd2 : wd1), .push, .pg, .pa, .land, .dead(owe != 0 || out && jend),
        .take(v_in || vv && owe != 0), .vv, .rej, .fac);
    initial for (int j = 0; j < 16; j++) dut.u_jq.g_ml.mem[j] = 11'($urandom);          // (a group not queued yet: any, not x)
`else
    gpu3d_gxcull #(.G_P(4'd0)) dut (.clk, .rst, .we1, .wa1, .wd1, .we2, .wa2, .wd2, .push, .pg, .pa, .land, .dead(owe != 0 || out && jend),
        .take(v_in || vv && owe != 0), .vv, .rej, .fac);
`endif
    integer f, i, k, bad = 0, chk = 0, drops = 0, npoly = 0; longint clks = 0;
    logic [31:0] v [9]; integer nw, sw, at, dead, jl, gap, er, ef;
    // the polygons whose words are in, in order: expected verdict, dead, the job's clocks, its first vertex
    logic [2:0] fifo [0:15]; integer fl [0:15], fv [0:15]; integer fr = 0, rel = 0, landed = 0, deep = 0;
    integer cnt = 0, cl = 0;            // the running job's clocks
    logic [2:0] cur, old;
    logic got;
    always @(posedge clk) clks <= clks + 1;
    // the jobs
    always @(posedge clk) if (!rst) begin
        st <= 1'b0;
        if (st) begin
            out <= !v_new; got <= v_new; jend <= 1'b0;
            owe <= owe + 3'(out && !v_in) - 3'(vv && owe != 0);
            if (out && !v_in) drops <= drops + 1;
        end else begin
            if (v_in) begin out <= 1'b0; got <= 1'b1; end
            owe <= owe - 3'(vv && owe != 0);
        end
        if (owe == 7 && st && out && !v_in) begin $display("FAIL: more verdicts owed than the engine counts"); $finish; end
        if (v_in && st && out) chk <= chk + 1;                    // the last job's, ended (dead), as the next begins
        if (v_in && !(st && out)) begin                          // the running job's (or the ended one's, dead)
            chk <= chk + 1;
            if (!cur[2] && {rej, fac} !== cur[1:0]) begin bad <= bad + 1; if (bad < 5) $display("polygon %0d: rej fac %b%b, model %b", rel, rej, fac, cur[1:0]); end
        end
        if (!job && !st && landed > fr) begin st <= 1'b1; job <= 1'b1; cur <= fifo[fr % 16]; cl <= fl[fr % 16]; fr <= fr + 1; cnt <= 0; end
        else if (job) begin
            cnt <= cnt + 1;
            if (!st && cnt >= cl && (cur[2] || got)) begin job <= 1'b0; jend <= 1'b1; rel <= rel + 1; end
        end
    end
    integer nv = 0, g [3], t;
    initial begin
        f = $fopen("polys.txt", "r"); repeat (4) @(posedge clk); #1 rst = 0;
        while ($fscanf(f, "%d %d %h %h %h %h %h %h %h %h %h %d %d %d %d %d %d", nw, sw, v[0], v[1], v[2], v[3], v[4], v[5], v[6], v[7], v[8], at, dead, jl, gap, er, ef) == 17) begin
            repeat (gap) @(posedge clk);
            #1;
            fifo[npoly % 16] = {dead[0], er[0], ef[0]}; fl[npoly % 16] = jl; fv[npoly % 16] = nv + nw - 3;
            for (k = 0; k < nw; k++) begin
                while (rel < npoly && nv - fv[rel % 16] >= 8 || npoly - rel >= 8) begin @(posedge clk); #1; end
                if (k == nw - 1) begin
                    g[0] = (nv - 2) & 7; g[1] = (nv - 1) & 7; g[2] = nv & 7;
                    push = 1; pg = sw ? {3'(g[2]), 3'(g[0]), 3'(g[1])} : {3'(g[2]), 3'(g[1]), 3'(g[0])}; pa = at;
                    t = $urandom % 10; if (t != 0) begin @(posedge clk); #1; push = 0; repeat (t - 1) @(posedge clk); #1; end
                    if (npoly - rel > deep) deep = npoly - rel;
                end
                for (i = 0; i < 4; i++) begin
                    if (npoly % 2) begin we1 = 1; we2 = 0; wa1 = 11'h200 + 16 * (nv & 7) + i; wd1 = i == 2 ? 32'hDEAD : v[3 * k + (i == 3 ? 2 : i)]; end
                    else begin we2 = 1; we1 = 0; wa2 = 11'h200 + 16 * (nv & 7) + i; wd2 = i == 2 ? 32'hDEAD : v[3 * k + (i == 3 ? 2 : i)]; end
                    land = k == nw - 1 && i == 3; @(posedge clk); #1; push = 0;
                end
                we1 = 0; we2 = 0; land = 0; nv = nv + 1;
            end
            npoly = npoly + 1; landed = npoly;
        end
        repeat (4000) @(posedge clk);
        $display("gxcull: %0d polygons, up to %0d before the oldest one's job had ended; %0d verdicts taken, %0d dropped, %0d differ, %0d clocks", npoly, deep, chk, drops, bad, clks);
        if (bad != 0 || rel != npoly || chk + drops != npoly) $display("FAIL"); else $display("PASS");
        $finish;
    end
    integer still = 0;                  // the clocks a job has waited
    always @(posedge clk) begin
        still <= job && cnt > cl ? still + 1 : 0;
        if (still > 2000) begin $display("FAIL: polygon %0d waits for its verdict", rel); $finish; end
    end
endmodule
