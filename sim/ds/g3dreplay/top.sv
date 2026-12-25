// The texture and palette caches (nds_g3d_cache2) for g3dreplay: a recorded texel stream through the real RTL
module g3dreplay_top #(
    parameter int TLW = 11, parameter int TWAYS = 3, parameter int PLW = 9, parameter int NF = 4, parameter int PNF = 2, parameter int QL = 6, parameter int PQL = QL,
    parameter bit SKEEP = 0
) (
    input  logic clk, clk2, rst, flush,
    input  logic t_req, input logic [18:0] t_addr, output logic t_valid, output logic [15:0] t_data,
    input  logic p_req, input logic [16:0] p_addr, output logic p_valid, output logic [15:0] p_data,
    output logic [1:0] b_req, output logic [13:0] b_blk0, b_blk1, output logic [1:0] b_word0, b_word1,
    input  logic [1:0] b_ack, b_rvalid, input logic [63:0] b_rdata
);
    nds_g3d_cache2 #(.QFE(1), .AW(19), .LW(TLW), .HB(1), .QL(QL), .NF(NF), .PUMP(1), .WAYS(TWAYS), .NRU(1), .SKEEP(SKEEP)) u_tc (.clk, .clk2, .rst, .flush, .pf_v(1'b0), .pf_a('0),
        .req(t_req), .addr(t_addr), .valid(t_valid), .data(t_data),
        .b_req(b_req[0]), .b_blk(b_blk0), .b_word(b_word0), .b_ack(b_ack[0]), .b_rvalid(b_rvalid[0]), .b_rdata);
    nds_g3d_cache2 #(.QFE(1), .AW(17), .LW(PLW), .HB(1), .QL(PQL), .NF(PNF), .PUMP(1), .SKEEP(SKEEP)) u_pc (.clk, .clk2, .rst, .flush, .pf_v(1'b0), .pf_a('0),
        .req(p_req), .addr(p_addr), .valid(p_valid), .data(p_data),
        .b_req(b_req[1]), .b_blk(b_blk1), .b_word(b_word1), .b_ack(b_ack[1]), .b_rvalid(b_rvalid[1]), .b_rdata);
endmodule
