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
module tb_dma_engine #(parameter integer UALL = 0, parameter integer RFIX = 0, parameter integer PMM = 0);
  import gpu2d_pkg::*;
  logic clk = 0, rst = 1; always #5 clk = !clk;
  integer cyc = 0; always @(posedge clk) cyc <= cyc + 1;

  // ---------------- sys_dma
  logic cnt_we = 0; logic [31:0] cnt_data = 0; wire [7:0] en_q; wire [4:0] reg_raddr;
  logic [63:0] regfile [32]; logic [63:0] reg_rd; always @(posedge clk) reg_rd <= regfile[reg_raddr];
  wire dm_req, dm_we, dm_cpu, dm_size32, dm_unit, dm_more, dm_ack; wire [31:0] dm_addr, dm_src, dm_dst, dm_wdata, dm_rdata;
  wire [1:0] busy; wire [3:0] irq9, irq7; wire [7:0] dbg_run; wire lat_lost;
  sys_dma #(.FAST(1), .FILL1(1), .UALL(UALL != 0)) u_dma (.clk, .rst, .cnt_we, .cpu(1'b0), .ch(2'd3), .be(4'hF),
    .wdata(cnt_data), .en_q, .reg_gnt(1'b1), .reg_raddr, .reg_rd, .trig9(7'd0), .gx_low(1'b0), .stop9(7'd0), .trig7(3'd0),
    .m_req(dm_req), .m_we(dm_we), .m_cpu(dm_cpu), .m_size32(dm_size32), .m_addr(dm_addr), .m_src(dm_src), .m_unit(dm_unit),
    .m_dst(dm_dst), .m_more(dm_more), .m_wdata(dm_wdata), .m_ack(dm_ack), .m_rdata(dm_rdata), .busy, .irq9, .irq7,
    .dbg_run, .lat_lost);

  // ---------------- nds_fabric (card parameters, 033a8afad)
  wire mr_req, mr_we, mr_n8; wire [21:2] mr_addr; wire [3:0] mr_be; wire [31:0] mr_wdata;
  logic mr_ack = 0, mr_rvalid = 0; logic [31:0] mr_rdata = 0;
  wire fx_req, fx_we; wire [17:2] fx_addr; wire [3:0] fx_be; wire [31:0] fx_wdata; logic fx_done = 0;
  wire io_req, io_we; wire [23:2] io_addr; wire [3:0] io_be; wire [31:0] io_wdata; logic io_ack = 0; logic [31:0] io_rdata = 0;
  wire vc_req, vc_cpu, vc_dma, vc_we, vc_ack; wire [23:2] vc_addr; wire [3:0] vc_be; wire [31:0] vc_wdata, vc_rdata;
  logic [31:0] pal_cq = 0, oam_cq = 0; wire oam_cre; logic oam_cgnt = 0;
  wire pal_we, oam_we; wire [8:0] po_waddr; wire [31:0] po_wdata; wire [3:0] po_be;
  wire mon_we, mon_cpu; wire [1:0] mon_master; wire [31:0] mon_addr, mon_wdata; wire [3:0] mon_be;
  wire dx_valid;
  nds_fabric #(.A9_CWF(1), .MR_BLOCK(1), .BOOT_SRAM(1), .OAM_SHARE(1), .A7_IO(1), .DMA_FAST(1), .DMA_RA(1), .DMA_B8(1),
    .DMA_PACE(0), .DMA_PACE_GX(34), .DMA_GX(3), .DMA_PW(1), .PO_WD(1), .DMA_IOF(1), .GX_REL(1), .DMA_PMM(PMM),
    .DMA_UALL(UALL)) u_fab (
    .clk, .rst, .wramcnt(2'd0), .pb_busy(1'b0),
    .dm_req, .dm_we, .dm_cpu, .dm_size32, .dm_addr, .dm_src, .dm_unit, .dm_more, .dm_dst, .dx_valid, .dx_ready(1'b1),
    .dx_idle(1'b1), .dm_wdata, .dm_ack, .dm_rdata,
    .a9_req(1'b0), .a9_we(1'b0), .a9_addr(32'd0), .a9_be(4'd0), .a9_tmr(4'd0), .a9_wdata(32'd0), .a9_ack(), .a9_rdata(),
    .a9_n8(1'b0), .a9_rvalid(), .a9_wnext(),
    .a7_req(1'b0), .a7_we(1'b0), .a7_addr(32'd0), .a7_be(4'd0), .a7_wdata(32'd0), .a7_ack(), .a7_rdata(),
    .sn_req(1'b0), .sn_we(1'b0), .sn_addr(32'd0), .sn_wdata(32'd0), .sn_ack(), .sn_rdata(),
    .mr_req, .mr_we, .mr_addr, .mr_be, .mr_wdata, .mr_ack, .mr_rvalid, .mr_rdata, .mr_n8, .mr_wnext(1'b0),
    .fx_req, .fx_we, .fx_addr, .fx_be, .fx_wdata, .fx_done, .fx_rdata(32'd0),
    .boot_addr(), .boot_q(32'd0), .ram_wdata(),
    .io_cart_hit(), .io_cart_reg(), .io_req, .io_pre(), .io_tmr(), .io_cpu(), .io_we, .io_be, .io_addr, .io_wdata, .io_ack, .io_rdata,
    .gx_park(), .gxp_done(1'b0), .gxp_rdata(32'd0),
    .vr_req(vc_req), .vr_cpu(vc_cpu), .vr_dma(vc_dma), .vr_we(vc_we), .vr_addr(vc_addr), .vr_be(vc_be), .vr_wdata(vc_wdata),
    .vr_ack(vc_ack), .vr_rdata(vc_rdata),
    .pal_cq, .oam_cre, .oam_cgnt, .oam_cq, .pal_we, .oam_we, .po_waddr, .po_wdata, .po_be,
    .mon_we, .mon_master, .mon_cpu, .mon_addr, .mon_be, .mon_wdata, .io_tmr_oh());

  // ---------------- nds_vram (card parameters)
  wire vm_req, vm_we, vm_blk, vm_tex; wire [20:2] vm_addr; wire [3:0] vm_be; wire [31:0] vm_wdata;
  logic vm_ack = 0, vm_rvalid = 0; logic [31:0] vm_rdata = 0;
  wire cw_valid; wire [23:0] cw_addr; wire [31:0] cw_data; wire [1:0] cw_he; wire cw_ack; logic cw_drained = 1;
  nds_vram #(.CAP_CHAIN(1), .VR_POST(1), .VR_RDB(1), .VR_PASS(1), .VR_WB(1), .VR_WBQ(16), .VR_HITB(1), .VR_HPAIR(1),
    .VR_CWF(1), .VR_HIT(0), .VR_YIELD(1), .VR_PDRAIN(0), .VR_PF(1), .VR_PFS(1), .VR_PH(1), .RB_M10K(1), .CAP_DB(0),
    .G2D_CWF(0), .VR_RFIX(RFIX)) u_vram (
    .clk, .rst, .vramcnt(72'h0000000000_80808080),
    .c_req(vc_req), .c_cpu(vc_cpu), .c_dma(vc_dma), .c_we(vc_we), .c_addr(vc_addr), .c_be(vc_be), .c_wdata(vc_wdata),
    .c_ack(vc_ack), .c_rdata(vc_rdata),
    .g_req(1'b0), .g_blk(18'd0), .g_word(2'd0), .g_ack(), .g_rvalid(), .g_rdata(),
    .cap_we(1'b0), .cap_addr(18'd0), .cap_data(16'd0), .cap_ready(),
    .cw_valid, .cw_addr, .cw_data, .cw_he, .cw_ack, .cw_drained, .cw_fill(7'd0), .cw_pcnt(7'd0),
    .sv_req(1'b0), .sv_we(1'b0), .sv_addr(19'd0), .sv_be(4'd0), .sv_wdata(32'd0), .sv_ack(), .sv_rdata(),
    .vm_req, .vm_we, .vm_blk, .vm_tex, .vm_addr, .vm_be, .vm_wdata, .vm_ack, .vm_rvalid, .vm_rdata, .vramstat());

  // ---------------- memories (backing models), all from one pattern of the CPU address
  function automatic logic [31:0] pattern(input logic [31:0] a);
    return 32'h5A3C_0000 ^ (a * 32'h0001_0201) ^ {a[7:0], a[31:24], a[15:8], a[23:16]};
  endfunction
  logic [31:0] mainmem [1 << 20];     // 4 MiB at 0x02000000
  logic [31:0] vmem    [1 << 18];     // 1 MiB physical VRAM: A at 0 (LCDC 0x06800000)
  logic [31:0] palmem  [512];
  logic [31:0] oammem  [512];
  logic [31:0] iomem   [1024];        // 0x04000000-0x04000FFF
  // timing (clk_sys): calibrated against the Pocket column of TIMING.md with today's paths (bench run "today")
  localparam integer MR_ACK = 4, MR_D = 26, MR_WACK = 4;   // PSRAM: a 32-byte line ~38 clk; a posted word's ack ~4
  localparam integer VM_ACK = 2, VM_D = 14;                 // SDRAM port 2: request taken, first word; then 1,1,2 clk a word
  localparam integer CW_AGE = 8, CW_GAP = 2, CW_SYNC = 3;    // x_vwr: a word's write after 8 clk, 2 clk apart, empty seen 3 later

  // main RAM: one request at a time
  integer mr_t = -1, mr_w = 0, mr_n = 0, mr_base = 0;
  always @(posedge clk) begin
    mr_ack <= 1'b0; mr_rvalid <= 1'b0;
    if (rst) mr_t = -1;
    else begin
      if (mr_t < 0 && mr_req && !mr_ack) begin mr_t = 0; mr_w = 0; mr_n = mr_n8 ? 8 : 4; mr_base = int'(mr_addr) & (mr_n8 ? ~7 : ~3); end
      if (mr_t >= 0) begin
        mr_t++;
        if (mr_we) begin
          if (mr_t == MR_WACK) begin
            mr_ack <= 1'b1; for (int b = 0; b < 4; b++) if (mr_be[b]) mainmem[mr_addr][b*8 +: 8] = mr_wdata[b*8 +: 8];
            mr_t = -1;
          end
        end else begin
          if (mr_t == MR_ACK) mr_ack <= 1'b1;
          if (mr_t >= MR_ACK + MR_D) begin
            mr_rvalid <= 1'b1; mr_rdata <= mainmem[mr_base + mr_w]; mr_w++;
            if (mr_w == mr_n) mr_t = -1;
          end
        end
      end
    end
  end

  // VRAM SDRAM port and the write FIFO
  integer vq_a[$], vq_n[$]; integer v_cur = -1, v_left = 0, v_dly = 0, v_ph = 0, v_ackt = -1;
  integer fa[$], fage[$]; logic [31:0] fd[$]; logic [1:0] fh[$]; integer f_gap = 0, f_empty_t = 0;
  assign cw_ack = cw_valid && fa.size() < 256;
  always @(posedge clk) begin
    vm_ack <= 1'b0; vm_rvalid <= 1'b0;
    if (rst) begin vq_a.delete(); vq_n.delete(); v_cur = -1; fa.delete(); fage.delete(); fd.delete(); fh.delete(); v_ackt = -1; end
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
      if (v_cur < 0 && vq_a.size() != 0) begin v_cur = vq_a.pop_front(); v_left = vq_n.pop_front(); v_dly = VM_D; v_ph = 0; end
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
      if (cw_valid && cw_ack) begin fa.push_back(int'(cw_addr)); fd.push_back(cw_data); fh.push_back(cw_he); fage.push_back(0); end
      if (f_gap != 0) f_gap--;
      else if (v_cur < 0 && vq_a.size() == 0 && v_ackt < 0 && fa.size() != 0 && fage[0] >= CW_AGE) begin
        integer a; logic [31:0] d; logic [1:0] h;
        a = fa.pop_front(); d = fd.pop_front(); h = fh.pop_front(); void'(fage.pop_front());
        if (h[0]) vmem[a][15:0] = d[15:0]; if (h[1]) vmem[a][31:16] = d[31:16];
        f_gap = CW_GAP - 1;
      end
      if (fa.size() != 0) f_empty_t = 0; else if (f_empty_t < CW_SYNC) f_empty_t++;
      cw_drained <= fa.size() == 0 && f_empty_t >= CW_SYNC - 1;
    end
  end

  // I/O (ack the clock after the request), palette, OAM (OAM_SHARE: a grant, the word the clock after)
  always @(posedge clk) begin
    io_ack <= io_req;
    if (io_req) begin
      io_rdata <= iomem[io_addr[11:2]];
      if (io_we) for (int b = 0; b < 4; b++) if (io_be[b]) iomem[io_addr[11:2]][b*8 +: 8] = io_wdata[b*8 +: 8];
    end
    pal_cq <= palmem[po_waddr]; oam_cq <= oammem[po_waddr];
    if (pal_we) for (int b = 0; b < 4; b++) if (po_be[b]) palmem[po_waddr][b*8 +: 8] = po_wdata[b*8 +: 8];
    if (oam_we) for (int b = 0; b < 4; b++) if (po_be[b]) oammem[po_waddr][b*8 +: 8] = po_wdata[b*8 +: 8];
    oam_cgnt <= oam_cre && !oam_cgnt;
    fx_done <= fx_req && !fx_done;
  end
  int unsigned dxn = 0;
  always @(posedge clk) if (dx_valid) dxn <= dxn + 1;

  // ---------------- shadow copy and the scoreboard
  logic [31:0] shadow [logic [31:0]];          // by word address (byte address >> 2)
  function automatic logic [31:0] sh_rd(input logic [31:0] wa); return shadow.exists(wa) ? shadow[wa] : pattern({wa[29:0], 2'b00}); endfunction
  // a job: units n = 0..N-1, source and destination by the control fields
  integer j_n = 0, j_sz = 4, j_sc = 0, j_dc = 0, j_wn = 0, j_live = 0, j_errors = 0; logic [31:0] j_src, j_dst;
  function automatic logic [31:0] stepa(input logic [31:0] base, input integer ctl, input integer n, input integer sz);
    return ctl == 2 ? base : ctl == 1 ? base - 32'(sz * n) : base + 32'(sz * n);
  endfunction
  always @(posedge clk) if (!rst && mon_we && mon_master == 2'd0) begin
    logic [31:0] sa, da, sw, exp_; logic [3:0] ebe;
    if (!j_live) $fatal(1, "DMA write outside a job: %h", mon_addr);
    if (j_wn >= j_n) $fatal(1, "MORE_WRITES job src=%h dst=%h unit %0d of %0d", j_src, j_dst, j_wn, j_n);
    sa = stepa(j_src, j_sc, j_wn, j_sz); da = stepa(j_dst, j_dc, j_wn, j_sz);
    sw = sh_rd(sa >> 2);
    if (j_sz == 4) begin exp_ = sw; ebe = 4'hF; end
    else begin exp_ = sa[1] ? {sw[31:16], sw[31:16]} : {sw[15:0], sw[15:0]}; ebe = da[1] ? 4'b1100 : 4'b0011; end
    if (mon_addr[31:2] != da[31:2] || mon_be != ebe)
      $fatal(1, "WRITE_ADDR unit %0d: got %h be %b, want %h be %b", j_wn, mon_addr, mon_be, da, ebe);
    for (int b = 0; b < 4; b++) if (ebe[b] && mon_wdata[b*8 +: 8] !== exp_[b*8 +: 8]) begin
      $display("DATA_MISMATCH unit %0d src %h dst %h: got %h want %h", j_wn, sa, da, mon_wdata, exp_); j_errors++; break;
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
      8'h06: return vmem[a[19:2]];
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

  // ---------------- runs
  integer total_err = 0;
  task automatic run(input string name, input logic [31:0] src, input logic [31:0] dst, input integer n, input integer sz,
                     input integer sc, input integer dc, input integer ds_x100, input integer pk_x100, input bit timed);
    integer t0, t1, x100; logic [31:0] cnt;
    @(negedge clk);
    j_src = src; j_dst = dst; j_n = n; j_sz = sz; j_sc = sc; j_dc = dc; j_wn = 0; j_errors = 0; j_live = 1;
    regfile[3] = {dst, src};
    cnt = 32'h8000_0000 | (sz == 4 ? 32'h0400_0000 : 0) | (32'(sc) << 23) | (32'(dc) << 21) | 32'(n);
    regfile[7] = {32'd0, cnt}; cnt_data = cnt; cnt_we = 1; t0 = cyc; tr_t0 = cyc; tr_h = 0; mmwait = 0;
    @(negedge clk); cnt_we = 0;
    do @(posedge clk); while (en_q != 0 || busy != 0 || dbg_run != 0);
    t1 = cyc;
    repeat (400) @(negedge clk);      // the FIFO drains
    if (j_wn != n) $fatal(1, "%s: %0d writes of %0d", name, j_wn, n);
    for (int u = 0; u < n; u++) begin
      logic [31:0] da, m, s; logic [3:0] ebe;
      da = stepa(dst, dc, u, sz); m = model_rd(da); s = sh_rd(da >> 2);
      if (da[31:24] == 8'h04 && da[11:9] == 3'b010) continue;     // (the GX port: posted to the engine, no model)
      ebe = sz == 4 ? 4'hF : da[1] ? 4'b1100 : 4'b0011;
      for (int b = 0; b < 4; b++) if (ebe[b] && m[b*8 +: 8] !== s[b*8 +: 8]) begin
        $display("FINAL_MISMATCH %s unit %0d at %h: model %h shadow %h", name, u, da, m, s); j_errors++; break;
      end
    end
    j_live = 0; total_err += j_errors;
    x100 = ((t1 - t0) * 50) / n;     // bus cycles x100 a unit (clk_sys / 2)
    if (timed) $display("ROUTE %-16s %2d-bit n=%4d bench %5d  DS %5d  Pocket %5d  bench/DS %0d.%02d  errors %0d  trace %h  mmwait %0d", name, sz*8, n, x100, ds_x100, pk_x100,
                        x100 / ds_x100, (x100 * 100 / ds_x100) % 100, j_errors, tr_h, mmwait);
    else $display("CHECK %-16s %2d-bit n=%4d errors %0d  trace %h  mmwait %0d", name, sz*8, n, j_errors, tr_h, mmwait);
  endtask

  initial begin
    for (int i = 0; i < (1 << 20); i++) mainmem[i] = pattern(32'h0200_0000 + 32'(i * 4));
    for (int i = 0; i < (1 << 18); i++) vmem[i] = pattern(32'h0680_0000 + 32'(i * 4));
    for (int i = 0; i < 512; i++) begin palmem[i] = pattern(32'h0500_0000 + 32'(i * 4)); oammem[i] = pattern(32'h0700_0000 + 32'(i * 4)); end
    for (int i = 0; i < 1024; i++) iomem[i] = pattern(32'h0400_0000 + 32'(i * 4));
    for (int i = 0; i < 32; i++) regfile[i] = 0;
    repeat (4) @(negedge clk); rst = 0; repeat (20) @(negedge clk);
    // per-route timing (TIMING.md dma rows: DS, Pocket #2855, x100 bus cycles a unit)
    run("main_to_vram", 32'h0210_0000, 32'h0682_0000, 512, 2, 0, 0, 207, 469, 1);
    run("main_to_vram", 32'h0211_0000, 32'h0682_8000, 512, 4, 0, 0, 315, 340, 1);
    run("vram_to_main", 32'h0680_0000, 32'h0220_0000, 512, 2, 0, 0, 205, 600, 1);
    run("vram_to_main", 32'h0680_4000, 32'h0221_0000, 512, 4, 0, 0, 408, 600, 1);
    run("vram_to_vram", 32'h0680_8000, 32'h0683_0000, 512, 2, 0, 0, 300, 2563, 1);
    run("vram_to_vram", 32'h0680_C000, 32'h0683_8000, 512, 4, 0, 0, 500, 2395, 1);
    run("main_to_pal", 32'h0212_0000, 32'h0500_0000, 512, 2, 0, 0, 209, 369, 1);
    run("main_to_pal", 32'h0212_1000, 32'h0500_0000, 512, 4, 0, 0, 320, 338, 1);
    run("main_to_oam", 32'h0212_2000, 32'h0700_0000, 512, 2, 0, 0, 209, 369, 1);
    run("main_to_oam", 32'h0212_3000, 32'h0700_0000, 512, 4, 0, 0, 208, 338, 1);
    run("main_to_io", 32'h0212_4000, 32'h0400_0240, 512, 2, 0, 2, 207, 419, 1);
    run("main_to_io", 32'h0212_5000, 32'h0400_0240, 512, 4, 0, 2, 206, 250, 1);
    run("main_to_gxport", 32'h0212_6000, 32'h0400_0440, 512, 4, 0, 2, 208, 300, 1);
    run("main_to_main", 32'h0213_0000, 32'h0230_0000, 256, 2, 0, 0, 1600, 1800, 1);
    run("main_to_main", 32'h0213_1000, 32'h0231_0000, 256, 4, 0, 0, 1800, 1800, 1);
    // correctness: overlapping VRAM copies (a write into the line ahead, reads of lines with posted words),
    // odd halves, decrementing and fixed sources, other sources to main RAM, a FILL1 run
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
    $display("DMA_ENGINE UALL=%0d RFIX=%0d PMM=%0d errors %0d", UALL, RFIX, PMM, total_err);
    if (total_err != 0) $fatal(1, "DMA_ENGINE_FAIL");
    $finish;
  end
  initial begin #200ms; $fatal(1, "TIMEOUT"); end
endmodule
