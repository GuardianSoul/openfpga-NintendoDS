// nds_psram B8 + BW against a shadow memory (bw_test.sh, docs/psram-ds.md
// "BW"): random word writes with byte enables, 32-byte block writes (8 words
// on s_wnext), 16-byte block writes (s_w4: the 3D store's records), 16-byte
// reads and 32-byte block reads on two cram_model chips (h1_chips from
// tb_h1_eq.sv); every read word of a written address must be the last value
// written. CWF: block reads start at their word and wrap at the 32 bytes (the
// card's ARM9 fills). BW_EARLY: the chips start on a block's first word.
`timescale 1ps/1ps
`default_nettype none
module tb_bw #(parameter integer STREAM = 0, parameter integer CWF = 0, parameter integer BW_EARLY = 0, parameter integer SBW = 0, parameter integer B16 = 0, parameter integer SBW_LC = 6, parameter integer SBW_EARLY = 0);
    reg clk_mem = 0, clk_sys = 0, clk_cram = 0;
    always #4973 clk_mem = !clk_mem;
    initial begin #14919; forever begin clk_sys = 1; #7460; clk_sys = 0; #7459; end end
    always @(clk_mem) clk_cram <= #6838 clk_mem;
    reg rst_sys = 1, rst_mem = 1;
    reg s_req = 0, s_we = 0, s_n8 = 0, s_w4 = 0, s_n16 = 0; reg [23:0] s_addr = 0; reg [31:0] s_wdata = 0; reg [3:0] s_be = 0;
    wire ack, rv, init, cke, wnext; wire [31:0] rd;
    wire [21:16] n0a, n1a; wire [15:0] n0dq, n1dq; wire n0w, n1w;
    wire n0adv, n1adv, n0cre, n1cre, n0ce0, n0ce1, n1ce0, n1ce1, n0oe, n1oe, n0we, n1we, n0ub, n0lb, n1ub, n1lb;
    nds_psram #(.T_INIT(200), .B8(1), .BW(1), .BW_EARLY(BW_EARLY), .STREAM(STREAM), .CWF(CWF), .SBW(SBW), .SBW_LC(SBW_LC), .SBW_EARLY(SBW_EARLY), .B16(B16)) dut (.clk_sys, .clk_mem, .reset_sys(rst_sys), .reset_mem(rst_mem), .initialized(init),
        .s_req, .s_we, .s_addr, .s_wdata, .s_be, .s_ack(ack), .s_rvalid(rv), .s_rdata(rd), .s_n8, .s_n16, .s_w4, .s_wnext(wnext),
        .chip_clk_en(cke), .cram0_a(n0a), .cram1_a(n1a), .cram0_dq(n0dq), .cram1_dq(n1dq), .cram0_wait(n0w), .cram1_wait(n1w),
        .cram0_adv_n(n0adv), .cram1_adv_n(n1adv), .cram0_cre(n0cre), .cram1_cre(n1cre),
        .cram0_ce0_n(n0ce0), .cram0_ce1_n(n0ce1), .cram1_ce0_n(n1ce0), .cram1_ce1_n(n1ce1),
        .cram0_oe_n(n0oe), .cram1_oe_n(n1oe), .cram0_we_n(n0we), .cram1_we_n(n1we),
        .cram0_ub_n(n0ub), .cram0_lb_n(n0lb), .cram1_ub_n(n1ub), .cram1_lb_n(n1lb));
    h1_chips #(.NAME("b"), .W_ADJ(1)) nc (.clk_mem, .clk_cram, .clk_en(cke), .c0a(n0a), .c1a(n1a), .c0dq(n0dq), .c1dq(n1dq),
        .c0w(n0w), .c1w(n1w), .c0adv(n0adv), .c1adv(n1adv), .c0cre(n0cre), .c1cre(n1cre), .c0ce0(n0ce0), .c0ce1(n0ce1),
        .c1ce0(n1ce0), .c1ce1(n1ce1), .c0oe(n0oe), .c1oe(n1oe), .c0we(n0we), .c1we(n1we), .c0ub(n0ub), .c0lb(n0lb),
        .c1ub(n1ub), .c1lb(n1lb));

