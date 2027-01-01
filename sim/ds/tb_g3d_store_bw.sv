// nds_g3d_store on the real main-RAM path (nds_mr_arb, nds_psram, two cram_model chips) with the CPUs/DMA's traffic
// beside it: core_top_ds STORE_BW (the store's block writes and pair reads, plan-next §26 a) against STORE_BW 0
// (sim/ds/store_bw_test.sh). Frames of records go in through the geometry side while the raster draws the frame
// before (the writer and the loader share the port as in the core); every beat must be the expected one (per line,
// the polygons covering it in render order, each its header and vertices, then the end-of-line beat), and every
// fabric read of a word the fabric wrote must return it. The beats are also logged (+beatlog), so the runs with the
// switch on and off compare one for one.
//   +stream=FILE  the store's input from a full-core run (nds_g3d_store +g3dstream: H/V records, S sort, D swap)
//   +scene=N      without a stream: N random frames (polygons of 3-10 vertices, 1-60 lines)
//   +frames=N     at most N frames; +skip=N: the stream's first N frames are left out
//   +fabric=P     the fabric asks P % of its free clocks (default 40): word writes, 16-byte and 32-byte reads
//   +fill5        a color's low nibble is the same everywhere: ones unless its five bits are 0, as the engine makes it
//   +vw4          a vertex record's words in four clocks, 0, 1, 3 and 2, the last with its push (as gpu3d_gxfin)
//   VTX_RG 1      with VTX_FIN: lines 2 and 3 the other way round
//   VTX_FIN 1     the vertex records in gpu3d_gxfin's layout; the beats must be the same ones (sim/ds/store_vfin_eq.sh)
//   +seed=N, +beatlog=FILE (every beat), +hashlog=FILE (each frame's beat count and a hash of its beats: the stream's
//   frames are ~80K beats each)
// Clocks and chips as tb_bw (sim/pocket/psram_eq); the store, arbiter and psram take the card's parameters.
`timescale 1ps/1ps
`default_nettype none
module tb_g3d_store_bw #(parameter bit WBLK = 1'b0, parameter bit LBLK = 1'b0, parameter integer BW_EARLY = 0,
                         parameter int SL = 9, parameter int CL = 10, parameter bit DROP = 1'b1, parameter int WQ_AW = 6,
                         parameter bit URG = 1'b1, parameter integer SBW = 0, parameter bit VTX_FIN = 1'b0, parameter bit VTX_RG = 1'b0,
                         parameter bit FLINK = 1'b0, parameter bit ORDX = 1'b0,
                         parameter integer SBW_LC = 6, parameter integer SBW_EARLY = 0, parameter bit FG = 1'b0, parameter bit B16 = 1'b0,
                         parameter integer BWM = 0);
    reg clk_mem = 0, clk_sys = 0, clk_cram = 0;
    always #4973 clk_mem = !clk_mem;
    initial begin #14919; forever begin clk_sys = 1; #7460; clk_sys = 0; #7459; end end
    always @(clk_mem) clk_cram <= #6838 clk_mem;
    reg rst_sys = 1, rst_mem = 1;
    wire clk = clk_sys, rst = rst_sys;

    // ---------------- the store
    logic         po_valid = 0, po_type = 0, po_wv = 0;
    logic [10:0]  po_index = '0;
    logic [1:0]   po_wk = '0;
    logic [31:0]  po_wd = '0;
    logic         po_ready;
    logic         so_we = 0, so_done = 0;
    logic [10:0]  so_pos = '0, so_idx = '0;
    logic [11:0]  so_count = '0;
    logic         drawing, lists_bld, frame_go = 0;
    logic [3:0]   diag_ld;
    logic         ps_line_req = 0, ps_valid, ps_ready = 1;
    logic [7:0]   ps_line_y = '0;
    logic [1:0]   ps_type;
    logic [127:0] ps_data, ps_vdata;
    wire  [127:0] ps_d = ps_type == 2'd1 ? ps_vdata : ps_data;
    logic         g_req, g_we, g_ack, g_rvalid, g_urg, g_n8, g_w4, g_wnext;
    logic [22:2]  g_addr;
    logic [31:0]  g_wdata, mr_rdata;
    nds_g3d_store #(.SL(SL), .CL(CL), .DROP(DROP), .WQ_AW(WQ_AW), .URG(URG), .VTX_RGB_PACK(1'b1), .VTX_FIN(VTX_FIN), .VTX_RG(VTX_RG), .WBLK(WBLK), .LBLK(LBLK), .FLINK(FLINK), .ORDX(ORDX)) dut (
        .clk, .rst, .po_valid, .po_ready, .po_type, .po_data(128'd0), .po_index, .po_wv, .po_wk, .po_wd,
        .so_we, .so_pos, .so_idx, .so_done, .l230(1'b0), .so_count, .drawing, .lists_bld, .frame_go, .abort(1'b0), .diag_ld,
        .ps_line_req, .ps_line_y, .y_lim(9'd255), .ps_valid, .ps_ready, .ps_type, .ps_data, .ps_vdata,
        .p_req(g_req), .p_we(g_we), .p_addr(g_addr), .p_wdata(g_wdata), .p_n8(g_n8), .p_w4(g_w4), .p_wnext(g_wnext),
        .p_ack(g_ack), .p_rvalid(g_rvalid), .p_rdata(mr_rdata), .p_wdrained(1'b1), .p_urg(g_urg));

    // ---------------- the fabric's side, the arbiter, the controller, the chips
    logic         a_req = 0, a_we = 0, a_n8 = 0, a_ack, a_rvalid, a_wnext;
    logic [21:2]  a_addr = '0;
    logic [3:0]   a_be = '0;
    logic [31:0]  a_wdata = '0;
    longint       cyc = 0;
    logic         a_w4 = 0, a_n16 = 0;
    wire          mr_n16;
    wire          mr_req, mr_we, mr_ack, mr_rvalid, mr_n8, mr_w4, mr_wnext;
    wire  [22:2]  mr_addr;
    wire  [3:0]   mr_be;
    wire  [31:0]  mr_wdata;
    nds_mr_arb #(.B_BLK(WBLK || LBLK), .FG(FG), .A_N16(B16)) arb (.clk, .rst, .a_w4, .a_n16,
        .a_req, .a_we, .a_addr, .a_be, .a_wdata, .a_ack, .a_rvalid, .a_n8, .a_wnext,
        .b_req(g_req), .b_we(g_we), .b_addr(g_addr), .b_wdata(g_wdata), .b_urg(g_urg), .b_n8(g_n8), .b_w4(g_w4),
        .b_ack(g_ack), .b_rvalid(g_rvalid), .b_wnext(g_wnext),
        .mr_req, .mr_we, .mr_addr, .mr_be, .mr_wdata, .mr_ack, .mr_rvalid, .mr_n8, .mr_n16, .mr_w4, .mr_wnext);
    wire init, cke;
    wire [21:16] n0a, n1a; wire [15:0] n0dq, n1dq; wire n0w, n1w;
    wire n0adv, n1adv, n0cre, n1cre, n0ce0, n0ce1, n1ce0, n1ce1, n0oe, n1oe, n0we, n1we, n0ub, n0lb, n1ub, n1lb;
    nds_psram #(.T_INIT(200), .B8(1), .BW(WBLK), .BW_EARLY(BW_EARLY), .STREAM(1), .CWF(1), .FE_RD(1), .SBW(SBW), .SBW_LC(SBW_LC), .SBW_EARLY(SBW_EARLY), .B16(B16), .BWM(BWM)) psram (.clk_sys, .clk_mem,
        .reset_sys(rst_sys), .reset_mem(rst_mem), .initialized(init),
        .s_req(mr_req), .s_we(mr_we), .s_addr({3'd0, mr_addr}), .s_wdata(mr_wdata), .s_be(mr_be), .s_ack(mr_ack),
        .s_rvalid(mr_rvalid), .s_rdata(mr_rdata), .s_n8(mr_n8), .s_n16(mr_n16), .s_w4(mr_w4), .s_wnext(mr_wnext),
        .chip_clk_en(cke), .cram0_a(n0a), .cram1_a(n1a), .cram0_dq(n0dq), .cram1_dq(n1dq), .cram0_wait(n0w), .cram1_wait(n1w),
        .cram0_adv_n(n0adv), .cram1_adv_n(n1adv), .cram0_cre(n0cre), .cram1_cre(n1cre),
        .cram0_ce0_n(n0ce0), .cram0_ce1_n(n0ce1), .cram1_ce0_n(n1ce0), .cram1_ce1_n(n1ce1),
        .cram0_oe_n(n0oe), .cram1_oe_n(n1oe), .cram0_we_n(n0we), .cram1_we_n(n1we),
        .cram0_ub_n(n0ub), .cram0_lb_n(n0lb), .cram1_ub_n(n1ub), .cram1_lb_n(n1lb));
    h1_chips #(.NAME("g"), .W_ADJ(1)) chips (.clk_mem, .clk_cram, .clk_en(cke), .c0a(n0a), .c1a(n1a), .c0dq(n0dq), .c1dq(n1dq),
        .c0w(n0w), .c1w(n1w), .c0adv(n0adv), .c1adv(n1adv), .c0cre(n0cre), .c1cre(n1cre), .c0ce0(n0ce0), .c0ce1(n0ce1),
        .c1ce0(n1ce0), .c1ce1(n1ce1), .c0oe(n0oe), .c1oe(n1oe), .c0we(n0we), .c1we(n1we), .c0ub(n0ub), .c0lb(n0lb),
        .c1ub(n1ub), .c1lb(n1lb));

    // ---------------- the fabric: random word writes, 16-byte reads and 32-byte reads (critical word first)
    // +fabmix: also 8- and 4-word block writes (nds_fabric A9_WG, DMA_WG) and 64-byte reads (the DMA's); each access's clocks from its request
    // to its last word are kept by kind
    string  fkind [6] = '{"word write", "4-word read", "8-word read", "8-word write", "4-word write", "16-word read"};
    longint fl [6]; int fc [6], fmx [6], fmix = 0; logic [31:0] fblk [8]; int fbi = 0;
    int fab_pct = 40, f_bad = 0, f_chk = 0, f_n = 0;
    logic [31:0] fmem [int];
    bit fab_on = 0;
    initial begin
        void'($value$plusargs("fabric=%d", fab_pct)); if ($test$plusargs("fabmix")) fmix = 1;
        for (int i = 0; i < 6; i++) begin fl[i] = 0; fc[i] = 0; fmx[i] = 0; end
        wait (fab_on);
        forever begin
            int op, a, n; longint t0;
            @(posedge clk);
            if ($urandom_range(0, 99) >= fab_pct) continue;
            op = fmix != 0 ? $urandom_range(0, B16 ? 5 : 4) : $urandom_range(0, 2);
            a = $urandom_range(0, 4095) * 4 + $urandom_range(0, 3);       // 64 KiB of main RAM
            a_req <= 1; t0 = cyc; a_w4 <= op == 4; a_n16 <= op == 5; a_we <= op == 0 || op == 3 || op == 4; a_n8 <= op >= 2; a_addr <= 20'(a); a_be <= 4'($urandom_range(1, 15));
            for (int i = 0; i < 8; i++) fblk[i] = $urandom;
            a_wdata <= fblk[0]; fbi = 0;
            @(posedge clk);
            while (!a_ack) begin
                if (a_wnext) begin fbi++; if (fbi < 8) a_wdata <= fblk[fbi]; end
                @(posedge clk);
            end
            a_req <= 0; f_n++;
            if (op == 3 || op == 4) begin
                for (int i = 0; i < (op == 3 ? 8 : 4); i++) fmem[(a & (op == 3 ? ~7 : ~3)) + i] = fblk[i];
                a_n8 <= 0; a_w4 <= 0; a_we <= 0;
            end else
            if (op == 0) begin
                logic [31:0] v;
                v = fmem.exists(a) ? fmem[a] : 32'd0;
                for (int b = 0; b < 4; b++) if (a_be[b]) v[b*8 +: 8] = a_wdata[b*8 +: 8];
                if (fmem.exists(a) || a_be == 4'hF) fmem[a] = v;
            end else begin
                n = 0;
                while (n < (op == 5 ? 16 : op == 2 ? 8 : 4)) begin
                    if (a_rvalid) begin
                        int wa;
                        wa = op == 5 ? (a & ~15) + n : op == 2 ? ((a & ~7) | ((a + n) & 7)) : ((a & ~3) + n);
                        if (fmem.exists(wa)) begin
                            f_chk++;
                            if (a_rdata_q() !== fmem[wa]) begin
                                if (f_bad < 5) $display("FAIL: fabric read of word %h: %h, written %h", wa, mr_rdata, fmem[wa]);
                                f_bad++;
                            end
                        end
                        n++;
                    end
                    @(posedge clk);
                end
                a_n8 <= 0; a_n16 <= 0;
            end
            fl[op] += cyc - t0; fc[op]++; if (cyc - t0 > fmx[op]) fmx[op] = int'(cyc - t0);
        end
    end
    function automatic logic [31:0] a_rdata_q(); return mr_rdata; endfunction

    // ---------------- frames
    localparam int NP_MAX = 2048, NV_MAX = 16384;
    // the frame: polygons (header words, vertex count, first vertex record), render order, vertex records in order
    int          np, nvw;
    int          nv [NP_MAX], order [NP_MAX], v0 [NP_MAX];
    logic [31:0] hw [NP_MAX][4];
    logic [31:0] vw [NV_MAX][4];
    // a polygon's lines (nds_g3d_store: ytop to ybot - 1, at least ytop; not when its skip bit 107 is set)
    function automatic bit covers(int i, int y);
        int yt, yb;
        yt = int'(hw[i][2][31:25]) | (int'(hw[i][3][0]) << 7); yb = int'(hw[i][3][8:1]);
        return !hw[i][3][11] && y >= yt && (y == yt || y < yb) && yt < 192;
    endfunction
    typedef struct { logic [1:0] t; logic [127:0] d; } beat_t;
    beat_t exp_q [$];
    int    exp_frames [$];                       // beats per queued frame
    function automatic void expect_frame();
        int n0 = exp_q.size();
        for (int y = 0; y < 192; y++) begin
            for (int p = 0; p < np; p++) begin
                int i;
                beat_t b;
                i = order[p];
                if (!covers(i, y)) continue;
                b.t = 0; b.d = '0; b.d[106:0] = {hw[i][3][10:0], hw[i][2], hw[i][1], hw[i][0]};
                exp_q.push_back(b);
                for (int k = 0; k < nv[i]; k++) begin
                    b.t = 1; b.d = {12'd0, vw[v0[i] + k][3][19:0], vw[v0[i] + k][2], vw[v0[i] + k][1], vw[v0[i] + k][0]};
                    exp_q.push_back(b);
                end
            end
            begin beat_t b; b.t = 3; b.d = '0; exp_q.push_back(b); end
        end
        exp_frames.push_back(exp_q.size() - n0);
    endfunction

    // a vertex record's fields in gpu3d_gxfin's words (the bits without a meaning random, from numbers of their own: $urandom's go on as
    // without the layout)
    logic [31:0] jx = 32'h9E3779B9;
    function automatic logic [127:0] vfin(input logic [115:0] v);
        logic [8:0]  x9, r, g, b;
        logic [7:0]  y8;
        logic [23:0] z;
        logic [15:0] f, s, t;
        logic [31:0] j;
        {t, s, b, g, r, f, z, y8, x9} = v;
        jx ^= jx << 13; jx ^= jx >> 17; jx ^= jx << 5; j = jx;
        if (VTX_RG) return {r[0], r[8:4], j[19:10], s, g[0], g[8:4], j[9:0], t, z[23:10], y8, z[9], x9, b[0], b[8:4], z[8:0], j[20], f};
        return {g[0], g[8:4], j[9:0], t, r[0], r[8:4], j[19:10], s, z[23:10], y8, z[9], x9, b[0], b[8:4], z[8:0], j[20], f};
    endfunction
    bit vw4 = 0;
    initial vw4 = $test$plusargs("vw4");
    task automatic push_record(input bit typ, input int idx, input logic [31:0] w0i, input logic [31:0] w1i,
                               input logic [31:0] w2i, input logic [31:0] w3i);
        logic [31:0] w0, w1, w2, w3;
        {w3, w2, w1, w0} = VTX_FIN && typ ? vfin(116'({w3i, w2i, w1i, w0i})) : {w3i, w2i, w1i, w0i};
        if (vw4 && typ) begin
            for (int k = 0; k < 3; k++) begin
                @(negedge clk); po_wv = 1; po_wk = k == 2 ? 2'd3 : 2'(k); po_wd = k == 0 ? w0 : k == 1 ? w1 : w3;
            end
            @(negedge clk); po_wk = 2'd2; po_wd = w2; po_valid = 1; po_type = 1; po_index = 11'(idx);
            @(posedge clk);
            if (!po_ready) begin
                @(negedge clk); po_wv = 0;
                @(posedge clk); while (!po_ready) @(posedge clk);
            end
            @(negedge clk); po_wv = 0; po_valid = 0;
            return;
        end
        for (int k = 0; k < 4; k++) begin
            @(negedge clk); po_wv = 1; po_wk = 2'(k); po_wd = k == 0 ? w0 : k == 1 ? w1 : k == 2 ? w2 : w3;
        end
        @(negedge clk); po_wv = 0; po_valid = 1; po_type = typ; po_index = 11'(idx);
        @(posedge clk); while (!po_ready) @(posedge clk);
        @(negedge clk); po_valid = 0;
    endtask

    // the frames' own random numbers (xorshift64, from +seed), apart from $urandom: the fabric's and the raster's draws
    // depend on timing, which differs with the switch, and the frames must not
    longint unsigned rs = 64'h9E3779B97F4A7C15;
    function automatic int unsigned rnd();
        rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17;
        return rs[31:0];
    endfunction
    function automatic int rr(int lo, int hi); return lo + int'(rnd() % (hi - lo + 1)); endfunction
    // a random frame: polygons with replicated colour nibbles (the store packs them, VTX_RGB_PACK)
    function automatic logic [31:0] vfix(int k, logic [31:0] w);
        if (k == 1) w[28:25] = {4{w[25]}};
        if (k == 2) begin w[5:2] = {4{w[2]}}; w[14:11] = {4{w[11]}}; end
        if (k == 3) w[31:20] = 12'd0;
        return w;
    endfunction
    bit fill5 = 0;
    initial fill5 = $test$plusargs("fill5");
    function automatic void random_frame();
        int lp [192];
        foreach (lp[y]) lp[y] = 0;
        np = 0; nvw = 0;
        for (int t = 0; t < 3000 && np < 1500 && nvw < NV_MAX - 10; t++) begin
            int yt, h, yb, n, ok;
            logic [127:0] hd;
            yt = rr(0, 200); h = rr(0, 3) == 0 ? rr(0, 60) : rr(0, 4);
            yb = yt + h > 191 ? 191 : yt + h; n = rr(3, 10);
            hd = {rnd(), rnd(), rnd(), rnd()};
            hd[80:77] = 4'(n); hd[96:89] = 8'(yt); hd[104:97] = 8'(yb); hd[107] = rr(0, 15) == 0;
            hd[15:0] = 16'h1000 + 16'(np);
            ok = 1;
            for (int y = 0; y < 192; y++) if (y >= yt && (y == yt || y < yb) && yt < 192 && lp[y] + 1 > (1 << SL) / 2) ok = 0;
            if (!ok) continue;
            for (int y = 0; y < 192; y++) if (y >= yt && (y == yt || y < yb) && yt < 192) lp[y]++;
            for (int k = 0; k < 4; k++) hw[np][k] = hd[k*32 +: 32];
            nv[np] = n; v0[np] = nvw;
            for (int k = 0; k < n; k++) begin
                for (int j = 0; j < 4; j++) vw[nvw][j] = vfix(j, rnd());
                if (fill5) begin
                    if (rr(0, 7) == 0) begin vw[nvw][1][31:29] = '0; vw[nvw][2][1:0] = '0; end       // (black more often than one in 32)
                    if (rr(0, 7) == 0) vw[nvw][2][10:6] = '0;
                    if (rr(0, 7) == 0) vw[nvw][2][19:15] = '0;
                    vw[nvw][1][28:25] = {4{|{vw[nvw][2][1:0], vw[nvw][1][31:29]}}};
                    vw[nvw][2][5:2]   = {4{|vw[nvw][2][10:6]}};
                    vw[nvw][2][14:11] = {4{|vw[nvw][2][19:15]}};
                end
                nvw++;
            end
            np++;
        end
        for (int i = 0; i < np; i++) order[i] = i;
        for (int i = np - 1; i > 0; i--) begin int j, t; j = rr(0, i); t = order[i]; order[i] = order[j]; order[j] = t; end
    endfunction

    // the stream file: one frame's records, sort and swap (H idx w0..w3 / V idx w0..w3 / S pos idx / D count)
    int sfd = 0;
    function automatic int read_frame();
        string kind;
        int idx, cnt;
        logic [31:0] w0, w1, w2, w3;
        np = 0; nvw = 0;
        while (!$feof(sfd)) begin
            if ($fscanf(sfd, "%s", kind) != 1) break;
            if (kind == "H" || kind == "V") begin
                void'($fscanf(sfd, "%d %h %h %h %h", idx, w0, w1, w2, w3));
                if (kind == "H") begin
                    hw[idx][0] = w0; hw[idx][1] = w1; hw[idx][2] = w2; hw[idx][3] = w3;
                    nv[idx] = int'(w2[16:13]); v0[idx] = nvw;
                    if (idx + 1 > np) np = idx + 1;
                end else begin
                    vw[nvw][0] = w0; vw[nvw][1] = w1; vw[nvw][2] = w2; vw[nvw][3] = w3; nvw++;
                end
            end else if (kind == "S") begin
                void'($fscanf(sfd, "%d %d", idx, cnt));
                order[idx] = cnt;
            end else if (kind == "D") begin
                void'($fscanf(sfd, "%d", cnt));
                if (cnt != np) $display("note: swap count %0d, headers %0d", cnt, np);
                np = cnt;
                return 1;
            end
        end
        return 0;
    endfunction

    // ---------------- the raster: frames as the producer swaps them, every beat checked
    int    beats = 0, errors = 0, fdrawn = 0, line = 0, blog = 0, hlog = 0, fbeats = 0;
    longint unsigned bhash = 0;
    int    sgap = 0;
    bit    fr_ready = 0;                         // the producer swapped a frame the raster has not started
    bit    fr_started = 0;
    // +beatclk: every beat with its time, and every store PSRAM access (time, address, write) in the beat log: a
    // version against another, clock by clock (the header words' data may differ, so data is not logged)
    bit    bclk = 0;
    initial bclk = $test$plusargs("beatclk");
    always @(posedge clk) if (blog != 0 && bclk && dut.p_req && dut.p_ack)
        $fdisplay(blog, "%0t psram %h %0d", $time, dut.p_addr, dut.p_we);
    always @(negedge clk) ps_ready = $urandom_range(0, 3) != 0;
    always @(posedge clk) if (ps_valid && ps_ready) begin
        beat_t e;
        if (blog != 0 && bclk) $fwrite(blog, "%0t ", $time);
        if (blog != 0) $fdisplay(blog, "%0d %0d %0d %h", fdrawn, line, ps_type, ps_type == 2'd3 ? 128'd0 : ps_d);
        begin
            logic [127:0] d;
            d = ps_type == 2'd3 ? 128'd0 : ps_d;
            bhash = (bhash ^ {62'd0, ps_type}) * 64'h100000001B3;
            for (int k = 0; k < 4; k++) bhash = (bhash ^ 64'(d[k*32 +: 32])) * 64'h100000001B3;
            fbeats++;
        end
        if (exp_q.size() == 0) begin if (errors < 10) $display("FAIL: beat after the frame's last"); errors++; end
        else begin
            e = exp_q.pop_front();
            if (ps_type != e.t || (e.t != 3 && ps_d !== e.d)) begin
                if (errors < 10) $display("FAIL: frame %0d line %0d beat %0d: type %0d data %h, expected type %0d data %h",
                                          fdrawn, line, beats, ps_type, ps_d, e.t, e.d);
                errors++;
            end
        end
        beats++;
        if (ps_type == 2'd3) line++;
    end
    initial begin
        forever begin
            wait (fr_ready);
            while (lists_bld || !dut.ready) @(posedge clk);
            repeat (4) @(posedge clk);
            @(negedge clk); frame_go = 1; fr_ready = 0;
            @(negedge clk); frame_go = 0; fr_started = 1; line = 0;
            for (int y = 0; y < 192; y++) begin
                int t;
                @(negedge clk); ps_line_req = 1; ps_line_y = 8'(y);
                @(negedge clk); ps_line_req = 0;
                t = 0;
                while (line == y) begin
                    @(posedge clk); t++;
                    if (t > 400000) begin
                        $display("STALL: frame %0d line %0d (loader %0d line %0d, fetcher %0d)", fdrawn, y, dut.lst, dut.ly, dut.fst);
                        $finish;
                    end
                end
            end
            if (hlog != 0) $fdisplay(hlog, "frame %0d beats %0d hash %h", fdrawn, fbeats, bhash);
            bhash = 0; fbeats = 0;
            fdrawn++;
        end
    end

    // ---------------- the geometry side
    longint c_hold = 0, c_pwait = 0, c_fr0 = 0, h0 = 0, w0 = 0;
    longint c_lrd = 0, c_line = 0;
    int nrec = 0, npair = 0, nblk = 0, nrd = 0, nrd8 = 0;
    always @(posedge clk) begin
        cyc++;
        c_hold += po_valid && !po_ready && !dut.building;
        c_pwait += g_req && !g_ack;
        if (g_req && g_ack) begin
            if (g_we) begin nblk++; npair += WBLK && !arb.mr_w4; end
            else begin nrd++; nrd8 += g_n8; end
        end
        nrec += po_valid && po_ready;
        if (g_req && !g_we || arb.own == 2'd2 && arb.rd) c_lrd++;
        if (drawing) c_line++;
    end
    // nothing pushed or drawn for 2M clocks (a hung store or port): stop
    longint last_prog = 0;
    always @(posedge clk) begin
        if (rst || (po_valid && po_ready) || (ps_valid && ps_ready) || !fab_on) last_prog <= cyc;
        else if (cyc - last_prog > 2000000) begin
            $display("STALL: nothing moved for 2M clocks (frame %0d line %0d, loader %0d, fetcher %0d, writer busy %0d own_l %0d, queue %0d)",
                     fdrawn, line, dut.lst, dut.fst, dut.p_busy, dut.p_own_l, dut.wq_n);
            $finish;
        end
    end
    initial begin
        int nfr = 3, seed = 1, scene = 0, skip = 0, nf = 0;
        string fn;
        void'($value$plusargs("seed=%d", seed));
        void'($urandom(seed));
        rs = rs ^ (64'(seed) * 64'hD1B54A32D192ED03);
        void'($value$plusargs("frames=%d", nfr));
        void'($value$plusargs("sgap=%d", sgap));
        void'($value$plusargs("skip=%d", skip));
        if ($value$plusargs("beatlog=%s", fn)) blog = $fopen(fn, "w");
        if ($value$plusargs("hashlog=%s", fn)) hlog = $fopen(fn, "w");
        if ($value$plusargs("stream=%s", fn)) begin
            sfd = $fopen(fn, "r");
            if (sfd == 0) begin $display("FAIL: no stream %s", fn); $finish; end
        end
        #100000; rst_mem = 0; @(posedge clk_sys);
        @(negedge clk); rst_sys = 0;
        wait (init);
        fab_on = 1;
        for (int k = 0; k < skip; k++) void'(read_frame());
        while (nf < nfr) begin
            if (sfd != 0) begin if (!read_frame()) break; end
            else random_frame();
            c_fr0 = cyc; h0 = c_hold; w0 = c_pwait;
            // records: each header, then its vertices
            for (int i = 0; i < np; i++) begin
                push_record(0, i, hw[i][0], hw[i][1], hw[i][2], hw[i][3]);
                for (int k = 0; k < nv[i]; k++) push_record(1, i, vw[v0[i] + k][0], vw[v0[i] + k][1], vw[v0[i] + k][2], vw[v0[i] + k][3]);
            end
            // the swap waits until the raster has drawn the frame before (as the core's sort waits while the store draws)
            if (nf > 0) begin wait (fr_started); while (drawing || fr_ready) @(posedge clk); end
            fr_started = 0;
            expect_frame();
            for (int p = 0; p < np; p++) begin
                @(negedge clk); so_we = 1; so_pos = 11'(p); so_idx = 11'(order[p]);
                if (sgap > 0) begin @(negedge clk); so_we = 0; repeat (sgap - 1) @(negedge clk); end   // (+sgap=N: clocks between two sort writes)
            end
            @(negedge clk); so_we = 0; so_done = 1; so_count = 12'(np);
            @(negedge clk); so_done = 0; fr_ready = 1;
            $display("frame %0d: %0d polygons, %0d vertex records, %0d clk (store hold %0d, PSRAM wait %0d)",
                     nf, np, nvw, cyc - c_fr0, c_hold - h0, c_pwait - w0);
            nf++;
        end
        wait (fr_started); while (drawing || fr_ready) @(posedge clk);
        repeat (2000) @(posedge clk);
        if (exp_q.size() != 0) begin $display("FAIL: %0d beats never came", exp_q.size()); errors++; end
        if (chips.m0.errors + chips.m1.errors != 0) begin $display("FAIL: chip model errors %0d", chips.m0.errors + chips.m1.errors); errors++; end
        $display("%s: WBLK %0d LBLK %0d BW_EARLY %0d: %0d frames, %0d beats, %0d errors; fabric %0d accesses, %0d words checked, %0d bad; store %0d records, %0d writes (%0d pairs), %0d reads (%0d 8-word); %0d clk, store hold %0d, PSRAM wait %0d",
                 errors == 0 && f_bad == 0 ? "PASS" : "FAIL", WBLK, LBLK, BW_EARLY, fdrawn, beats, errors, f_n, f_chk, f_bad,
                 nrec, nblk, npair, nrd, nrd8, cyc, c_hold, c_pwait);
        if (fmix != 0) for (int i = 0; i < 6; i++) if (fc[i] != 0) $display("fabric %s: %0d, %0.1f clk_sys on average, %0d at most", fkind[i], fc[i], real'(fl[i]) / fc[i], fmx[i]);
        if (fmix != 0) $display("raster: %0d loader reads, %0.1f clk_sys each from request to last word; %0d clk_sys a line on average", nrd, real'(c_lrd) / nrd, c_line / (192 * fdrawn));
        if (blog != 0) $fclose(blog);
        if (hlog != 0) $fclose(hlog);
        $finish;
    end
endmodule
`default_nettype wire
