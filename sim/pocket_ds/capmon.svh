// Captured words against the reads of their lines (+capmon; docs/results/dma-ds-rate-20261222, "A read of a line that is being
// captured"): a word pair is in the write FIFO from cw_pair's ack until the FIFO's pop count passes it. FAULT = nds_vram fills its
// read line (S_RBLK, S_PBLK) from the SDRAM while a captured word of that line is still in the FIFO, the event VR_PDRAIN prevents
logic [19:5] cm_l [$]; logic [8:0] cm_t [$]; integer cm_c [$]; integer cm_cyc = 0, cm_n = 0, cm_max = 0, cm_fill = 0, cm_bad = 0, cm_2d = 0, cm_h [5] = '{0, 0, 0, 0, 0}; longint cm_sum = 0;
bit cm_on = 0; initial cm_on = $test$plusargs("capmon");
always @(posedge dut.clk_sys) if (cm_on && imp_frame >= 0) begin
    automatic logic [8:0] pc = dut.ds.rg_wpcnt, rem;
    cm_cyc++;
    while (cm_t.size() != 0) begin
        rem = cm_t[0] - pc;
        if (rem != 0 && rem[8:7] != 2'b11) break;
        begin automatic integer d = cm_cyc - cm_c[0]; cm_sum += d; cm_n++; if (d > cm_max) cm_max = d; cm_h[d < 16 ? 0 : d < 32 ? 1 : d < 64 ? 2 : d < 128 ? 3 : 4]++; end
        void'(cm_t.pop_front()); void'(cm_l.pop_front()); void'(cm_c.pop_front());
    end
    if (dut.ds.u_vram.vm_req && dut.ds.u_vram.vm_ack && !dut.ds.u_vram.vwe) begin
        automatic bit rd = dut.ds.u_vram.st == dut.ds.u_vram.S_RBLK || dut.ds.u_vram.st == dut.ds.u_vram.S_PBLK, hit = 0;
        foreach (cm_l[i]) if (cm_l[i] == dut.ds.u_vram.va[19:5]) hit = 1;
        cm_fill += rd; if (hit) begin if (rd) begin cm_bad++; if (cm_bad < 6) $display("CAPMON FAULT line %h, video frame %0d line %0d: %0d captured words in the FIFO", dut.ds.u_vram.va[19:5], v_frames, dut.vcount, cm_l.size()); end else cm_2d++; end
    end
    if (dut.ds.u_vram.cw_pair && dut.ds.u_vram.cw_ack) begin
        cm_l.push_back(dut.ds.u_vram.cw_addr[17:3]); cm_t.push_back(pc + dut.ds.rg_wfill + 9'd1); cm_c.push_back(cm_cyc);
    end
end
final if (cm_on) $display("CAPMON captured word pairs %0d, clocks in the FIFO mean %0d max %0d (under 16: %0d, 32: %0d, 64: %0d, 128: %0d, more: %0d); read lines filled %0d, FAULTS %0d; 2D blocks read early %0d",
    cm_n, cm_n != 0 ? cm_sum / cm_n : 0, cm_max, cm_h[0], cm_h[1], cm_h[2], cm_h[3], cm_h[4], cm_fill, cm_bad, cm_2d);
