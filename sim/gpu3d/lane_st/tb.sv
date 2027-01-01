// gpu3d_lane_st: the synthesis branch (its cyclonev_mac with the settings it has) on a model of the block's documented function, against the
// simulation branch, clock for clock. The model: Cyclone V handbook, variable-precision DSP blocks, sum of two 18 x 18 with input registers on
// their own clock enables, one output register, and the load constant (accumulate low, loadconst high: 2^load_const_value added)
module cyclonev_mac #(
    parameter operation_mode = "", parameter int ax_width = 1, ay_scan_in_width = 1, bx_width = 1, by_width = 1, result_a_width = 1,
    parameter signed_max = "false", signed_may = "false", signed_mbx = "false", signed_mby = "false",
    parameter ax_clock = "none", bx_clock = "none", ay_scan_in_clock = "none", by_clock = "none", output_clock = "none",
    parameter accumulate_clock = "none", negate_clock = "none", sub_clock = "none", load_const_clock = "none", parameter logic [5:0] load_const_value = 0
) (input [2:0] clk, ena, input [1:0] aclr, input [ax_width-1:0] ax, input [ay_scan_in_width-1:0] ay, input [bx_width-1:0] bx, input [by_width-1:0] by,
   input accumulate, negate, sub, loadconst, output logic [result_a_width-1:0] resulta);
    logic signed [19:0] a, b, c, d;
    function automatic logic signed [19:0] ex(input logic [18:0] v, input int w, input bit sg); return $signed({{(20-19){1'b0}}, v}) - ((sg && v[w-1]) ? 20'sd1 <<< w : 20'sd0); endfunction
    wire signed [63:0] p = 64'(a) * 64'(b) + 64'(c) * 64'(d) + ((loadconst && !accumulate) ? 64'sd1 <<< load_const_value : 64'sd0);
    initial if (operation_mode != "m18x18_sumof2" || ax_clock != "0" || bx_clock != "0" || ay_scan_in_clock != "1" || by_clock != "1" || output_clock != "1" || ax_width > 18 || ay_scan_in_width > 19) $fatal(1, "tb: a setting the model does not have");
    always_ff @(posedge clk[0]) if (ena[0]) begin a <= ex(19'(ax), ax_width, signed_max == "true"); c <= ex(19'(bx), bx_width, signed_mbx == "true"); end
    always_ff @(posedge clk[1]) if (ena[1]) begin b <= ex(19'(ay), ay_scan_in_width, signed_may == "true"); d <= ex(19'(by), by_width, signed_mby == "true"); resulta <= p; end
endmodule
module tb;
    logic clk = 0; always #1 clk = !clk;
    logic ea = 0, en = 0, rnd = 0; logic signed [16:0] l = 0, r = 0; logic [17:0] lw = 0, rw = 0; wire [15:0] q0, q1;
    lane_syn u0 (.*, .q(q0)); lane_sim u1 (.*, .q(q1));
    int bad = 0, n = 0, hit = 0;
    always @(posedge clk) begin
        n++; if (n > 8 && q0 !== q1) bad++;
        if (rnd && en && q1 != 16'(u1.s >>> 17)) hit++;
        ea <= n < 6 || $urandom_range(3) == 0; en <= n < 6 || $urandom_range(3) != 0; rnd <= $urandom_range(1);
        l <= $urandom_range(7) == 0 ? -17'sd65536 : 17'($urandom); r <= $urandom_range(7) == 0 ? 17'sd65535 : 17'($urandom);
        begin automatic logic [17:0] w = $urandom_range(9) == 0 ? 18'h20000 : $urandom_range(3) == 0 ? {9'($urandom_range(256)), 9'd0} : 18'($urandom_range(131072)); rw <= w; lw <= 18'h20000 - w; end
        if (n == 2000000) begin $display("lane_st: %0d clocks, %0d differ", n, bad); $finish; end
    end
endmodule
