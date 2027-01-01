// nds_fabric's queue of kept register writes (SS_Q) with SQ_M10K (GL_CUT 32): its head comes from a memory block's registered read, not from an MLAB's. fx_addr, fx_be and
// fx_wdata read the head only while sq_on. Here the queue's counters and flags are as in the RTL (run.sh looks the lines up), everything else is free, and a word read at the
// edge it is written at is anything. ok: the head is the memory's word whenever sq_on, and the queue is neither empty then nor ever longer than 32
module prop (input logic clk, rst, sq_ev, sq_eq, sq_tv, fr_own, sd_fr, fx_done, input logic [1:0] word, any, output wire ok);
    logic        sq_on;
    logic [5:0]  sq_w, sq_r;
    wire         sq_e  = sq_w == sq_r, sq_f = (sq_w ^ sq_r) == 6'd32;
    wire         sq_mv = sq_tv && (sq_ev ? !sq_eq && !sq_f : sq_e && !sq_on);   // the last write goes to the queue
    logic [1:0]  sq_m [32];
    logic [1:0]  sq_mq;
    always_ff @(posedge clk) begin
        if (sq_mv) sq_m[sq_w[4:0]] <= word;
`ifdef MUT
        if (!sq_on) sq_mq <= sq_m[sq_r[4:0] + 5'd1];
`else
        sq_mq <= sq_mv && sq_w[4:0] == sq_r[4:0] ? any : sq_m[sq_r[4:0]];       // (a block read while the same word is written: anything)
`endif
    end
    always_ff @(posedge clk)
        if (rst) begin sq_on <= 1'b0; sq_w <= 6'd0; sq_r <= 6'd0; end
        else begin
            if (sq_mv) sq_w <= sq_w + 6'd1;
            if (sq_on) begin if (fx_done) begin sq_on <= 1'b0; sq_r <= sq_r + 6'd1; end end
`ifdef MUT2
            else if ((!sq_e || sq_mv) && !fr_own && !sd_fr) sq_on <= 1'b1;
`else
            else if (!sq_e && !fr_own && !sd_fr) sq_on <= 1'b1;
`endif
        end
    wire bad_head  = sq_on && sq_mq != sq_m[sq_r[4:0]];
    wire bad_empty = sq_on && sq_e;
    wire bad_len   = (sq_w - sq_r) > 6'd32;
    wire bad = bad_head || bad_empty || bad_len;
    assign ok = !bad;
endmodule
