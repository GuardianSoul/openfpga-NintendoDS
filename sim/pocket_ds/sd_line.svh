// +sdline=F (simulation only): the SDRAM's clocks (clk_mem, about 6,390 a DS line) by client, one row per DS line from
// video frame F on (tools: sim/pocket_ds/sd_line.py). Every clk_mem is one of:
//   rP  a read or a single write of bus port P is being issued (nds_sdram_mc S_RD / S_WR)
//   wV / wR / wP  the write chain: the bottom screen's lines, the 3D ring's (and the GX spill's) blocks, the capture's
//       and the CPUs' / DMA's posted VRAM words
//   ov  row changes, turnarounds, refresh and grant clocks while something waits
//   fr  nothing waits
// then the 32-byte blocks acknowledged to the 2D engine and to the 3D texture caches, and clk_sys the write FIFO was
// full, a posted word waited at it, and the 2D engine's line was past its hurry point
int sdl_from = -1; initial void'($value$plusargs("sdline=%d", sdl_from));
int sdl_r [8], sdl_w [3], sdl_ov = 0, sdl_fr = 0, sdl_b2 = 0, sdl_bt = 0, sdl_full = 0, sdl_pw = 0, sdl_hu = 0, sdl_own = 0, sdl_ref = 0;
bit sdl_t = 0, sdl_s = 0;
initial begin foreach (sdl_r[i]) sdl_r[i] = 0; foreach (sdl_w[i]) sdl_w[i] = 0; end
always @(posedge dut.clk_sys) if (sdl_from >= 0) begin
    if (dut.line_start) sdl_t <= !sdl_t;
    if (dut.ds.g_3d.u_arb.a_req && dut.ds.g_3d.u_arb.a_ack) sdl_b2++;
    if (dut.ds.g_3d.u_arb.b_req && dut.ds.g_3d.u_arb.b_ack) sdl_bt++;
    if (dut.bw_full) sdl_full++;
    if (dut.cw_valid && !dut.cw_ack) sdl_pw++;
    if (dut.ds_hurry2d) sdl_hu++;
end
always @(posedge dut.clk_mem) if (sdl_from >= 0 && !dut.sdram.init) begin
    if (dut.sdram.c_ready) sdl_own = dut.sdram.g;                       // (c_ready is in the access's first clock)
    case (dut.sdram.mc.st)
        3'd2, 3'd3: sdl_r[dut.sdram.c_ready ? int'(dut.sdram.g) : sdl_own]++;
        3'd4: begin
            automatic logic [23:0] a = dut.sdram.mc.ch_hi || !dut.sdram.bw_valid ? dut.sdram.mc.q_addr : dut.sdram.bw_addr;
            if (a[23:17] == 7'h1C) sdl_w[0]++;                          // BUF_W 0x380000: the bottom screen
            else if (a[23:17] >= 7'h04 && a[23:17] <= 7'h07) sdl_w[1]++; // 0x080000 the ring, 0x0C0000 the spill
            else sdl_w[2]++;
        end
        default: if ((|dut.sdram.wait_p) || dut.sdram.g_v || dut.sdram.bw_valid || dut.sdram.mc.ref_owed != 0) sdl_ov++; else sdl_fr++;
    endcase
    if (dut.sdram.mc.cmd == 3'b001) sdl_ref++;
    sdl_s <= sdl_t;
    if (sdl_s != sdl_t) begin
        if (v_frames >= sdl_from)
            $display("sdline %0d %0d r %0d %0d %0d %0d %0d %0d %0d w %0d %0d %0d ov %0d fr %0d ref %0d b %0d %0d full %0d pw %0d hu %0d", v_frames, dut.vcount,
                     sdl_r[0], sdl_r[1], sdl_r[2], sdl_r[3], sdl_r[4], sdl_r[5], sdl_r[6], sdl_w[0], sdl_w[1], sdl_w[2], sdl_ov, sdl_fr, sdl_ref,
                     sdl_b2, sdl_bt, sdl_full, sdl_pw, sdl_hu);
        foreach (sdl_r[i]) sdl_r[i] = 0;
        foreach (sdl_w[i]) sdl_w[i] = 0;
        sdl_ov = 0; sdl_fr = 0; sdl_ref = 0; sdl_b2 = 0; sdl_bt = 0; sdl_full = 0; sdl_pw = 0; sdl_hu = 0;
    end
end
// +sdtrace=F: every SDRAM access of video frames F to F + 3 to sd_trace.txt, in the controller's order, for bank-mapping
// studies (sim/pocket_ds/sd_map.py): "R|W port word-address words clk" for a port's access, "C class address 0 clk" for a
// write chain's ACTIVE, "w" lines are left out (a chain's words follow from the next line's clock), "L line" at line starts
int sdt_from = -1, sdt_f = 0; initial if ($value$plusargs("sdtrace=%d", sdt_from)) sdt_f = $fopen("sd_trace.txt", "w");
int sdt_c = 0; bit sdt_l = 0; int sdt_cw = 0; logic [23:0] sdt_ca = 0; bit sdt_in = 0;
always @(posedge dut.clk_mem) if (sdt_from >= 0) begin
    sdt_c <= sdt_c + 1;
    if (v_frames >= sdt_from && v_frames < sdt_from + 4) begin
        if (sdl_s != sdl_t) $fdisplay(sdt_f, "L %0d %0d %0d", dut.vcount, v_frames, sdt_c);
        if (dut.sdram.c_ready) $fdisplay(sdt_f, "%s %0d %h %0d %0d", dut.sdram.c_we ? "W" : "R", dut.sdram.g,
                                         {dut.sdram.col[8], dut.sdram.g_rb, dut.sdram.col[7:0]}, dut.sdram.c_we ? 1 : dut.sdram.c_n, sdt_c);
        if (dut.sdram.bw_read) begin
            if (!sdt_in) begin sdt_ca <= dut.sdram.bw_addr; sdt_cw <= 1; sdt_in <= 1; end else sdt_cw <= sdt_cw + 1;
        end else if (sdt_in && dut.sdram.mc.st != 3'd4) begin $fdisplay(sdt_f, "C 9 %h %0d %0d", sdt_ca, sdt_cw, sdt_c); sdt_in <= 0; end
    end
end
