// The ARM7's code in main RAM (nds_arm7_port CL, nds_fabric A7_CL): arm7_ds, its port, the fabric, the main RAM arbiter and
// controller with the core's settings, and the two chips' pin model. WRAM is a plain memory that answers in the next clock.
//   +img=HEX +wram=HEX   main RAM from 0x02000000 and WRAM from 0x03800000; the ARM7 starts in WRAM
//   a store to 0x0380F000 + 4 n prints the clock (the timing kernels); to 0x0380FF00 ends the run
//   +noise=N   the ARM9's port and the sound engine use main RAM too, about N of 256 clocks: reads, 32-byte blocks, and writes to
//              the code words listed as free (the word at 0x02000000 + 4 k is free if its top byte is 0xE3 and bits 23:12 are A07)
//   +max=N    gives up after N clocks (12,000,000)
//   +snw=N    every Nth access of the sound engine is a write (a capture's) to the ARM7's data; +snv: it asks while the fabric waits for VRAM or I/O,
//              so that its write ends in the clock of another's now and then (counted: "two in a clock")
//   +pollio    the ARM9 reads a timer three times, then 24 clocks of its own (arm7time's ARM9 while it waits for the ARM7)
//   +poll      the ARM9 reads one main RAM word without a pause (a program that waits for the ARM7)
// Every fetch from main RAM or VRAM is compared with the chips' word. A word another master replaced may still come back old for 3 clocks
// after its write is done, one the ARM7 stored never. HASH: the retired instructions' addresses, the same for every version and noise of a program.
`timescale 1ps/1ps
`default_nettype none
module tb_a7cl import gpu2d_pkg::*; #(parameter int CL = 3, parameter int QR = 0, parameter int NM = 0);     // NM: nds_top's NO_MIR
    logic clk = 0, clk_mem = 0, clk_cram = 0, rst = 1;
    always #4973 clk_mem = ~clk_mem;
    initial begin #14919; forever begin clk = 1; #7460; clk = 0; #7459; end end
    always @(clk_mem) clk_cram <= #6838 clk_mem;

    logic run = 0, swp, seq, blk7, i_req, i_ok, i_hs, d_req, d_we, d_ok, ret;
    logic [31:0] i_addr, i_rdata, d_addr, d_wdata, d_rdata, pc;
    logic [15:0] i_rhw;
    logic [3:0]  d_be;
    arm7_ds #(.MULH(1), .RHW(1), .TMX(1), .LOGA(1), .LAR(1)
