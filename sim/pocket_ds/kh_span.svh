// +spanlog=FILE [+spanfrom=N] [+spany0=A +spany1=B] (simulation only): every span the 3D front hands the pixel pipeline
// (gpu3d_raster fe_wr) on lines A..B from video frame N on, one line
// "<video frame> <y> <attr> <texparam> <texpal> <facing> <en> <sb0> <se0> <sb1> <se1> <sb2> <se2>"
// (which polygon draws a pixel: KH's lock-on marker, 2026-12-18)
`define KS_R dut.ds.g_3d.u_gpu3d.u_raster
    integer ks_fd = 0, ks_from = 0, ks_y0 = 0, ks_y1 = 191;
    string ks_fn;
    initial if ($value$plusargs("spanlog=%s", ks_fn)) begin
        ks_fd = $fopen(ks_fn, "w");
        void'($value$plusargs("spanfrom=%d", ks_from)); void'($value$plusargs("spany0=%d", ks_y0)); void'($value$plusargs("spany1=%d", ks_y1));
    end
    always @(posedge dut.clk_sys) if (ks_fd != 0 && v_frames >= ks_from && `KS_R.fe_wr && 32'(`KS_R.y) >= ks_y0 && 32'(`KS_R.y) <= ks_y1)
        $fwrite(ks_fd, "%0d %0d %08h %08h %04h %0d %03b %0d %0d %0d %0d %0d %0d %h %h %b\n", v_frames, `KS_R.y, `KS_R.fe_desc.attr, `KS_R.fe_desc.texparam,
                `KS_R.fe_desc.texpal, `KS_R.fe_desc.facing, `KS_R.fe_desc.en, `KS_R.fe_desc.sb[0], `KS_R.fe_desc.se[0],
                `KS_R.fe_desc.sb[1], `KS_R.fe_desc.se[1], `KS_R.fe_desc.sb[2], `KS_R.fe_desc.se[2], `KS_R.fe_desc.abase, `KS_R.fe_desc.ad, `KS_R.fe_desc.alt);
    always @(posedge dut.clk_sys) if (ks_fd != 0 && dut.ds.line_start && dut.ds.vcount == 0) $fflush(ks_fd);
// +pixlog=FILE (with +spanfrom/+spany0/+spany1, and +pixx0=A +pixx1=B): every pixel leaving P20 (the shade stage's
// operands), "<video frame> <y> <x> <part> <attr> <texparam> <texpal> <vertex bgr 6:6:6> <texel bgr 6:6:6> <texel alpha>"
    integer kp_fd = 0, kp_x0 = 0, kp_x1 = 255;
    initial if ($value$plusargs("pixlog=%s", ks_fn)) begin
        kp_fd = $fopen(ks_fn, "w");
        void'($value$plusargs("spanfrom=%d", ks_from)); void'($value$plusargs("spany0=%d", ks_y0)); void'($value$plusargs("spany1=%d", ks_y1));
        void'($value$plusargs("pixx0=%d", kp_x0)); void'($value$plusargs("pixx1=%d", kp_x1));
    end
    wire [7:0] kp_y = `KS_R.T20.lp == `KS_R.y[0] ? `KS_R.y : `KS_R.y - 8'd1;
    always @(posedge dut.clk_sys) if (kp_fd != 0 && v_frames >= ks_from && `KS_R.T20.v && !`KS_R.T20.ghost && `KS_R.adv
                                      && 32'(kp_y) >= ks_y0 && 32'(kp_y) <= ks_y1 && 32'(`KS_R.T20.x) >= kp_x0 && 32'(`KS_R.T20.x) <= kp_x1)
        $fwrite(kp_fd, "%0d %0d %0d %0d %08h %08h %04h %05h %05h %0d\n", v_frames, kp_y, `KS_R.T20.x, `KS_R.T20.part, `KS_R.d20.attr,
                `KS_R.d20.texparam, `KS_R.d20.texpal, `KS_R.p20_sv, `KS_R.p20_tt, `KS_R.p20_tal);
    always @(posedge dut.clk_sys) if (kp_fd != 0 && dut.ds.line_start && dut.ds.vcount == 0) $fflush(kp_fd);
// +vwlog=FILE (+vwlo=HEX +vwhi=HEX: LCDC-view byte offsets, default bank G's 0x94000-0x97FFF): the VRAM port's
// posted CPU/DMA writes (nds_vram VR_WB) into that range as they enter the buffer/queue ("P"), every buffered word
// dropped unmapped when it leaves ("D", any view: its resolution happens then, against VRAMCNT as it is then), and
// VRAMCNT changes ("V"); "<tag> <video frame> <vcount> ..."
`define KV_V dut.ds.u_vram
    integer kv_fd = 0; reg [31:0] kv_lo = 32'h94000, kv_hi = 32'h97FFF;
    initial if ($value$plusargs("vwlog=%s", ks_fn)) begin
        kv_fd = $fopen(ks_fn, "w"); void'($value$plusargs("vwlo=%h", kv_lo)); void'($value$plusargs("vwhi=%h", kv_hi));
    end
    always @(posedge dut.clk_sys) if (kv_fd != 0) begin
        if (`KV_V.wb_push && `KV_V.push_d[55:52] == 4'd4 && {`KV_V.push_d[51:34], 2'b00} >= kv_lo[19:0] && {`KV_V.push_d[51:34], 2'b00} <= kv_hi[19:0])
            $fwrite(kv_fd, "P %0d %0d %05h %08h %b q%0d dma%b\n", v_frames, dut.ds.vcount, {`KV_V.push_d[51:34], 2'b00}, `KV_V.push_d[33:2],
                    `KV_V.push_d[1:0], `KV_V.wq_n, `KV_V.c_dma);
        if (`KV_V.wb_pop && `KV_V.st == `KV_V.S_WRES)
            $fwrite(kv_fd, "D %0d %0d view%0d %05h %08h vramcnt %h\n", v_frames, dut.ds.vcount, `KV_V.wb_view, {`KV_V.wb_off, 2'b00}, `KV_V.wb_d, `KV_V.vramcnt);
        if (dut.ds.vramcnt_chg)
            $fwrite(kv_fd, "V %0d %0d %h q%0d wb%b hp%b\n", v_frames, dut.ds.vcount, dut.ds.vramcnt, `KV_V.wq_n, `KV_V.wb_v, `KV_V.hp_v);
        if (dut.ds.line_start && dut.ds.vcount == 0) $fflush(kv_fd);
    end
