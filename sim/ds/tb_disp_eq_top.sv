// sim/ds/disp_eq.sh: nds_disp (with its 2D engine) as one Verilated model,
// built twice (the version at REF and the working tree) and run in lockstep
// by sim/ds/tb_disp_eq.cpp. Every output is compared every clock, and the
// state-copy stream into gpu2d (st_eng/st_addr/st_data) whenever st_we.
module tb_disp_eq_top
    import gpu2d_pkg::*;
#(
    parameter bit AR_RAM = 1, parameter bit WST_RF = 1, parameter int TEX_IDXW = 6,
    parameter bit MOSAIC = 1, parameter bit OAM_CPU = 0, parameter bit TAG_MLAB = 0,
    parameter int HURRY_AT = 0
) (
    input  logic        clk, rst, vram_wr, tb_x230, tb_skip,   // Fill Screen's 230 lines as this frame has them (TB_X230), a frame Fast Forward skips
    output logic        l3d_go,
    output logic [7:0]  l3d_line, l3d_raddr,
    input  logic [31:0] l3d_rdata,
    input  logic        io_req, io_cpu, io_we,
    input  logic [3:0]  io_be,
    input  logic [12:2] io_addr,
    input  logic [31:0] io_wdata,
    output logic [31:0] io_rdata,
    input  logic [15:0] powcnt1,
    input  logic [3:0]  lcdc_ab,
    output logic [8:0]  vcount,
    output logic        line_start,
    output logic [1:0]  irq_vblank, irq_hblank, irq_vcount,
    output logic        dma_vblank, dma_hblank, dma_dstart, dma_dstop, dma_mmstop, frame_start,
    output logic        vr_req,
    output logic [17:0] vr_blk,
    input  logic        vr_ack, vr_rvalid,
    input  logic [63:0] vr_rdata,
    output logic        cap_we,
    output logic [17:0] cap_addr,
    output logic [15:0] cap_data,
    input  logic        cap_ready,
    input  logic        pal_we, oam_we,
    input  logic [8:0]  po_waddr,
    input  logic [31:0] po_wdata,
    input  logic [3:0]  po_be,
    output logic [31:0] pal_cq,
    output logic [17:0] pal_ra,          // the words of the palettes the OBJ and the BG engine read in this clock (--palhit)
    input  logic        oam_cre,
    output logic        oam_cgnt,
    output logic [31:0] oam_cq,
    output logic        px_valid, px_eng,
    output logic [7:0]  px_line, px_x,
    output logic [17:0] px_rgb,
    output logic        stat_late, hurry2d,
    output logic [4:0]  diag_d_ev,
    output logic [15:0] diag_d_bgmax,
    output logic        diag_v_start, diag_v_stop, diag_l2d_v,
    output logic [8:0]  diag_l2d_line,
    output logic        st_we, st_eng,
    output logic [4:0]  st_addr,
    output logic [31:0] st_data,
    output logic [3:0]  q_state,         // {Q_PRE copy step running, q}
    output logic [31:0] en_chk, en_err,  // the layer-enable rule's checks and failures (below)
    output logic [31:0] rp_chk, rp_err,  // TB_RPR: the reference points' rule (below)
    output logic [31:0] wy_chk, wy_err,  // TB_WYR: the window words (below)
    output logic [31:0] wx_chk, wx_err,  // TB_WXR: the windows' edges a line leaves behind (below)
    output logic [31:0] pd_chk, pd_err, pd_col   // TB_PRD: the words behind the shared read port, and the CPU's reads in a sequencer's clock (below)
);
    blk_t blk;
    assign vr_blk = blk;
    nds_disp #(.AR_RAM(AR_RAM), .WST_RF(WST_RF), .TEX_IDXW(TEX_IDXW), .MOSAIC(MOSAIC), .OAM_CPU(OAM_CPU),
               .TAG_MLAB(TAG_MLAB), .HURRY_AT(HURRY_AT)