`ifndef NO_WKD
        , .WKD((CL & 16) != 0 ? 10 : 0), .FNS((CL & 64) != 0)
`endif
        ) cpu (.clk, .rst, .run, .reset_pc(32'h03800000), .hivecs(1'b0), .irq(1'b0), .fiq(1'b0), .wake(wk),
        .i_req, .i_addr, .i_rdata, .i_ok, .i_hs, .i_rhw, .d_req, .d_we, .d_swp(swp), .d_seq(seq), .d_blk(blk7), .d_be, .d_addr, .d_wdata, .d_rdata, .d_ok,
        .dbg_wen(), .dbg_wa(), .dbg_wd(), .dbg_retire(ret), .dbg_pc(pc), .dbg_cpsr(), .dbg_halted());

    // a store to 0x0380F200: +wk clocks later wake goes up and stays until the next one (the halt row)
    logic wk = 0; int wkc = 0; always @(posedge clk) if (d_req && d_we && d_addr == 32'h0380F200) begin wk <= 0; wkc <= 300 + d_wdata[7:0]; end
        else if (wkc != 0) begin wkc <= wkc - 1; if (wkc == 1) begin wk <= 1; $display("WAKE %0d", cyc); end end
    logic x_req, x_we, x_burst, x_done = 0; logic [17:2] x_addr; logic [3:0] x_be; logic [31:0] x_wdata, x_rdata = 0;
    logic f_req, f_we, f_ack, f_line, f_rvalid; logic [31:0] f_addr, f_wdata, f_rdata; logic [3:0] f_be;
    logic mon_we, mon_two; logic [31:0] mon_addr, mon_wdata; logic [3:0] mon_be; logic [1:0] mon_master;
    logic clk2 = 0; always @(clk or negedge clk) clk2 = 0;   // (TPUMP 0)
    nds_arm7_port #(.BOOT_FAB(1), .PH0(1), .LDH(1), .TDROP(1), .SB(2), .SF_M10K(2)
`ifndef NO_IVH                                  // (a source before IVH)
        , .IVH(1)
`endif
`ifndef REF
        , .CL(CL)
`endif
`ifndef NO_QR
        , .QR(QR)
`endif
`ifndef NO_NM                                   // (a source before NM)
        , .NM(NM & 1)
`endif
        ) p7 (.clk, .clk2, .rst, .wramcnt(2'd3),
        .i_req, .i_addr, .i_rdata, .i_ok, .i_hs, .i_rhw, .d_req, .d_we, .d_be, .d_addr, .d_wdata, .d_rdata, .d_ok,
        .ib_addr(), .i_boot_q(32'd0), .db_addr(), .d_boot(), .d_boot_q(32'd0),
        .x_req, .x_we, .x_addr, .x_be, .x_wdata, .x_stores(), .x_burst, .x_done, .x_rdata, .o_req(1'b0), .o_done(1'b0), .o_addr(14'd0), .inv(1'b0), .inv_addr(16'd0),
        .f_req, .f_we, .f_addr, .f_be, .f_wdata, .f_ack, .f_rdata,
`ifndef NO_QR
        .q_ime({31'd0, qme}), .q_ie(qie), .q_if(qif), .q_spi({qsd, spw}),
`endif
`ifndef REF
        .f_line, .f_rvalid, .d_swp(swp), .d_seq(seq), .d_blk7(blk7),
`endif
`ifndef NO_TWO                                  // (a source before mon_two)
        .wr_two(mon_two),
`endif
        .wr_mon(mon_we), .wr_addr(mon_addr));

    // +dma: an ARM9 DMA from main RAM to main RAM, 256 words and 2,000 clocks without it
    logic dm_req = 0, dm_we = 0, dm_ack; logic [31:0] dm_src = 32'h02006000, dm_dst = 32'h02007000, dm_wdata = 0, dm_rdata; int dmn = 0, dmw = 0, dmp = 0; bit dma = 0, dmau = 0;
    initial begin dma = $test$plusargs("dma"); dmau = $test$plusargs("dmau"); if ($test$plusargs("dmav")) dm_dst = 32'h06000000; if ($test$plusargs("dmaf")) dm_src = 32'h06000000; end   // (+dmau: a word a unit, +dmav: to VRAM, +dmaf: from VRAM)
    always @(posedge clk) if (run && dma) begin
        if (dmp != 0) dmp <= dmp - 1;
        else if (!dm_req) begin dm_req <= 1'b1; dm_we <= 1'b0; end
        else if (dm_ack) begin
            if (!dmau) dm_we <= !dm_we; if (!dm_we) dm_wdata <= dm_rdata;
            if (dmau || dm_we) begin dmw <= dmw + 1; dm_src[9:2] <= dm_src[9:2] + 8'd1; dm_dst[9:2] <= dm_dst[9:2] + 8'd1; dmn <= dmn + 1; if (dmn == 255) begin dmn <= 0; dmp <= 2000; dm_req <= 1'b0; end end
        end
    end
    logic a9_req = 0, a9_we = 0, a9_n8 = 0, a9_ack, a9_rvalid; logic [3:0] a9_be = 4'hF; logic [31:0] a9_addr = 0, a9_wdata = 0, a9_rdata;
`ifdef SOUND
    logic sn_req, sn_we, sn_ack; logic [31:0] sn_addr = 0, sn_wdata, sn_rdata;
`else
    logic sn_req = 0, sn_we = 0, sn_ack; logic [31:0] sn_addr = 0, sn_wdata = 0, sn_rdata;
`endif
    int snw = 0; bit snv = 0;
    initial begin void'($value$plusargs("snw=%d", snw)); snv = $test$plusargs("snv"); end
    logic fm_req, fm_we, fm_ack, fm_rvalid, fm_n8, fm_n16, fm_wnext; logic [21:2] fm_addr; logic [3:0] fm_be; logic [31:0] fm_wdata;
    logic mr_req, mr_we, mr_ack, mr_rvalid, mr_n8, mr_n16, mr_w4, mr_wnext; logic [22:2] mr_addr; logic [3:0] mr_be; logic [31:0] mr_wdata, mr_rdata;
    logic vr_req, vr_we, vr_ack; logic [31:0] vr_wdata; logic [23:2] vr_addr; logic [31:0] vr_rdata;
    logic fm_w4, vr_cpu, vr_dma, vr_wack, vr_wpost, vr_n8, vr_rv; logic [3:0] vr_be;
    nds_fabric #(.PWL(1), .RDZ(1), .BLK_ST(63), .DMA_WG(1), .A9_WG(15), .SS_FRO(1), .UGA(1), .FQ3(1), .GSEL(1), .UGO(1), .IOHQ(1), .ACKQ(1), .RA_ADD1(1), .SQ_M10K(0), .PWSD(1), .CHEATS(1),
        .DMA_B16(1), .SS_Q(1), .SQ_T(1), .DMA_PCR(24), .A9_CWF(1), .MR_BLOCK(1), .A9_BW(0), .BOOT_SRAM(1), .OAM_SHARE(1), .A7_IO(1), .DMA_FAST(1), .DMA_RA(1), .DMA_B8(1), .DMA_PACE(95),
        .DMA_RAW(1), .DMA_VRP(7), .DMA_PACE_GX(34), .DMA_GX(3), .DMA_PW(1), .PO_WD(1), .DMA_IOF(5), .GX_REL(1), .DMA_PMM(36), .A7_FIRST(0), .DMA_UALL(1), .GBA_SLOT(1)
`ifndef NO_NM
        , .NM((NM >> 1) & 3)
`endif
`ifndef REF
        , .A7_CL(CL & 1)
`ifndef NO_BH
        , .A7_BH((CL >> 2) & 1)
`endif
`endif
        ) u_fab (.clk, .rst, .wramcnt(2'd3), .pb_busy(1'b0),
        .dm_req, .dm_we, .dm_cpu(1'b0), .dm_size32(1'b1), .dm_addr(dm_we ? dm_dst : dm_src), .dm_src, .dm_pair(1'b0), .dm_sfix(1'b0), .dm_unit(dmau && !dm_we), .dm_ln(2'd0), .dm_more(1'b0),
        .dm_dst, .dx_valid(), .dx_ready(1'b1), .dx_idle(1'b1), .dm_wdata, .dm_ack, .dm_rdata,
        .a9_req, .a9_we, .a9_addr, .a9_be(a9_be), .a9_tmr(4'd0), .a9_gx(1'b0), .a9_swp(1'b0), .a7_swp(swp), .a9_wdata, .a9_ack, .a9_pre(), .a9_rdata, .a9_n8, .a9_rvalid, .a9_wnext(),
        .a7_req(f_req), .a7_we(f_we), .a7_addr(f_addr), .a7_be(f_be), .a7_wdata(f_wdata), .a7_ack(f_ack), .a7_rdata(f_rdata),
`ifndef REF
        .a7_line(f_line), .a7_rvalid(f_rvalid),
`endif
        .sn_req, .sn_we, .sn_addr, .sn_wdata, .sn_ack, .sn_rdata,
        .mr_req(fm_req), .mr_we(fm_we), .mr_addr(fm_addr), .mr_be(fm_be), .mr_wdata(fm_wdata), .mr_ack(fm_ack), .mr_rvalid(fm_rvalid), .mr_rdata,
        .mr_n8(fm_n8), .mr_n16(fm_n16), .mr_w4(fm_w4), .mr_wnext(fm_wnext),
        .ss_mode(1'b0), .ss_win(NM != 0), .ch_win(NM != 0), .fx_req(fxr), .fx_we(fxw), .fx_addr(fxa), .fx_be(), .fx_wdata(), .fx_done(fxd), .fx_rdata({16'hF00D, fxa}),
        .boot_addr(), .boot_q(32'd0), .ram_wdata(), .io_cart_hit(), .io_cart_reg(), .io_req(io_rq), .io_pre(), .io_tmr(), .io_cpu(), .io_we(io_w), .io_be(io_b), .io_addr(io_a),
        .io_wdata(io_d), .io_ack(io_ak), .io_rdata(io_q | rsx), .gx_park(), .gxp_done(1'b0), .gxp_rdata(32'd0),
        .vr_req, .vr_wack, .vr_wpost, .vr_cpu, .vr_dma, .vr_we, .vr_addr, .vr_be, .vr_wdata, .vr_n8, .vr_rv, .vr_ack, .vr_rdata, .wf_vr(2'd0), .gx_on(1'b0), .io_rdlo(16'd0), .io_cr(),
        .gb_on(1'b0), .gb_own7(1'b0), .gb_req(), .gb_addr(), .gb_ack(1'b0), .gb_dv(1'b0), .gb_rom(1'b0), .gb_rdata(32'd0),
        .pal_cq(32'd0), .oam_cre(), .oam_cgnt(1'b1), .oam_cq(32'd0), .pal_we(), .oam_we(), .po_waddr(), .po_wdata(), .po_be(),
`ifndef NO_TWO
        .mon_two,
`endif
        .mon_we, .mon_master, .mon_cpu(), .mon_addr, .mon_be, .mon_wdata, .io_tmr_oh());
    nds_mr_arb #(.B_BLK(1), .A_N16(1), .FG(1)) u_arb (.clk, .rst, .a_req(fm_req), .a_we(fm_we), .a_addr(fm_addr), .a_be(fm_be), .a_wdata(fm_wdata), .a_ack(fm_ack),
        .a_rvalid(fm_rvalid), .a_n8(fm_n8), .a_n16(fm_n16), .a_w4(fm_w4), .a_wnext(fm_wnext), .b_req(1'b0), .b_we(1'b0), .b_addr(21'd0), .b_wdata(32'd0), .b_urg(1'b0), .b_n8(1'b0), .b_w4(1'b0),
        .b_ack(), .b_rvalid(), .b_wnext(), .mr_req, .mr_we, .mr_addr, .mr_be, .mr_wdata, .mr_ack, .mr_rvalid, .mr_n8, .mr_n16, .mr_w4, .mr_wnext);

    wire cke; wire [1:0] cclk; wire [21:16] c0a, c1a; wire [15:0] c0dq, c1dq; wire c0w, c1w, init;
    wire c0adv, c1adv, c0cre, c1cre, c0ce0, c0ce1, c1ce0, c1ce1, c0oe, c1oe, c0we, c1we, c0ub, c0lb, c1ub, c1lb;
    nds_psram #(.T_INIT(100), .CLOCK_MHZ(100.541946), .CWF(1), .B8(1), .BW(1), .BW_EARLY(1), .STREAM(31), .SBW(1), .SBW_LC(4), .SBW_EARLY(1), .B16(1)) ps (.clk_sys(clk), .clk_mem, .reset_sys(rst), .reset_mem(rst),
        .initialized(init), .s_req(mr_req), .s_we(mr_we), .s_addr({3'd0, mr_addr}), .s_wdata(mr_wdata), .s_be(mr_be), .s_ack(mr_ack), .s_rvalid(mr_rvalid), .s_rdata(mr_rdata),
        .s_n8(mr_n8), .s_n16(mr_n16), .s_w4(mr_w4), .s_wnext(mr_wnext), .s_cfg(1'b0), .s_sbw(1'b0), .s_done(), .s_mclk(), .s_to(), .chip_clk_en(cke),
        .cram0_a(c0a), .cram1_a(c1a), .cram0_dq(c0dq), .cram1_dq(c1dq), .cram0_wait(c0w), .cram1_wait(c1w), .cram0_adv_n(c0adv), .cram1_adv_n(c1adv), .cram0_cre(c0cre), .cram1_cre(c1cre),
        .cram0_ce0_n(c0ce0), .cram0_ce1_n(c0ce1), .cram1_ce0_n(c1ce0), .cram1_ce1_n(c1ce1), .cram0_oe_n(c0oe), .cram1_oe_n(c1oe), .cram0_we_n(c0we), .cram1_we_n(c1we),
        .cram0_ub_n(c0ub), .cram0_lb_n(c0lb), .cram1_ub_n(c1ub), .cram1_lb_n(c1lb));
    altddio_out #(.width(2)) ck (.datain_h({2{cke}}), .datain_l(2'b0), .outclock(clk_cram), .dataout(cclk), .aclr(1'b0), .aset(1'b0), .oe(1'b1), .outclocken(1'b1), .sclr(1'b0), .sset(1'b0));
    cram_model #(.NAME("m0"), .W_ADJ(1)) m0 (.sclk(clk_mem), .clk(cclk[0]), .a(c0a), .dq(c0dq), .wait_o(c0w), .adv_n(c0adv), .cre(c0cre), .ce0_n(c0ce0), .ce1_n(c0ce1), .oe_n(c0oe), .we_n(c0we), .ub_n(c0ub), .lb_n(c0lb));
    cram_model #(.NAME("m1"), .W_ADJ(1)) m1 (.sclk(clk_mem), .clk(cclk[1]), .a(c1a), .dq(c1dq), .wait_o(c1w), .adv_n(c1adv), .cre(c1cre), .ce0_n(c1ce0), .ce1_n(c1ce1), .oe_n(c1oe), .we_n(c1we), .ub_n(c1ub), .lb_n(c1lb));

    localparam int NW = 16384;
    logic [31:0] img [NW], wram [16384], cur [3*NW], old [3*NW];     // cur: main RAM, then VRAM's two banks
    bit own [3*NW]; int nl = 0, nvc = 0, vcnt = 0; initial void'($value$plusargs("vcnt=%d", vcnt));
    longint tw [3*NW], cyc = 0; longint twb [3*NW][4]; bit ownb [3*NW][4]; logic [7:0] oldb [3*NW][4]; int badb = 0;
    int unsigned hash = 0, nret = 0; bit poll = 0; longint cmax = 12000000; initial void'($value$plusargs("max=%d", cmax));
    string f_img, f_wram;
    int noise = 0, bad = 0, nf = 0, nw = 0, nraced = 0, n9 = 0, seed = 1, sn_t = 0, sn_max = 0;
    logic req_q = 0; logic [31:0] a_q = 0;
    initial begin
        void'($value$plusargs("img=%s", f_img)); void'($value$plusargs("wram=%s", f_wram)); void'($value$plusargs("noise=%d", noise)); void'($value$plusargs("seed=%d", seed));
        foreach (img[i]) img[i] = i < 8192 ? 32'hE1A00000 : 32'(i) * 32'h9E3779B1 ^ 32'h5A3C1E77;     // (code; data: no two words alike)
        foreach (wram[i]) wram[i] = 0;
        $readmemh(f_img, img); $readmemh(f_wram, wram);
        foreach (img[i]) begin m0.mem[i] = img[i][15:0]; m1.mem[i] = img[i][31:16]; end
        foreach (cur[i]) begin cur[i] = i >= 2*NW + 8192 ? ~img[i % NW] : img[i % NW]; old[i] = cur[i]; tw[i] = -100; own[i] = 0; for (int b = 0; b < 4; b++) begin twb[i][b] = -100; ownb[i][b] = 0; oldb[i][b] = 0; end end
        poll = $test$plusargs("poll");
        void'($urandom(seed));
        repeat (20) @(posedge clk); rst = 0; wait (init); repeat (20) @(posedge clk); run <= 1;
    end
    // the SPI unit's register as nds_spi has it: SPICNT's busy bit for 64 << baud ticks of 2 clocks, less +spe=N
    // the ARM7's interrupt registers as sys_irq has them (sources at random with +qirq=N: 1 in N clocks), and every load of them and of the SPI
    // word checked: the value of some clock between the ask it was answered for and its answer, and none from before the ARM7's own last store
    logic qme = 0; logic [31:0] qie = 0, qif = 0; logic [7:0] qdt = 0; logic [15:0] spw, qsd;
`ifdef RSPI                                     // the real SPI unit (its power manager answers), not the model below (+spe is the model's)
    nds_spi #(.TE((CL & 32) == 0 ? 0 : (QR & 2) != 0 ? -2 : 3), .RDZ(1)) u_spi (.clk, .rst, .tick(stk), .io_req(io_rq && spi_a), .io_we(io_w), .io_be(io_b), .io_wdata(io_d), .io_rdata(rsq), .now({qsd, spw}), .irq(), .pwr_off(), .bl_off(),
        .fw_req(rsf), .fw_addr(), .boot(1'b0), .fw_half(1'b0), .fw_ack(rsf), .fw_rdata(32'h5A5A1234), .fw_we(), .fw_wd(), .fw_be(), .line(1'b0), .blow(1'b0), .pen(1'b0), .tx(8'd0), .ty(8'd0), .kx(14'd0), .ky(14'd0), .ox(14'd0), .oy(14'd0), .pen_down());
    logic [31:0] rsq; wire rsf;
`else
    assign spw = {spc[15:8], sbz, spc[6:0]}, qsd = {8'd0, sbz || !spc[15] ? 8'd0 : qdt};
`endif
    wire qi_a = !io_rq ? 1'b0 : io_a[15:5] == 11'h010 && (io_a[4:2] == 3'd2 || io_a[4:2] == 3'd4 || io_a[4:2] == 3'd5); int qirq = 0; initial void'($value$plusargs("qirq=%d", qirq));
    always @(posedge clk) begin automatic logic [31:0] src = qirq != 0 && $urandom_range(qirq - 1) == 0 ? 32'd1 << $urandom_range(31) : 32'd0, bm = {{8{io_b[3]}}, {8{io_b[2]}}, {8{io_b[1]}}, {8{io_b[0]}}};
        if (io_rq && io_w && qi_a && io_a[4:2] == 3'd2 && io_b[0]) qme <= io_d[0];
        if (io_rq && io_w && qi_a && io_a[4:2] == 3'd4) qie <= qie & ~bm | io_d & bm;
        qif <= (io_rq && io_w && qi_a && io_a[4:2] == 3'd5 ? qif & ~(io_d & bm) : qif) | src;
    end
    int spe = (CL & 32) == 0 ? 0 : (QR & 2) != 0 ? -2 : 3; initial void'($value$plusargs("spe=%d", spe));
    logic [3:0] io_b; logic [23:2] io_a; logic [31:0] io_d, io_q = 0; logic [15:0] spc = 0; logic sbz = 0, stk = 0; logic [8:0] stm = 0; wire spi_a = io_a[15:2] == 14'h070;
    always @(posedge clk) begin stk <= !stk; io_q <= '0;
`ifndef RSPI
        if (io_rq && !io_w && spi_a) io_q <= {qsd, spw};
`endif
        if (io_rq && !io_w && qi_a) io_q <= io_a[4] ? (io_a[2] ? qif : qie) : {31'd0, qme};
        if (io_rq && io_w && spi_a && io_b[2] && !sbz) qdt <= io_d[23:16] ^ 8'h5A;
        if (io_rq && io_w && spi_a && io_b[0]) spc <= io_d[15:0] & 16'hCF03;
        if (io_rq && io_w && spi_a && io_b[2] && !sbz) begin sbz <= 1; stm <= 9'((64 << spc[1:0]) - 1 - spe); end
        else if (sbz && stk) begin if (stm == 0) sbz <= 0; else stm <= stm - 9'd1; end
    end
    logic io_rq, io_w, io_ak = 0, io_h = 0; longint tsw = -100;
    always @(posedge clk) begin
        io_ak <= io_rq && (!io_w || spi_a || qi_a);     // (nds_io: the clock after)
        if (io_rq && io_w && !spi_a && !qi_a) io_h <= 1'b1;
        if (io_h && !vwb && fa.size() == 0 && !vm_req) begin io_h <= 1'b0; io_ak <= 1'b1; vsel <= !vsel; nvc <= nvc + 1; end
    end
    // the fabric's own SRAM accesses (the kept copy of I/O stores): done after 5 clocks
    logic fxr, fxw, fxd = 0; logic [17:2] fxa; int fxn = 0; always @(posedge clk) begin fxd <= fxr && !fxd && fxn == 4; fxn <= fxr && !fxd ? fxn + 1 : 0; end
`ifdef RSPI
    wire [31:0] rsx = rsq;
`else
    wire [31:0] rsx = 32'd0;
`endif
    int qpn = 0, qln = 0, qbad = 0, qdir = 0; logic qac = 0; logic [31:0] qs [$];
    wire qd_a = d_addr[31:5] == 27'h200010 && (d_addr[4:2] == 3'd2 || d_addr[4:2] == 3'd4 || d_addr[4:2] == 3'd5), qd_s = d_addr[31:2] == 30'h0100_0070;
    wire [31:0] qnow = qd_s ? {qsd, spw} : d_addr[4] ? (d_addr[2] ? qif : qie) : {31'd0, qme};
    always @(posedge clk) if (!rst) begin automatic logic hit = 0; automatic logic [31:0] bm = {{8{d_be[3]}}, {8{d_be[2]}}, {8{d_be[1]}}, {8{d_be[0]}}};
        qpn <= qpn + int'(d_ok && d_we && d_addr[31:24] == 8'h04) - int'(io_rq && io_w && u_fab.cpu);
        if (d_ok && qac) begin
            foreach (qs[i]) if (((qs[i] ^ d_rdata) & bm) == 0) hit = 1;
            qln <= qln + 1; qac <= 0; if (p7.da_r == 2'd3) qdir <= qdir + 1;
            if (!hit) begin qbad <= qbad + 1; if (qbad < 5) $display("WRONG register load at %0d: %h be %b got %h, now %h, %0d clocks without a store on its way", cyc, d_addr, d_be, d_rdata, qnow, qs.size()); end
            qs.delete();
        end else if (d_req && !d_we && (qd_a || qd_s) || qac) begin qac <= 1; if (qpn == 0) qs.push_back(qnow); end
    end
    final $display("REGISTERS %0d loads, %0d direct, wrong %0d", qln, qdir, qbad);
    // WRAM (+xw=N: an access waits 0 to N clocks), and what the ARM7 stored there: every load is compared
    int xw = 0, xc = 0; initial void'($value$plusargs("xw=%d", xw)); logic [31:0] wm [16384]; int nwl = 0, wbad = 0, nco = 0;
    initial begin #2; foreach (wm[i]) wm[i] = wram[i]; end
    always @(posedge clk) begin
        x_done <= 1'b0;
        if (x_req && !x_done && !rst) begin
            if (xc != 0) xc <= xc - 1;
            else begin
                x_done <= 1'b1; xc <= xw == 0 ? 0 : $urandom_range(xw); x_rdata <= wram[x_addr[15:2]];
                if (x_we) for (int b = 0; b < 4; b++) if (x_be[b]) wram[x_addr[15:2]][8*b +: 8] <= x_wdata[8*b +: 8];
            end
        end
        if (!rst && p7.su_v) for (int b = 0; b < 4; b++) if (p7.su_be[b]) wm[p7.da_xa[15:2]][8*b +: 8] <= p7.su_d[8*b +: 8];
        if (!rst && p7.g_sb.push && p7.sb_go && {p7.g_sb.pe, p7.g_sb.pw} == p7.g_sb.g_be.wa) begin nco <= nco + 1; if (nco < 6) $display("COLL at %0d: %h be %b, waiting marks %b", cyc, p7.da_xa, p7.su_be, {p7.g_sb.g_be.u_lw.mem[p7.g_sb.g_be.wa][3][8], p7.g_sb.g_be.u_lw.mem[p7.g_sb.g_be.wa][2][8], p7.g_sb.g_be.u_lw.mem[p7.g_sb.g_be.wa][1][8], p7.g_sb.g_be.u_lw.mem[p7.g_sb.g_be.wa][0][8]}); end
        if (!rst && d_ok && d_addr[31:24] == 8'h03) begin
            if (!d_we) begin
                nwl <= nwl + 1;
                for (int b = 0; b < 4; b++) if (d_be[b] && d_rdata[8*b +: 8] !== wm[d_addr[15:2]][8*b +: 8]) begin
                    wbad <= wbad + 1; if (wbad < 5) $display("WRONG private byte at %0d: load %h be %b got %h, stored %h", cyc, d_addr, d_be, d_rdata, wm[d_addr[15:2]]); end
            end
        end
    end
    int lost = 0, fin = 0;
    final begin
        foreach (wm[i]) if (wm[i] !== wram[i] && !(|p7.g_sb.dy)) begin lost++; if (lost < 4) $display("LOST in private memory: %h holds %h, stored %h", 32'h03800000 + 4 * i, wram[i], wm[i]); end
        $display("PRIVATE loads %0d wrong %0d, stores into the word being sent %0d, words lost %0d%s", nwl, wbad, nco, lost, |p7.g_sb.dy || p7.su_v || p7.xs_busy ? " (NOT DRAINED)" : "");
    end
    // VRAM: nds_vram with the card's settings, bank C at the ARM7's 0x06000000 with the same image; the SDRAM port and the write
    // FIFO behind it as in sim/ds/dma_engine/tb.sv
    logic vm_req, vm_we, vm_blk, vm_ack = 0, vm_rvalid = 0; logic [20:2] vm_addr; logic [3:0] vm_be; logic [31:0] vm_wdata, vm_rdata = 0;
    logic cw_valid, cw_ack, cw_drained = 1; logic [23:0] cw_addr; logic [31:0] cw_data; logic [1:0] cw_he; logic [8:0] cw_fill = 0, cw_pcnt = 0;
    nds_vram #(.VR_CBLK(1), .VR_RUP(1), .VR_GSPL(0), .VR_PFR(1), .VR_EP(0), .WQ_FE(1), .CAP_CHAIN(1), .VR_POST(1), .VR_RDB(1), .VR_PASS(1), .VR_WB(1), .VR_WBQ(16), .VR_HITB(1), .VR_HPAIR(1), .VR_CWF(1),
        .VR_YIELD(1), .VR_PDRAIN(1), .PDW(9), .VR_PF(1), .VR_PFS(1), .VR_PH(1), .RB_M10K(1), .VR_RFIX(3), .VR_BF(4)) u_vram (.clk, .rst, .vramcnt(vsel ? 72'h82000000 : 72'h820000),
        .c_req(vr_req), .c_cpu(vr_cpu), .c_dma(vr_dma), .c_we(vr_we), .c_addr(vr_addr), .c_be(vr_be), .c_wdata(vr_wdata), .c_n8(vr_n8), .c_rv(vr_rv), .c_ack(vr_ack), .c_wack(vr_wack), .c_rdata(vr_rdata),
        .g_req(1'b0), .g_blk('0), .g_half(1'b0), .g_word(2'd0), .g_a(1'b0), .g_b(1'b0), .g_ablk('0), .g_bblk('0), .g_ack(), .g_rvalid(), .g_rdata(),
        .cap_we(1'b0), .cap_addr(18'd0), .cap_data(16'd0), .cap_ready(), .cw_valid, .cw_addr, .cw_data, .cw_he, .cw_ack, .cw_drained, .cw_fill, .cw_pcnt,
        .sv_req(1'b0), .sv_we(1'b0), .sv_addr(19'd0), .sv_be(4'd0), .sv_wdata(32'd0), .sv_ack(), .sv_rdata(),
        .vm_req, .vm_we, .vm_blk, .vm_half(), .vm_tex(), .vm_addr, .vm_be, .vm_wdata, .vm_ack, .vm_rvalid, .vm_rdata, .vramstat(), .wb_busy(vwb), .vis_v(), .vis_cpu(), .vis_addr());
    // bank C, and with +vcnt bank D (its data other than C's) in its place by turns: a write to VRAMCNT, done once nothing is posted
    logic vwb, vsel = 0; logic [31:0] vmem [1 << 18]; initial begin #1000; foreach (img[i]) begin vmem[i + 65536] = img[i]; vmem[i + 98304] = i < 8192 ? img[i] : ~img[i]; end end
    integer vq_a[$], vq_n[$], v_cur = -1, v_left = 0, v_dly = 0, v_ph = 0, v_ackt = -1, fa[$], fage[$], f_gap = 0, f_empty_t = 0, wpush = 0, wpop = 0, popq[$];
    logic [31:0] fd[$]; logic [1:0] fh[$];
    assign cw_ack = cw_valid && fa.size() < 257;
    always @(posedge clk) begin
        vm_ack <= 1'b0; vm_rvalid <= 1'b0;
        if (!rst) begin
            if (vm_req && !vm_ack && v_ackt < 0) v_ackt = 0;
            if (v_ackt >= 0) begin
                v_ackt++;
                if (v_ackt == 2) begin
                    vm_ack <= 1'b1; v_ackt = -1;
                    if (vm_we) begin for (int b = 0; b < 4; b++) if (vm_be[b]) vmem[vm_addr[19:2]][b*8 +: 8] = vm_wdata[b*8 +: 8]; end
                    else begin vq_a.push_back(int'(vm_addr)); vq_n.push_back(vm_blk ? 8 : 1); end
                end
            end
            if (v_cur < 0 && vq_a.size() != 0) begin v_cur = vq_a.pop_front(); v_left = vq_n.pop_front(); v_dly = 14; v_ph = 0; end
            if (v_cur >= 0) begin
                if (v_dly != 0) v_dly--;
                else begin
                    vm_rvalid <= 1'b1; vm_rdata <= vmem[v_cur]; v_cur++; v_left--; v_dly = v_ph == 2 ? 1 : 0; v_ph = (v_ph + 1) % 3;
                    if (v_left == 0) v_cur = -1;
                end
            end
            for (int i = 0; i < fage.size(); i++) fage[i]++;
            if (cw_valid && cw_ack) begin wpush++; fa.push_back(int'(cw_addr)); fd.push_back(cw_data); fh.push_back(cw_he); fage.push_back(0); end
            if (f_gap != 0) f_gap--;
            else if (v_cur < 0 && vq_a.size() == 0 && v_ackt < 0 && fa.size() != 0 && fage[0] >= 8) begin
                integer a; logic [31:0] d; logic [1:0] h;
                a = fa.pop_front(); d = fd.pop_front(); h = fh.pop_front(); void'(fage.pop_front()); wpop++;
                if (h[0]) vmem[a][15:0] = d[15:0]; if (h[1]) vmem[a][31:16] = d[31:16];
                f_gap = 1;
            end
            if (fa.size() != 0) f_empty_t = 0; else if (f_empty_t < 3) f_empty_t++;
            popq.push_back(wpop); if (popq.size() > 4) void'(popq.pop_front());
            cw_pcnt <= 9'(popq[0]); cw_fill <= 9'(wpush - popq[0]); cw_drained <= fa.size() == 0 && f_empty_t >= 2;
        end
    end
    // the ARM7's fetches against the memory
    wire [15:0] w_q = {a_q[26] && vsel, a_q[26] && !vsel, a_q[15:2]}, w_m = {mon_addr[26] && vsel, mon_addr[26] && !vsel, mon_addr[15:2]}, w_d = {d_addr[26] && vsel, d_addr[26] && !vsel, d_addr[15:2]};
    wire [31:0] wd = cur[w_d], bm = {{8{d_be[3]}}, {8{d_be[2]}}, {8{d_be[1]}}, {8{d_be[0]}}};
    wire [31:0] want = cur[w_q];
    wire        two = u_fab.sd_mon && u_fab.done && u_fab.we; int n2v = 0, n2io = 0;
    wire [15:0] w_2 = {u_fab.addr[26] && vsel, u_fab.addr[26] && !vsel, u_fab.addr[15:2]};
    always @(posedge clk) begin
        if (io_h && !vwb && fa.size() == 0 && !vm_req) tsw <= cyc + 1000;
        cyc <= cyc + 1; req_q <= i_req; if (i_req) a_q <= i_addr;
        if (ret) begin hash <= (hash ^ pc) * 32'h01000193; nret <= nret + 1; end
        if (two && u_fab.addr == 32'h04000240) begin tsw <= cyc; n2io <= n2io + 1; end
        if (two && u_fab.addr[31:24] == 8'h06) begin     // (the write that ends beside a sound write: mon_* shows only the sound's)
            old[w_2] <= cur[w_2]; tw[w_2] <= cyc; own[w_2] <= u_fab.mst == 2'd2; n2v <= n2v + 1; nw <= nw + 1;
            for (int b = 0; b < 4; b++) if (u_fab.be[b]) cur[w_2][8*b +: 8] <= u_fab.wdata[8*b +: 8];
        end
        if (two && u_fab.addr[31:24] == 8'h02) begin bad <= bad + 1; $display("WRONG a main RAM write beside a sound write"); end
        if (mon_we && mon_addr == 32'h04000240) tsw <= cyc;       // (the old bank's words until VRAMCNT's write is done, and 3 clocks)
        if (mon_we && (mon_addr[31:24] == 8'h02 || mon_addr[31:24] == 8'h06)) begin
            old[w_m] <= cur[w_m]; tw[w_m] <= cyc; own[w_m] <= mon_master == 2'd2; nw <= nw + 1;
            for (int b = 0; b < 4; b++) if (mon_be[b]) begin cur[w_m][8*b +: 8] <= mon_wdata[8*b +: 8]; twb[w_m][b] <= cyc; ownb[w_m][b] <= mon_master == 2'd2; oldb[w_m][b] <= cur[w_m][8*b +: 8]; end
        end
        if (!rst && req_q && i_ok && (a_q[31:24] == 8'h02 || a_q[31:24] == 8'h06)) begin
            nf <= nf + 1;
            if (i_rdata !== want) begin
                if (i_rdata === old[w_q] && cyc - tw[w_q] <= 3 && !own[w_q] || a_q[26] && cyc - tsw <= 3) nraced <= nraced + 1;
                else begin bad <= bad + 1; if (bad < 5) $display("WRONG at %0d: fetch %h got %h, memory %h (before %h), written %0d clocks ago", cyc, a_q, i_rdata, want, old[w_q], cyc - tw[w_q]); end
            end
        end
        // the ARM7's loads: another master's write may be missed for 3 clocks, its own never
        if (!rst && d_ok && !d_we && (d_addr[31:24] == 8'h02 || d_addr[31:24] == 8'h06)) begin
            nl <= nl + 1;
            if (share != 0) begin
                for (int b = 0; b < 4; b++) if (d_be[b] && d_rdata[8*b +: 8] !== wd[8*b +: 8] && !(d_rdata[8*b +: 8] === oldb[w_d][b] && cyc - twb[w_d][b] <= 3 && !ownb[w_d][b])) begin
                    bad <= bad + 1; badb <= badb + 1;
                    if (badb < 6) $display("WRONG byte at %0d: load %h be %b got %h, memory %h, byte %0d before %h, written %0d clocks ago by the %s", cyc, d_addr, d_be, d_rdata, wd, b, oldb[w_d][b], cyc - twb[w_d][b], ownb[w_d][b] ? "ARM7" : "ARM9");
                end
            end else if (((d_rdata ^ wd) & bm) != 0) begin
                if (((d_rdata ^ old[w_d]) & bm) == 0 && cyc - tw[w_d] <= 3 && !own[w_d] || d_addr[26] && cyc - tsw <= 3) nraced <= nraced + 1;
                else begin bad <= bad + 1; if (bad < 5) $display("WRONG at %0d: load %h got %h, memory %h (before %h), written %0d clocks ago", cyc, d_addr, d_rdata, wd, old[w_d], cyc - tw[w_d]); end
            end
        end
        if (d_req && d_we && d_addr[31:9] == 23'h01C078) $display("MARK %0d %0d", d_addr[8:2], cyc);
        if (fin == 0 && (d_req && d_we && d_addr == 32'h0380FF00 || cyc > cmax)) begin
            $display("END cyc %0d VRAMCNT %0d loads %0d fetches %0d writes %0d raced %0d blocks %0d sound wait %0d chips' errors %0d instructions %0d ARM9 %0d waits %0d mean/100 %0d longest two in a clock %0d VRAM %0d VRAMCNT HASH %h WRONG %0d%s", cyc, nvc, nl, nf, nw, nraced, n9, sn_max, m0.errors + m1.errors, nret, w9n, int'(w9s * 100 / (w9n + 1)), w9m, n2v, n2io, hash, bad, cyc > cmax ? " TIMEOUT" : "");
            fin <= 1; end
        if (fin != 0) begin fin <= fin + 1; if (fin == 200) $finish;
        end
    end
`ifndef REF
`endif
    int l9 = 0, lg = 40; bit line9 = 0; int lgf = -1; initial begin line9 = $test$plusargs("line9"); void'($value$plusargs("lg=%d", lgf)); end   // (+lg=N: always N clocks between two)
    // every store of the ARM7 to main RAM and VRAM arrives, once, in order, with its data
    logic [61:0] sqa [$], sqm [$]; logic sv = 0; logic [61:0] sd = 0; int nst = 0, stb = 0;
    function automatic logic [31:0] bmsk(input logic [3:0] b); return {{8{b[3]}}, {8{b[2]}}, {8{b[1]}}, {8{b[0]}}}; endfunction
    always @(posedge clk) begin
        sv <= d_req && d_we && d_addr[27:26] <= 2'd1 && d_addr[25:24] == 2'b10; sd <= {d_addr[27:2], d_be, d_wdata & bmsk(d_be)};
        if (sv && d_ok) sqa.push_back(sd);
        if (mon_we && mon_master == 2'd2 && mon_addr[25:24] == 2'b10) sqm.push_back({mon_addr[27:2], mon_be, mon_wdata & bmsk(mon_be)});
        if (two && u_fab.mst == 2'd2 && u_fab.addr[25:24] == 2'b10) sqm.push_back({u_fab.addr[27:2], u_fab.be, u_fab.wdata & bmsk(u_fab.be)});     // (beside a sound write)
        while (sqa.size() != 0 && sqm.size() != 0) begin
            nst <= nst + 1; if (sqa[0] !== sqm[0]) begin stb <= stb + 1; if (stb < 3) $display("WRONG at %0d: the ARM7's store %h arrived as %h", cyc, sqa[0], sqm[0]); end
            void'(sqa.pop_front()); void'(sqm.pop_front());
        end
        if (sqa.size() > 6 || sqm.size() > 6) begin $display("WRONG at %0d: %0d stores of the ARM7 did not arrive, %0d more came", cyc, sqa.size(), sqm.size()); $finish; end
    end
    // where the ARM7 has nothing (NM; 0: only counted): loads and fetches give 0, stores never reach the SRAM behind the fabric; beside them the boot
    // ROM's and the cheats' windows still give the SRAM's word
    function automatic logic none7(input logic [31:0] a); return a[31:28] != 0 ? NM[0] : NM[2] && a[31:24] == 0 && (a[23:0] >= 24'h4000 && a[23:0] < 24'h8000 || a[23:0] >= 24'h10000 && a[23:0] < 24'h18000 || a[23:0] >= 24'h1C000); endfunction
    int nn = 0, nnf = 0, nnb = 0, nsr = 0, nmir = 0;
    always @(posedge clk) if (!rst) begin
        if (d_ok && !d_we && (d_addr[31:28] != 0 || d_addr[31:24] == 0 && d_addr[31:14] != 0)) begin
            if (none7(d_addr)) begin nn <= nn + 1; if ((d_rdata & bm) != 0) begin nnb <= nnb + 1; if (nnb < 5) $display("WRONG at %0d: load %h be %b got %h where nothing is", cyc, d_addr, d_be, d_rdata); end end
            else if (d_addr[31:28] == 0 && NM != 0) begin nsr <= nsr + 1; if (((d_rdata >> 16 ^ 32'hF00D) & bm >> 16) != 0) begin nnb <= nnb + 1; if (nnb < 5) $display("WRONG at %0d: load %h be %b got %h, not the SRAM's word", cyc, d_addr, d_be, d_rdata); end end
            else if ((d_rdata & bm) != 0) nmir <= nmir + 1;
        end
        if (req_q && i_ok && none7(a_q)) begin nnf <= nnf + 1; if (i_rdata !== 32'd0) begin nnb <= nnb + 1; if (nnb < 5) $display("WRONG at %0d: fetch %h got %h where nothing is", cyc, a_q, i_rdata); end end
        if (fxr && fxd && fxw && u_fab.cpu && none7(u_fab.addr) && !u_fab.sq_on) begin nnb <= nnb + 1; $display("WRONG at %0d: a store to %h reached the SRAM", cyc, u_fab.addr); end
        if (NM[1] && a9_req && a9_ack && !a9_we && a9_addr[31]) begin nn <= nn + 1;
            if (a9_addr[31:16] == 16'hFFFF ? a9_rdata[31:16] !== 16'hF00D : a9_rdata !== 32'd0) begin nnb <= nnb + 1; if (nnb < 5) $display("WRONG at %0d: the ARM9 reads %h: %h", cyc, a9_addr, a9_rdata); end end
    end
    final $display("NOTHING there: loads %0d fetches %0d, boot and cheat words %0d, mirrored words %0d, WRONG %0d", nn, nnf, nsr, nmir, nnb);
    int h9m = 0, h9k = 0, h9s = 0;      // nds_fabric h9: its longest time, its times
    always @(posedge clk) begin h9k <= u_fab.h9 ? h9k + 1 : 0; if (h9k > h9m) h9m <= h9k; if (u_fab.h9 && h9k == 0) h9s <= h9s + 1; end
    final if (line9) $display("H9 %0d times, longest %0d", h9s, h9m);
    final $display("STORES %0d compared, %0d wrong, %0d open", nst, stb, sqa.size() + sqm.size());
    // the ARM9 and the sound engine
    // +share=N: of 256 clocks without a request of the ARM9, N start a store of a byte, halfword or word to the ARM7's data, near its last access to main RAM
    int k9 = 0, share = 0; logic [31:0] ra; int near; logic [31:0] dl = 32'h02008000;
    initial void'($value$plusargs("share=%d", share));
    always @(posedge clk) if (d_req && d_addr[31:24] == 8'h02 && d_addr[15]) dl <= d_addr;
    int w9 = 0, w9m = 0; longint w9s = 0; int w9n = 0;      // the ARM9's waits for the fabric
    always @(posedge clk) begin if (a9_req) begin w9 <= w9 + 1; if (w9 > w9m) w9m <= w9; w9s <= w9s + 1; if (w9 == 2000) $display("WRONG at %0d: the ARM9 waits for good", cyc); end else w9 <= 0; if (a9_ack) w9n <= w9n + 1; end
    int pg = 24; initial void'($value$plusargs("pg=%d", pg));                    // (+pg=N: of its own, between two times)
    int pi = 0; bit pollio = 0; initial pollio = $test$plusargs("pollio");
    always @(posedge clk) if (run && a9_ack && !a9_req) begin $display("WRONG at %0d: an answer the ARM9 did not ask for", cyc); $finish; end
    // +wild=4: the ARM9 reads the BIOS's 64 KiB and the 2 GiB below them (NM), and main RAM between
    // +wild=1: the ARM9 reads 0x?2000040 (nothing is there), then a main RAM line, compared; +wild=3: stores to 0x?7000000, OAM and main RAM; +wild=2: a byte to main RAM, that read, a word to
    // VRAM, then the main RAM word at the VRAM store's low address bits, compared. 0 to 15 clocks between two (nds_fabric em: FAB_EMA_MUT)
    int wild = 0, ws = 0, wp = 0, wg = 0, wn = 0; initial void'($value$plusargs("wild=%d", wild));
    logic [3:0] wt = 4'd1; final if (wild != 0) $display("WILD %0d rounds, %0d wrong", wn, bad);
    always @(posedge clk) if (run && wild != 0) begin
        if (a9_req) begin
            if (a9_n8 ? a9_rvalid : a9_ack) begin
                if (a9_n8) k9 <= k9 + 1;
                if (!a9_we && a9_addr[31:24] == 8'h02 && a9_rdata !== cur[{a9_addr[15:5], 3'(a9_addr[4:2] + 3'(k9))}]) begin
                    bad <= bad + 1; if (bad < 5) $display("WRONG at %0d: the ARM9 reads %h word %0d: %h, stored %h", cyc, a9_addr, k9, a9_rdata, cur[{a9_addr[15:5], 3'(a9_addr[4:2] + 3'(k9))}]); end
                if (!a9_n8 || k9 == 7) begin a9_req <= 1'b0; wp <= 0; wg <= $urandom_range(15); ws <= ws == (wild == 1 ? 1 : 3) ? 0 : ws + 1; if (ws == 0) wn <= wn + 1; end
            end
        end else if (wp < wg) wp <= wp + 1;
        else begin
            a9_req <= 1'b1; a9_we <= 1'b0; a9_n8 <= 1'b0; a9_be <= 4'hF; k9 <= 0; a9_wdata <= $urandom;
            case (wild == 4 ? 12 + ws % 2 : wild == 1 ? ws + 4 : wild == 3 ? ws + 8 : ws)
                12: a9_addr <= $urandom_range(3) == 0 ? {16'hFFFF, 16'($urandom) & 16'hFFFC} : $urandom_range(3) == 0 ? {1'b1, ~(15'd1 << $urandom_range(14)), 16'($urandom) & 16'hFFFC} : {1'b1, 31'($urandom) & 31'h7FFFFFFC};
                13: a9_addr <= 32'h02005840;
                8: begin wt <= wt == 4'd15 ? 4'd1 : wt + 4'd1; a9_we <= 1'b1; a9_addr <= {wt, 28'h7000040}; end
                9: begin a9_we <= 1'b1; a9_addr <= 32'h07000040; end
                10: begin a9_we <= 1'b1; a9_addr <= 32'h02005000; end
                11: a9_addr <= 32'h02005000;
                0: begin a9_we <= 1'b1; a9_be <= 4'h1; a9_addr <= 32'h02005000 + 32'($urandom_range(63) << 2); end
                1, 4: begin wt <= wt == 4'd15 ? 4'd1 : wt + 4'd1; a9_addr <= {wt, 28'h2005840}; end
                2: begin a9_we <= 1'b1; a9_addr <= 32'h06005A00; end
                3: a9_addr <= 32'h02005A00;
                default: begin a9_n8 <= 1'b1; a9_addr <= 32'h02005840 + 32'($urandom_range(7) << 5); end
            endcase
        end
    end else if (run && pollio) begin
        if (a9_req) begin if (a9_ack) begin a9_req <= 1'b0; end end
        else if (pi % 100 < (pi / 100 == 0 ? pg : 5)) pi <= pi + 1;
        else begin a9_req <= 1'b1; a9_we <= 1'b0; a9_be <= 4'hF; a9_n8 <= 1'b0; a9_addr <= 32'h04000100; pi <= pi / 100 == 2 ? 0 : (pi / 100 + 1) * 100; end
    end else if (run && line9) begin          // +line9: the ARM9 stores a whole line (8 words), reads a timer, and again
        if (a9_req) begin if (a9_ack) begin a9_req <= 1'b0; l9 <= l9 == 8 ? 0 : l9 + 1; end end
        else if (l9 != 0 || pi >= lg) begin pi <= 0; lg <= lgf >= 0 ? lgf : $urandom_range(80); a9_req <= 1'b1; a9_we <= l9 != 8; a9_be <= 4'hF; a9_n8 <= 1'b0; a9_wdata <= $urandom; a9_addr <= l9 == 8 ? 32'h04000100 : 32'h02006000 + 32'(4 * l9); end
        else pi <= pi + 1;
    end else if (run && poll) begin
        if (!a9_req) begin a9_req <= 1'b1; a9_addr <= 32'h02004F00; end else if (a9_ack) a9_req <= 1'b0;
    end else if (run && noise != 0) begin
        if (!a9_req) begin
            a9_be <= 4'hF;
            if ($urandom_range(255) < share) begin
                a9_req <= 1'b1; a9_we <= 1'b1; a9_n8 <= 1'b0; k9 <= 0; a9_wdata <= $urandom; a9_addr <= {dl[31:2], 2'b00} ^ ($urandom_range(3) == 0 ? 32'($urandom_range(7)) << 2 : 32'd0);
                case ($urandom_range(6)) 0: a9_be <= 4'h1; 1: a9_be <= 4'h2; 2: a9_be <= 4'h4; 3: a9_be <= 4'h8; 4: a9_be <= 4'h3; 5: a9_be <= 4'hC; default: ; endcase
            end else if ($urandom_range(255) < noise) begin
                // near the ARM7's own fetch half of the time
                near = $urandom_range(1) ? int'(i_addr[15:2]) + $urandom_range(12) - 4 : $urandom_range(2047);
                ra = 32'h02000000 + ((near & 2047) << 2);
                if ($urandom_range(2) == 0) ra = 32'h02008000 + ($urandom_range(79) << 2);           // the ARM7's data
                if ($urandom_range(1) == 0) ra[22] = 1'b1;                                          // through a mirror
                a9_addr <= ra; a9_req <= 1'b1; a9_n8 <= 1'b0; a9_we <= 1'b0; k9 <= 0;
                if (cur[ra[15:2]][31:12] == 20'hE3A07 && i_addr[31:24] == 8'h02) begin a9_we <= 1'b1; a9_wdata <= {20'hE3A07, 12'($urandom_range(4095))}; end
                else if (ra[15] && $urandom_range(1) == 0) begin a9_we <= 1'b1; a9_wdata <= $urandom; end
                else if (vcnt != 0 && $urandom_range(vcnt) == 0) begin a9_we <= 1'b1; a9_wdata <= 0; a9_addr <= 32'h04000240; end
                else if ($urandom_range(3) == 0) begin a9_n8 <= 1'b1; n9 <= n9 + 1; end
            end
        end else if (a9_n8 ? a9_rvalid : a9_ack) begin
            if (a9_n8) begin
                k9 <= k9 + 1;
                if (a9_rdata !== cur[{a9_addr[15:5], 3'(a9_addr[4:2] + 3'(k9))}]) begin bad <= bad + 1; if (bad < 5) $display("WRONG ARM9 block word %0d of %h: %h", k9, a9_addr, a9_rdata); end
            end
            if (!a9_n8 || k9 == 7) a9_req <= 1'b0;
        end else if (a9_rvalid) begin bad <= bad + 1; if (bad < 5) $display("WRONG a stray word for the ARM9"); end
`ifndef SOUND
        if (!sn_req) begin sn_t <= 0; if ($urandom_range(255) < (snv && u_fab.st == u_fab.S_WAIT ? 128 : noise / 4)) begin
            sn_req <= 1'b1; sn_we <= 1'b0; sn_addr <= 32'h02000000 + ($urandom_range(2047) << 2);
            if (snw != 0 && $urandom_range(snw - 1) == 0) begin sn_we <= 1'b1; sn_wdata <= $urandom; sn_addr <= 32'h02008000 + ($urandom_range(79) << 2); end end end
        else begin
            sn_t <= sn_t + 1;
            if (sn_ack) begin
                sn_req <= 1'b0; if (sn_t > sn_max) sn_max <= sn_t;
                if (!sn_we && sn_rdata !== cur[sn_addr[15:2]] && cyc - tw[sn_addr[15:2]] > 3) begin bad <= bad + 1; if (bad < 5) $display("WRONG sound word"); end
            end
        end
`endif
    end
`ifdef SOUND
    // the sound engine itself (nds_top's wiring): +sper=P the sample period in timer ticks of 16.76 MHz, +sch=N channels of PCM16, +slen=W words in a loop,
    // +scap both captures. GAP: how long nds_fabric's pc_gap and sn_h stayed
    int sper = 16, sch = 16, slen = 256, sfet = 0, swd = 0, slate = 0, gk = 0, gm = 0, hk = 0, hm = 0, gc = 0; bit scap = 0;
    initial begin void'($value$plusargs("sper=%d", sper)); void'($value$plusargs("sch=%d", sch)); void'($value$plusargs("slen=%d", slen)); scap = $test$plusargs("scap"); end
    logic s_req = 0, s_ack, m_req, m_we, m_pend = 0, late; logic [1:0] s_sz = 2; logic [8:0] s_a = 0; logic [31:0] s_d = 0, m_wd; logic [24:0] m_a; logic [10:0] sdiv = 0;
    always @(posedge clk) sdiv <= sdiv + 11'd1;
    sound #(.TM(63), .BUSY_RAM(1), .CAPTURE(1), .CAP_DS(1), .HOLD_DS(1), .PAN_W0(1)) snd (.clk, .ce(1'b1), .rst, .tick(sdiv == 0), .power(1'b1), .reg_req(s_req), .reg_we(1'b1), .reg_size(s_sz), .reg_addr(s_a), .reg_wdata(s_d),
        .reg_ack(s_ack), .reg_rdata(), .mem_req(m_req), .mem_we(m_we), .mem_addr(m_a), .mem_wdata(m_wd), .mem_ack(m_pend && sn_ack), .mem_rvalid(m_pend && sn_ack && !m_we), .mem_rdata(sn_rdata),
        .out_valid(), .out_pre(), .out_l(), .out_r(), .dac_l(), .dac_r(), .overrun(), .late(late));
    always @(posedge clk) if (rst) m_pend <= 0; else if (m_pend && sn_ack) m_pend <= 0; else if (m_req && !m_pend) begin m_pend <= 1; sn_addr <= {5'd0, m_a, 2'b00}; end
    assign sn_req = m_pend; assign sn_we = m_we; assign sn_wdata = m_wd;
    task automatic sw(input logic [8:0] a, input logic [31:0] d, input logic [1:0] z); @(posedge clk); s_req <= 1; s_a <= a; s_d <= d; s_sz <= z; do @(posedge clk); while (!s_ack); s_req <= 0; repeat (3) @(posedge clk); endtask
    initial begin wait (run); repeat (200) @(posedge clk);
        sw(9'h100, 32'h0000807F, 1);
        for (int c = 0; c < 16; c++) begin sw(9'(c * 16 + 4), 32'h02004000 + 32'(c) * 256, 2); sw(9'(c * 16 + 8), {16'd0, 16'(65536 - sper)}, 2); sw(9'(c * 16 + 12), 32'(slen), 2); end
        if (scap) begin sw(9'h110, 32'h02007800, 2); sw(9'h114, 32'd64, 2); sw(9'h118, 32'h02007C00, 2); sw(9'h11C, 32'd64, 2); end
        for (int c = 0; c < sch; c++) sw(9'(c * 16), 32'hA840007F, 2);
        if (scap) sw(9'h108, 32'h00008080, 1); end
    always @(posedge clk) begin
        if (sn_ack && !sn_we && sn_addr[3:2] == 0) sfet <= sfet + 1; if (sn_ack) swd <= swd + 1; if ($test$plusargs("slog") && s_req && s_ack) $display("REG %h %h", s_a, s_d); if ($test$plusargs("slog") && sn_ack && swd < 60) $display("SND %0d %h %b", cyc, sn_addr, sn_we); if (late) slate <= slate + 1;
        gk <= u_fab.pc_gap ? gk + 1 : 0; if (gk > gm) gm <= gk; if (u_fab.pc_gap) gc <= gc + 1; hk <= u_fab.sn_h ? hk + 1 : 0; if (hk > hm) hm <= hk;
    end
    final $display("GAP period %0d: longest gap %0d, longest sound time %0d, DMA words %0d, fetches %0d (a fetch in %0d clocks), words %0d, late steps %0d of %0d", sper, gm, hm, dmw, sfet, sfet == 0 ? 0 : cyc / sfet, swd, slate, cyc / 2048);
`endif
    longint trc = -1; initial void'($value$plusargs("trc=%d", trc));      // (+trc=N: what the ARM7, the port and the fabric do from clock N on)
    always @(posedge clk) if (trc >= 0 && cyc >= trc && cyc < trc + 90) $display("T %0d d_req %b we %b a %h ok %b | rp_v %b wb_v %b busy %b f_req %b a %h ack %b | st %0d g %b cpu %b io %b %b %b | i %h %b", cyc, d_req, d_we, d_addr, d_ok, p7.rp_v, p7.wb_v, p7.busy, p7.f_req, p7.f_addr, p7.f_ack, u_fab.st, u_fab.grant, u_fab.cpu, io_rq, io_w, io_ak, i_addr, i_ok);
endmodule
