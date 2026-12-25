// sys_dma HBA: which HBlank pulse starts which channel. The display side is a random one here (tb_disp.sv has the real nds_disp): an
// HBlank passes, hb_wait is up from the clock after it until its pulse (trig9[2]) comes, at any time, at the latest just after the next
// HBlank (hb_wait then stays up for that one). An ARM9 HBlank channel may start only at the pulse of an HBlank that found it enabled.
// Random enables, stops, restarts at once, the clocks around an HBlank and a pulse included; every other start is checked too.
// run.sh runs it with HBA 1 and 0 and with the planted bugs.
module tb_dma_hba;
  parameter integer HBA = 1;
  logic clk = 0, rst = 1; always #5 clk = !clk;
  logic cnt_we = 0, cpu = 0; logic [1:0] ch = 0; logic [31:0] wdata = 0; wire [7:0] en_q, dbg; wire [4:0] reg_raddr;
  logic [63:0] rf [32]; logic [63:0] reg_rd; always @(posedge clk) reg_rd <= rf[reg_raddr];
  logic [7:1] trig9 = 0; logic hb = 0, newl = 0; logic [3:1] trig7 = 0; wire m_req; logic m_ack = 0;
  sys_dma #(.FAST(1), .FILL1(1), .HBA(HBA != 0)) dut (.clk, .rst, .cnt_we, .cpu, .ch, .be(4'hF), .wdata, .en_q, .reg_gnt(1'b1), .reg_raddr, .reg_rd,
    .trig9, .hb_wait(hb), .gx_low(1'b0), .stop9(7'd0), .trig7, .m_req, .m_we(), .m_cpu(), .m_size32(), .m_addr(), .m_src(), .m_unit(), .m_dst(),
    .m_pair(), .m_ln(), .m_more(), .m_wdata(), .m_ack, .m_rdata(32'h1234_5678), .busy(), .irq9(), .irq7(), .dbg_run(dbg), .lat_lost());
  always @(posedge clk) m_ack <= !rst && m_req && !m_ack && $urandom_range(0, 3) == 0;

  // the model: enable edges against the edge that first sees hb_wait up for the pulse's HBlank
  logic [2:0] mm [8]; longint cyc = 0, ent [8], th = -1;
  logic [7:0] exp_ = 0, run_q = 0; int errs = 0, nst = 0, nnew = 0, nboth = 0, nre = 0, nedge = 0, k_imm = -1;
  always @(posedge clk) if (!rst) begin
    cyc++;
    for (int i = 0; i < 8; i++) begin
      logic t;
      if (i < 4) t = mm[i] == 2 ? trig9[2] && (HBA == 0 || ent[i] < th) : mm[i] == 1 && trig9[1];
      else       t = mm[i][1:0] == 1 && trig7[1];
      exp_[i] = en_q[i] && t;
      if (i < 4 && mm[i] == 2 && en_q[i] && !dbg[i] && trig9[2]) begin
        if (ent[i] < th) nst++; else nnew++;
        if (ent[i] >= th - 1 && ent[i] <= th) nedge++; end
    end
    if (newl && trig9[2]) nboth++;
    if (newl) th = cyc;
    run_q <= dbg;
    #1;
    for (int i = 0; i < 8; i++) if (!run_q[i] && k_imm != i && dbg[i] !== exp_[i]) begin
      errs++; if (errs < 9) $display("START_MISMATCH channel %0d at %0t: run %b, want %b (mode %0d, enabled at %0d, HBlank %0d, now %0d)", i, $time, dbg[i], exp_[i], mm[i], ent[i], th, cyc); end
  end
  // an HBlank, or the pulse still to come, or the pulse together with the next HBlank
  task automatic disp();
    if (hb) begin trig9[2] = 1; newl = $urandom_range(0, 3) == 0; hb = newl; end else begin newl = 1; hb = 1; end
  endtask
  task automatic wr(input bit c, input logic [1:0] h, input bit en, input logic [2:0] md);
    int k; logic [31:0] d; bit fresh;
    k = {29'd0, c, h}; fresh = en && !en_q[k];
    d = {en, 1'b0, md, 1'b1, 1'($urandom_range(0, 1)), 2'b00, 2'b00, 21'($urandom_range(1, 6))};
    if (c) d[29:27] = {md[1:0], 1'b0};
    if (fresh) rf[{c, 2'b00, h}] = {4'd0, 4'($urandom_range(4, 7)), 22'($urandom_range(0, 1023)), 2'b00, 32'h0200_0000 | 32'($urandom_range(0, 4095) * 4)};
    rf[{c, 2'b01, h}] = {32'd0, d};
    if ($urandom_range(0, 2) == 0) disp();                            // (in the enable's own clock)
    cnt_we = 1; cpu = c; ch = h; wdata = d; k_imm = fresh && md == 0 ? k : -1;
    @(posedge clk); #2; if (fresh) begin ent[k] = cyc; mm[k] = c ? {1'b0, md[1:0]} : md; end
    @(negedge clk); cnt_we = 0; k_imm = -1; trig9 = 0; newl = 0;
    if ($urandom_range(0, 2) == 0) disp();                            // (the clock after it)
    @(negedge clk); trig9 = 0; newl = 0;
  endtask
  initial begin
    for (int i = 0; i < 8; i++) begin mm[i] = 0; ent[i] = 0; end
    for (int i = 0; i < 32; i++) rf[i] = 0;
    repeat (4) @(negedge clk); rst = 0;
    for (int t = 0; t < 60000; t++) begin
      int r; logic [1:0] h; r = $urandom_range(0, 19); h = 2'($urandom);
      if (r < 6) wr($urandom_range(0, 3) == 0, h, $urandom_range(0, 7) != 0, $urandom_range(0, 4) == 0 ? 3'd0 : $urandom_range(0, 3) == 0 ? 3'd1 : 3'd2);
      else if (r < 9) begin wr(0, h, 0, 3'd2); wr(0, h, 1, 3'd2); nre++; end
      else begin
        if (r < 14) disp(); trig9[1] = $urandom_range(0, 9) == 0; trig7[1] = $urandom_range(0, 9) == 0;
        @(negedge clk); trig9 = 0; newl = 0; trig7 = 0; repeat ($urandom_range(0, 30)) @(negedge clk);
      end
    end
    $display("CHECK HBA=%0d: pulses at a channel enabled before their HBlank %0d, since it %0d (within a clock of it %0d), restarts %0d, pulse and next HBlank together %0d; errors %0d", HBA, nst, nnew, nedge, nre, nboth, errs);
    if (nst < 300 || nnew < 300 || nedge < 100 || nboth < 300) begin $display("NOT EXERCISED"); errs++; end
    if (errs != 0) $fatal(1, "DMA_HBA_FAIL"); $display("DMA_HBA PASS"); $finish;
  end
endmodule
