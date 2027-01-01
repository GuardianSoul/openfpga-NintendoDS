// nds_apf_host with its millisecond counters in the bits they need (MS_W 16) beside the 32-bit ones, the card's other parameters: the same random
// input on every pin, every output compared in every clock, but for the upper halves of ms and a_ms (only the debug log reads those). sim/pocket/apf_msw/run.sh
`timescale 1ns/1ps
`default_nettype none
module tb #(parameter integer LINK_FIX = 0, SAVE_DRY = 0, GBA_ID = -1, MSC = 7, LOG_BYTES = 32'h800);
    reg clk = 0; always #5 clk = !clk;
    reg reset = 1, allcomplete = 0, bridge_wr = 0, bridge_rd = 0, dt_hold = 0, sv_dirty = 0, sv_hold = 0, sv_ready = 0, sv_dry = 0, ss_on = 0, sv_off = 0;
    reg tgt_ack = 0, tgt_done = 0, gba_dirty = 0, fc_recv = 0, fc_hold = 0, f_full = 0;
    reg [31:0] bridge_addr = 0, bridge_wr_data = 0, dt_q = 0;
    reg [2:0] save_type = 0, tgt_err = 0;
    reg [3:0] tgt_live = 0;
    reg [119:0] fc_data = 0;
    reg [13:0] fc_slot = 0;
