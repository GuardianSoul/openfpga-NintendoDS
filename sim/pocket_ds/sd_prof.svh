// +sdprof (simulation only): memory load by client, one line a DS frame (frame_pulse).
// SDRAM bus (clk_mem): per port, the requests taken and the clocks a request waited (m_valid && !m_take);
// ports: 0 bottom-screen reads, 1 bridge-write FIFO, 2 VRAM blocks, 3 ROM cache, 4 BIOS/firmware, 5 save, 6 ring.
// VRAM block arbiter (nds_blk_arb, clk_sys): the 2D engine's blocks (a) and the 3D texture/palette blocks (b), taken
// and waiting clocks. Main RAM (nds_mr_arb, clk_sys): the fabric (CPUs, DMA: a) and the 3D store (b), taken and
// waiting clocks.
bit sdp_on = 0; initial sdp_on = $test$plusargs("sdprof");
longint sdp_t [8], sdp_w [8];
longint sdp_ba_t = 0, sdp_ba_w = 0, sdp_bb_t = 0, sdp_bb_w = 0, sdp_ma_t = 0, sdp_ma_w = 0, sdp_mb_t = 0, sdp_mb_w = 0;
int sdp_f = 0;
initial foreach (sdp_t[i]) begin sdp_t[i] = 0; sdp_w[i] = 0; end
always @(posedge dut.clk_mem) if (sdp_on) begin
    for (int i = 0; i < $bits(dut.p_valid); i++) begin
        if (dut.p_valid[i] && dut.p_take[i]) sdp_t[i]++;
        if (dut.p_valid[i] && !dut.p_take[i]) sdp_w[i]++;
    end
end
always @(posedge dut.clk_sys) if (sdp_on) begin
    if (dut.ds.g_3d.u_arb.a_req && dut.ds.g_3d.u_arb.a_ack) sdp_ba_t++;
    if (dut.ds.g_3d.u_arb.a_req && !dut.ds.g_3d.u_arb.a_ack) sdp_ba_w++;
    if (dut.ds.g_3d.u_arb.b_req && dut.ds.g_3d.u_arb.b_ack) sdp_bb_t++;
    if (dut.ds.g_3d.u_arb.b_req && !dut.ds.g_3d.u_arb.b_ack) sdp_bb_w++;
    if (dut.ds.u_mrarb.a_req && dut.ds.u_mrarb.a_ack) sdp_ma_t++;
    if (dut.ds.u_mrarb.a_req && !dut.ds.u_mrarb.a_ack) sdp_ma_w++;
    if (dut.ds.u_mrarb.b_req && dut.ds.u_mrarb.b_ack) sdp_mb_t++;
    if (dut.ds.u_mrarb.b_req && !dut.ds.u_mrarb.b_ack) sdp_mb_w++;
    if (dut.frame_pulse) begin
        $write("sdprof %0d sdram", sdp_f);
        for (int i = 0; i < $bits(dut.p_valid); i++) $write(" p%0d %0d/%0d", i, sdp_t[i], sdp_w[i]);
        $display(" | vram 2d %0d/%0d tex %0d/%0d | main fabric %0d/%0d store %0d/%0d", sdp_ba_t, sdp_ba_w, sdp_bb_t, sdp_bb_w,
                 sdp_ma_t, sdp_ma_w, sdp_mb_t, sdp_mb_w);
        foreach (sdp_t[i]) begin sdp_t[i] = 0; sdp_w[i] = 0; end
        sdp_ba_t = 0; sdp_ba_w = 0; sdp_bb_t = 0; sdp_bb_w = 0; sdp_ma_t = 0; sdp_ma_w = 0; sdp_mb_t = 0; sdp_mb_w = 0;
        sdp_f++;
    end
end
// +sdprof: the stacked layout's bottom-screen writer (nds_video): lines written, lines lost (a line completed while one
// was already pending: w_next overwritten), the longest clocks from a line's x = 255 to its last word taken, and the
// clocks the write-chain FIFO was full
longint vwp_lines = 0, vwp_lost = 0, vwp_max = 0, vwp_full = 0, vwp_t0 = 0, vwp_pc = 0; bit vwp_on = 0;
always @(posedge dut.clk_sys) if (sdp_on) begin
    vwp_pc++;
    if (dut.bw_full) vwp_full++;
    if (dut.video.gen_layout == 0 && dut.video.px_valid && dut.video.bot_px && dut.video.px_x == 8'd255) begin
        vwp_lines++;
        if (dut.video.w_busy && dut.video.w_pend) vwp_lost++;
        if (!dut.video.w_busy) begin vwp_on = 1; vwp_t0 = vwp_pc; end
    end
    if (dut.video.w_busy && dut.video.w_ack && dut.video.wi == 7'd127) begin
        if (vwp_pc - vwp_t0 > vwp_max) vwp_max = vwp_pc - vwp_t0;
        vwp_t0 = vwp_pc;   // a pending line starts now
    end
    if (dut.frame_pulse) begin
        $display("vwprof lines %0d lost %0d longest %0d clk, write-chain FIFO full %0d clk", vwp_lines, vwp_lost, vwp_max, vwp_full);
        vwp_lines = 0; vwp_lost = 0; vwp_max = 0; vwp_full = 0;
    end
end
