// DMA engine block bench (plan-next 16.15): sys_dma + nds_fabric + nds_vram with card parameters and models of
// main RAM (PSRAM line bursts, posted writes), the VRAM SDRAM port and the shared write FIFO (x_vwr: words drain
// only while no read is out), I/O, palette and OAM. Every DMA write (the fabric's write monitor) is checked against
// a shadow copy updated in program order; after each run the destination models are compared with the shadow.
// Per-route cycles (bus cycles = clk_sys / 2) are printed against TIMING.md's DS and Pocket rows.
`timescale 1ns/1ps
// PMM: nds_fabric DMA_PMM (the card's 0 since the plan-next 18 relax; 36 before). Each run line also carries a hash of
// the fabric's outside traffic (main RAM, VRAM port, I/O, writes) by clock from the run's start, so two builds' routes
// can be compared clock for clock (sim/ds/dma_engine/pmm_relax.sh), and mmwait: the clocks a main->main DMA read
// waited with the fabric idle and its main-RAM port free (the new spec: 0, no floor)
module tb_dma_engine #(parameter integer UALL = 0, parameter integer RFIX = 0, parameter integer PMM = 0, parameter integer PACE = 0,
    parameter integer RAW = 0, parameter integer VRP = 0, parameter integer PAIR = 0, parameter integer IOF = 1,
    // LOAD: after the idle rows, main->VRAM and VRAM->VRAM with the display's traffic: a 2D client reading blocks of the
    // bank the DMA writes, the 3D ring's and the bottom screen's words in the shared FIFO. PDR: nds_vram VR_PDRAIN
    // (LOAD 2: only the 2D client's reads; 3: only the ring's and the bottom screen's writes)
    parameter integer LOAD = 0, parameter integer PDR = 0,
    parameter integer PCR = 0, parameter integer PFR = 0, parameter integer B16 = 0, parameter integer G16 = 8, parameter integer MRD = 12, parameter integer MRS = 0, parameter integer EP = 0,
    // GXP: the geometry engine's port for posted GX words: 0 always ready; 1 the 0.6.0 port (one word; 5 clk from one to the
    // next, every fourth 6: 5.3, sim/ds/gx_port); 2 GX_SKID2 + GX_NOGAP + GX_EFLOOR (a skid word, one taken every 4 clk).
    // GXONLY: only main RAM -> GX FIFO (0x04000400), at several waits of main RAM behind the 3D store
    parameter integer GXP = 0, parameter integer GXONLY = 0, parameter integer PGX = 34,     // PGX: DMA_PACE_GX
    // SSTEST: only the save path: register writes of both CPUs, then at once the save program's reads of their SRAM copies
    parameter integer SSTEST = 0,
    // SN: the sound engine's side path into main RAM (0x02300000, 256 words): a read or a write every SN clocks at most
    parameter integer SN = 0,
    parameter integer GLC = 0,      // nds_top GL_CUT's bits of the fabric: 2 RA_ADD1, 64 PWSD (the card: 207)
    parameter integer SQT = 0,      // nds_fabric SQ_T
    parameter integer TMQ = 0,      // nds_fabric GSEL, UGO, IOHQ, ACKQ (timing only; the card from 0.6.0's b14 on: 1); 2: FQ3, UGA and SS_FRO too (080); 3: PWL too
    parameter integer SSQ = 0,       // nds_fabric SS_Q
    // WG: nds_fabric DMA_WG; WGTEST: only random runs into main RAM with both CPUs reading and writing around them
    // (A9WG: nds_fabric A9_WG; WGTEST then adds the ARM9's runs of word stores, a line's words read back at once)
    parameter integer WG = 0, parameter integer A9WG = 0, parameter integer WGTEST = 0,
    parameter integer A7CL = 0,      // nds_fabric A7_CL
    parameter integer BLK = 0, parameter integer BLKTEST = 0, parameter integer VSTEST = 0,
    // CPU9 (sim/ds/a9fab.sh): the real ARM9 (arm_cpu, the card's settings, ARM9_RDP = CPU9) on the ARM9's port runs +img9 from main
    // RAM, with the ARM7, sound (SN) and DMA beside it
    parameter integer CPU9 = 0, parameter integer CPUTM = 255,
    parameter integer CXD = 1, parameter integer CXI = 1, parameter integer CDW = 2,
    parameter integer RUN = 0,       // sys_dma RUN, nds_fabric DMA_RUN
    parameter integer OPN = 0,       // sys_dma OPN
    parameter integer SC = 0,        // sys_dma as in the card: RST, CLR, NXT, P7F, HBN
    parameter integer DA7 = 0, parameter integer A7TEST = 0,      // nds_fabric DMA_A7; A7TEST: only the ARM7's DMA with the ARM9 beside it
    parameter integer MATH = 0,      // the ARM9's 0x280-0x2BF: 0 memory, bit 0 the card's divider and root (sys_math1 with SQD), bit 1 with DVD
    parameter integer RUP = 0);      // (its caches: A9_XD, A9_XI, the D cache's ways; RUP: nds_vram VR_RUP, the card's 1)      // nds_fabric BLK_ST; ARM9 block reads against the same words read one by one
  import gpu2d_pkg::*;
  logic clk = 0, rst = 1; always #5 clk = !clk;
  integer cyc = 0; always @(posedge clk) cyc <= cyc + 1;

  // ---------------- sys_dma
  logic cnt_we = 0; bit j7 = 0; logic [1:0] cnt_ch = 3; logic trig_hb = 0; logic [31:0] cnt_data = 0; wire [7:0] en_q; wire [4:0] reg_raddr;
  logic [63:0] regfile [32]; logic [63:0] reg_rd; always @(posedge clk) reg_rd <= regfile[reg_raddr];
  wire dm_req, dm_we, dm_cpu, dm_size32, dm_unit, dm_more, dm_ack, dm_pair, dm_sfix, dm_dfix; wire [31:0] dm_addr, dm_src, dm_dst, dm_wdata, dm_rdata;
  wire [1:0] busy; wire [3:0] irq9, irq7; wire [7:0] dbg_run; wire lat_lost, hb_run;
  sys_dma #(.FAST(1), .FILL1(1), .UALL(UALL != 0), .PAIR(PAIR != 0), .RDL(TMQ > 1), .RUN(RUN != 0), .OPN(OPN), .RST(SC != 0), .CLR(SC != 0), .NXT(SC != 0), .P7F(SC != 0), .HBN(SC != 0)) u_dma (.clk, .rst, .cnt_we, .cpu(j7), .ch(cnt_ch), .be(4'hF),
    .wdata(cnt_data), .en_q, .reg_gnt(1'b1), .reg_raddr, .reg_rd, .trig9({5'd0, trig_hb, 1'b0}), .hb_wait(1'b0), .trig9_hbm(1'b0), .trig9_now(1'b0), .prio7(p7), .gx_low(1'b0), .stop9(7'd0), .trig7(3'd0),
    .m_req(dm_req), .m_we(dm_we), .m_cpu(dm_cpu), .m_size32(dm_size32), .m_addr(dm_addr), .m_src(dm_src), .m_pair(dm_pair), .m_sfix(dm_sfix), .m_dfix(dm_dfix), .m_unit(dm_unit),
    .m_dst(dm_dst), .m_more(dm_more), .m_ln(dm_ln), .m_wdata(dm_wdata), .m_ack(dm_ack), .m_rdata(dm_rdata), .busy, .irq9, .irq7,
    .dbg_run, .lat_lost, .hb_run);

  // ---------------- nds_fabric (card parameters, 033a8afad)
  wire [1:0] dm_ln; wire mr_n16;
  wire mr_req, mr_we, mr_n8; wire [21:2] mr_addr; wire [3:0] mr_be; wire [31:0] mr_wdata;
  wire mr_w4; logic mr_wnext = 0; logic sn_req = 0, sn_we = 0; logic [31:0] sn_addr = 0, sn_wdata = 0; wire sn_ack; wire [31:0] sn_rdata;     // (sound: WGTEST)
  logic mr_ack = 0, mr_rvalid = 0; logic [31:0] mr_rdata = 0;
  wire fx_req, fx_we; wire [17:2] fx_addr; wire [3:0] fx_be; wire [31:0] fx_wdata; logic fx_done = 0;
  wire io_req, io_we; wire [23:2] io_addr; wire [3:0] io_be; wire [31:0] io_wdata; logic io_ack = 0; logic [31:0] io_rdata = 0;
  wire vc_req, vc_cpu, vc_dma, vc_we, vc_ack, vc_wack; wire [23:2] vc_addr; wire [3:0] vc_be; wire [31:0] vc_wdata, vc_rdata;
  logic [31:0] pal_cq = 0, oam_cq = 0; wire oam_cre;
  wire pal_we, oam_we; wire [8:0] po_waddr; wire [31:0] po_wdata; wire [3:0] po_be;
  wire mon_we, mon_cpu; wire [1:0] mon_master; wire [31:0] mon_addr, mon_wdata; wire [3:0] mon_be;
  // SSTEST: the CPUs' ports (0 the ARM9, 1 the ARM7)
  logic [1:0] c_rq = 0, c_wr = 0; logic [31:0] c_ad [2], c_wd [2]; logic [3:0] c_en [2]; wire [1:0] c_ak; wire [31:0] c_rd0, c_rd1; logic sm = 0;
  logic [31:0] fx_q = 0; logic b_n8 = 0, ob_busy = 0; wire b_rv, vc_n8, vc_rv, vc_wpost; wire oam_cg = oam_cre && !(BLKTEST != 0 && ob_busy);      // (gpu2d.sv: the grant comes with the request while the OBJ engine is idle)
  initial for (int i = 0; i < 2; i++) begin c_ad[i] = 0; c_wd[i] = 0; c_en[i] = 0; end
  wire dx_valid;
  integer gp_t = 99, gp_k = 0; bit gp_sk = 0;      // clocks since the engine took a word, words, the skid's word
  wire dx_ready = GXP == 0 || (GXP == 1 ? gp_t >= (gp_k % 4 == 3 ? 6 : 5) : !gp_sk);
  always @(posedge clk) if (rst) begin gp_t = 99; gp_k = 0; gp_sk <= 0; end
    else begin
      if (GXP == 2) begin
        if (gp_t >= 4 && (gp_sk || dx_valid)) begin gp_t = 0; gp_sk <= gp_sk && dx_valid; end
        else if (dx_valid) gp_sk <= 1;
      end else if (dx_valid) begin gp_t = 0; gp_k = gp_k + 1; end
      if (dx_valid && !dx_ready) $fatal(1, "GX_PORT a word posted while the port was not ready");
      if (gp_t < 99) gp_t = gp_t + 1;
    end
  logic sn_rq = 0, sn_w = 0; logic [31:0] sn_a = 0, sn_d = 0; wire sn_k = sn_ack; wire [31:0] sn_r = sn_rdata; integer sn_t = 0, sn_n = 0; logic [31:0] sn_l = 32'h1234_5678;
  integer snf = 0, snf_t = 0, snf_w = 0, snf_c = 0, snf_n = 0, snf_o = 0, snb = 1; logic [31:0] snf_a = 0; initial void'($value$plusargs("snf=%d", snf)); initial void'($value$plusargs("snb=%d", snb)); /* +snb=16: 16 fetches at once */      // +snf=N: every N clocks a channel's 16 bytes from main RAM, four words in a row, 16 channels in turn (dsunits cpu_snd16)
  wire sn_hh;
  // SN_JUNK: the sound's address is anything while no request is up, as with nds_top's GL_CUT 16384 (SN_JUNK_MUT: in the answer's clock too)
  logic [31:0] sn_j = 32'h9E37_79B9; always @(posedge clk) sn_j <= {sn_j[30:0], sn_j[31] ^ sn_j[21] ^ sn_j[1] ^ sn_j[0]};
`ifdef SN_JUNK_MUT
  `define SNAD(r, a) ((r) && !sn_ack ? (a) : sn_j)
`elsif SN_JUNK
  `define SNAD(r, a) ((r) ? (a) : sn_j)
`else
  `define SNAD(r, a) (a)
`endif
  bit sn_stop = 0;      // CPU9: no new access while main RAM is compared (a write is in memory a clock before the fabric reports it)
  always @(posedge clk) if (SN != 0 && !rst && snf != 0) begin
    snf_t <= snf_t == snf - 1 ? 0 : snf_t + 1;
    if (snf_t == 0) snf_o = snf_o + snb;
    if (sn_rq && sn_k) begin
      if (sn_r !== mainmem[sn_a[21:2]]) $fatal(1, "SN_DATA %h read %h, memory %h", sn_a, sn_r, mainmem[sn_a[21:2]]);
      sn_rq <= 0; sn_n++;
      if (snf_w == 3) begin snf_w = 0; snf_o = snf_o - 1; snf_n++; end else snf_w = snf_w + 1;
    end else if (!sn_rq && snf_o != 0 && !sn_stop) begin
      sn_rq <= 1; sn_w <= 0; sn_a <= 32'h0230_0000 + 32'(snf_n % 16) * 32'h1000 + 32'(snf_n / 16 % 256) * 32'd16 + 32'(snf_w) * 32'd4;
    end
  end else if (SN != 0 && !rst) begin
    if (sn_rq && sn_k) begin
      if (!sn_w && sn_r !== mainmem[sn_a[21:2]]) $fatal(1, "SN_DATA %h read %h, memory %h", sn_a, sn_r, mainmem[sn_a[21:2]]);
      sn_rq <= 0; sn_n++; sn_t = int'(sn_l[7:0]) % SN;
    end else if (!sn_rq && sn_t != 0) sn_t--;
    else if (!sn_rq && !sn_stop) begin
      sn_l = {sn_l[30:0], sn_l[31] ^ sn_l[21] ^ sn_l[1] ^ sn_l[0]} * 32'h9E37_79B1 + 32'd1;
      sn_rq <= 1; sn_w <= sn_l[20:18] == 0; sn_a <= (CPU9 != 0 ? 32'h0230_0000 : 32'h0238_0000) + {22'd0, sn_l[17:10], 2'd0}; sn_d <= sn_l ^ 32'hA5A5_0F0F;
    end
  end
  final if (SN != 0) $display("CHECK sound side path: %0d accesses", sn_n);
  // ---------------- the ARM9's port: the tasks' c_*[0], or the real ARM9 (CPU9)
  wire m_rq, m_wr, m_n8, m_pre, m_gx; wire [31:0] m_ad, m_wd; wire [3:0] m_en, m_tmr;
  logic rst9 = 1;
  generate if (CPU9 != 0) begin : g_cpu9
    arm_cpu #(.CPU_TM(CPUTM), .A9_CUT(15), .A7_MULH(1'b1), .ARM9_BURST(1'b1), .ARM9_RDP(CPU9), .SEP_RST(1'b1), .ARM9_WAYS(CDW), .ARM9_IWAYS(4), .A9_SOLO(1'b1),
      .A9_OPT(1711268835), .ARM9_EVB(1'b1), .ARM9_EVBW(1'b0), .A9_XD(CXD), .A9_XI(CXI), .SLOW(1'b1), .A7_DS(1'b1), .ARM9_EARLYD(1'b1), .A9_CORE(1'b1), .A9_RF("MLAB")) u_cpu (
      .clk, .clk_it(clk), .rst(rst9), .rst9(rst9), .rst7(rst9), .run(2'b01), .reset_pc0(32'h0200_0000), .reset_pc1(32'd0), .hivecs7(1'b0), .hivecs9(), .irq(2'b00), .fiq(2'b00), .wake7(1'b0),
      .b9_n8(m_n8), .b9_wnext(1'b0), .b9_req(m_rq), .b9_we(m_wr), .b9_addr(m_ad), .b9_wdata(m_wd), .b9_be(m_en), .b9_tmr(m_tmr), .b9_gx(m_gx),
      .b9_ack(m_n8 && !m_wr ? b_rv : c_ak[0]), .b9_pre(m_pre), .b9_snh(sn_hh), .v9_ph(ds_ph), .v9_bn(ds_bn), .b9_rdata(c_rd0),
      .a7_i_req(), .a7_i_addr(), .a7_i_rdata(32'd0), .a7_i_ok(1'b0), .a7_i_hs(), .a7_i_rhw(16'd0),
      .a7_d_req(), .a7_d_we(), .a7_d_be(), .a7_d_addr(), .a7_d_wdata(), .a7_d_rdata(32'd0), .a7_d_ok(1'b0),
      .dbg_wen(), .dbg_wa(), .dbg_wd(), .dbg_retire(), .dbg_tid(), .dbg_pc(), .dbg_cpsr(), .dbg_halt(), .dg_fill());
  end else begin : g_tasks
    assign m_rq = c_rq[0], m_wr = c_wr[0], m_ad = c_ad[0], m_gx = c_wr[0] && c_ad[0][27:24] == 4'h4 && c_ad[0][23:12] == 12'h000 && c_ad[0][11:9] == 3'b010, m_en = c_en[0], m_wd = c_wd[0], m_n8 = b_n8, m_tmr = 4'd0;
  end endgenerate
  // the display's fetches beside the ARM9 (nds_vslot; A9_RDP bits 25, 26). +shown=N: N layers of engine A (256 colors) from line 96 on, which starts
  // +vst=K clocks after the ARM9 (nothing is shown before). at=: the clocks from there to the +vsat=N'th access outside main RAM (the timed pass's first)
  wire ds_ph; wire [2:0] ds_bn; int ds_hc = 0, ds_sh = 0, ds_at = 0, ds_st = -1, ds_k = 0, ds_n = 0, ds_t0 = 0, ds_i = 0; logic [8:0] ds_vc = 9'd200; logic ds_ls = 0; bit ds_rq = 0;
  initial begin void'($value$plusargs("shown=%d", ds_sh)); void'($value$plusargs("vsat=%d", ds_at)); void'($value$plusargs("vst=%d", ds_st)); end
  always @(posedge clk) begin
    ds_ls <= 0; if (!rst && ds_i < 4) ds_i <= ds_i + 1;
    if (!rst9) begin
      ds_k++; ds_hc++;
      if (ds_k == ds_st) begin ds_hc = 0; ds_vc <= 9'd96; ds_ls <= 1; end
      else if (ds_hc == 4260) begin ds_hc = 0; ds_ls <= 1; if (ds_st >= 0 && ds_k > ds_st) ds_vc <= ds_vc == 9'd262 ? 9'd0 : ds_vc + 9'd1; end
      ds_rq <= m_rq && !c_ak[0] && !b_rv;
      if (m_rq && !ds_rq && m_ad[26] && !cp_done) begin ds_n++; if (ds_n == ds_at) ds_t0 = ds_k; end
    end
  end
  nds_vslot u_vs (.clk, .rst, .line_start(ds_ls), .act(ds_hc < 3072 && ds_vc < 9'd192), .dc({5'd0, 4'((1 << ds_sh) - 1), 1'b0}), .we(ds_i inside {1, 2, 3}), .e(1'b0), .w(ds_i == 1 ? 5'd0 : 5'(ds_i)), .be(4'hF),
    .wdata(ds_i == 1 ? {14'd0, 2'd1, 4'd0, 4'((1 << ds_sh) - 1), 8'd0} : 32'h0080_0080), .ph(ds_ph), .busy(ds_bn));
  // CPU9: the ARM9's words (gold as in WGTEST), words that came right behind another (no clock without a request), its exit code
  bit cp_done = 0, cp_wk = 0; logic [31:0] cp_res = 0; int cp_w = 0, cp_b2b = 0, cp_r = 0, cp_bad = 0, cp_n7 = 0;
  always @(posedge clk) if (!rst && CPU9 != 0 && !rst9) begin
    cp_wk <= m_rq && m_wr && c_ak[0];
    if (m_rq && m_wr && c_ak[0]) begin cp_w++; if (m_ad == 32'h0F00_0000) begin cp_done = 1; cp_res = m_wd; end end
    if (cp_wk && m_rq && m_wr) cp_b2b++;
  end
  nds_fabric #(.DMA_B16(B16), .A9_CWF(1), .MR_BLOCK(1), .BOOT_SRAM(1), .OAM_SHARE(1), .A7_IO(1), .DMA_FAST(1), .DMA_RA(1), .DMA_B8(1),
    .DMA_PACE(PACE), .DMA_RAW(RAW), .DMA_VRP(VRP), .DMA_PACE_GX(PGX), .DMA_GX(3), .RA_ADD1((GLC & 2) != 0 ? 1 : 0), .PWSD((GLC & 64) != 0 ? 1 : 0), .DMA_PW(1), .DMA_WG(WG), .A9_WG(A9WG), .BLK_ST(BLK), .PO_WD(1), .DMA_IOF(IOF), .SS_Q(SSQ), .SQ_T(SQT), .GSEL(TMQ != 0 ? 1 : 0), .UGO(TMQ != 0 ? 1 : 0), .IOHQ(TMQ != 0 ? 1 : 0), .ACKQ(TMQ != 0 ? 1 : 0), .FQ3(TMQ > 1 ? 1 : 0), .UGA(TMQ > 1 ? 1 : 0), .SS_FRO(TMQ > 1 ? 1 : 0), .PWL(TMQ > 2), .DMA_PCR(PCR), .GX_REL(1), .DMA_PMM(PMM),
    .DMA_UALL(UALL), .A7_CL(A7CL), .DMA_A7(DA7), .DMA_RUN(RUN != 0), .A7_BH(A7TEST != 0 ? 1 : 0)) u_fab (
    .clk, .rst, .wramcnt(2'd0), .pb_busy(1'b0),
    .dm_req, .dm_we, .dm_cpu, .dm_b9(busy[0]), .dm_size32, .dm_addr, .dm_src, .dm_pair, .dm_sfix, .dm_dfix, .dm_unit, .dm_ln, .dm_more, .dm_dst, .dx_valid, .dx_ready,
    .dx_idle(1'b1), .dm_wdata, .dm_ack, .dm_rdata,
    .ss_mode(sm), .ss_win(1'b0),
    .a9_req(m_rq), .a9_we(m_wr), .a9_addr(m_ad), .a9_be(m_en), .a9_tmr(m_tmr), .a9_gx(m_gx), .a9_wdata(m_wd), .a9_ack(c_ak[0]), .a9_pre(m_pre), .a9_rdata(c_rd0),
    .a9_n8(m_n8), .a9_rvalid(b_rv), .a9_wnext(),
    .a7_req(c_rq[1]), .a7_we(c_wr[1]), .a7_addr(c_ad[1]), .a7_be(c_en[1]), .a7_wdata(c_wd[1]), .a7_ack(c_ak[1]), .a7_rdata(c_rd1), .a7_line(1'b0), .a7_rvalid(),
    .sn_req(SN != 0 ? sn_rq : sn_req), .sn_we(SN != 0 ? sn_w : sn_we), .sn_addr(`SNAD(SN != 0 ? sn_rq : sn_req, SN != 0 ? sn_a : sn_addr)), .sn_wdata(SN != 0 ? sn_d : sn_wdata), .sn_h(sn_hh), .sn_ack, .sn_rdata,
    .mr_req, .mr_we, .mr_addr, .mr_be, .mr_wdata, .mr_ack, .mr_rvalid, .mr_rdata, .mr_n8, .mr_w4, .mr_n16, .mr_wnext(mr_wnext),
    .fx_req, .fx_we, .fx_addr, .fx_be, .fx_wdata, .fx_done, .fx_rdata(fx_q),
    .boot_addr(), .boot_q(32'd0), .ram_wdata(),
    .io_cart_hit(), .io_cart_reg(), .io_req, .io_pre(), .io_tmr(), .io_cpu(), .io_we, .io_be, .io_addr, .io_wdata, .io_ack, .io_rdata,
    .gx_park(), .gxp_done(1'b0), .gxp_rdata(32'd0),
    .vr_req(vc_req), .vr_cpu(vc_cpu), .vr_dma(vc_dma), .vr_we(vc_we), .vr_addr(vc_addr), .vr_be(vc_be), .vr_wdata(vc_wdata),
    .vr_ack(vc_ack), .vr_wack(vc_wack), .vr_wpost(vc_wpost), .vr_n8(vc_n8), .vr_rv(vc_rv), .vr_rdata(vc_rdata),
    .pal_cq, .oam_cre, .oam_cgnt(oam_cg), .oam_cq, .pal_we, .oam_we, .po_waddr, .po_wdata, .po_be,
    .mon_we, .mon_master, .mon_cpu, .mon_addr, .mon_be, .mon_wdata, .io_tmr_oh());

  // ---------------- nds_vram (card parameters)
  wire vm_req, vm_we, vm_blk, vm_tex; wire [20:2] vm_addr; wire [3:0] vm_be; wire [31:0] vm_wdata;
  logic vm_ack = 0, vm_rvalid = 0; logic [31:0] vm_rdata = 0;
  wire cw_valid; wire [23:0] cw_addr; wire [31:0] cw_data; wire [1:0] cw_he; wire cw_ack; logic cw_drained = 1;
  logic [71:0] vcnt = 72'h0000000000_80808080;
  logic g_req = 0; blk_t g_blk = '0; wire g_ack, g_rvalid; logic [8:0] cw_fill = 0, cw_pcnt = 0;
  nds_vram #(.CAP_CHAIN(1), .VR_POST(1), .VR_RDB(1), .VR_PASS(1), .VR_WB(1), .VR_WBQ(16), .VR_HITB(1), .VR_HPAIR(1),
    .VR_CWF(1), .VR_HIT(0), .VR_YIELD(1), .VR_PDRAIN(PDR != 0), .PDW(9), .VR_PF(1), .VR_PFS(1), .VR_PFR(PFR != 0), .VR_EP(EP), .VR_PH(1), .RB_M10K(1), .CAP_DB(0),
    .G2D_CWF(0), .VR_RFIX(RFIX), .VR_RUP(RUP != 0), .VR_CBLK((BLK & 2) != 0)) u_vram (
    .clk, .rst, .vramcnt(vcnt),
    .c_req(vc_req), .c_cpu(vc_cpu), .c_dma(vc_dma), .c_we(vc_we), .c_addr(vc_addr), .c_be(vc_be), .c_wdata(vc_wdata),
    .c_ack(vc_ack), .c_wack(vc_wack), .c_n8(vc_n8), .c_rv(vc_rv), .c_rdata(vc_rdata),
    .g_req, .g_blk, .g_word(2'd0), .g_ack, .g_rvalid, .g_rdata(),
    .cap_we(1'b0), .cap_addr(18'd0), .cap_data(16'd0), .cap_ready(),
    .cw_valid, .cw_addr, .cw_data, .cw_he, .cw_ack, .cw_drained, .cw_fill, .cw_pcnt,
    .sv_req(1'b0), .sv_we(1'b0), .sv_addr(19'd0), .sv_be(4'd0), .sv_wdata(32'd0), .sv_ack(), .sv_rdata(),
    .vm_req, .vm_we, .vm_blk, .vm_tex, .vm_addr, .vm_be, .vm_wdata, .vm_ack, .vm_rvalid, .vm_rdata, .vramstat(), .wb_busy(), .vis_v, .vis_cpu, .vis_addr);
  // vis_*: every VRAM write taken on c_* must be followed by a strobe for its word, later than its last write was taken; and
  // the strobe's clock must be the one the word goes to the FIFO or the port (its data and halves are then what a read finds)
  wire vis_v, vis_cpu; wire [23:2] vis_addr;
  longint vis_tw [int], vis_tv [int]; integer vis_n = 0, vis_bad = 0, vis_seen = 0;
  function automatic int vis_key(input logic cpu, input logic [23:2] a);      // (the view's own mirrors: nds_vram's header)
    if (cpu) return int'({1'b1, 6'd0, a[17:2]});
    case (a[23:21]) 3'd0: return int'({4'd0, a[18:2]}); 3'd1: return int'({3'd1, 2'd0, a[16:2]}) ; 3'd2: return int'({3'd2, 1'd0, a[17:2]}) ;
      3'd3: return int'({3'd3, 2'd0, a[16:2]}); default: return int'({3'd4, 1'b0, a[19:2]}); endcase
  endfunction
  always @(posedge clk) if (!rst) begin
    if (vis_v) begin
      vis_tv[vis_key(vis_cpu, vis_addr)] = cyc; vis_seen++;
      if (!(cw_valid && cw_ack) && !(vm_req && vm_ack && vm_we)) vis_bad++;
    end
    if (vc_wack || (vc_req && vc_we && !vc_ack && !u_vram.c_full)) begin if (vc_wack) vis_n++; if (vc_wack || !vis_tw.exists(vis_key(vc_cpu, vc_addr))) vis_tw[vis_key(vc_cpu, vc_addr)] = cyc; end
  end
  task automatic vis_check(input string name, inout integer err);
    integer miss; miss = 0;
    foreach (vis_tw[k]) if (!vis_tv.exists(k) || vis_tv[k] <= vis_tw[k]) begin miss++; if (miss < 4) $display("VIS_MISMATCH %s key %h: taken at %0d, visible at %0d", name, k, vis_tw[k], vis_tv.exists(k) ? vis_tv[k] : -1); end
    if (vis_n != 0) $display("VIS %s writes taken %0d, words %0d, strobes %0d, missing or early %0d, not at a post %0d", name, vis_n, vis_tw.num(), vis_seen, miss, vis_bad);
    err += miss + vis_bad; vis_tw.delete(); vis_tv.delete(); vis_n = 0; vis_seen = 0; vis_bad = 0;
  endtask

  // ---------------- memories (backing models), all from one pattern of the CPU address
  function automatic logic [31:0] pattern(input logic [31:0] a);
    return 32'h5A3C_0000 ^ (a * 32'h0001_0201) ^ {a[7:0], a[31:24], a[15:8], a[23:16]};
  endfunction
  logic [31:0] mainmem [1 << 20];     // 4 MiB at 0x02000000
  logic [31:0] vmem    [1 << 18];     // 1 MiB physical VRAM: A at 0 (LCDC 0x06800000)
  logic [31:0] palmem  [512];
  logic [31:0] oammem  [512];
  logic [31:0] iomem   [1024];        // 0x04000000-0x04000FFF
  // timing (clk_sys). Main RAM: sim/pocket/psram_eq/mrpace.sh (nds_mr_arb, nds_psram and the chip model at 0.6.0's settings):
  // request to word 0 17 clk, so 24 for a 32-byte line; 41 to word 0 behind the 3D store's reads (MRS 24); 8 clk from word 7
  // to word 8 of a 64-byte read (G16). Before 2026-12-22 MRD was 26 (38 clk a line): rows from main RAM read too slow
  integer mrs = MRS;            // (GXONLY changes it between runs)
  wire [31:0] MR_ACK = 32'(4 + mrs);
  localparam integer MR_D = MRD, MR_WACK = 4;   // (MR_WACK: a posted word's ack)
  // a word or halfword write holds main RAM 12 clk (mrpace.sh 2026-12-22: 11.95 a write; the Pocket's fill 6.00 system
  // cycles a unit at either width). Before that date the next request was taken right after the ack: rows into main RAM too fast
  localparam integer MR_WBUSY = 12, MR_BBUSY = 24;   // (a block write of 8 words: 23.7)
  localparam integer VM_ACK = 2, VM_D = 14;                 // SDRAM port 2: request taken, first word; then 1,1,2 clk a word
  localparam integer CW_AGE = 8, CW_GAP = 2, CW_SYNC = 3;    // x_vwr: a word's write after 8 clk, 2 clk apart, empty seen 3 later

  // main RAM: one request at a time
  bit mr_wb8 = 0; integer mr_wb = 0, mr_wk = 0, mr_wl = 8, n_blk = 0, n_b4 = 0, n_one = 0;     // a block write: eight words, one a clock (mr_wnext), ack with the last
  bit mr_wq = 0;     // the request on main RAM is a write
  integer mr_t = -1, mr_w = 0, mr_n = 0, mr_base = 0, mr_s = 0;
  always @(posedge clk) begin
    mr_ack <= 1'b0; mr_rvalid <= 1'b0; mr_wnext <= 1'b0;
    if (!rst && mr_wnext) begin mainmem[mr_wb + mr_wk] = mr_wdata; mr_wk++; if (mr_wk == mr_wl) begin mr_wk = 0; if (mr_wl == 4) n_b4++; else n_blk++; end end
    if (rst) mr_t = -1;
    else begin
      if (mr_t < 0 && mr_req && !mr_ack) begin mr_t = 0; mr_wq = mr_we; mr_wb8 = mr_we && mr_n8; if (mr_wb8) begin mr_wl = mr_w4 ? 4 : 8; mr_wb = int'(mr_addr) & ~(mr_wl - 1); end mr_w = 0; mr_n = mr_n16 ? 16 : mr_n8 ? 8 : 4; mr_s = int'(mr_addr) & 7; mr_base = int'(mr_addr) & (mr_n16 ? ~15 : mr_n8 ? ~7 : ~3); end
      if (mr_t >= 0) begin
        mr_t++;
        if (mr_wb8) begin
          if (mr_t >= 3 && mr_t < 3 + mr_wl) mr_wnext <= 1'b1;
          if (mr_t == 2 + mr_wl) mr_ack <= 1'b1;
          if (mr_t >= MR_BBUSY - 1 - (mr_wl == 4 ? 7 : 0)) mr_t = -1;      // (4 words: 4 clocks and 4 clk_mem less, counted)
        end else if (mr_wq) begin
          if (mr_t == MR_WACK) begin
            n_one++;
            mr_ack <= 1'b1; for (int b = 0; b < 4; b++) if (mr_be[b]) mainmem[mr_addr][b*8 +: 8] = mr_wdata[b*8 +: 8];
          end
          if (mr_t >= MR_WBUSY - 1) mr_t = -1;
        end else begin
          if (mr_t == MR_ACK) mr_ack <= 1'b1;
          if (mr_t >= MR_ACK + MR_D) begin
            mr_rvalid <= 1'b1; mr_rdata <= mainmem[mr_n == 8 ? mr_base + ((mr_w + mr_s) & 7) : mr_base + mr_w]; mr_w++;      // (32 bytes: the chip wraps, the word asked for first)
            if (mr_w == mr_n) mr_t = -1;
            else if (mr_w == 8) mr_t = MR_ACK + MR_D - G16;     // B16: the second burst's own latency (G16 clocks without a word)
          end
        end
      end
    end
  end

  // VRAM SDRAM port and the write FIFO
  integer vq_a[$], vq_n[$]; integer v_cur = -1, v_left = 0, v_dly = 0, v_ph = 0, v_ackt = -1;
  integer fa[$], fage[$]; logic [31:0] fd[$]; logic [1:0] fh[$]; integer f_gap = 0, f_empty_t = 0;
  // LOAD: a line (4,260 clk) of display traffic: the 3D ring's 32 blocks of 8 words, 128 bottom-screen words (they go
  // before nds_vram's word, as in core_top_ds), and the 2D client's blocks below
  // f_stop: the write chain held 3,900 clocks of every fourth line: the FIFO fills to its last word. (Every line was too much:
  // 360 clocks drain 180 words, the display's own traffic is 389 a line and goes first, so a DMA that needs many lines starved)
  bit f_stop = 0; integer ld_ln = 0, f_max = 0;
  always @(posedge clk) begin if (rst || !ld_on || !f_stop) ld_ln = 0; else if (ld_t == 4259) ld_ln++; if (f_stop && fa.size() > f_max) f_max = fa.size(); end
  bit ld_on = 0; integer ld_t = 0, rg_left = 0, bg_owed = 0, wpush = 0, wpop = 0; integer popq[$];
  // +ring: the ring's 256 words of a line as core_top_ds sees them: one a clock without a break, from the line's first clock (nds_g3d_ring E_WDAT)
  // +ringp=N: a line of it every N clocks (default a display line's; over empty lines the raster runs ahead, about 1,538 a line)
  bit rg_brk = 0; integer rg_p = 4260, rg_t = 0; initial begin rg_brk = $test$plusargs("ring") != 0; void'($value$plusargs("ringp=%d", rg_p)); end
  always @(posedge clk) rg_t <= rst || !ld_on || rg_t == rg_p - 1 ? 0 : rg_t + 1;
  wire bg_push = rg_left != 0 || bg_owed != 0;
  always @(posedge clk) if (rst || !ld_on) begin ld_t = 0; rg_left <= 0; bg_owed <= 0; end
    else begin
      ld_t = ld_t == 4259 ? 0 : ld_t + 1;
      if (rg_brk) begin rg_left <= rg_t == 0 ? 256 : rg_left != 0 && fa.size() < 257 && !rg_now ? rg_left - 1 : rg_left; bg_owed <= 0; end else
      rg_left <= LOAD != 2 && ld_t < 4096 && ld_t % 128 == 0 ? 8 : rg_left != 0 && fa.size() < 257 ? rg_left - 1 : rg_left;
      if (!rg_brk) bg_owed <= bg_owed + 32'(LOAD != 2 && ld_t % 32 == 5) - 32'(rg_left == 0 && bg_owed != 0 && fa.size() < 257);
    end
  // +slot: core_top_ds CAP_FIRST bit 1, the clock after each of the ring's blocks of 8 is a post's if one waited and the FIFO holds under 128 words
  bit rg_slt = 0, rg_now = 0; initial rg_slt = $test$plusargs("slot") != 0;
  always @(posedge clk) rg_now <= rg_slt && rg_brk && rg_left > 1 && rg_left % 8 == 1 && fa.size() < 128 && !rg_now && cw_valid;
  assign cw_ack = cw_valid && fa.size() < 257 && (!bg_push || rg_now);
  always @(posedge clk) begin
    vm_ack <= 1'b0; vm_rvalid <= 1'b0;
    if (rst) begin vq_a.delete(); vq_n.delete(); v_cur = -1; fa.delete(); fage.delete(); fd.delete(); fh.delete(); v_ackt = -1; wpush = 0; wpop = 0; popq.delete(); end
    else begin
      if (vm_req && !vm_ack && v_ackt < 0) v_ackt = 0;
      if (v_ackt >= 0) begin
        v_ackt++;
        if (v_ackt == VM_ACK) begin
          vm_ack <= 1'b1; v_ackt = -1;
          if (vm_we) begin for (int b = 0; b < 4; b++) if (vm_be[b]) vmem[vm_addr][b*8 +: 8] = vm_wdata[b*8 +: 8]; end
          else begin vq_a.push_back(int'(vm_addr)); vq_n.push_back(vm_blk ? 8 : 1); end
        end
      end
      if (v_cur < 0 && vq_a.size() != 0) begin v_cur = vq_a.pop_front(); v_left = vq_n.pop_front(); v_dly = VM_D; v_ph = BLKTEST != 0 ? int'(srnd(3)) : 0; end
      if (v_cur >= 0) begin
        if (v_dly != 0) v_dly--;
        else begin
          vm_rvalid <= 1'b1; vm_rdata <= vmem[v_cur]; v_cur++; v_left--;
          v_dly = (v_ph == 2) ? 1 : 0; v_ph = (v_ph + 1) % 3;
          if (v_left == 0) v_cur = -1;
        end
      end
      // the FIFO: a word in on cw_ack; the head written once old enough, while no read is out
      for (int i = 0; i < fage.size(); i++) fage[i]++;
      if (bg_push && !rg_now && fa.size() < 257) begin fa.push_back(-1); fd.push_back(0); fh.push_back(0); fage.push_back(0); wpush++; end
      if (cw_valid && cw_ack) begin wpush++; fa.push_back(int'(cw_addr)); fd.push_back(cw_data); fh.push_back(cw_he); fage.push_back(0); end
      if (f_gap != 0) f_gap--;
      else if (!(f_stop && ld_ln % 4 == 0 && ld_t < 3900) && v_cur < 0 && vq_a.size() == 0 && v_ackt < 0 && fa.size() != 0 && fage[0] >= CW_AGE) begin
        integer a; logic [31:0] d; logic [1:0] h;
        a = fa.pop_front(); d = fd.pop_front(); h = fh.pop_front(); void'(fage.pop_front());
        wpop++;
        if (h[0]) vmem[a][15:0] = d[15:0]; if (h[1]) vmem[a][31:16] = d[31:16];
        f_gap = CW_GAP - 1;
      end
      if (fa.size() != 0) f_empty_t = 0; else if (f_empty_t < CW_SYNC) f_empty_t++;
      popq.push_back(wpop); if (popq.size() > 4) void'(popq.pop_front());      // (the counts cross 3 clocks late)
      cw_pcnt <= 9'(popq[0]); cw_fill <= 9'(wpush - popq[0]);      // (nds_dcfifo: fill + pops = words pushed, always; it reaches 257: 256 and the output register's)
      cw_drained <= fa.size() == 0 && f_empty_t >= CW_SYNC - 1;
    end
  end

  integer fx_t = 0; logic [52:0] fx_hq; logic [31:0] sram [1 << 16];
  integer io_h = 0; logic [57:0] io_hq;
  wire [31:0] ma_rd;
  generate if (MATH != 0) begin : g_math
    sys_math1 #(.SQD(1'b1), .DVD(MATH > 1)) u_math (.clk, .rst, .ph(ds_ph), .we(io_req && io_we && io_addr[11:6] == 6'h0A), .be(io_be), .wa(io_addr[5:2]), .wdata(io_wdata), .ra(io_addr[5:2]), .re(1'b0), .rdata(ma_rd), .res_q());
  end else assign ma_rd = 32'd0;
  endgenerate
  // I/O (ack the clock after the request), palette, OAM (OAM_SHARE: the word the clock after the grant)
  always @(posedge clk) begin
    // 0x04000248 is answered 9 clocks late (nds_io's held registers: VRAMCNT behind posted writes): the request must
    // stay on the bus until its answer, and no other may come
    io_ack <= io_req && io_addr[11:2] != 10'h092 || io_h == 1;
    if (rst) io_h = 0;
    else begin
      if (io_h != 0 && (io_req || {io_addr, io_be, io_wdata} != io_hq)) $fatal(1, "IO_OVERRUN a register's request changed or another came before its answer: %h", {io_addr, 2'b00});
      if (io_h != 0) io_h--;
      if (io_req && io_addr[11:2] == 10'h092) begin io_h = 8; io_hq = {io_addr, io_be, io_wdata}; end
    end
    if (io_req && io_we && io_be[0] && io_addr == 22'h0003C7) sm <= io_wdata[3];     // (nds_ss)
    if (io_req) begin
      io_rdata <= MATH != 0 && io_addr[11:6] == 6'h0A ? ma_rd : iomem[io_addr[11:2]];     // (nds_io: the control words, as they are in the request's clock)
      if (io_we) for (int b = 0; b < 4; b++) if (io_be[b]) iomem[io_addr[11:2]][b*8 +: 8] = io_wdata[b*8 +: 8];
    end
    pal_cq <= palmem[po_waddr]; oam_cq <= BLKTEST != 0 && !oam_cg ? 32'hBAD0_BAD0 : oammem[po_waddr];
    if (pal_we) for (int b = 0; b < 4; b++) if (po_be[b]) palmem[po_waddr][b*8 +: 8] = po_wdata[b*8 +: 8];
    if (oam_we) for (int b = 0; b < 4; b++) if (po_be[b]) oammem[po_waddr][b*8 +: 8] = po_wdata[b*8 +: 8];
    // the external SRAM (nds_sram RA 4, WP 4 behind nds_fr_arb): a write 6 clk a half + 2, a read 10. Its request must not
    // change before the answer. The save states' copy of the I/O registers is kept here (word 0x8000 up)
    fx_done <= 1'b0;
    if (rst || !fx_req) fx_t = 0;
    else if (!fx_done) begin
      if (fx_t == 0) fx_hq = {fx_we, fx_addr, fx_be, fx_wdata};
      else if (fx_hq != {fx_we, fx_addr, fx_be, fx_wdata}) $fatal(1, "SRAM_CHANGED the request changed before its answer: %h", fx_addr);
      fx_t++;
      if (fx_t == (fx_we ? 2 + 6 * (32'(|fx_be[1:0]) + 32'(|fx_be[3:2])) : 10)) begin
        fx_done <= 1'b1; fx_t = 0; fx_q <= sram[fx_addr];
        if (fx_we) for (int b = 0; b < 4; b++) if (fx_be[b]) sram[fx_addr][b*8 +: 8] = fx_wdata[b*8 +: 8];
      end
    end
  end
  int unsigned dxn = 0;
  always @(posedge clk) if (dx_valid) dxn <= dxn + 1;

  // LOAD: the 2D client: 40 blocks a line, two out at most, each a random line of ABG's first 32 KiB (bank A, the DMA's
  // destination). g_req -> its last word: the worst, the sum and the line's whole time; ordv: blocks sent to the SDRAM
  // port while a word of their line was still in the FIFO
  integer gb_left = 0, gb_out = 0, gw_n = 0, gw_max = 0, gw_t = 0, gl_max = 0, gl_t0 = 0, ordv = 0, g_bt = 0; longint gw_sum = 0;
  integer g_ta[$]; int unsigned g_rnd = 32'h1234_5678;
  always @(posedge clk) if (rst || !ld_on) begin g_req <= 0; gb_left = 0; gb_out = 0; g_bt = 0; g_ta.delete(); end
    else begin
      if (ld_t == 100) begin if (gb_left != 0 || gb_out != 0) gl_max = 9999; gb_left = LOAD == 3 ? 0 : 40; gl_t0 = cyc; end
      if (g_rvalid) begin
        g_bt++;
        if (g_bt == 4) begin
          integer w; g_bt = 0; gb_out--; w = cyc - g_ta.pop_front(); gw_n++; gw_sum += longint'(w); if (w > gw_max) gw_max = w;
          if (gb_left == 0 && gb_out == 0 && !g_req && cyc - gl_t0 > gl_max) gl_max = cyc - gl_t0;
        end
      end
      if (g_req && g_ack) g_req <= 0;
      else if (!g_req && gb_left != 0 && gb_out < 2) begin
        g_rnd = g_rnd * 1103515245 + 12345;
        g_req <= 1; g_blk <= {SP_BG, 1'b0, 4'd0, g_rnd[27:18]}; gb_left--; gb_out++; g_ta.push_back(cyc);
      end
      if (vm_req && vm_ack && !vm_we && vm_blk && u_vram.st == u_vram.S_GBLK)
        foreach (fa[i]) if (fa[i] >= 0 && (fa[i] >> 3) == int'(vm_addr >> 3)) begin ordv++; break; end
    end

  // ---------------- shadow copy and the scoreboard
  logic [31:0] shadow [logic [31:0]];          // by word address (byte address >> 2)
  function automatic logic [31:0] sh_rd(input logic [31:0] wa); return wa[29:22] inside {8'h08, 8'h09, 8'h0A} ? '1 : shadow.exists(wa) ? shadow[wa] : pattern({wa[29:0], 2'b00}); endfunction
  // a job: units n = 0..N-1, source and destination by the control fields
  integer j_n = 0, j_sz = 4, j_sc = 0, j_dc = 0, j_wn = 0, j_live = 0, j_errors = 0, pairs = 0; logic [31:0] j_src, j_dst;
  function automatic logic [31:0] stepa(input logic [31:0] base, input integer ctl, input integer n, input integer sz);
    return ctl == 2 ? base : ctl == 1 ? base - 32'(sz * n) : base + 32'(sz * n);
  endfunction
  // the DMA's writes from the fabric itself: mon_* has one write a clock, and a sound write on the side path (sd_mon) takes the clock of another's
  wire dq_we = u_fab.done && u_fab.we && u_fab.mst == 2'd0 && !u_fab.blk; int dq_hid = 0;
  wire [31:0] dq_a = u_fab.addr, dq_d = u_fab.wdata; wire [3:0] dq_be = u_fab.be;
  always @(posedge clk) if (!rst && dq_we && u_fab.sd_mon) dq_hid++;
  final if (SN != 0) $display("CHECK monitor: %0d DMA writes hidden behind a sound write", dq_hid);
  // a second channel (c0_on): channel 0, eight words from main RAM to the palette at each HBlank, its writes checked here
  logic p7 = 0, c0_dn = 0; int c0_a = 0, c0_z = 0, dn_n = 0, dn_min = 9999, dn_max = 0; longint t7s [2];      // (A7TEST with SC: EXMEMCNT bit 15; channel 0's source counts down)
  logic c0_on = 0; logic [31:0] c0_src = 0; int c0_n = 0, c0_fire = 0, c0_half = 0, c0_ra = 0, c0_len = 1;
  wire  c0_wr = c0_on && dq_a[31:24] == 8'h05;
  always @(posedge clk) if (!rst && dq_we && c0_wr) begin
    logic [31:0] w; w = sh_rd((c0_src >> 2) + 32'(c0_dn ? c0_len - 1 - c0_n : c0_n));
    if (dq_a != 32'h0500_0000 + 32'(4 * c0_n) || dq_be != 4'hF || dq_d !== w) begin
      $display("DATA_MISMATCH channel 0 word %0d: %h be %b got %h want %h", c0_n, dq_a, dq_be, dq_d, w); j_errors++;
    end
    c0_n++;
  end
  always @(posedge clk) if (!rst && dq_we && !c0_wr) begin
    logic [31:0] sa, da, sw, exp_; logic [3:0] ebe;
    if (!j_live) $fatal(1, "DMA write outside a job: %h", dq_a);
    if (j_wn >= j_n) $fatal(1, "MORE_WRITES job src=%h dst=%h unit %0d of %0d", j_src, j_dst, j_wn, j_n);
    sa = stepa(j_src, j_sc, j_wn, j_sz); da = stepa(j_dst, j_dc, j_wn, j_sz);
    sw = sh_rd(sa >> 2);
    if (j_sz == 4) begin exp_ = sw; ebe = 4'hF; end
    else if (PAIR != 0 && dq_be == 4'hF) begin   // two units: both at word boundaries, or a fill's halfword twice
      logic [15:0] h0, h1; logic [31:0] sa1;
      if (j_wn + 2 > j_n) $fatal(1, "PAIR_PAST_END unit %0d of %0d", j_wn, j_n);
      if (da[1] || j_dc != 0) $fatal(1, "PAIR_DST unit %0d dst %h", j_wn, da);
      sa1 = stepa(j_src, j_sc, j_wn + 1, j_sz); h0 = sa[1] ? sw[31:16] : sw[15:0];
      h1 = sa1[1] ? 16'(sh_rd(sa1 >> 2) >> 16) : 16'(sh_rd(sa1 >> 2)); exp_ = {h1, h0}; ebe = 4'hF; j_wn++; pairs++;
    end else begin exp_ = sa[1] ? {sw[31:16], sw[31:16]} : {sw[15:0], sw[15:0]}; ebe = da[1] ? 4'b1100 : 4'b0011; end
    if (dq_a[31:2] != da[31:2] || dq_be != ebe)
      $fatal(1, "WRITE_ADDR unit %0d: got %h be %b, want %h be %b", j_wn, dq_a, dq_be, da, ebe);
    for (int b = 0; b < 4; b++) if (ebe[b] && dq_d[b*8 +: 8] !== exp_[b*8 +: 8]) begin
      $display("DATA_MISMATCH unit %0d src %h dst %h: got %h want %h", j_wn, sa, da, dq_d, exp_); j_errors++; break;
    end
    begin logic [31:0] w; w = sh_rd(da >> 2); for (int b = 0; b < 4; b++) if (ebe[b]) w[b*8 +: 8] = exp_[b*8 +: 8]; shadow[da >> 2] = w; end
    j_wn++;
  end

  // the destination model's word at a CPU address (after the run and the FIFO's drain)
  function automatic logic [31:0] model_rd(input logic [31:0] a);
    case (a[31:24])
      8'h02: return mainmem[a[21:2]];
      8'h05: return palmem[a[10:2]];
      8'h07: return oammem[a[10:2]];
      8'h06: return vmem[a[23] ? a[19:2] : {3'd0, a[16:2]}];      // (0x06000000: LOAD's bank A)
      default: return iomem[a[11:2]];
    endcase
  endfunction

  // ---------------- the traffic hash and mmwait (per run, from its start)
  logic [31:0] tr_h = 0; integer tr_t0 = 0, mmwait = 0;
  function automatic logic [31:0] mix(input logic [31:0] h, input logic [31:0] v);
    return {h[26:0], h[31:27]} ^ (v * 32'h9E37_79B1) ^ 32'h7F4A_7C15;
  endfunction
  always @(posedge clk) if (!rst) begin
    logic [31:0] h; h = tr_h;
    if (mr_req) h = mix(mix(mix(h, 32'(cyc - tr_t0)), {mr_we, mr_n8, mr_be, 4'd1, 2'd0, mr_addr}), mr_wdata);
    if (vm_req) h = mix(mix(mix(h, 32'(cyc - tr_t0)), {vm_we, vm_blk, vm_be, 4'd2, 3'd0, vm_addr}), vm_wdata);
    if (io_req) h = mix(mix(mix(h, 32'(cyc - tr_t0)), {io_we, io_be, 4'd3, 1'b0, io_addr}), io_wdata);
    if (mon_we) h = mix(mix(mix(h, 32'(cyc - tr_t0)), mon_addr), mon_wdata);
    if (dm_ack) h = mix(h, 32'(cyc - tr_t0));
    tr_h <= h;
    if (dm_req && !dm_we && dm_addr[31:24] == 8'h02 && dm_dst[31:24] == 8'h02 && u_fab.st == u_fab.S_IDLE
        && !u_fab.sd_busy && !u_fab.ra_busy && !u_fab.grant[0]) mmwait <= mmwait + 1;
  end

  function automatic bit own_left();
    foreach (fa[i]) if (fa[i] >= 0) return 1;
    return 0;
  endfunction
  // ---------------- runs
  integer total_err = 0, rn_t = 0, pl_g = -1, pl_n = 0, pl_w = 0;
  always @(negedge clk) if (CPU9 == 0 && pl_g >= 0) begin        // (+poll)
    if (c_rq[0] && pl_a) begin c_rq[0] = 0; pl_w = pl_g; pl_n++; end
    else if (!c_rq[0] && pl_w > 1) pl_w--;
    else if (!c_rq[0] && j_live) begin c_rq[0] = 1; c_wr[0] = 0; c_ad[0] = 32'h0400_00DC; c_en[0] = 4'hF; end
  end
  logic pl_a = 0; always @(posedge clk) pl_a <= c_ak[0];
  task automatic run(input string name, input logic [31:0] src, input logic [31:0] dst, input integer n, input integer sz,
                     input integer sc, input integer dc, input integer ds_x100, input integer pk_x100, input bit timed);
    integer t0, t1, x100; logic [31:0] cnt;
    @(negedge clk);
    j_src = src; j_dst = dst; j_n = n; j_sz = sz; j_sc = sc; j_dc = dc; j_wn = 0; j_errors = 0; j_live = 1; pairs = 0;
    regfile[j7 ? 19 : 3] = {dst, src};
    cnt = 32'h8000_0000 | (sz == 4 ? 32'h0400_0000 : 0) | (32'(sc) << 23) | (32'(dc) << 21) | 32'(n);
    regfile[j7 ? 23 : 7] = {32'd0, cnt}; cnt_data = cnt; cnt_we = 1; t0 = cyc; tr_t0 = cyc; tr_h = 0; mmwait = 0;
    @(negedge clk); cnt_we = 0;
    do @(posedge clk); while ((en_q & (c0_on ? 8'hFE : 8'hFF)) != 0 || busy != 0 || dbg_run != 0);
    t1 = cyc; rn_t = t1 - t0;
    // nds_vram's posted words must be in VRAM before the check: none in its buffers or in the FIFO for 64 clocks (under LOAD
    // the FIFO never empties and a word waits far longer than an idle one)
    begin integer q, g; q = 0; g = 0;
      while (q < 64) begin
        @(negedge clk); q = own_left() || u_vram.wb_busy ? 0 : q + 1; g++;
        if (g > 200000) $fatal(1, "%s: the posted words never left", name);
      end
    end
    repeat (dst[31:24] == 8'h04 ? 900 : 400) @(negedge clk);      // (SS_Q's queue drains)
    if (CPU9 == 0) vis_check(name, j_errors);      // (CPU9: the ARM9 writes VRAM on)
    if (j_wn != n) $fatal(1, "%s: %0d writes of %0d", name, j_wn, n);
    for (int u = 0; u < n; u++) begin
      logic [31:0] da, m, s; logic [3:0] ebe;
      da = stepa(dst, dc, u, sz); m = model_rd(da); s = sh_rd(da >> 2);
      if (da[31:24] == 8'h04 && da[11:10] == 2'd0) begin        // the save states' copy of the register
        logic [31:0] k; k = sram[{4'b1000, j7, da[12:2]}];
        for (int b = 0; b < 4; b++) if ((sz == 4 || (b >> 1) == int'(da[1])) && k[b*8 +: 8] !== s[b*8 +: 8]) begin
          $display("SAVE_COPY_MISMATCH %s unit %0d at %h: SRAM %h register %h", name, u, da, k, s); j_errors++; break;
        end
      end
      if (da[31:24] == 8'h03) m = sram[{2'b00, da[15:2]}];        // (the ARM7's WRAM)
      if (da[31:24] == 8'h04 && da[11:9] == 3'b010) continue;     // (the GX port: posted to the engine, no model)
      ebe = sz == 4 ? 4'hF : da[1] ? 4'b1100 : 4'b0011;
      for (int b = 0; b < 4; b++) if (ebe[b] && m[b*8 +: 8] !== s[b*8 +: 8]) begin
        $display("FINAL_MISMATCH %s unit %0d at %h: model %h shadow %h", name, u, da, m, s); j_errors++; break;
      end
    end
    j_live = 0; total_err += j_errors;
    x100 = ((t1 - t0) * 50) / n;     // bus cycles x100 a unit (clk_sys / 2)
    if (timed) $display("ROUTE %-16s %2d-bit n=%4d bench %5d  DS %5d  Pocket %5d  bench/DS %0d.%02d  errors %0d  trace %h  mmwait %0d  pairs %0d  clocks %0d", name, sz*8, n, x100, ds_x100, pk_x100,
                        x100 / ds_x100, (x100 * 100 / ds_x100) % 100, j_errors, tr_h, mmwait, pairs, rn_t);
    else $display("CHECK %-16s %2d-bit n=%4d errors %0d  trace %h  mmwait %0d  pairs %0d", name, sz*8, n, j_errors, tr_h, mmwait, pairs);
  endtask

  // ---------------- WGTEST
  // gold: main RAM as the fabric's masters wrote it, in the order it served them (mon_we). Every CPU read must return it, and
  // main RAM must hold it after the run
  logic [31:0] gold [1 << 20];
  always @(posedge clk) if (!rst && (WGTEST != 0 || CPU9 != 0 || A7TEST != 0) && mon_we && mon_addr[31:24] == 8'h02)
    for (int b = 0; b < 4; b++) if (mon_be[b]) gold[mon_addr[21:2]][b*8 +: 8] = mon_wdata[b*8 +: 8];
  bit wt_on = 0; logic [31:0] wt_lo = 0, wt_hi = 0, ws_lo = 0, ws_hi = 0; int wt_n [2], wt_w [2], wt_bad = 0;      // the run's bytes: wt_lo to wt_hi - 1
  bit wt_in = 0;      // the ARM9 is in a run of stores (its gaps have no request up: the check and the next run's setup wait for its end)
  task automatic wt_cpu(input int c);
    logic [31:0] a, q, d; logic [3:0] be; bit w;
    forever begin
      @(negedge clk);
      if (wt_on && srnd(wt_n[c]) == 0) begin
        a = (wt_lo & ~32'd31) - 32 + 32'(4 * srnd(int'(wt_hi - wt_lo) / 4 + 24)); d = $urandom; be = 4'hF; w = srnd(3) == 0;
        if (w && srnd(2) == 0) be = srnd(2) == 0 ? 4'b0011 : 4'b1100;
        if (w && a + 4 > wt_lo && a < wt_hi) begin       // (a word of the run: only its bytes outside, else a read)
          if (a < wt_lo) be = 4'b0011; else if (a + 2 >= wt_hi) be = 4'b1100; else w = 0;
        end
        if (a + 4 > ws_lo && a < ws_hi) w = 0;             // (nor the run's source: which value it reads would be a race)
        if (!w) be = 4'hF;
        if (c == 0 && A9WG != 0 && srnd(4) == 0) begin
          // a run of the ARM9's word stores (STM, an evicted line or its half), outside the DMA's run and its source; then words of
          // the same lines read back, one of them the ARM9's line buffer's
          logic [31:0] ra; int rn; wt_in = 1;
          case (srnd(4)) 0: rn = 8; 1: rn = 4; 2: rn = 16; default: rn = 1 + int'(srnd(20)); endcase
          ra = wt_hi + 32'(4 * (8 + srnd(48))); if (srnd(4) != 0) ra[3:0] = 4'd0; if (srnd(2) == 0) ra[4] = 1'b0;
          if (srnd(3) == 0) cpu_acc(0, 0, ra + 32'(4 * srnd(8)), 4'hF, 0, q);          // (its line into the line buffer first)
          if (!(ra + 32'(4 * rn) > ws_lo && ra < ws_hi)) begin
            for (int i = 0; i < rn; i++) begin cpu_acc(0, 1, ra + 32'(4 * i), 4'hF, $urandom, q); if (srnd(24) == 0) repeat (srnd(24)) @(negedge clk); end
            wt_runs++;
            for (int i = 0; i < int'(srnd(4)); i++) begin
              a = (ra & ~32'd31) + 32'(4 * srnd(rn + 7)); cpu_acc(0, 0, a, 4'hF, 0, q);
              if (q !== gold[a[21:2]]) begin wt_bad++; if (wt_bad < 9) $display("DATA_MISMATCH WGTEST after a store run: %h reads %h, written %h", a, q, gold[a[21:2]]); end
            end
          end
          w = 0; a = ra & ~32'd31; be = 4'hF; wt_in = 0;
        end
        cpu_acc(c, w, a, be, d, q); wt_w[c]++;
        if (!w && q !== gold[a[21:2]]) begin wt_bad++; if (wt_bad < 9) $display("DATA_MISMATCH WGTEST cpu %0d reads %h: %h, written %h", c, a, q, gold[a[21:2]]); end
      end
    end
  endtask
  int cp_dbg = 0, cp_n = 0; initial void'($value$plusargs("dbg9=%d", cp_dbg));      // +dbg9=N: the first N answers on the ARM9's port
`ifdef TB_TRC9           // (needs CPU9)
  integer tr_n = 0;      // +trc9=N: N clocks of the ARM9's way to main RAM, from its cp_dbg'th answer on
  always @(posedge clk) if (!rst && cp_n >= cp_dbg && cp_dbg != 0 && tr_n < 90 && $test$plusargs("trc9")) begin tr_n++;
    $display("TRC %0d rq %b ad %h ans %b | st %0d ea %b fw %0d | mr %b%b rv %b | a9 st %0d pc %0d | b_rv %b fab st %0d ad %h bs_l %b | w %b %h ok %b vq %0d vz %b", cyc, m_rq, m_ad[11:0], c_ak[0], u_fab.st, u_fab.ea, u_fab.fw, mr_req, mr_ack, mr_rvalid, g_cpu9.u_cpu.u_mem9.st, g_cpu9.u_cpu.u_mem9.pc, b_rv, u_fab.st, u_fab.addr[11:0], u_fab.bs_l, g_cpu9.u_cpu.u_mem9.wq_e, g_cpu9.u_cpu.u_mem9.w_addr[11:0], g_cpu9.u_cpu.u_mem9.d_ok, g_cpu9.u_cpu.u_mem9.vq, g_cpu9.u_cpu.u_mem9.vz); end
`endif
  always @(posedge clk) if (!rst && cp_n < cp_dbg && m_rq && (c_ak[0] || b_rv)) begin cp_n++; $display("DBG9 %0d %s%s %h be %b %h", cyc, m_wr ? "W" : "R", m_n8 ? "8" : " ", m_ad, m_en, m_wr ? m_wd : c_rd0); end
  // CPU9: the ARM7 reads the ARM9's lines, main RAM's order (gold), and writes and reads words of its own
  bit cp_q = 0; initial cp_q = $test$plusargs("quiet");      // +quiet: no ARM7
  initial if (CPU9 != 0) forever begin
    logic [31:0] a, q, d; bit w; @(negedge clk);
    if (!rst9 && !cp_done && !cp_q && srnd(48) == 0) begin
      w = srnd(4) == 0; d = $urandom;
      a = w || srnd(4) == 0 ? 32'h0234_0000 + 32'(4 * srnd(64)) : (srnd(2) == 0 ? 32'h0243_0000 : srnd(2) == 0 ? 32'h0202_0000 : 32'h0204_0000) + 32'(4 * srnd(1024));
      cpu_acc(1, w, a, 4'hF, d, q); cp_n7++;
      if (!w && q !== gold[a[21:2]]) begin cp_bad++; if (cp_bad < 9) $display("DATA_MISMATCH CPU9 the ARM7 reads %h: %h, written %h", a, q, gold[a[21:2]]); end
    end
  end
  task automatic cpu9_test;
    string img; int t, k, nd; nd = 0;
    if (!$value$plusargs("img9=%s", img)) $fatal(1, "CPU9 without +img9");
    $readmemh(img, cp_im); for (int i = 0; i < 65536; i++) mainmem[i] = cp_im[32'h2_0000 + i];         // (mkhex.py: {address bits 27:24, 17:2})
    for (int i = 0; i < 65536; i++) shadow[32'h0080_0000 + 32'(i)] = mainmem[i];
    for (int i = 0; i < (1 << 20); i++) gold[i] = mainmem[i];
    if ($test$plusargs("ld9")) ld_on = 1;                          // +ld9 (with LOAD): the display's traffic beside the program
    if ($test$plusargs("bga")) vcnt[7:0] = 8'h81;                   // bank A as engine A's BG (0x06000000)
    @(negedge clk); rst9 = 0; t = cyc;
    if (!$test$plusargs("nodma")) while (!cp_done) begin             // DMAs around it: main RAM to VRAM, VRAM to main RAM, main RAM to main RAM
      repeat (srnd(600)) @(negedge clk); k = int'(srnd(3)); nd++;
      run("cpu9", k == 1 ? 32'h0682_0000 + 32'(4 * srnd(4096)) : 32'h0210_0000 + 32'(4 * srnd(4096)), k == 0 ? 32'h0684_0000 + 32'(4 * srnd(4096)) : 32'h0220_0000 + 32'(4 * srnd(4096)), 1 + int'(srnd(300)), srnd(2) == 0 ? 2 : 4, 0, 0, 1, 1, 0);
    end
    while (!cp_done) begin @(negedge clk); if (cyc - t > 20000000) $fatal(1, "CPU9 no exit code"); end
    t = cp_t - t; repeat (2000) @(negedge clk);
    if ($test$plusargs("snrace")) for (int i = 0; i < (1 << 20); i++) if (mainmem[i] !== gold[i])
      $display("SNRACE %h: sound %b we %b addr %h data %h, side path %0d, memory %h", 32'h0200_0000 + 32'(4 * i), sn_rq, sn_w, sn_a, sn_d, u_fab.sd_st, mainmem[i]);
    sn_stop = 1; while (sn_rq) @(negedge clk);
    repeat (8) @(negedge clk);
    for (int i = 0; i < (1 << 20); i++) if (mainmem[i] !== gold[i]) begin cp_bad++; if (cp_bad < 9) $display("DATA_MISMATCH CPU9 main RAM %h: %h, written %h", 32'h0200_0000 + 32'(4 * i), mainmem[i], gold[i]); end
    total_err += cp_bad;
    $display("CPU9 at=%0d", ds_t0);
    $display("CPU9 result=%08x clocks=%0d stores=%0d back_to_back=%0d arm7=%0d dmas=%0d blocks8=%0d blocks4=%0d single=%0d errors=%0d", cp_res, t, cp_w, cp_b2b, cp_n7, nd, n_blk, n_b4, n_one, total_err);
  endtask
  logic [31:0] cp_im [1 << 21]; int cp_t = 0; always @(posedge clk) if (!cp_done) cp_t = cyc;
  // sound: whole words, read mostly
  int wt_pre = 0, wt_runs = 0, wt_sn = 0, wt_sd = 0; always @(posedge clk) if (sn_ack && u_fab.sd_st != u_fab.SD_IDLE) wt_sd++;       // (wt_sd: on the side path)
  initial if (WGTEST != 0) forever begin
    logic [31:0] a; bit w;
    @(negedge clk);
    if (wt_on && srnd(wt_n[0] / 2 + 2) == 0) begin
      a = (wt_lo & ~32'd31) - 32 + 32'(4 * srnd(int'(wt_hi - wt_lo) / 4 + 24)); w = srnd(4) == 0 && (a + 4 <= wt_lo || a >= wt_hi) && (a + 4 <= ws_lo || a >= ws_hi);
      sn_addr = a; sn_we = w; sn_wdata = $urandom; sn_req = 1;
      do @(posedge clk); while (!sn_ack);
      if (!w && sn_rdata !== gold[a[21:2]]) begin wt_bad++; if (wt_bad < 9) $display("DATA_MISMATCH WGTEST sound reads %h: %h, written %h", a, sn_rdata, gold[a[21:2]]); end
      wt_sn++; @(negedge clk); sn_req = 0;
    end
  end
  // in half the runs, at a random moment: channel 0 (HBlank mode, ahead of channel 3) copies words of the run's own destination to
  // the palette, so its reads and read-ahead meet the line being gathered; the words are checked as in two_ch
  int wt_c0 = 0, wt_ch = 0;
  initial if (WGTEST != 0) wt_cpu(0);
  initial if (WGTEST != 0) wt_cpu(1);
  // PACE: the ARM9's stores alone, as arm9_mem sends them (its write buffer: a clock between a word's ack and the next request; an
  // evicted line: none), then with ARM7 loads from other lines beside them: clocks a line of 8, and how long an ARM7 load waits
  bit pc_on = 0; int pc_n = 0, pc_s = 0, pc_m = 0;
  initial if (WGTEST != 0) forever begin
    int t; logic [31:0] q; @(negedge clk);
    if (pc_on) begin
      repeat (srnd(60)) @(negedge clk);
      if (pc_on) begin          // (again: wg_test's ARM7 has the port once pc_on is 0)
        t = cyc; cpu_acc(1, 0, 32'h0238_0000 + 32'(32 * srnd(8192)), 4'hF, 0, q); t = cyc - t; pc_n++; pc_s += t; if (t > pc_m) pc_m = t;
      end
    end
  end
  task automatic a9_pace;
    logic [31:0] q; int t;
    for (int k = 0; k < 10; k++) begin             // k: the pattern's bits; two and more: 4 words from a line's start, one word a line
      int gap, words; string nm;
      gap = k == 1 || k == 6 ? 0 : 1; words = k % 5 == 2 ? 4 : k % 5 == 3 ? 1 : k % 5 == 4 ? 3 : 8;
      nm = k % 5 == 0 ? "STM of 8" : k % 5 == 1 ? "evicted line" : k % 5 == 2 ? "4 words a line" : k % 5 == 3 ? "1 word a line" : "3 words a line";
      pc_n = 0; pc_s = 0; pc_m = 0; pc_on = k > 4; repeat (100) @(negedge clk); t = cyc;
      for (int l = 0; l < 256; l++) for (int w = 0; w < words; w++) begin
        cpu_acc(0, 1, 32'h0220_0000 + 32'(32 * l + 4 * w), 4'hF, $urandom, q); if (gap != 0) @(negedge clk);
      end
      t = cyc - t; pc_on = 0; while (c_rq != 0) @(negedge clk); repeat (200) @(negedge clk);
      if (k < 5) $display("CHECK PACE A9_WG=%0d %-15s: %0.2f clk_sys a line, %0.2f system cycles", A9WG, nm, real'(t) / 256, real'(t) / 512);
      else $display("CHECK PACE A9_WG=%0d %-15s: %0.2f clk_sys a line beside %0d ARM7 loads, which wait %0.1f, at most %0d", A9WG, nm, real'(t) / 256, pc_n, real'(pc_s) / pc_n, pc_m);
    end
  endtask
  // the read-ahead beside gathered words: it runs only while a DMA's units go elsewhere than main RAM, so the runs of wg_test never
  // meet it. The ARM9 writes a part of one of the source's first lines, and the DMA starts at once, into VRAM or the palette
  // While it runs the ARM9 writes on, 32 bytes or more ahead of the unit being moved: every such word was taken before the DMA's unit
  // reads it, so the DMA must move the new one, from main RAM, the gathered words or a line already read ahead
  bit rs_on = 0, rs_in = 0; int rs_n = 0;
  initial if (WGTEST != 0) forever begin
    logic [31:0] a, q; int m; @(negedge clk);
    if (rs_on && j_live && j_wn > 0 && srnd(12) == 0) begin
      rs_in = 1; m = 1 + int'(srnd(4)); a = ((j_src + 32'(j_wn * j_sz)) & ~32'd3) + 32'(32 + 4 * srnd(20)); if (srnd(3) != 0) a[3:0] = 4'd0;
      if (a < ((j_src + 32'(j_wn * j_sz)) & ~32'd3) + 32) a += 16;
      for (int i = 0; i < m && a + 4 <= j_src + 32'(j_n * j_sz); i++) begin
        if (a < j_src + 32'(j_wn * j_sz) + 24) break;
        cpu_acc(0, 1, a, 4'hF, $urandom, q); shadow[a >> 2] = gold[a[21:2]]; rs_n++; a += 4;
      end
      rs_in = 0;
    end
  end
  task automatic ra_test;
    logic [31:0] src, dst, pa, q; int n, sz, pn, e0; e0 = total_err;
    for (int t = 0; t < 600; t++) begin
      sz = srnd(2) == 0 ? 2 : 4; n = 24 + int'(srnd(200)); src = 32'h0211_0000 + 32'(sz * srnd(2048));
      dst = srnd(2) == 0 ? 32'h0683_0000 + 32'(sz * srnd(1024)) : 32'h0500_0000 + 32'(sz * srnd(32));
      pa = (src & ~32'd31) + 32'(32 * srnd(4)) + (srnd(3) == 0 ? 32'd16 : 32'd0); pn = 1 + int'(srnd(pa[4] ? 3 : 7));
      if (srnd(2) == 0) for (int i = 0; i < 8; i++) cpu_acc(0, 0, pa ^ 32'(32 * srnd(2)), 4'hF, 0, q);       // (its lines in the line buffers first)
      pc_on = srnd(3) == 0;
      for (int i = 0; i < pn; i++) begin cpu_acc(0, 1, pa + 32'(4 * i), 4'hF, $urandom, q); shadow[(pa >> 2) + 32'(i)] = gold[pa[21:2] + 20'(i)]; end
      repeat (srnd(6)) @(negedge clk);
      rs_on = srnd(4) != 0; run("ra", src, dst, n, sz, 0, 0, 1, 1, 0);
      rs_on = 0; pc_on = 0; while (c_rq != 0 || rs_in) @(negedge clk);
    end
    $display("CHECK RATEST 600 DMAs to VRAM and the palette from a source just written, %0d words written ahead of them, errors %0d", rs_n, total_err - e0);
  endtask
`ifdef WGDBG
  always @(posedge clk) if (cyc > 0 && !rst) begin
    if (mon_we && mon_addr[23:5] == 19'(32'h0230_1d60 >> 5)) $display("DBG %0d mon_we %h be %h %h mst %0d", cyc, mon_addr, mon_be, mon_wdata, u_fab.mst);
    if (u_fab.st == u_fab.S_GO && u_fab.addr[23:5] == 19'(32'h0230_1d60 >> 5)) $display("DBG %0d S_GO mst %0d we %b addr %h gn %0d gt %h take %b wait %b lbhit %b lbv %b pw %b", cyc, u_fab.mst, u_fab.we, u_fab.addr, u_fab.gn, {u_fab.gt, 5'd0}, u_fab.wg_take, u_fab.wg_wait, u_fab.lb_hit, u_fab.lb_v, u_fab.pw_v);
    if (mr_req && mr_ack && mr_addr[21:5] == 17'(32'h0230_1d60 >> 5)) $display("DBG %0d mr we %b addr %h n8 %b w4 %b own pw %b sd %0d ra %0d", cyc, mr_we, {mr_addr, 2'b0}, mr_n8, mr_w4, u_fab.pw_v, u_fab.sd_st, u_fab.ra_st);
    if (c_ak[1] && c_ad[1][23:5] == 19'(32'h0230_1d60 >> 5)) $display("DBG %0d ARM7 ack we %b %h %h", cyc, c_wr[1], c_ad[1], c_rd1);
    if (c_ak[0] && c_ad[0][23:5] == 19'(32'h0230_1d60 >> 5)) $display("DBG %0d ARM9 ack we %b %h %h", cyc, c_wr[0], c_ad[0], c_rd0);
  end
`endif
  task automatic wg_test;
    logic [31:0] src, dst; int n, sz, sc, dc, k;
    for (int i = 0; i < (1 << 20); i++) gold[i] = mainmem[i];
    for (int t = 0; t < 1500; t++) begin
      sz = srnd(2) == 0 ? 2 : 4; n = 1 + int'(srnd(srnd(3) == 0 ? 200 : 40)); sc = 0; dc = srnd(12) == 0 ? 1 : srnd(16) == 0 ? 2 : 0;
      dst = 32'h0230_0000 + 32'(sz * srnd(4096)) + 32'h800; if (srnd(2) == 0) dst[4:0] = 0;
      k = int'(srnd(5));
      if (k == 0) begin src = 32'h0400_00E8; sc = 2; end
      else if (k == 1) src = 32'h0680_0000 + 32'(sz * srnd(4096));
      else if (k == 2) src = 32'h0210_0000 + 32'(sz * srnd(4096));
      else if (k == 3) src = dst - 32'(sz * (1 + srnd(24)));                       // reads what it wrote
      else src = dst + 32'(sz * srnd(24));
      wt_lo = dc == 1 ? dst - 32'(sz * (n - 1)) : dst; wt_hi = dc == 0 ? dst + 32'(sz * n) : dst + 32'(sz);
      ws_lo = src[31:24] == 8'h02 ? src : 0; ws_hi = src[31:24] == 8'h02 ? src + 32'(sz * n) : 0;
      wt_n[0] = 4 + int'(srnd(200)); wt_n[1] = 4 + int'(srnd(200)); wt_on = srnd(4) != 0;
      wt_c0 = dc == 0 && sz * n >= 72 && srnd(2) == 0 ? 1 : 0;
      if (wt_c0 != 0) begin
        logic [31:0] cnt;
        c0_len = 1 + int'(srnd(16)); c0_n = 0; c0_src = ((dst + 3) & ~32'd3) + 32'(4 * srnd((sz * n - 4) / 4 - c0_len > 0 ? (sz * n - 4) / 4 - c0_len : 1));
        regfile[0] = {32'h0500_0000, c0_src}; cnt = 32'h8000_0000 | 32'h1000_0000 | 32'h0400_0000 | (32'd3 << 21) | 32'(c0_len);
        regfile[4] = {32'd0, cnt}; cnt_ch = 0; cnt_data = cnt; @(negedge clk); cnt_we = 1; @(negedge clk); cnt_we = 0; repeat (20) @(negedge clk); cnt_ch = 3;
        c0_on = 1; c0_dly = 12 + int'(srnd(6 * n + 20));
      end
      // a game fills its buffer and starts the DMA at once: the ARM9's last words, part of a line, are still gathered when the DMA
      // reads ahead (its first line, or the 64 bytes around it)
      if (A9WG != 0 && k >= 2 && wt_c0 == 0 && srnd(2) == 0) begin
        logic [31:0] pa, q; bit o; int pn; o = wt_on; wt_on = 0;
        pa = (src & ~32'd31) + 32'(32 * srnd(3)) + (srnd(3) == 0 ? 32'd16 : 32'd0); pn = 1 + int'(srnd(pa[4] ? 3 : 7));
        for (int i = 0; i < pn; i++) begin
          cpu_acc(0, 1, pa + 32'(4 * i), 4'hF, $urandom, q); shadow[(pa >> 2) + 32'(i)] = gold[pa[21:2] + 20'(i)];
        end
        wt_pre++; repeat (srnd(6)) @(negedge clk); wt_on = o;
      end
      run("wg", src, dst, n, sz, sc, dc, 1, 1, 0);
      if (wt_c0 != 0) begin
        while (c0_dly >= 0 || en_q != 0 || busy != 0 || dbg_run != 0) @(negedge clk);
        repeat (60) @(negedge clk); c0_on = 0; wt_ch += c0_n;
        if (c0_n != c0_len) begin $display("DATA_MISMATCH WGTEST channel 0: %0d words of %0d", c0_n, c0_len); wt_bad++; end
      end
      wt_on = 0; while (c_rq != 0 || sn_req || wt_in) @(negedge clk); repeat (60) @(negedge clk);
      for (logic [31:0] a = wt_lo - 128; a < wt_hi + (A9WG != 0 ? 512 : 128); a += 4) if (mainmem[a[21:2]] !== gold[a[21:2]]) begin
        wt_bad++; if (wt_bad < 9) $display("DATA_MISMATCH WGTEST run %0d (%h -> %h, %0d of %0d, src %0d dst %0d) at %h: main RAM %h, written %h", t, src, dst, n, sz, sc, dc, a, mainmem[a[21:2]], gold[a[21:2]]);
      end
      for (logic [31:0] a = wt_lo - 128; a < wt_hi + (A9WG != 0 ? 512 : 128); a += 4) shadow[a >> 2] = gold[a[21:2]];      // (the CPUs' words: the next run's source)
    end
    total_err += wt_bad;
    $display("CHECK WGTEST: %0d and %0d CPU accesses, %0d of sound (%0d on the side path), %0d words of channel 0, %0d block writes, %0d of 4 words, %0d single writes, errors %0d", wt_w[0], wt_w[1], wt_sn, wt_sd, wt_ch, n_blk, n_b4, n_one, wt_bad);
    if (A9WG != 0) $display("CHECK WGTEST: %0d ARM9 store runs, %0d into a DMA's source right before it", wt_runs, wt_pre);
    if ((A9WG & 2) != 0 && n_b4 < 200) begin $display("DATA_MISMATCH WGTEST: 4-word blocks never exercised"); total_err++; end
    if (WG != 0 && n_blk < 500 || wt_w[0] < 1000 || wt_w[1] < 1000) begin $display("DATA_MISMATCH WGTEST never exercised"); total_err++; end
  endtask

  // ---------------- SSTEST
  int unsigned ss_r = 32'h2468_ACE1;
  function automatic int unsigned srnd(input int unsigned m); ss_r = ss_r * 1664525 + 1013904223; return (ss_r >> 8) % m; endfunction
  logic [31:0] kc [4096];                                       // what each copy must hold: {cpu, address bits 12:2}
  task automatic cpu_acc(input int c, input bit w, input logic [31:0] a, input logic [3:0] be, input logic [31:0] d, output logic [31:0] q);
    c_rq[c] = 1; c_wr[c] = w; c_ad[c] = a; c_en[c] = be; c_wd[c] = d;
    do @(posedge clk); while (!c_ak[c]);
    q = c == 0 ? c_rd0 : c_rd1; @(negedge clk); c_rq[c] = 0;
  endtask
  // VSTEST: the ARM9's stores into VRAM (words, halves, bytes, which the DS drops; runs and single ones, mapped and unmapped) against
  // a copy of what they should leave, read back at random and at the end, with the ARM7 and sound in main RAM beside them; every store
  // must also give nds_top's write pulse (vc_wr) once. First the pace: runs of 8 words, as arm9_mem's write buffer sends them
  logic [31:0] vgold [4096]; int vs_st = 0, vs_pl = 0; bit vs_on = 0;
  always @(posedge clk) if (!rst && VSTEST != 0) vs_pl += int'((vc_req && vc_we && vc_ack) || vc_wpost);
  initial if (VSTEST != 0) forever begin logic [31:0] q; @(negedge clk); if (vs_on && srnd(24) == 0) cpu_acc(1, 0, 32'h0230_0000 + 32'(4 * srnd(4096)), 4'hF, 0, q); end
  initial if (VSTEST != 0) forever begin
    @(negedge clk);
    if (vs_on && srnd(40) == 0) begin sn_addr = 32'h0231_0000 + 32'(4 * srnd(4096)); sn_we = 0; sn_req = 1; do @(posedge clk); while (!sn_ack); @(negedge clk); sn_req = 0; end
  end
  task automatic vs_rd(input int i, input string nm);
    logic [31:0] q; cpu_acc(0, 0, 32'h0680_0000 + 32'(4 * i), 4'hF, 0, q);
    if (q !== vgold[i]) begin total_err++; if (total_err < 9) $display("DATA_MISMATCH VSTEST %s word %0d: %h, stored %h", nm, i, q, vgold[i]); end
  endtask
  task automatic vs_test;
    logic [31:0] q, d; int t, i, n; logic [3:0] be;
    for (int k = 0; k < 4096; k++) begin cpu_acc(0, 0, 32'h0680_0000 + 32'(4 * k), 4'hF, 0, q); vgold[k] = q; end
    t = cyc;
    for (int l = 0; l < 128; l++) begin
      for (int w = 0; w < 8; w++) begin d = $urandom; vgold[8 * l + w] = d; cpu_acc(0, 1, 32'h0680_0000 + 32'(32 * l + 4 * w), 4'hF, d, q); vs_st++; @(negedge clk); end
      repeat (40) @(negedge clk);
    end
    t = cyc - t - 128 * 40; $display("CHECK VSTEST VRP=%0d STM of 8 to VRAM: %0.2f clk_sys, %0.2f system cycles", VRP, real'(t) / 128, real'(t) / 256);
    // single loads: one word after the other in a line (hits), a new line each time, a halfword's word just stored
    for (int m = 0; m < 3; m++) begin
      repeat (400) @(negedge clk); t = 0;
      for (int l = 0; l < 256; l++) begin
        i = m == 0 ? l : (l * 8) % 4096;
        if (m == 2) begin d = $urandom; vgold[i] = d; cpu_acc(0, 1, 32'h0680_0000 + 32'(4 * i), 4'hF, d, q); vs_st++; repeat (3) @(negedge clk); end
        n = cyc; vs_rd(i, "alone"); t += cyc - n; repeat (m == 2 ? 40 : 3) @(negedge clk);
      end
      $display("CHECK VSTEST VRP=%0d single loads, %s: %0.2f clk_sys", VRP, m == 0 ? "a line's words" : m == 1 ? "a new line each" : "a word just stored", real'(t) / 256);
    end
    // loads of every region in turn, from VRAM's banks and beside them, each right after the other
    for (int k = 0; k < 6000; k++) begin
      i = int'(srnd(512)); n = int'(srnd(7));
      if (n < 3) vs_rd(srnd(4) != 0 ? i : int'(srnd(4096)), "between other regions");
      else begin
        cpu_acc(0, 0, (n == 3 ? 32'h0500_0000 : n == 4 ? 32'h0700_0000 : n == 5 ? 32'h0230_0000 : 32'h0689_8000) + 32'(4 * i), 4'hF, 0, q);
        d = n == 3 ? palmem[i] : n == 4 ? oammem[i] : n == 5 ? mainmem[20'(32'h0230_0000 >> 2) + 20'(i)] : 32'd0;
        if (q !== d) begin total_err++; if (total_err < 9) $display("DATA_MISMATCH VSTEST region %0d word %0d: %h, want %h", n, i, q, d); end
      end
      if (srnd(3) == 0) repeat (srnd(12)) @(negedge clk);
    end
    vs_on = 1;
    for (int k = 0; k < 12000; k++) begin
      i = int'(srnd(4096)); n = srnd(3) == 0 ? 1 + int'(srnd(12)) : 1;
      for (int w = 0; w < n && i + w < 4096; w++) begin
        d = $urandom; case (srnd(8)) 0, 1: be = 4'b0011; 2, 3: be = 4'b1100; 4: be = 4'(1 << srnd(4)); default: be = 4'hF; endcase
        cpu_acc(0, 1, srnd(16) == 0 ? 32'h0689_8000 + 32'(4 * w) : 32'h0680_0000 + 32'(4 * (i + w)), be, d, q);
        if (c_ad[0][23:15] == 9'h100) for (int b = 0; b < 4; b++) if (be[b] && be != 4'h1 && be != 4'h2 && be != 4'h4 && be != 4'h8) vgold[i + w][8 * b +: 8] = d[8 * b +: 8];
        if (be == 4'hF || be == 4'h3 || be == 4'hC) vs_st++;                                      // (a byte is dropped: no pulse)
        repeat (srnd(2) == 0 ? 1 : srnd(6)) @(negedge clk);
      end
      if (srnd(2) == 0) vs_rd(srnd(2) == 0 ? i : i ^ int'(srnd(16)), "read back");
      if (srnd(3) == 0) repeat (srnd(30)) @(negedge clk);
    end
    vs_on = 0; repeat (400) @(negedge clk);
    for (int k = 0; k < 4096; k++) vs_rd(k, "at the end");
    if (vs_pl != vs_st) begin total_err++; $display("DATA_MISMATCH VSTEST %0d write pulses for %0d stores", vs_pl, vs_st); end
    $display("CHECK VSTEST %0d stores, %0d pulses", vs_st, vs_pl);
  endtask
  // BLKTEST: ARM9 block reads (a9_n8) from palette, OAM, VRAM (hit, miss, unmapped) and main RAM, each checked against the same words
  // read one by one after it; stores into and beside the block before it, the ARM7 and sound in main RAM meanwhile
  bit bt_on = 0; int bt_n [5], bt_c [5];
  initial if (BLKTEST != 0) forever begin @(negedge clk); ob_busy = bt_on && srnd(3) == 0; end
  initial if (BLKTEST != 0) forever begin
    logic [31:0] q; @(negedge clk);
    if (bt_on && srnd(24) == 0) cpu_acc(1, 0, 32'h0230_0000 + 32'(4 * srnd(4096)), 4'hF, 0, q);
  end
  initial if (BLKTEST != 0) forever begin
    @(negedge clk);
    if (bt_on && srnd(40) == 0) begin
      sn_addr = 32'h0231_0000 + 32'(4 * srnd(4096)); sn_we = 0; sn_req = 1; do @(posedge clk); while (!sn_ack); @(negedge clk); sn_req = 0;
    end
  end
  task automatic blk_rd(input logic [31:0] a, output logic [31:0] w [8], output int k, output int t, output int gp);
    k = 0; t = 0; gp = 0; c_rq[0] = 1; c_wr[0] = 0; c_ad[0] = a; c_en[0] = 4'hF; b_n8 = 1;
    forever begin
      @(posedge clk); t++;
      if (b_rv) begin if (k < 8) w[k] = c_rd0; k++; end else if (k != 0) gp++;       // (gp: empty clocks between the first word and the last)
      if (c_ak[0]) break;
      if (t > 3000) $fatal(1, "BLK_HANG %h after %0d words", a, k);
    end
    @(negedge clk); c_rq[0] = 0; b_n8 = 0;
  endtask
  task automatic blk_test(input bit quiet);
    logic [31:0] a, q, w [8]; int r, k, t, n, gp, bg [5]; string nm [5];
    nm = '{"palette", "OAM", "VRAM", "VRAM unmapped", "main RAM"};
    foreach (bt_n[i]) begin bt_n[i] = 0; bt_c[i] = 0; bg[i] = 0; end
    bt_on = !quiet; a = 0;
    for (int i = 0; i < (quiet ? 400 : 12000); i++) begin
      r = int'(srnd(5));
      case (r) 0: a = 32'h0500_0000 + 32'(4 * srnd(512)); 1: a = 32'h0700_0000 + 32'(4 * srnd(512)); 2: a = 32'h0680_0000 + 32'(4 * srnd(4096));
        3: a = 32'h0689_8000 + 32'(4 * srnd(4096)); default: a = 32'h0220_0000 + 32'(4 * srnd(4096)); endcase
      if (quiet) a[4:2] = 3'd0;                                                      // (whole lines, each a miss in VRAM: the rates)
      else if (r < 4) for (int s = int'(srnd(4)); s > 0; s--)
        cpu_acc(0, 1, {a[31:5], 3'(srnd(8)), 2'b00} ^ (srnd(4) == 0 ? 32'h20 : 32'h0), srnd(2) == 0 ? 4'hF : srnd(2) == 0 ? 4'b0011 : 4'b1100, $urandom, q);
      if (!quiet && srnd(3) == 0) cpu_acc(0, 0, a ^ (srnd(2) == 0 ? 32'h20 : 32'h0), 4'hF, 0, q);      // (the line there, or being filled)
      blk_rd(a, w, k, t, gp); bt_n[r]++; if (gp != 0) bg[r]++; bt_c[r] += t; n = 8 - int'(a[4:2]);
      if (r == 4 && !quiet) n = 8;                                                   // (main RAM: the whole line)
      if (k != n) begin total_err++; if (total_err < 9) $display("DATA_MISMATCH BLKTEST %s %h: %0d words, want %0d", nm[r], a, k, n); end
      else if (!quiet) for (int j = 0; j < n; j++) begin
        cpu_acc(0, 0, {a[31:5], a[4:2] + 3'(j), 2'b00}, 4'hF, 0, q);     // (main RAM: from the word asked for round to the one before it)
        if (q !== w[j]) begin total_err++; if (total_err < 9) $display("DATA_MISMATCH BLKTEST %s %h word %0d: %h, alone %h", nm[r], a, j, w[j], q); end
      end
      repeat (srnd(quiet ? 1 : 12) + (quiet ? 60 : 0)) @(negedge clk);
    end
    bt_on = 0; repeat (200) @(negedge clk);
    // the ARM9's LDM: VRAM's words one a clock from the first to the last
    if ((BLK & 2) != 0 && bg[2] + bg[3] != 0) begin total_err++; $display("DATA_MISMATCH BLKTEST %0d VRAM and %0d unmapped blocks with a gap between their words", bg[2], bg[3]); end
    for (int i = 0; i < 5; i++) $display("CHECK BLKTEST BLK=%0d %s %s: %0d blocks, %0d.%02d clk each", BLK, quiet ? "alone, 8 words," : "loaded", nm[i], bt_n[i], bt_c[i] / bt_n[i], bt_c[i] * 100 / bt_n[i] % 100);
  endtask
  // the ARM7 writes word 0 (its own value again) of the line the GX DMA is reading, once the DMA is past it: the line leaves the
  // buffer, and the DMA's next unit must read it again
  logic poke = 0; int npoke = 0;
  initial forever begin
    @(negedge clk);
    if (poke && dm_req && dm_unit && dm_src[31:24] == 8'h02 && dm_src[4:2] >= 3'd3 && srnd(12) == 0) begin
      automatic logic [31:0] q, a = {dm_src[31:5], 5'd0};
      cpu_acc(1, 1, a, 4'hF, mainmem[a[21:2]], q); npoke++; repeat (srnd(60)) @(negedge clk);
    end
  end
  // 600 short GX runs (channel 3), each with one HBlank run of channel 0 at a random moment, from a random word of the lines ahead:
  // the second line of a 64-byte read-ahead, before, while and after it arrives. One channel alone never gets there early: the
  // second line's last word comes 16 clocks after the first line's, and the first line lasts it 32
  int c0_dly = -1;
  always @(negedge clk) begin trig_hb = c0_on && c0_dly == 0; if (trig_hb) c0_fire++; if (c0_dly >= 0) c0_dly--; end
  always @(posedge clk) if (c0_on && dm_req && dm_unit && u_dma.ek == 3'd0) begin
    if (u_fab.ra_busy) c0_ra++;
    if (u_fab.ra_busy && u_fab.ran16 && u_fab.ra_h && dm_src[21:5] == {u_fab.raq[21:6], 1'b1}) c0_half++;
  end
  // hb_run against the trigger and channel 0's words seen at their destination (not against sys_dma's own flops): high from the
  // clock after the trigger until the last word, down at most 8 clocks later, low while only channel 3 runs
  int hb_low = 0, hb_high = 0, hb_on = 0, hb_c3 = 0, hb_tail = 0, hb_f = 0; logic hb_t = 0;
  always @(negedge clk) if (!rst) begin
    if (c0_fire != hb_f) begin hb_f = c0_fire; hb_t = c0_fire != 0; hb_tail = 0; end      // (the trigger is set at this edge or the last: one clock of slack)
    else if (hb_t && c0_n < c0_len) begin hb_on++; if (!hb_run) hb_low++; end
    else if (hb_t && hb_run && hb_tail < 8) hb_tail++;
    else begin hb_t = 0; if (hb_run) hb_high++; if (dbg_run[3]) hb_c3++; end
  end
  // a display list as Burnout sends it: runs of 118 words, each from where the last one ended, 15 clocks after it. wr: the ARM9 writes into
  // the lines ahead between two runs (the word must be the new one). The DS's figure: 16 + 4 clocks a word (docs/results/dma-gxword-20261230)
  task automatic chain(input logic [31:0] base, input bit wr);
    logic [31:0] cnt, s, d, q; int t0, sum, e0, w; sum = 0; e0 = total_err; @(negedge clk);
    for (int r = 0; r < 24; r++) begin
      s = base + 32'(472 * r); j_src = s; j_dst = 32'h0400_0400; j_n = 118; j_sz = 4; j_sc = 0; j_dc = 2; j_wn = 0; j_errors = 0; j_live = 1;
      regfile[3] = {j_dst, s}; cnt = 32'h8440_0000 | 32'd118; regfile[7] = {32'd0, cnt}; cnt_ch = 3; cnt_data = cnt; cnt_we = 1; @(negedge clk); cnt_we = 0;
      while (!busy[0]) @(negedge clk);
      t0 = cyc; while (busy[0]) @(negedge clk);
      if (r != 0) sum += cyc - t0;
      if (wr) begin w = 116 + int'(srnd(12)); d = $urandom; cpu_acc(0, 1, s + 32'(4 * w), 4'hF, d, q); shadow[(s >> 2) + 32'(w)] = d; end
      else repeat (13) @(negedge clk);
      if (j_wn != 118) begin $display("DATA_MISMATCH chain: %0d words of 118", j_wn); total_err++; end
      j_live = 0; total_err += j_errors;
    end
    $display("GXFIFO chain%s: %0d.%0d clk a run of 118 words, the DS about 488, errors %0d", wr ? " with ARM9 writes" : "", sum / 23, sum * 10 / 23 % 10, total_err - e0);
    repeat (900) @(negedge clk);
  endtask
  task automatic two_ch;
    logic [31:0] cnt, b; int t_n;
    c0_fire = 0; c0_half = 0; c0_ra = 0; t_n = 0;
    for (int t = 0; t < 600; t++) begin
      b = 32'h0213_0000 + 32'(256 * t) + 32'(32 * srnd(4));
      @(negedge clk); c0_src = b + 32'(4 * (8 + srnd(40))); c0_n = 0; c0_len = 1 + int'(srnd(8));
      regfile[0] = {32'h0500_0000, c0_src}; cnt = 32'h8000_0000 | 32'h1000_0000 | 32'h0400_0000 | (32'd3 << 21) | 32'(c0_len);
      regfile[4] = {32'd0, cnt}; cnt_ch = 0; cnt_data = cnt; cnt_we = 1; @(negedge clk); cnt_we = 0; repeat (20) @(negedge clk); cnt_ch = 3;
      c0_on = 1; c0_dly = 12 + int'(srnd(200)); run("gxfifo_two_ch", b, 32'h0400_0400, 56, 4, 0, 2, 1, 1, 0);
      while (c0_dly >= 0 || en_q != 0 || busy != 0 || dbg_run != 0) @(negedge clk);
      repeat (60) @(negedge clk); c0_on = 0; t_n += c0_n;
      if (c0_n != c0_len) begin $display("DATA_MISMATCH channel 0: %0d words of %0d", c0_n, c0_len); total_err++; end
    end
    $display("GXFIFO two channels: %0d HBlank runs, %0d words; clocks its request met a read-ahead %0d, the second line of one still on its way %0d", c0_fire, t_n, c0_ra, c0_half);
    $display("CHECK hb_run: high %0d clocks of channel 0's runs, low in %0d of them; high in %0d other clocks (channel 3 alone %0d): errors %0d", hb_on - hb_low, hb_low, hb_high, hb_c3, hb_low + hb_high);
    if (hb_on == 0 || hb_c3 == 0) begin $display("DATA_MISMATCH hb_run never tested"); total_err++; end
    total_err += hb_low + hb_high; hb_low = 0; hb_high = 0; hb_on = 0; hb_c3 = 0;
  endtask
  // A7TEST: the ARM7's DMA 3 with the ARM9 beside it (dstrip `rate`). k9: 0 the ARM9 idle, 1 blocks of 128 clocks and a timer's word read
  // (64 NOPs from ITCM), 2 main RAM loads without a gap, 3 loads and stores anywhere, every value checked, 4 as 3 with I/O only
  int k9 = 0, b9_n = 0, b9_sum = 0, b9_max = 0, k9_n = 0; bit k9_run = 0, k9_idle = 1;
  initial if (A7TEST != 0) begin
    logic [31:0] q, a, d, own [64], vown [64]; int t; bit w; bit [63:0] ov = 0, vv = 0;      // (ov, vv: written once)
    forever begin
      @(negedge clk); k9_idle = !k9_run;
      if (k9_run) case (k9)
        1: begin t = cyc; repeat (125) @(negedge clk); cpu_acc(0, 0, 32'h0400_0100, 4'hF, 0, q); t = cyc - t; b9_n++; b9_sum += t; if (t > b9_max) b9_max = t; end
        2: begin t = cyc; cpu_acc(0, 0, 32'h0230_0000 + 32'(32 * (k9_n % 64)), 4'hF, 0, q); t = cyc - t; b9_n++; b9_sum += t; if (t > b9_max) b9_max = t; end
        3, 4: begin
          t = int'(srnd(64)); d = $urandom; w = srnd(3) == 0;
          case (k9 == 4 ? 3 : srnd(4))
            0: begin a = 32'h0231_0000 + 32'(4 * t); cpu_acc(0, w, a, 4'hF, d, q); if (!w && q !== gold[a[21:2]]) begin total_err++; $display("DATA_MISMATCH A7TEST %h: %h, written %h", a, q, gold[a[21:2]]); end end
            1: begin a = j_dst[31:24] == 8'h02 && srnd(2) == 0 ? {j_dst[31:2], 2'd0} + 32'(4 * srnd(512)) : {j_src[31:2], 2'd0} + 32'(4 * srnd(512));
                 if (a[31:24] == 8'h02) begin cpu_acc(0, 0, a, 4'hF, d, q); if (q !== gold[a[21:2]]) begin total_err++; $display("DATA_MISMATCH A7TEST beside the DMA %h: %h, written %h", a, q, gold[a[21:2]]); end end end
            2: begin a = 32'h0684_0000 + 32'(4 * t); cpu_acc(0, w || !vv[t], a, 4'hF, d, q);
                 if (w || !vv[t]) begin vown[t] = d; vv[t] = 1; end else if (q !== vown[t]) begin total_err++; $display("DATA_MISMATCH A7TEST VRAM %h: %h, written %h", a, q, vown[t]); end end
            default: begin a = 32'h0400_0A00 + 32'(4 * t); cpu_acc(0, w || !ov[t], a, 4'hF, d, q);
                 if (w || !ov[t]) begin own[t] = d; ov[t] = 1; end else if (q !== own[t]) begin total_err++; $display("DATA_MISMATCH A7TEST I/O %h: %h, written %h", a, q, own[t]); end end
          endcase
          b9_n++; if (srnd(3) == 0) repeat (srnd(60)) @(negedge clk);
        end
        default: ;
      endcase
      k9_n++;
    end
  end
  int c0_g = 0; always @(posedge clk) if (!c0_on) c0_g = 0; else if (!rst && u_fab.st == 0 && u_fab.grant[0] && dm_unit && !dm_cpu) begin if (c0_g == 0) c0_a = cyc; c0_z = cyc; c0_g++; end      // (its units' starts)
  int c0_t = 0, c0_w = 0, c0_wmax = 0; always @(posedge clk) begin if (trig_hb) c0_t = cyc; if (!rst && dq_we && c0_wr && c0_n == 0) begin c0_w = cyc - c0_t; if (c0_w > c0_wmax && !p7) c0_wmax = c0_w; end end
  task automatic a7_test;
    static string rn [4] = '{"main", "wram7", "vram", "io"}; static logic [31:0] rd [4] = '{32'h0228_0000, 32'h0380_1000, 32'h0682_0000, 32'h0400_0800};
    static int ds [4] = '{1823, 233, 0, 0}; int n, a0, m0, x; logic [31:0] cnt;
    // the ARM9's block alone
    k9 = 1; k9_run = 1; repeat (4000) @(negedge clk); k9_run = 0; do @(negedge clk); while (!k9_idle); a0 = b9_sum * 100 / b9_n; m0 = b9_max;
    k9 = 2; b9_n = 0; b9_sum = 0; b9_max = 0; k9_run = 1; repeat (4000) @(negedge clk); k9_run = 0; do @(negedge clk); while (!k9_idle); x = b9_sum * 100 / b9_n;
    $display("CHECK A7TEST the ARM9 alone: a block %0d.%02d clk, at most %0d; a load %0d.%02d clk", a0 / 100, a0 % 100, m0, x / 100, x % 100);
    j7 = 1;
    for (int r = 0; r < 4; r++) if (r != 2) for (int k = 0; k < 5; k++)     // (VRAM: not mapped for the ARM7 here)
     for (int sz = 4; sz >= 2; sz -= 2) begin
      n = r == 3 ? 128 : 512;
      k9 = k; b9_n = 0; b9_sum = 0; b9_max = 0;
      if (k == 1) begin a0 = cyc; k9_run = 1; end else if (k > 0) k9_run = 1;
      run({"a7_", rn[r]}, 32'h0218_0000 + 32'(4096 * (4 * k + r)), rd[r] + (r == 1 || r == 3 ? 0 : 32'(4096 * k)), n, sz, 0, 0, 1, 1, 0);
      k9_run = 0; do @(negedge clk); while (!k9_idle);
      if (b9_n == 0) b9_n = 1;
      $display("CHECK A7DMA main -> %-5s %2d-bit, ARM9 %s: %0d.%02d system cycles a unit (DS, 32-bit %0d.%02d); the ARM9 %0d.%02d clk each, at most %0d", rn[r], 8 * sz,
        k == 0 ? "idle " : k == 1 ? "NOPs+timer" : k == 2 ? "loads" : k == 3 ? "mixed" : "I/O  ", rn_t * 50 / n / 100, rn_t * 50 / n % 100, ds[r] / 100, ds[r] % 100, b9_sum / b9_n, b9_sum * 100 / b9_n % 100, b9_max);
      // the bounds: the ARM9 waits for one unit at most, the DMA for one access of the ARM9's a unit
      if ((DA7 & 1) != 0 && (k == 1 && b9_max > m0 + 60 || k == 2 && b9_max > (SN != 0 ? 160 : 110))) begin total_err++; $display("DATA_MISMATCH A7TEST the ARM9 waited %0d clocks", b9_max); end
      if ((DA7 & 1) != 0 && rn_t > n * 100 + 400) begin total_err++; $display("DATA_MISMATCH A7TEST the DMA got %0d clocks for %0d units", rn_t, n); end
      if ((DA7 & 2) != 0 && r == 0 && k < 2 && rn_t < n * (sz == 4 ? PMM : PMM * 8 / 9) - 80) begin total_err++; $display("DATA_MISMATCH A7TEST the DMA faster than the floor: %0d clocks for %0d units", rn_t, n); end
    end
    // an HBlank DMA of the ARM9 (channel 0, main RAM to the palette) while the ARM7's runs within main RAM
    k9 = 0;
    for (int t = 0; t < 200; t++) begin
      @(negedge clk); c0_src = 32'h0213_0000 + 32'(256 * t); c0_n = 0; c0_len = 4; j7 = 0;
      p7 = SC != 0 && t[0]; c0_dn = SC != 0 && t[1];
      regfile[0] = {32'h0500_0000, c0_src + (c0_dn ? 32'(4 * (c0_len - 1)) : 32'd0)}; cnt = 32'h8000_0000 | 32'h1000_0000 | 32'h0400_0000 | (32'd3 << 21) | (32'(c0_dn) << 23) | 32'(c0_len);
      regfile[4] = {32'd0, cnt}; cnt_ch = 0; cnt_data = cnt; cnt_we = 1; @(negedge clk); cnt_we = 0; repeat (20) @(negedge clk); cnt_ch = 3;
      j7 = 1; c0_on = 1; c0_dly = 60 + int'(srnd(400)); run("a7_main_hb9", 32'h021C_0000 + 32'(64 * t), 32'h022A_0000, 40, 4, 0, 0, 1, 1, 0);
      while (c0_dly >= 0 || en_q != 0 || busy != 0 || dbg_run != 0) @(negedge clk);
      repeat (40) @(negedge clk); c0_on = 0; t7s[p7] += rn_t;
      if (c0_dn) begin dn_n++; if (c0_z - c0_a < dn_min) dn_min = c0_z - c0_a; if (c0_z - c0_a > dn_max) dn_max = c0_z - c0_a; end
      if (c0_n != c0_len) begin $display("DATA_MISMATCH A7TEST channel 0: %0d words of %0d", c0_n, c0_len); total_err++; end
    end
    $display("CHECK A7TEST an HBlank DMA of the ARM9 beside it: its first word at most %0d clocks after the pulse", c0_wmax);
    if (SC != 0) begin
      p7 = 0; c0_dn = 0;
      $display("CHECK A7TEST card: %0d HBlank DMAs of 4 words down beside the ARM7's: first to last unit's start %0d to %0d clocks (a new row each: 66); the ARM7's 40 units %0d clocks, bit 15 = 1 %0d", dn_n, dn_min, dn_max, t7s[0] / 100, t7s[1] / 100);
      if (RUN != 0 && (dn_min < 62 || dn_max > 74)) begin total_err++; $display("DATA_MISMATCH A7TEST the source down: %0d to %0d clocks", dn_min, dn_max); end
      // (bit 15 = 1: the ARM7's goes on without its pace while the ARM9's waits, dm_b9: as designed, so no check)
      if ((DA7 & 2) != 0 && t7s[0] / 100 < 40 * PMM - 80) begin total_err++; $display("DATA_MISMATCH A7TEST the ARM7's DMA too fast beside it: %0d clocks", t7s[0] / 100); end
    end
    if (c0_wmax > (SN != 0 ? 120 : 60)) begin total_err++; $display("DATA_MISMATCH A7TEST the HBlank DMA waited %0d clocks", c0_wmax); end
    j7 = 0;
  endtask
  task automatic save_path;
    logic [31:0] q, d; logic [3:0] be; int off, c, n, last, bad, pre, full; int touched [$];
    bad = 0; pre = 0; full = 0;
    for (int i = 0; i < 4096; i++) kc[i] = 0;
    for (int i = 0; i < (1 << 16); i++) sram[i] = 0;
    for (int rn = 0; rn < 60; rn++) begin
      automatic bit burst = rn % 4 == 3;                         // the ARM9's words to one register after the other, no pause: the queue fills
      touched.delete(); n = burst ? 190 : 1 + int'(srnd(70)); last = 0;
      for (int k = 0; k < n; k++) begin
        c = !burst && srnd(4) == 0 ? 1 : 0;
        // mostly another register, sometimes the one just written, by the same CPU or by the other
        off = burst ? 4 * k : srnd(4) == 0 ? last : 4 * int'(srnd(200)); last = off;
        d = {16'(srnd(65536)), 16'(srnd(65536))}; be = burst ? 4'b1111 : srnd(3) == 0 ? 4'b0011 : srnd(3) == 0 ? 4'b1100 : 4'b1111;
        cpu_acc(c, 1, 32'h0400_0000 + 32'(off), be, d, q);
        for (int b = 0; b < 4; b++) if (be[b]) kc[c * 2048 + off / 4][b*8 +: 8] = d[b*8 +: 8];
        touched.push_back(c * 2048 + off / 4);
        if (SSQ != 0 && u_fab.sq_f) full++;
        if (!burst && srnd(6) == 0) repeat (srnd(40)) @(negedge clk);
      end
      if (u_fab.fx_req || SSQ != 0 && !(u_fab.sq_e && !u_fab.sq_tv)) pre++;      // (copies still on their way)
      cpu_acc(0, 1, 32'h0400_0F1C, 4'b0001, 32'h8, q);             // save mode on, as the program does it: over the same bus
      while (touched.size() != 0) begin                          // the newest first: the last ones the queue holds
        c = touched.pop_back();
        cpu_acc(0, 0, 32'h0382_0000 + 32'(c * 4), 4'hF, 0, q);
        if (q !== kc[c]) begin if (bad < 4) $display("SAVE_COPY_MISMATCH round %0d word %h: the save program reads %h, last written %h", rn, c, q, kc[c]); bad++; end
      end
      cpu_acc(0, 1, 32'h0400_0F1C, 4'b0001, 32'h0, q); repeat (4) @(negedge clk);
    end
    $display("SSTEST SS_Q=%0d 60 rounds, %0d with copies still on their way when the program started, %0d writes met a full queue, %0d clocks, errors %0d", SSQ, pre, full, cyc, bad);
    if (bad != 0) $fatal(1, "SSTEST_FAIL");
  endtask

  initial begin
    for (int i = 0; i < (1 << 20); i++) mainmem[i] = pattern(32'h0200_0000 + 32'(i * 4));
    for (int i = 0; i < (1 << 18); i++) vmem[i] = pattern(32'h0680_0000 + 32'(i * 4));
    for (int i = 0; i < 512; i++) begin palmem[i] = pattern(32'h0500_0000 + 32'(i * 4)); oammem[i] = pattern(32'h0700_0000 + 32'(i * 4)); end
    for (int i = 0; i < 1024; i++) iomem[i] = pattern(32'h0400_0000 + 32'(i * 4));
    for (int i = 0; i < 32; i++) regfile[i] = 0;
    repeat (4) @(negedge clk); rst = 0; repeat (20) @(negedge clk);
    if (SSTEST != 0) begin save_path(); $finish; end
    // +sndma (with SN and +snf): dsunits' DMA kernels beside sound: 1,024 words less 256, main RAM to main RAM and to VRAM
    if ($test$plusargs("sndma")) begin
      int t1, f1;
      for (int i = 0; i < 2; i++) begin
        run("sndma", 32'h0210_0000, i == 0 ? 32'h0220_0000 : 32'h0682_0000, 256, 4, 0, 0, 1, 1, 0); t1 = rn_t; f1 = snf_n;
        run("sndma", 32'h0211_0000, i == 0 ? 32'h0221_0000 : 32'h0682_0000, 4352, 4, 0, 0, 1, 1, 0);
        $display("SNDMA %s 4096 words %0d cycles, fetches %0d, errors %0d", i == 0 ? "main" : "vram", (rn_t - t1) / 2, snf_n - f1, total_err);
      end
      $finish;
    end
    if (CPU9 != 0) begin cpu9_test(); if (total_err != 0) $fatal(1, "DMA_ENGINE_FAIL"); $finish; end
    if (VSTEST != 0) begin
      vs_test(); $display("DMA_ENGINE VS errors %0d", total_err);
      if (total_err != 0) $fatal(1, "DMA_ENGINE_FAIL");
      $finish;
    end
    if (BLKTEST != 0) begin
      blk_test(1); blk_test(0);
      $display("DMA_ENGINE BLK=%0d errors %0d", BLK, total_err);
      if (total_err != 0) $fatal(1, "DMA_ENGINE_FAIL");
      $finish;
    end
    if (WGTEST != 0) begin
      for (int i = 0; i < (1 << 20); i++) gold[i] = mainmem[i];
      a9_pace(); ra_test(); wg_test();
      $display("DMA_ENGINE WG=%0d errors %0d", WG, total_err);
      if (total_err != 0) $fatal(1, "DMA_ENGINE_FAIL");
      $finish;
    end
    if (A7TEST != 0) begin
      for (int i = 0; i < (1 << 20); i++) gold[i] = mainmem[i];
      a7_test(); $display("DMA_ENGINE A7TEST DMA_A7=%0d errors %0d", DA7, total_err);
      if (total_err != 0) $fatal(1, "DMA_ENGINE_FAIL");
      $finish;
    end
    if (GXONLY != 0) begin
      for (int k = 0; k < 5; k++) begin
        mrs = k == 0 ? 0 : k == 1 ? 4 : k == 2 ? 8 : k == 3 ? 16 : 24;
        $display("GXFIFO main RAM's extra wait %0d clk a request", mrs);
        run("gxwords_8", 32'h0210_0000, 32'h0400_0400, 8, 4, 0, 2, 1, 1, 0);          // hwref gxwords: (40 words - 8 words) / 32
        run("gxwords_40", 32'h0210_0000, 32'h0400_0400, 40, 4, 0, 2, 1, 1, 0);
        run("main_to_gxfifo", 32'h0210_0000, 32'h0400_0400, 2048, 4, 0, 2, 208, 300, 1);
        run("gxfifo_odd", 32'h0210_4014, 32'h0400_0400, 117, 4, 0, 2, 1, 1, 0);
        // the lines a run leaves behind: the ARM9 writes into one, the next run must read the new word
        for (int t = 0; t < 24; t++) begin
          logic [31:0] a, d, q; int wd;
          a = 32'h0210_8000 + 32'(128 * (t / 8)); wd = 8 * (t % 4) + int'(srnd(8)); d = {16'(srnd(65536)), 16'(srnd(65536))};
          run("gxfifo_twice", a, 32'h0400_0400, 32, 4, 0, 2, 1, 1, 0);
          cpu_acc(0, 1, a + 32'(4 * wd), 4'hF, d, q); shadow[(a >> 2) + 32'(wd)] = d;
          run("gxfifo_twice", a + 32'(32 * (t % 4)), 32'h0400_0400, 8, 4, 0, 2, 1, 1, 0);
        end
        for (int t = 0; t < 4; t++) begin chain(32'h0214_0000 + 32'(32'h4000 * t) + 32'(4 * srnd(8)), 0); chain(32'h0215_0000 + 32'(32'h4000 * t) + 32'(4 * srnd(8)), 1); end
        poke = 1; run("gxfifo_poked", 32'h0212_0000, 32'h0400_0400, 4096, 4, 0, 2, 1, 1, 0); poke = 0; repeat (200) @(negedge clk);
        two_ch();
      end
      $display("GXFIFO %0d ARM7 writes into the line the DMA was reading", npoke);
      $display("DMA_ENGINE GXP=%0d errors %0d", GXP, total_err);
      if (total_err != 0) $fatal(1, "DMA_ENGINE_FAIL");
      $finish;
    end
    // +poll: memtime's DMA rows as it times them (1,024 units less 256), alone and beside a CPU that reads DMA3CNT over and over, as it does: the
    // next read G clocks after the answer
    // +phase: 256 and 1,024 units from main RAM to VRAM, begun at 24 places of the ring's line: the least, mean and most cycles
    if ($test$plusargs("phase")) begin
      ld_on = 1;
      for (int i = 0; i < 4; i++) begin
        int lo, hi, sum, z, n; z = i < 2 ? 2 : 4; n = i % 2 != 0 ? 1024 : 256; lo = 1 << 30; hi = 0; sum = 0;
        for (int p = 0; p < 24; p++) begin
          while (ld_t != p * 177) @(negedge clk);
          run("phase", 32'h0210_0000, 32'h0682_0000, n, z, 0, 0, 1, 1, 0);
          sum += rn_t; if (rn_t < lo) lo = rn_t; if (rn_t > hi) hi = rn_t;
        end
        $display("PHASE %0d-bit %4d units: least %0d mean %0d most %0d cycles (DS %0d), errors %0d", z * 8, n, lo / 2, sum / 48, hi / 2, i == 0 ? 563 : i == 1 ? 2153 : i == 2 ? 841 : 3262, total_err);
      end
      $finish;
    end
    if ($test$plusargs("poll")) begin
      if (rg_brk) ld_on = 1;
      for (int g = -1; g < 24; g = g < 0 ? 4 : g + 6) begin
        int r [6], q [4];
        pl_g = g;
        for (int i = 0; i < 6; i++) begin
          int a, b, z; z = i % 2 != 0 ? 4 : 2;
          run("poll", 32'h0210_0000, i < 2 ? 32'h0682_0000 : i < 4 ? 32'h0700_0000 : 32'h0500_0000, i < 2 ? 256 : 64, z, 0, 0, 1, 1, 0); a = rn_t;
          run("poll", 32'h0210_0000, i < 2 ? 32'h0682_0000 : i < 4 ? 32'h0700_0000 : 32'h0500_0000, i < 2 ? 1024 : 256, z, 0, 0, 1, 1, 0); b = rn_t;
          if (i < 2) begin q[i*2] = a / 2; q[i*2+1] = b / 2; end
          r[i] = (b - a) * 50 / (i < 2 ? 768 : 192);
        end
        $display("POLL gap %2d: VRAM 16-bit %0d 32-bit %0d (DS 207 315), OAM %0d %0d (209 208), palette %0d %0d (209 320); %0d reads, errors %0d; VRAM 256 and 1,024 units: %0d %0d, %0d %0d cycles (DS 563 2153, 841 3262)", g, r[0], r[1], r[2], r[3], r[4], r[5], pl_n, total_err, q[0], q[1], q[2], q[3]); pl_n = 0;
      end
      $finish;
    end
    // per-route timing (TIMING.md dma rows: DS, Pocket #2855, x100 bus cycles a unit)
    run("main_to_vram", 32'h0210_0000, 32'h0682_0000, 512, 2, 0, 0, 207, 469, 1);
    run("main_to_vram", 32'h0211_0000, 32'h0682_8000, 512, 4, 0, 0, 315, 340, 1);
    run("vram_to_main", 32'h0680_0000, 32'h0220_0000, 512, 2, 0, 0, 205, 600, 1);
    run("vram_to_main", 32'h0680_4000, 32'h0221_0000, 512, 4, 0, 0, 408, 600, 1);
    run("vram_to_vram", 32'h0680_8000, 32'h0683_0000, 512, 2, 0, 0, 300, 2563, 1);
    run("vram_to_vram", 32'h0680_C000, 32'h0683_8000, 512, 4, 0, 0, 400, 2395, 1);      // (A to B: dmacpu; memtime's 5.00 is within one bank)
    run("main_to_pal", 32'h0212_0000, 32'h0500_0000, 512, 2, 0, 0, 209, 369, 1);
    run("main_to_pal", 32'h0212_1000, 32'h0500_0000, 512, 4, 0, 0, 320, 338, 1);
    run("main_to_oam", 32'h0212_2000, 32'h0700_0000, 512, 2, 0, 0, 209, 369, 1);
    run("main_to_oam", 32'h0212_3000, 32'h0700_0000, 512, 4, 0, 0, 208, 338, 1);
    run("main_to_io", 32'h0212_4000, 32'h0400_0240, 512, 2, 0, 2, 207, 419, 1);
    run("main_to_io", 32'h0212_5000, 32'h0400_0240, 512, 4, 0, 2, 206, 250, 1);
    run("main_to_gxport", 32'h0212_6000, 32'h0400_0440, 512, 4, 0, 2, 208, 300, 1);
    run("fix_to_vram", 32'h0213_4000, 32'h0682_0000, 512, 2, 2, 0, 900, 206, 1);
    run("fix_to_vram", 32'h0213_4004, 32'h0682_8000, 512, 4, 2, 0, 1100, 313, 1);
    run("fix_to_pal", 32'h0213_4008, 32'h0500_0000, 512, 2, 2, 0, 900, 206, 1);
    run("fix_to_pal", 32'h0213_400C, 32'h0500_0000, 512, 4, 2, 0, 1100, 319, 1);
    run("fix_to_oam", 32'h0213_4010, 32'h0700_0000, 512, 2, 2, 0, 900, 206, 1);
    run("fix_to_oam", 32'h0213_4014, 32'h0700_0000, 512, 4, 2, 0, 1000, 206, 1);
    // dstrip2 on a DS, 2026-12-31: an address that counts down, and targets in main RAM that count down or stand still
    begin
      logic [31:0] ob [6] = '{32'h0682_0000, 32'h0500_0000, 32'h0700_0000, 32'h0681_0000, 32'h0400_0104, 32'h0}; int ds;
      string dn [5] = '{"down_to_vram", "down_to_pal", "down_to_oam", "vram_to_main", "io_to_main"};
      for (int k = 0; k < 5; k++) for (int z = 2; z <= 4; z += 2) for (int m = 1; m <= (k < 3 ? 1 : 2); m++) begin
        if (k < 3) run(dn[k], 32'h0213_6000 + 32'(255 * z), ob[k], 256, z, 1, 0, z == 2 ? 894 : k == 2 ? 988 : 1075, 206, 1);
        else run({dn[k], m == 1 ? "_dn" : "_fix"}, ob[k], 32'h0224_0000 + (m == 1 ? 32'(255 * z) : 0), 256, z, k == 4 ? 2 : 0, m, z == 2 ? 800 : k == 4 ? 900 : 1000, 206, 1);
      end
    end
    run("main_to_main", 32'h0213_0000, 32'h0230_0000, 256, 2, 0, 0, 1600, 1800, 1);
    run("main_to_main", 32'h0213_1000, 32'h0231_0000, 256, 4, 0, 0, 1800, 1800, 1);
    // correctness: overlapping VRAM copies (a write into the line ahead, reads of lines with posted words),
    // odd halves, decrementing and fixed sources, other sources to main RAM, a FILL1 run
    if ((PACE & 4) != 0) begin                                              // the empty GBA slot (memtime; Pocket: 0.5.8)
      run("gba_to_main", 32'h0800_0000, 32'h0232_0000, 256, 2, 0, 0, 706, 600, 1); run("gba_to_main", 32'h0800_0000, 32'h0233_0000, 256, 4, 0, 0, 1411, 600, 1);
    end
    run("vram_overlap", 32'h0684_0000, 32'h0684_0020, 160, 4, 0, 0, 1, 1, 0);
    run("vram_overlap", 32'h0684_4002, 32'h0684_4022, 161, 2, 0, 0, 1, 1, 0);
    run("vram_overlap", 32'h0684_8000, 32'h0684_8008, 160, 4, 0, 0, 1, 1, 0);
    run("vram_overlap_dn", 32'h0684_C3FC, 32'h0684_C3DC, 160, 4, 1, 1, 1, 1, 0);
    run("vram_dec_src", 32'h0686_01FE, 32'h0240_0000, 64, 2, 1, 0, 1, 1, 0);
    run("main_dec_src", 32'h0214_0FFE, 32'h0686_2000, 65, 2, 1, 0, 1, 1, 0);
    run("io_fixed_src", 32'h0400_0300, 32'h0241_0000, 16, 4, 2, 0, 1, 1, 0);
    run("fill1_to_vram", 32'h0400_00EC, 32'h0686_4000, 64, 2, 2, 0, 1, 1, 0);
    run("pal_to_main", 32'h0500_0102, 32'h0242_0000, 63, 2, 0, 0, 1, 1, 0);
    run("oam_to_main", 32'h0700_0100, 32'h0242_1000, 64, 4, 0, 0, 1, 1, 0);
    run("vram_to_vram_dn", 32'h0686_83FE, 32'h0686_A3FE, 100, 2, 1, 1, 1, 1, 0);
    // PAIR: odd counts and halves, a source 4 bytes behind its destination, fills to each RAM
    run("fill_to_vram", 32'h0400_00E8, 32'h0687_0000, 512, 2, 2, 0, 207, 426, 1);
    run("fill_to_vram", 32'h0400_00E8, 32'h0687_1000, 512, 4, 2, 0, 300, 1, 1);
    run("fill_to_main", 32'h0400_00E8, 32'h0245_0000, 512, 2, 2, 0, 205, 600, 1);     // (R132; Pocket: 0.6.0, NDSPlay063e)
    run("fill_to_main", 32'h0400_00E8, 32'h0246_0000, 512, 4, 2, 0, 307, 600, 1);
    run("fill_to_pal", 32'h0400_00E8, 32'h0500_0000, 256, 4, 2, 0, 300, 319, 1);     // (dsunits; Pocket: NDSPlay108)
    run("fill_to_pal", 32'h0400_00E8, 32'h0500_0400, 256, 2, 2, 0, 200, 206, 1);
    run("fill_odd", 32'h0400_00EE, 32'h0687_2002, 63, 2, 2, 0, 1, 1, 0);
    run("fill_pal", 32'h0400_00E4, 32'h0500_0010, 33, 2, 2, 0, 1, 1, 0);
    run("fill_main", 32'h0400_00E6, 32'h0243_0002, 34, 2, 2, 0, 1, 1, 0);
    run("vram_shift4", 32'h0687_4000, 32'h0687_4004, 129, 2, 0, 0, 1, 1, 0);
    run("vram_shift2", 32'h0687_5000, 32'h0687_5002, 129, 2, 0, 0, 1, 1, 0);
    run("main_odd_both", 32'h0215_0002, 32'h0687_6002, 65, 2, 0, 0, 1, 1, 0);
    run("main_odd_src", 32'h0215_1002, 32'h0687_7000, 65, 2, 0, 0, 1, 1, 0);
    run("main_one", 32'h0215_2000, 32'h0700_0040, 1, 2, 0, 0, 1, 1, 0);
    run("main_three", 32'h0215_2000, 32'h0700_0080, 3, 2, 0, 0, 1, 1, 0);
    run("oam_to_vram", 32'h0700_0000, 32'h0687_8000, 77, 2, 0, 0, 1, 1, 0);
    run("vram_dst_dn", 32'h0687_9000, 32'h0244_0100, 64, 2, 0, 1, 1, 1, 0);
    // the display registers (DMA_IOF bit 2), and a register answered late
    run("main_to_disp", 32'h0216_0000, 32'h0400_0010, 512, 2, 0, 2, 207, 419, 1);
    run("main_to_disp", 32'h0216_1000, 32'h0400_0010, 512, 4, 0, 2, 206, 250, 1);
    run("disp_block", 32'h0216_2004, 32'h0400_0010, 12, 4, 0, 0, 1, 1, 0);
    run("disp_many", 32'h0216_5000, 32'h0400_0000, 200, 4, 0, 0, 1, 1, 0);
    run("disp_one", 32'h0216_3002, 32'h0400_0014, 1, 2, 0, 0, 1, 1, 0);
    run("vram_to_disp", 32'h0687_A000, 32'h0400_0018, 21, 2, 0, 2, 1, 1, 0);
    run("io_held", 32'h0216_4000, 32'h0400_0248, 40, 4, 0, 2, 1, 1, 0);
    // DMA_PACE bit 1: within one bank (the vram_to_vram rows above: from A to B, the DS 4.00 a word), and the ones a bank apart the other way
    run("vram_same_bank", 32'h0680_8000, 32'h0681_0000, 512, 4, 0, 0, 500, 1, 1);
    run("vram_same_bank", 32'h0680_8000, 32'h0681_0000, 512, 2, 0, 0, 300, 1, 1);
    run("vram_b_to_a", 32'h0682_4000, 32'h0680_0000, 512, 4, 0, 0, 400, 1, 1);
    if (LOAD != 0) begin
      vcnt[7:0] = 8'h81; ld_on = 1; repeat (200) @(negedge clk);     // bank A: engine A's BG at 0x06000000
      for (int k = 0; k < 9; k++) begin
        gw_n = 0; gw_max = 0; gw_sum = 0; gl_max = 0; ordv = 0;
        case (k)
          0: run("ld_main_vram", 32'h0217_0000, 32'h0600_0000, 8192, 2, 0, 0, 207, 1, 1);
          1: run("ld_main_vram", 32'h0218_0000, 32'h0600_0000, 8192, 4, 0, 0, 315, 1, 1);
          2: run("ld_vram_vram", 32'h0682_0000, 32'h0600_0000, 4096, 2, 0, 0, 300, 1, 1);
          3: run("ld_vram_vram", 32'h0682_4000, 32'h0600_0000, 4096, 4, 0, 0, 500, 1, 1);
          4: run("ld_vram_main", 32'h0682_8000, 32'h0225_0000, 4096, 4, 0, 0, 408, 1, 1);
          // a copy onto lines read two and one lines later: the line to prefetch has words still in the FIFO
          6: run("ld_overlap64", 32'h0682_0000, 32'h0682_0040, 2048, 4, 0, 0, 1, 1, 0);
          7: run("ld_overlap32", 32'h0682_4000, 32'h0682_4020, 4096, 2, 0, 0, 1, 1, 0);
          8: begin f_stop = 1; run("ld_full", 32'h0682_0000, 32'h0682_0040, 4096, 4, 0, 0, 1, 1, 0); f_stop = 0; end
          5: run("ld_fill_vram", 32'h0400_00E8, 32'h0600_0000, 8192, 2, 2, 0, 207, 1, 1);
        endcase
        $display("LOAD %0d 2D blocks %0d wait mean %0d max %0d, the line's 40 blocks at most %0d clk, order errors %0d", k, gw_n, gw_n == 0 ? 0 : int'(gw_sum / gw_n), gw_max, gl_max, ordv);
        total_err += ordv;
        if (k == 8) $display("LOAD 8 the write FIFO held at most %0d of 257 words", f_max);
      end
      ld_on = 0;
    end
    $display("DMA_ENGINE UALL=%0d RFIX=%0d PMM=%0d errors %0d", UALL, RFIX, PMM, total_err);
    if (total_err != 0) $fatal(1, "DMA_ENGINE_FAIL");
    $finish;
  end
  // (400 ms: ld_full without DMA_UALL writes word by word in the 360 clocks a line leaves it; every 5 ms the units done tell slow from hung)
  integer tm_ack = 0; always @(posedge clk) if (dm_req && dm_ack) tm_ack++;
  initial forever begin automatic integer a0 = tm_ack; #5ms; $display("AT %0t: %0d DMA answers in the last 5 ms%s", $time, tm_ack - a0, f_stop ? " (ld_full)" : ""); end
  initial begin #400ms; $fatal(1, "TIMEOUT"); end
`ifdef GXTRACE
  integer gxt = 0;
  always @(posedge clk) if (gxt < 120 && u_fab.dm_dst[31:24] == 8'h04 && u_fab.dm_dst[11:0] == 12'h440) begin
    gxt++;
    $display("GXT %0d st %0d grant %b u %b ugw %b pg %0d plim %0d ra %0d dm_hit %b lb_hit %b tgt %0d dx_valid %b dm_ack %b addr %h", cyc, u_fab.st, u_fab.grant, u_fab.u, u_fab.ugw, u_fab.pg, u_fab.plim, u_fab.ra_st, u_fab.dm_hit, u_fab.lb_hit, u_fab.tgt, u_fab.dx_valid, dm_ack, u_fab.addr);
  end
`endif
endmodule
