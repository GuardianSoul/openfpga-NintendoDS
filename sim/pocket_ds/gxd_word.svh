// +gxdword: where each clk_sys clock of the ARM9's DMA into the GX FIFO goes, summed from one 3D swap to the next and per video frame
// (docs/results/dma-gxword-20261230). Every clock with such a DMA running counts once. 'late' rows: words that start more than 5 clocks
// after the one before in the same run (the pace is 33/8), and the clocks they are late, by the cause that took the most of them.
// 'other ARM9 DMA' also holds the 6 clocks of every run before its first request: a run's whole time is clk + 6 a run.
bit gxw_on; initial gxw_on = $test$plusargs("gxdword");
localparam int GXWN = 20;
string gxw_nm [0:GXWN-1] = '{"noreq", "grant", "go", "w_floor", "w_fifo256", "w_engine", "w_port", "own_read", "done", "pace", "ra_store", "ra_chip", "ra_words", "ra_none",
                          "sound", "m_arm7", "m_snd", "m_arm9", "g_other", "else"};
longint gxw_c [0:1][0:GXWN-1], gxw_ln [0:1][0:GXWN-1], gxw_lc [0:1][0:GXWN-1], gxw_w [0:1], gxw_r [0:1], gxw_h [0:1][0:15], gxw_t [0:1], gxw_nb [0:1];
int gxw_i [0:GXWN-1]; bit gxw_gx = 0, gxw_f = 0; int gxw_n = 0;
initial begin foreach (gxw_c[k, i]) begin gxw_c[k][i] = 0; gxw_ln[k][i] = 0; gxw_lc[k][i] = 0; end foreach (gxw_h[k, i]) gxw_h[k][i] = 0;
    foreach (gxw_i[i]) gxw_i[i] = 0; for (int k = 0; k < 2; k++) begin gxw_w[k] = 0; gxw_r[k] = 0; gxw_t[k] = 0; gxw_nb[k] = 0; end end
