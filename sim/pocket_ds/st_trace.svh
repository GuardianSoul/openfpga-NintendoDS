// +sttrace=FILE (simulation only): every state word nds_disp sends the 2D engine at a line's load (st_we), one line
// "<DS frame> <eng> <word> <data>" (equivalence checks of the display's register paths, e.g. nds_disp WYZ), always in the layout
// without nds_disp SWR, so a trace can be held against an older one
integer stt_fd = 0, stt_f = 0;
string  stt_fn;
initial if ($value$plusargs("sttrace=%s", stt_fn)) stt_fd = $fopen(stt_fn, "w");
always @(posedge dut.clk_sys) if (stt_fd != 0) begin
    if (dut.ds.line_start && dut.ds.vcount == 9'd0) begin stt_f++; $fflush(stt_fd); end
    if (dut.ds.u_disp.st_we)
        $fwrite(stt_fd, "%0d %0d %0d %08h\n", stt_f, dut.ds.u_disp.st_eng, dut.ds.u_disp.st_addr, dut.ds.u_disp.st_data0);
end