`ifdef TB_FULL     // the rest of the release's parameters (core_top_ds and TSP_2D 511, 2026-12-23), in both versions
               , .PRQ(1'b1), .OMQ(1'b1), .SZR(1'b1), .CBQ(1'b1), .PFN(1'b1), .CBD(1'b1), .CFL(1'b1), .OPFT(1'b1), .OTEX_IDXW(8), .THASH(0), .WSPLIT(3)
`elsif TB_PRQ
               , .PRQ(1'b1)
`endif
`ifdef TB_LBX
               , .LBX(1'b1)
`endif
`ifdef TB_RPR
               , .RPR(1'b1)
`endif
`ifdef TB_WYR
               , .WYR(1'b1)
`endif
`ifdef TB_LNC
               , .LNC(1'b1)
`endif
`ifdef TB_SWR
               , .SWR(1'b1)
`endif
`ifdef TB_WXR
               , .WXR(1'b1)
`endif
`ifdef TB_LAD
               , .LAD(1'b1)
`endif
`ifdef TB_PRD
               , .PRD(1'b1)
`endif
`ifdef TB_RMP
               , .RMP(1'b1)
`endif
`ifdef TB_ORW
               , .ORW(1'b1)
`endif
`ifdef TB_OBW
               , .OBW(1'b1)
`endif
`ifdef TB_PALH
               , .PALH(2'b11)
`endif
`ifdef TB_X230     // Fill Screen's 38 extra lines (tb_disp_eq --x230, --xoff, --xflip)
               , .X230(1'b1)
`endif
               ) u (
`ifdef TB_X230
        .x230(tb_x230),
`endif
`ifdef TB_FF        // the version with Fast Forward's ports (2026-12-27), off; (mutants: a jump, a skipped frame that is not asked for)
  `ifdef TB_FF_JUMP_MUT
        .ff_jump(vcount == 9'd100 && l3d_go), .ff_hold(1'b0), .ff_skip(1'b0),
  `elsif TB_FF_SKIP_MUT
        .ff_jump(1'b0), .ff_hold(1'b0), .ff_skip(vcount == 9'd50),
  `else
        .ff_jump(1'b0), .ff_hold(1'b0), .ff_skip(tb_skip),
  `endif
        .ff_ev(), .ff_idle(), .ff_cap(),
`endif
        .vram_wr, .l3d_go, .l3d_line, .l3d_raddr, .l3d_rdata, .clk, .rst,
        .io_req, .io_cpu, .io_we, .io_be, .io_addr, .io_wdata, .io_rdata, .powcnt1, .lcdc_ab,
        .vcount, .line_start, .irq_vblank, .irq_hblank, .irq_vcount,
        .dma_vblank, .dma_hblank, .dma_dstart, .dma_dstop, .dma_mmstop, .frame_start,
        .vr_req, .vr_blk(blk), .vr_ack, .vr_rvalid, .vr_rdata,
        .cap_we, .cap_addr, .cap_data, .cap_ready,
        .pal_we, .oam_we, .po_waddr, .po_wdata, .po_be, .pal_cq, .oam_cre, .oam_cgnt, .oam_cq,
        .px_valid, .px_eng, .px_line, .px_x, .px_rgb, .stat_late, .hurry2d,
        .diag_d_ev, .diag_d_bgmax, .diag_v_start, .diag_v_stop, .diag_l2d_v, .diag_l2d_line);
    assign pal_ra  = {u.u_gpu2d.opal_ra, u.u_gpu2d.bpal_ra};
    assign st_we   = u.st_we;
    assign st_eng  = u.st_eng;
    assign st_addr = u.st_addr;
`ifdef TB_SWR       // (the layout without SWR; word 20's bit 31 is not compared)
    assign st_data = u.st_data0;
`else
    assign st_data = u.st_data;
`endif
    assign q_state = {u.pc != 4'd0, 3'(u.q)};
    // the layer-enable rule (DISPCNT 8..12, R168 relaxed, plan-next 18): two
    // stages from the HBlank sequencer (melonDS): the enables used for a line
    // are those sampled at this Q_PRE AND those sampled two Q_PREs earlier
    // (an enable shows two lines later, a disable at once). A spec model on
    // the engine's own samples (dlatch[x][0][5:1] is DISPCNT[12:8] at Q_PRE);
    // the version before the relax (three stages) fails it
    logic       pre_d [2];
    logic [4:0] eh0 [2], eh1 [2];
    initial begin en_chk = 32'd0; en_err = 32'd0; end
    always_ff @(posedge clk) begin
        logic [31:0] c, e;
        c = en_chk; e = en_err;
        for (int x = 0; x < 2; x++) begin
`ifdef TB_PRD       // (the step waits while the CPU reads a display register out of u_pr)
            pre_d[x] <= !rst && u.q == 3'd2 && u.pc == 4'd0 && (x == 0 ? powcnt1[1] : powcnt1[9]) && !u.cr;
`else
            pre_d[x] <= !rst && u.q == 3'd2 && u.pc == 4'd0 && (x == 0 ? powcnt1[1] : powcnt1[9]);
`endif
            if (rst) begin
                eh0[x] <= 5'd0; eh1[x] <= 5'd0;
            end else if (pre_d[x]) begin
                logic [4:0] dn;
                dn = u.dlatch[x][0][5:1];
                eh1[x] <= eh0[x]; eh0[x] <= dn;
                c = c + 32'd1;
                if (u.layer_en[x] != (eh1[x] & dn)) e = e + 32'd1;
            end
        end
        en_chk <= c; en_err <= e;
    end

    initial begin rp_chk = 32'd0; rp_err = 32'd0; wy_chk = 32'd0; wy_err = 32'd0; wx_chk = 32'd0; wx_err = 32'd0; pd_chk = 32'd0; pd_err = 32'd0; pd_col = 32'd0; end
`ifdef TB_PRD
    wire       tw_cr = u.cr;             // (PRD: a CPU read has the port, the sequencer's step waits)
`else
    wire       tw_cr = 1'b0;
`endif
    wire       tw_we = io_req && io_we && !io_cpu && (io_addr[12] ? powcnt1[9] : powcnt1[1]);
    wire [4:0] tw_w  = io_addr[6:2];
`ifdef TB_RPR
    // nds_disp RPR's rule for the affine reference points, in registers: the CPU's word (m_reg) is what the CPU wrote last, by halfwords;
    // at a line's copy (Q_PRE, one reference a clock) a reference written since the last copy takes it, another its stepped value; the line
    // is drawn with that (m_int; a BG within a mosaic block keeps the block's), and PostDraw adds PB / PD to it if the layer is on (at a
    // frame's start: takes m_reg). A write in the clock of the copy or later is the next line's. Only the clocks come from the design
    logic [27:0] m_reg [8], m_run [8], m_snap [8], m_int [8];
    logic [15:0] m_p [8], m_pq, m_pd;
    logic        m_new [8], m_pv;
    logic [2:0]  m_pa;
    always_ff @(posedge clk) begin
        logic [2:0]  a;
        logic        en;
        logic [27:0] v;
        if (rst) begin
            m_pv <= 1'b0;
            for (int k = 0; k < 8; k++) begin
                m_reg[k] <= 28'd0; m_run[k] <= 28'd0; m_snap[k] <= 28'd0; m_int[k] <= 28'd0; m_p[k] <= 16'd0; m_new[k] <= 1'b0;
            end
        end else begin
            a = u.c_n[2:0];
            if (u.q == 3'd2 && !u.c_n[3] && !u.sw_h && !tw_cr) begin
                m_snap[a] <= m_new[a] ? m_reg[a] : m_run[a];
                m_new[a] <= 1'b0;
            end
            if (u.q == 3'd2 && u.c_n[3] && !u.sw_h)
                for (int k = 0; k < 8; k++) if (u.pc_m[k/2]) m_int[k] <= m_snap[k];
            if (u.q == 3'd5 && !u.c_n[3] && !u.pk_ph && !u.sw_h && !tw_cr) m_pq <= m_p[a];
            if (u.q == 3'd5 && !u.c_n[3] && u.pk_ph) begin
                en = (a[2] ? powcnt1[9] : powcnt1[1]) && u.layer_en[a[2]][2+a[1]];
                m_run[a] <= en && u.q_reset ? m_reg[a] : m_snap[a] + (en ? {{12{m_pq[15]}}, m_pq} : 28'd0);
            end
            // the CPU: BGxX / BGxY by halfwords; PB / PD (stored a clock after the write)
            m_pv <= tw_we && (tw_w == 5'h08 || tw_w == 5'h09 || tw_w == 5'h0C || tw_w == 5'h0D) && io_be[3:2] == 2'b11;
            m_pa <= {io_addr[12], tw_w[2], tw_w[0]}; m_pd <= io_wdata[31:16];
            if (m_pv) m_p[m_pa] <= m_pd;
            if (tw_we && (tw_w == 5'h0A || tw_w == 5'h0B || tw_w == 5'h0E || tw_w == 5'h0F)) begin
                a = {io_addr[12], tw_w[2], tw_w[0]};
                if (io_be[1:0] == 2'b11) begin m_reg[a][15:0]  <= io_wdata[15:0];  m_new[a] <= 1'b1; end
                if (io_be[3:2] == 2'b11) begin m_reg[a][27:16] <= io_wdata[27:16]; m_new[a] <= 1'b1; end
            end
            if (st_we && st_addr >= 5'd7 && st_addr <= 5'd10) begin
                v = m_int[{st_eng, 2'(st_addr + 5'd1)}];
                rp_chk <= rp_chk + 32'd1;
                if (st_data[27:0] != v) begin
                    rp_err <= rp_err + 32'd1;
                    if (rp_err < 32'd6) $display("RPR rule: engine %b word %0d is %07x, not %07x", st_eng, st_addr, st_data[27:0], v);
                end
            end
        end
    end
`endif
`ifdef TB_WYR
    // nds_disp WYR: the word read after a line's start is what registers would hold at that clock
    logic [31:0] y_reg [2], y_q;
    always_ff @(posedge clk) begin
        if (rst) begin y_reg[0] <= 32'd0; y_reg[1] <= 32'd0; end
        else begin
            if (tw_we && tw_w == 5'h11) for (int b = 0; b < 4; b++) if (io_be[b]) y_reg[io_addr[12]][b*8 +: 8] <= io_wdata[b*8 +: 8];
            if (u.wv_go) y_q <= y_reg[u.wv_x];
            if (u.wv_c) begin
                wy_chk <= wy_chk + 32'd1;
                if (u.pr_q != y_q) begin
                    wy_err <= wy_err + 32'd1;
                    if (wy_err < 32'd6) $display("WYR: engine %b's window word is %08x, not %08x", u.wv_e, u.pr_q, y_q);
                end
            end
        end
    end
`endif
`ifdef TB_PRD
    // nds_disp PRD: a copy of u_pr, written as it is. Every state word, and every word the CPU reads, is what that copy held at its own address in
    // the clock the design asked for it (a write in that clock comes after it)
    logic [31:0] s_ram [64], s_st, s_io;
    logic        s_stv, s_iov;
    logic [4:0]  s_w;
    logic [3:0]  s_mc [2];      // the lines left of each engine's BG mosaic block: one less a line, however long a read holds the step that counts
    logic        s_mcd;
    function automatic logic [5:0] s_map(input logic g, input logic [4:0] k);
        case (k)
            5'd0: return {1'b1, g, 4'd0};   5'd1: return {1'b1, g, 4'd1};    5'd2: return {1'b1, g, 4'd2};    5'd3: return {1'b0, g, 4'd0};
            5'd4: return {1'b0, g, 4'd1};   5'd5: return {1'b0, g, 4'd2};    5'd6: return {1'b0, g, 4'd3};    5'd7: return {1'b1, g, 4'd12};
            5'd8: return {1'b1, g, 4'd13};  5'd9: return {1'b1, g, 4'd14};   5'd10: return {1'b1, g, 4'd15};  5'd11: return {1'b0, g, 4'd4};
            5'd12: return {1'b0, g, 4'd5};  5'd13, 5'd14: return {1'b1, g, 4'd6};  5'd15: return {1'b1, g, 4'd3};  5'd16: return {1'b1, g, 4'd7};
            5'd17: return {1'b1, g, 4'd8};  5'd18: return {1'b1, g, 4'd4};   5'd19: return {1'b1, g, 4'd5};   5'd20: return {1'b1, g, 4'd10};
            default: return {1'b1, g, 4'd11};
        endcase
    endfunction
    function automatic logic [5:0] s_cpu(input logic g, input logic [4:0] r);
        case (r)
            5'h00: return {1'b1, g, 4'd0};  5'h02: return {1'b1, g, 4'd1};  5'h03: return {1'b1, g, 4'd2};  5'h12: return {1'b1, g, 4'd3};
            5'h14: return {1'b1, g, 4'd4};  5'h1B: return {1'b1, g, 4'd5};  default: return 6'b11_1010;
        endcase
    endfunction
    wire s_rd = io_req && !io_we && !io_cpu && (tw_w == 5'h00 || tw_w == 5'h02 || tw_w == 5'h03 || tw_w == 5'h12 || tw_w == 5'h14 || tw_w == 5'h1B
                                                || tw_w == 5'h19 && !io_addr[12]);
    always_ff @(posedge clk) begin
        logic [31:0] x;
        logic        bad;
        for (int b = 0; b < 4; b++) if (u.pr_we[b]) s_ram[u.pr_wa][b*8 +: 8] <= u.pd_s[b*8 +: 8] & u.pd_m[b*8 +: 8];
        s_stv <= !rst && u.q == 3'd3 && !s_rd; s_st <= s_ram[s_map(u.q_eng, u.q_word)];
        s_iov <= !rst && s_rd; s_io <= s_ram[s_cpu(io_addr[12], tw_w)]; s_w <= tw_w;
        if (rst) begin s_mc[0] <= 4'd0; s_mc[1] <= 4'd0; s_mcd <= 1'b0; end
        else if (u.q != 3'd5) s_mcd <= 1'b0;
        else if (!s_mcd && u.c_n == 4'd0 && u.pk_ph && !s_rd) begin
            s_mcd <= 1'b1;
            for (int e = 0; e < 2; e++) if (u.eng_en(e)) s_mc[e] <= u.q_reset || s_mc[e] == 4'd0 ? u.bgmos[e][1] : s_mc[e] - 4'd1;
        end
        if (!rst) begin
            x = s_w == 5'h1B ? {16'd0, s_io[31:16]} : s_io;
            bad = s_stv != st_we || s_stv && u.pr_q != s_st || s_iov && (s_w == 5'h19 ? io_rdata[30:0] != x[30:0] : io_rdata != x);
            for (int e = 0; e < 2; e++) if (u.bgmosc[e] != s_mc[e]) begin
                pd_err <= pd_err + 32'd1;
                if (pd_err < 32'd6) $display("PRD: engine %0d has %0d mosaic lines left, not %0d", e, u.bgmosc[e], s_mc[e]);
            end
            pd_chk <= pd_chk + 32'(s_stv) + 32'(s_iov);
            pd_col <= pd_col + 32'(s_rd && (u.q == 3'd2 || u.q == 3'd3 || u.q == 3'd5 || u.wv[0]));
            if (bad) begin
                pd_err <= pd_err + 32'd1;
                if (pd_err < 32'd6) $display("PRD: state word %b/%b %08x, not %08x; the CPU reads (%b, %02x) %08x, not %08x", st_we, s_stv, u.pr_q, s_st, s_iov, s_w, io_rdata, x);
            end
        end
    end
`endif
`ifdef TB_WXR
    // nds_disp WXR: what a drawn line leaves behind is X1 > X2 of WIN0H / WIN1H as they were in the clock its word 13 was read
    logic [31:0] x_reg [2];
    logic [1:0]  x_fl [2];
    always_ff @(posedge clk) begin
        if (rst) begin x_reg[0] <= 32'd0; x_reg[1] <= 32'd0; end
        else begin
            if (tw_we && tw_w == 5'h10) for (int b = 0; b < 4; b++) if (io_be[b]) x_reg[io_addr[12]][b*8 +: 8] <= io_wdata[b*8 +: 8];
            if (u.q == 3'd3 && u.q_word == 5'd13)
                x_fl[u.q_eng] <= {x_reg[u.q_eng][31:24] > x_reg[u.q_eng][23:16], x_reg[u.q_eng][15:8] > x_reg[u.q_eng][7:0]};
            if (u.q == 3'd5 && u.c_n == 4'd0 && u.pk_ph && u.q_draw && u.q_line < 9'd192) begin
                wx_chk <= wx_chk + 32'd1;
                if ({u.w1x[0], u.w0x[0]} != x_fl[0] || {u.w1x[1], u.w0x[1]} != x_fl[1]) begin
                    wx_err <= wx_err + 32'd1;
                    if (wx_err < 32'd6) $display("WXR: line %0d leaves %b%b %b%b, not %b %b", u.q_line, u.w1x[1], u.w0x[1], u.w1x[0], u.w0x[0], x_fl[1], x_fl[0]);
                end
            end
        end
    end
`endif
endmodule
