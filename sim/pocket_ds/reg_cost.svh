`define RGC_DMA dut.ds.u_sys.u_dma
// +regcost=F: what the save states' SRAM copy of register writes (nds_fabric ss_keep) costs, a row per video frame from F on
// n / hold: kept writes and the clk_sys the fabric stays in S_FR for them after the answer, by master (DMA, ARM9, ARM7, sound)
// wait: clocks of that in which another access of the DMA, ARM9, ARM7 or sound was waiting; sram7: the ARM7's own SRAM access
//   waiting behind the copy (nds_fr_arb)
// hb: the ARM9's HBlank DMA runs, those still running at the next line start (over), those that would have ended in time
//   without the copy's clocks (due), the longest, and the latest end after a line start
int rgc_from = -1; initial void'($value$plusargs("regcost=%d", rgc_from));
int rgc_f = -1, rgc_clk, rgc_n [4], rgc_h [4], rgc_w [4], rgc_s7, rgc_hb, rgc_ov, rgc_due, rgc_max, rgc_late;
int rgc_t [4], rgc_c [4], rgc_l [4]; bit rgc_on [4]; bit rgc_p = 0;
initial begin rgc_clear(); foreach (rgc_on[i]) begin rgc_on[i] = 0; rgc_t[i] = 0; rgc_c[i] = 0; rgc_l[i] = -1; end end
task automatic rgc_clear;
    rgc_clk = 0; rgc_s7 = 0; rgc_hb = 0; rgc_ov = 0; rgc_due = 0; rgc_max = 0; rgc_late = 0;
    foreach (rgc_n[i]) begin rgc_n[i] = 0; rgc_h[i] = 0; rgc_w[i] = 0; end
endtask
always @(posedge dut.clk_sys) if (rgc_from >= 0 && !dut.rst_sys) begin
    automatic bit k = dut.ds.u_fab.st == 3'd7 && dut.ds.u_fab.ss_keep;
    automatic int m = int'(dut.ds.u_fab.mst);
    if (v_frames != rgc_f) begin
        if (rgc_f >= rgc_from)
            $display("regcost %0d clk %0d n %0d %0d %0d %0d hold %0d %0d %0d %0d wait %0d %0d %0d %0d sram7 %0d hb %0d over %0d due %0d max %0d late %0d", rgc_f, rgc_clk,
                     rgc_n[0], rgc_n[1], rgc_n[2], rgc_n[3], rgc_h[0], rgc_h[1], rgc_h[2], rgc_h[3], rgc_w[0], rgc_w[1], rgc_w[2], rgc_w[3], rgc_s7,
                     rgc_hb, rgc_ov, rgc_due, rgc_max, rgc_late);
        rgc_f = v_frames; rgc_clear();
    end
    rgc_clk++;
    if (k) begin
        rgc_h[m]++; if (!rgc_p) rgc_n[m]++;
        if (dut.ds.u_fab.dm_req) rgc_w[0]++;
        if (dut.ds.u_fab.a9_req) rgc_w[1]++;
        if (dut.ds.u_fab.a7_req) rgc_w[2]++;
        if (dut.ds.u_fab.sn_req) rgc_w[3]++;
        if (dut.ds.u_frarb.a_req && dut.ds.u_frarb.own == 2'd3) rgc_s7++;
    end
    rgc_p = k;
    for (int i = 0; i < 4; i++) begin
        if (rgc_on[i]) begin
            rgc_t[i]++; if (k && m == 0) rgc_c[i]++;
            if (dut.ds.line_start && rgc_l[i] < 0) rgc_l[i] = rgc_t[i];
            if (rgc_t[i] > 2 && !`RGC_DMA.run[i]) begin
                rgc_on[i] = 0; rgc_hb++;
                if (rgc_t[i] > rgc_max) rgc_max = rgc_t[i];
                if (rgc_l[i] >= 0) begin
                    rgc_ov++; if (rgc_t[i] - rgc_c[i] <= rgc_l[i]) rgc_due++;
                    if (rgc_t[i] - rgc_l[i] > rgc_late) rgc_late = rgc_t[i] - rgc_l[i];
                end
            end
        end else if (dut.ds.dma_hbl && `RGC_DMA.en[i] && `RGC_DMA.mode[i] == 3'd2) begin
            rgc_on[i] = 1; rgc_t[i] = 0; rgc_c[i] = 0; rgc_l[i] = -1;
        end
    end
end
