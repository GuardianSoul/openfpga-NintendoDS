// sound.sv RUN1 (the run state in one M10K, docs/results/room-sound-20261231) against the engine before it: tm/tb_snd_tm.sv's traffic into three
// engines with the Pocket build's settings, every output compared on every clock: 0 the reference (old_sound, run.sh), 1 this tree's without RUN1, 2 with it
//   +seed=N +cycles=N +calm=1 +slow=1: as there. +ce=0: ce 1; 1: ce at random, half the clocks; 2: every second clock
// Resets also come within the three clocks in which an entry's last rows are written, and the runs count the ARM7's accesses there
`timescale 1ns/1ps
module tb_snd_run1 #(parameter integer TM = 63, parameter bit CAP_DS = 1, parameter integer HOLD_DS = 2, parameter bit PAN_W0 = 1);
    logic clk = 0; always #5 clk = !clk;
    logic ce = 1, rst = 1, tick = 0, power = 1, rq = 0, rw = 0, mack = 0; logic [1:0] rs = 0; logic [8:0] ra = 0; logic [31:0] rd = 0, mrd = 0;
    wire ak [3], mq [3], mw [3], ov [3], op [3], orr [3], lt [3]; wire [31:0] rr [3], md [3]; wire [24:0] ma [3];
    wire [15:0] ol [3], orx [3]; wire [9:0] dl [3], dr [3];
    genvar g;
    old_sound #(.CAPTURE(1'b1), .CAP_DS(CAP_DS), .HOLD_DS(HOLD_DS), .PAN_W0(PAN_W0), .BUSY_RAM(1'b1), .SHORT_DS(1'b1), .LAST_DS(1'b1), .NM(1'b1), .TM(TM)) s0 (.clk, .ce, .rst, .tick, .power,
            .reg_req(rq), .reg_we(rw), .reg_size(rs), .reg_addr(ra), .reg_wdata(rd), .reg_ack(ak[0]), .reg_rdata(rr[0]),
            .mem_req(mq[0]), .mem_we(mw[0]), .mem_addr(ma[0]), .mem_wdata(md[0]), .mem_ack(mack), .mem_rvalid(mack && !mw[0]), .mem_rdata(mrd),
            .out_valid(ov[0]), .out_pre(op[0]), .out_l(ol[0]), .out_r(orx[0]), .dac_l(dl[0]), .dac_r(dr[0]), .overrun(orr[0]), .late(lt[0]));
    generate for (g = 1; g < 3; g++) begin : u
        sound #(.CAPTURE(1'b1), .CAP_DS(CAP_DS), .HOLD_DS(HOLD_DS), .PAN_W0(PAN_W0), .BUSY_RAM(1'b1), .SHORT_DS(1'b1), .LAST_DS(1'b1), .NM(1'b1), .TM(TM), .RUN1(g == 2)) s (.clk, .ce, .rst, .tick, .power,
            .reg_req(rq), .reg_we(rw), .reg_size(rs), .reg_addr(ra), .reg_wdata(rd), .reg_ack(ak[g]), .reg_rdata(rr[g]),
            .mem_req(mq[g]), .mem_we(mw[g]), .mem_addr(ma[g]), .mem_wdata(md[g]), .mem_ack(mack), .mem_rvalid(mack && !mw[0]), .mem_rdata(mrd),
            .out_valid(ov[g]), .out_pre(op[g]), .out_l(ol[g]), .out_r(orx[g]), .dac_l(dl[g]), .dac_r(dr[g]), .overrun(orr[g]), .late(lt[g]));
    end endgenerate
    wire is_cnt = !ra[8] && ra[3:2] == 2'd0;
    longint n = 0, cycles = 3000000, bad = 0, n_rd = 0, n_on = 0, n_out = 0, n_loud = 0, n_mem = 0, n_rst = 0; int slow = 0, calm = 0, setup = 0; int seed = 1, lat = 0, gap = 0, tk = 0;
    wire [2:1] d;
    generate for (g = 1; g < 3; g++) begin : c
        assign d[g] = {ak[0], mq[0], mw[0], ov[0], op[0], orr[0], lt[0], ol[0], orx[0], dl[0], dr[0]} !== {ak[g], mq[g], mw[g], ov[g], op[g], orr[g], lt[g], ol[g], orx[g], dl[g], dr[g]}
            || (mq[0] && {ma[0], mw[0] ? md[0] : 32'd0} !== {ma[g], mw[g] ? md[g] : 32'd0}) || (ak[0] && !rw && rr[0] !== rr[g]);
    end endgenerate
    wire dif = d != 0;
    // what the three paths are asked in this run: the end test, by result; the clamp, also at the loop point; a start's second fill,
    // a fill at the end of the sample, a capture word
    longint q_end [2], q_clamp = 0, q_cloop = 0, q_f2 = 0, q_fend = 0, q_cap = 0, q_full = 0; initial q_end = '{0, 0};
    always @(posedge clk) if (!rst && ce) begin
        if (u[2].s.ita_go && u[2].s.f_fmt != 2'd3) q_end[u[2].s.past_end]++;
        if (u[2].s.c_late) begin q_clamp++; if (u[2].s.lsv_q) q_cloop++; end
        if (u[2].s.fill_go) begin if (u[2].s.fills == 2'd1) q_f2++; if (u[2].s.roff_end) q_fend++; end
        if (u[2].s.cfl_go) q_cap++;
        if (u[2].s.st == u[2].s.S_FILL && u[2].s.q_cnt == 5'd16) q_full++;
    end
    // TM 8: fills that loop back by the burst from there, a capture unit's return to its first word, one-shot ends. TM 16: end tests by
    // the state before, silent channels that may hold, zeroed and held
    longint q_lb [5], q_cl = 0, q_sk = 0, q_from [4], q_zero = 0, q_held = 0; logic [4:0] st_q = 0; initial begin q_lb = '{0, 0, 0, 0, 0}; q_from = '{0, 0, 0, 0}; end
    always @(posedge clk) if (!rst && ce) begin
        st_q <= u[2].s.st;
        if (u[2].s.fill_go) begin if (u[2].s.roff_lp) q_lb[u[2].s.burst]++; if (u[2].s.fill_skip) q_sk++; end
        if (u[2].s.cfl_go && u[2].s.roff_lp) q_cl++;
        if (u[2].s.ita_go && u[2].s.f_fmt != 2'd3) case (st_q)
            u[2].s.S_CH: q_from[0]++; u[2].s.S_FILL: q_from[1]++; u[2].s.S_ITB: q_from[2]++; u[2].s.S_ITC: q_from[3]++; default: begin bad++; $display("ERROR: S_ITA from state %0d", st_q); end
        endcase
        if (u[2].s.zl_q) if (u[2].s.past_st) q_held++; else q_zero++;
    end
    always @(posedge clk) begin
        n <= n + 1;
        if (n > 2 && dif) begin bad++; if (bad <= 5) $display("clock %0d: differ %b (ack %b/%b addr %h read %h/%h out %h/%h mem %b/%b %h/%h)", n, d, ak[0], ak[2], ra, rr[0], rr[2], {ol[0], orx[0]}, {ol[2], orx[2]}, mq[0], mq[2], ma[0], ma[2]); end
        if (ce && ak[0] && !rw) n_rd++;
        if (ce && ak[0] && rw && is_cnt && rs == 2 && rd[31]) n_on++;
        if (ce && ov[0]) begin n_out++; if (ol[0] != 0 || orx[0] != 0) n_loud++; end
        if (ce && mack) n_mem++;
    end
    // the three clocks behind a store: how often an access of the ARM7 waits there or is served there, and a reset falls there
    wire bg = u[2].s.g_r1.sto_on, bg_cap = u[2].s.g_r1.sto_ent[4];
    longint q_bg [2], q_bgr [2], q_bgs = 0, q_bgl = 0, q_bgx [2]; logic rst_q = 1; initial begin q_bg = '{0, 0}; q_bgr = '{0, 0}; q_bgx = '{0, 0}; end
    always @(posedge clk) if (ce) begin
        rst_q <= rst;
        if (bg && !rst) begin q_bg[bg_cap]++; if (rq) q_bgr[bg_cap]++; if (u[2].s.st == u[2].s.S_REG || u[2].s.st == u[2].s.S_REG2) q_bgs++; if (u[2].s.st == u[2].s.S_LOAD) q_bgl++; end
        if (bg && rst && !rst_q) q_bgx[bg_cap]++;
    end
    function automatic int r(int m); return int'($urandom_range(m - 1)); endfunction
    // accesses as an ARM7 makes them: held until the ack, one at a time
    int cem = 0;
    always @(negedge clk) begin
        if (ce) begin      // the inputs change behind the engine's clocks only
        // memory: the parent's: a request is held until its ack, a read's data comes with it
        mack = 0;
        if (rst || !mq[0]) lat = slow == 0 ? r(12) : r(500) == 0 ? 30000 : r(100);
        else if (lat != 0) lat--;
        else begin mack = 1; mrd = (32'({ma[0], 2'b00}) * 32'h9E37_79B1) ^ 32'({ma[0]}); if (ma[0][3:0] == 0) mrd = {9'd0, 7'(r(88)), 16'(r(65536))}; lat = slow == 0 ? r(12) : r(500) == 0 ? 30000 : r(100); end
        // a step every 2,048 clocks, now and then early
        tick = 0; if (tk == 0) begin tick = !rst; tk = calm != 0 ? 1100 + r(300) : r(40) == 0 ? 700 + r(1300) : 2047; end else tk--;
        if (r(200000) == 0) power = !power;
        if (rst) begin rq = 0; if (gap == 0) begin rst = 0; gap = 400; end else gap--; end
        else if (rq) begin if (ak[0]) begin rq = 0; gap = setup < 48 ? 2 : calm != 0 ? r(3000) : r(3) == 0 ? r(4) : r(600); end end
        else if (gap != 0) gap--;
        else if (r(3000) == 0 && calm == 0) begin rst = 1; gap = 5; n_rst++; end
        else begin
            int k, c; k = r(100); c = r(16); if (calm != 0 && k >= 86 && k < 90) k = 0;
            if (setup < 48) begin k = setup < 16 ? 60 : setup < 32 ? 70 : 80; c = setup % 16; setup++; end rq = 1; rw = r(3) != 0; rs = 2'(r(3)); rd = $urandom;
            if (k < 55) begin                                    // SOUNDxCNT: starts, stops, the same bit written again, single bytes
                ra = {1'b0, 4'(c), 4'd0};
                rd = {1'(r(4) != 0), 2'(r(4)), 2'(r(3)), 3'(r(8)), 1'b0, 7'(r(128)), 1'(r(2)), 5'd0, 2'(r(4)), 1'b0, 7'(64 + r(64))};
                if (rs == 1) ra[1] = r(4) != 0; else if (rs == 0) ra[1:0] = r(3) != 0 ? 2'd3 : 2'(r(4));
            end else if (k < 65) begin ra = {1'b0, 4'(c), 4'd4}; rd = {8'h02, 24'($urandom) & 24'h3F_FFFC}; rs = 2; end
            else if (k < 75) begin ra = {1'b0, 4'(c), 4'd8}; rd = {16'(r(2) != 0 ? 8 + r(24) : r(4)), 16'hFFFF - 16'(100 + r(1500))}; rs = 2; end      // (loop starts of 8 words and more, too: bits 15:3)
            else if (k < 85) begin ra = {1'b0, 4'(c), 4'd12}; rd = 32'(calm != 0 ? 1 + r(12) : r(24)); rs = 2; end      // short samples: one-shots end soon
            else if (k < 90) begin ra = 9'h100; rd = {16'd0, 1'(r(10) != 0), 1'b0, 2'(r(4)), 4'(r(16)), 1'b0, 7'(r(128))}; rs = 2; end
            else if (k < 93) begin ra = 9'h108; rs = 1; rd = {2{1'(r(2)), 3'd0, 4'(r(16)), 1'(r(2)), 3'd0, 4'(r(16))}}; end
            else if (k < 97) begin ra = {4'h1, 1'b1, 1'(r(2)), 1'b0, 2'b00} | 9'h110; rd = {8'h02, 24'($urandom) & 24'h3F_FFFC}; if (r(2) != 0) begin ra[2] = 1'b1; rd = 32'(1 + r(40)); end rs = 2; end
            else ra = 9'(r(72) * 4);
            // read and write lanes: aligned to the size
            if (rs == 2) ra[1:0] = 2'd0; else if (rs == 1) ra[0] = 1'b0;
        end
        if (!rst && bg && calm == 0 && r(1500) == 0) begin rst = 1; rq = 0; gap = r(2) != 0 ? 5 : r(3); n_rst++; end      // (a reset of 1 to 6 clocks)
        end
        ce = cem == 0 || (cem == 1 ? r(2) != 0 : !ce);
    end
    initial begin
        void'($value$plusargs("seed=%d", seed)); void'($value$plusargs("cycles=%d", cycles)); void'($value$plusargs("calm=%d", calm)); void'($value$plusargs("slow=%d", slow)); void'($value$plusargs("ce=%d", cem)); void'($urandom(seed)); gap = 5;
        wait (n >= cycles);
        $display("%s: %0d clocks, %0d reads, %0d starts, %0d outputs (%0d not silent), %0d memory words, %0d resets, %0d clocks differ",
                 bad == 0 && n_rd > 500 && n_on > 300 && n_loud > 300 && n_mem > 1000 && (n_rst > 2 || calm != 0) && q_end[0] > 0 && q_end[1] > 0 && q_cloop > 0 && q_f2 > 0 && q_fend > 0 && q_cap > 0 && (slow == 0 || calm != 0 || q_full > 0) ? "EQUIVALENT" : bad != 0 ? "DIFFER" : "TOO LITTLE ASKED", n, n_rd, n_on, n_out, n_loud, n_mem, n_rst, bad);
        $display("  end tests %0d past %0d not, clamps %0d (%0d at the loop point), second fills %0d, fills at the end %0d, capture words %0d, clocks behind a full queue %0d", q_end[1], q_end[0], q_clamp, q_cloop, q_f2, q_fend, q_cap, q_full);
        $display("  loop-back fills by burst %0d %0d %0d %0d %0d, a capture's %0d, fills after the end %0d; end tests after S_CH %0d S_FILL %0d S_ITB %0d S_ITC %0d; silent zeroed %0d held %0d",
                 q_lb[0], q_lb[1], q_lb[2], q_lb[3], q_lb[4], q_cl, q_sk, q_from[0], q_from[1], q_from[2], q_from[3], q_zero, q_held);
        $display("  behind a store: %0d clocks of channels, %0d of capture units; the ARM7's access waits in %0d and %0d of them and is served in %0d; the next load in %0d; resets there %0d and %0d", q_bg[0], q_bg[1], q_bgr[0], q_bgr[1], q_bgs, q_bgl, q_bgx[0], q_bgx[1]);
        $finish;
    end
endmodule
