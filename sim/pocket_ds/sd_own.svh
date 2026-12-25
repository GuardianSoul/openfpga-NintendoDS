// +sdown (simulation only): who holds the SDRAM bus, one block of lines a DS frame. Each clk_mem goes to one owner: the 3D's texture
// and palette blocks, 2D blocks, 3D line ring reads, bottom-screen reads, the clk_bus clients (ROM cache, bridge), the write chain with
// its tWR + tRP, refresh, idle; a read's clocks before its first READ (precharge, ACTIVE, tRCD, the registered row decision) apart as
// "row". Then the same split over the clocks in which a texture block waits for its take, in which the write chain's head waits, and in
// which the write FIFO is full; and by 16 display lines. (vs_hot tells the 3D's blocks from the 2D's: TX_HURRY != 0)
localparam int SO_N = 9;   // 0 tex, 1 2D, 2 ring, 3 bottom, 4 other, 5 write, 6 refresh, 7 idle, 8 arbitration
bit so_on = 0; initial so_on = $test$plusargs("sdown");
longint so_bus [SO_N][2], so_tx [SO_N][2], so_ch [SO_N][2], so_fu [SO_N][2], so_band [16][SO_N], so_bfull [16], so_bcap [16];
longint so_lcap [263], so_lful [263]; int so_lfil [263]; longint so_wd [4], so_chn = 0, so_pop = 0, so_h2 = 0; int so_bfill [16], so_f = 0; int so_rd = 7; bit so_ref = 0, so_wrt = 0; logic [2:0] so_st = 0;
function automatic int so_tag(input int g); so_tag = g == 0 ? 3 : g == 2 ? (dut.vs_hot ? 0 : 1) : g == 6 ? 2 : 4; endfunction
function automatic void so_clr();
    foreach (so_bus[i, j]) begin so_bus[i][j] = 0; so_tx[i][j] = 0; so_ch[i][j] = 0; so_fu[i][j] = 0; end
    foreach (so_band[i, j]) so_band[i][j] = 0;
    foreach (so_bfull[i]) begin so_bfull[i] = 0; so_bcap[i] = 0; so_bfill[i] = 0; end
    foreach (so_wd[i]) so_wd[i] = 0;
    foreach (so_lcap[i]) begin so_lcap[i] = 0; so_lful[i] = 0; so_lfil[i] = 0; end
    so_chn = 0; so_pop = 0; so_h2 = 0;
