// nds_l3d_xscroll's register, as ss.sv
module mc(input clk, input rst, input go2, input h, input rend_en, input go, input [7:0] raddr, input [31:0] l3d_rdata,
          input [23:2] addr, input [31:0] wdata, input [3:0] be, input we, input cpu, output [39:0] a, output [39:0] b);
    reg [59:0] q; wire [59:0] n = {addr, wdata, be, we, cpu}; reg v = 0;
    always @(posedge clk) begin q <= n; v <= 1; end
    always @* if (!v) assume (!go2);
`ifndef NOSTABLE
    always @* if (go2) assume (q == n);
`endif
    wire ha = h ^ ^(n & 60'h9E3779B97F4A7C1), hb = h ^ ^(q & 60'h9E3779B97F4A7C1);
`ifdef NOGO2
    wire ra = ha, rb = hb;
`else
    wire ra = go2 && ha, rb = go2 && hb;
`endif
    nds_l3d_xscroll #(.LN(1)) ua(.clk, .rst, .rend_en, .go, .io_req(ra), .io_cpu(n[0]), .io_we(n[1]), .io_be(n[5:2]), .io_addr(n[59:38]), .io_wdata(n[37:6]),
        .raddr, .l3d_raddr(a[7:0]), .rdata(a[39:8]), .l3d_rdata);
    nds_l3d_xscroll #(.LN(1)) ub(.clk, .rst, .rend_en, .go, .io_req(rb), .io_cpu(q[0]), .io_we(q[1]), .io_be(q[5:2]), .io_addr(q[59:38]), .io_wdata(q[37:6]),
        .raddr, .l3d_raddr(b[7:0]), .rdata(b[39:8]), .l3d_rdata);
    always @* assert (a == b);
    always @* assert (ua.xpos == ub.xpos);
    always @* assert (ua.xl == ub.xl);
    always @* assert (ua.in_q == ub.in_q);
endmodule
