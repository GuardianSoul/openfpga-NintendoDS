// +ffsplit: where the CPUs' time goes per DS frame, for fast forward (docs/results/fast-forward-20261227). Every clk_sys clock of the
// ARM9 counts once, in this order: halted; its DMA; waiting for the geometry FIFO, VRAM, main RAM, another bus target; a busy-wait
// loop; the rest is work. A busy-wait loop: the retired PCs stayed inside 64 bytes for 48 instructions or more with no write by the
// CPU on its bus; its clocks count from the loop's start (bus waits inside it stay with their target, 'sp_bus' says how many).
// 'both2' = clocks in which each CPU is halted or in such a loop. +ffhot: the ARM9's and ARM7's busiest 32-byte blocks at the end
longint fs_c [0:11]; longint fs_n = 0, fs_b2 = 0; bit ffsplit, ffhot;
initial begin ffsplit = $test$plusargs("ffsplit"); ffhot = $test$plusargs("ffhot"); foreach (fs_c[i]) fs_c[i] = 0; end
logic [31:0] fs_lo [0:1], fs_hi [0:1], fs_pc [0:1]; integer fs_k [0:1]; longint fs_pend [0:1], fs_sp [0:1], fs_pb = 0;
initial for (int i = 0; i < 2; i++) begin fs_lo[i] = 0; fs_hi[i] = 0; fs_pc[i] = 0; fs_k[i] = 0; fs_pend[i] = 0; fs_sp[i] = 0; end
longint fs_h9 [int unsigned], fs_h7 [int unsigned];
wire fs_w9 = dut.ds.b9_req && dut.ds.b9_ack && dut.ds.b9_we;
wire fs_w7 = dut.ds.x7_req && dut.ds.x7_we;
always @(posedge dut.ds.clk) if (ffsplit) begin
    automatic bit [9:0] e = dut.ds.diag_c_ev;
    automatic bit vr = dut.ds.dg_wait && dut.ds.b9_addr[27:24] == 4'h6;
    automatic int c;
    c = e[1] ? 0 : e[3] ? 1 : e[6] ? 2 : vr ? 3 : e[2] ? 4 : e[7] ? 5 : 6;
    fs_n++; fs_c[c]++;
    for (int t = 0; t < 2; t++) begin
        if (dut.ds.dg_halt[t] || (t == 0 ? fs_w9 : fs_w7)) begin fs_k[t] = 0; fs_pend[t] = 0; if (t == 0) fs_pb = 0; end
        else begin
            if (dut.ds.dbg_retire && dut.ds.dbg_tid == t[0]) begin
                automatic logic [31:0] p = dut.ds.dbg_pc;
                automatic logic [31:0] lo = p < fs_lo[t] ? p : fs_lo[t], hi = p > fs_hi[t] ? p : fs_hi[t];
                fs_pc[t] = p;
                if (fs_k[t] == 0 || hi - lo >= 64) begin fs_lo[t] = p; fs_hi[t] = p; fs_k[t] = 1; fs_pend[t] = 0; if (t == 0) fs_pb = 0; end
                else begin fs_lo[t] = lo; fs_hi[t] = hi; fs_k[t]++; end
            end
            fs_pend[t]++; if (t == 0 && c != 6) fs_pb++;
            if (fs_k[t] >= 48) begin fs_sp[t] += fs_pend[t]; fs_pend[t] = 0; if (t == 0) begin fs_c[7] += fs_pb; fs_pb = 0; end end
            if (ffhot) begin if (t == 0) fs_h9[fs_pc[0] >> 5]++; else fs_h7[fs_pc[1] >> 5]++; end
        end
    end
    if ((dut.ds.dg_halt[0] || fs_k[0] >= 48) && (dut.ds.dg_halt[1] || fs_k[1] >= 48)) fs_b2++;
    if (dut.ds.frame_start) begin
        $display("ffsplit clk %0d ARM9: halted %0d dma %0d gxfifo %0d vram %0d mainram %0d other %0d run %0d, in busy-wait loops %0d (sp_bus %0d); ARM7 loops %0d; both2 %0d; 3D swaps %0d",
                 fs_n, fs_c[0], fs_c[1], fs_c[2], fs_c[3], fs_c[4], fs_c[5], fs_c[6], fs_sp[0], fs_c[7], fs_sp[1], fs_b2, fs_sw);
        foreach (fs_c[i]) fs_c[i] = 0;
        fs_n = 0; fs_b2 = 0; fs_sp[0] = 0; fs_sp[1] = 0; fs_sw = 0;
    end
end
integer fs_sw = 0; always @(posedge dut.ds.clk) if (dut.ds.g_3d.u_gpu3d.so_done) fs_sw++;
final if (ffhot) for (int t = 0; t < 2; t++) for (int n = 0; n < 24; n++) begin
    automatic longint m = 0; automatic int unsigned mk = 0;
    if (t == 0) begin foreach (fs_h9[k]) if (fs_h9[k] > m) begin m = fs_h9[k]; mk = k; end fs_h9.delete(mk); end
    else begin foreach (fs_h7[k]) if (fs_h7[k] > m) begin m = fs_h7[k]; mk = k; end fs_h7.delete(mk); end
    $display("ffhot ARM%0d %h: %0d clk", t == 0 ? 9 : 7, mk << 5, m);
end
