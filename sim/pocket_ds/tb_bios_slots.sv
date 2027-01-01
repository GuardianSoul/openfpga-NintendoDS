// nds_apf_host's scan of the Pocket's data table: the BIOS and firmware sizes from slots 2-4 (Assets/nds/common/), from slots
// 18-20 (common/bios/) or from both (the later one's), a missing file being size 0. bios_slots_test.py
`timescale 1ns/1ps
module tb_bios_slots;
    reg clk = 0; always #5 clk = !clk;
    reg reset = 1, ac = 0; reg [31:0] dt_q = 0, t [0:63], q1 = 0; wire [9:0] a; wire v; wire [31:0] rom, b9, b7, fw;
    always @(posedge clk) begin q1 <= t[a[5:0]]; dt_q <= q1; end
    nds_apf_host #(.SAVE_POS(6), .PASS_A(0), .GBA_ID(13)) dut (.clk, .reset, .allcomplete(ac), .dt_addr(a), .dt_q, .dt_hold(1'b0), .sizes_valid(v), .rom_size(rom), .bios9_size(b9),
        .bios7_size(b7), .fw_size(fw), .bridge_wr(1'b0), .bridge_rd(1'b0), .bridge_addr(32'd0), .bridge_wr_data(32'd0), .fc_recv(1'b0), .tgt_ack(1'b0), .tgt_done(1'b0), .tgt_err(3'd0));
    integer m, errs, i; reg [31:0] e9, e7, ef;
    integer ids [0:14] = '{1, 2, 3, 4, 9, 5, 10, 12, 13, 14, 15, 16, 18, 19, 20};
    initial begin
        if (!$value$plusargs("m=%d", m)) m = 0;     // two bits a file: there in common/, there in common/bios/
        errs = 0;
        for (i = 0; i < 64; i++) t[i] = 0;
        for (i = 0; i < 15; i++) begin t[2*i] = ids[i]; t[2*i+1] = 32'h77700 + i; end
        t[1] = 32'h0800_0000;
        t[3] = m[0] ? 4096 : 0;  t[25] = m[1] ? 4096 : 0;  t[5] = m[2] ? 16384 : 0;  t[27] = m[3] ? 16384 : 0;
        t[7] = m[4] ? 262144 : 0; t[29] = m[5] ? 131072 : 0;
        e9 = |m[1:0] ? 4096 : 0; e7 = |m[3:2] ? 16384 : 0; ef = m[5] ? 131072 : m[4] ? 262144 : 0;
        repeat (4) @(posedge clk); reset <= 0; repeat (4) @(posedge clk); ac <= 1;
        for (i = 0; i < 2000 && !v; i++) @(posedge clk);
        if (!v || rom !== 32'h0800_0000 || b9 !== e9 || b7 !== e7 || fw !== ef) begin $display("FAIL m %0d: valid %b rom %h bios9 %0d (%0d) bios7 %0d (%0d) firmware %0d (%0d)", m, v, rom, b9, e9, b7, e7, fw, ef); errs = 1; end
        if (errs == 0) $display("PASS"); $finish;
    end
endmodule
