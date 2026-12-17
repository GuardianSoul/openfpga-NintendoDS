// nds_apf_host against REF's (old_nds_apf_host), the card's parameters with the log slot (DIAG_POS 7) and DIAG_LOAD as
// given: the same random bridge writes (every window: BIOS/firmware load, ROM tables, save, the log slot at 0x70000000,
// fetches), data-table answers and target handshakes into both; every output compared every clock (apf_eq.sh).
// DIAG_LOAD = 0 must be identical; DIAG_LOAD = 1 must differ (the log slot's writes reach the FIFO): the check's mutant.
`timescale 1ns/1ps
`default_nettype none
module tb_apf_eq #(parameter integer DIAG_LOAD = 0);
    reg clk = 0;
    always #5 clk = !clk;
    reg reset = 1, allcomplete = 0, bridge_wr = 0, tgt_ack = 0, tgt_done = 0, fc_recv = 0;
    reg [31:0] bridge_addr = 0, bridge_wr_data = 0, dt_q = 0;
    reg [2:0] save_type = 0, tgt_err = 0;
    reg [119:0] fc_data = 0;
    reg [13:0] fc_slot = 0;
`define APF_OUTS(p) wire [20:0] p``save_loaded, p``save_bytes; wire [7:0] p``save_info; wire [9:0] p``dt_addr; wire p``dt_wren; \
    wire [31:0] p``dt_data, p``tgt_offset, p``tgt_bridge, p``tgt_length; wire p``tgt_read, p``f_wr, p``sizes_valid; wire [56:0] p``f_data; \
    wire [31:0] p``rom_size, p``b9, p``b7, p``fw, p``crc9, p``crc7, p``crcfw, p``load_words, p``a_crc, p``a_words, p``a_ms, p``ms; \
    wire [15:0] p``load_jumps, p``a_cmds, p``a_errors, p``a_jumps, p``f_cmds, p``f_errors; wire [1:0] p``a_state; wire [63:0] p``a_sig;
    `APF_OUTS(o_)
    `APF_OUTS(n_)
`define APF_CONN(p) (.clk, .reset, .allcomplete, .bridge_wr, .bridge_addr, .bridge_wr_data, .save_type, .save_loaded(p``save_loaded), \
        .save_info(p``save_info), .save_bytes(p``save_bytes), .dt_addr(p``dt_addr), .dt_wren(p``dt_wren), .dt_data(p``dt_data), .dt_q, \
        .tgt_read(p``tgt_read), .tgt_offset(p``tgt_offset), .tgt_bridge(p``tgt_bridge), .tgt_length(p``tgt_length), .tgt_ack, .tgt_done, \
        .tgt_err, .f_wr(p``f_wr), .f_data(p``f_data), .fc_recv, .fc_data, .fc_slot, .sizes_valid(p``sizes_valid), .rom_size(p``rom_size), \
        .bios9_size(p``b9), .bios7_size(p``b7), .fw_size(p``fw), .crc9(p``crc9), .crc7(p``crc7), .crcfw(p``crcfw), \
        .load_jumps(p``load_jumps), .load_words(p``load_words), .a_state(p``a_state), .a_crc(p``a_crc), .a_sig(p``a_sig), \
        .a_words(p``a_words), .a_ms(p``a_ms), .a_cmds(p``a_cmds), .a_errors(p``a_errors), .a_jumps(p``a_jumps), .f_cmds(p``f_cmds), \
        .f_errors(p``f_errors), .ms(p``ms))
    old_nds_apf_host #(.FC_RAM(1), .LOG_POS(4), .PASS_A(0), .SAVE_POS(6), .DIAG_POS(7), .MS_CLOCKS(74)) u_old `APF_CONN(o_);
    nds_apf_host #(.FC_RAM(1), .LOG_POS(4), .PASS_A(0), .SAVE_POS(6), .DIAG_POS(7), .DIAG_LOAD(DIAG_LOAD), .MS_CLOCKS(74)) u_new `APF_CONN(n_);
    wire [1023:0] ov = {o_save_loaded, o_save_bytes, o_save_info, o_dt_addr, o_dt_wren, o_dt_data, o_tgt_offset, o_tgt_bridge,
        o_tgt_length, o_tgt_read, o_f_wr, o_sizes_valid, o_f_data, o_rom_size, o_b9, o_b7, o_fw, o_crc9, o_crc7, o_crcfw, o_load_words,
        o_a_crc, o_a_words, o_a_ms, o_ms, o_load_jumps, o_a_cmds, o_a_errors, o_a_jumps, o_f_cmds, o_f_errors, o_a_state, o_a_sig};
    wire [1023:0] nv = {n_save_loaded, n_save_bytes, n_save_info, n_dt_addr, n_dt_wren, n_dt_data, n_tgt_offset, n_tgt_bridge,
        n_tgt_length, n_tgt_read, n_f_wr, n_sizes_valid, n_f_data, n_rom_size, n_b9, n_b7, n_fw, n_crc9, n_crc7, n_crcfw, n_load_words,
        n_a_crc, n_a_words, n_a_ms, n_ms, n_load_jumps, n_a_cmds, n_a_errors, n_a_jumps, n_f_cmds, n_f_errors, n_a_state, n_a_sig};
    integer diffs = 0, cyc = 0, dwr = 0, seed = 1, n = 200000;
    always @(posedge clk) begin
        cyc <= cyc + 1;
        if (ov !== nv) begin diffs = diffs + 1; if (diffs < 4) $display("  differ at clock %0d (f_wr %b/%b f_data %h/%h)", cyc, o_f_wr, n_f_wr, o_f_data, n_f_data); end
    end
    localparam [31:0] WIN [0:7] = '{32'h1000_0000, 32'h1010_0000, 32'h1020_0000, 32'h3000_0000, 32'h6000_0000, 32'h7000_0000, 32'h2000_0000, 32'h5000_0000};
    initial begin
        void'($value$plusargs("seed=%d", seed)); void'($value$plusargs("n=%d", n)); void'($urandom(seed));
        repeat (5) @(posedge clk); reset <= 0;
        for (int k = 0; k < n; k++) begin
            @(posedge clk);
            bridge_wr <= $urandom % 3 == 0;
            bridge_addr <= WIN[$urandom % 8] + (($urandom % 4096) << 2) + ($urandom % 8 == 0 ? 32'h0008_0000 : 0);
            bridge_wr_data <= $urandom; dt_q <= $urandom % 4 == 0 ? $urandom : 32'd0;
            if (bridge_wr && bridge_addr[31:24] == 8'h70) dwr = dwr + 1;
            allcomplete <= k > n / 4 ? 1'b1 : $urandom % 64 == 0;
            save_type <= $urandom; tgt_ack <= $urandom % 5 == 0; tgt_done <= $urandom % 7 == 0; tgt_err <= $urandom % 9 == 0 ? $urandom : 0;
            fc_recv <= $urandom % 50 == 0; fc_data <= {$urandom, $urandom, $urandom, $urandom}; fc_slot <= $urandom;
        end
        $display("%s: %0d clocks, %0d log-slot writes, %0d clocks with any output different (DIAG_LOAD %0d)",
                 diffs == 0 ? "SAME" : "DIFFERENT", cyc, dwr, diffs, DIAG_LOAD);
        $finish;
    end
endmodule
`default_nettype wire
