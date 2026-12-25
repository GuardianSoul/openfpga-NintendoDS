// sys_math (o) and sys_math1 (n) under the same writes and reads: every clock the control words, and the result words read the clock before
module math1_pair (
    input  logic        clk, rst, we, re,
    input  logic [3:0]  be, wa, ra,
    input  logic [31:0] wdata,
    output logic [31:0] o_rd, n_rd, o_res, n_res,
    output logic        o_busy, o_sbusy, n_one, n_fix
);
    logic late;
    sys_math  o (.clk, .clk2(1'b0), .rst, .tick(1'b0), .we, .be, .wa, .wdata, .ra, .rdata(o_rd), .res_q(o_res), .late);
    sys_math1 n (.clk, .rst, .we, .be, .wa, .wdata, .ra, .re, .rdata(n_rd), .res_q(n_res));
    assign o_busy = o.divcnt[15]; assign o_sbusy = o.sqrtcnt[15]; assign n_one = n.one; assign n_fix = n.dst == n.D_ONE;
endmodule
