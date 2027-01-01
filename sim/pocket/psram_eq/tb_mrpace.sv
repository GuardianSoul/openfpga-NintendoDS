// Main RAM block reads one after the other through nds_mr_arb and nds_psram, in clk_sys (mrpace.sh): what a DMA's line
// reads can reach. Each request is raised +gap=N clocks after the last word of the one before (0: the same edge's
// answer), with and without 64-byte reads (B16), alone and with the 3D store's 8-word reads waiting on the b port; then single writes.
`timescale 1ps/1ps
`default_nettype none
module tb_mrpace #(parameter integer SBW_LC = 6, parameter bit FG = 0, parameter integer STREAM = 1);
    reg clk_mem = 0, clk_sys = 0, clk_cram = 0;
    integer cyc = 0; always @(posedge clk_sys) cyc <= cyc + 1;
    always #4973 clk_mem = !clk_mem;
    initial begin #14919; forever begin clk_sys = 1; #7460; clk_sys = 0; #7459; end end
    always @(clk_mem) clk_cram <= #6838 clk_mem;
    reg rst_sys = 1, rst_mem = 1;
    reg a_we = 0, a_n8 = 1; reg [3:0] a_be = 4'hF;     // (writes: wrun)
    reg a_w4 = 0, dt_on = 0; wire a_wnext; integer wk = 0; reg [31:0] dat [4096]; always @(posedge clk_sys) if (a_wnext) wk <= wk + 1;
    reg a_req = 0, a_n16 = 0, b_on = 0; reg [21:2] a_addr = 0;
    wire a_ack, a_rv, b_ack, b_rv, init, cke; wire [31:0] rd;
    wire mr_req, mr_we, mr_ack, mr_rv, mr_n8, mr_n16, mr_w4, mr_wnext; wire [22:2] mr_addr; wire [3:0] mr_be; wire [31:0] mr_wdata;
    nds_mr_arb #(.B_BLK(1), .A_N16(1), .FG(FG)) arb (.clk(clk_sys), .rst(rst_sys), .a_req, .a_we, .a_addr, .a_be, .a_wdata(dt_on ? dat[a_addr[13:2] + 12'(wk)] : cyc),
        .a_w4,
        .a_ack, .a_rvalid(a_rv), .a_n8, .a_n16,   .a_wnext, .b_req(b_on), .b_we(1'b0), .b_addr(21'h100000), .b_wdata(32'd0), .b_urg(1'b0),
        .b_n8(1'b1), .b_w4(1'b0), .b_ack, .b_rvalid(b_rv), .b_wnext(), .mr_req, .mr_we, .mr_addr, .mr_be, .mr_wdata, .mr_ack, .mr_rvalid(mr_rv),
        .mr_n8, .mr_n16, .mr_w4, .mr_wnext);
    wire [21:16] c0a, c1a; wire [15:0] c0dq, c1dq; wire c0w, c1w;
    wire [1:0] adv, cre, ce0, ce1, oe, we, ub, lb;
    nds_psram #(.T_INIT(200), .B8(1), .BW(1), .BW_EARLY(1), .STREAM(STREAM), .CWF(1), .SBW(1), .SBW_LC(SBW_LC), .FE_RD(0), .B16(1)) dut (.clk_sys, .clk_mem,
        .reset_sys(rst_sys), .reset_mem(rst_mem), .initialized(init), .s_req(mr_req), .s_we(mr_we), .s_addr({3'd0, mr_addr}), .s_wdata(mr_wdata),
        .s_be(mr_be), .s_ack(mr_ack), .s_rvalid(mr_rv), .s_rdata(rd), .s_n8(mr_n8), .s_n16(mr_n16), .s_w4(mr_w4), .s_wnext(mr_wnext),
        .s_cfg(1'b0), .s_sbw(1'b0), .s_done(), .s_mclk(), .s_to(), .chip_clk_en(cke), .cram0_a(c0a), .cram1_a(c1a), .cram0_dq(c0dq), .cram1_dq(c1dq),
        .cram0_wait(c0w), .cram1_wait(c1w), .cram0_adv_n(adv[0]), .cram1_adv_n(adv[1]), .cram0_cre(cre[0]), .cram1_cre(cre[1]),
        .cram0_ce0_n(ce0[0]), .cram0_ce1_n(ce1[0]), .cram1_ce0_n(ce0[1]), .cram1_ce1_n(ce1[1]), .cram0_oe_n(oe[0]), .cram1_oe_n(oe[1]),
        .cram0_we_n(we[0]), .cram1_we_n(we[1]), .cram0_ub_n(ub[0]), .cram0_lb_n(lb[0]), .cram1_ub_n(ub[1]), .cram1_lb_n(lb[1]));
    h1_chips #(.NAME("b"), .W_ADJ(1)) nc (.clk_mem, .clk_cram, .clk_en(cke), .c0a, .c1a, .c0dq, .c1dq, .c0w, .c1w,
        .c0adv(adv[0]), .c1adv(adv[1]), .c0cre(cre[0]), .c1cre(cre[1]), .c0ce0(ce0[0]), .c0ce1(ce1[0]), .c1ce0(ce0[1]), .c1ce1(ce1[1]),
        .c0oe(oe[0]), .c1oe(oe[1]), .c0we(we[0]), .c1we(we[1]), .c0ub(ub[0]), .c0lb(lb[0]), .c1ub(ub[1]), .c1lb(lb[1]));
    // f: request to word 0; g: word 7 to word 8 (64-byte reads); l: request to the last word; x: a request's last word to
    // the next one's word 0. Each as average / worst; a clock counted from the edge the requester sees the word on
    task run(input bit n16, input bit store, input integer gap);   // gap < 0: random, 0-7 (clk_sys and clk_mem run 3:2, so an even spacing
                                                                          // keeps every request on one of the two phases)
        integer t0, tr, tl, tp, n, w, wn, d, f, g, l, x, fm, gm, lm, xm; begin
            repeat (60) @(posedge clk_sys);
            b_on <= store; if (store) repeat (100) @(posedge clk_sys);
            f = 0; g = 0; l = 0; x = 0; fm = 0; gm = 0; lm = 0; xm = 0; tl = 0; n = gap < 0 ? 2000 : n16 ? 40 : 80; wn = n16 ? 16 : 8; a_n16 <= n16; t0 = cyc;
            for (int i = 0; i < n; i++) begin
                repeat (gap < 0 ? $urandom % 8 : gap) @(posedge clk_sys);
                a_req <= 1; tr = cyc; a_addr <= 20'(i * wn); w = 0;
                @(posedge clk_sys); while (!a_ack) @(posedge clk_sys);
                a_req <= 0;
                while (w < wn) begin
                    @(posedge clk_sys);
                    if (a_rv) begin
                        if (w == 0) begin d = cyc - tr; f += d; if (d > fm) fm = d; if (i != 0) begin d = cyc - tl; x += d; if (d > xm) xm = d; end end
                        if (w == 8) begin d = cyc - tp; g += d; if (d > gm) gm = d; end
                        w++; tp = cyc;
                    end
                end
                tl = cyc; d = tl - tr; l += d; if (d > lm) lm = d;
            end
            $display("%2d words%s, next request %0d clocks after the last word: request to word 0 %.1f / %0d%s, request to last word %.1f / %0d, last word to the next word 0 %.1f / %0d; %.1f clk_sys per 8 words",
                wn, store ? ", 3D store reading too" : "", gap, real'(f) / n, fm, n16 ? $sformatf(", word 7 to word 8 %.1f / %0d", real'(g) / n, gm) : "",
                real'(l) / n, lm, real'(x) / (n - 1), xm, real'(cyc - t0) * 8 / (n * wn));
            b_on <= 0;
        end
    endtask
    // 16-byte reads (a single load's line): request to each word, one after the other; then these, 32- and 64-byte reads and single writes at
    // random, every word against what was written
    task r4(input bit store, input integer n);
        integer tr, w, wn, bad, k; integer f, l; reg [11:0] a; reg [31:0] q; begin
            repeat (60) @(posedge clk_sys);
            b_on <= store; f = 0; l = 0; bad = 0; dt_on <= 1; a_n16 <= 0; a_n8 <= 0; a_w4 <= 0; a_be <= 4'hF;
            if (!store) for (int i = 0; i < 256; i++) begin
                dat[i] = $urandom; a_we <= 1; a_req <= 1; a_addr <= 20'(i); @(posedge clk_sys); while (!a_ack) @(posedge clk_sys); a_req <= 0; @(posedge clk_sys);
            end
            a_we <= 0;
            for (int i = 0; i < n + 400; i++) begin
                a = 12'($urandom & 255); k = i < 400 ? 0 : $urandom % 5; wn = k == 3 ? 8 : k == 4 ? 16 : 4;
                if (k == 2) begin dat[a] = $urandom; a_we <= 1; end
                a_n8 <= k >= 3; a_n16 <= k == 4; a_req <= 1; a_addr <= 20'(a); tr = cyc; w = 0;
                @(posedge clk_sys); while (!a_ack) @(posedge clk_sys);
                a_req <= 0; a_we <= 0;
                while (k != 2 && w < wn) begin
                    @(posedge clk_sys);
                    if (a_rv) begin
                        q = dat[k == 4 ? {a[11:4], 4'(w)} : k == 3 ? {a[11:3], 3'(a[2:0] + 3'(w))} : {a[11:2], 2'(w)}];
                        if (rd !== q) begin bad++; if (bad < 5) $display("FAIL: kind %0d at %h, word %0d: %h, written %h", k, a, w, rd, q); end
                        if (i < 400 && w == 0) f += cyc - tr; if (i < 400 && w == 3) l += cyc - tr;
                        w++;
                    end
                end
                @(posedge clk_sys); repeat ($urandom % 6) @(posedge clk_sys);
                if (a_rv) begin bad++; $display("FAIL: a word too many"); end
            end
            $display("%s: 16-byte reads%s: request to word 0 %.2f, to word 3 %.2f clk_sys; %0d mixed accesses, %0d wrong", bad == 0 ? "PASS" : "FAIL", store ? ", 3D store reading too" : "", real'(f) / 400, real'(l) / 400, n, bad);
            b_on <= 0; dt_on <= 0; a_n8 <= 1; a_n16 <= 0;
        end
    endtask
    // single-word writes in a row, each raised gap clocks after the ack of the one before: a DMA from VRAM (the gap: its read)
    task wrun(input bit store, input integer gap);
        integer t0, tr, d, l, lm; begin
            repeat (60) @(posedge clk_sys);
            b_on <= store; if (store) repeat (100) @(posedge clk_sys);
            a_we <= 1; a_n8 <= 0; a_n16 <= 0; l = 0; lm = 0; t0 = cyc;
            for (int i = 0; i < 400; i++) begin
                repeat (gap) @(posedge clk_sys);
                a_req <= 1; tr = cyc; a_addr <= 20'(i);
                @(posedge clk_sys);
                while (!a_ack) begin
                    @(posedge clk_sys);
                    if (cyc - tr > 2000) begin
                        $display("FAIL: write %0d (gap %0d, store %0d) not acked in 2000 clk: arb own %0d rd %0d, psram busy %0d state %0d m_busy %0d, controllers busy %b, wait %b%b",
                            i, gap, store, arb.own, arb.rd, dut.busy, dut.state, dut.m_busy, dut.cbusy, c1w, c0w);
                        $finish; i = 400; break;
                    end
                end
                if (gap != 0 || i == 399) a_req <= 0;         // (gap 0: held; a drop and a raise in one time step left it low)
                d = cyc - tr; l += d; if (d > lm) lm = d;
            end
            $display("write%s, gap %0d: request to ack %.2f / %0d, %.2f clk_sys a word", store ? ", 3D store reading too" : "", gap, real'(l) / 400, lm, real'(cyc - t0) / 400);
            a_we <= 0; a_n8 <= 1; b_on <= 0; repeat (100) @(posedge clk_sys);
        end
    endtask
    // writes one after the other, each requested as soon as the port has the one before: what a DMA's posted writes can reach
    task wblk(input bit n8, input [3:0] be, input bit store, input string name);
        integer t0, n; begin
            repeat (60) @(posedge clk_sys);
            b_on <= store; if (store) repeat (100) @(posedge clk_sys);
            t0 = cyc; n = n8 ? 40 : 160; a_n16 <= 0; a_n8 <= n8; a_we <= 1; a_be <= be;
            for (int i = 0; i < n; i++) begin
                a_req <= 1; a_addr <= 20'(n8 ? i * 8 : be == 4'hF ? i : i / 2); if (be != 4'hF) a_be <= i[0] ? 4'hC : 4'h3;
                @(posedge clk_sys); while (!a_ack) @(posedge clk_sys);
                a_req <= 0; @(posedge clk_sys);
            end
            $display("%s%s: %.2f clk_sys a write", name, store ? ", the 3D store reading too" : "", real'(cyc - t0) / n);
            b_on <= 0; a_we <= 0; a_n8 <= 1; a_be <= 4'hF;
        end
    endtask
    // nds_fabric A9_WG's writes: 4-word blocks (either half of a line) in a row; then random singles, 4- and 8-word blocks, the 3D store
    // reading beside them, and every word read back
    task w4(input bit store);
        integer t0; begin
            repeat (60) @(posedge clk_sys);
            b_on <= store; if (store) repeat (100) @(posedge clk_sys);
            t0 = cyc; a_n16 <= 0; a_n8 <= 1; a_w4 <= 1; a_we <= 1;
            for (int i = 0; i < 40; i++) begin
                a_req <= 1; a_addr <= 20'(i * 4); @(posedge clk_sys); while (!a_ack) @(posedge clk_sys);
                a_req <= 0; @(posedge clk_sys);
            end
            $display("4-word block writes%s: %.2f clk_sys a write", store ? ", the 3D store reading too" : "", real'(cyc - t0) / 40);
            b_on <= 0; a_we <= 0; a_w4 <= 0;
        end
    endtask
    task wchk;
        integer bad, a, k, w; begin
            bad = 0; dt_on = 1; b_on <= 1; a_be <= 4'hF; a_n16 <= 0;
            for (int i = 0; i < 6000; i++) begin
                k = i < 512 ? 2 : $urandom % 3; a = i < 512 ? i * 8 : $urandom % 4096; if (k == 2) a = a & ~7; else if (k == 1) a = a & ~3;
                for (int j = 0; j < (k == 2 ? 8 : k == 1 ? 4 : 1); j++) dat[a + j] = $urandom;
                wk = 0; a_we <= 1; a_req <= 1; a_n8 <= k != 0; a_w4 <= k == 1; a_addr <= 20'(a);
                @(posedge clk_sys); while (!a_ack) @(posedge clk_sys);
                a_req <= 0; repeat (1 + $urandom % 4) @(posedge clk_sys);
            end
            a_we <= 0; a_n8 <= 1; a_w4 <= 0; repeat (60) @(posedge clk_sys); wk = 0;
            for (int i = 0; i < 512; i++) begin
                a_req <= 1; a_addr <= 20'(i * 8); w = 0; @(posedge clk_sys); while (!a_ack) @(posedge clk_sys);
                a_req <= 0;
                while (w < 8) begin @(posedge clk_sys); if (a_rv) begin if (rd !== dat[i * 8 + w]) bad++; w++; end end
            end
            $display("%s: 6000 random writes of 1, 4 and 8 words beside the 3D store's reads, 4096 words read back, %0d wrong", bad == 0 ? "PASS" : "FAIL", bad);
            b_on <= 0; dt_on = 0;
        end
    endtask
    initial if ($test$plusargs("r4")) begin #4000000000; $display("FAIL: stuck: req %b ack %b rv %b strm %b sk %0d busy %b own %0d a_we %b a_n8 %b addr %h st %0d", a_req, a_ack, a_rv, dut.strm, dut.sk, dut.busy, arb.own, a_we, a_n8, a_addr, dut.state); $finish; end
    initial begin
        #100000; rst_mem = 0; @(posedge clk_sys); rst_sys = 0; wait (init);
        if ($test$plusargs("r4")) begin r4(1'b0, 800); r4(1'b1, 800); $finish; end
        run(0, 0, 0); run(0, 0, 4); run(1, 0, 0); run(1, 0, 4); run(0, 1, 0); run(1, 1, 0);
        run(0, 0, -1); run(1, 0, -1); run(0, 1, -1); run(1, 1, -1);
        for (int x = 0; x < 13; x++) wrun(0, x);
        for (int x = 0; x < 13; x += 3) wrun(1, x);
        for (int s = 0; s < 2; s++) begin wblk(0, 4'h3, s[0], "halfword writes"); wblk(0, 4'hF, s[0], "word writes"); wblk(1, 4'hF, s[0], "8-word block writes"); end
        w4(0); w4(1); wchk;
        $finish;
    end
endmodule
`default_nettype wire
