// sys_math (o) and sys_math1 (n) under the same writes and reads: every clock the control words, and the result words read the clock before
module math1_pair #(parameter bit SQD = 0, parameter bit DVD = 0, parameter bit RM1 = 0, parameter bit NP1 = 0, parameter bit DN1 = 0) (
    input  logic        clk, rst, we, re, ph,
    input  logic [3:0]  be, wa, ra,
    input  logic [31:0] wdata,
    output logic [31:0] o_rd, n_rd, o_res, n_res,
    output logic        o_busy, o_sbusy, n_one, n_fix
);
    logic late;
`ifdef OLD1        // (math1.sh OLD=ref: that version's sys_math1 beside this one's)
    old_math1 #(.SQD(SQD)) o (.clk, .rst, .we, .be, .wa, .wdata, .ra, .re, .rdata(o_rd), .res_q(o_res));
`elsif OLD0        // (that version's sys_math beside this one's sys_math1)
    old_math  #(.SQD(SQD)) o (.clk, .clk2(1'b0), .rst, .tick(1'b0), .we, .be, .wa, .wdata, .ra, .rdata(o_rd), .res_q(o_res), .late);
`else
    sys_math  #(.SQD(SQD), .DVD(DVD)) o (.clk, .clk2(1'b0), .rst, .ph, .tick(1'b0), .we, .be, .wa, .wdata, .ra, .rdata(o_rd), .res_q(o_res), .late);
`endif
    sys_math1 #(.SQD(SQD), .DVD(DVD), .RM1(RM1), .NP1(NP1), .DN1(DN1)) n (.clk, .rst, .ph, .we, .be, .wa, .wdata, .ra, .re, .rdata(n_rd), .res_q(n_res));
    assign o_busy = o.divcnt[15]; assign o_sbusy = o.sqrtcnt[15]; assign n_one = n.one; assign n_fix = n.dst == n.D_ONE;
endmodule
