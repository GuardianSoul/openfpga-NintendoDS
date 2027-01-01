// SPDX-License-Identifier: MIT
// The DS core, whole chip (docs/phase2-integration.md, "Tests"): core_top
// (rtl/pocket/core_top_ds.sv) with the pinned APF command handler, Phase 1's
// model of the Pocket's APF firmware on the bridge, and its pin models of the
// SDRAM and both CellularRAMs. sim/pocket_ds/run.py builds and runs it.
//
// The firmware model writes the data table, loads BIOS9/BIOS7/firmware
// through the 0x0082 request-write handshake, sends all-complete, then serves
// every 0x0180 target read (the ROM cache's fetches) from the ROM image.
// Frames on the video pins go to PPM files; at the end the DS test ROMs'
// result block (main RAM 0x023F0000) is read from the PSRAM models.
//
// Plusargs: +rom=HEX +romsize=N +bios9=HEX +bios7=HEX +fw=HEX +fwsize=N +boot=HEX (nds_boot.bin, 12 KiB)
//           +lat=N +wspace=N +twspace=N  host timing in clk_74a clocks (lat/twspace:
//           the ROM cache's target reads: 60 / wspace; +realbridge: the Pocket's measured bridge)
//           +frames=N  stop after N video frames (default 30)
//           +shots=DIR  every frame as DIR/fNNN.ppm (256 x 384 or 256 x 192)
//           +timeout_ms=N
//           +preload  the ROM's first blocks straight into the ROM cache (below)
//           (IMPORT builds) +imp_*=...  a melonDS state (run.py --import, docs/state-import.md)
// SLOTS is the Pocket's ROM cache (12,288 4 KiB slots, core_top_ds's default). NODEBUG
// (run.py --nodebug) builds core_top without its debug log (NDS_DEBUG=0), as the fit:
// the log's frame, instruction and PC counts then read 0.
`ifdef IMPORT
  `define TB_MEM_DIRTY 0
`else
  `define TB_MEM_DIRTY 1
`endif
`ifdef NODEBUG
  `define G_LOG(f) 32'd0
  `define TB_NDS_DEBUG 0
