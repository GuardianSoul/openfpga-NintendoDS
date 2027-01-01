// +a7pace: the ARM7 a DS frame: clocks halted, instructions retired from main RAM, words its DMA moves within main RAM, sound steps that began
// late. +a7snd=FILE: each write to the sound registers (clock, address, bytes, data), to hold two builds' sound against each other (a7_pace.py)
bit a7p_on; int a7p_f = 0; longint a7p_t = 0, a7p_n = 0, a7p_h = 0, a7p_i = 0, a7p_im = 0, a7p_d = 0, a7p_l = 0;
initial begin string fn; a7p_on = $test$plusargs("a7pace"); if ($value$plusargs("a7snd=%s", fn)) a7p_f = $fopen(fn, "w"); end
final if (a7p_f != 0) $fclose(a7p_f);
always @(posedge dut.ds.clk) if (a7p_on) begin
    a7p_t++; a7p_n++;
    if (dut.ds.dg_halt[1]) a7p_h++;
    if (dut.ds.dbg_retire && dut.ds.dbg_tid) begin a7p_i++; if (dut.ds.dbg_pc[27:24] == 4'h2) a7p_im++; end
    if (dut.ds.u_fab.dm_ack && dut.ds.u_fab.dm_cpu && !dut.ds.u_fab.dm_we && dut.ds.u_fab.dm_addr[31:24] == 8'h02 && dut.ds.u_fab.dm_dst[31:24] == 8'h02) a7p_d++;
    if (dut.ds.g_snd.late_p) a7p_l++;
    if (a7p_f != 0 && dut.ds.u_fab.mon_we && dut.ds.u_fab.mon_master == 2'd2 && dut.ds.u_fab.mon_addr[31:8] == 24'h040004)
        $fdisplay(a7p_f, "%0d %h %h %h", a7p_t, dut.ds.u_fab.mon_addr[11:0], dut.ds.u_fab.mon_be, dut.ds.u_fab.mon_wdata);
    if (dut.ds.frame_start) begin
        $display("a7pace clk %0d halted %0d instructions %0d from main RAM %0d DMA in main RAM %0d late sound steps %0d", a7p_n, a7p_h, a7p_i, a7p_im, a7p_d, a7p_l);
        a7p_n = 0; a7p_h = 0; a7p_i = 0; a7p_im = 0; a7p_d = 0; a7p_l = 0;
    end
end