task automatic gxw_print(input int k, input string tag);
    longint s = 0; string l = "";
    foreach (gxw_c[, i]) s += gxw_c[k][i];
    foreach (gxw_c[, i]) l = {l, $sformatf(" %s %0d", gxw_nm[i], gxw_c[k][i])};
    $display("gxdword %s: of %0d clk, runs %0d words %0d clk %0d (%.3f a word), other ARM9 DMA clk %0d |%s", tag, gxw_t[k], gxw_r[k], gxw_w[k], s, gxw_w[k] ? real'(s) / gxw_w[k] : 0.0, gxw_nb[k], l);
    l = ""; foreach (gxw_ln[, i]) if (gxw_ln[k][i] != 0) l = {l, $sformatf(" %s %0d/%0d", gxw_nm[i], gxw_ln[k][i], gxw_lc[k][i])};
    $display("gxdword %s: late words/clocks by cause:%s", tag, l);
    l = ""; foreach (gxw_h[, i]) l = {l, $sformatf(" %0d", gxw_h[k][i])};
    $display("gxdword %s: words by clocks from the word before (0..14, 15+):%s", tag, l);
    foreach (gxw_c[, i]) begin gxw_c[k][i] = 0; gxw_ln[k][i] = 0; gxw_lc[k][i] = 0; end
    foreach (gxw_h[, i]) gxw_h[k][i] = 0;
    gxw_w[k] = 0; gxw_r[k] = 0; gxw_t[k] = 0; gxw_nb[k] = 0;
endtask
always @(posedge dut.ds.clk) if (gxw_on && !dut.ds.rst) begin
    automatic bit busy = dut.ds.dma_busy[0];
    automatic bit rq = dut.ds.u_fab.dm_req && !dut.ds.u_fab.dm_cpu;
    automatic bit mine = dut.ds.u_fab.mst == 2'd0;
    automatic int st = dut.ds.u_fab.st, c;
    if (rq) gxw_gx = dut.ds.u_fab.dm_dst[31:6] == 26'h0100010;
    gxw_t[0]++; gxw_t[1]++;
    if (busy && !gxw_gx) begin gxw_nb[0]++; gxw_nb[1]++; end
    if (busy && gxw_gx) begin
        if (st == 0) begin
            if (!rq) c = 0;
            else if (dut.ds.u_fab.grant[0]) c = 1;
            else if (dut.ds.u_fab.sd_busy) c = 14;
            else if (dut.ds.u_fab.pc_hold) c = 9;
            else if (dut.ds.u_fab.ra_busy) c = dut.ds.u_fab.ra_st == 2'd2 ? 12 : dut.ds.u_mrarb.own == 2'd2 ? 10 : dut.ds.u_mrarb.own == 2'd1 ? 11 : 13;
            else if (dut.ds.u_fab.grant != 4'd0) c = 18;
            else c = 19;
        end
        else if (!mine) c = dut.ds.u_fab.mst == 2'd2 ? 15 : dut.ds.u_fab.mst == 2'd3 ? 16 : 17;
        else if (st == 1) begin
            if (!dut.ds.u_fab.ugw || dut.ds.dx_ready) c = 2;
            else if (!dut.ds.g_3d.u_gpu3d.fl_ok) c = 3;
            else if (dut.ds.g_3d.u_gpu3d.u_geom.u_front.f == 9'd256) c = 4;
            else if (dut.ds.g_3d.u_gpu3d.u_geom.u_front.gx_stall) c = 5;
            else c = 6;
        end
        else if (st == 6) c = 8;
        else c = 7;
        gxw_c[0][c]++; gxw_c[1][c]++; gxw_i[c]++; gxw_n++;
        // a word: its grant
        if (c == 1) begin
            automatic int m = 3, n = gxw_n;
            if (gxw_f) begin
                for (int k = 0; k < 2; k++) gxw_h[k][n > 15 ? 15 : n]++;
                if (n > 5) begin
                    if (gxw_i[0] > gxw_i[m]) m = 0;
                    for (int i = 3; i < GXWN; i++) if (i != 8 && i != 9 && gxw_i[i] > gxw_i[m]) m = i;
                    for (int k = 0; k < 2; k++) begin gxw_ln[k][m]++; gxw_lc[k][m] += n - 4; end
                end
            end else begin gxw_r[0]++; gxw_r[1]++; end
            gxw_w[0]++; gxw_w[1]++; gxw_f = 1; gxw_n = 0; foreach (gxw_i[i]) gxw_i[i] = 0;
        end
    end
    if (!busy) begin gxw_f = 0; gxw_n = 0; gxw_gx = 0; foreach (gxw_i[i]) gxw_i[i] = 0; end
    if (dut.ds.g_3d.u_gpu3d.so_done) gxw_print(0, "swap");
    if (dut.ds.frame_start) gxw_print(1, "frame");
end
// +gxdruns=N (and +gxdruns2=M): every ARM9 DMA run of video frame N (and M): clocks since the last one ended, first source, destination, words (or halfwords), clocks from
// busy to the first grant, clocks to the end, and the clocks a DS would take at least (8 + 2 a word, system cycles x 2: melonDS's table for a
// main RAM burst to a 32-bit bus, up to 118 words, which dmaslip's 4,259 cycles and gxwords' 2.00 fit)
int gxr_f, gxr_f2, gxr_fr = 0, gxr_n = 0, gxr_u = 0, gxr_g = 0, gxr_first = 0; logic [31:0] gxr_s, gxr_d; bit gxr_b = 0;
longint gxr_t = 0, gxr_ds = 0; int gxr_ct = 0;
initial if (!$value$plusargs("gxdruns=%d", gxr_f)) gxr_f = -1;
initial if (!$value$plusargs("gxdruns2=%d", gxr_f2)) gxr_f2 = -1;
always @(posedge dut.ds.clk) if (gxr_f >= 0 && !dut.ds.rst) begin
    if (dut.ds.frame_start) gxr_fr++;
    if (dut.ds.dma_busy[0]) begin
        if (!gxr_b) begin gxr_b = 1; gxr_n = 0; gxr_u = 0; gxr_first = -1; end
        gxr_n++;
        if (dut.ds.u_fab.st == 0 && dut.ds.u_fab.grant[0] && !dut.ds.u_fab.dm_cpu) begin
            if (gxr_u == 0) begin gxr_first = gxr_n; gxr_s = dut.ds.u_fab.dm_src; gxr_d = dut.ds.u_fab.dm_dst; end
            gxr_u++;
        end
    end else begin
        if (gxr_b) begin
            if (gxr_fr == gxr_f || gxr_fr == gxr_f2) $display("gxdrun gap %0d src %h dst %h grants %0d first %0d clk %0d ds %0d", gxr_g, gxr_s, gxr_d, gxr_u, gxr_first, gxr_n, 16 + 4 * gxr_u);
            gxr_g = 0;
        end
        gxr_b = 0; gxr_g++;
    end
end
