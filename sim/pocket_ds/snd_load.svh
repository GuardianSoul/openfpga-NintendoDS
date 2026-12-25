// +sndload: the sound engine beside sw/tests/sndload's parts, each begun by the ARM9's palette write at 0x050003FE (0: between them):
// steps, steps that started late (snd_late), a step's time (its window, of 2,048 clk_sys), the fetches' waits on the fabric
    bit sl_on; initial sl_on = $test$plusargs("sndload");
    int sl_ph = 0, sl_step = 0, sl_late = 0, sl_w = 0, sl_wmax = 0, sl_n = 0, sl_q = 0, sl_qmax = 0, sl_cyc = 0; longint sl_wsum = 0, sl_qsum = 0; bit sl_wq = 0;
    always @(posedge dut.clk_sys) if (sl_on && !dut.rst_sys) begin
        sl_cyc++;
        if (dut.ds.g_snd.u_snd.win) sl_w++;
        else if (sl_wq) begin sl_step++; sl_wsum += sl_w; if (sl_w > sl_wmax) sl_wmax = sl_w; sl_w = 0; end
        sl_wq = dut.ds.g_snd.u_snd.win;
        if (dut.ds.g_snd.late_p) sl_late++;
        if (dut.ds.sn_req) begin
            sl_q++; if (dut.ds.sn_ack) begin sl_n++; sl_qsum += sl_q; if (sl_q > sl_qmax) sl_qmax = sl_q; sl_q = 0; end
        end
        if (dut.ds.u_fab.a9_req && dut.ds.u_fab.a9_we && dut.ds.u_fab.a9_ack && {dut.ds.u_fab.a9_addr[31:2], 2'b00} == 32'h0500_03FC && dut.ds.u_fab.a9_be[2]) begin
            if (sl_ph != 0 && sl_step != 0) $display("sndload %03x: %0d clk, %0d steps, %0d late, a step %.0f clk, at most %0d of 2048; %0d fetches, wait %.1f, at most %0d", sl_ph, sl_cyc,
                sl_step, sl_late, real'(sl_wsum) / sl_step, sl_wmax, sl_n, sl_n != 0 ? real'(sl_qsum) / sl_n : 0.0, sl_qmax);
            sl_ph = int'(dut.ds.u_fab.a9_wdata[31:16]); sl_step = 0; sl_late = 0; sl_wmax = 0; sl_wsum = 0; sl_n = 0; sl_qsum = 0; sl_qmax = 0; sl_cyc = 0;
        end
    end
