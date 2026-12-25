// sim/gpu3d/front_eq: gpu3d_gxfront SRCH1 against the same module without it, every output in every clock, on one random list of
// words: packed words of any four bytes (zero bytes anywhere, unknown commands), their parameters, command ports, GXSTAT and
// DISP_1DOT_DEPTH writes, partial and out-of-range writes. The writer is nds_gpu3d's port: it holds a word until wr_wait falls, the
// next one comes in the clock after at the earliest, and two words are taken MIND clocks apart or more. nds_gpu3d keeps 2: a word
// without entries leaves the port in the clock it is taken, and the port's registers take the next one in the clock after it
// (posted words: 4, GX_EFLOOR). MIND 1 puts two words into neighboring clocks, which the form without SRCH1 does not allow with PRE.
// OFF 1: POWCNT1's geometry bit also falls while a word is staged. The port then lets go of the word and its data change under the
// entries still to be written (the module's own check says so: run with +verilator+noassert); wr_ents is not compared there
// The engine side pops at a rate that changes: at once, seldom, not at all until the entry RAM is full
`timescale 1ns/1ps
module fr #(parameter bit S = 0, parameter int EAW = 10, parameter bit OFF = 0) (
    input logic clk, rst, tick, geom_en, vblank, wr_req, input logic [3:0] wr_be, input logic [9:2] wr_addr, input logic [31:0] wr_data,
    input logic [EAW-1:0] e_addr, dp, output logic wr_wait, output logic [EAW-1:0] mx, output logic full, idle, output logic [255:0] o);
    logic [20:0] pre; logic wr_ngo, zdw, flush_req, irq, dma_low, gx_stall, test_exec, dbg_stall, dbg_apply, dg_full, dg_exec, e_avail, e_more;
    logic [2:0] wr_ents; logic [31:0] gxstat; logic [23:0] zerodot; logic [39:0] e_data; logic [12:0] dg_used;
    gpu3d_gxpre #(.SRCH1(S)) u_pre (.d(wr_data), .pre);
    gpu3d_gxfront #(.EAW(EAW), .CHEAP(1'b1), .DSCOST(1'b1), .PRE(1'b1), .SRCH1(S)) u (.clk, .rst, .tick, .geom_en, .vblank, .wr_req, .wr_be, .wr_addr, .wr_data, .wr_pre(pre),
        .wr_wait, .wr_ngo, .wr_ents, .gxstat, .zerodot, .zdw, .flush_req, .irq, .dma_low, .gx_stall, .e_addr, .e_data, .mx, .dp,
        .oc_valid(1'b0), .oc_rej(1'b0), .oc_quad(1'b0), .test_exec, .dbg_stall, .dbg_apply, .dg_full, .dg_used, .dg_exec, .e_avail, .e_pop(1'b0), .e_more,
        .sp_wack(1'b0), .sp_wdrained(1'b1), .sp_rack(1'b0), .sp_rvalid(1'b0));
    assign full = u.e_full; assign idle = !u.act;
    // wr_ents is read in the clock the write completes, the entry RAM's data in the clock it is written
    assign o = 256'({wr_wait, wr_ngo, wr_req && !wr_wait && (geom_en || !OFF) ? wr_ents : 3'd0, gxstat, zerodot, zdw, flush_req, irq, dma_low, gx_stall, e_data, 10'(mx), test_exec,
                     dbg_stall, dbg_apply, dg_full, dg_used, dg_exec, e_avail, e_more, u.ram_we, u.ram_we ? u.ram_wd : 40'd0, u.st_a, u.st_w});
endmodule

module tb_front_eq;
    parameter int EAW = 10; parameter int MIND = 2; parameter bit OFF = 0;
    logic clk = 0, rst = 1; always #5 clk = !clk;
    logic tick = 0, geom_en = 1, vblank = 0, wr_req = 0; logic [3:0] wr_be = 4'hF; logic [9:2] wr_addr = 0; logic [31:0] wr_data = 0;
    logic [EAW-1:0] e_addr = 0, dp = 0, mxa, mxb; logic wa, wb, fa, fb, ia, ib; logic [255:0] oa, ob;
    fr #(0, EAW, OFF) a (.clk, .rst, .tick, .geom_en, .vblank, .wr_req, .wr_be, .wr_addr, .wr_data, .e_addr, .dp, .wr_wait(wa), .mx(mxa), .full(fa), .idle(ia), .o(oa));
    fr #(1, EAW, OFF) b (.clk, .rst, .tick, .geom_en, .vblank, .wr_req, .wr_be, .wr_addr, .wr_data, .e_addr, .dp, .wr_wait(wb), .mx(mxb), .full(fb), .idle(ib), .o(ob));
    int unsigned r; function automatic int unsigned rnd(input int unsigned m); r = r * 1664525 + 1013904223; return (r >> 8) % m; endfunction
    function automatic int np(input logic [7:0] c);
        case (c) 8'h10, 8'h12, 8'h13, 8'h14, 8'h20, 8'h21, 8'h22, 8'h24, 8'h25, 8'h26, 8'h27, 8'h28, 8'h29, 8'h2A, 8'h2B, 8'h30, 8'h31, 8'h32, 8'h33, 8'h40, 8'h50, 8'h60, 8'h72: return 1;
            8'h16, 8'h18: return 16; 8'h17, 8'h19: return 12; 8'h1A: return 9; 8'h1B, 8'h1C, 8'h70: return 3; 8'h23, 8'h71: return 2; 8'h34: return 32; default: return 0; endcase
    endfunction
    localparam logic [7:0] CMD [24] = '{8'h10, 8'h11, 8'h12, 8'h13, 8'h15, 8'h15, 8'h41, 8'h41, 8'h1B, 8'h1C, 8'h20, 8'h21, 8'h22, 8'h23, 8'h24, 8'h40, 8'h41, 8'h11, 8'h70, 8'h71, 8'h72, 8'h34, 8'h16, 8'h50};
    longint cyc = 0, bad = 0, n_off = 0, n_acc = 0, n_ent = 0, n_full = 0, n_none = 0, n_multi = 0, n_zero = 0, n_b2b = 0, n_dist3 = 0, n_words [5];
    logic [7:0] q [$]; int left = 0, since = 99, gap = 0, rate = 0, rt = 0; int hist [8];
    longint cycles; int seed;
    initial begin
        if (!$value$plusargs("cycles=%d", cycles)) cycles = 1000000; if (!$value$plusargs("seed=%d", seed)) seed = 1; r = 32'(seed) * 32'd2654435761;
        foreach (n_words[i]) n_words[i] = 0; foreach (hist[i]) hist[i] = 0;
    end
    // the next word: a parameter while the packed word asks for one, else a new one
    function automatic void next_word();
        automatic int k; wr_be = 4'hF;
        if (left > 0 && rnd(40) != 0) begin                                  // (now and then something else between a word's parameters)
            wr_addr = 8'h00 + 8'(rnd(16)); wr_data = {8'(rnd(256)), 8'(rnd(256)), 8'(rnd(256)), 8'(rnd(256))}; left--; n_words[0]++; return;
        end
        k = int'(rnd(20));
        if (k == 0 || left > 0) begin                                          // a command port, or a write that is none
            case (rnd(6)) 0: begin wr_addr = 8'h80; wr_data = {rnd(4) == 0 ? 2'(rnd(4)) : 2'd0, 14'd0, 1'(rnd(3) == 0), 15'd0}; end
                1: begin wr_addr = 8'h84; wr_data = rnd(32'h7FFFFFFF); end
                2: begin wr_addr = 8'(rnd(256)); wr_be = 4'(rnd(15)); wr_data = rnd(32'h7FFFFFFF); end
                3: begin wr_addr = 8'h73 + 8'(rnd(13)); wr_data = rnd(32'h7FFFFFFF); end
                default: begin wr_addr = 8'h10 + 8'(rnd(8'h63)); wr_data = rnd(32'h7FFFFFFF); end endcase
            n_words[1]++; return;
        end
        wr_addr = 8'(rnd(16)); wr_data = 0;
        if (k == 1) wr_data = {8'(rnd(256)), 8'(rnd(256)), 8'(rnd(256)), 8'(rnd(256))};             // any four bytes
        else if (k > 2) for (int i = 0; i < 4; i++) if (rnd(4) != 0) wr_data[8*i +: 8] = k > 12 && rnd(3) != 0 ? 8'h15 : CMD[rnd(24)];
        for (int i = 0; i < 4; i++) left += np(wr_data[8*i +: 8]);
        n_words[wr_data == 0 ? 3 : 2]++;
    endfunction
    always @(posedge clk) begin
        cyc <= cyc + 1; tick <= !tick; vblank <= 1'b0; e_addr <= EAW'(rnd(1 << EAW));
        if (cyc == 20) rst <= 1'b0;
        if (cyc > 25) begin
            if (rnd(4000) == 0) vblank <= 1'b1;
            // the engine
            if (rt == 0) begin rate = int'(rnd(5)); rt = 500 + int'(rnd(rate == 4 ? 9000 : 6000)); end else rt--;
            if (dp != mxa && (rate == 0 || rate == 1 && rnd(3) == 0 || rate == 2 && rnd(12) == 0 || rate == 3 && rnd(40) == 0)) dp <= dp + 1'b1;
            if (fa && !ia) n_full++;
            // the writer
            since <= since + 1;
            if (wr_req) begin
                if (ia && since > 90) since <= 1;                             // (taken in this clock: counted from here)
                if (!wa) begin
                    n_acc++; wr_req <= 1'b0; gap = rnd(3) == 0 ? int'(rnd(12)) : rnd(200) == 0 ? 1500 : 0;
                    if (ia) begin n_none++; if (since > 90) since <= 1; end
                    if (gap == 0 && (ia ? MIND <= 1 : since >= MIND)) begin next_word(); wr_req <= 1'b1; since <= 99; n_b2b++; end      // GX_NOGAP: the next word in the clock after
                end
            end else if (gap > 0) gap--;
            else if (since + 1 >= MIND) begin
                if (rnd(3000) == 0 && ia) geom_en <= !geom_en; else if (!geom_en && rnd(30) == 0) geom_en <= 1'b1;
                else begin if (since < 90 && since + 1 == MIND) n_dist3++; next_word(); wr_req <= 1'b1; since <= 99; end
            end
            if (OFF) begin
                if (geom_en ? !ia && rnd(300) == 0 : rnd(12) == 0) begin geom_en <= !geom_en; if (geom_en) n_off++; end
            end
            if (oa !== ob) begin
                bad <= bad + 1;
                if (bad < 4) $display("cycle %0d: different: old %h new %h (word %h at %h)", cyc, oa, ob, wr_data, wr_addr);
            end
            if (a.u.ram_we) n_ent++;
        end
        if (cyc >= cycles || bad > 20) begin
            $display("front_eq EAW %0d MIND %0d seed %0d: %0d clocks, %0d words (%0d parameters, %0d ports and others, %0d packed, %0d all-zero), %0d without entries, %0d entries, %0d followed at once, %0d taken %0d clocks apart, %0d clocks held by a full entry RAM, turned off and on %0d times while a word was staged: %0d different %s",
                EAW, MIND, seed, cyc, n_acc, n_words[0], n_words[1], n_words[2], n_words[3], n_none, n_ent, n_b2b, n_dist3, MIND, n_full, n_off, bad, bad == 0 ? "EQUIVALENT" : "DIFFERENT");
            $finish;
        end
    end
endmodule
