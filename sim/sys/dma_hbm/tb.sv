// sys_dma HBM: which HBlank pulse starts which channel. Random enables (all eight channels, every mode, every destination region),
// CNT rewrites and pulses at any clock, the one after an enable included; the start (run) is compared each clock with the rule:
// an ARM9 channel in mode 2 whose destination at its enable is 0x05/06/07 starts on trig9_hbm, any other on trig9[2] (HBM 0: all
// on trig9[2]), a running channel ignores both. run.sh runs it with HBM 0 and 1 and with the planted bugs.
module tb_dma_hbm;
  parameter integer HBM = 1;
  logic clk = 0, rst = 1; always #5 clk = !clk;
  logic cnt_we = 0, cpu = 0; logic [1:0] ch = 0; logic [31:0] wdata = 0; wire [7:0] en_q, dbg; wire [4:0] reg_raddr;
  logic [63:0] rf [32]; logic [63:0] reg_rd; always @(posedge clk) reg_rd <= rf[reg_raddr];
  logic [7:1] trig9 = 0; logic hbm = 0; logic [3:1] trig7 = 0;
  wire m_req, m_we, hb_run; logic m_ack = 0; int unsigned at = 0;
  sys_dma #(.FAST(1), .FILL1(1), .HBM(HBM != 0)) dut (.clk, .rst, .cnt_we, .cpu, .ch, .be(4'hF), .wdata, .en_q, .reg_gnt(1'b1), .reg_raddr, .reg_rd,
    .trig9, .trig9_hbm(hbm), .gx_low(1'b0), .stop9(7'd0), .trig7, .m_req, .m_we, .m_cpu(), .m_size32(), .m_addr(), .m_src(), .m_unit(), .m_dst(),
    .m_pair(), .m_ln(), .m_more(), .m_wdata(), .m_ack, .m_rdata(32'h1234_5678), .busy(), .hb_run, .irq9(), .irq7(), .dbg_run(dbg), .lat_lost());
  always @(posedge clk) begin m_ack <= !rst && m_req && !m_ack && $urandom_range(0, 3) == 0; end

  // the model: destination kinds and modes as the CPU wrote them
  logic [2:0] mm [8]; logic [7:0] mk = 0; logic [7:0] run_q = 0, en_p = 0;
  int errs = 0, n9h = 0, n9r = 0, n7 = 0, nlr = 0, nlrh = 0, held = 0, since [8];
  logic [7:0] exp_;
  always @(posedge clk) if (!rst) begin
    // what this edge must start: enabled (seen before the edge), not running, and its pulse is up
    for (int i = 0; i < 8; i++) begin
      logic t;
      if (i < 4) t = mm[i] == 2 ? (HBM != 0 && mk[i] ? hbm : trig9[2]) : mm[i] == 1 && trig9[1];
      else       t = mm[i][1:0] == 1 && trig7[1];
      exp_[i] = en_q[i] && t;
      if (i < 4 && mm[i] == 2 && en_q[i] && !dbg[i]) begin
        if (t) begin if (mk[i]) n9h++; else n9r++; if (since[i] == 0) begin nlr++; if (mk[i]) nlrh++; end end
        else if (hbm || trig9[2]) held++;
      end
      if (i >= 4 && exp_[i] && !dbg[i]) n7++;
    end
    run_q <= dbg; en_p <= exp_;
    #1;
    for (int i = 0; i < 8; i++) if (!run_q[i] && dbg[i] !== exp_[i]) begin
      errs++; if (errs < 9) $display("START_MISMATCH channel %0d at %0t: run %b, want %b (mode %0d, kind %0d, clocks since its enable %0d)", i, $time, dbg[i], exp_[i], mm[i], mk[i], since[i]);
    end
    for (int i = 0; i < 8; i++) since[i]++;
  end
  // one CNT write (two clocks: the fabric holds a request's address in the clock after it)
  task automatic wr(input bit c, input logic [1:0] h, input bit en, input logic [2:0] md);
    int k; logic [31:0] d; bit fresh;
    k = {29'd0, c, h}; fresh = en && !en_q[k];
    d = {en, 1'b0, md, 1'b1, 1'($urandom_range(0, 1)), 2'b00, 2'b00, 21'($urandom_range(1, 6))};
    if (c) d[29:27] = {md[1:0], 1'b0};
    if (fresh) begin rf[{c, 2'b00, h}] = {4'd0, 4'($urandom_range(2, 8)), 22'($urandom), 2'b00, 32'h0200_0000 | 32'($urandom_range(0, 4095) * 4)}; end
    rf[{c, 2'b01, h}] = {32'd0, d};
    cnt_we = 1; cpu = c; ch = h; wdata = d;
    @(posedge clk); #2; if (fresh) begin mk[k] = !c && rf[{c, 2'b00, h}][63:56] inside {8'h05, 8'h06, 8'h07}; since[k] = -1; mm[k] = c ? {1'b0, md[1:0]} : md; end      // (kind and mode: taken at the enable only)
    @(negedge clk); cnt_we = 0;
    if (fresh) begin hbm = $urandom_range(0, 2) == 0; trig9[2] = $urandom_range(0, 2) == 0; end      // a pulse in the copy's clock
    @(negedge clk); hbm = 0; trig9 = 0;
  endtask
  initial begin
    for (int i = 0; i < 8; i++) begin mm[i] = 0; since[i] = 100; end
    for (int i = 0; i < 32; i++) rf[i] = 0;
    repeat (4) @(negedge clk); rst = 0;
    for (int t = 0; t < 60000; t++) begin
      int r; r = $urandom_range(0, 9);
      if (r < 3) wr($urandom_range(0, 3) == 0, 2'($urandom), $urandom_range(0, 7) != 0, $urandom_range(0, 3) == 0 ? 3'd1 : 3'd2);
      else begin
        hbm = $urandom_range(0, 5) == 0; trig9[2] = $urandom_range(0, 5) == 0; trig9[1] = $urandom_range(0, 9) == 0; trig7[1] = $urandom_range(0, 9) == 0;
        @(negedge clk); hbm = 0; trig9 = 0; trig7 = 0; repeat ($urandom_range(0, 30)) @(negedge clk);
      end
    end
    $display("CHECK HBM=%0d: ARM9 HBlank starts %0d into palette/VRAM/OAM, %0d elsewhere, %0d in the clock after the enable (%0d of the first kind); pulses not theirs %0d; ARM7 starts %0d; errors %0d", HBM, n9h, n9r, nlr, nlrh, held, n7, errs);
    if (n9h < 500 || n9r < 500 || nlrh < 100 || (HBM != 0 && held < 500)) begin $display("NOT EXERCISED"); errs++; end
    if (errs != 0) $fatal(1, "DMA_HBM_FAIL"); $display("DMA_HBM PASS"); $finish;
  end
endmodule
