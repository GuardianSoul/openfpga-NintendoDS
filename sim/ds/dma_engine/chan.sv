// sys_dma alone, against the DS's rules for several channels (docs/results/dma-mister-20261231): the clocks between two channels, the order
// of the two CPUs' channels at one VBlank, and a CNT write of 0 in the clocks around a channel's start. The memory port answers a unit after
// 3 clocks. MISTER: NDS_MiSTer's engine (1604cd0651) in the same bench, for comparison; chan.sh runs both.
module tb_chan #(parameter integer CLR = 0);
  logic clk = 0, rst = 1; always #5 clk = !clk; integer cyc = 0; always @(posedge clk) cyc <= cyc + 1;
  logic cnt_we = 0, cpu = 0, vbl = 0, prio7 = 0; logic [1:0] ch = 0; logic [31:0] wd = 0;
  wire [4:0] ra; logic [63:0] rq; logic [63:0] rf [32];
  always @(posedge clk) begin rq <= rf[ra]; if (cnt_we) rf[{cpu, 2'b01, ch}][31:0] <= wd; end                    // nds_sys: a read in the write's clock gives the old word
  wire m_req, m_we, m_cpu, m_unit; wire [31:0] m_addr, m_dst; wire [1:0] busy; wire [7:0] en; logic ack = 0; integer w = 0;
  always @(posedge clk) begin ack <= m_req && !ack && w == 2; w <= !m_req || ack ? 0 : w + 1; end
`ifdef MISTER
  sys_dma dma (.clk, .rst, .cnt_we, .cpu, .ch, .be(4'hF), .wdata(wd), .en_q(en), .reg_gnt(1'b1), .reg_raddr(ra), .reg_rd(rq), .trig9({6'd0, vbl}), .gx_low(1'b0),
    .hb_regs(1'b1), .hb_mem(1'b1), .stop9(7'd0), .trig7({2'd0, vbl}), .prio7, .m_req, .m_we, .m_cpu, .m_size32(), .m_addr, .m_src(), .m_unit, .m_dst, .m_pair(), .m_new(),
    .m_ln(), .m_wdata(), .m_ack(ack), .m_rdata(32'd0), .busy, .irq9(), .irq7());
`else
  sys_dma #(.FAST(1), .FILL1(1), .UALL(1), .PAIR(1), .RDL(1), .RST(1)
`ifdef HAS_CLR
    , .CLR(CLR != 0)
`endif
    ) dma (.clk, .rst, .cnt_we, .cpu, .ch, .be(4'hF), .wdata(wd), .en_q(en), .reg_gnt(1'b1), .reg_raddr(ra), .reg_rd(rq), .trig9({6'd0, vbl}), .hb_wait(1'b0), .trig9_hbm(1'b0),
    .gx_low(1'b0), .stop9(7'd0), .trig7({2'd0, vbl}), .m_req, .m_we, .m_cpu, .m_size32(), .m_addr, .m_src(), .m_unit, .m_dst, .m_sfix(), .m_pair(), .m_ln(), .m_more(),
    .m_wdata(), .m_ack(ack), .m_rdata(32'd0), .busy, .hb_run(), .irq9(), .irq7(), .dbg_run(), .lat_lost());
`endif
  // the units: which channel (the destination's bits 19:16), and the clock its request began
  integer n = 0, last = 0, u_t [512], u_k [512]; logic rq_q = 0;
  always @(posedge clk) begin
    if (m_req && (!rq_q || ack === 1'b0 && w == 0) && !m_we && w == 0 && n < 512) begin u_t[n] = cyc; u_k[n] = m_cpu ? 4 + 32'(m_addr[17:16]) : 32'(m_addr[17:16]); n = n + 1; end
    rq_q <= m_req; end
  task automatic cw(input bit c, input logic [1:0] h, input logic [31:0] v); cpu = c; ch = h; wd = v; cnt_we = 1; @(negedge clk); cnt_we = 0; @(negedge clk); endtask
  task automatic arm(input bit c, input logic [1:0] h, input integer cnt);            // main RAM to VRAM (ARM9), main RAM to main RAM (ARM7), VBlank
    rf[{c, 2'b00, h}] = {c ? 32'h0230_0000 : 32'h0600_0000, 32'h0220_0000 | 32'(h) << 16};
    cw(c, h, 0); cw(c, h, (c ? 32'h9400_0000 : 32'h8C00_0000) | 32'(cnt));
  endtask
  integer bad = 0;
  initial begin
    for (int i = 0; i < 32; i++) rf[i] = 0;
    repeat (4) @(negedge clk); rst = 0; repeat (4) @(negedge clk);
    // 1: channels 0 to 3 of the ARM9 at one VBlank, 4 units each
    for (int i = 3; i >= 0; i--) arm(0, 2'(i), 4);
    repeat (20) @(negedge clk); n = 0; last = cyc; vbl = 1; @(negedge clk); vbl = 0; repeat (300) @(negedge clk);
    $write("GAP start %0d, then", u_t[0] - last); for (int i = 1; i < n; i++) $write(" %0d%s", u_t[i] - u_t[i-1], u_k[i] != u_k[i-1] ? "*" : ""); $display("   (* the next channel)");
    // 2: both CPUs' channel 0 at one VBlank, both in main RAM only for the ARM7 or for both
    for (int m = 0; m < 2; m++) for (int p = 0; p < 2; p++) begin
      prio7 = 1'(p); arm(0, 0, 3); if (m != 0) rf[0][63:32] = 32'h0230_8000; if (m != 0) begin cw(0, 0, 0); cw(0, 0, 32'h8C00_0003); end arm(1, 0, 3);
      repeat (20) @(negedge clk); n = 0; vbl = 1; @(negedge clk); vbl = 0; repeat (300) @(negedge clk);
      $write("ORDER prio7 %0d, the ARM9's to %s:", p, m != 0 ? "main RAM" : "VRAM"); for (int i = 0; i < n; i++) $write(" %0d", u_k[i] >= 4 ? 7 : 9); $display("");
    end
    // 3: CNT = 0 written D clocks after the clock of the start; the fabric can bring one until D = 2 (granted before the DMA is busy)
    for (int b = 0; b < 2; b++) for (int d = -3; d <= 2; d++) begin
      rst = 1; repeat (3) @(negedge clk); rst = 0; repeat (3) @(negedge clk);
      arm(0, 0, 4); if (b != 0) begin rf[5'h11] = {32'h0230_0000, 32'h0221_0000}; cw(1, 1, 32'h8400_0100); end                // b: an ARM7 DMA runs
      repeat (60) @(negedge clk); n = 0;
      for (int t = -3; t <= 4; t++) begin vbl = t == 0; cpu = 0; ch = 0; wd = 0; cnt_we = t == d; @(negedge clk); end vbl = 0; cnt_we = 0;
      repeat (6000) @(negedge clk);
      begin automatic int c = 0; for (int i = 0; i < n; i++) if (u_k[i] == 0) c++; if (c > 4) bad++;
        $display("CLEAR %s, CNT 0 at %0d: %0d units%s%s", b != 0 ? "beside an ARM7 DMA" : "alone", d, c, c > 4 ? " AND STILL RUNNING" : "", c == 0 ? " (none)" : ""); end
    end
    // 4: a full count (CNT's count 0, written with the enable bit) still runs, and a stop that leaves the count (the SDK's) does as before
    rst = 1; repeat (3) @(negedge clk); rst = 0; repeat (3) @(negedge clk);
    arm(0, 0, 0); repeat (20) @(negedge clk); n = 0; vbl = 1; @(negedge clk); vbl = 0; repeat (6000) @(negedge clk);
    $display("FULL count 0: %0d units in 6,000 clocks%s", n, n > 100 ? "" : " LOST"); if (n <= 100) bad++;
    for (int d = 0; d <= 2; d++) begin
      rst = 1; repeat (3) @(negedge clk); rst = 0; repeat (3) @(negedge clk); arm(0, 0, 4); repeat (20) @(negedge clk); n = 0;
      for (int t = 0; t <= 4; t++) begin vbl = t == 0; cpu = 0; ch = 0; wd = 32'h0C00_0004; cnt_we = t == d; @(negedge clk); end vbl = 0; cnt_we = 0; repeat (400) @(negedge clk);
      $display("STOP with its count at %0d: %0d units", d, n); if (n != 4) bad++; end
    $display("DONE faults %0d", bad); $finish;
  end
endmodule
