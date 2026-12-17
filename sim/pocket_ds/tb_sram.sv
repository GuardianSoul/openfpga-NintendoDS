// nds_sram against an async SRAM model that drives a half's data only after its address has been stable for ST + 1 clocks (ST 3: the AS6C2016-55 datasheet; ST 2: one Pocket's measured 39.8 ns)
// clocks, counting the clock it is sampled at (Phase 1's measured 39.8 ns; earlier it drives 16'hDEAD). Random single reads, 4-word bursts and writes
// (byte enables), every read word checked against a reference memory.
//   build: verilator --binary --top-module tb_sram rtl/pocket/nds_sram.sv sim/pocket_ds/tb_sram.sv [+define+SRAM_BURST_MUT]
`timescale 1ns/1ps
module tb_sram #(parameter int ST = 3);   // ST: clocks of stable address before the chip drives data (2: one Pocket's 39.8 ns; 3: the -55 datasheet, 55 ns)
  logic clk = 0, rst = 1;
  always #7.459 clk = !clk;
  logic req = 0, burst = 0, we = 0, done, last;
  logic [17:2] addr = 0; logic [3:0] be = 0; logic [31:0] wdata = 0, rdata;
  logic [16:0] sram_a; wire [15:0] sram_dq; logic oe_n, we_n, ub_n, lb_n;
  nds_sram dut (.clk, .rst, .req, .burst, .we, .addr, .be, .wdata, .done, .last, .rdata,
                .sram_a, .sram_dq, .sram_oe_n(oe_n), .sram_we_n(we_n), .sram_ub_n(ub_n), .sram_lb_n(lb_n));
  // the chip
  logic [15:0] mem [0:(1<<17)-1];
  logic [16:0] pa = '1; int stable = 0;
  always @(posedge clk) begin stable <= (sram_a == pa) ? stable + 1 : 1; pa <= sram_a; end
  assign sram_dq = (!oe_n && we_n) ? (stable >= ST && sram_a == pa ? mem[sram_a] : 16'hDEAD) : 16'bz;
  logic we_q = 1;
  always @(posedge clk) begin                  // a write lands at WE#'s rising edge
    we_q <= we_n;
    if (!we_q && we_n) begin
      if (!lb_n) mem[sram_a][7:0] = sram_dq[7:0];
      if (!ub_n) mem[sram_a][15:8] = sram_dq[15:8];
    end
  end
  // the reference
  logic [31:0] ref_m [0:(1<<16)-1];
  int errors = 0, reads = 0, bursts = 0, writes = 0;
  task automatic access(input bit b, input bit w, input logic [17:2] a, input logic [3:0] e, input logic [31:0] d);
    int n; n = b ? 4 : 1;
    @(negedge clk); req = 1; burst = b; we = w; addr = a; be = e; wdata = d;
    for (int k = 0; k < n; k++) begin
      @(posedge clk); while (!done) @(posedge clk);
      if (!w) begin
        if (rdata !== ref_m[b ? {a[17:4], 2'(a[3:2] + k)} : a]) begin
          if (errors < 8) $display("ERROR: read %h (burst %0d word %0d) gave %h, expected %h", a, b, k, rdata, ref_m[b ? {a[17:4], 2'(a[3:2] + k)} : a]);
          errors++;
        end
        if (last !== (k == n - 1)) begin $display("ERROR: last %b at word %0d of %0d", last, k, n); errors++; end
        reads++;
      end else begin
        for (int i = 0; i < 4; i++) if (e[i]) ref_m[a][i*8 +: 8] = d[i*8 +: 8];
        writes++;
      end
      if (k == 0) begin @(negedge clk); if (!b) req = 0; end
    end
    @(negedge clk); req = 0; burst = 0;
    if (b) bursts++;
    repeat ($urandom % 3) @(negedge clk);
  endtask
  initial begin
    for (int i = 0; i < (1<<17); i++) mem[i] = 16'($urandom);
    for (int i = 0; i < (1<<16); i++) ref_m[i] = {mem[2*i+1], mem[2*i]};
    repeat (4) @(posedge clk); rst = 0;
    for (int t = 0; t < 20000; t++) begin
      logic [17:2] a; int c; a = 16'($urandom) & 16'h0FFF; c = $urandom % 4;
      if (c == 0) access(1'b0, 1'b0, a, 4'hF, 0);
      else if (c == 1) access(1'b1, 1'b0, a, 4'hF, 0);      // a burst from any word: wraps in its line
      else access(1'b0, 1'b1, a, 4'($urandom % 15 + 1), $urandom);
    end
    $display("tb_sram: %0d reads (%0d bursts), %0d writes, %0d errors", reads, bursts, writes, errors);
    $finish;
  end
endmodule
