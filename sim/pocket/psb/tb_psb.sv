// The PSRAM sync-burst probe (rtl/pocket/nds_psb.sv) on the card's PSRAM controller (nds_psram PSB = 1, B8 BW
// BW_EARLY STREAM CWF FE_RD as core_top_ds builds it) and two cram_model chips (burst writes, the latency code from
// the BCR, tCEM/tCSP/CE#-high/whole-record checks), at the card's clocks (clk_sys 67.03 MHz, clk_mem 100.54 MHz, the
// chip clock 6,838 ps late), with a log port model standing in for the SDRAM (nds_sdram_xport's handshake).
// sim/pocket/psb/run.sh runs the scenarios and checks the log with check.py.
//   +passes=N        stop the run when N passes are done (default 2)
//   +maxclk=N        fail if not done by then (default 3,000,000 clk_sys)
//   +stop_at=N       hold START from clk_sys N (the probe stops; then DS-like traffic checks the game path)
//   +preload=FILE    the log's SDRAM words before the launch ($readmemh, from word 0 of the slot)
//   +dump=FILE       the log's words at the end (hex, one a line; tools/ds/psb_log.py reads it)
//   +ds_ops=N        DS-like requests after the stop (default 3000)
// cram_model faults: +c0_stuck / +c1_stuck / +c0_flip / +c1_flip (sim/phase1/cram_model.sv)
`timescale 1ps/1ps
`default_nettype none
module tb_psb #(parameter integer W_ADJ = 0, parameter integer M = 10, parameter integer W_MAIN = 4096,
                parameter integer SEC_CLK = 40000, parameter integer WD_CLK = 4000,
                parameter integer BW_EARLY = 1);   // 1: the 3D card's (STORE_BW 7); 0: the probe card's (GPU3D 0)
    reg clk_mem = 0, clk_sys = 0, clk_cram = 0;
    always #4973 clk_mem = !clk_mem;
    initial begin #14919; forever begin clk_sys = 1; #7460; clk_sys = 0; #7459; end end
    always @(clk_mem) clk_cram <= #6838 clk_mem;
    reg rst_sys = 1, rst_mem = 1;
    longint cyc = 0;
    always @(posedge clk_sys) cyc <= cyc + 1;

    // ---------------- the controller and its chips ----------------
    wire ps_rst;
    reg [1:0] prm = 0;                      // ps_rst to clk_mem (two flops, as core_top_ds)
    always @(posedge clk_mem) prm <= {prm[0], ps_rst};
    reg ps_rst_s = 0;
    always @(posedge clk_sys) ps_rst_s <= ps_rst;
    wire s_req, s_we, s_n8, s_w4, s_cfg, s_sbw, s_ack, s_rvalid, s_wnext, s_done, init, cke;
    wire [23:0] s_addr; wire [31:0] s_wdata, s_rdata; wire [3:0] s_be; wire [7:0] s_mclk; wire [1:0] s_to;
    wire [21:16] c0a, c1a; wire [15:0] c0dq, c1dq; wire c0w, c1w;
    wire c0adv, c1adv, c0cre, c1cre, c0ce0, c0ce1, c1ce0, c1ce1, c0oe, c1oe, c0we, c1we, c0ub, c0lb, c1ub, c1lb;
    nds_psram #(.T_INIT(200), .B8(1), .BW(1), .BW_EARLY(BW_EARLY), .STREAM(1), .CWF(1), .FE_RD(1), .PSB(1)) dut (
        .clk_sys, .clk_mem, .reset_sys(rst_sys || ps_rst_s), .reset_mem(rst_mem || prm[1]), .initialized(init),
        .s_req, .s_we, .s_addr, .s_wdata, .s_be, .s_ack, .s_rvalid, .s_rdata, .s_n8, .s_w4, .s_wnext,
        .s_cfg, .s_sbw, .s_done, .s_mclk, .s_to,
        .chip_clk_en(cke), .cram0_a(c0a), .cram1_a(c1a), .cram0_dq(c0dq), .cram1_dq(c1dq), .cram0_wait(c0w), .cram1_wait(c1w),
        .cram0_adv_n(c0adv), .cram1_adv_n(c1adv), .cram0_cre(c0cre), .cram1_cre(c1cre),
        .cram0_ce0_n(c0ce0), .cram0_ce1_n(c0ce1), .cram1_ce0_n(c1ce0), .cram1_ce1_n(c1ce1),
        .cram0_oe_n(c0oe), .cram1_oe_n(c1oe), .cram0_we_n(c0we), .cram1_we_n(c1we),
        .cram0_ub_n(c0ub), .cram0_lb_n(c0lb), .cram1_ub_n(c1ub), .cram1_lb_n(c1lb));
    wire [1:0] cclk;
    altddio_out #(.width(2)) ck (.datain_h({2{cke}}), .datain_l(2'b0), .outclock(clk_cram), .dataout(cclk),
        .aclr(1'b0), .aset(1'b0), .oe(1'b1), .outclocken(1'b1), .sclr(1'b0), .sset(1'b0));
    cram_model #(.NAME("c0"), .W_ADJ(W_ADJ)) m0 (.sclk(clk_mem), .clk(cclk[0]), .a(c0a), .dq(c0dq), .wait_o(c0w),
        .adv_n(c0adv), .cre(c0cre), .ce0_n(c0ce0), .ce1_n(c0ce1), .oe_n(c0oe), .we_n(c0we), .ub_n(c0ub), .lb_n(c0lb));
    cram_model #(.NAME("c1"), .W_ADJ(W_ADJ)) m1 (.sclk(clk_mem), .clk(cclk[1]), .a(c1a), .dq(c1dq), .wait_o(c1w),
        .adv_n(c1adv), .cre(c1cre), .ce0_n(c1ce0), .ce1_n(c1ce1), .oe_n(c1oe), .we_n(c1we), .ub_n(c1ub), .lb_n(c1lb));
    reg [1:0] init_s = 0;
    always @(posedge clk_sys) init_s <= {init_s[0], init};

    // ---------------- the probe ----------------
    wire own, p_req, p_we, p_n8, p_w4, p_cfg, p_sbw;
    wire [23:0] p_addr; wire [31:0] p_wdata;
    wire l_req, l_we; wire [23:0] l_addr; wire [31:0] l_wdata;
    reg l_ack = 0, l_rvalid = 0; reg [31:0] l_rdata = 0;
    wire [3:0] d_step, d_pass; wire [7:0] d_prog; wire [17:0] d_st; wire d_beat, d_done, d_stopped, d_resumed;
    reg start = 0, stop_key = 0;
    nds_psb #(.SEC_CLK(SEC_CLK), .M(M), .W_MAIN(W_MAIN), .CTRL_B(8), .W1_B(5), .RET_B(6), .CPU_B(6), .SCAN_B(5), .CH_B(2),
              .WD_CLK(WD_CLK), .PASS_GOAL(2), .LOG_RECS(8188)) probe (
        .clk(clk_sys), .rst(rst_sys), .start, .stop_key, .ps_init(init_s[1]), .ps_rst, .own,
        .p_req, .p_we, .p_n8, .p_w4, .p_cfg, .p_sbw, .p_addr, .p_wdata,
        .p_ack(own && s_ack), .p_rvalid(own && s_rvalid), .p_wnext(own && s_wnext), .p_done(own && s_done),
        .p_rdata(s_rdata), .p_mclk(s_mclk), .p_to(s_to),
        .l_req, .l_we, .l_addr, .l_wdata, .l_ack, .l_rvalid, .l_rdata,
        .d_step, .d_prog, .d_st, .d_pass, .d_beat, .d_done, .d_stopped, .d_resumed);

    // ---------------- DS-like traffic after the stop (the game path on the async profile) ----------------
    reg g_req = 0, g_we = 0, g_n8 = 0, g_w4 = 0; reg [23:0] g_addr = 0; reg [31:0] g_wdata = 0; reg [3:0] g_be = 0;
    assign s_req = own ? p_req : g_req;     assign s_we = own ? p_we : g_we;
    assign s_n8 = own ? p_n8 : g_n8;        assign s_w4 = own ? p_w4 : g_w4;
    assign s_cfg = own && p_cfg;            assign s_sbw = own && p_sbw;
    assign s_addr = own ? p_addr : g_addr;  assign s_wdata = own ? p_wdata : g_wdata;
    assign s_be = own ? 4'hF : g_be;

    // ---------------- the log's SDRAM (the diag slot at word LOG_W) ----------------
    localparam integer LOGN = 131072;
    reg [31:0] logm [0:LOGN-1];
    reg [2:0] lbusy = 0;
    reg [3:0] lrd = 0;
    reg [31:0] lrd_d = 0;
    always @(posedge clk_sys) begin
        l_ack <= 0; l_rvalid <= 0;
        if (lbusy != 0) lbusy <= lbusy - 3'd1;
        if (lrd != 0) begin lrd <= lrd - 4'd1; if (lrd == 4'd1) begin l_rvalid <= 1; l_rdata <= lrd_d; end end
        if (l_req && !l_ack && lbusy == 0 && lrd == 0) begin
            if (l_addr < 24'h10_0000 || l_addr >= 24'h10_0000 + LOGN) begin
                $display("FAIL: log access outside the slot at word %h", l_addr); $finish;
            end
            l_ack <= 1; lbusy <= 3'd4;
            if (l_we) logm[l_addr - 24'h10_0000] <= l_wdata;
            else begin lrd <= 4'd6; lrd_d <= logm[l_addr - 24'h10_0000]; end
        end
    end

    // ---------------- checks while it runs ----------------
    // the chips' model errors by the step running (the scan's wrong latencies, steps 9 and 11, may break the
    // whole-record and wrap rules on purpose; nothing else may)
    integer me_last = 0, me_other = 0, me_scan = 0;
    reg [3:0] step_q = 0;
    always @(posedge clk_sys) begin
        step_q <= d_step;
        if (m0.errors + m1.errors != me_last) begin
            if (step_q == 4'd9 || step_q == 4'd11 || d_step == 4'd9 || d_step == 4'd11) me_scan = me_scan + (m0.errors + m1.errors - me_last);
            else begin
                me_other = me_other + (m0.errors + m1.errors - me_last);
                $display("  model error in step %0d at clk %0d", d_step, cyc);
            end
            me_last = m0.errors + m1.errors;
        end
    end
    // the longest CE# low of either chip, in clk_mem (a chip that stops answering must be let go by the chip timeout,
    // PSB_TO clk_mem into the data phase, not by the sequencer's or a reset)
    integer ce_run0 = 0, ce_run1 = 0, ce_max = 0;
    always @(posedge clk_mem) begin
        ce_run0 <= !c0ce0 ? ce_run0 + 1 : 0; ce_run1 <= !c1ce0 ? ce_run1 + 1 : 0;
        if (ce_run0 > ce_max) ce_max <= ce_run0;
        if (ce_run1 > ce_max) ce_max <= ce_run1;
    end
    // the probe must write a record at least every 400,000 clk_sys while it runs (no hang)
    longint last_rec = 0;
    always @(posedge clk_sys) begin
        if (probe.rec_done_p || !own) last_rec <= cyc;
        else if (start && cyc - last_rec > 400000) begin
            $display("FAIL: no record for 400000 clk_sys (step %0d, op state %0d) at clk %0d", d_step, probe.os, cyc);
            dump_log(); $finish;
        end
    end
    // a request's address on the controller's port never leaves the probe's region while it owns the port
    always @(posedge clk_sys) if (own && p_req && p_addr[21] != 1'b1 && !p_cfg) begin
        $display("FAIL: the probe addressed outside its region (%h)", p_addr); $finish;
    end

    string dumpf = "";
    task dump_log;
        integer f, k, n;
        begin
            if (dumpf != "") begin
                n = 64 + 16 * (probe.nrec + 1);
                f = $fopen(dumpf, "w");
                for (k = 0; k < n && k < LOGN; k = k + 1) $fdisplay(f, "%08x", logm[k]);
                $fclose(f);
            end
        end
    endtask

    // ---------------- the run ----------------
    reg [31:0] shadow [int];
    integer passes = 2, ds_ops = 3000, ds_bad = 0, ds_chk = 0;
    longint maxclk = 3000000, stop_at = -1;
    string pre;
    initial begin
        for (int k = 0; k < LOGN; k++) logm[k] = 32'hDEAD_0000 ^ k;      // (an SDRAM with no slot file: no valid header)
        void'($value$plusargs("passes=%d", passes)); void'($value$plusargs("maxclk=%d", maxclk));
        void'($value$plusargs("stop_at=%d", stop_at)); void'($value$plusargs("ds_ops=%d", ds_ops));
        void'($value$plusargs("dump=%s", dumpf));
        if ($value$plusargs("preload=%s", pre)) $readmemh(pre, logm);
        #100000; rst_mem = 0; @(posedge clk_sys); rst_sys = 0;
        repeat (50) @(posedge clk_sys);
        start = 1;
        // until the passes are done, or the stop and the game path's traffic
        forever begin
            @(posedge clk_sys);
            if (stop_at >= 0 && cyc >= stop_at && own) stop_key = 1;
            if (!own) stop_key = 0;
            if (cyc >= maxclk) begin $display("FAIL: not done by clk %0d (step %0d, passes %0d)", cyc, d_step, probe.passes); dump_log(); $finish; end
            if (own && probe.passes >= passes && probe.cs == 4'd3) break;     // (CS_SBEGIN of the next pass)
            if (!own) break;
        end
        if (!own) ds_path();
        // (a quit with the logger between writes: the Pocket reads the slot back at any moment, so the header and
        // the last record may be torn or one record behind; tools/ds/psb_log.py takes records past the header's count)
        repeat (20) @(posedge clk_sys);
        for (int k = 0; k < 2000 && (probe.ls != 0 || probe.hdr_pend || probe.rec_pend); k++) @(posedge clk_sys);
        dump_log();
        $display("END passes %0d records %0d model_errors %0d scan_model_errors %0d ds_checked %0d ds_bad %0d own %0d ce_low_max %0d clk %0d",
                 probe.passes, probe.nrec, me_other, me_scan, ds_chk, ds_bad, own, ce_max, cyc);
        $finish;
    end

    // DS-like requests after the probe stopped: word writes with byte enables, async block writes (BW_EARLY), 16-byte
    // reads and 32-byte critical-word-first reads, all in die 0's lower half (the DS's), checked against a shadow
    task ds_path;
        integer n, op, a, k, got, exp_n, base, nwk;
        reg [31:0] blkd [8];
        begin
            for (n = 0; n < ds_ops; n = n + 1) begin
                @(posedge clk_sys);
                op = $urandom % 4; a = $urandom % 4096;
                g_req <= 1; g_we <= op < 2; g_n8 <= op == 1 || op == 3; g_w4 <= 0; g_addr <= 24'(a);
                g_be <= op == 0 ? 4'($urandom % 16) : 4'hF;
                for (int i = 0; i < 8; i++) blkd[i] = $urandom;
                g_wdata <= op == 1 ? blkd[0] : $urandom; k = 0;
                base = op == 3 ? a : (a & ~3); got = 0; exp_n = op == 3 ? 8 : op == 2 ? 4 : 0;
                @(posedge clk_sys);
                while (!s_ack) begin
                    if (op == 1 && s_wnext) begin k = k + 1; if (k < 8) g_wdata <= blkd[k]; end
                    @(posedge clk_sys);
                end
                if (op == 1 && s_wnext) k = k + 1;
                g_req <= 0;
                if (op == 0) begin
                    reg [31:0] v; v = shadow.exists(a) ? shadow[a] : 32'd0;
                    for (int b = 0; b < 4; b++) if (g_be[b]) v[b*8 +: 8] = g_wdata[b*8 +: 8];
                    if (shadow.exists(a) || g_be == 4'hF) shadow[a] = v;
                end else if (op == 1) for (int i = 0; i < 8; i++) shadow[(a & ~7) + i] = blkd[i];
                else begin
                    while (got < exp_n) begin
                        @(posedge clk_sys);
                        if (s_rvalid) begin
                            int wa;
                            wa = exp_n == 8 ? ((base & ~7) | ((base + got) & 7)) : base + got;
                            if (shadow.exists(wa)) begin
                                ds_chk = ds_chk + 1;
                                if (s_rdata !== shadow[wa]) begin
                                    if (ds_bad < 5) $display("  DS path: word %h read %h, written %h", wa, s_rdata, shadow[wa]);
                                    ds_bad = ds_bad + 1;
                                end
                            end
                            got = got + 1;
                        end
                    end
                end
                repeat ($urandom % 6) @(posedge clk_sys);
            end
        end
    endtask
endmodule
`default_nettype wire
