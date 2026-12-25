#!/bin/bash
# nds_rtc_fw through the DS's reset (core_top_ds PWR_RESTART): the clock's registers run on, so INT1 keeps its three bytes
# (status 2 bit 2) after it. The mutant forgets the bit, as until 2026-12-23
cd "$(dirname "$0")/../.."; export PATH=~/Git/openfpga-PlayStation/build/tools/oss-cad-suite/bin:$PATH; D=$(mktemp -d); trap 'rm -rf $D' EXIT
cat > $D/tb.sv <<'V'
module tb;
  reg clk = 0, rst = 1, req = 0; reg [7:0] d = 0; wire [31:0] q; reg [7:0] r [0:2]; integer i;
  always #5 clk = !clk;
  nds_rtc_fw u (.clk(clk), .rst(rst), .io_req(req), .io_we(1'b1), .io_be(4'd1), .io_wdata({24'd0, d}), .io_rdata(q), .fw_we(1'b0), .fw_d(16'd0), .fw_r());
  task w(input [7:0] v); begin @(negedge clk); d = v; req = 1; @(negedge clk); req = 0; repeat (6) @(negedge clk); end endtask
  task byt(input [7:0] v); integer b; for (b = 0; b < 8; b = b + 1) begin w(8'h74 | v[b]); w(8'h76 | v[b]); end endtask
  task rd(output [7:0] v); integer b; for (b = 0; b < 8; b = b + 1) begin w(8'h64); w(8'h66); v[b] = q[0]; end endtask
  task cs; begin w(8'h62); w(8'h66); end endtask
  initial begin
    repeat (4) @(negedge clk); rst = 0;
    cs; byt(8'h46); byt(8'h04);                                   // status 2 (6, reg 4 by its bits, write): bit 2
    cs; byt(8'h16); byt(8'h11); byt(8'h22); byt(8'h33);           // INT1: three bytes
    w(8'h62); @(negedge clk); rst = 1; repeat (4) @(negedge clk); rst = 0;
    cs; byt(8'h96); for (i = 0; i < 3; i = i + 1) rd(r[i]);
    w(8'h62);
    $display("INT1 after the reset: %h %h %h: %0s", r[0], r[1], r[2], {r[0], r[1], r[2]} == 24'h112233 ? "PASS" : "FAIL");
    $finish;
  end
endmodule
V
run() { iverilog -g2012 -o $D/t $D/tb.sv $1 && vvp $D/t | grep INT1; }
a=$(run rtl/ds/nds_rtc_fw.sv); echo "$a"
sed 's/        if (rst) begin/        if (rst) begin s2_2 <= 1'"'"'b0;/' rtl/ds/nds_rtc_fw.sv > $D/m.sv; cmp -s $D/m.sv rtl/ds/nds_rtc_fw.sv && { echo "no mutant"; exit 1; }
b=$(run $D/m.sv); echo "mutant (the bit reset): $b"
[[ $a == *PASS && $b == *FAIL ]] && echo "RTC RESET PASS" || { echo "RTC RESET FAIL"; exit 1; }
