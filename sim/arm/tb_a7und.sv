// Directed: a Thumb undefined instruction traps whatever the flags (ARMv4T: Thumb has no condition on it).
// +img=FILE: sim/arm/tests/a7und.S built with UND (0xDE00 / 0xB100) and ZVAL (1: Z clear, 0: Z set). PASS: the undefined vector is
// taken, LR_und = the halfword's address + 2 (0x3A) is stored at 0x1000, and nothing falls through to 0x1004.
`timescale 1ns/1ps
module tb_a7und;
  logic clk = 0; always #1 clk = !clk;
  logic rst = 1, i_ok = 0, d_ok = 0;
  logic [31:0] i_rdata = 0, d_rdata = 0;
  logic i_req, d_req, d_we, i_hs; logic [3:0] d_be; logic [31:0] i_addr, d_addr, d_wdata;
  logic [31:0] mem [0:1023];
  arm7_ds #(.RHW(1'b1)) u (.clk, .rst, .run(1'b1), .reset_pc(32'h0), .hivecs(1'b0), .irq(1'b0), .fiq(1'b0), .wake(1'b0),
    .i_req, .i_addr, .i_rdata, .i_ok, .i_hs, .i_rhw(i_hs ? i_rdata[31:16] : i_rdata[15:0]),
    .d_req, .d_we, .d_be, .d_addr, .d_wdata, .d_rdata, .d_ok,
    .dbg_wen(), .dbg_wa(), .dbg_wd(), .dbg_retire(), .dbg_pc(), .dbg_cpsr(), .dbg_halted());
  string img; int n = 0; logic trapped = 0, fell = 0; logic [31:0] lr = 0;
  initial begin
    for (int i = 0; i < 1024; i++) mem[i] = 32'h0;
    if (!$value$plusargs("img=%s", img)) $fatal(1, "+img");
    $readmemh(img, mem);
  end
  always @(posedge clk) begin
    n <= n + 1;
    if (n == 8) rst <= 0;
    i_ok <= i_req && !i_ok; i_rdata <= mem[i_addr[11:2]];
    d_ok <= d_req && !d_ok; d_rdata <= mem[d_addr[11:2]];
    if (d_req && !d_ok && d_we) begin
      if (d_addr == 32'h1000) begin trapped <= 1; lr <= d_wdata; end
      if (d_addr == 32'h1004) fell <= 1;
    end
    if (n == 3000) begin
      $display("%s: %s%s, LR %h", img, trapped ? "trapped" : "no trap", fell ? ", fell through" : "", lr);
      if (trapped && !fell && lr == 32'h3A) $display("UND PASS"); else $display("UND FAIL");
      $finish;
    end
  end
endmodule
