// +frameprof=F: where each video frame's clk_sys go, summed from video frame F on and printed at the end
// (and per frame): the ARM9 halted; an ARM9 DMA run in progress (the CPU's bus waits for it, R129) by route,
// with its units; the geometry engine not idle; the ARM9's retired instructions.
// Routes: 0 main->GX FIFO/port (0x0400040x-05FF), 1 main->VRAM, 2 VRAM->main, 3 main->main, 4 fill/I-O->VRAM,
// 5 main->other I/O, palette, OAM, 6 other
    int fp_from = -1;
    initial void'($value$plusargs("frameprof=%d", fp_from));
    localparam int FPR = 7;
    longint fp_clk = 0, fp_halt = 0, fp_ret = 0, fp_gx = 0, fp_dma = 0, fp_n = 0;
    longint fp_rc [FPR], fp_ru [FPR];
    longint ff_clk = 0, ff_halt = 0, ff_ret = 0, ff_gx = 0, ff_dma = 0;
    longint ff_rc [FPR], ff_ru [FPR];
    int fp_frame = -1;
    initial foreach (fp_rc[i]) begin fp_rc[i] = 0; fp_ru[i] = 0; ff_rc[i] = 0; ff_ru[i] = 0; end
    function automatic int fp_route(input logic [31:0] s, input logic [31:0] d);
        if (s[27:24] == 4'h2 && d[27:24] == 4'h4 && d[23:0] >= 24'h000400 && d[23:0] < 24'h000600) return 0;
        if (s[27:24] == 4'h2 && d[27:24] == 4'h6) return 1;
        if (s[27:24] == 4'h6 && d[27:24] == 4'h2) return 2;
        if (s[27:24] == 4'h2 && d[27:24] == 4'h2) return 3;
        if (s[27:24] == 4'h4 && d[27:24] == 4'h6) return 4;
        if (s[27:24] == 4'h2) return 5;
        return 6;
    endfunction
    always @(posedge dut.clk_sys) if (fp_from >= 0 && !dut.rst_sys) begin
        if (v_frames != fp_frame) begin
            if (fp_frame >= 0 && ff_clk != 0)
                $display("frameprof frame %0d: clk %0d halt %0d dma %0d (gx %0d/%0d vw %0d/%0d vr %0d/%0d mm %0d/%0d fill %0d/%0d io %0d/%0d oth %0d/%0d clk/units) geom-busy %0d a9-retired %0d",
                         fp_frame, ff_clk, ff_halt, ff_dma, ff_rc[0], ff_ru[0], ff_rc[1], ff_ru[1], ff_rc[2], ff_ru[2], ff_rc[3], ff_ru[3],
                         ff_rc[4], ff_ru[4], ff_rc[5], ff_ru[5], ff_rc[6], ff_ru[6], ff_gx, ff_ret);
            if (fp_frame >= fp_from) begin
                fp_n++; fp_clk += ff_clk; fp_halt += ff_halt; fp_ret += ff_ret; fp_gx += ff_gx; fp_dma += ff_dma;
                foreach (fp_rc[i]) begin fp_rc[i] += ff_rc[i]; fp_ru[i] += ff_ru[i]; end
            end
            fp_frame = v_frames; ff_clk = 0; ff_halt = 0; ff_ret = 0; ff_gx = 0; ff_dma = 0;
            foreach (ff_rc[i]) begin ff_rc[i] = 0; ff_ru[i] = 0; end
        end
        ff_clk++;
        if (dut.ds.dg_halt[0]) ff_halt++;
        if (dut.dbg_retire && !dut.dbg_tid) ff_ret++;
        if (!dut.ds.g_3d.u_gpu3d.g_idle) ff_gx++;
        if (dut.ds.u_sys.u_dma.est != 3'd0 && !dut.ds.u_sys.u_dma.e_cpu) begin
            automatic int r = fp_route(dut.ds.u_sys.u_dma.e_src, dut.ds.u_sys.u_dma.e_dst);
            ff_dma++; ff_rc[r]++;
            if (dut.ds.u_sys.u_dma.m_ack && (dut.ds.u_sys.u_dma.est == 3'd5 || dut.ds.u_sys.u_dma.m_unit)) ff_ru[r]++;
        end
    end
    final if (fp_from >= 0 && fp_n != 0) begin
        $display("frameprof summary frames %0d+ (%0d frames), clk_sys a frame: halt %.0f dma %.0f geom-busy %.0f a9-retired %.0f",
                 fp_from, fp_n, real'(fp_halt) / fp_n, real'(fp_dma) / fp_n, real'(fp_gx) / fp_n, real'(fp_ret) / fp_n);
        for (int i = 0; i < FPR; i++) if (fp_ru[i] != 0)
            $display("frameprof summary route %0d: %.0f clk a frame, %.0f units a frame, %.2f system cycles a unit (dma engine busy, set-up included)",
                     i, real'(fp_rc[i]) / fp_n, real'(fp_ru[i]) / fp_n, real'(fp_rc[i]) / fp_ru[i] / 2);
    end