endfunction
initial so_clr();
always @(posedge dut.clk_mem) if (so_on && dut.sdram.mc.ready) begin
    automatic int o, k = 0; automatic int b = dut.vcount < 192 ? int'(dut.vcount) / 16 : 12;
    automatic logic [2:0] st = dut.sdram.mc.st;
    if (dut.sdram.mc.c_ready) so_rd = so_tag(int'(dut.sdram.g));                  // (g holds the taken port in this clock)
    if (dut.sdram.mc.cmd == 3'b001) so_ref = 1; else if (dut.sdram.mc.gap == 0) so_ref = 0;
    if (st == 3'd4) so_wrt = 1; else if (dut.sdram.mc.gap == 0) so_wrt = 0;
    if (st == 3'd4) o = 5;
    else if (st == 3'd3) o = 4;
    else if (st == 3'd2) begin o = so_rd; k = dut.sdram.mc.step == 0 ? 1 : 0; end
    else if (dut.sdram.mc.ref_owed != 0 || so_ref) o = 6;
    else if (so_wrt) o = 5;
    else if (dut.sdram.mc.wgo) begin o = 5; k = 1; end
    else if (dut.sdram.g_v) begin o = so_tag(int'(dut.sdram.g)); k = 1; end
    else if (|dut.sdram.wait_c) o = 8;
    else o = 7;
    so_bus[o][k]++; so_band[b][o]++;
    if (dut.p_valid[2] && !dut.p_take[2] && dut.vs_hot) so_tx[o][k]++;
    if (dut.bw_valid && st != 3'd4) so_ch[o][k]++;
    if (dut.bw_full) begin so_fu[o][k]++; so_bfull[b]++; end
    if (st == 3'd4 && so_st != 3'd4) so_chn++;
    if (dut.bw_read) so_pop++;
    if (dut.hz2_s[1]) so_h2++;
    so_st = st;
end
always @(posedge dut.clk_sys) if (so_on) begin
    automatic int b = dut.vcount < 192 ? int'(dut.vcount) / 16 : 12;
    if (dut.vw_ack) so_wd[0]++; if (dut.rg_go) so_wd[1]++;
    if (dut.cw_go) begin if (dut.ds.u_vram.cw_pair) so_wd[2]++; else so_wd[3]++; end
    if (dut.ds.u_vram.cw_pair && !dut.cw_ack) begin so_bcap[b]++; so_lcap[int'(dut.vcount) % 263]++; end
    if (dut.bw_full) so_lful[int'(dut.vcount) % 263]++;
    if (int'(dut.bw_fill) > so_lfil[int'(dut.vcount) % 263]) so_lfil[int'(dut.vcount) % 263] = int'(dut.bw_fill);
    if (int'(dut.bw_fill) > so_bfill[b]) so_bfill[b] = int'(dut.bw_fill);
    if (dut.frame_pulse) begin
        automatic string nm [SO_N] = '{"tex", "2d", "ring", "bottom", "other", "write", "refresh", "idle", "arb"};
        for (int t = 0; t < 4; t++) begin
            automatic longint s = 0;
            $write("sdown %0d %s clk_mem:", so_f, t == 0 ? "bus" : t == 1 ? "texture waits" : t == 2 ? "write head waits" : "write FIFO full");
            for (int i = 0; i < SO_N; i++) begin
                automatic longint d = t == 0 ? so_bus[i][0] : t == 1 ? so_tx[i][0] : t == 2 ? so_ch[i][0] : so_fu[i][0];
                automatic longint r = t == 0 ? so_bus[i][1] : t == 1 ? so_tx[i][1] : t == 2 ? so_ch[i][1] : so_fu[i][1];
                $write(" %s %0d+%0d", nm[i], d, r); s += d + r;
            end
            $display(" = %0d", s);
        end
        $display("sdown %0d words into the write FIFO: bottom %0d ring %0d capture %0d posts %0d; chains %0d words %0d; 2D hurry %0d clk_mem", so_f, so_wd[0], so_wd[1], so_wd[2], so_wd[3], so_chn, so_pop, so_h2);
        for (int l = 0; l < 13; l++)
            $display("sdown %0d lines %0d: tex %0d 2d %0d ring %0d bottom %0d other %0d write %0d refresh %0d idle %0d arb %0d | FIFO max %0d full %0d clk_mem, capture held %0d clk_sys", so_f, l * 16,
                so_band[l][0], so_band[l][1], so_band[l][2], so_band[l][3], so_band[l][4], so_band[l][5], so_band[l][6], so_band[l][7], so_band[l][8], so_bfill[l], so_bfull[l], so_bcap[l]);
        $write("sdown %0d lines with the capture held 500 clk_sys or more (line:held/FIFO full):", so_f);
        for (int l = 0; l < 263; l++) if (so_lcap[l] >= 500) $write(" %0d:%0d/%0d", l, so_lcap[l], so_lful[l]);
        $display("");
        so_clr(); so_f++;
    end
end

// +sdtrace=FILE: every access as the controller takes it, one line: R|W clk_mem port addr words wrap tex wait_since take   (wait_since: the clk_mem its port
// began to wait), C clk_mem addr (a write chain's ACTIVE), F clk_mem (refresh), V clk_mem (a DS frame's end)
int st_f = 0; string st_n; initial if ($value$plusargs("sdtrace=%s", st_n)) st_f = $fopen(st_n, "w");
longint st_c = 0, st_w [8]; bit st_wv [8]; logic [2:0] st_s = 0; bit st_fp = 0;
always @(posedge dut.clk_mem) if (st_f != 0 && dut.sdram.mc.ready) begin
    st_c++;
    for (int i = 0; i < 7; i++) begin
        if (dut.sdram.wait_c[i] && !dut.sdram.mc.c_ready && !st_wv[i]) begin st_wv[i] = 1; st_w[i] = st_c; end
        if (dut.sdram.mc.c_ready && int'(dut.sdram.g) == i) begin
            $fwrite(st_f, "%s %0d %0d %h %0d %0d %0d %0d\n", dut.sdram.mc.c_we ? "W" : "R", st_c, i, dut.sdram.m_addr[i*24 +: 24], dut.sdram.mc.c_n, dut.sdram.mc.c_wrap, i == 2 && dut.vs_hot, st_w[i]);
            st_wv[i] = 0;
        end
    end
    if (dut.sdram.mc.st == 3'd4 && st_s != 3'd4) $fwrite(st_f, "C %0d %h\n", st_c, dut.sdram.mc.bw_addr);
    if (dut.sdram.mc.st == 3'd1 && st_s == 3'd4) $fwrite(st_f, "E %0d\n", st_c);
    if (dut.sdram.mc.cmd == 3'b001) $fwrite(st_f, "F %0d\n", st_c);
    if (dut.frame_pulse && !st_fp) $fwrite(st_f, "V %0d\n", st_c);
    st_fp = dut.frame_pulse; st_s = dut.sdram.mc.st;
end
