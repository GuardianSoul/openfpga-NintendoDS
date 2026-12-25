    // the restart after the DS switched itself off (core_top_ds PWR_RESTART, docs/results/pwr-restart-20261222)
    // +pwroff=F: from DS frame F on, the power manager's pulse once, +pwrwhen=0 at once, 1 while a card read waits for the
    // SD card, 2 while the save flush's target command runs, 3 while a card read's words come in; +pwragain=G: once more, G
    // DS frames after the first restart. +pwrlose=N: the card read under way at the switch-off, and
    // N - 1 after it, never get an answer (core_top_ds LINK_FIX). +pwrcrc: a checksum of every DS frame's pixels, counted from the last reset (a
    // start after a restart must draw what the first start drew). +pwrstop=N: the run ends with the first video frame in which
    // a test program is done after N restarts; at restart N + 1 too (a program that never gets on). The clock chip's time is
    // printed at every release and at the end
    integer pw_at = -1, pw_when = 0, pw_again = -1, pw_f = 0, pw_n = 0, pw_rf = 0, pw_bad = 0, pw_rst = 0;
    bit pw_crc = 0, pw_dq = 1, pw_in = 0;      // (pw_in: a restart's reset, not the power-up one)
    integer pw_stop = -1;
    function automatic string pw_rtc(); pw_rtc = $sformatf("clock %h:%h:%h", dut.ds.g_rtcfw.u_rtc.rm[{1'b0, dut.ds.g_rtcfw.u_rtc.bank, 3'd4}] & 8'h3F, dut.ds.g_rtcfw.u_rtc.rm[{1'b0, dut.ds.g_rtcfw.u_rtc.bank, 3'd5}], dut.ds.g_rtcfw.u_rtc.rm[{1'b0, dut.ds.g_rtcfw.u_rtc.bank, 3'd6}]); endfunction
    reg [31:0] pw_h = 0;
    realtime pw_t0;
    initial begin
        void'($value$plusargs("pwroff=%d", pw_at)); void'($value$plusargs("pwrwhen=%d", pw_when));
        void'($value$plusargs("pwrlose=%d", pw_lose));
        void'($value$plusargs("pwragain=%d", pw_again)); pw_crc = $test$plusargs("pwrcrc");
        if ($value$plusargs("pwrstop=%d", pw_stop)) begin
            forever begin
                @(v_frames);
                if (pw_rst > pw_stop) begin $display("ERROR pwr: restart %0d, one more than expected", pw_rst); break; end
                if (pw_rst == pw_stop && ram_word(32'hFC000) == 32'h52545344 && ram_word(32'hFC003) == 32'd1) break;
            end
            frames = v_frames + 1;
        end
    end
    wire pw_ev = pw_when == 0 || (pw_when == 1 && `TB_CACHE.st == `TB_CACHE.H_MISS && `TB_CACHE.fc_busy) ||
                 (pw_when == 2 && dut.tgt_sv && dut.tgt_ack) || (pw_when == 3 && dut.cr_rvalid);
    always @(negedge dut.clk_sys) begin
        if (pw_at >= 0 && pw_f >= pw_at && pw_n < (pw_again >= 0 ? 2 : 1) && pw_ev && !dut.rst_ds && !dut.rs_pend && !dut.rs_on) begin
            $display("[%0t] pwr: switched off in DS frame %0d (line %0d)", $time, pw_f, dut.vcount);
            force dut.pwr_off_sys = 1'b1; pw_n++;
            pw_at = pw_again >= 0 && pw_n == 1 ? 1 << 30 : -1;
        end else release dut.pwr_off_sys;
    end
    always @(posedge dut.clk_sys) begin
        pw_dq <= dut.rst_ds;
        if (dut.rst_ds && pw_in) begin last_ret[0] = 0; last_ret[1] = 0; end    // (a reset that waits for a card read: no stall)
        if (dut.pwr_off_sys) $display("[%0t] pwr: the power manager's pulse", $time);
        if (dut.rst_ds && !pw_dq) begin pw_in = 1; pw_t0 = $realtime; $display("[%0t] pwr: the DS in reset%s", $time, dut.card_open ? ", a card read open" : ""); end
        if (!dut.rst_ds && pw_dq && pw_in) begin
            pw_in = 0;
            pw_rst++; pw_f = 0; pw_rf = 0; pw_h = 0;
            if (pw_n == 1 && pw_again >= 0) pw_at = pw_again;
            last_ret[0] = 0; last_ret[1] = 0; stall_rep[0] = 0; stall_rep[1] = 0;    // (the loader copies some ms: no stall)
            $display("[%0t] pwr: released after %0.1f us, %s", $time, ($realtime - pw_t0) / 1000.0, pw_rtc());
            // nothing of the old run may still be under way
            if (dut.card_open || dut.x_cart.c_valid) begin pw_bad++; $display("ERROR pwr: a card read is still open"); end
            if (dut.p_valid[2] || dut.p_valid[4] || dut.x_vram.busy || dut.x_sr.busy) begin pw_bad++; $display("ERROR pwr: an SDRAM request is still open"); end
            if (dut.psram.busy || dut.psram.strm || dut.psram.bw_c || dut.psram.out_n != 0) begin pw_bad++; $display("ERROR pwr: a main RAM access is still open"); end
            if (dut.sram.st != 0) begin pw_bad++; $display("ERROR pwr: an SRAM access is still open"); end
        end
        // (an answer to a DS that has not asked since the release: the old run's)
        if (!dut.rst_ds && !dut.ds.ld_done && (dut.cr_rvalid || dut.cr_ack || dut.vm_rvalid || dut.mr_rvalid)) begin
            pw_bad++; if (pw_bad < 9) $display("ERROR pwr: an old answer reaches the new start at %0t", $time);
        end
        if (dut.px_valid) pw_h <= (pw_h * 32'd31) ^ {5'd0, dut.px_eng, dut.px_line, dut.px_rgb} ^ {dut.px_x, 24'd0};
        if (dut.frame_pulse) begin
            pw_f <= pw_f + 1;
            if (pw_crc) $display("pwrcrc %0d %0d %h", pw_rst, pw_f, pw_h);
            pw_h <= 0;
        end
    end
    // +pwrlose: the time-out's milliseconds jump to the end of each 1.024 s turn, so its 2 to 3 s take some ms here (tb_link.sv
    // measures the real ones)
    always @(negedge clk_74a) if (pw_lost > 0 && dut.rst_ds && dut.host.ms[9:0] < 10'd1000) dut.host.ms[9:0] = 10'd1000;

    final if (pw_n != 0 || pw_rst != 0) $display("pwr: %0d switched off by the bench, %0d restarts, %0d errors; at %0t %s", pw_n, pw_rst, pw_bad, $time, pw_rtc());