`ifdef BW_REF
    // BW_REF (bw_eq.sh): REF's nds_psram (old_nds_psram) on its own two chips with the same traffic; the port outputs
    // must agree on every clk_sys edge, every chip pin and the chip clock enable on every clk_mem edge
    wire ack_r, rv_r, init_r, cke_r, wnext_r; wire [31:0] rd_r;
    wire [21:16] r0a, r1a; wire [15:0] r0dq, r1dq; wire r0w, r1w;
    wire r0adv, r1adv, r0cre, r1cre, r0ce0, r0ce1, r1ce0, r1ce1, r0oe, r1oe, r0we, r1we, r0ub, r0lb, r1ub, r1lb;
    old_nds_psram #(.T_INIT(200), .B8(1), .BW(1), .BW_EARLY(BW_EARLY), .STREAM(STREAM), .CWF(CWF), .SBW(SBW)) refd (.clk_sys, .clk_mem, .reset_sys(rst_sys), .reset_mem(rst_mem), .initialized(init_r),
        .s_req, .s_we, .s_addr, .s_wdata, .s_be, .s_ack(ack_r), .s_rvalid(rv_r), .s_rdata(rd_r), .s_n8, .s_w4, .s_wnext(wnext_r),
        .chip_clk_en(cke_r), .cram0_a(r0a), .cram1_a(r1a), .cram0_dq(r0dq), .cram1_dq(r1dq), .cram0_wait(r0w), .cram1_wait(r1w),
        .cram0_adv_n(r0adv), .cram1_adv_n(r1adv), .cram0_cre(r0cre), .cram1_cre(r1cre),
        .cram0_ce0_n(r0ce0), .cram0_ce1_n(r0ce1), .cram1_ce0_n(r1ce0), .cram1_ce1_n(r1ce1),
        .cram0_oe_n(r0oe), .cram1_oe_n(r1oe), .cram0_we_n(r0we), .cram1_we_n(r1we),
        .cram0_ub_n(r0ub), .cram0_lb_n(r0lb), .cram1_ub_n(r1ub), .cram1_lb_n(r1lb));
    h1_chips #(.NAME("r"), .W_ADJ(1)) rc (.clk_mem, .clk_cram, .clk_en(cke_r), .c0a(r0a), .c1a(r1a), .c0dq(r0dq), .c1dq(r1dq),
        .c0w(r0w), .c1w(r1w), .c0adv(r0adv), .c1adv(r1adv), .c0cre(r0cre), .c1cre(r1cre), .c0ce0(r0ce0), .c0ce1(r0ce1),
        .c1ce0(r1ce0), .c1ce1(r1ce1), .c0oe(r0oe), .c1oe(r1oe), .c0we(r0we), .c1we(r1we), .c0ub(r0ub), .c0lb(r0lb),
        .c1ub(r1ub), .c1lb(r1lb));
    integer ndiff = 0;
    always @(posedge clk_sys) if (!rst_sys && {ack, rv, wnext, init} !== {ack_r, rv_r, wnext_r, init_r} || (rv && rd !== rd_r)) begin
        if (ndiff < 5) $display("  DIFF clk_sys %0t: ack %b/%b rv %b/%b wnext %b/%b rd %h/%h", $time, ack, ack_r, rv, rv_r, wnext, wnext_r, rd, rd_r);
        ndiff = ndiff + 1;
    end
    // (the address and data pins only while a chip is selected, as tb_b8_eq: both follow b_word while they aren't)
    always @(posedge clk_mem) if (!rst_mem && ({cke, n0adv, n1adv, n0cre, n1cre, n0ce0, n0ce1, n1ce0, n1ce1, n0oe, n1oe, n0we, n1we, n0ub, n0lb, n1ub, n1lb} !==
                                               {cke_r, r0adv, r1adv, r0cre, r1cre, r0ce0, r0ce1, r1ce0, r1ce1, r0oe, r1oe, r0we, r1we, r0ub, r0lb, r1ub, r1lb}
                                               || (!(n0ce0 && n0ce1) && ({n0a, n0dq} !== {r0a, r0dq})) || (!(n1ce0 && n1ce1) && ({n1a, n1dq} !== {r1a, r1dq})))) begin
        if (ndiff < 5) $display("  DIFF clk_mem %0t: pins differ (cke %b/%b ce0 %b%b/%b%b we %b/%b)", $time, cke, cke_r, n0ce0, n0ce1, r0ce0, r0ce1, n0we, r0we);
        ndiff = ndiff + 1;
    end
`endif
    reg [31:0] mem [int];                // the shadow: word address -> value
    reg [31:0] blkd [8];
    reg n16x = 0; integer nb16 = 0, dfd = 0; string dfn;
    integer seed = 1, reqs = 3000, bad = 0, nw = 0, nbw = 0, nqw = 0, nr = 0, nbr = 0, nchk = 0, gap, k, base, exp_n, got, nwk;
    // block-read latency in clk_sys from s_req: to the first word and to the last
    longint cyc = 0, t_req, lat_f = 0, lat_l = 0;
    always @(posedge clk_sys) cyc <= cyc + 1;
    // a request with no answer for 20,000 clk_sys (a mutant that hangs the port) fails at once
    longint last_ev = 0;
    always @(posedge clk_sys) begin
        if (ack || rv || !s_req) last_ev <= cyc;
        else if (cyc - last_ev > 20000) begin $display("FAIL: no answer for 20000 clk_sys (seed %0d)", seed); $finish; end
    end
    always @(posedge clk_sys) if (rv && exp_n == 8) begin
        if (got == 0) lat_f = lat_f + (cyc - t_req);
        if (got == 7) lat_l = lat_l + (cyc - t_req);
    end
    // read answers: words base.. in order (CWF block reads: from base's word, wrapping in its 32 bytes)
    always @(posedge clk_sys) if (rv) begin
        int wa;
        wa = exp_n == 8 && CWF != 0 ? ((base & ~7) | ((base + got) & 7)) : base + got;
        if (mem.exists(wa) && rd !== mem[wa]) begin
            if (bad < 5) $display("  %0t: word %h read %h, written %h", $time, wa, rd, mem[wa]);
            bad = bad + 1;
        end else if (mem.exists(wa)) nchk = nchk + 1;
        got = got + 1;
    end
    initial begin
        void'($value$plusargs("seed=%d", seed)); void'($value$plusargs("reqs=%d", reqs));
        void'($urandom(seed));
        #100000; rst_mem = 0; @(posedge clk_sys); rst_sys = 0;
        wait (init);
        repeat (reqs) begin
            int op, a;
            @(posedge clk_sys);
            op = $urandom % (B16 != 0 ? 7 : 5);     // B16: 5, 6 a 64-byte block read
            n16x = op >= 5; s_n16 <= n16x; if (n16x) op = 3;
                                // 0 word write, 1 block write, 2 read, 3 block read, 4 16-byte block write
            a = ($urandom % 4 == 0) ? (21'($urandom)) : ($urandom % 512);
            s_req <= 1; s_we <= op < 2 || op == 4; s_n8 <= op == 1 || op == 3 || op == 4; s_w4 <= op == 4; t_req = cyc;
            s_addr <= 24'(a); s_be <= op == 0 ? 4'($urandom % 16) : 4'hF;
            nwk = op == 4 ? 4 : 8;
            if (op == 1 || op == 4) begin
                for (int i = 0; i < 8; i++) blkd[i] = $urandom;
                s_wdata <= blkd[0]; k = 0;
            end else s_wdata <= $urandom;
            base = op == 3 ? (CWF != 0 ? a : a & ~7) : (a & ~3); got = 0; exp_n = op == 3 ? 8 : op == 2 ? 4 : 0;
            if (n16x) begin base = a & ~15; exp_n = 16; end
            @(posedge clk_sys);
            while (!ack) begin
                if ((op == 1 || op == 4) && wnext) begin k = k + 1; if (k < nwk) s_wdata <= blkd[k]; end
                @(posedge clk_sys);
            end
            if ((op == 1 || op == 4) && wnext) k = k + 1;
            s_req <= 0;
            if (op == 0) begin
                reg [31:0] v; v = mem.exists(a) ? mem[a] : 32'd0;
                for (int b = 0; b < 4; b++) if (s_be[b]) v[b*8 +: 8] = s_wdata[b*8 +: 8];
                if (mem.exists(a) || s_be == 4'hF) mem[a] = v;
                nw = nw + 1;
            end else if (op == 1) begin
                if (k != 8) begin $display("  block write took %0d words", k); bad = bad + 1; end
                for (int i = 0; i < 8; i++) mem[(a & ~7) + i] = blkd[i];
                nbw = nbw + 1;
            end else if (op == 4) begin
                if (k != 4) begin $display("  16-byte block write took %0d words", k); bad = bad + 1; end
                for (int i = 0; i < 4; i++) mem[(a & ~3) + i] = blkd[i];
                nqw = nqw + 1;
            end else begin
                while (got < exp_n) @(posedge clk_sys);
                if (n16x) nb16 = nb16 + 1; else if (op == 3) nbr = nbr + 1; else nr = nr + 1;
            end
            gap = $urandom % 3 == 0 ? 0 : $urandom % 12; repeat (gap) @(posedge clk_sys);
        end
        repeat (400) @(posedge clk_sys);
`ifdef BW_REF
        $display("lockstep against REF: %0d differences", ndiff);
        if (ndiff != 0) bad = bad + 1;
`endif
        if (B16 != 0) $display("%0d 64-byte block reads", nb16);
        if (SBW != 0) $display("burst writes: %0d words taken by the chips, the least time in the buffer %0.2f clk_mem", dut.sb_n, dut.sb_min);
        if ($value$plusargs("dump=%s", dfn)) begin       // both chips' contents: SBW_EARLY on and off must leave the same
            dfd = $fopen(dfn, "w");
            foreach (nc.m0.mem[i]) $fdisplay(dfd, "0 %h %h", i, nc.m0.mem[i]);
            foreach (nc.m1.mem[i]) $fdisplay(dfd, "1 %h %h", i, nc.m1.mem[i]);
            $fdisplay(dfd, "writes %0d %0d bursts %0d %0d", nc.m0.writes, nc.m1.writes, nc.m0.wbursts, nc.m1.wbursts); $fclose(dfd);
        end
        if (nc.m0.errors + nc.m1.errors != 0) begin $display("chip model errors %0d", nc.m0.errors + nc.m1.errors); bad = bad + 1; end
        $display("%s: %0d writes, %0d block writes, %0d 16-byte block writes, %0d reads, %0d block reads, %0d words checked, %0d bad (seed %0d); block read from s_req: first word %.1f, last %.1f clk_sys",
                 bad ? "FAIL" : "PASS", nw, nbw, nqw, nr, nbr, nchk, bad, seed, real'(lat_f) / nbr, real'(lat_l) / nbr);
        $finish;
    end
endmodule
`default_nettype wire
