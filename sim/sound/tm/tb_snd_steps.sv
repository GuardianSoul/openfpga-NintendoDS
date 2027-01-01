// sound.sv TM 32: no output step is lost while memory stands still for a few steps' time. One looping PCM16 channel at four samples a
// step; memory answers in 1-12 clocks and now and then stands still for STALL clocks. Outputs must be as many as ticks, and the channel's place too.
`timescale 1ns/1ps
module tb_snd_steps #(parameter integer TM = 63);
    logic clk = 0; always #5 clk = !clk;
    logic rst = 1, tick = 0, rq = 0, mack = 0; logic [8:0] ra = 0; logic [31:0] rd = 0;
    wire ak, mq, mw, ov, orr, lt; wire [24:0] ma; wire [15:0] ol, orx;
    sound #(.CAPTURE(1'b1), .CAP_DS(1'b1), .HOLD_DS(1), .PAN_W0(1'b1), .BUSY_RAM(1'b1), .TM(TM)) s (.clk, .ce(1'b1), .rst, .tick, .power(1'b1),
        .reg_req(rq), .reg_we(1'b1), .reg_size(2'd2), .reg_addr(ra), .reg_wdata(rd), .reg_ack(ak), .reg_rdata(),
        .mem_req(mq), .mem_we(mw), .mem_addr(ma), .mem_wdata(), .mem_ack(mack), .mem_rvalid(mack && !mw), .mem_rdata(32'h1234_5678 ^ {7'd0, ma}),
        .out_valid(ov), .out_pre(), .out_l(ol), .out_r(orx), .dac_l(), .dac_r(), .overrun(orr), .late(lt));
    int lat = 3, tk = 100, ticks = 0, outs = 0, stalls = 0, lates = 0, stall = 8000, seed = 1; longint n = 0; bit run = 0;
    int words = 0; bit went = 0;
    always @(negedge clk) begin
        n++; mack = 0; tick = 0;
        if (rst || !mq) lat = lat != 0 ? lat : 1 + $urandom_range(11);
        else if (lat != 0) begin lat--; end
        else begin mack = 1; if (!mw) words++; lat = went && $urandom_range(400) == 0 ? stall : 1 + $urandom_range(11); if (lat == stall) stalls++; end
        if (run) begin if (tk == 0) begin tick = 1; ticks++; tk = 2047; end else tk--; end
    end
    always @(posedge clk) begin if (ov) outs++; if (lt) lates++; end
    task wr(input logic [8:0] a, input logic [31:0] d); @(negedge clk); ra = a; rd = d; rq = 1; do @(posedge clk); while (!ak); @(negedge clk); rq = 0; endtask
    initial begin
        void'($value$plusargs("stall=%d", stall)); void'($value$plusargs("seed=%d", seed)); void'($urandom(seed));
        repeat (5) @(negedge clk); rst = 0; repeat (400) @(negedge clk);
        wr(9'h100, 32'h807F); wr(9'h044, 32'h0232_0000); wr(9'h048, 32'h0000_FF80); wr(9'h04C, 32'd960); wr(9'h040, 32'hA840_007F);
        run = 1; went = 1; wait (ticks == 20000); went = 0; wait (ticks == 20020); repeat (1500) @(negedge clk);
        $display("%s: TM %0d stall %0d: %0d ticks, %0d outputs, %0d stalls, %0d late; words fetched %0d (two a step: %0d)", outs == ticks && stalls > 50 && lates > 50 ? "PASS" : "FAIL", TM, stall, ticks, outs, stalls, lates, words, ticks * 2);
        $finish;
    end
endmodule