`define OUTS(p) wire [20:0] p``save_loaded, p``save_bytes; wire [7:0] p``save_info; wire [9:0] p``dt_addr; wire p``dt_wren, p``tgt_read, p``rd_fly, p``sv_busy, p``sv_start; \
    wire [31:0] p``dt_data, p``tgt_offset, p``tgt_bridge, p``tgt_length, p``rom_size, p``bios9_size, p``bios7_size, p``fw_size, p``crc9, p``crc7, p``crcfw, p``load_words; \
    wire p``tgt_get, p``tgt_open, p``sv_g, p``f_wr, p``tgt_abort, p``sv_nm, p``sizes_valid, p``gba_loaded; wire [56:0] p``f_data; wire [1:0] p``a_state; wire [63:0] p``a_sig; \
    wire [31:0] p``a_crc, p``a_words, p``a_ms, p``ms; wire [15:0] p``load_jumps, p``a_cmds, p``a_errors, p``a_jumps, p``f_cmds, p``f_errors;
    `OUTS(o_)
    `OUTS(n_)
`define O(p, x) .x(p``x)
`define CONN(p) (.clk, .reset, .allcomplete, .bridge_wr, .bridge_rd, .bridge_addr, .bridge_wr_data, .save_type, .dt_hold, .dt_q, .sv_dirty, .sv_hold, .sv_ready, .sv_dry, .ss_on, .sv_off, \
        .tgt_ack, .tgt_done, .tgt_err, .gba_dirty, .fc_recv, .fc_data, .fc_hold, .tgt_live, .f_full, .fc_slot, \
        `O(p, save_loaded), `O(p, save_info), `O(p, save_bytes), `O(p, dt_addr), `O(p, dt_wren), `O(p, dt_data), `O(p, tgt_read), `O(p, rd_fly), `O(p, sv_busy), `O(p, sv_start), \
        `O(p, tgt_offset), `O(p, tgt_bridge), `O(p, tgt_length), `O(p, tgt_get), `O(p, tgt_open), `O(p, sv_g), `O(p, f_wr), `O(p, f_data), `O(p, tgt_abort), `O(p, sv_nm), `O(p, sizes_valid), \
        `O(p, gba_loaded), `O(p, rom_size), `O(p, bios9_size), `O(p, bios7_size), `O(p, fw_size), `O(p, crc9), `O(p, crc7), `O(p, crcfw), `O(p, load_jumps), `O(p, load_words), `O(p, a_state), \
        `O(p, a_crc), `O(p, a_sig), `O(p, a_words), `O(p, a_ms), `O(p, a_cmds), `O(p, a_errors), `O(p, a_jumps), `O(p, f_cmds), `O(p, f_errors), `O(p, ms))
`define PARMS .FC_RAM(1), .LOG_POS(4), .LOG_BYTES(LOG_BYTES), .MS_CLOCKS(MSC), .PASS_A(0), .SAVE_FLUSH(1), .SAVE_POS(6), .SAVE_BASE_W(24'h04_0000), .LINK_FIX(LINK_FIX), \
        .SV_DRY(SAVE_DRY), .GBA_ID(GBA_ID), .DIAG_POS(-1), .DIAG_LOAD(0)
    old_nds_apf_host #(`PARMS) u_old `CONN(o_);
    nds_apf_host #(.MS_W(16), `PARMS) u_new `CONN(n_);
`define ALL(p) {p``save_loaded, p``save_info, p``save_bytes, p``dt_addr, p``dt_wren, p``dt_data, p``tgt_read, p``rd_fly, p``sv_busy, p``sv_start, p``tgt_offset, p``tgt_bridge, p``tgt_length, p``tgt_get, \
        p``tgt_open, p``sv_g, p``f_wr, p``f_data, p``tgt_abort, p``sv_nm, p``sizes_valid, p``gba_loaded, p``rom_size, p``bios9_size, p``bios7_size, p``fw_size, p``crc9, p``crc7, p``crcfw, p``load_jumps, \
        p``load_words, p``a_state, p``a_crc, p``a_sig, p``a_words, p``a_ms[15:0], p``a_cmds, p``a_errors, p``a_jumps, p``f_cmds, p``f_errors, p``ms[15:0]}
    integer diffs = 0, cyc = 0, seed = 1, n = 6000000, fl = 0, slow = 0, slc = 0, ab = 0, wrap = 0; integer fails [0:3] = '{0, 0, 0, 0};
    reg [15:0] ms_q = 0;
    always @(posedge clk) begin
        cyc <= cyc + 1; ms_q <= n_ms[15:0]; if (n_ms[15:0] < ms_q) wrap = wrap + 1;
        if (`ALL(o_) !== `ALL(n_)) begin diffs = diffs + 1; if (diffs < 4) $display("  other outputs at clock %0d: ms %0d, %0d", cyc, o_ms, n_ms); end
        if (n_sv_start) fl = fl + 1;
        if (n_tgt_abort) ab = ab + 1;
        if (u_new.sv_slow) slc = slc + 1;
        if (u_new.sv_slow && u_new.turn && &n_ms[15:10]) slow = slow + 1;
        if (u_new.tst == 3'd1 && u_new.tgt_sv && u_new.fin) fails[u_new.sv_try] = fails[u_new.sv_try] + 1;
    end
    localparam [31:0] WIN [0:7] = '{32'h1000_0000, 32'h1010_0000, 32'h1020_0000, 32'h3000_0000, 32'h6000_0000, 32'h7000_0000, 32'h2000_0000, 32'h5000_0000};
    integer mode, m_end = 0;                    // how the Pocket answers: 0 well, 1 often with an error, 2 always with an error, 3 not at all; for 5 to 90 s each
    reg quiet = 0, wild = 0;                    // in half of these stretches no game saves (a failed save then waits for the slow turn); wild: the answers are anything
    integer pend = 0; reg run = 0;             // (run: a command is under way; ack, then done, stay until the next one, as core_bridge_cmd's)
    initial begin
        void'($value$plusargs("seed=%d", seed)); void'($value$plusargs("n=%d", n)); void'($urandom(seed));
        repeat (5) @(posedge clk); reset <= 0; mode = 0;
        for (int k = 0; k < n; k++) begin
            @(posedge clk);
            if (k >= m_end) begin mode = $urandom % 8 < 3 ? 2 : $urandom % 4; m_end = k + MSC * (5000 + $urandom % 85000); quiet = $urandom; wild = $urandom % 4 == 0; end
            bridge_wr <= $urandom % 9 == 0; bridge_rd <= $urandom % 11 == 0;
            bridge_addr <= WIN[$urandom % 8] + (($urandom % 4096) << 2) + ($urandom % 8 == 0 ? 32'h0008_0000 : 0);
            bridge_wr_data <= $urandom; dt_q <= $urandom % 4 == 0 ? $urandom : $urandom % 2 ? 32'h0002_0000 : 32'd0; dt_hold <= $urandom % 16 == 0;
            allcomplete <= k > 3000 ? 1'b1 : $urandom % 64 == 0;
            if (k % 5000 == 0) save_type <= $urandom;
            // the Pocket's answer to a command: taken after a while, done after another
            if (n_tgt_read || u_new.tgt_write || n_tgt_get || n_tgt_open) begin run = 1; pend = 0; tgt_ack <= 0; tgt_done <= 0; tgt_live <= 4'd0; end
            else if (n_tgt_abort) run = 0;
            else if (run && mode != 3) begin
                pend = pend + 1;
                if (pend > 4 && $urandom % 9 == 0) tgt_ack <= 1;
                if (tgt_ack && mode != 2 && $urandom % 8 == 0) begin        // (the transfer's first word, then its last: read from the save, written to the fetch window)
                    bridge_addr <= n_tgt_bridge + (u_new.first ? n_tgt_length - 32'd4 : 32'd0); bridge_rd <= u_new.tgt_sv; bridge_wr <= !u_new.tgt_sv;
                end else if (tgt_ack && $urandom % 60 == 0) begin
                    run = 0; tgt_done <= 1; tgt_err <= mode == 2 ? 3'd3 : mode == 1 && $urandom % 2 ? 3'($urandom) : 3'd0;
                    tgt_live <= mode == 2 ? 4'd11 : mode == 1 && $urandom % 2 ? {1'b1, 3'($urandom)} : 4'd8;
                end
            end
            if (wild) begin tgt_ack <= $urandom % 5 == 0; tgt_done <= $urandom % 7 == 0; tgt_live <= $urandom % 8 == 0 ? 4'($urandom) : 4'd0; tgt_err <= $urandom % 3 == 0 ? 3'($urandom) : 3'd0; end
            sv_dirty <= $urandom % (quiet ? 20000 * MSC : 3000) == 0; sv_hold <= $urandom % 512 == 0 ? !sv_hold && $urandom % 4 == 0 : sv_hold; sv_ready <= $urandom % 3 != 0; sv_dry <= $urandom % 4000 == 0;
            ss_on <= $urandom % 2048 == 0 ? !ss_on && $urandom % 4 == 0 : ss_on; sv_off <= $urandom % 4096 == 0; gba_dirty <= $urandom % 1024 == 0 ? $urandom : gba_dirty;
            fc_recv <= $urandom % 50 == 0; fc_data <= {$urandom, $urandom, $urandom, $urandom}; fc_slot <= $urandom; fc_hold <= $urandom % 256 == 0 ? $urandom : fc_hold; f_full <= $urandom % 64 == 0;
        end
        $display("%s: %0d clocks, ms turned over %0d times, %0d save writes begun, %0d commands withdrawn, %0d turns at which a failed save is made again (%0d%% of the time one waits for it); %0d clocks with another output",
                 diffs == 0 ? "SAME" : "DIFFERENT", cyc, wrap, fl, ab, slow, 100 * slc / cyc, diffs);
        if ($test$plusargs("v")) $display("  saves done with 0 to 3 failures before: %0d %0d %0d %0d", fails[0], fails[1], fails[2], fails[3]);
        $finish;
    end
endmodule
`default_nettype wire