`else
  `define G_LOG(f) dut.g_log.f
  `define TB_NDS_DEBUG 1
`endif
`timescale 1ns/1ps
// the ROM cache instance (core_top_ds SHELL_CPU: nds_cart_scpu; +define+NO_SCPU for nds_cart_cache)
`ifdef NO_SCPU
`define TB_CACHE dut.g_cache.cache
`else
`define TB_CACHE dut.g_scpu.cache
`endif
module tb_ds_pocket;
    parameter integer SLOTS = 12288;
    parameter integer ROM_AW = 24;      // the ROM image's word-address bits (run.py: 64 MiB, or the ROM's size)
    parameter bit PREFETCH = 1;
    reg clk_74a = 0, clk_74b = 0;
    always #6.734 clk_74a = !clk_74a;
    always #6.734 clk_74b = !clk_74b;

    reg [31:0] bridge_addr = 0, bridge_wr_data = 0;
    reg bridge_rd = 0, bridge_wr = 0;
    wire [31:0] bridge_rd_data;
    reg [31:0] cont1_key = 0;
    wire [12:0] dram_a; wire [1:0] dram_ba, dram_dqm; wire [15:0] dram_dq;
    wire dram_clk, dram_cke, dram_ras_n, dram_cas_n, dram_we_n;
    wire [21:16] cram0_a, cram1_a; wire [15:0] cram0_dq, cram1_dq;
    wire cram0_wait, cram1_wait, cram0_clk, cram1_clk;
    wire cram0_adv_n, cram0_cre, cram0_ce0_n, cram0_ce1_n, cram0_oe_n, cram0_we_n, cram0_ub_n, cram0_lb_n;
    wire cram1_adv_n, cram1_cre, cram1_ce0_n, cram1_ce1_n, cram1_oe_n, cram1_we_n, cram1_ub_n, cram1_lb_n;
    wire [16:0] sram_a; wire [15:0] sram_dq; wire sram_oe_n, sram_we_n, sram_ub_n, sram_lb_n;
    wire [23:0] video_rgb; wire video_de, video_hs, video_vs, video_skip, video_clk, video_clk90;
    wire bridge_endian_little;

    // +cartflash=FILE: a GBA cartridge in the Pocket's slot (Insert Slot 2: Cartridge): a header, and a 128 KiB Macronix
    // flash holding FILE (bytes, hex); its ID, bank and read commands only, an erase or program command is an error
    wire [15:0] gp_ad; wire [7:0] gp_a; wire [7:4] gp_c; wire gp_cs2;
    reg [7:0] gp_fl [0:131071];
    reg gp_on = 0, gp_bank = 0, gp_id = 0, gp_wq = 1, gp_rq = 1, gp_csq = 1;
    reg [2:0] gp_st = 0;                    // 1 AA, 2 55, 3 the next write to 0 is the bank
    reg [15:0] gp_ra = 0;
    integer gp_reads = 0;
    reg [8*256-1:0] gp_f;
    initial if ($value$plusargs("cartflash=%s", gp_f)) begin $readmemh(gp_f, gp_fl); gp_on = 1; end
    wire gp_nw = gp_c[6], gp_nr = gp_c[5], gp_ncs = gp_c[4], gp_ncs2 = gp_cs2 !== 1'b0;
    // the header: "EMERALD TEST" at 0xA0, 0x96 at 0xB2
    wire [15:0] gp_rom = gp_ra == 16'h50 ? "ME" : gp_ra == 16'h51 ? "RE" : gp_ra == 16'h52 ? "LA" : gp_ra == 16'h53 ? " D" : gp_ra == 16'h59 ? 16'h0096 : 16'h0;
    // +slotdev=1 paddle, 2 grip, 3 motion pack, 4 Rumble Pak (rtl/pocket/nds_gba_cart.sv DEV, sw/tests/slot2): the lines they pull low (the undriven
    // ones read 1 here; sim/ds/gba_slot has the slot that keeps its charge). The paddle turns 5 a frame and answers only with PHI at 4.19 MHz
    integer sd = 0, sd_wr = 0, sd_step = 0, sd_n = 0, sd_p = 0, sd_t = 0; reg sd_phq = 0; reg [15:0] sd_wd = 0;
    // 7 the Slide Controller: the latch that every ROM write sets, a mouse sensor behind it (number 3, 5 right and 3 up at every asking), answers with A19 high only
    reg [15:0] msl_l = 0; reg msl_c = 1, msl_q = 1; reg [7:0] msl_sr = 0; integer msl_n = 0, msl_t = 0;
    always @(posedge dut.clk_sys) if (sd == 7) begin
        msl_t <= msl_t + 1; msl_c <= msl_l[1] || !msl_l[2];
        if (!gp_ncs && !gp_wq && gp_nw) msl_l <= gp_ad;
        if (!msl_l[2]) begin msl_n <= 0; msl_q <= 1; end
        else if (!msl_c && msl_l[1]) begin msl_n <= msl_n == 15 ? 0 : msl_n + 1; msl_t <= 0; if (msl_n < 8) msl_sr <= {msl_sr[6:0], msl_l[0]}; end
        else if (msl_c && !msl_l[1] && msl_n >= 8) begin
            if (msl_n == 8 && msl_t < 6700) $display("%%Error: the sensor read after %0d clocks", msl_t);
            if (msl_l[3]) $display("%%Error: the sensor's data line driven by both sides");
            msl_q <= 8'(msl_sr == 0 ? 3 : msl_sr == 2 ? 8'h80 : msl_sr == 3 ? 5 : msl_sr == 4 ? -3 : msl_sr == 5 ? 64 : 8'hEE) >> (15 - msl_n);
        end
    end
    // 5 the Memory Expansion Pak (8 MB at A23, answers after a 1 at halfword 0x120000), 6 the Easy Piano with D pressed
    reg [23:0] sd_la = 0; reg sd_on = 0, sd_cq = 1; reg [15:0] sd_ram [0:4194303];
    always @(posedge dut.clk_sys) if (sd == 5) begin
        sd_cq <= gp_ncs;
        if (sd_cq && !gp_ncs) sd_la <= {gp_a, gp_ad}; else if (!gp_ncs && !gp_rq && gp_nr) sd_la <= sd_la + 1;
        if (!gp_ncs && !gp_wq && gp_nw) begin if (sd_la == 24'h120000) sd_on <= gp_ad[0]; else if (sd_la[23] && sd_on) sd_ram[sd_la[21:0]] <= gp_ad; end
    end
    initial void'($value$plusargs("slotdev=%d", sd));
    wire [15:0] sd_id = sd == 1 ? 16'hEFFF : sd == 2 ? 16'hF9FF : sd == 3 ? 16'hFCFF : sd == 5 ? (sd_la == 24'h59 ? 16'h0096 : sd_la[23] && sd_on ? sd_ram[sd_la[21:0]] : 16'hFFFF) : sd == 6 ? 16'hE7FB : sd == 7 ? (gp_a[3] ? {15'h7FFF, msl_l[3] ? msl_l[0] : msl_q} : 16'hFFFF) : 16'hFFFD;
    wire [11:0] sd_cnt = 12'(5 * (sd_t / 1120380));
    wire [23:0] sd_m = {8'd128, 8'd77, 8'd154};
    wire [7:0] sd_a = sd == 1 ? (sd_p != 16 ? 8'hFF : gp_ad == 0 ? sd_cnt[7:0] : gp_ad == 1 ? {4'd0, sd_cnt[11:8]} : 8'h00) : sd == 2 ? (gp_ad == 0 ? 8'hAF : 8'hFF)
                    : sd == 3 ? (sd_step == 0 ? 8'd0 : sd_step < 5 ? 8'd3 : {6'd0, sd_m[2 * (16 - sd_step) +: 2]}) : 8'hFF;
    always @(posedge dut.clk_sys) if (sd != 0) begin
        sd_t <= sd_t + 1; sd_phq <= gp_c[7]; sd_n <= sd_n + 1;
        if (gp_c[7] && !sd_phq) begin sd_p <= sd_n; sd_n <= 1; end else if (sd_n > 64) sd_p <= 0;
        gp_wq <= gp_nw; gp_rq <= gp_nr;
        if (!gp_ncs2 && !gp_rq && gp_nr) sd_step <= sd_step == 16 ? 0 : sd_step + 1;
        if (!gp_ncs && !gp_wq && gp_nw) begin sd_wr <= sd_wr + 1; if (sd_wr < 6) $display("slotdev: ROM write %h", gp_ad); end
    end
    assign gp_ad = sd != 0 && !gp_ncs && !gp_nr ? sd_id : gp_on && !gp_ncs && !gp_nr ? gp_rom : 16'bz;
    assign gp_a = sd != 0 && !gp_ncs2 && !gp_nr ? sd_a : gp_on && !gp_ncs2 && !gp_nr ? (gp_id ? (gp_ad[0] ? 8'h09 : 8'hC2) : gp_fl[{gp_bank, gp_ad}]) : 8'bz;
    always @(posedge dut.clk_sys) if (gp_on) begin
        gp_wq <= gp_nw; gp_rq <= gp_nr; gp_csq <= gp_ncs;
        if (gp_csq && !gp_ncs) gp_ra <= gp_ad;
        else if (!gp_ncs && !gp_rq && gp_nr) gp_ra <= gp_ra + 1;
        if (!gp_ncs2 && gp_rq && !gp_nr) gp_reads <= gp_reads + 1;
        if (!gp_ncs2 && !gp_wq && gp_nw) begin
            gp_st <= 0;
            if (gp_st == 3) gp_bank <= gp_a[0];
            else if (gp_st == 0 && gp_ad == 16'h5555 && gp_a == 8'hAA) gp_st <= 1;
            else if (gp_st == 1 && gp_ad == 16'h2AAA && gp_a == 8'h55) gp_st <= 2;
            else if (gp_a == 8'hF0) gp_id <= 0;
            else if (gp_st == 2 && gp_ad == 16'h5555 && gp_a == 8'h90) gp_id <= 1;
            else if (gp_st == 2 && gp_ad == 16'h5555 && gp_a == 8'hB0) gp_st <= 3;
            else $fatal(1, "cartridge flash: write %h to %h in state %0d", gp_a, gp_ad, gp_st);
        end
    end

    // run.py --core-param NAME=V: more core_top parameters (", .NAME(V)" each)
`ifndef TB_CORE_PARAMS
`define TB_CORE_PARAMS
`endif
    reg [15:0] cnt74 = 16'd0;               // apf_top's count, eight times as fast (GL_CUT2 16; MS_CLOCKS: ten times)
    always @(posedge clk_74a) cnt74 <= cnt74 + 1'b1;
    core_top #(.CACHE_SLOTS(SLOTS), .CACHE_PREFETCH(PREFETCH), .NDS_DEBUG(`TB_NDS_DEBUG), .MEM_DIRTY(`TB_MEM_DIRTY), .MS_CLOCKS(32'd7425) `TB_CORE_PARAMS) dut (
        .cnt74({cnt74, 3'b111}), .clk_74a(clk_74a), .clk_74b(clk_74b),
        .cart_tran_bank2(gp_ad[15:8]), .cart_tran_bank2_dir(), .cart_tran_bank3(gp_ad[7:0]), .cart_tran_bank3_dir(),
        .cart_tran_bank1(gp_a), .cart_tran_bank1_dir(), .cart_tran_bank0(gp_c), .cart_tran_bank0_dir(),
        .cart_tran_pin30(gp_cs2), .cart_tran_pin30_dir(), .cart_pin30_pwroff_reset(), .cart_tran_pin31(), .cart_tran_pin31_dir(),
        .port_ir_rx(1'b0), .port_ir_tx(), .port_ir_rx_disable(),
        .port_tran_si(), .port_tran_si_dir(), .port_tran_so(), .port_tran_so_dir(),
        .port_tran_sck(), .port_tran_sck_dir(), .port_tran_sd(), .port_tran_sd_dir(),
        .cram0_a(cram0_a), .cram0_dq(cram0_dq), .cram0_wait(cram0_wait), .cram0_clk(cram0_clk), .cram0_adv_n(cram0_adv_n),
        .cram0_cre(cram0_cre), .cram0_ce0_n(cram0_ce0_n), .cram0_ce1_n(cram0_ce1_n), .cram0_oe_n(cram0_oe_n),
        .cram0_we_n(cram0_we_n), .cram0_ub_n(cram0_ub_n), .cram0_lb_n(cram0_lb_n),
        .cram1_a(cram1_a), .cram1_dq(cram1_dq), .cram1_wait(cram1_wait), .cram1_clk(cram1_clk), .cram1_adv_n(cram1_adv_n),
        .cram1_cre(cram1_cre), .cram1_ce0_n(cram1_ce0_n), .cram1_ce1_n(cram1_ce1_n), .cram1_oe_n(cram1_oe_n),
        .cram1_we_n(cram1_we_n), .cram1_ub_n(cram1_ub_n), .cram1_lb_n(cram1_lb_n),
        .dram_a(dram_a), .dram_ba(dram_ba), .dram_dq(dram_dq), .dram_dqm(dram_dqm), .dram_clk(dram_clk),
        .dram_cke(dram_cke), .dram_ras_n(dram_ras_n), .dram_cas_n(dram_cas_n), .dram_we_n(dram_we_n),
        .sram_a(sram_a), .sram_dq(sram_dq), .sram_oe_n(sram_oe_n), .sram_we_n(sram_we_n), .sram_ub_n(sram_ub_n), .sram_lb_n(sram_lb_n),
        .vblank(1'b0), .dbg_tx(), .dbg_rx(1'b0), .user1(), .user2(1'b0), .aux_sda(), .aux_scl(), .vpll_feed(),
        .video_rgb(video_rgb), .video_rgb_clock(video_clk), .video_rgb_clock_90(video_clk90), .video_de(video_de),
        .video_skip(video_skip), .video_vs(video_vs), .video_hs(video_hs),
        .audio_mclk(), .audio_adc(1'b0), .audio_dac(), .audio_lrck(),
        .bridge_endian_little(bridge_endian_little), .bridge_addr(bridge_addr), .bridge_rd(bridge_rd),
        .bridge_rd_data(bridge_rd_data), .bridge_wr(bridge_wr), .bridge_wr_data(bridge_wr_data),
        .cont1_key(cont1_key), .cont2_key(32'b0), .cont3_key(32'b0), .cont4_key(32'b0),
        .cont1_joy(32'b0), .cont2_joy(32'b0), .cont3_joy(32'b0), .cont4_joy(32'b0),
        .cont1_trig(16'b0), .cont2_trig(16'b0), .cont3_trig(16'b0), .cont4_trig(16'b0));

    // ---------------- memory models ----------------
    wire #2.0 chip_clk = dram_clk;
    sdram_chip_model #(.CAS(3), .T_AC(6.0), .T_OH(2.5), .T_RET(2.0), .NAME("sdram")) sdram_chip (
        .clk(chip_clk), .cke(dram_cke), .ncs(1'b0), .nras(dram_ras_n), .ncas(dram_cas_n), .nwe(dram_we_n),
        .a(dram_a), .ba(dram_ba), .dqm(dram_dqm), .dq(dram_dq));
    cram_model #(.NAME("cram0"), .W_ADJ(1)) cram0 (.sclk(dut.clk_mem), .clk(cram0_clk), .a(cram0_a), .dq(cram0_dq), .wait_o(cram0_wait),
        .adv_n(cram0_adv_n), .cre(cram0_cre), .ce0_n(cram0_ce0_n), .ce1_n(cram0_ce1_n), .oe_n(cram0_oe_n),
        .we_n(cram0_we_n), .ub_n(cram0_ub_n), .lb_n(cram0_lb_n));
    cram_model #(.NAME("cram1"), .W_ADJ(1)) cram1 (.sclk(dut.clk_mem), .clk(cram1_clk), .a(cram1_a), .dq(cram1_dq), .wait_o(cram1_wait),
        .adv_n(cram1_adv_n), .cre(cram1_cre), .ce0_n(cram1_ce0_n), .ce1_n(cram1_ce1_n), .oe_n(cram1_oe_n),
        .we_n(cram1_we_n), .ub_n(cram1_ub_n), .lb_n(cram1_lb_n));

    // async SRAM (128K x 16) with the access times Phase 1 measured on the
    // Pocket (phase1-foundation.md): reads sampled 29.9 ns after the address
    // failed and 39.8 ns passed, and WE# needs 39.8 ns too. The model updates
    // its output on falling clk_sys edges, so its age is half a clock (7.45
    // ns) short of the sample's: T_AA 30 stands for 37.45 ns. A shorter
    // access reads garbled data, a shorter WE# pulse stores it inverted.
    sram_model #(.T_AA(30.0), .T_WP(38.0)) u_sram (.clk(dut.clk_sys), .a(sram_a), .dq(sram_dq),
        .oe_n(sram_oe_n), .we_n(sram_we_n), .ub_n(sram_ub_n), .lb_n(sram_lb_n));

    // ---------------- files ----------------
    reg [31:0] rom [0:(1<<ROM_AW)-1];      // 64 MiB unless the ROM is larger (ROM_AW)
    reg [31:0] b9 [0:1023], b7 [0:4095], fw [0:131071], sv [0:262143], bt [0:12287];
    reg [31:0] dg [0:131071];               // +diagin: slot 11's file (the PSRAM probe card's log, core_top_ds PSB)
    integer sdg = 0;
    integer romsize = 0, s9 = 4096, s7 = 16384, sfw = 262144, ssv = 0;
    reg [31:0] gbarom [0:65535];            // +gba=FILE +gbasize=N: data slot 13's .gba (deferload, GBA_SLOT), up to 256 KiB
    integer gbasize = 0;
    // +gbaname=PATH: slot 13's file name (0x0190); +gbasav=FILE +gbasavsize=N +gbasavname=PATH: the save on the card,
    // opened into slot 14 by its path (0x0192), read (0x0180) and written back (0x0184). +gbapoke=N: N frames after the
    // ROM cache is ready the DS writes the flash (one word, and the write strobe)
    reg [31:0] gsv [0:32767];
    integer gsvsize = 0, gsv_open = 0, gsv_wr = 0, gbapoke = -1;
    string romname = ""; initial void'($value$plusargs("romname=%s", romname));
    string gbaname = "/Assets/gba/common/Hacks/A b.v2.gba", gsvname = "/Saves/gba/common/Hacks/A b.v2.sav";
    task automatic serve_file(input [15:0] c);      // 0x0190 / 0x0192
        reg [31:0] id, ptr, w;
        string nm;
        integer res;
        read_reg(32'hF800_1020, id); read_reg(32'hF800_1024, ptr);
        write_reg(32'hF800_1000, 32'h6275_0000);
        repeat (lat) @(negedge clk_74a);
        if (c == 16'h0190) begin
            // (slot 1's, +romname=PATH: the started file, for the cheats of one copy; none: an error)
            if (id != 13 && id != 1 || (ptr & ~32'h0007_0000) != 32'h2000_0000) $fatal(1, "get file name of slot %0d to %h", id, ptr);
            nm = id == 1 ? romname : gbasize != 0 ? gbaname : "";
            for (integer n = 0; n < 64; n++) begin
                w = 0;
                for (integer b = 0; b < 4; b++) if (4*n + b < nm.len()) w[8*b +: 8] = nm[4*n + b];
                write_bus(ptr + 4*n, w);
            end
            res = nm.len() != 0 ? 0 : 1;
        end else begin
            if (id != 14 || ptr != 32'h6000_0000) $fatal(1, "open file into slot %0d from %h", id, ptr);
            nm = ""; w = 1;
            for (integer n = 0; n <= 66; n++) begin
                @(negedge clk_74a);
                if (n >= 1 && n <= 64) for (integer b = 0; b < 4; b++) if (w != 0) begin
                    if (bridge_rd_data[8*b +: 8] == 0) w = 0; else nm = $sformatf("%s%c", nm, bridge_rd_data[8*b +: 8]);
                end
                if (n >= 65 && bridge_rd_data != 0) $fatal(1, "open file: flags or size %h", bridge_rd_data);
                bridge_addr = ptr + 4*n; bridge_rd = 1;
                repeat (4) @(negedge clk_74a);
                bridge_rd = 0;
                repeat (84) @(negedge clk_74a);
            end
            gsv_open = gsvsize != 0 && nm == gsvname;
            res = gsv_open ? 0 : 3;
        end
        $display("[%0t] APF %h slot %0d '%s': %0d", $time, c, id, nm, res);
        write_reg(32'hF800_1000, {16'h6F6B, 16'(res)});
    endtask
    integer gck = 0;
    // +gsvtest: the flash's SDRAM (words 0x30000-0x37FFF) at the frame before the write: the file, or erased
    integer gb_bad = 0;
    always @(posedge dut.clk_sys) if ($test$plusargs("gsvtest") && dut.frame_pulse && dut.cache_ready && gck == gbapoke - 1) begin
        gb_bad = 0;
        for (integer n = 0; n < 32768; n++) if (sd_peek32(24'h03_0000 + n) !== (gsvsize >= 32'h2_0000 ? gsv[n] : 32'hFFFF_FFFF)) gb_bad++;
        $display("GSV: %0d words of the flash wrong (ready %b, .gba %0d)", gb_bad, dut.cache_ready, gbasize);
        // the DS card's header, its first block in the ROM cache as the controller left it: the game's (2026-12-21: the
        // save's buffer had wiped it, and the DS menu found no card)
        gb_bad = 0;
        for (integer n = 0; n < 1024; n++) if (sd_peek32(24'h40_0000 + {sd_peek32(24'h30_0000) & 32'h3FFF, 10'd0} + n) !== rom[n]) gb_bad++;
        $display("GSV: DS card header block: valid %b, %0d words wrong", (sd_peek32(24'h30_0000) >> 16) & 1, gb_bad);
    end
    always @(posedge dut.clk_sys) if (gbapoke >= 0 && dut.frame_pulse && dut.cache_ready) begin
        gck <= gck + 1;
        if (gck == gbapoke + 8) begin $display("GSV: %0d GBA saves written, word 1234 %h", gsv_wr, gsv[16'h1234]); $finish; end
        if (gck == gbapoke) begin
            sd_poke32(24'h03_1234, 32'hC0DE_D00D);
            force dut.ds.gba_dirty = 1'b1; dut.sv_tgl = !dut.sv_tgl;
        end
    end
    reg [8*256-1:0] fname;

    // ---------------- APF firmware model (Phase 1's) ----------------
    function automatic [31:0] swap(input [31:0] v);
        swap = {v[7:0], v[15:8], v[23:16], v[31:24]};
    endfunction
    // clocks per data word: 40 (540 ns) is still ~4x the Pocket bridge's
    // measured rate (1.75 MB/s). At 16 the FIFO overflowed while the DS drew
    // (NSMB) and dropped ROM-cache data, which hardware never does (its log
    // shows no overflow); an overflow now fails the run.
    integer wspace = 40;
    task automatic write_bus(input [31:0] addr, input [31:0] data);
        @(negedge clk_74a); bridge_addr = addr; bridge_wr_data = data;
        @(negedge clk_74a); bridge_wr = 1;
        @(negedge clk_74a); bridge_wr = 0;
    endtask
    task automatic write_data(input [31:0] addr, input [31:0] data);
        write_bus(addr, data);
        repeat (wspace > 3 ? wspace - 3 : 0) @(negedge clk_74a);
    endtask
    task automatic read_bus(input [31:0] addr, output [31:0] data);
        @(negedge clk_74a); bridge_addr = addr; bridge_rd = 1;
        repeat (4) @(negedge clk_74a);
        data = bridge_rd_data; bridge_rd = 0;
    endtask
    task automatic write_reg(input [31:0] addr, input [31:0] v); write_bus(addr, swap(v)); endtask
    task automatic read_reg(input [31:0] addr, output [31:0] v);
        reg [31:0] r; read_bus(addr, r); v = swap(r);
    endtask
    task automatic host_command(input [15:0] command);
        reg [31:0] result;
        write_reg(32'hF800_0000, {16'h434D, command});
        result = 0;
        for (integer n = 0; n < 100000 && result[31:16] !== 16'h4F4B; n++) read_reg(32'hF800_0000, result);
        if (result[31:16] != 16'h4F4B) $fatal(1, "APF host command %h result %h", command, result);
    endtask
    // the cheats (CHEATS, docs/results/cheats-20261222): +cheatp=HEX nds_cheat.bin (slot 15), +cheatf=HEX +cheatfsize=N the Cheat
    // Manager's file (slot 16; first with +cheatfirst). The traps are counted, and the clk_sys from each to the program's answer
    reg [31:0] chp [0:4095];
    reg [31:0] chf [0:6143];
    integer chfsize = 0, ch_n = 0, ch_t = 0, ch_max = 0, ch_sum = 0, ch_min = 1 << 30; reg ch_d = 0;
    always @(posedge dut.clk_sys) begin
        ch_d <= dut.ds.ss_ctrap; ch_t <= dut.ds.ss_ctrap ? ch_t + 1 : 0;
        if (ch_d && !dut.ds.ss_ctrap) begin
            ch_n = ch_n + 1; ch_sum = ch_sum + ch_t; if (ch_t > ch_max) ch_max = ch_t; if (ch_t < ch_min) ch_min = ch_t;
            if (ch_n <= 3 || ch_n % 10 == 0) $display("CHEATS trap %0d taken after %0d clk_sys (shortest %0d, longest %0d), video frame %0d", ch_n, ch_t, ch_min, ch_max, v_frames);
        end
    end
    // +noclear: the boot program does not clear main RAM and VRAM (they keep the models' random contents): 20 frames less
    // +clear2: but it does at a restart (PWR_RESTART), as on the Pocket
    initial if ($test$plusargs("noclear")) force dut.ds.mem_dirty = 1'b0;
    always @(posedge dut.rs_on) begin
        $display("RESTART at %0t, video frame %0d", $time, v_frames);
        if ($test$plusargs("clear2")) force dut.ds.mem_dirty = 1'b1;
    end
    always @(posedge dut.ds.u_ss.con) $display("CHEATS on at %0t, video frame %0d", $time, v_frames);
    task automatic load_slot(input [15:0] id, input [31:0] base, input integer size, input integer which);
        write_reg(32'hF800_0020, {16'b0, id});
        write_reg(32'hF800_0024, size);
        host_command(16'h0082);
        for (integer n = 0; n < size / 4; n++)
            write_data(base + n*4, which == 0 ? b9[n] : which == 1 ? b7[n] : which == 2 ? fw[n] : which == 4 ? bt[n] : which == 5 ? dg[n] : which == 6 ? chp[n] : which == 7 ? chf[n] : sv[n]);
    endtask
    // the ROM cache's target reads (0x0180): by default the fast host (60
    // clocks, then wspace a word), so scene imports release in time.
    // +realbridge: the Pocket's measured bridge, about 0.9 ms per command
    // (docs/sd-probe.md "First hardware result") and about 1 MB/s under load
    // (phase1's pass B: 8 KiB in 7.7 ms): lat 66,825 clk_74a, twspace 297.
    // The fast host is about 1,000x / 7x faster, so ROM-cache misses cost
    // far less than on the Pocket: use +realbridge for boot/load timing.
    // +link: as measured with NDSPlay19's log and the SD probe (docs/results/cart-load-20261222): the first word after
    // 1.77 ms, 2.13 ms a 4 KiB block, done 0.4 ms after the last word (lat 131,400, twspace 154, tdone 29,700)
    // +ratab=HEX: the ROM cache's table as the plugin gives it, a word a block ([31:29] the read-ahead; run.py --ratab)
    // +cartlog: each DS frame, the card words read so far and the commands served
    integer lat = 60, twspace = -1, tdone = 0, served = 0, flushes = 0;
    integer pw_lose = 0, pw_lost = 0;     // +pwrlose=N (pwr_probe.svh): here, as the target read uses them in every build
    reg [31:0] rtc_d = 0, rtc_t = 0;
    reg [63:0] rtc_v = 0;
    reg rtc2 = 0;
    integer rtc_fr = 0;                    // video frames, for +rtc2
    always @(posedge dut.clk_sys) if (dut.frame_pulse) rtc_fr++;
    function automatic [31:0] rom_word(input integer off);
        reg [31:0] w;
        w = rom[off / 4];
        for (integer b = 0; b < 4; b++) if (off + b >= romsize) w[b*8 +: 8] = 8'hEE;
        rom_word = w;
    endfunction
    // +ss_drop: a command still posted as a state's read-out begins is never answered, nor any after it (openfpga-PlayStation test41, on hardware)
    bit ss_dead = 0;
    always @(posedge clk_74a) if ($test$plusargs("ss_drop") && !ss_dead && dut.ss_run && dut.commands.targ_st == 2'd1) begin
        ss_dead = 1; $display("SS a command of the core's posted as the read-out begins: the Pocket answers none any more, video frame %0d", v_frames);
    end
    function automatic bit ss_dropped(); return ss_dead; endfunction
    task automatic serve_target();
        reg [31:0] status, id, offset, addr, length;
        read_reg(32'hF800_1000, status);
        if (status[31:16] !== 16'h636D) return;
        if (status[15:0] == 16'h0140) begin write_reg(32'hF800_1000, 32'h6F6B_0000); return; end
        // the save during play (nds_apf_host SAVE_FLUSH): the Pocket reads the window and writes the file
        if (status[15:0] == 16'h0184) begin
            read_reg(32'hF800_1020, id); read_reg(32'hF800_1024, offset);
            read_reg(32'hF800_1028, addr); read_reg(32'hF800_102C, length);
            if (!(id == 14 && gsv_open && gsvsize >= 32'h2_0000 && length == 32'h2_0000 && offset == 0 && addr == 32'h6000_0000) && (id != 10 || offset != 0 || addr != 32'h6000_0000 || length == 0 || length > 32'h0010_0000))
                $fatal(1, "target write of slot %0d, offset %h, from %h, length %0d", id, offset, addr, length);
            write_reg(32'hF800_1000, 32'h6275_0000);
            repeat (lat) @(negedge clk_74a);
            // as save_quit: each read takes the answer to the read before
            for (integer n = 0; n <= length / 4; n++) begin
                @(negedge clk_74a); if (n != 0) begin if (id == 14) gsv[n - 1] = bridge_rd_data; else sv[n - 1] = bridge_rd_data; end
                bridge_addr = addr + n * 4; bridge_rd = 1;
                repeat (4) @(negedge clk_74a);
                bridge_rd = 0;
                repeat (84) @(negedge clk_74a);
            end
            if (id == 14) begin gsv_wr++; $display("[%0t] GBA save written: word 1234 %h, first %h, last %h", $time, gsv[16'h1234], gsv[0], gsv[32767]); end
            else flushes++;
            $display("[%0t] save written during play: %0d bytes, first word %h (%0d so far)", $time, length, sv[0], flushes);
            write_reg(32'hF800_1000, 32'h6F6B_0000);
            return;
        end
        if (status[15:0] == 16'h0190 || status[15:0] == 16'h0192) begin serve_file(status[15:0]); return; end
        if (status[15:0] != 16'h0180) $fatal(1, "APF target opcode %h", status[15:0]);
        read_reg(32'hF800_1020, id); read_reg(32'hF800_1024, offset);
        read_reg(32'hF800_1028, addr); read_reg(32'hF800_102C, length);
        if (id == 14) begin
            if (addr != 32'h2000_0000 || !gsv_open) $fatal(1, "slot 14 read to %h, open %0d", addr, gsv_open);
            write_reg(32'hF800_1000, 32'h6275_0000);
            for (integer n = 0; n < length / 4 && offset + 4*n < gsvsize; n++) write_bus(addr + n*4, gsv[(offset + n*4) / 4]);
            write_reg(32'hF800_1000, offset + length > gsvsize ? 32'h6F6B_0002 : 32'h6F6B_0000);
            return;
        end
        if (id != 1 && !(id == 13 && gbasize != 0)) $fatal(1, "target read of slot %0d", id);
        if (length == 0 || offset + length > (id == 13 ? gbasize : romsize)) $fatal(1, "target read outside the file: offset %h length %0d", offset, length);
        if ((addr & ~32'h0007_0000) != 32'h2000_0000) $fatal(1, "target read to bridge %h", addr);    // ([18:16]: LINK_FIX 1's number of the try)
        write_reg(32'hF800_1000, 32'h6275_0000);
        repeat (lat) @(negedge clk_74a);
        served++;
        for (integer n = 0; n < (length + 3) / 4; n++) begin
            // +pwrlose=N: the read under way at a switch-off, and the N - 1 after it, get no more words and no end
            if (pw_lose > 0 && (pw_lost > 0 || dut.rs_pend || dut.rs_on)) begin
                pw_lose--; pw_lost++; $display("[%0t] pwr: a card read's answer lost after %0d of %0d words (%0d so far)", $time, n, length / 4, pw_lost);
                return;
            end
            write_bus(addr + n*4, id == 13 ? gbarom[(offset + n*4) / 4] : rom_word(offset + n*4));
            repeat (twspace > 3 ? twspace - 3 : 0) @(negedge clk_74a);
        end
        repeat (tdone) @(negedge clk_74a);
        write_reg(32'hF800_1000, 32'h6F6B_0000);
    endtask

    // ---- save states as the Pocket asks for them (APF 0x00A0 / 0x00A4; docs/state-import.md "The save program")
    // +ss_save=N +ss_out=F: N video frames after the release ask for a save, then read the state back and write it to F
    // +ss_load=N +ss_in=F: write F into the buffer and ask for a load. The bridge carries the first and last 2 KiB (checked
    // against the SDRAM), the model's memory the rest: 2 MB over the bridge would be 40 more frames a run; +ss_full all. A save is read whole (the hold on the card ends with its last word): +ss_short the first 2,048 words
    // +ss_rest: the program was built for a shorter main RAM (sw/savestate build.sh MAIN=): the bench carries the rest
    integer ss_fs = -1, ss_fl = -1, ss_st = 0, ss_t0 = 0, ss_rest = 0, ss_bad = 0;
    reg [8*256-1:0] ss_f;
    reg [31:0] ssm [0:(1<<20)-1];
    reg [31:0] ss_main [0:(1<<20)-1];
    initial begin void'($value$plusargs("ss_save=%d", ss_fs)); void'($value$plusargs("ss_load=%d", ss_fl)); void'($value$plusargs("ss_rest=%d", ss_rest)); end
    task automatic ss_cmd(input [15:0] c, input ask, output [2:0] res);
        reg [31:0] r;
        write_reg(32'hF800_0020, {31'd0, ask});
        write_reg(32'hF800_0000, {16'h434D, c});
        r = 0;
        for (integer n = 0; n < 100000 && r[31:16] !== 16'h4F4B; n++) read_reg(32'hF800_0000, r);
        if (r[31:16] != 16'h4F4B) $fatal(1, "APF save state command %h: %h", c, r);
        res = r[2:0];
    endtask
    bit ss_seq, ss_kon = 0; integer ss_ln = 0; reg [6:0] ss_pm; reg [3:0] bad3;
    initial ss_seq = $test$plusargs("ss_seq");
    always @(posedge dut.clk_sys) if (dut.ds.ss_mode && dut.ds.g_snd.u_snd.keyon[3]) ss_kon <= 1;
    // +ss_bit8: a save as the DS has it after a start with Skip Firmware Off: bit 8 in the ARM9's kept copy of BOOTCTL (0x20F00)
    always @(posedge dut.ds.ss_mode) if (ss_st == 1 && $test$plusargs("ss_bit8")) begin
        repeat (200) @(posedge dut.clk_sys);
        $display("SS kept BOOTCTL %h, bit 8 set", {u_sram.mem[32'h10781], u_sram.mem[32'h10780]}); u_sram.mem[32'h10780] |= 16'h100;
    end
    // the state's own length of main RAM (its header's sixth word) is what the bench does not carry. run.py asks before the run; this is for a state made in it
    task automatic ss_same();
        if (ssm[5] != (ss_rest != 0 ? ss_rest : 32'h40_0000))
            $fatal(1, "SS: the state holds %0d bytes of main RAM, +ss_rest says %0d (0: all 4194304): the load would be refused", ssm[5], ss_rest);
    endtask
    integer lid_st = 0, lid_on = -1, lid_off = 0;
    initial begin void'($value$plusargs("lid_on=%d", lid_on)); void'($value$plusargs("lid_off=%d", lid_off)); end
    task automatic ss_step();
        reg [2:0] res; reg [31:0] v, w, size;
        integer n, words;
        string path;
        if (imp_frame < 0) return;
        // +lid_on=A +lid_off=B: the menu's Close Lid On and Off, video frames counted as +ss_save's
        if (lid_st == 0 && lid_on >= 0 && v_frames >= imp_frame + lid_on || lid_st == 1 && v_frames >= imp_frame + lid_off) begin
            lid_st++; write_reg(32'h5000_0000 + 32'(4 * dut.SET_CLOSE_LID_IDX), 32'(lid_st == 1)); $display("SS menu lid %0s, video frame %0d", lid_st == 1 ? "closed" : "open", v_frames);
        end
        if (ss_st == 0 && ss_fs >= 0 && v_frames >= imp_frame + ss_fs && !(ss_fl >= 0 && $test$plusargs("ss_then"))) begin
            ss_cmd(16'h00A0, 1, res); ss_st = 1; ss_t0 = v_frames; $display("SS save asked, video frame %0d (%0d)", v_frames, res);
        end else if (ss_st == 0 && ss_fl >= 0 && v_frames >= imp_frame + ss_fl) begin
            void'($value$plusargs("ss_in=%s", ss_f)); $readmemh(ss_f, ssm);
            ss_same();
            // +ss_seq: the state, loaded as a start with Skip Firmware On left the card, then as one with it Off, then damaged
            if (ss_seq) begin
                dut.ds.u_io.bootctl[8] = ss_ln == 1; dut.ds.u_cart.k1_kd = ss_ln == 1;
                if (ss_ln == 2) begin ssm[3] ^= 32'h100; dut.ds.g_snd.u_snd.busy[3] = 1'b1; end
                ss_pm = dut.ds.u_spi.p_r0; ss_kon = 0;
                $display("SS seq load %0d: %s", ss_ln, ss_ln == 0 ? "Skip Firmware On" : ss_ln == 1 ? "Skip Firmware Off" : "one bit of the checksum wrong");
            end
            words = ssm[2] / 4;
            for (n = 0; n < words; n++) if ($test$plusargs("ss_full") || n < 512 || n >= words - 512) write_data(32'h6040_0000 + 4 * n, ssm[n]); else sd_poke32(24'h10_0000 + n, ssm[n]);
            if (ss_rest != 0 && !(ss_seq && ss_ln == 2)) begin path = $sformatf("%0s.main", ss_f); $readmemh(path, ss_main); end
            repeat (2000) @(negedge clk_74a);
            ss_cmd(16'h00A4, 1, res); ss_st = 2; ss_t0 = v_frames; $display("SS load asked, video frame %0d (%0d), %0d words", v_frames, res, words);
        end else if (ss_st == 1) begin
            repeat (20000) @(negedge clk_74a);
            ss_cmd(16'h00A0, 0, res);
            if (res == 1) return;
            read_reg(32'hF800_0048, size); read_reg(32'hF800_0044, v);
            $display("SS save answer %0d after %0d frames, at %h, %0d bytes", res, v_frames - ss_t0, v, size);
            ss_st = 3;
            if (res != 2) return;
            void'($value$plusargs("ss_out=%s", ss_f));
            words = size / 4;
            repeat (2000) @(negedge clk_74a);
            for (n = 0; n < words; n++) ssm[n] = sd_peek32(24'h10_0000 + n);
            // (each read takes the answer to the read before: save_quit)
            for (n = 0; n <= ($test$plusargs("ss_short") ? 2048 : words); n++) begin
                @(negedge clk_74a); if (n != 0 && bridge_rd_data !== ssm[n - 1]) begin ss_bad++; if (ss_bad < 5) $display("SS bridge word %0d: %h, buffer %h", n - 1, bridge_rd_data, ssm[n - 1]); end
                bridge_addr = v + 4 * n; bridge_rd = 1;
                repeat (4) @(negedge clk_74a);
                bridge_rd = 0;
                repeat (84) @(negedge clk_74a);
            end
            $display("SS read back: %0d words wrong over the bridge", ss_bad);
            $writememh(ss_f, ssm, 0, words - 1);
            if ($test$plusargs("ss_again")) begin ss_fs = -1; ss_st = 0; end      // (then +ss_load in the same run)
        end else if (ss_st == 2 && $test$plusargs("ss_cut") && dut.ds.u_ss.run && dut.ds.u_ss.isl) begin
            // +ss_cut=N: N us into a load's program a save is asked (the Pocket can: a wake's load is answered before it runs).
            // Its answer must be a state, not the load's end
            integer cut; void'($value$plusargs("ss_cut=%d", cut)); repeat (cut * 74) @(negedge clk_74a);
            $display("SS cut: a save asked with the load's program at work %b, video frame %0d", dut.ds.u_ss.run, v_frames);
            ss_cmd(16'h00A0, 1, res); ss_st = 1; ss_t0 = v_frames; ss_ct = 1;
        end else if (ss_st == 2) begin
            repeat (20000) @(negedge clk_74a);
            ss_cmd(16'h00A4, 0, res);
            if (res == 1) return;
            $display("SS load answer %0d after %0d frames", res, v_frames - ss_t0);
            ss_st = 3;
            if (ss_fs >= 0 && $test$plusargs("ss_then")) begin ss_fl = -1; ss_st = 0; end     // +ss_then: a load first, then the save (+ss_save)
            if (ss_seq) begin
                bad3 = {res != (ss_ln == 2 ? 3 : 2), dut.ds.u_cart.k1_wt || ss_ln < 2 && (dut.ds.u_io.bootctl[8] || dut.ds.u_io.bootctl[0]), dut.ds.u_spi.p_r0 != ss_pm, ss_ln == 2 && ss_kon};
                $display("SS seq load %0d %s: answer %0d, BOOTCTL %h, card in its KEY1 start %b, power manager %h (before %h), channel restarted %b", ss_ln,
                         bad3 == 0 ? "PASS" : "FAIL", res, dut.ds.u_io.bootctl, dut.ds.u_cart.k1_wt, dut.ds.u_spi.p_r0, ss_pm, ss_kon);
                if (ss_ln == 2) begin repeat (400000) @(negedge clk_74a); $finish; end
                ss_ln++; ss_fl = v_frames - imp_frame + 1; ss_st = 0;
            end
        end
    endtask
    // the program at work: main RAM past its own part, carried by the bench
    reg st_d = 1'b1; always @(posedge dut.clk_sys) if ($test$plusargs("ss_wake")) begin st_d <= dut.ds.u_ss.st; if (dut.ds.u_ss.st !== st_d) $display("[%0t] SS wake: the DS starting %0d, video frame %0d, load asked %b, pc9 %h pc7 %h", $time, dut.ds.u_ss.st, v_frames, dut.ds.ss_rd[1:0], ss_pc[0], ss_pc[1]); end
    // +noclear: the boot program does not clear main RAM and VRAM: 20 frames less
    // (+ss_cut: once a frame what the save waits for)
    bit ss_ct = 0;
    always @(posedge dut.clk_sys) if (ss_ct && dut.ds.line_start && dut.ds.vcount == 9'd193)
        $display("SS cut frame %0d: hv %b hvs %b ask %b asl %b run %b fin %b bad %b trap %b mode %b svw %b off %b busy %b isl %b, pc9 %h pc7 %h", v_frames, dut.ds.u_ss.hv, dut.ds.u_ss.hvs,
                 dut.ds.u_ss.ask, dut.ds.u_ss.asl, dut.ds.u_ss.run, dut.ds.u_ss.fin, dut.ds.u_ss.bad, dut.ds.u_ss.trap, dut.ds.ss_mode, dut.ds.u_ss.svw, dut.ds.u_ss.off, dut.ds.u_ss.busy, dut.ds.u_ss.isl, ss_pc[0], ss_pc[1]);
    // +ss_nosvw: a save does not wait for the game's own save to reach the SD card (64 frames after a load has written it)
    initial if ($test$plusargs("ss_nosvw")) force dut.ss_svw = 1'b0;
    initial if ($test$plusargs("noclear")) force dut.ds.mem_dirty = 1'b0;
    // +ss_wake: once a frame what the start does with the held load
    bit ss_wk = 0;
    always @(posedge dut.clk_sys) if (ss_wk && dut.ds.line_start && dut.ds.vcount == 9'd200)
        $display("SS wake frame %0d: ask %b trap %b run %b slp %b lid %b, KEY1 start %b, power manager %h, POWCNT1 %h, pc9 %h pc7 %h", v_frames, dut.ds.ss_rd[1:0], dut.ds.ss_trap, dut.ds.u_ss.run, dut.ds.u_ss.slp,
                 dut.ds.ss_lid, dut.ds.cart_k1, dut.ds.u_spi.p_r0, dut.powcnt1, ss_pc[0], ss_pc[1]);
    // +ss_card: twice a frame, the DS's card transfer and the command with the Pocket
    always @(posedge dut.clk_sys) if ($test$plusargs("ss_card") && dut.ds.line_start && dut.ds.vcount[6:0] == 7'd40)
        $display("SS card frame %0d line %0d: block %b, %0d words left of %h, state %0d; command state %0d, held %b, with the Pocket %b, program %b", v_frames, dut.ds.vcount, dut.ds.u_cart.ro_start,
                 dut.ds.u_cart.left, dut.ds.u_cart.raddr, dut.ds.u_cart.rs, dut.host.tst, dut.fc_hold, dut.rd_fly74, dut.ds.u_ss.run);
    always @(posedge dut.ds.ss_mode) begin
        integer n;
        #1; if (dut.ds.u_ss.run) begin         // (the boot program too uses the save mode, to clear the kept copies)
        $display("SS program starts at %0t, video frame %0d, asleep %b, the card's block under way %b (%0d words left)", $time, v_frames, dut.ds.u_ss.slp, dut.ds.u_cart.ro_start, dut.ds.u_cart.left);
        if (ss_rest != 0 && ss_st == 2) begin
            // only once the program has taken the state (its own word, step 3: header and checksum good, nothing unpacked yet). A refused one
            // leaves the game as it was. Not the load's answer: with that the game runs again (step is 1 or 2 by the 3000th clock)
            repeat (3000) @(posedge dut.clk_sys);
`ifndef SS_REST_MUT                         // (mutant: written without asking, up to 2026-12-30: the refused load's game went on in the state's memory)
            while (dut.ds.ss_mode && ss_w(32'hC16) < 3) @(posedge dut.clk_sys);
`endif
            $display("SS main RAM's rest %0s at %0t (the program's step %0d)", dut.ds.ss_mode ? "written" : "NOT written, the state was refused,", $time, ss_w(32'hC16));
            if (dut.ds.ss_mode) for (n = ss_rest / 4; n < (1 << 20); n++) begin cram0.mem[n] = ss_main[n][15:0]; cram1.mem[n] = ss_main[n][31:16]; end
        end else if (ss_rest != 0) begin
            string path;
            repeat (3000) @(posedge dut.clk_sys);
            for (n = 0; n < (1 << 20); n++) ss_main[n] = {cram1.peek(n), cram0.peek(n)};
            path = $sformatf("%0s.main", ss_f); void'($value$plusargs("ss_out=%s", ss_f)); path = $sformatf("%0s.main", ss_f);
            $writememh(path, ss_main);
        end
        end
    end
    // +ss_hivec: the ARM9's vectors at 0xFFFF0000 from the first trap on. A program with its vectors in the ITCM (CP15 control
    // bit 13 clear: libnds homebrew) gets the trap itself, and the save program never starts
    always @(posedge dut.ds.ss_trap) if ($test$plusargs("ss_hivec")) dut.ds.u_cpud.g_one.u_cpu.u_mem9.ctrl[13] = 1'b1;
    // progress every millisecond while the program runs: its position in the buffer (+ss_pos=HEX: the window word of ss9.c's
    // pos), the meeting's words, both CPUs' last retired PC
    integer ss_posw = 0; initial void'($value$plusargs("ss_pos=%h", ss_posw));
    reg [31:0] ss_pc [0:1];
    always @(posedge dut.clk_sys) if (dut.dbg_retire) ss_pc[dut.dbg_tid] = dut.dbg_pc;
    function automatic [31:0] ss_w(input integer w); ss_w = {u_sram.mem[32'h12000 + 2 * w + 1], u_sram.mem[32'h12000 + 2 * w]}; endfunction
    initial forever begin
        #1ms;
        if (dut.ds.ss_mode) $display("SS %0t frame %0d: pos %h in7 %0d go %0d at7 %0d at9 %0d pc9 %h pc7 %h", $time, v_frames, ss_w(ss_posw),
            ss_w(32'hC10), ss_w(32'hC11), ss_w(32'hC12), ss_w(32'hC13), ss_pc[0], ss_pc[1]);
    end
    always @(negedge dut.ds.ss_mode) $display("SS program ends at %0t, video frame %0d", $time, v_frames);
    // IF as the program leaves it (a load puts the flags pending at the save back: sys_irq's put), and +ss_ifpoke7=HEX /
    // +ss_ifpoke9=HEX (test only): flags set as the program ends, for a state of version 1, which carries none
    reg [31:0] ifpoke7 = 0, ifpoke9 = 0; bit ifp = 0;
    initial begin void'($value$plusargs("ss_ifpoke7=%h", ifpoke7)); void'($value$plusargs("ss_ifpoke9=%h", ifpoke9)); end
    always @(negedge dut.ds.ss_mode) ifp = 1;
    always @(negedge dut.ds.u_sys.clk) if (ifp) begin
        ifp = 0;
        dut.ds.u_sys.u_irq7.iflag = dut.ds.u_sys.u_irq7.iflag | ifpoke7;
        dut.ds.u_sys.u_irq9.iflag = dut.ds.u_sys.u_irq9.iflag | ifpoke9;
        $display("SS IF at the program's end: IF9 %h IF7 %h%s", dut.ds.u_sys.u_irq9.iflag, dut.ds.u_sys.u_irq7.iflag,
                 (ifpoke7 | ifpoke9) != 0 ? " (poked)" : "");
    end
    always @(posedge dut.ds.ss_mode) $display("SS IF as the program starts: IF9 %h IF7 %h", dut.ds.u_sys.u_irq9.iflag, dut.ds.u_sys.u_irq7.iflag);
    // the save chip's status (write enable: bit 1) at the program's end; +ss_wel0: a load starts with it off (a session that has
    // written nothing yet, or a wake), so the load must turn it on (sw/savestate ss9.c save_wren)
    always @(posedge dut.ds.ss_mode) if (ss_st == 2 && $test$plusargs("ss_wel0")) begin
        repeat (100) @(posedge dut.clk_sys); dut.ds.u_cart.sp_st[1] = 1'b0; $display("SS save chip write enable cleared");
    end
    always @(negedge dut.ds.ss_mode) $display("SS save chip status %b", dut.ds.u_cart.sp_st);

    reg done_loading = 0, stop_serving = 0, serving = 0;
    integer nofile = 0;
    // +pipwalk=N (above): the small screen's place, opaque; the first line's counts are what came before the walk
    integer pipwalk_n = 0, pipwalk_i = 0, pipwalk_f = 0; reg pipwalk_go = 0;
    always @(posedge clk_74a) if (pipwalk_go && (pipwalk_f == 0 || v_frames >= pipwalk_f + pipwalk_n)) begin
        $display("PIPWALK place %0d from video frame %0d (DS frame %0d): underruns so far %0d, late 3D %0d", pipwalk_i % 8, v_frames, `G_LOG(frames), dut.underruns, dut.diag_g_val);
        force dut.pip_pos = pipwalk_i[2:0]; pipwalk_i = pipwalk_i + 1; pipwalk_f = v_frames + (v_frames == 0);
    end
    initial begin
        if (!$value$plusargs("rom=%s", fname)) $fatal(1, "+rom= missing");
        $readmemh(fname, rom);
        if (!$value$plusargs("romsize=%d", romsize)) $fatal(1, "+romsize= missing");
        if ($value$plusargs("bios9=%s", fname)) $readmemh(fname, b9); else $fatal(1, "+bios9= missing");
        if ($value$plusargs("bios7=%s", fname)) $readmemh(fname, b7); else $fatal(1, "+bios7= missing");
        if ($value$plusargs("fw=%s", fname)) $readmemh(fname, fw); else $fatal(1, "+fw= missing");
        if ($value$plusargs("boot=%s", fname)) $readmemh(fname, bt); else $fatal(1, "+boot= missing");   // nds_boot.bin (ID 12)
        void'($value$plusargs("fwsize=%d", sfw));
        if ($test$plusargs("realbridge")) begin lat = 66825; twspace = 297; end
        if ($test$plusargs("link")) begin lat = 131400; twspace = 154; tdone = 29700; end
        void'($value$plusargs("lat=%d", lat));
        void'($value$plusargs("twspace=%d", twspace));
        void'($value$plusargs("wspace=%d", wspace));
        if (twspace < 0) twspace = wspace;
        if ($value$plusargs("gba=%s", fname)) begin $readmemh(fname, gbarom); void'($value$plusargs("gbasize=%d", gbasize)); end
        if ($value$plusargs("gbasav=%s", fname)) begin $readmemh(fname, gsv); void'($value$plusargs("gbasavsize=%d", gsvsize)); end
        void'($value$plusargs("gbasavname=%s", gsvname)); void'($value$plusargs("gbapoke=%d", gbapoke));
        if ($value$plusargs("sav=%s", fname)) begin $readmemh(fname, sv); void'($value$plusargs("savsize=%d", ssv)); end
        // +diagin=FILE +diaginsize=N: slot 11's file, loaded as the Pocket loads a nonvolatile slot (the PSRAM probe's log)
        if ($value$plusargs("diagin=%s", fname)) begin $readmemh(fname, dg); void'($value$plusargs("diaginsize=%d", sdg)); end
        // +nofile=M: files the Pocket does not find, bit 0 bios9.bin, 1 bios7.bin, 2 firmware.bin (sw/cheats/read9.c's message)
        void'($value$plusargs("nofile=%d", nofile));
        if (nofile[0]) s9 = 0; if (nofile[1]) s7 = 0; if (nofile[2]) sfw = 0;
        repeat (400) @(negedge clk_74a);
        write_reg(32'hF800_2000, 32'd1); write_reg(32'hF800_2004, romsize);
        write_reg(32'hF800_2008, 32'd2); write_reg(32'hF800_200C, s9);
        write_reg(32'hF800_2010, 32'd3); write_reg(32'hF800_2014, s7);
        write_reg(32'hF800_2018, 32'd4); write_reg(32'hF800_201C, sfw);
        write_reg(32'hF800_2020, 32'd9); write_reg(32'hF800_2024, 32'd0);
        write_reg(32'hF800_2028, 32'd5); write_reg(32'hF800_202C, 32'd0);
        write_reg(32'hF800_2030, 32'd10); write_reg(32'hF800_2034, ssv);   // the save (docs/saves.md)
        write_reg(32'hF800_2038, 32'd12); write_reg(32'hF800_203C, 32'd49152);   // the boot ROM (package.py: last)
        if (gbasize) begin write_reg(32'hF800_2040, 32'd13); write_reg(32'hF800_2044, gbasize); end   // the .gba (deferload)
        if (ssv) load_slot(16'd10, 32'h6000_0000, ssv, 3);
        if (sdg) load_slot(16'd11, 32'h7000_0000, sdg, 5);
        if (s9 != 0) load_slot(16'd2, 32'h1000_0000, s9, 0);
        if (s7 != 0) load_slot(16'd3, 32'h1010_0000, s7, 1);
        if (sfw != 0) load_slot(16'd4, 32'h1020_0000, sfw, 2);
        load_slot(16'd12, 32'h1030_0000, 49152, 4);
        if ($value$plusargs("cheatfsize=%d", chfsize) && $value$plusargs("cheatf=%s", fname)) $readmemh(fname, chf);
        if (chfsize != 0 && $test$plusargs("cheatfirst")) load_slot(16'd16, 32'h6024_4000, chfsize, 7);
        if ($value$plusargs("cheatp=%s", fname)) begin $readmemh(fname, chp); load_slot(16'd15, 32'h6024_0000, 16384, 6); end
        if (chfsize != 0 && !$test$plusargs("cheatfirst")) load_slot(16'd16, 32'h6024_4000, chfsize, 7);
`ifdef IMPORT
        // a table as the plugin gives one (all read-ahead 0), so the firmware doesn't clear it word by word and
        // the release stays where the scenes expect it
        for (integer b = 0; b < (romsize + 4095) / 4096; b++) sd_poke32(PL_TABLE_W + b, 32'd0);
        if ($value$plusargs("ratab=%s", fname)) begin
            bit [31:0] rt [bit [31:0]];
            $readmemh(fname, rt);
            foreach (rt[b]) sd_poke32(PL_TABLE_W + b[23:0], rt[b]);
        end
        write_bus(32'h3000_0000, 32'h3154_444E); write_bus(32'h3000_0004, 32'd1); write_bus(32'h3000_000C, romsize);
`endif
        host_command(16'h008F);
        // +mode=N: the Core Setting "Screen Mode" written as the Pocket's menu does (tools/ds/settings.py):
        // 0 Default, 1 Show Screen Gap, 2 PiP: Bottom Screen, 3 PiP: Top Screen, 4 Rotate CW, 5 Rotate CCW,
        // 6 Focused (core_top_ds S21: 512 x 576, slot 3; the top screen large, +onescreen's SELECT + R the bottom one)
        begin
            integer rot;
            if ($value$plusargs("mode=%d", rot)) write_reg(32'h5000_0040, rot);
            // +slot2=N: the Core Setting "Insert Slot 2" (0 Empty, 1 GBA ROM File, 2 Cartridge)
            if ($value$plusargs("slot2=%d", rot)) write_reg(32'h5000_0050, rot);
            // +skipfw: the Core Setting "Skip Firmware" On (a test ROM: else the firmware's menu stands)
            if ($test$plusargs("skipfw")) write_reg(32'h5000_004C, 32'd1);
            // +aspect=N: the Core Setting "Aspect Ratio" (0 Original, 1 Fill Screen: slot 6 stacked, 7 one screen)
            if ($value$plusargs("aspect=%d", rot)) write_reg(32'h5000_002C, rot);
            if ($value$plusargs("ffsel=%d", rot)) write_reg(32'h5000_005C, rot);     // Fast Forward (ff_run.svh)
            // +skipfw: the Core Setting "Skip Firmware" On: the boot program starts the ROM directly (a test ROM; Off, the default since
            // 0.6.0, the DS starts in its firmware's menu, where no test ROM runs)
            if ($test$plusargs("skipfw")) write_reg(32'h5000_0000 + 32'(4 * dut.SET_SKIP_FIRMWARE_IDX), 32'd1);
            // +pippos=N: Picture in Picture (nds_controls pip_pos: 0 hidden, 4 top left, 5 top right, 6 bottom right,
            // 7 bottom left)
            if ($value$plusargs("pippos=%d", rot)) force dut.pip_pos = rot[2:0];
            // +pipwalk=N: ... in every place in turn, N pictures each, with the late counts at each step (pipwalk_i, below)
            if ($value$plusargs("pipwalk=%d", rot)) begin pipwalk_n = rot; pipwalk_go = 1; end
            // +gest_a/b/x/y=N: the Core Settings "A/B/X/Y in Touch Mode" (tools/ds/settings.py)
            if ($value$plusargs("gest_a=%d", rot)) write_reg(32'h5000_001C, rot);
            if ($value$plusargs("gest_b=%d", rot)) write_reg(32'h5000_0020, rot);
            if ($value$plusargs("gest_x=%d", rot)) write_reg(32'h5000_0024, rot);
            if ($value$plusargs("gest_y=%d", rot)) write_reg(32'h5000_0028, rot);
        end
        // +rtc=DDDDDDDDTTTTTTTT (hex: BCD date 0xYYYYMMDD, time 0x00HHMMSS): the APF RTC command; +rtc2=... a
        // second one after the DS has started (the core keeps the first: core_bridge_cmd_lean). Without +rtc
        // the Pocket's command comes anyway, as on hardware (2026-10-23 12:00:00, as tb_ds), so the boot program
        // sets the RTC without waiting for it; +nortc: no RTC command (the boot program's 0.1 s wait, then none)
        if (!$value$plusargs("rtc=%h", rtc_v)) rtc_v = 64'h2026_1023_0012_0000;
        if (!$test$plusargs("nortc")) begin
            rtc_d = rtc_v[63:32]; rtc_t = rtc_v[31:0];
            write_reg(32'hF800_0020, 32'd0); write_reg(32'hF800_0024, rtc_d); write_reg(32'hF800_0028, rtc_t);
            host_command(16'h0090);
        end
        // +ss_wake +ss_in=F: a wake from Sleep: the state is written into the buffer and its load asked before the core is let out of reset
        // (+ss_late=N: N us after Reset Exit instead, the DS starting, and no command of the core's served before the answer)
        if ($test$plusargs("ss_wake")) begin
            integer late; reg [2:0] wr; string wp; integer ww;
            void'($value$plusargs("ss_in=%s", ss_f)); $readmemh(ss_f, ssm); ww = ssm[2] / 4; ss_same();
            for (integer n = 0; n < ww; n++) if (n < 512 || n >= ww - 512) write_data(32'h6040_0000 + 4 * n, ssm[n]); else sd_poke32(24'h10_0000 + n, ssm[n]);
            if (ss_rest != 0) begin wp = $sformatf("%0s.main", ss_f); $readmemh(wp, ss_main); end
            if ($value$plusargs("ss_late=%d", late)) begin host_command(16'h0011); repeat (late * 74) @(negedge clk_74a); $display("[%0t] SS wake: asked after Reset Exit, the DS starting %0d, a block of the ROM asked for %0d", $time, dut.ds.u_ss.st, dut.host.fc_pending || dut.host.tgt_read); end
            repeat (2000) @(negedge clk_74a);
            ss_wk = 1; ss_st = 2; ss_cmd(16'h00A4, 1, wr); repeat (20000) @(negedge clk_74a); ss_cmd(16'h00A4, 0, wr);
            $display("SS wake: %0d words, load answered %0d (reset_n %0d), still asked %b", ww, wr, dut.reset_n, dut.ds.ss_rd[1:0]);
        end
        host_command(16'h0011);
        done_loading = 1;
        rtc2 = $value$plusargs("rtc2=%h", rtc_v);
        rtc_d = rtc_v[63:32]; rtc_t = rtc_v[31:0];
        $display("[%0t] slots loaded", $time);
        while (!stop_serving) begin
            // (+ss_late: a Pocket that serves nothing while the wake's load is not answered)
            // (+ss_noserve: a Pocket that serves no command of the core's while a save state (1) or a load (2) is not answered)
            // (+ss_drop: nor any more if one is still posted at the read-out)
            serving = 1;
            if (!(ss_wk && $test$plusargs("ss_late") && dut.sst_busy) && !((ss_st == 1 || ss_st == 2) && $test$plusargs("ss_noserve")) && !ss_dropped()) serve_target(); else @(negedge clk_74a);      // (time goes on with nothing served)
            serving = 0;
            ss_step();
            if (rtc2 && rtc_fr >= 3) begin
                rtc2 = 0;
                write_reg(32'hF800_0020, 32'd0); write_reg(32'hF800_0024, rtc_d); write_reg(32'hF800_0028, rtc_t);
                host_command(16'h0090);
                $display("[%0t] rtc2 sent", $time);
            end
        end
        serving = 0;
    end

    // ---------------- video: frames to PPM ----------------
    reg [23:0] frame [0:578*512-1];
    integer v_w = 256;                      // the frame's line width (512: one screen doubled, slot 1)
    // S21: the frame in which the settings switch into Focused with the bottom screen large (SELECT + R) moves VS to DS line 195, so that one frame
    // has the old layout's lines and then the new layout's (the scaler's one odd frame at a mode change); one allowed
    integer v_sw = 0;
    bit v_swf = 0;
    integer v_x = 0, v_y = 0, v_frames = 0, v_errors = 0, nshot = 0;
    // DS lines the display missed (core_top's stat_late: nds_disp skipped a line's BG job, a pulse per line)
    integer late2d = 0, late2d_seen = 0;
    always @(posedge dut.clk_sys) if (dut.stat_late) late2d++;
    // 3D frames the game finished (the geometry engine's swap: nds_gpu3d diag_g_ev[4]), for scenes.py's pace check
    integer g3swaps = 0;
    always @(posedge dut.clk_sys) if (dut.diag_g_ev[4]) g3swaps++;
`ifdef DIAG_MON
    // NDSDiag check (DIAG=1, docs/diag.md): the recorder's taps counted here by name, each at its documented
    // index, cumulative, printed at every frame_pulse ("diagmon F c0 .. c48 | v0 .. v5"); the clk_mem ones on
    // clk_mem. sim/pocket_ds/diag_check.py compares them with the log read back at quit (+diagout)
    longint dm_c [0:48];
    initial for (int i = 0; i < 49; i++) dm_c[i] = 0;
    integer dm_f = 0, dm_l2d = 0;
    reg dm_cmd_d = 0;
    always @(posedge dut.clk_sys) begin
        for (int i = 0; i < 11; i++) if (dut.diag_r_ev[i]) dm_c[i]++;
        for (int i = 0; i < 8; i++)  if (dut.diag_g_ev[i]) dm_c[11 + i]++;
        for (int i = 0; i < 10; i++) if (dut.diag_c_ev[i]) dm_c[19 + i]++;
        for (int i = 0; i < 5; i++)  if (dut.diag_d_ev[i]) dm_c[29 + i]++;
        if (dut.vm_req && dut.vm_blk && !dut.vm_we && dut.vm_ack) dm_c[34]++;
        if (dut.mr_req && dut.mr_ack) dm_c[35]++;
        if (dut.mr_req && !dut.mr_ack) dm_c[36]++;
        if (dut.rg_wreq && !dut.rg_wack) dm_c[37]++;
        if (dut.rg_rreq && !dut.rg_rack) dm_c[38]++;
        if (!dut.bw_empty) dm_c[39]++;
        if (`TB_CACHE.dg_wait) dm_c[40]++;                     // (by the cache's own clk_bus signals)
        if (`TB_CACHE.dg_cmd && !dm_cmd_d) dm_c[41]++;
        dm_cmd_d <= `TB_CACHE.dg_cmd;
        if (dut.diag_l2d_v) dm_l2d++;
        if (dut.frame_pulse) begin
            string l;
            dm_f++;
            l = $sformatf("diagmon %0d", dm_f);
            for (int i = 0; i < 49; i++) l = {l, $sformatf(" %0d", dm_c[i])};
            $display("%s | %0d %0d %0d %0d late2d %0d", l, dut.g_diag.dsf, dut.diag_g_val, dut.underruns, dut.diag_g_used, dm_l2d);
        end
    end
    always @(posedge dut.clk_mem) begin
        for (int p = 0; p < 5; p++) if (dut.p_valid[p] && !dut.p_take[p]) dm_c[42 + p]++;
        if (dut.p_valid[6] && !dut.p_take[6]) dm_c[47]++;
        if (dut.sd_ref_late) dm_c[48]++;
    end
`endif
    // nds_video's output phase (scripts/build_ds.sh's o_rgb window): its outputs may change only on the
    // clk_sys edge midway between clk_vid edges, so o_* (clk_vid) take each value two clk_sys clocks after
    // it changed, never on the edge it changes
    realtime vph_ch = -1000;               // (no change before time 0)
    reg [26:0] vph_q = 0;
    integer vph_bad = 0;
    // (VID2X, clk_vid = clk_sys / 2: one clk_sys clock, and the skip flag with them)
    reg [27:0] vph_q2 = 0;
    always @(posedge dut.clk_sys) #1 if ({dut.s_rgb, dut.s_de, dut.s_hs, dut.s_vs, dut.s_skip} != {vph_q, vph_q2[0]}) begin
        vph_q = {dut.s_rgb, dut.s_de, dut.s_hs, dut.s_vs}; vph_q2[0] = dut.s_skip; vph_ch = $realtime - 1;
    end
    // (from the second clk_vid edge: at the first, VID2X's skip flag leaves its power-up value)
    always @(posedge dut.clk_vid) #2 if ($realtime > 100.0 && $realtime - 2 - vph_ch < (dut.VID2X != 0 ? 14.0 : 29.0)) begin
        v_errors++; vph_bad++;
        if (vph_bad < 5) $display("ERROR video: nds_video output changed %0.3f ns before a clk_vid edge (at %0.3f ns)", $realtime - 2 - vph_ch, $realtime - 2);
    end
    reg de_d = 0;
    reg [8*256-1:0] shots;
    reg have_shots = 0;
    initial have_shots = $value$plusargs("shots=%s", shots);
    task automatic write_ppm(input integer lines);
        integer fd;
        reg [8*300-1:0] name;
        $sformat(name, "%0s/f%03d.ppm", shots, nshot);
        fd = $fopen(name, "wb");
        $fwrite(fd, "P6\n%0d %0d\n255\n", v_w, lines);
        for (integer i = 0; i < v_w * lines; i++) $fwrite(fd, "%c%c%c", frame[i][23:16], frame[i][15:8], frame[i][7:0]);
        $fclose(fd);
        nshot++;
    endtask
    // The APF scaler: it shows every DE line, the first after VS too (a Pocket screenshot of 2026-12-16; this model dropped it
    // until 2026-12-30, so no run here could show that the core's black lead line cost the DS's last line). An HS less than 3
    // clocks after VS is an error. With core_top's NOLEAD 0 the core still sends that line and a pad line: v_ld of each, both
    // on the Pocket's screen or past its end, left out of the pictures written here so that they compare with the DS's
    integer v_ld; initial v_ld = dut.NOLEAD == 0 ? 1 : 0;
    longint a9_halt = 0, a9_clk = 0, a9_halt_seen = 0, a9_clk_seen = 0;
    bit dispregs; initial dispregs = $test$plusargs("dispregs");
    // +dispregs: the CPU's writes to DISPCNT, MASTER_BRIGHT, DISPCAPCNT (both engines) and POWCNT1 changes, with the
    // video frame (the display registers live in RAMs in the fit build, so the writes are the record)
    logic [10:0] dw_a; logic [31:0] dw_d; logic [15:0] pw_q = 16'hFFFF;
    always @(posedge dut.ds.clk) if (dispregs) begin
        if (dut.ds.u_disp.io_req && dut.ds.u_disp.io_we &&
            (dut.ds.u_disp.io_addr == 11'h000 || dut.ds.u_disp.io_addr == 11'h01B || dut.ds.u_disp.io_addr == 11'h019 ||
             dut.ds.u_disp.io_addr == 11'h400 || dut.ds.u_disp.io_addr == 11'h41B) &&
            !(dut.ds.u_disp.io_addr == dw_a && dut.ds.u_disp.io_wdata == dw_d)) begin
            $display("dispwr frame %0d: %h <- %h (be %b, %s)", v_frames, {19'h20000, dut.ds.u_disp.io_addr, 2'b00},
                     dut.ds.u_disp.io_wdata, dut.ds.u_disp.io_be, dut.ds.u_disp.io_cpu ? "ARM7" : "ARM9");
            dw_a = dut.ds.u_disp.io_addr; dw_d = dut.ds.u_disp.io_wdata;
        end
        if (dut.ds.powcnt1 != pw_q) begin $display("dispwr frame %0d: POWCNT1 = %h", v_frames, dut.ds.powcnt1); pw_q = dut.ds.powcnt1; end
    end
    always @(posedge dut.ds.clk) begin a9_clk++; if (dut.ds.dg_halt[0]) a9_halt++; end
    reg drop1 = 0;
    integer since_vs = 99;
    // the APF scaler slot word: the pixel clock after DE falls carries the slot in RGB[23:13] (the last one seen)
    integer v_slot = -1;
    always @(posedge video_clk) if (de_d && !video_de) v_slot <= video_rgb[23:13];
    always @(posedge video_clk) begin
        de_d <= video_de;
        since_vs = video_vs ? 0 : since_vs + 1;
        if (video_hs && since_vs < 3) begin v_errors++; if (v_errors < 5) $display("ERROR video: HS %0d clocks after VS", since_vs); end
        if (video_de && video_hs) begin v_errors++; if (v_errors < 5) $display("ERROR video: HS inside DE"); end
        if (video_vs) begin
            if (v_y != 0) begin
                // an even number of DE lines (the lead line included), else
                // the scaler leaves part of a top row unwritten (openfpga-PlayStation
                // EVEN_LINES); the picture is 384 or 192 lines
                // (with Show Screen Gap 90 more: 474), v_y those and the pad line, if the lead line is there
                // (S21: a frame of another line count, VS moving between DS lines 2 and 195, is that switch frame too)
                if (dut.S21 != 0 && !v_swf && v_y != 384 + v_ld && !(v_y == 192 + v_ld && v_w == 256) && !(v_y == 474 + v_ld && v_slot == 7) && !(v_y == 460 + v_ld && v_slot == 5) && !(v_y == 576 + v_ld && v_slot == 3)) v_swf = 1;
                if (v_swf) begin v_sw++; $display("video: frame %0d switches layout (%0d lines)", v_frames + 1, v_y + v_ld); if (v_sw > 1) begin v_errors++; $display("ERROR video: a second layout-switch frame"); end end
                else if (v_y != 384 + v_ld && !(v_y == 192 + v_ld && v_w == 256) && !(v_y == 474 + v_ld && v_slot == 7) && !(v_y == 460 + v_ld && v_slot == 5) && !(v_y == 576 + v_ld && v_slot == 3 && dut.S21 != 0)) begin v_errors++; if (v_errors < 5) $display("ERROR video: %0d DE lines in a frame", v_y + v_ld); end
                if (have_shots && !stop_serving) write_ppm(v_y - v_ld);   // (none during the quit read-backs)
                v_frames++;
                $display("[%0t] video frame %0d: %0d lines; DS frames %0d, retired 9:%0d 7:%0d, pc 9:%h 7:%h, cache fetches %0d",
                         $time, v_frames, v_y, `G_LOG(frames), `G_LOG(ret9), `G_LOG(ret7), `G_LOG(pc9), `G_LOG(pc7), served);
                if (late2d != late2d_seen) $display("g2d LATE: %0d 2D lines late in the last frame, %0d so far", late2d - late2d_seen, late2d);
                late2d_seen = late2d;
                $display("g3d swaps: %0d at video frame %0d", g3swaps, v_frames);
                // ARM9 slack (the scene gate's CPU check): clk_sys clocks the ARM9 spent halted (waiting for an
                // interrupt) in this video frame, of all; a cache or memory change that costs the ARM9 time shows as
                // less halted time even while the game still keeps its pace
                $display("a9 slack: %0d of %0d clk halted at video frame %0d", a9_halt - a9_halt_seen, a9_clk - a9_clk_seen, v_frames);
                a9_halt_seen = a9_halt; a9_clk_seen = a9_clk;
                // +dispregs: the display registers once a frame (a black screen: which one blanks it)
                if (dispregs) $display("dispregs %0d: DISPCNT A %h B %h, MASTER_BRIGHT A %h B %h, POWCNT1 %h, DISPCAPCNT %h, BLDCNT A %h B %h EVY A %0d B %0d",
                    v_frames, dut.ds.u_disp.dispcnt[0], dut.ds.u_disp.dispcnt[1], dut.ds.u_disp.mbright[0], dut.ds.u_disp.mbright[1],
                    dut.ds.powcnt1, dut.ds.u_disp.capcnt, dut.ds.u_disp.bldcnt[0], dut.ds.u_disp.bldcnt[1], dut.ds.u_disp.evy[0], dut.ds.u_disp.evy[1]);
            end
            v_y = 0; v_swf = 0;
            drop1 = v_ld != 0;
        end
        if (video_de && video_skip) ;                       // (VID2X: a repeated pixel, which the scaler drops)
        else if (video_de) begin
            if (v_y < 578 && v_x < 512) frame[v_y * v_w + v_x] = video_rgb;
            v_x = v_x + 1;
        end else if (de_d) begin
            if (v_y <= 1) v_w = v_x;                            // the frame's first lines set its width
            if (dut.S21 != 0 && v_y > 1 && v_x != v_w && (v_x == 256 || v_x == 512) && !v_swf) begin v_swf = 1; v_w = v_x; end
            if (v_x != v_w || (v_x != 256 && v_x != 512)) begin v_errors++; if (v_errors < 5) $display("ERROR video: %0d pixels in a line", v_x); end
            v_x = 0;
            if (drop1) drop1 = 0; else v_y = v_y + 1;
        end
    end

    // ---------------- stalls and waveforms ----------------
    // A CPU that retires nothing for 2 ms is reported once (time of its last
    // retirement). +fst=FILE +fst_from_us=N [+fst_us=N]: an FST window
    // (run.py --fst builds with --trace-fst).
    realtime last_ret [0:1];
    bit stall_rep [0:1];
    initial begin last_ret[0] = 0; last_ret[1] = 0; stall_rep[0] = 0; stall_rep[1] = 0; end

`ifdef IMPORT
    // ---------------- state import (docs/state-import.md, run.py --import) ----------------
    // As tb_ds --import-state, with the Pocket's memories: when the core starts (go), main RAM
    // (with the restore stub overlaid) goes into the two CellularRAM models (die 0, word w at
    // chip address w: chip 0 the low halfword), VRAM into the SDRAM model (VRAM-port word w is
    // SDRAM word w, nds_vm_split BASE_W 0), both WRAMs into the SRAM model (word w at halfwords
    // 2w, 2w+1). core_top is built with MEM_DIRTY 0, so the boot ROM's import check runs. When
    // both stubs' ready words are 1, 4,000 clk_sys later and at the start of the state's line,
    // main RAM's own words go back over the overlay and the block, and the DS keys are held
    // all down (KEYINPUT 0, forced past nds_controls' shell combos) for 400 clk_sys.
    reg [31:0] imp_main [0:(1<<20)-1];
    reg [31:0] imp_real [0:(1<<20)-1];
    reg [31:0] imp_vram [0:32'h29000-1];
    reg [31:0] imp_sram [0:32'h6000-1];
    integer imp_ready9, imp_ready7, imp_vc, imp_ov, imp_ovn, imp_blk, imp_blkn, imp_stubn = 0, imp_frame = -1, imp_hold;
    bit imp_stub_pend = 0;
    reg [8*256-1:0] imp_f, imp_f2;
    initial if ($value$plusargs("imp_main=%s", imp_f)) begin
        reg [8*256-1:0] f2;
        $readmemh(imp_f, imp_main);
        void'($value$plusargs("imp_real=%s", f2)); $readmemh(f2, imp_real);
        void'($value$plusargs("imp_vram=%s", f2)); $readmemh(f2, imp_vram);
        void'($value$plusargs("imp_sram=%s", f2)); $readmemh(f2, imp_sram);
        void'($value$plusargs("imp_ready9=%h", imp_ready9)); void'($value$plusargs("imp_ready7=%h", imp_ready7));
        void'($value$plusargs("imp_vcount=%d", imp_vc));
        void'($value$plusargs("imp_ov=%h", imp_ov)); void'($value$plusargs("imp_ovn=%h", imp_ovn));
        void'($value$plusargs("imp_blk=%h", imp_blk)); void'($value$plusargs("imp_blkn=%h", imp_blkn));
        void'($value$plusargs("imp_stubn=%h", imp_stubn));   // the stub's words: back once the ARM9 has left them (its return path)
        // no display capture before the release: the imported DISPCAPCNT may have bit 31 set, and the frames the core
        // runs before the CPUs start would capture with half-restored state into the exported bank (the DS never runs
        // them). Held off until the release; a capture then starts at the next frame start, as a write of bit 31 would
        // (gsdd-battle: bank D held melonDS's next capture at the release without this)
        force dut.ds.u_disp.cap_enable = 1'b0;
        @(posedge dut.go);
        for (integer w = 0; w < (1 << 20); w++) begin
            cram0.mem[w] = imp_main[w][15:0]; cram1.mem[w] = imp_main[w][31:16];
        end
        for (integer w = 0; w < 32'h29000; w++) sd_poke32(w, imp_vram[w]);
        for (integer w = 0; w < 32'h6000; w++) begin u_sram.mem[2 * w] = imp_sram[w][15:0]; u_sram.mem[2 * w + 1] = imp_sram[w][31:16]; end
`ifdef RASTER_OBSERVER
        ro_check_import();
`endif
        $display("import: memories loaded at %0t; release at line %0d", $time, imp_vc);
        while (!({cram1.peek(imp_ready9), cram0.peek(imp_ready9)} == 1 && {cram1.peek(imp_ready7), cram0.peek(imp_ready7)} == 1))
            @(posedge dut.clk_sys);
        $display("import: stubs done at %0t (line %0d)", $time, dut.vcount);
        repeat (4000) @(posedge dut.clk_sys);
        while (!(dut.line_start && dut.vcount == imp_vc)) @(posedge dut.clk_sys);
        for (integer w = imp_ov + imp_stubn; w < imp_ov + imp_ovn; w++) begin cram0.mem[w] = imp_real[w][15:0]; cram1.mem[w] = imp_real[w][31:16]; end
        for (integer w = imp_blk; w < imp_blk + imp_blkn; w++) begin cram0.mem[w] = imp_real[w][15:0]; cram1.mem[w] = imp_real[w][31:16]; end
        force dut.keys = 12'h3FF;
        imp_stub_pend = imp_stubn != 0;
        // both stubs must read the release (KEYINPUT 0): 400 clocks, or longer until each CPU has. A DMA the state left running
        // can keep the ARM9 out for all 400, and it then stayed in its stub for good (gsdd-title with the ARM7's A7_FT)
        begin
            bit [1:0] seen, rd; integer n;
            seen = 2'b00; rd = 2'b00; n = 0;
            while (n < 400 || (seen != 2'b11 && n < 200000)) begin
                @(posedge dut.clk_sys);
                // a read that starts (S_GO) in the window is seen once its access is over
                if (int'(dut.ds.u_fab.st) == 0) begin seen |= rd; rd = 2'b00; end
                else if (int'(dut.ds.u_fab.st) == 1 && !dut.ds.u_fab.we && {dut.ds.u_fab.addr[31:2], 2'b00} == 32'h04000130)
                    rd |= dut.ds.u_fab.mst == 2'd1 ? 2'b01 : dut.ds.u_fab.mst == 2'd2 ? 2'b10 : 2'b00;
                n++;
            end
            if (seen != 2'b11) $display("import: ERROR: a CPU never read the release (ARM9 %0d, ARM7 %0d)", seen[0], seen[1]);
            else if (n > 400) $display("import: release held %0d clocks until both CPUs had read it", n);
        end
        release dut.keys;
        // +hold=HEX: the scene's held keys (scenes.py hold=: core_top's keys, DS order, pressed = 1) from the release on
        if ($value$plusargs("hold=%h", imp_hold)) force dut.keys = imp_hold[11:0];
        imp_frame = v_frames;
        release dut.ds.u_disp.cap_enable;
        $display("import: released at %0t, video frame %0d", $time, v_frames);
        // +lid_close=A +lid_open=B: the setting "Close Lid" on from A video frames after the release, off at B
        begin
            integer lc, lo;
            if ($value$plusargs("lid_close=%d", lc) && $value$plusargs("lid_open=%d", lo)) begin
                wait (v_frames == imp_frame + lc); dut.set_a[dut.SET_CLOSE_LID_BIT] = 1'b1; $display("LID closed, video frame %0d", v_frames);
                wait (v_frames == imp_frame + lo); dut.set_a[dut.SET_CLOSE_LID_BIT] = 1'b0; $display("LID opened, video frame %0d", v_frames);
            end
        end
    end
`endif

    // ---------------- +preload: the ROM in the ROM cache before the first fetch ----------------
    // Once nds_cart_cache has cleared its table and owners (cache_ready), the ROM's first
    // min(blocks, SLOTS) 4 KiB blocks go straight into the SDRAM model: block b in slot b, its
    // table entry cached (read-ahead bits kept), slot b's owner entry used. The cache then
    // fetches only blocks beyond those; its CLOCK hand starts at slot 0 and evicts as usual.
    // (nds_cart_cache's default layout, word addresses; the SDRAM model's byte map is
    // nds_sdram_mc's: column [9:1] + A9 [25], row [22:10], bank [24:23].)
    localparam [23:0] PL_TABLE_W = 24'h30_0000, PL_OWNER_W = 24'h34_0000, PL_CACHE_W = 24'h40_0000;
    function automatic int sd_index(input [25:0] byte_a);
        sd_index = dut.SDRAM_BMAP != 0 ? sdram_chip.index(byte_a[11:10], {byte_a[24:23], byte_a[22:12]}, {byte_a[25], byte_a[9:1]})
                 : sdram_chip.index(byte_a[24:23], byte_a[22:10], {byte_a[25], byte_a[9:1]});
    endfunction
    task automatic sd_poke32(input [23:0] w, input [31:0] d);
        sdram_chip.mem[sd_index({w, 2'b00})] = d[15:0];
        sdram_chip.mem[sd_index({w, 2'b10})] = d[31:16];
    endtask
    function automatic [31:0] sd_peek32(input [23:0] w);
        sd_peek32 = {sdram_chip.peek(sd_index({w, 2'b10})), sdram_chip.peek(sd_index({w, 2'b00}))};
    endfunction
    integer pl_blocks = 0;
    initial if ($test$plusargs("preload")) begin
        @(posedge dut.cache_ready);
        pl_blocks = (romsize + 4095) / 4096;
        if (pl_blocks > SLOTS) pl_blocks = SLOTS;
        for (integer b = 0; b < pl_blocks; b++) begin
            sd_poke32(PL_TABLE_W + b, (sd_peek32(PL_TABLE_W + b) & 32'hE000_0000) | 32'h0001_0000 | b);
            sd_poke32(PL_OWNER_W + b, 32'h8000_0000 | b);
            for (integer i = 0; i < 1024; i++) sd_poke32(PL_CACHE_W + 1024 * b + i, rom_word(b * 4096 + i * 4));
        end
        $display("preload: %0d blocks of %0d (%0d bytes) in the ROM cache at %0t", pl_blocks, (romsize + 4095) / 4096, romsize, $time);
    end
    // The card ROM's read words (nds_cart_cache r_data, clk_bus) reach
    // nds_cart (clk_sys) through x_cart, whose s_rvalid needs take: only on
    // the clk_sys edges between clk_bus edges. build_ds.sh relaxes the hold
    // check at the coincident edge on that, so a word there is an error.
    // Sampled mid-cycle (falling clk_sys, never a clk_bus edge): clk_bus low
    // there means this clk_sys cycle began on a clk_bus fall, so it ends on
    // a clk_bus rise, where nds_cart would take the word.
    integer cart_words = 0, cart_errors = 0;
    bit cartlog = 0;
    initial cartlog = $test$plusargs("cartlog");
    always @(posedge dut.clk_sys) if (cartlog && dut.frame_pulse) $display("cart: [%0t] %0d words, %0d commands", $time, cart_words, served);
    always @(negedge dut.clk_sys) if (dut.x_cart.s_rvalid) begin
        cart_words++;
        if (!dut.clk_bus) begin
            cart_errors++; if (cart_errors < 5) $display("[%0t] ERROR: cart: a read word taken on a clk_bus edge", $time);
        end
    end
    always @(posedge dut.clk_sys) if (dut.dbg_retire) begin last_ret[dut.dbg_tid] = $realtime; stall_rep[dut.dbg_tid] = 0; end
`ifdef IMPORT
    // the import: the stub's own words (the ARM9's return path) once the ARM9 retires outside them
    always @(posedge dut.clk_sys) if (imp_stub_pend && dut.dbg_retire && !dut.dbg_tid &&
                                      (dut.dbg_pc[21:2] < imp_ov || dut.dbg_pc[21:2] >= imp_ov + imp_stubn || dut.dbg_pc[31:24] != 8'h02)) begin
        for (integer w = imp_ov; w < imp_ov + imp_stubn; w++) begin cram0.mem[w] = imp_real[w][15:0]; cram1.mem[w] = imp_real[w][31:16]; end
        imp_stub_pend = 0;
    end
`endif
    initial forever begin
        #100us;
        for (int c = 0; c < 2; c++)
            if (!stall_rep[c] && $realtime - last_ret[c] > 2ms && last_ret[c] > 0) begin
                stall_rep[c] = 1;
                $display("[%0t] STALL ARM%0d: nothing retired since %0t (pc %h)", $time, c ? 7 : 9,
                         last_ret[c], c ? `G_LOG(pc7) : `G_LOG(pc9));
            end
    end
    // +pctrace=FILE +pctrace_from=N +pctrace_n=M: the ARM9's retired PCs
    // (32-bit little-endian words) from its Nth retirement on, for comparing
    // with tb_ds --trace-dir (sim/pocket_ds/pccmp.py)
    // +dump_pc=HEX +dump_file=F: main RAM (4 MiB, from the PSRAM models)
    // when the ARM9 first retires that PC
    string dump_file;
    reg [31:0] dump_pc = 0;
    // +vmcheck: every word read on the DS core's VRAM port (vm_*: nds_vram to
    // the SDRAM path) against a shadow of every word written there; a
    // mismatch is the SDRAM path's (nds_vm_split, nds_sdram_xport/bus/mc).
    bit vmc_on = 0;
    initial vmc_on = $test$plusargs("vmcheck");
    logic [31:0] vmc_sh [int];
    longint vmc_q [$];                      // word address of each read word still to come
    int vmc_bad = 0, vmc_n = 0;
    always @(posedge dut.clk_sys) if (vmc_on) begin
        if (dut.vm_rvalid && vmc_q.size() != 0) begin
            longint a; logic [31:0] e;
            a = vmc_q.pop_front(); e = vmc_sh.exists(a) ? vmc_sh[a] : 32'd0; vmc_n++;
            if (dut.vm_rdata !== e && vmc_sh.exists(a)) begin
                vmc_bad++;
                if (vmc_bad <= 10) $display("[%0t] ERROR: vmcheck: VRAM word %06x read %08x, written %08x", $time, a << 2, dut.vm_rdata, e);
            end
        end
        if (dut.vm_req && dut.vm_ack) begin
            if (dut.vm_we) begin
                logic [31:0] w;
                w = vmc_sh.exists(dut.vm_addr) ? vmc_sh[dut.vm_addr] : 32'd0;
                for (int b = 0; b < 4; b++) if (dut.vm_be[b]) w[b*8 +: 8] = dut.vm_wdata[b*8 +: 8];
                vmc_sh[dut.vm_addr] = w;
            end else if (dut.vm_blk) for (int k = 0; k < 8; k++) vmc_q.push_back({dut.vm_addr[20:5], 3'(k)});
            else vmc_q.push_back(dut.vm_addr);
        end
    end
    final if (vmc_on) $display("vmcheck: %0d words read, %0d mismatches", vmc_n, vmc_bad);

    // +vmlat=F: from video frame F on, the VRAM block port's latency as the
    // DS core sees it (clk_sys): request -> ack, ack -> 8th word, request ->
    // 8th word, per block read; histograms at the end, for tb_ds's --vlat /
    // --jitter / --stall (docs/phase2-integration.md "Pocket VRAM latency")
    integer vml_from = -1;
    initial void'($value$plusargs("vmlat=%d", vml_from));
    longint vml_cyc = 0;
    longint vml_q [$];                       // per block in flight: request cycle, then ack cycle
    longint vml_rq, vml_ak [$];
    integer vml_w = 0, vml_n = 0;
    integer vml_h_ack [0:255], vml_h_tail [0:255], vml_h_tot [0:255];
    logic   vml_pend = 0;
    initial for (int i = 0; i < 256; i++) begin vml_h_ack[i] = 0; vml_h_tail[i] = 0; vml_h_tot[i] = 0; end
    always @(posedge dut.clk_sys) begin
        vml_cyc++;
        if (vml_from >= 0 && v_frames >= vml_from) begin
            if (dut.vm_req && dut.vm_blk && !dut.vm_we && !vml_pend) begin vml_pend = 1; vml_rq = vml_cyc; end
            if (dut.vm_ack && vml_pend && dut.vm_blk && !dut.vm_we) begin
                vml_pend = 0;
                vml_q.push_back(vml_rq); vml_ak.push_back(vml_cyc);
                vml_h_ack[(vml_cyc - vml_rq) > 255 ? 255 : (vml_cyc - vml_rq)]++;
            end
            if (dut.vm_rvalid && vml_q.size() != 0) begin
                vml_w++;
                if (vml_w == 8) begin
                    longint r, a;
                    r = vml_q.pop_front(); a = vml_ak.pop_front(); vml_w = 0; vml_n++;
                    vml_h_tail[(vml_cyc - a) > 255 ? 255 : (vml_cyc - a)]++;
                    vml_h_tot[(vml_cyc - r) > 255 ? 255 : (vml_cyc - r)]++;
                end
            end
        end
    end
    task automatic vml_print();
        if (vml_from < 0) return;
        $display("vmlat: %0d block reads from video frame %0d (clk_sys; value: count)", vml_n, vml_from);
        for (int h = 0; h < 3; h++) begin
            string l;
            l = h == 0 ? "req->ack " : h == 1 ? "ack->8th " : "req->8th ";
            for (int i = 0; i < 256; i++) begin
                integer c;
                c = h == 0 ? vml_h_ack[i] : h == 1 ? vml_h_tail[i] : vml_h_tot[i];
                if (c != 0) l = {l, $sformatf(" %0d:%0d", i, c)};
            end
            $display("vmlat %s", l);
        end
    endtask

    // +dump_frame=D +dump_file=F: main RAM the same way at video frame D after an import's release (melonDS's
    // frame D past the export: sim/pocket_ds/w2load.sh); main RAM only, not lines still dirty in the ARM9's cache
    integer dump_frame = -1;
`ifndef IMPORT
    integer imp_frame = -1;   // (a cold boot has no import release: +dump_frame never fires)
    // +ss_rom: a cold boot's test ROM; +ss_save / +ss_load count from the frame its result block's magic appears in
    initial if ($test$plusargs("ss_rom")) begin
        while (imp_frame < 0) begin @(v_frames); if (ram_word(32'hFC000) == 32'h52545344) imp_frame = v_frames; end
        $display("SS the test ROM is up, video frame %0d", v_frames);
    end
`endif
    initial if ($value$plusargs("dump_pc=%h", dump_pc) | $value$plusargs("dump_frame=%d", dump_frame))
        void'($value$plusargs("dump_file=%s", dump_file));
    always @(posedge dut.clk_sys) if (dump_pc != 0 && dut.dbg_retire && !dut.dbg_tid && dut.dbg_pc == dump_pc
                                      || dump_frame >= 0 && imp_frame >= 0 && v_frames == imp_frame + dump_frame) begin
        integer fd;
        reg [31:0] w;
        dump_pc = 0;
        dump_frame = -1;
        fd = $fopen(dump_file, "wb");
        for (int i = 0; i < (1 << 20); i++) begin
            w = ram_word(i);
            $fwrite(fd, "%c%c%c%c", w[7:0], w[15:8], w[23:16], w[31:24]);
        end
        $fclose(fd);
        $display("[%0t] main RAM dumped", $time);
    end
    // +touchtest=F: from DS frame F, SELECT+A (touch mode), then RIGHT held 8
    // frames and DOWN held 8: touch mode must be on, the cursor must have
    // moved at least 12 px each way (2 px per frame), and the touchscreen
    // controller's coordinates must be the cursor's. Prints TOUCH PASS/FAIL.
    // +onescreen: SELECT+R at the first DS frame (stacked -> top only), for the one-screen scaler slots (1, or
    // 4/5 rotated)
    initial if ($test$plusargs("onescreen")) begin
        wait (ds_frame == 1);
        cont1_key[14] = 1'b1; #20us; cont1_key[9] = 1'b1; #200us; cont1_key[9] = 1'b0; #20us; cont1_key[14] = 1'b0;
    end
    integer tt_from = 0, ds_frame = 0;
    initial void'($value$plusargs("touchtest=%d", tt_from));
    always @(posedge dut.clk_sys) if (dut.frame_pulse) ds_frame <= ds_frame + 1;
    // +blowkey: once the program (sw/tests/blow) has its ARM7 listening, touch mode (SELECT+A), then B (+gest_b=9: Blow) held twice for 3 frames
    integer bk_from = 0;
    initial if ($test$plusargs("blowkey")) begin
        while (ram_word(32'hFC401) != 1) @(posedge dut.frame_pulse);
        bk_from = ds_frame + 1; wait (ds_frame == bk_from); $display("blowkey: from DS frame %0d, video frame %0d", bk_from, v_frames);
        cont1_key[14] = 1'b1; #20us; cont1_key[4] = 1'b1; #200us; cont1_key[4] = 1'b0; #20us; cont1_key[14] = 1'b0;
        wait (ds_frame == bk_from + 2); cont1_key[5] = 1'b1; wait (ds_frame == bk_from + 5); cont1_key[5] = 1'b0;
        wait (ds_frame == bk_from + 8); cont1_key[5] = 1'b1; wait (ds_frame == bk_from + 11); cont1_key[5] = 1'b0;
    end
    // +selr=F: SELECT+R at DS frame F (Screen Mode Focused: the bottom screen large, live)
    integer selr_at = 0;
    initial if ($value$plusargs("selr=%d", selr_at)) begin
        wait (ds_frame == selr_at);
        cont1_key[14] = 1'b1; #20us; cont1_key[9] = 1'b1; #200us; cont1_key[9] = 1'b0; #20us; cont1_key[14] = 1'b0;
    end
    initial if (tt_from > 0) begin
        reg [7:0] x0, y0;
        wait (ds_frame == tt_from);
        cont1_key[14] = 1'b1; #20us; cont1_key[4] = 1'b1; #200us; cont1_key[4] = 1'b0; #20us; cont1_key[14] = 1'b0;
        wait (ds_frame == tt_from + 2);
        x0 = dut.cur_x; y0 = dut.cur_y;
        cont1_key[3] = 1'b1; wait (ds_frame == tt_from + 10); cont1_key[3] = 1'b0;
        cont1_key[1] = 1'b1; wait (ds_frame == tt_from + 18); cont1_key[1] = 1'b0;
        #10us;
        $display("TOUCH touch %0d cursor %0d,%0d -> %0d,%0d, touchscreen %0d,%0d", dut.touch, x0, y0,
                 dut.cur_x, dut.cur_y, dut.ds.u_spi.tx, dut.ds.u_spi.ty);
        $display("TOUCH %s", dut.touch && dut.cur_x >= x0 + 8'd12 && dut.cur_y >= y0 + 8'd12
                 && dut.ds.u_spi.tx == dut.cur_x && dut.ds.u_spi.ty == dut.cur_y ? "PASS" : "FAIL");
    end
    // +tscal=F: at DS frame F, the touch calibration at nds_spi's inputs (boot7 tscal from the loaded
    // firmware's points, ds-rules R119) and the user settings' copy of the points in main RAM
    // (0x027FFCD8..0x027FFCE3). tools/ds/touch_cal_fw.py check compares the TSCAL line with the firmware.
    integer tc_frame = 0;
    initial void'($value$plusargs("tscal=%d", tc_frame));
    initial if (tc_frame > 0) begin
        wait (ds_frame == tc_frame);
        $display("TSCAL k %04x %04x o %04x %04x ram %08x %08x %08x", dut.ds.u_spi.kx, dut.ds.u_spi.ky,
                 dut.ds.u_spi.ox, dut.ds.u_spi.oy, ram_word(32'hFFF36), ram_word(32'hFFF37), ram_word(32'hFFF38));
    end
    // +gesturetest=F: from video frame F, SELECT+A (touch mode), then B pressed for 2 frames and, from F+20,
    // X held for 16 (with +gest_b/+gest_x set, two gestures; docs/touch-gestures.md). Prints the pen and the
    // touchscreen controller's coordinates at each frame from F+2 to F+40 (GEST lines). Touch mode and the
    // pen need no running DS, so a cold boot can run it from its first frames.
    integer gt_from = 0;
    initial void'($value$plusargs("gesturetest=%d", gt_from));
    initial if (gt_from > 0) begin
        wait (ds_frame == gt_from);
        cont1_key[14] = 1'b1; #20us; cont1_key[4] = 1'b1; #200us; cont1_key[4] = 1'b0; #20us; cont1_key[14] = 1'b0;
        wait (ds_frame == gt_from + 3); cont1_key[5] = 1'b1;
        wait (ds_frame == gt_from + 5); cont1_key[5] = 1'b0;
        wait (ds_frame == gt_from + 20); cont1_key[6] = 1'b1;
        wait (ds_frame == gt_from + 36); cont1_key[6] = 1'b0;
    end
    always @(posedge dut.clk_sys) if (gt_from > 0 && dut.frame_pulse && ds_frame >= gt_from + 2 && ds_frame <= gt_from + 40)
        $display("GEST %0d touch %0d pen %0d cursor %0d,%0d touchscreen %0d,%0d", ds_frame - gt_from, dut.touch, dut.pen,
                 dut.cur_x, dut.cur_y, dut.ds.u_spi.tx, dut.ds.u_spi.ty);
    // +signtest=F: from DS frame F, SELECT+A (touch mode), A (a Touch button: +gest_a=1) held for 8 frames, then the
    // D-pad moves the cursor right and A is held again while it moves down. Prints every pen change and every touch
    // sample Nintendo's library takes (the ARM7's halfword writes to 0x027FFFAA: x, y, [24] touch, [26:25] invalid)
    integer sg_from = 0;
    initial void'($value$plusargs("signtest=%d", sg_from));
    initial if (sg_from > 0) begin
        wait (ds_frame == sg_from);
        cont1_key[14] = 1'b1; #20us; cont1_key[4] = 1'b1; #200us; cont1_key[4] = 1'b0; #20us; cont1_key[14] = 1'b0;
        wait (ds_frame == sg_from + 4); #3ms; cont1_key[4] = 1'b1;
        wait (ds_frame == sg_from + 12); #3ms; cont1_key[4] = 1'b0;
        cont1_key[3] = 1'b1; wait (ds_frame == sg_from + 20); cont1_key[3] = 1'b0;
        wait (ds_frame == sg_from + 23); #9ms; cont1_key[4] = 1'b1; cont1_key[1] = 1'b1;
        wait (ds_frame == sg_from + 31); #9ms; cont1_key[4] = 1'b0; cont1_key[1] = 1'b0;
    end
    reg sg_pen = 0; reg [15:0] sg_xy = 0;
    always @(posedge dut.clk_sys) if (sg_from > 0) begin
        sg_pen <= dut.pen; sg_xy <= {dut.pen_x, dut.pen_y};
        if (dut.pen != sg_pen || dut.pen && sg_xy != {dut.pen_x, dut.pen_y})
            $display("SIGN frame %0d line %0d pen %0d at %0d,%0d", ds_frame - sg_from, dut.vcount, dut.pen, dut.pen_x, dut.pen_y);
    end
    integer sg_f = 0; reg [31:0] sg_v = 0;
    always @(posedge dut.clk_sys) if (sg_from > 0 && ds_frame >= sg_from - 2) begin : sg_s
        reg [31:0] v;
        v = {cram0.peek(20'hFFFEB), cram1.peek(20'hFFFEA)};         // 0x027FFFAC low half, 0x027FFFAA
        if (v != sg_v) begin
            sg_v <= v;
            $display("SIGN frame %0d line %0d sample x %0d y %0d touch %0d invalid %0d", ds_frame - sg_from, dut.vcount, v[11:0], v[23:12], v[24], v[26:25]);
        end
    end
    // +wwatch=HEX: main-RAM writes to the 64-byte window at that byte
    // address, as the fabric issues them, as the PSRAM port takes them (both
    // clk_sys) and as nds_psram writes them (clk_mem)
    reg [31:0] wwatch = 0;
    initial void'($value$plusargs("wwatch=%h", wwatch));
    always @(posedge dut.clk_sys) if (wwatch != 0 && dut.ds.u_fab.mr_req && dut.ds.u_fab.mr_we && dut.ds.u_fab.mr_ack
                                      && dut.ds.u_fab.mr_addr[21:6] == wwatch[21:6])
        $display("[%0t] WW fabric  %06x <= %08x be %x", $time, {dut.ds.u_fab.mr_addr, 2'b00}, dut.ds.u_fab.mr_wdata, dut.ds.u_fab.mr_be);
    always @(posedge dut.clk_sys) if (wwatch != 0 && dut.mr_req && dut.mr_we && dut.mr_ack && dut.mr_addr[21:6] == wwatch[21:6])
        $display("[%0t] WW port    %06x <= %08x be %x", $time, {dut.mr_addr, 2'b00}, dut.mr_wdata, dut.mr_be);
    always @(posedge dut.clk_mem) if (wwatch != 0 && dut.psram.state == 4'd4 && dut.psram.b_word[19:4] == wwatch[21:6])
        $display("[%0t] WW psram  word %06x <= %08x be %x", $time, dut.psram.b_word, dut.psram.b_wdata, dut.psram.b_be);
    // +cwatch=HEX: ROM reads of the 64-byte window at that ROM offset: the
    // cache's client answers (clk_bus) and the words the cart takes (clk_sys)
    reg [31:0] cwatch = 0;
    initial void'($value$plusargs("cwatch=%h", cwatch));
    always @(posedge dut.clk_bus) if (cwatch != 0 && dut.cl_rvalid && `TB_CACHE.qaddr[31:6] == cwatch[31:6])
        $display("[%0t] CW cache   quad %06x word %08x (slot %0d, st %0d)", $time, `TB_CACHE.qaddr, dut.cl_rdata, `TB_CACHE.last_slot, `TB_CACHE.st);
    always @(posedge dut.clk_sys) if (cwatch != 0 && dut.ds.u_cart.cr_rvalid && dut.ds.u_cart.raddr[31:6] == cwatch[31:6])
        $display("[%0t] CW cart    raddr %06x fw %0d word %08x", $time, dut.ds.u_cart.raddr, dut.ds.u_cart.fw, dut.ds.u_cart.cr_rdata);
    always @(posedge dut.clk_sys) if (cwatch != 0 && dut.ds.u_cart.cr_req && dut.ds.u_cart.cr_ack && dut.ds.u_cart.cr_addr[31:6] == cwatch[31:6])
        $display("[%0t] CW cart    request quad %06x", $time, {dut.ds.u_cart.cr_addr, 4'd0});
    // +swatch=HEX: SDRAM word address window (8 words): bridge data into the
    // write FIFO (clk_74a), the drain's SDRAM writes (clk_bus); FIFO overflow
    reg [23:0] swatch = 0;
    initial void'($value$plusargs("swatch=%h", swatch));
    always @(posedge dut.clk_74a) if (swatch != 0 && dut.f_wr && dut.f_wdata[55:35] == swatch[23:3])
        $display("[%0t] SW fifo in  %06x <= %08x (full %0d)", $time, dut.f_wdata[55:32], dut.f_wdata[31:0], dut.f_full);
    always @(posedge dut.clk_bus) if (swatch != 0 && dut.d_valid && dut.c_ready[2] && dut.d_addr[23:3] == swatch[23:3])
        $display("[%0t] SW sdram    %06x <= %08x", $time, dut.d_addr, dut.d_wdata);
    // The write chain's ordering contract (nds_sdram_mc serves a waiting port
    // before the chain, docs/phase2-integration.md "ports first"): no port
    // may read or write an SDRAM word while a write to it still waits in the
    // chain FIFO (x_vwr), or it would see or overwrite older data. The
    // clients keep it by distance (the bottom screen and the 3D line ring
    // read their lines at least a line after writing them); checked here,
    // word by word, at the controller's take.
    // ---------------- +mrprof: main-RAM request profile, per video frame ----------------
    // ARM9 main-RAM requests through the fabric (clk_sys cycles): the wait
    // for the grant, each waiting cycle charged to what held the fabric
    // (DMA, ARM7, sound, the sound side path, or a grant to another master),
    // then grant -> a9_ack (service; ack comes with a read's last word),
    // including waits behind the 3D store in nds_mr_arb. nds_psram, every
    // request: s_ack -> the mem side's req_valid (crossing in), -> WR/RD
    // (queue), -> RSP (chip), -> the sys side's done (crossing back), ->
    // the last word handed out (reads).
    bit mrprof = 0;
    initial mrprof = $test$plusargs("mrprof");
    longint pc = 0;
    always @(posedge dut.clk_sys) pc <= pc + 1;
    longint p9_n = 0, p9_wait = 0, p9_dm = 0, p9_a7 = 0, p9_sn = 0, p9_sd = 0, p9_oth = 0, p9_svc = 0, p9_mrb = 0, p9_dmrun = 0, p9_dmmax = 0;
    bit a9_on = 0, a9_g = 0; longint a9_t0 = 0, a9_tg = 0;
    longint pm_b = 0, pm_dm = 0;
    // DMA through the fabric: transactions (grants), main-RAM reads and
    // writes, I/O writes (the GX FIFO among them), and their clocks
    longint dm_n = 0, dm_mr = 0, dm_mw = 0, dm_io = 0, dm_oth = 0, dm_cyc_mr = 0, dm_cyc_mw = 0, dm_cyc_io = 0, dm_t0 = 0;
    bit dm_on = 0; int dm_k = 0;
    longint dm_io_st = 0, dm_io_full = 0;      // DMA I/O-write clocks with the GX FIFO stalling (gx_stall) / full (dg_full)
    always @(posedge dut.clk_sys) if (mrprof) begin
        if (dm_on && dut.ds.u_fab.st == 3'd0) begin
            dm_on = 0;
            case (dm_k) 0: begin dm_mr++; dm_cyc_mr += pc - dm_t0; end 1: begin dm_mw++; dm_cyc_mw += pc - dm_t0; end
                        2: begin dm_io++; dm_cyc_io += pc - dm_t0; end default: dm_oth++; endcase
        end
`ifndef TB_NO3D   // (TB_NO3D: a GPU3D = 0 build, e.g. the PSRAM probe card: no 3D engine to look into)
        if (dm_on && dm_k == 2) begin
            if (dut.ds.g_3d.u_gpu3d.u_geom.u_front.gx_stall) dm_io_st++;
            if (dut.ds.g_3d.u_gpu3d.u_geom.u_front.dg_full) dm_io_full++;
        end
`endif
        if (dut.ds.u_fab.st == 3'd0 && dut.ds.u_fab.grant[0]) begin
            dm_on = 1; dm_t0 = pc; dm_n++;
            dm_k = dut.ds.u_fab.dm_addr[31:24] == 8'h02 ? (dut.ds.u_fab.dm_we ? 1 : 0) : dut.ds.u_fab.dm_addr[31:24] == 8'h04 ? 2 : 3;
        end
    end
    always @(posedge dut.clk_sys) if (mrprof) begin
        if (dut.ds.u_mrarb.own == 2'd2) pm_b++;                                   // the 3D store on the port
        if (dut.ds.u_fab.st != 3'd0 && dut.ds.u_fab.mst == 2'd0) pm_dm++;          // the fabric serving DMA
        if (!a9_on && dut.ds.u_fab.a9_req && dut.ds.u_fab.a9_addr[31:24] == 8'h02) begin a9_on = 1; a9_g = 0; a9_t0 = pc; p9_dmrun = 0; end
        if (a9_on && !a9_g) begin
            if (dut.ds.u_fab.st == 3'd0 && dut.ds.u_fab.grant[1]) begin a9_g = 1; a9_tg = pc; p9_wait += pc - a9_t0; end
            else begin
                if (dut.ds.u_fab.sd_busy) p9_sd++;
                else if (dut.ds.u_fab.st != 3'd0) case (dut.ds.u_fab.mst)
                    2'd0: p9_dm++; 2'd2: p9_a7++; 2'd3: p9_sn++; default: p9_oth++; endcase
                else if (dut.ds.u_fab.grant[0]) p9_dm++;
                else if (dut.ds.u_fab.grant[2]) p9_a7++;
                else if (dut.ds.u_fab.grant[3]) p9_sn++;
                else p9_oth++;
                if (dut.ds.u_fab.st != 3'd0 && dut.ds.u_fab.mst == 2'd0 || dut.ds.u_fab.grant[0]) begin
                    p9_dmrun++; if (p9_dmrun > p9_dmmax) p9_dmmax = p9_dmrun; end
                else p9_dmrun = 0;
            end
        end else if (a9_on && a9_g) begin
            if (dut.ds.u_mrarb.a_req && dut.ds.u_mrarb.own == 2'd2) p9_mrb++;
            if (dut.ds.u_fab.a9_ack) begin p9_svc += pc - a9_tg; p9_n++; a9_on = 0; end
        end
    end
    // nds_psram: timestamps of the request in flight (one at a time), in ps
    realtime q_ack = 0, q_rv = 0, q_st = 0, q_rsp = 0, q_done = 0;
    bit q_wr = 0, q_rd_on = 0, q_rvp = 0, q_tp = 0;
    real qr_in = 0, qr_q = 0, qr_chip = 0, qr_back = 0, qr_out = 0, qw_in = 0, qw_q = 0, qw_chip = 0, qw_back = 0;
    longint qr_n = 0, qw_n = 0;
    always @(posedge dut.clk_sys) if (mrprof) begin
        if (dut.psram.req_t != q_tp) q_ack = $realtime;          // a request (or a block's second half) leaves
        q_tp = dut.psram.req_t;
        if (dut.psram.busy && dut.psram.done_t != dut.psram.done_seen) begin
            q_done = $realtime;
            if (q_wr) begin qw_in += q_rv - q_ack; qw_q += q_st - q_rv; qw_chip += q_rsp - q_st; qw_back += q_done - q_rsp; qw_n++; end
            else q_rd_on = 1;
        end
        if (q_rd_on && dut.psram.out_n == 3'd1) begin
            qr_in += q_rv - q_ack; qr_q += q_st - q_rv; qr_chip += q_rsp - q_st; qr_back += q_done - q_rsp; qr_out += $realtime - q_done; qr_n++;
            q_rd_on = 0;
        end
    end
    always @(posedge dut.clk_mem) if (mrprof) begin
        if (dut.psram.req_valid && !q_rvp) begin q_rv = $realtime; q_wr = dut.psram.req_write; end
        q_rvp = dut.psram.req_valid;
        if (dut.psram.state == 4'd3 && dut.psram.req_valid) q_st = $realtime;      // IDLE takes it: WR/RD next edge
        if (dut.psram.state == 4'd8) q_rsp = $realtime;
    end
    real tsys = 14.919;                         // clk_sys period in the tb's time unit (ns)
    integer pf_last = -1;
    always @(posedge dut.clk_sys) if (mrprof && v_frames != pf_last) begin
        if (pf_last >= 0)
            $display("mrprof frame %0d: a9 main %0d reqs, wait %0d (dma %0d, a7 %0d, snd %0d, sndpath %0d, other %0d; longest dma %0d), service %0d (behind 3D store %0d); port: 3D store %0d, dma %0d; psram reads %0d: in %.1f queue %.1f chip %.1f back %.1f out %.1f; writes %0d: in %.1f queue %.1f chip %.1f back %.1f (clk_sys)",
                     pf_last, p9_n, p9_wait, p9_dm, p9_a7, p9_sn, p9_sd, p9_oth, p9_dmmax, p9_svc, p9_mrb, pm_b, pm_dm,
                     qr_n, qr_n ? qr_in / qr_n / tsys : 0, qr_n ? qr_q / qr_n / tsys : 0, qr_n ? qr_chip / qr_n / tsys : 0, qr_n ? qr_back / qr_n / tsys : 0, qr_n ? qr_out / qr_n / tsys : 0,
                     qw_n, qw_n ? qw_in / qw_n / tsys : 0, qw_n ? qw_q / qw_n / tsys : 0, qw_n ? qw_chip / qw_n / tsys : 0, qw_n ? qw_back / qw_n / tsys : 0);
        if (pf_last >= 0)
            $display("mrprof frame %0d dma: %0d transfers: main reads %0d (%.1f clk each), main writes %0d (%.1f), I/O writes %0d (%.1f; GX stall %0d, FIFO full %0d of %0d clocks), other %0d",
                     pf_last, dm_n, dm_mr, dm_mr ? real'(dm_cyc_mr) / dm_mr : 0, dm_mw, dm_mw ? real'(dm_cyc_mw) / dm_mw : 0,
                     dm_io, dm_io ? real'(dm_cyc_io) / dm_io : 0, dm_io_st, dm_io_full, dm_cyc_io, dm_oth);
        dm_io_st = 0; dm_io_full = 0; dm_n = 0; dm_mr = 0; dm_mw = 0; dm_io = 0; dm_oth = 0; dm_cyc_mr = 0; dm_cyc_mw = 0; dm_cyc_io = 0;
        pf_last = v_frames;
        p9_n = 0; p9_wait = 0; p9_dm = 0; p9_a7 = 0; p9_sn = 0; p9_sd = 0; p9_oth = 0; p9_svc = 0; p9_mrb = 0; p9_dmmax = 0;
        pm_b = 0; pm_dm = 0; qr_n = 0; qw_n = 0; qr_in = 0; qr_q = 0; qr_chip = 0; qr_back = 0; qr_out = 0; qw_in = 0; qw_q = 0; qw_chip = 0; qw_back = 0;
    end
    // +vwatch=HEX: writes to that physical VRAM byte address per video frame:
    // for HBlank DMA rewriting one row every line (gsdd-title: 0x9C000), the
    // number of lines whose DMA landed (sim/ds tb_ds --vwatch's measure)
    reg [31:0] vwatch = 0;
    integer vw_n = 0, vw_f = -1;
    initial void'($value$plusargs("vwatch=%h", vwatch));
    always @(posedge dut.clk_sys) if (vwatch != 0) begin
        if (dut.ds.u_vram.vm_req && dut.ds.u_vram.vm_ack && dut.ds.u_vram.vm_we && !dut.ds.u_vram.vm_blk
            && dut.ds.u_vram.vm_addr == vwatch[20:2]) vw_n++;
        else if (dut.cw_ack && dut.cw_addr[18:0] == vwatch[20:2]) vw_n++;
        if (v_frames != vw_f) begin
            if (vw_f >= 0) $display("vwatch f%0d: %0d writes to %h", vw_f, vw_n, vwatch);
            vw_f = v_frames; vw_n = 0;
        end
    end
    int chain_pend [int];
    longint chain_t [int];                  // when the word's last write went into the FIFO
    int chain_viol = 0;
    always @(posedge dut.clk_sys) if (dut.x_vwr.wr && !dut.x_vwr.full) chain_t[int'(dut.x_vwr.wdata[55:32])] = $time;
    always @(posedge dut.clk_sys) if (dut.x_vwr.wr && !dut.x_vwr.full)
        chain_pend[int'(dut.x_vwr.wdata[55:32])] = chain_pend.exists(int'(dut.x_vwr.wdata[55:32])) ? chain_pend[int'(dut.x_vwr.wdata[55:32])] + 1 : 1;
    always @(posedge dut.clk_mem) begin
        if (dut.sdram.c_ready) begin
            int a, n;
            a = int'(dut.sdram.m_addr[dut.sdram.g*24 +: 24]); n = int'(dut.sdram.m_n[dut.sdram.g*4 +: 4]);
            for (int k = 0; k < n; k++)
                if (chain_pend.exists(a + k) && chain_pend[a + k] > 0) begin
                    chain_viol++;
                    if (chain_viol <= 5)
                        $display("[%0t] ERROR: SDRAM port %0d %s word %06x with a chain write pending (ordering contract), %0d of them, the last %0d ns ago",
                                 $time, dut.sdram.g, dut.sdram.m_we[dut.sdram.g] ? "writes" : "reads", a + k, chain_pend[a + k], ($time - chain_t[a + k]) / 1000);
                end
        end
        if (dut.bw_read) begin
            int a;
            a = int'(dut.bw_q[55:32]);
            if (chain_pend.exists(a)) begin
                if (chain_pend[a] <= 1) chain_pend.delete(a); else chain_pend[a] = chain_pend[a] - 1;
            end
        end
    end
    // nds_vram's VRAM reads taken while a word of their line is still in the write FIFO (the cause of an ordering error above)
    int vr_pend_n = 0;
    always @(posedge dut.clk_sys) if (dut.ds.u_vram.vm_req && dut.ds.u_vram.vm_ack && !dut.ds.u_vram.vm_we) begin
        int a0, hit;
        a0 = int'(dut.ds.u_vram.vm_addr) & ~7; hit = 0;
        for (int k = 0; k < 8; k++) if (chain_pend.exists(a0 + k) && chain_pend[a0 + k] > 0) hit++;
        if (hit != 0 && vr_pend_n++ < 5)
            $display("[%0t] vrpend: read %06x blk %0d st %0d with %0d words pending: post_p %0d pr %05x-%05x pd_tgt %0d pcnt %0d fill %0d bt %05x/%05x bw_left %0d",
                     $time, dut.ds.u_vram.vm_addr, dut.ds.u_vram.vm_blk, dut.ds.u_vram.st, hit, dut.ds.u_vram.post_p,
                     dut.ds.u_vram.pr_lo, dut.ds.u_vram.pr_hi, dut.ds.u_vram.pd_tgt, dut.ds.u_vram.cw_pcnt, dut.ds.u_vram.cw_fill,
                     dut.ds.u_vram.bt[0], dut.ds.u_vram.bt[1], dut.ds.u_vram.bw_left);
    end
    reg ovf_seen = 0;
    // the SDRAM read-word FIFOs (nds_sdram_words, no back-pressure): a
    // dropped word would shift every later word of its client (an odd count
    // swaps nds_vram's word pairs)
    always @(posedge dut.clk_sys) if ((dut.words_sys.words.overflow || dut.words_bus.words.overflow) && !ovf_seen) begin
        ovf_seen = 1;
        $display("[%0t] ERROR: SDRAM read-word FIFO overflow (words_sys %0d, words_bus %0d)", $time,
                 dut.words_sys.words.overflow, dut.words_bus.words.overflow);
    end
    always @(posedge dut.clk_74a) if (dut.f_overflow && !ovf_seen) begin
        ovf_seen = 1;
        $display("[%0t] ERROR: bridge write FIFO overflow (host model faster than the SDRAM drain)", $time);
    end
    // +line_stats=FRAME: per DS line, the VRAM blocks the core asked for and
    // the clk_sys cycles its VRAM port was busy, and late lines (as tb_ds)
    integer ls_frame = -1, ls_blk = 0, ls_busy = 0, ls_vc = 999;
    bit ls_late = 0, ls_open = 0;
    initial void'($value$plusargs("line_stats=%d", ls_frame));
    always @(posedge dut.clk_sys) if (ls_frame >= 0 && `G_LOG(frames) == ls_frame) begin
        if (dut.vcount != ls_vc) begin
            if (ls_vc < 263 && (ls_blk != 0 || ls_late))
                $display("line %3d: %3d blocks, VRAM busy %5d cycles%s", ls_vc, ls_blk, ls_busy, ls_late ? "  LATE" : "");
            ls_blk = 0; ls_busy = 0; ls_late = 0; ls_vc = dut.vcount;
        end
        if (dut.vm_req && dut.vm_blk && dut.vm_ack) ls_blk++;
        if (dut.ds.u_vram.st != 0) ls_busy++;
        if (dut.ds.stat_late) ls_late = 1;
    end
    string pc_file;
    integer pc_fd = 0;
    longint pc_n = 0, pc_from = 0, pc_cnt = 2000000;
    initial if ($value$plusargs("pctrace=%s", pc_file)) begin
        pc_fd = $fopen(pc_file, "wb");
        void'($value$plusargs("pctrace_from=%d", pc_from));
        void'($value$plusargs("pctrace_n=%d", pc_cnt));
    end
    always @(posedge dut.clk_sys) if (dut.dbg_retire && !dut.dbg_tid) begin
        if (pc_fd != 0 && pc_n >= pc_from && pc_n < pc_from + pc_cnt)
            $fwrite(pc_fd, "%c%c%c%c", dut.dbg_pc[7:0], dut.dbg_pc[15:8], dut.dbg_pc[23:16], dut.dbg_pc[31:24]);
        pc_n++;
    end
    string fst_file;
    longint fst_from_us = 0, fst_us = 200;
    initial if ($value$plusargs("fst=%s", fst_file)) begin
        void'($value$plusargs("fst_from_us=%d", fst_from_us));
        void'($value$plusargs("fst_us=%d", fst_us));
        #(fst_from_us * 1us);
        $dumpfile(fst_file);
        $dumpvars(0, tb_ds_pocket);
        #(fst_us * 1us);
        $dumpoff;
        $display("[%0t] FST window done", $time);
    end

    // ---------------- progress (+progress) ----------------
    initial if ($test$plusargs("progress")) forever begin
        #1ms;
        $display("[%0t] cart rs %0d cr_req %0d raddr %h left %0d | cl_valid %0d cache st %0d ready %0d | go %0d running %0d | pc 9:%h 7:%h fetches %0d",
                 $time, dut.ds.u_cart.rs, dut.cr_req, dut.ds.u_cart.raddr, dut.ds.u_cart.left, dut.cl_valid,
                 `TB_CACHE.st, dut.cache_ready, dut.go, dut.running, `G_LOG(pc9), `G_LOG(pc7), served);
    end

`ifdef TB_PSB
    // the PSRAM probe card (core_top_ds PSB): its steps and log writes as they happen (run.py --define TB_PSB)
    reg [3:0] psb_cs = 15, psb_step = 0;
    integer psb_lw = 0, psb_lr = 0;
    always @(posedge dut.clk_sys) begin
        if (dut.g_psb.probe.cs != psb_cs || dut.g_psb.probe.step != psb_step)
            if (dut.g_psb.probe.cs == 4'd3 || dut.g_psb.probe.cs <= 4'd2 || dut.g_psb.probe.cs >= 4'd10 || psb_cs <= 4'd2)
                $display("[%0t] psb: state %0d step %0d pass %0d records %0d own %0d go %0d init %0d log writes %0d reads %0d",
                         $time, dut.g_psb.probe.cs, dut.g_psb.probe.step, dut.g_psb.probe.pass, dut.g_psb.probe.nrec,
                         dut.g_psb.probe.own, dut.go, dut.g_psb.probe.ps_init_q, psb_lw, psb_lr);
        psb_cs <= dut.g_psb.probe.cs; psb_step <= dut.g_psb.probe.step;
        if (dut.psb_l_ack && dut.psb_l_we) psb_lw++;
        if (dut.psb_l_rvalid) psb_lr++;
    end
`endif
    // +startkey_frame=N: START held from DS frame N for +startkey_frames (default 3) frames (the PSRAM probe card's stop)
    initial begin
        integer sk_f, sk_n;
        sk_n = 3;
        void'($value$plusargs("startkey_frames=%d", sk_n));
        if ($value$plusargs("startkey_frame=%d", sk_f)) begin
            wait (ds_frame == sk_f); cont1_key[15] = 1'b1; $display("START held (frame %0d)", sk_f);
            wait (ds_frame == sk_f + sk_n); cont1_key[15] = 1'b0;
        end
    end

    // ---------------- the save on quit (+savout=FILE, docs/saves.md) ----------------
    // As the Pocket: the size word, 0x0080 for slot 10, reads each taking the
    // answer to the read before, >= 88 clk_74a apart, in 1 KiB pieces each
    // ending with a dummy read of the next word (which the next piece reads
    // again; #265). The file gets exactly the size word's bytes.
    // slot 11 (+diagout=FILE, DIAG=1: the NDSDiag log, docs/diag.md) the same way, at 0x70000000:
    // +diagwords=N reads only its first N words (default all 512 KiB)
    task automatic save_quit(input string path, input integer slot = 10);
        reg [31:0] size, prev, win;
        integer fd;
        if (slot == 10) begin
            read_reg(32'hF800_2034, size);
            $display("save: size word %0d, %0d bytes loaded", size, ssv);
            win = 32'h6000_0000;
        end else begin
            integer w;
            w = 32'h2_0000;
            void'($value$plusargs("diagwords=%d", w));
            size = w * 4;
            win = 32'h7000_0000;
        end
        write_reg(32'hF800_0020, slot);
        host_command(16'h0080);
        fd = $fopen(path, "wb");
        // 1 KiB pieces, each ending with a dummy read of the next word (#265)
        for (integer p0 = 0; p0 < size / 4; p0 += 256) begin
            integer len;
            len = size / 4 - p0 > 256 ? 256 : size / 4 - p0;
            for (integer j = 0; j <= len; j++) begin
                @(negedge clk_74a); prev = bridge_rd_data;
                bridge_addr = win + (p0 + j) * 4; bridge_rd = 1;
                repeat (4) @(negedge clk_74a);
                bridge_rd = 0;
                repeat (84) @(negedge clk_74a);
                if (j > 0) $fwrite(fd, "%c%c%c%c", prev[7:0], prev[15:8], prev[23:16], prev[31:24]);
            end
        end
        $fclose(fd);
        $display("%0s: exported %0d bytes", slot == 10 ? "save" : "diag", size);
    endtask

    // +busprof: ARM9 fabric requests by region (b9_addr[27:24]) and kind: count, request->ack clocks, ack->next
    // request clocks, and the fabric states (st) while serving them
    bit busprof = 0; initial busprof = $test$plusargs("busprof");
    longint bp_n [16][2], bp_lat [16][2], bp_gap [16][2], bp_st [16][2][8];
    initial foreach (bp_n[i,j]) begin bp_n[i][j] = 0; bp_lat[i][j] = 0; bp_gap[i][j] = 0; foreach (bp_st[i][j][k]) bp_st[i][j][k] = 0; end
    bit bp_on = 0; int bp_r, bp_w; longint bp_t0 = 0, bp_ta = 0;
    always @(posedge dut.clk_sys) if (busprof) begin
        if (bp_on) bp_st[bp_r][bp_w][dut.ds.u_fab.st]++;
        if (bp_on && dut.ds.b9_ack) begin bp_on = 0; bp_lat[bp_r][bp_w] += pc - bp_t0; bp_ta = pc; end
        else if (!bp_on && dut.ds.b9_req && !dut.ds.b9_ack) begin
            bp_on = 1; bp_r = dut.ds.b9_addr[27:24]; bp_w = dut.ds.b9_we; bp_t0 = pc; bp_n[bp_r][bp_w]++;
            if (bp_ta != 0) bp_gap[bp_r][bp_w] += pc - bp_ta;
        end
    end
    final if (busprof) foreach (bp_n[i,j]) if (bp_n[i][j] > 100)
        $display("busprof region %h %s: %0d reqs, req->ack %.2f clk, ack->req %.2f; fabric st idle %.2f go %.2f ram %.2f main %.2f fill %.2f wait %.2f done %.2f fr %.2f",
                 i, j ? "write" : "read", bp_n[i][j], real'(bp_lat[i][j]) / bp_n[i][j], real'(bp_gap[i][j]) / bp_n[i][j],
                 real'(bp_st[i][j][0]) / bp_n[i][j], real'(bp_st[i][j][1]) / bp_n[i][j], real'(bp_st[i][j][2]) / bp_n[i][j], real'(bp_st[i][j][3]) / bp_n[i][j],
                 real'(bp_st[i][j][4]) / bp_n[i][j], real'(bp_st[i][j][5]) / bp_n[i][j], real'(bp_st[i][j][6]) / bp_n[i][j], real'(bp_st[i][j][7]) / bp_n[i][j]);

`ifdef TB_PROBES   // sim/pocket_ds/run.py: the probes' files (+dmapath, +oamlog) on its include path
    `include "dma_path.svh"
    `include "snd_load.svh"
    `include "snd_rec.svh"
`ifndef TB_NO3D
    `include "frame_prof.svh"
`endif
`ifndef TB_NO3D
    `include "sd_prof.svh"
    `include "sd_line.svh"
`endif
    `include "reg_cost.svh"
    `include "ss_copy.svh"
    `include "capmon.svh"
`ifndef TB_NO3D
    `include "ff_idle.svh"
    `include "ff_run.svh"
    `include "ff_split.svh"
    `include "a7_pace.svh"
    `include "gxd_word.svh"
`endif
    `include "sd_own.svh"
    `include "oam_log.svh"
`ifndef TB_NO3D
    `include "mk_gx.svh"
    `include "kh_span.svh"
`endif
`endif

`ifdef RASTER_OBSERVER
    `include "raster_observer.svh"
`endif
`ifdef RASTER_CAPTURE_OBSERVER
    `include "raster_capture_observer.svh"
`endif
`ifdef TITLE_PACING_OBSERVER
    `include "title_pacing_observer.svh"
`endif
`ifdef TITLE_WAIT_OBSERVER
    `include "title_wait_observer.svh"
`endif
`ifdef RASTER_LIFETIME_OBSERVER
    `include "raster_lifetime_observer.svh"
`endif
`ifdef RASTER_CONTENTION_OBSERVER
    `include "raster_contention_observer.svh"
`endif
    // ---------------- finish ----------------
    integer timeout_ms = 2000, frames = 30;
    function automatic [31:0] ram_word(input integer w);
        ram_word = {cram1.peek({1'b0, w[21:0]}), cram0.peek({1'b0, w[21:0]})};
    endfunction
`ifdef TB_PROBES
    `include "pwr_probe.svh"
`endif
    initial begin
        reg [31:0] magic, n, mask, done;
        void'($value$plusargs("timeout_ms=%d", timeout_ms));
        void'($value$plusargs("frames=%d", frames));
        fork
            wait (v_frames >= frames);
            begin #(timeout_ms * 1ms); $display("TIMEOUT"); end
            // +stop_done: end once a test ROM's result block says done (polled each video frame)
            begin   // (without +stop_done this branch waits forever, so it never ends the fork)
                if (!$test$plusargs("stop_done")) wait (0);
                forever begin @(v_frames); if (ram_word(32'hFC000) == 32'h52545344 && ram_word(32'hFC003) == 32'd1) break; end
            end
        join_any
        disable fork;
        magic = ram_word(32'hFC000); n = ram_word(32'hFC001); mask = ram_word(32'hFC002); done = ram_word(32'hFC003);
        $display("result: magic %h checks %0d mask %h done %0d", magic, n, mask, done);
        if (magic == 32'h52545344) for (int i = 0; i < n && i < 32; i++) $display("value %0d %0d", i, ram_word(32'hFC004 + i));
        $display("video: %0d frames, %0d errors; DS frames %0d, retired 9:%0d 7:%0d; underruns %0d",
                 v_frames, v_errors, `G_LOG(frames), `G_LOG(ret9), `G_LOG(ret7), dut.underruns);
        $display("models: sdram errors %0d, cram errors %0d/%0d; cart words %0d, %0d on clk_bus edges", sdram_chip.errors, cram0.errors, cram1.errors,
                 cart_words, cart_errors);
        vml_print();
        $display("video slot %0d (the scaler slot word of the last line)", v_slot);
        // the RTC chip's state at the end (BCD; set by the boot program from +rtc since 2026-10-28)
        // (nds_rtc_fw's copy `bank`; the hour as a game reads it, without its PM bit)
`define RTM dut.ds.g_rtcfw.u_rtc.rm
`define RTB dut.ds.g_rtcfw.u_rtc.bank
        $display("rtc: 20%h-%h-%h dow %0d %h:%h:%h s1 %h", `RTM[{1'b0, `RTB, 3'd0}], `RTM[{1'b0, `RTB, 3'd1}], `RTM[{1'b0, `RTB, 3'd2}],
                 `RTM[{1'b0, `RTB, 3'd3}], `RTM[{1'b0, `RTB, 3'd4}] & 8'h3F, `RTM[{1'b0, `RTB, 3'd5}], `RTM[{1'b0, `RTB, 3'd6}], `RTM[24]);
        if (sdram_chip.errors || cram0.errors || cram1.errors || v_errors || ovf_seen || cart_errors) $fatal(1, "model, video or FIFO errors");
        if ($value$plusargs("savout=%s", fname)) begin
            string path;
            path = $sformatf("%0s", fname);
            stop_serving = 1;
            wait (!serving);
            save_quit(path);
        end
        if ($value$plusargs("diagout=%s", fname)) begin
            string path;
            path = $sformatf("%0s", fname);
            stop_serving = 1;
            wait (!serving);
            save_quit(path, 11);
        end
`ifdef IMPORT
        // an import that never released (stubs not done: the state did not reach them as laid out)
        if (imp_frame < 0) begin $display("import: never released"); $display("FAIL"); $finish; end
`endif
        // (a game has no result block: no verdict)
        if (magic != 32'h52545344) $display("no result block (not a test ROM)");
        else if (done == 1 && n > 0 && mask == (n >= 32 ? 32'hFFFFFFFF : (32'd1 << n) - 1))
            $display("PASS");
        else $display("FAIL");
        $finish;
    end

    // +texlat: where a 3D texture/palette block's clocks go (docs/plan-full-core.md S2b), per stage, in clk_sys
    // clocks (clk_mem events by $time): nds_vram accepts it (g_ack) -> its block request is taken (vm_ack) ->
    // the port's request reaches clk_mem (x_vram m_valid) -> the SDRAM arbiter takes it (m_take) -> its first word
    // on clk_sys (vm_rvalid) -> its first beat to the 3D engine (g_rvalid). Blocks are served in order; texture
    // ones are those whose g_blk space is SP_TEX / SP_TPAL at g_ack.
    bit tl_on;
    initial tl_on = $test$plusargs("texlat");
    realtime tl_t [0:15][0:5];
    bit      tl_tex [0:15];
    int      tl_w [0:5];               // the next block index for each stage
    real     tl_sum [0:4], tl_max [0:4];
    longint  tl_n;
    bit      tl_mv;
    bit [31:0] tl_wc, tl_bc;           // block words / beats seen
    real     tl_per;
    initial tl_per = 14.92;
    always @(posedge dut.clk_sys) if (tl_on && !dut.rst_sys) begin
        if (dut.ds.u_vram.g_ack) begin
            tl_t[tl_w[0] & 15][0] = $realtime; tl_tex[tl_w[0] & 15] = dut.ds.u_vram.g_blk[17:15] == 3'd5 || dut.ds.u_vram.g_blk[17:15] == 3'd6;
            tl_w[0]++;
        end
        if (dut.vm_req && dut.vm_blk && !dut.vm_we && dut.vm_ack && dut.ds.u_vram.st == dut.ds.u_vram.S_GBLK) begin tl_t[tl_w[1] & 15][1] = $realtime; tl_w[1]++; end
        // an unmapped block's zero beats (S_GZERO, no port traffic): every stage at once, not counted
        if (dut.ds.u_vram.st == dut.ds.u_vram.S_GZERO && dut.ds.u_vram.beat == 3'd0) begin
            for (int j = 1; j <= 4; j++) begin tl_t[tl_w[j] & 15][j] = $realtime; tl_w[j]++; end
            tl_tex[(tl_w[4] - 1) & 15] = 1'b0;
        end
        if (dut.vm_rvalid && dut.ds.u_vram.bw_left != 0) begin
            if (tl_wc[2:0] == 3'd0 && tl_w[4] < tl_w[1]) begin tl_t[tl_w[4] & 15][4] = $realtime; tl_w[4]++; end
            tl_wc++;
        end
        if (dut.ds.u_vram.g_rvalid && tl_bc[1:0] == 2'd0 && tl_w[5] < tl_w[4]) begin
            int k; k = tl_w[5] & 15; tl_t[k][5] = $realtime; tl_w[5]++;
            if (tl_tex[k] && tl_w[5] <= tl_w[3]) begin
                tl_n++;
                for (int j = 0; j < 5; j++) begin
                    real d; d = (tl_t[k][j + 1] - tl_t[k][j]) / tl_per;
                    tl_sum[j] += d; if (d > tl_max[j]) tl_max[j] = d;
                end
            end
        end
        if (dut.ds.u_vram.g_rvalid) tl_bc++;
    end
    always @(posedge dut.clk_mem) if (tl_on && !dut.rst_sys) begin
        bit mv; mv = dut.x_vram.m_valid && dut.x_vram.m_n == 4'd8;
        if (mv && !tl_mv && tl_w[2] < tl_w[1]) begin tl_t[tl_w[2] & 15][2] = $realtime; tl_w[2]++; end
        if (dut.x_vram.m_take && dut.x_vram.m_n == 4'd8 && tl_w[3] < tl_w[2]) begin tl_t[tl_w[3] & 15][3] = $realtime; tl_w[3]++; end
        tl_mv = mv && !dut.x_vram.m_take;
    end
    final if (tl_on && tl_n != 0)
        $display("texlat blocks %0d: accept->vm_ack %0.1f (max %0.0f), ->clk_mem request %0.1f (max %0.0f), ->arbiter take %0.1f (max %0.0f), ->first word %0.1f (max %0.0f), ->first beat %0.1f (max %0.0f) clk_sys",
                 tl_n, tl_sum[0] / tl_n, tl_max[0], tl_sum[1] / tl_n, tl_max[1], tl_sum[2] / tl_n, tl_max[2],
                 tl_sum[3] / tl_n, tl_max[3], tl_sum[4] / tl_n, tl_max[4]);
    // simulation monitors (late 2D work, docs/results/late2d-w2-20261112): +g2dwhy=FILE (+g2dall), +buscensus=FILE,
    // +bustrace=FILE, +dmapath, +ringelide, +blkpath
`ifdef TB_PROBES   // run.py's include path (prequeue's full-chip lint has none)
`ifndef TB_NO3D
    `include "g2d_why.svh"
    `include "late_log.svh"
    `include "st_trace.svh"
    `include "g2d_coh.svh"     // (its macros are g2d_why's)
`endif
    `include "bus_census.svh"
`ifndef TB_NO3D
    `include "ring_elide.svh"
`endif
    `include "blk_path.svh"
    `include "a9op_prof.svh"
    `include "wr_path.svh"
    `include "g2d_reuse.svh"
`endif
endmodule
