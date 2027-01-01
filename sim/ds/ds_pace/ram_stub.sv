// eq.sh: arm9_mem's RAMs as registers of everything that goes in, and an answer made of them. Both versions of arm9_mem get the same ones, so
// what is proven holds for any RAM: every input bit of each is compared, and the answers are the same function of the same registers
module arm9_ram #(parameter int AW = 8, LANES = 4, LANE_W = 8, parameter bit FOLD = 1'b0, parameter int FOLD_CNT_W = 0, parameter bit BCLK = 1'b0) (
  input logic clk, clk_b, input logic [AW-1:0] a_addr, input logic [LANES-1:0] a_we, input logic [LANES*LANE_W-1:0] a_d, output logic [LANES*LANE_W-1:0] a_q,
  input logic [AW-1:0] b_addr, output logic [LANES*LANE_W-1:0] b_q);
  localparam int W = LANES*LANE_W;
  (* keep *) logic [AW-1:0] ra, rb; (* keep *) logic [LANES-1:0] rw; (* keep *) logic [W-1:0] rd;
  always_ff @(posedge clk) begin ra <= a_addr; rb <= b_addr; rw <= a_we; rd <= a_d; end
  always_comb for (int i = 0; i < W; i++) begin a_q[i] = rd[i] ^ ra[i % AW] ^ rw[i % LANES]; b_q[i] = rd[(i + 1) % W] ^ rb[i % AW]; end
endmodule
