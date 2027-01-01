// +ffidle: how much of each DS frame a fast forward could skip (docs/results/fast-forward-20261227): clk_sys clocks with
// both CPUs halted, then also no DMA channel running, then also the geometry engine idle with no swap owed or sorting.
// 'drawn': also the 2D sequencer idle, the next 3D line in the ring (when BG0 shows 3D) and nds_video's line stored: what a drawn
// frame could skip as well. 'settled': nogeom, without the first 16 clocks of each stretch (an interrupt just raised still has to wake a CPU)
longint fi_c = 0, fi_9 = 0, fi_7 = 0, fi_b = 0, fi_d = 0, fi_g = 0, fi_s = 0, fi_x = 0;
integer fi_run = 0, fi_xr = 0, fi_n = 0;
bit ffidle; initial ffidle = $test$plusargs("ffidle");
wire fi_h  = &dut.ds.dg_halt;
wire fi_nd = fi_h && dut.ds.dma_busy == 2'd0;
wire fi_ng = fi_nd && dut.ds.g_3d.u_gpu3d.g_idle && !dut.ds.g_3d.u_gpu3d.sw_busy && !dut.ds.g_3d.u_gpu3d.st_bld;
wire fi_dr = fi_ng && dut.ds.u_disp.ff_idle && !dut.video.w_busy && !dut.video.w_pend &&
             (dut.ds.u_disp.vc >= 9'd191 && dut.ds.u_disp.vc < 9'd215 || !dut.ds.u_disp.dispcnt[0][3] || dut.ds.g_3d.u_gpu3d.g_ring.u_ringx.rb_full_need);
always @(posedge dut.ds.clk) if (ffidle) begin
    fi_c++;
    if (dut.ds.dg_halt[0]) fi_9++;
    if (dut.ds.dg_halt[1]) fi_7++;
    if (fi_h) fi_b++;
    if (fi_nd) fi_d++;
    if (fi_ng) fi_g++;
    fi_run = fi_ng ? fi_run + 1 : 0;
    if (fi_run > 16) fi_s++;
    fi_xr = fi_dr ? fi_xr + 1 : 0;
    if (fi_xr > 16) fi_x++;
    if (dut.ds.frame_start) begin
        fi_n++;
        $display("ffidle DS frame %0d: %0d clk, ARM9 %0d ARM7 %0d both %0d nodma %0d nogeom %0d settled %0d, capture %b, drawn %0d", fi_n, fi_c,
                 fi_9, fi_7, fi_b, fi_d, fi_g, fi_s, dut.ds.u_disp.capcnt[31], fi_x);
        fi_c = 0; fi_9 = 0; fi_7 = 0; fi_b = 0; fi_d = 0; fi_g = 0; fi_s = 0; fi_x = 0;
    end
end
