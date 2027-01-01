// arm7time's store rows on arm7_ds, nds_arm7_port, nds_fr_arb and nds_sram: 64 operations a loop, 4 and 16 loops, cycles an
// operation from the difference (so the loop's own subs and branch, 4 cycles in 64 operations, are in, as on the DS). Code from the
// boot ROM, answered as a cache hit is. +others=N: another master reads shared WRAM every N clocks. Then the memory is checked.
`timescale 1ns/1ps
module tb_a7sb;
  parameter int SB = 0;
  logic clk = 0, clk2 = 1; always #1 clk = !clk; always #0.5 clk2 = !clk2;
  logic rst = 1; longint n = 0;
  localparam int NK = 9;
  // the row, its operation, what comes before it
  function automatic logic [31:0] op(input int k);
    case (k) 0: return 32'hE2800001; 1: return 32'hE5910000; 2: return 32'hE5810000; 3: return 32'hE881003C; 4: return 32'hE1010097;
      5: return 32'hE8A1003C; 6: return 32'hE5C10001; 7: return 32'hE1C100B2; default: return 32'hE4810004; endcase
  endfunction
  function automatic string nm(input int k);
    case (k) 0: return "ALU"; 1: return "LDR"; 2: return "STR"; 3: return "STM4"; 4: return "SWP"; 5: return "STM4, new addresses"; 6: return "STRB"; 7: return "STRH"; default: return "STR, new addresses"; endcase
  endfunction
  function automatic real ds(input int k);
    case (k) 0: return 1.06; 1: return 3.06; 2: return 3.06; 3: return 6.06; 4: return 4.06; default: return 0.0; endcase
  endfunction
  logic [31:0] rom [0:2047];
  int pc = 1;
  task put(input logic [31:0] w); rom[pc] = w; pc++; endtask
  initial begin
    for (int i = 0; i < 2048; i++) rom[i] = 32'hEAFFFFFE;
    put(32'hE3A08301);                                      // r8 = 0x04000000
    put(32'hE3A07055); put(32'hE3A02002); put(32'hE3A03003); put(32'hE3A04004); put(32'hE3A05005); put(32'hE3A00011);
    for (int k = 0; k < NK; k++) for (int p = 0; p < 2; p++) begin
      put(32'hE3A0150E); put(32'hE3811C01);                 // r1 = 0x03800100
      put(32'hE5910000); put(32'hE1A00000);                 // (its line into the data cache)
      put(p ? 32'hE3A06010 : 32'hE3A06004);
      put(32'hE5880000);                                    // the mark: a store on the fabric
      for (int i = 0; i < 64; i++) put(op(k));
      put(32'hE2566001); put(32'h1A000000 | 24'(-(65 + 2)));
      put(32'hE5880000);
    end
    if (pc > 2040) $fatal(1, "the program is too long");
  end
  logic i_req, i_ok, i_hs, d_req, d_we, d_ok; logic [31:0] i_addr, i_rdata, d_addr, d_wdata, d_rdata; logic [15:0] i_rhw; logic [3:0] d_be;
  arm7_ds #(.RHW(1'b1)) u_a7 (.clk, .rst, .run(1'b1), .reset_pc(32'h0000_8004), .hivecs(1'b0), .irq(1'b0), .fiq(1'b0), .wake(1'b0),
    .i_req, .i_addr, .i_rdata, .i_ok, .i_hs, .i_rhw, .d_req, .d_we, .d_swp(), .d_be, .d_addr, .d_wdata, .d_rdata, .d_ok,
    .dbg_wen(), .dbg_wa(), .dbg_wd(), .dbg_retire(), .dbg_pc(), .dbg_cpsr(), .dbg_halted());
  logic x_req, x_we, x_st, x_bu, x_done, inv, f_req, f_we, f_ack = 0; logic [17:2] x_addr, inv_a; logic [3:0] x_be; logic [31:0] x_wd, x_rd, f_addr;
  logic [10:0] iba, dba; logic [31:0] ibq = 0, dbq = 0;
  always_ff @(posedge clk) begin ibq <= rom[iba]; dbq <= rom[dba]; f_ack <= f_req && !f_ack; end
  logic o_req = 0, o_done; logic [17:2] o_addr = 16'h4000; int others = 0; longint o_t = 0, o_max = 0, o_sum = 0, o_n = 0;
  initial void'($value$plusargs("others=%d", others));
  always_ff @(posedge clk) if (!rst && others != 0) begin
    if (o_req && o_done) begin o_req <= 1'b0; o_n++; o_sum += n - o_t; if (n - o_t > o_max) o_max = n - o_t; o_addr <= 16'h4000 + 16'(o_n[7:0]); end
    else if (!o_req && n % others == 0) begin o_req <= 1'b1; o_t = n; end
  end
  nds_arm7_port #(.ER(1), .ERD(1), .XB(1), .XH(1), .DW(2), .DPK(1), .ITD(1), .IL(9), .DL(7), .IW(4), .TPUMP(1), .PH0(1), .TDROP(1), .LDH(1), .SB(SB)) u_p7 (.clk, .clk2, .rst, .wramcnt(2'd3),
    .i_req, .i_addr, .i_rdata, .i_ok, .i_hs, .i_rhw, .d_req, .d_we, .d_be, .d_addr, .d_wdata, .d_rdata, .d_ok,
    .ib_addr(iba), .i_boot_q(ibq), .db_addr(dba), .d_boot(), .d_boot_q(dbq),
    .x_req, .x_we, .x_addr, .x_be, .x_wdata(x_wd), .x_stores(x_st), .x_burst(x_bu), .x_done, .x_rdata(x_rd), .o_req, .o_done, .o_addr(o_addr[17:4]), .inv, .inv_addr(inv_a),
    .f_req, .f_we, .f_addr, .f_be(), .f_wdata(), .f_ack, .f_rdata(32'd0), .wr_mon(1'b0), .wr_addr(32'd0));
  logic fr_req, fr_pre, fr_we, fr_bu, fr_done, fr_last; logic [17:2] fr_addr; logic [3:0] fr_be; logic [31:0] fr_wd;
  nds_fr_arb #(.HS(1), .SNP(SB != 0)) u_arb (.clk, .rst, .l_req(1'b0), .l_addr('0), .l_wdata('0), .l_done(),
    .a_req(x_req), .a_we(x_we), .a_addr(x_addr), .a_be(x_be), .a_wdata(x_wd), .a_stores(x_st), .a_burst(x_bu), .a_done(x_done),
    .f_req(o_req), .f_we(1'b0), .f_addr(o_addr), .f_be(4'hF), .f_wdata('0), .f_done(o_done), .inv, .inv_addr(inv_a),
    .fr_req, .fr_pre, .fr_we, .fr_addr, .fr_be, .fr_wdata(fr_wd), .fr_done, .fr_last, .fr_burst(fr_bu));
  logic [16:0] sa; wire [15:0] dq; logic oe_n, we_n, ub_n, lb_n;
  nds_sram #(.AFREE(1), .HNQ(1)) u_sram (.clk, .rst, .req(fr_req), .pre(fr_pre), .burst(fr_bu), .we(fr_we), .addr(fr_addr), .be(fr_be), .wdata(fr_wd),
    .done(fr_done), .last(fr_last), .rdata(x_rd), .sram_a(sa), .sram_dq(dq), .sram_oe_n(oe_n), .sram_we_n(we_n), .sram_ub_n(ub_n), .sram_lb_n(lb_n));
  logic [15:0] chip [0:131071]; logic we_q = 1;
  initial for (int i = 0; i < 131072; i++) chip[i] = 16'(i * 7);
  assign dq = !oe_n ? chip[sa] : 16'bz;
  always @(posedge clk) begin we_q <= we_n; if (!we_q && we_n) begin if (!lb_n) chip[sa][7:0] = dq[7:0]; if (!ub_n) chip[sa][15:8] = dq[15:8]; end end
  // every accepted store in a plain memory, against the chip's at the end
  logic [31:0] ref_m [0:16383]; int bad = 0;
  initial for (int i = 0; i < 16384; i++) ref_m[i] = {16'((2 * i + 1) * 7), 16'((2 * i) * 7)};
  logic dq1 = 0, dw1; logic [31:0] da1, dd1; logic [3:0] db1;
  always_ff @(posedge clk) begin
    dq1 <= d_req; dw1 <= d_we; da1 <= d_addr; dd1 <= d_wdata; db1 <= d_be;
    if (!rst && dq1 && dw1 && d_ok && da1[31:16] == 16'h0380) for (int b = 0; b < 4; b++) if (db1[b]) ref_m[da1[15:2]][b*8 +: 8] <= dd1[b*8 +: 8];
  end
  longint t [0:63]; int mk = 0; logic f_q = 0;
  always_ff @(posedge clk) begin
    n <= n + 1; if (n == 20) rst <= 1'b0;
    f_q <= f_req && f_we;
    if (f_req && f_we && !f_q) begin t[mk] = n; mk++; end
    if (mk == NK * 4 && n > t[mk-1] + 2000) begin
      for (int k = 0; k < NK; k++) begin
        real c; c = real'((t[4*k+3] - t[4*k+2]) - (t[4*k+1] - t[4*k])) / 2.0 / (12.0 * 64.0);
        $display("%-22s %6.2f cycles%s", nm(k), c, ds(k) != 0.0 ? $sformatf("   DS %5.2f   %4.2f", ds(k), c / ds(k)) : "");
      end
      for (int i = 0; i < 16384; i++) if ({chip[2*i+1], chip[2*i]} !== ref_m[i]) begin bad++; if (bad < 5) $display("word %h: chip %h, stored %h", i, {chip[2*i+1], chip[2*i]}, ref_m[i]); end
      if (others != 0) $display("others: %0d reads, mean wait %0.1f, longest %0d clocks", o_n, real'(o_sum) / real'(o_n), o_max);
      $display("SB %0d: memory %s", SB, bad == 0 ? "right" : "WRONG"); $finish;
    end
    if (n > 2000000) $fatal(1, "no end (mark %0d)", mk);
  end
endmodule
