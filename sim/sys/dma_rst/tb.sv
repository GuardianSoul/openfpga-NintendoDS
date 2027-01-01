// sys_dma RST (R430): GX FIFO DMAs of the ARM9 stopped between two chunks (one CNT write, or the SDK's two) and started again with another
// count and other addresses, random channels, sizes and counts; also stopped ones left alone while another channel runs, runs to the end, and
// repeats of the same setup. A model of the DS says which word each request must read. RST 0 shows the old rest
module tb_dma_rst #(parameter bit RST = 1);
  logic clk = 0, rst = 1; always #5 clk = !clk;
  logic cnt_we = 0; logic [1:0] ch = 0; logic [31:0] wd = 0; logic gx_low = 0; wire [7:0] en_q; wire [4:0] ra; logic [63:0] rf [32]; logic [63:0] rq;
  always @(posedge clk) rq <= rf[ra];
  wire m_req, m_we, m_unit; wire [31:0] m_addr, m_dst; logic m_ack = 0; wire [1:0] busy; wire [7:0] run;
  sys_dma #(.FAST(1), .FILL1(1), .UALL(1), .PAIR(1), .RDL(1), .RST(RST)) u (.clk, .rst, .cnt_we, .cpu(1'b0), .ch, .be(4'hF), .wdata(wd), .en_q, .reg_gnt(1'b1), .reg_raddr(ra), .reg_rd(rq),
    .trig9(7'd0), .hb_wait(1'b0), .trig9_hbm(1'b0), .gx_low, .stop9(7'd0), .trig7(3'd0), .m_req, .m_we, .m_cpu(), .m_size32(), .m_addr, .m_src(), .m_unit, .m_dst, .m_sfix(), .m_pair(),
    .m_ln(), .m_more(), .m_wdata(), .m_ack, .m_rdata(32'd0), .busy, .hb_run(), .irq9(), .irq7(), .dbg_run(run), .lat_lost());
  logic [31:0] src [4]; int left [4]; bit on [4]; int bad = 0, words = 0, stops = 0, ends = 0; int seed = 7;
  function automatic int r(input int n); return int'($urandom(seed) >> 4) % n; endfunction
  function automatic int rnd(input int n); seed = seed * 1103515245 + 12345; return int'((seed >> 12) & 32'h7FFFF) % n; endfunction
  always @(posedge clk) m_ack <= m_req && !m_ack && rnd(3) != 0;
  always @(posedge clk) if (!rst && m_req && m_ack) begin
    int c; c = -1; words++;
    if (!m_unit) begin bad++; if (bad < 9) $display("MISMATCH a plain request at %h", m_addr); end
    for (int i = 0; i < 4; i++) if (on[i] && left[i] != 0 && m_addr == src[i]) c = i;
    if (c < 0) begin bad++; if (bad < 9) $display("MISMATCH a word read at %h that no running DMA asked for", m_addr); end
    else begin src[c] += 4; left[c]--; if (left[c] == 0) begin on[c] = 0; ends++; end end
  end
  task automatic wr(input int c, input logic [31:0] v); @(negedge clk); ch = 2'(c); wd = v; rf[4 + c] = {32'd0, v}; cnt_we = 1; @(negedge clk); cnt_we = 0; endtask
  task automatic start(input int c, input int n);
    src[c] = 32'h0200_0000 + 32'(c << 20) + 32'(4 * rnd(200000)); left[c] = n; rf[c] = {32'h0400_0400, src[c]}; @(negedge clk); on[c] = 1; wr(c, 32'hBC40_0000 | 32'(n)); repeat (6) @(negedge clk);
  endtask
  initial begin
    for (int i = 0; i < 32; i++) rf[i] = 0; for (int i = 0; i < 4; i++) begin on[i] = 0; left[i] = 0; src[i] = 0; end
    repeat (4) @(negedge clk); rst = 0;
    for (int t = 0; t < 4000; t++) begin
      int c; c = rnd(4);
      if (en_q[c] && !on[c]) begin bad++; if (bad < 9) $display("MISMATCH channel %0d still enabled at its end", c); end
      if (!on[c]) start(c, rnd(3) == 0 ? 1 + rnd(40) : 1 + rnd(700));
      else if (rnd(3) == 0) begin                 // stop it: between two chunks (the CPU has the bus: nothing runs)
        if (rnd(2) == 0) wr(c, 32'h8440_0000 & 32'h7FFF_FFFF); else begin wr(c, 32'h8440_0000 | 32'h3800_0000); wr(c, 32'h0440_0000); end
        on[c] = 0; stops++; if (rnd(2) == 0) start(c, 1 + rnd(300));
      end
      if (rnd(4) != 0) begin @(negedge clk); gx_low = 1; repeat (1 + rnd(3)) @(negedge clk); gx_low = 0; repeat (8) @(negedge clk); while (busy != 0) @(negedge clk); repeat (4) @(negedge clk); end
    end
    for (int k = 0; k < 40; k++) begin @(negedge clk); gx_low = 1; @(negedge clk); gx_low = 0; repeat (8) @(negedge clk); while (busy != 0) @(negedge clk); repeat (4) @(negedge clk); end
    for (int i = 0; i < 4; i++) if (on[i] || en_q[i]) begin bad++; $display("MISMATCH channel %0d: %0d words missing, enabled %b", i, left[i], en_q[i]); end
    $display("CHECK %0d words, %0d DMAs stopped, %0d ended, errors %0d", words, stops, ends, bad); if (bad == 0) $display("DMA_RST PASS"); else $display("DMA_RST FAIL"); $finish;
  end
  initial #200ms begin $display("MISMATCH timeout"); $display("DMA_RST FAIL"); $finish; end
endmodule
