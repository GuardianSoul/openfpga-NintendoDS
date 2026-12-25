// sound.sv with BUSY_RAM 1 against 0 (docs/results/room-cuts-20261223): the same random register accesses, steps and memory
// answers into both, every output compared on every clock, with the card's parameters. Reads of SOUNDxCNT bits 30:24 are not
// compared after a reset until the byte was written again: BUSY_RAM's reset clears them (the known difference).
//   +seed=N +cycles=N
`timescale 1ns/1ps
module tb_sound_busy #(parameter bit CAP_DS = 1, parameter integer HOLD_DS = 1, parameter bit PAN_W0 = 1);
    logic clk = 0; always #5 clk = !clk;
    logic rst = 1, tick = 0, power = 1, rq = 0, rw = 0, mack = 0; logic [1:0] rs = 0; logic [8:0] ra = 0; logic [31:0] rd = 0, mrd = 0;
    wire ak [2], mq [2], mw [2], ov [2], op [2], orr [2], lt [2]; wire [31:0] rr [2], md [2]; wire [24:0] ma [2];
    wire [15:0] ol [2], orx [2]; wire [9:0] dl [2], dr [2];
    genvar g;
    generate for (g = 0; g < 2; g++) begin : u
        sound #(.CAPTURE(1'b1), .CAP_DS(CAP_DS), .HOLD_DS(HOLD_DS), .PAN_W0(PAN_W0), .BUSY_RAM(g == 1)) s (.clk, .ce(1'b1), .rst, .tick, .power,
            .reg_req(rq), .reg_we(rw), .reg_size(rs), .reg_addr(ra), .reg_wdata(rd), .reg_ack(ak[g]), .reg_rdata(rr[g]),
            .mem_req(mq[g]), .mem_we(mw[g]), .mem_addr(ma[g]), .mem_wdata(md[g]), .mem_ack(mack), .mem_rvalid(mack && !mw[0]), .mem_rdata(mrd),
            .out_valid(ov[g]), .out_pre(op[g]), .out_l(ol[g]), .out_r(orx[g]), .dac_l(dl[g]), .dac_r(dr[g]), .overrun(orr[g]), .late(lt[g]));
    end endgenerate
    // the known difference: BUSY_RAM's reset zeroes the top byte of SOUNDxCNT, the reference's keeps it. +rstclr: the
    // reference's is zeroed too, so everything else must be equal on every clock
    logic rstclr = 0; initial rstclr = $test$plusargs("rstclr") != 0;
    always @(posedge clk) if (rstclr && rst) for (int i = 0; i < 32; i++) u[0].s.u_cpu.mem[i][3] <= '0;
    logic [15:0] fresh = '0;
    wire is_cnt = !ra[8] && ra[3:2] == 2'd0;
    wire [31:0] cm = is_cnt && !fresh[ra[7:4]] && !rstclr ? 32'h80FF_FFFF : 32'hFFFF_FFFF;
    longint n = 0, cycles = 3000000, bad = 0, n_rd = 0, n_on = 0, n_out = 0, n_loud = 0, n_mem = 0, n_rst = 0; int seed = 1, lat = 0, gap = 0, tk = 0;
    wire dif = {ak[0], mq[0], mw[0], ov[0], op[0], orr[0], lt[0], ol[0], orx[0], dl[0], dr[0]} !== {ak[1], mq[1], mw[1], ov[1], op[1], orr[1], lt[1], ol[1], orx[1], dl[1], dr[1]}
        || (mq[0] && {ma[0], mw[0] ? md[0] : 32'd0} !== {ma[1], mw[1] ? md[1] : 32'd0}) || (ak[0] && !rw && (rr[0] & cm) !== (rr[1] & cm));
    always @(posedge clk) begin
        n <= n + 1;
        if (n > 2 && dif) begin bad++; if (bad <= 5) $display("clock %0d: differ (ack %b/%b addr %h read %h/%h out %h/%h mem %b/%b %h/%h)", n, ak[0], ak[1], ra, rr[0], rr[1], {ol[0], orx[0]}, {ol[1], orx[1]}, mq[0], mq[1], ma[0], ma[1]); end
        if (rst) fresh <= '0;
        else if (ak[0] && rq && rw && is_cnt && (rs == 2 || (rs == 1 && ra[1]) || (rs == 0 && ra[1:0] == 2'd3))) fresh[ra[7:4]] <= 1'b1;
        if (ak[0] && !rw) n_rd++;
        if (ak[0] && rw && is_cnt && rs == 2 && rd[31]) n_on++;
        if (ov[0]) begin n_out++; if (ol[0] != 0 || orx[0] != 0) n_loud++; end
        if (mack) n_mem++;
    end
    function automatic int r(int m); return int'($urandom_range(m - 1)); endfunction
    // accesses as an ARM7 makes them: held until the ack, one at a time
    always @(negedge clk) begin
        // memory: the parent's: a request is held until its ack, a read's data comes with it
        mack = 0;
        if (rst || !mq[0]) lat = r(12);
        else if (lat != 0) lat--;
        else begin mack = 1; mrd = (32'({ma[0], 2'b00}) * 32'h9E37_79B1) ^ 32'({ma[0]}); if (ma[0][3:0] == 0) mrd = {9'd0, 7'(r(88)), 16'(r(65536))}; lat = r(12); end
        // a step every 2,048 clocks, now and then early
        tick = 0; if (tk == 0) begin tick = !rst; tk = r(40) == 0 ? 700 + r(1300) : 2047; end else tk--;
        if (r(power ? 400000 : 40000) == 0) power = !power;                // (mostly on: else the outputs are silent)
        if (rst) begin rq = 0; if (gap == 0) begin rst = 0; gap = 400; end else gap--; end
        else if (rq) begin if (ak[0]) begin rq = 0; gap = r(3) == 0 ? r(4) : r(600); end end
        else if (gap != 0) gap--;
        else if (r(3000) == 0) begin rst = 1; gap = 5; n_rst++; end
        else begin
            int k, c; k = r(100); c = r(16); rq = 1; rw = r(3) != 0; rs = 2'(r(3)); rd = $urandom;
            if (k < 55) begin                                    // SOUNDxCNT: starts, stops, the same bit written again, single bytes
                ra = {1'b0, 4'(c), 4'd0};
                rd = {1'(r(4) != 0), 2'(r(4)), 2'(r(3)), 3'(r(8)), 1'b0, 7'(r(128)), 1'(r(2)), 5'd0, 2'(r(4)), 1'b0, 7'(64 + r(64))};
                if (rs == 1) ra[1] = r(4) != 0; else if (rs == 0) ra[1:0] = r(3) != 0 ? 2'd3 : 2'(r(4));
            end else if (k < 65) begin ra = {1'b0, 4'(c), 4'd4}; rd = {8'h02, 24'($urandom) & 24'h3F_FFFC}; rs = 2; end
            else if (k < 75) begin ra = {1'b0, 4'(c), 4'd8}; rd = {13'd0, 3'(r(4)), 16'hFFFF - 16'(100 + r(1500))}; rs = 2; end
            else if (k < 85) begin ra = {1'b0, 4'(c), 4'd12}; rd = 32'(r(24)); rs = 2; end      // short samples: one-shots end soon
            else if (k < 90) begin ra = 9'h100; rd = {16'd0, 1'(r(10) != 0), 1'b0, 2'(r(4)), 4'(r(16)), 1'b0, 7'(r(128))}; rs = 2; end
            else if (k < 93) begin ra = 9'h108; rs = 1; rd = {2{1'(r(2)), 3'd0, 4'(r(16)), 1'(r(2)), 3'd0, 4'(r(16))}}; end
            else if (k < 97) begin ra = {4'h1, 1'b1, 1'(r(2)), 1'b0, 2'b00} | 9'h110; rd = {8'h02, 24'($urandom) & 24'h3F_FFFC}; if (r(2) != 0) begin ra[2] = 1'b1; rd = 32'(1 + r(40)); end rs = 2; end
            else ra = 9'(r(72) * 4);
            // read and write lanes: aligned to the size
            if (rs == 2) ra[1:0] = 2'd0; else if (rs == 1) ra[0] = 1'b0;
        end
    end
    initial begin
        void'($value$plusargs("seed=%d", seed)); void'($value$plusargs("cycles=%d", cycles)); void'($urandom(seed)); gap = 5;
        wait (n >= cycles);
        $display("%s: %0d clocks, %0d reads, %0d starts, %0d outputs (%0d not silent), %0d memory words, %0d resets, %0d clocks differ",
                 bad != 0 ? "DIFFER" : n_rd > 500 && n_on > 500 && n_loud * 4 > n_out && n_mem > 1000 && n_rst > 2 ? "EQUIVALENT" : "TOO LITTLE HAPPENED", n, n_rd, n_on, n_out, n_loud, n_mem, n_rst, bad);
        $finish;
    end
endmodule
