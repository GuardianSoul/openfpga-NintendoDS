module tb;
  reg clk = 0; always #5 clk = ~clk;
  reg we; reg [5:0] wa, ra; reg [22:0] wd; reg as;
  wire [22:0] q1, q2;
  gpu2d_ram_as   #(.W(23), .AW(6)) m (.clk, .we, .waddr(wa), .wdata(wd), .astall(as), .raddr(ra), .rdata(q1));
  gpu2d_ram_as_q #(.W(23), .AW(6)) r (.clk, .we, .waddr(wa), .wdata(wd), .astall(as), .raddr(ra), .rdata(q2));
  reg bwe; reg [3:0] be; reg [8:0] bwa, bra; reg [31:0] bwd; wire [31:0] b1, b2;
  gpu2d_ram_be_as   #(.AW(9)) bm (.clk, .we(bwe), .be, .waddr(bwa), .wdata(bwd), .astall(as), .raddr(bra), .rdata(b1));
  gpu2d_ram_be_as_q #(.AW(9)) br (.clk, .we(bwe), .be, .waddr(bwa), .wdata(bwd), .astall(as), .raddr(bra), .rdata(b2));
  reg [3:0] twe; wire [31:0] t1, t2, ta1, ta2;
  nds_tdp_ram   #(.AW(9), .MIXED("OLD_DATA")) tm (.clk, .a_addr(bwa), .a_we(twe), .a_d(bwd), .a_q(ta1), .b_addr(bra), .b_astall(as), .b_we(4'd0), .b_d(32'd0), .b_q(t1));
  nds_tdp_ram_q #(.AW(9), .MIXED("OLD_DATA")) tr (.clk, .a_addr(bwa), .a_we(twe), .a_d(bwd), .a_q(ta2), .b_addr(bra), .b_astall(as), .b_we(4'd0), .b_d(32'd0), .b_q(t2));
  integer i, bad = 0, run = 0, cmp = 0, inw = 0; reg [5:0] hold6; reg [8:0] hold9;
  initial begin
    we = 0; bwe = 0; twe = 0; as = 0; wa = 0; ra = 0; wd = 0; be = 0; bwa = 0; bra = 0; bwd = 0;
    // fill everything first (the RAMs power up differently: model X vs block 0)
    for (i = 0; i < 512; i = i + 1) begin @(negedge clk); we = 1; wa = i; wd = $random; bwe = 1; be = 4'hF; twe = 4'hF; bwa = i; bwd = $random; end
    @(negedge clk); we = 0; bwe = 0; twe = 0;
    repeat (3) @(negedge clk);
    for (i = 0; i < 200000; i = i + 1) begin
      @(negedge clk);
      if (i > 2) begin
        cmp = cmp + 1;
        if (q1 !== q2 || b1 !== b2 || t1 !== t2) begin bad = bad + 1; if (bad < 5) $display("DIFF at %0d: %h/%h %h/%h %h/%h", i, q1, q2, b1, b2, t1, t2); end
      end
      if (run == 0) begin as = ($random & 7) == 0; run = as ? 1 + ($random & 15) : 0; end else begin run = run - 1; if (run == 0) as = 0; end
      ra = $random; bra = $random;
      we = ($random & 3) == 0; wd = $random; bwe = ($random & 3) == 0; be = $random; twe = (($random & 3) == 0) ? $random : 0; bwd = $random;
      // aim writes at the held/requested address often
      if ($random & 1) begin wa = as ? m.ra_h : ra; bwa = as ? bm.ra_h : bra; if (as) inw = inw + 1; end else begin wa = $random; bwa = $random; end
    end
    $display("%s: %0d compares, %0d differ, %0d writes aimed at a held address", bad ? "FAIL" : "PASS", cmp, bad, inw);
    $finish;
  end
endmodule
