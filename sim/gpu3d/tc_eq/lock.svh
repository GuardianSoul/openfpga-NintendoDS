// The engine with LFP, C0R, HC0R, VPE and LTM beside the engine of BASE at the card's parameters (sim only: gpu3d_geom with GX_A123_EQ and this directory first on
// the include path; run.sh here). As sim/gpu3d/eng_eq/lock.svh: the base runs open loop on the same inputs, and every output is compared at every clock
// (mrd_data, which is R, only in its mrd_cap clock: gpu3d_geom reads it only then).
    logic        r0_e_pop, r0_swap_ack, r0_oc_valid, r0_oc_rej, r0_oc_quad, r0_boxres, r0_test_done, r0_ovf_set;
    logic [EAW-1:0] r0_e_addr; logic [$bits(dp)-1:0] r0_dp;
    logic [11:0] r0_npoly; logic [12:0] r0_nvert; logic [$bits(ncp)-1:0] r0_ncp; logic [$bits(ncv)-1:0] r0_ncv;
    logic        r0_mrd_ack, r0_mrd_cap; logic [31:0] r0_mrd_data, r0_tst_q;
    logic        r0_po_valid, r0_po_type, r0_po_wv; logic [127:0] r0_po_data; logic [10:0] r0_po_index;
    logic [1:0]  r0_po_wk; logic [31:0] r0_po_wd;
    logic        r0_ks_we, r0_sort_go, r0_sort_manual; logic [10:0] r0_ks_idx; logic [16:0] r0_ks_key; logic [11:0] r0_sort_n;
    logic        r0_so_we, r0_so_done; logic [10:0] r0_so_pos, r0_so_idx; logic [10:0] r0_dbg_upc; logic r0_idle;
    gpu3d_gxeng_r0 #(.EAW(EAW), .FWT(FWT), .RFA2(RFA2), .DSA(DSA), .LHLD(LHLD), .CUL1(CUL1), .NALU(NALU), .CLU1(CLU1), .LVO(LVO), .TXW(TXW), .MTF(MTF), .M32(M32), .SMALL(SMALL), .DIV_R4(DIV_R4), .DIV_P2X(DIV_P2X), .RF_PUMP(RF_PUMP), .RF_W2(RF_W2), .DS_STRIPCLIP(DS_STRIPCLIP), .DS_FARREJ(DS_FARREJ), .DS_CLIPRED(DS_CLIPRED), .USORT(USORT), .LUNIT(LUNIT), .VFIN(VFIN), .FF(FF), .FF_VTX(FF_VTX), .FF_TC1(FF_TC1), .FU_SHDIV(FU_SHDIV), .FU_ZSH(FU_ZSH), .FU_XY1(FU_XY1), .FU_BG(FU_BG), .MS(MS), .PU_CM(PU_CM), .BEGF(BEGF), .EPV(EPV), .FBS(FBS), .LFU(LFU), .FDIV(FDIV), .LPIPE(LPIPE), .LSTATE(LSTATE), .MXF(MXF), .BEGS(BEGS), .VMM(VMM), .CLU(CLU), .DSCNT(DSCNT), .CULU(CULU), .TGN(TGN), .TG3(TG3), .MXH(MXH), .MPC(MPC), .PFM(PFM), .TSP(TSP), .TSP2(TSP2), .TSP3(TSP3), .SPLIT(SPLIT), .PAR(GX_PAR),
                  .VC_M10K(ENG_TM10K), .STK_M10K(ENG_M10K), .VOC_M10K(ENG_TM10K)) u_eng_r0 (
        .clk, .clk_2x, .rst, .e_addr(r0_e_addr), .e_data, .mx, .e_avail, .e_pop(r0_e_pop), .e_more, .dp(r0_dp), .zerodot, .zdw,
        .swap_go, .swap_ack(r0_swap_ack), .oc_valid(r0_oc_valid), .oc_rej(r0_oc_rej), .oc_quad(r0_oc_quad),
        .boxres(r0_boxres), .test_done(r0_test_done), .npoly(r0_npoly), .nvert(r0_nvert), .ncp(r0_ncp), .ncv(r0_ncv), .ovf_set(r0_ovf_set),
        .mrd_req, .mrd_sel(mrd_selx), .mrd_ack(r0_mrd_ack), .mrd_data(r0_mrd_data), .mrd_cap(r0_mrd_cap), .tst_ra, .tst_q(r0_tst_q),
        .po_valid(r0_po_valid), .po_ready, .s_draw, .po_type(r0_po_type), .po_data(r0_po_data), .po_index(r0_po_index),
        .po_wv(r0_po_wv), .po_wk(r0_po_wk), .po_wd(r0_po_wd),
        .ks_we(r0_ks_we), .ks_idx(r0_ks_idx), .ks_key(r0_ks_key), .sort_go(r0_sort_go), .sort_manual(r0_sort_manual),
        .sort_n(r0_sort_n), .sort_busy, .so_we(r0_so_we), .so_pos(r0_so_pos), .so_idx(r0_so_idx), .so_done(r0_so_done),
        .dbg_upc(r0_dbg_upc), .idle(r0_idle));
    wire [699:0] r0_ov = {r0_e_addr, r0_e_pop, r0_dp, r0_swap_ack, r0_oc_valid, r0_oc_rej, r0_oc_quad, r0_boxres, r0_test_done,
        r0_npoly, r0_nvert, r0_ncp, r0_ncv, r0_ovf_set, r0_mrd_ack, r0_mrd_cap ? r0_mrd_data : 32'd0, r0_mrd_cap, r0_tst_q, r0_po_valid, r0_po_type, r0_po_data, r0_po_index,
        r0_po_wv, r0_po_wk, r0_po_wd, r0_ks_we, r0_ks_idx, r0_ks_key, r0_sort_go, r0_sort_manual, r0_sort_n,
        r0_so_we, r0_so_pos, r0_so_idx, r0_so_done, r0_dbg_upc, r0_idle};
    wire [699:0] e_ov = {e_addr, e_pop, dp, swap_ack, oc_valid, oc_rej, oc_quad, boxres, test_done,
        npoly, nvert, ncp, ncv, ovf_set, mrd_ack, mrd_cap ? mrd_data : 32'd0, mrd_cap, tst_q, po_valid, po_type, po_data, po_index,
        po_wv, po_wk, po_wd, ks_we, ks_idx, ks_key, sort_go, sort_manual, sort_n,
        e_so_we, e_so_pos, e_so_idx, e_so_done, dbg_upc, dbg_idle};
    longint eq_q = 0;                                                   // clocks with another word out of the register file
    always_ff @(posedge clk) if (!rst && {u_eng.qa, u_eng.qb} != {u_eng_r0.qa, u_eng_r0.qb}) eq_q <= eq_q + 1;
    longint eq_cy = 0, eq_m = 0, eq_po = 0;
    always_ff @(posedge clk) begin
        eq_cy <= eq_cy + 1;
        if (!rst) begin
            if (po_valid && po_ready) eq_po <= eq_po + 1;
            if (e_ov != r0_ov) begin
                eq_m <= eq_m + 1;
                if (eq_m < 10) $display("ENGEQ differs at clock %0d: new %h base %h", eq_cy, e_ov, r0_ov);
            end
        end
    end
    logic eq_vb = 1'b0;
    always_ff @(posedge clk) begin
        eq_vb <= vblank;
        if (vblank && !eq_vb) $display("ENGEQ clocks %0d: %0d differing clocks; %0d records out; register file %0d", eq_cy, eq_m, eq_po, eq_q);
    end
    final $display("ENGEQ clocks %0d: %0d differing clocks; %0d records out; register file %0d", eq_cy, eq_m, eq_po, eq_q);
