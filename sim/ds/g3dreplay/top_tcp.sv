// The cache pair that looks a request up once (nds_g3d_tcp) for g3dreplay (run.sh TCP=1)
module g3dreplay_top #(
    parameter int TQL = 5, parameter int PQL = 5, parameter bit PF = 1'b0
) (
    input  logic clk, clk2, rst, flush,
    input  logic t_req, input logic [18:0] t_addr, output logic t_valid, output logic [15:0] t_data,
    input  logic p_req, input logic [16:0] p_addr, output logic p_valid, output logic [15:0] p_data,
    output logic [1:0] b_req, output logic [13:0] b_blk0, b_blk1, output logic [1:0] b_word0, b_word1,
    input  logic [1:0] b_ack, b_rvalid, input logic [63:0] b_rdata
);
    logic        rq, pal;
    logic [14:0] blk;
    assign b_req = {rq && pal, rq && !pal};
    assign {b_blk0, b_blk1} = {2{blk[14:1]}};
    assign {b_word0, b_word1} = {2{blk[0], 1'b0}};
    nds_g3d_tcp #(.TQL(TQL), .PQL(PQL), .PF(PF)) u (.clk, .rst, .flush, .restart(1'b0), .hold(), .t_req, .t_addr, .t_valid, .t_data,
        .p_req, .p_addr, .p_valid, .p_data, .b_req(rq), .b_pal(pal), .b_blk(blk), .b_ack(|b_ack), .b_rvalid(|b_rvalid), .b_rdata);
endmodule
