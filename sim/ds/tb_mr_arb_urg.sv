// plan-next §24 B: nds_mr_arb with b_urg. Two random clients (a: the fabric, with 8-word block reads; b: the store,
// word writes and 4-word reads) and a memory with random acknowledge delays. Checks: every client's accesses reach the
// memory intact and in its own order, each read's words return to its client; with b_urg held, neither client waits
// more than one turn of the other while it requests (b is never passed twice in a row, a is never passed twice).
// +urg=0 never urgent, 1 random, 2 always; +heavy=1 the fabric requests back to back (as the GX DMA does). Prints PASS or FAIL.
module tb_mr_arb_urg;
    logic clk = 0, rst = 1;
    always #5 clk = ~clk;
    logic a_req = 0, a_we = 0, a_n8 = 0, b_req = 0, b_we = 0, b_urg = 0;
    logic [21:2] a_addr = 0; logic [22:2] b_addr = 0;
    logic [31:0] a_wdata = 0, b_wdata = 0;
    logic a_ack, a_rvalid, a_wnext, b_ack, b_rvalid;
    logic mr_req, mr_we, mr_n8, mr_ack = 0, mr_rvalid = 0, mr_wnext = 0;
    logic [22:2] mr_addr; logic [3:0] mr_be; logic [31:0] mr_wdata;
    wire own_next_b;
    nds_mr_arb dut (.clk, .rst, .a_req, .a_we, .a_addr, .a_be(4'hF), .a_wdata, .a_ack, .a_rvalid, .a_n8, .a_wnext,
        .b_req, .b_we, .b_addr, .b_wdata, .b_urg, .b_ack, .b_rvalid,
        .mr_req, .mr_we, .mr_addr, .mr_be, .mr_wdata, .mr_ack, .mr_rvalid, .mr_n8, .mr_wnext);
    // the grant the arbiter takes this clock from O_NONE (b wins), from its own next state
    assign own_next_b = b_req && !(a_req && !(b_req && dut.last_a && (!b_we || b_urg)));
    int heavy = 0, urg = 1, seed = 1, errors = 0, na = 0, nb = 0, nc = 0, aw = 0, bw = 0, maxw = 0;
    int wait_m = 0, beats = 0;
    // memory: ack after 1-6 clocks; a read then returns 4 (or 8 with mr_n8) words
    always @(posedge clk) begin
        mr_ack <= 0; mr_rvalid <= 0;
        if (beats > 0) begin mr_rvalid <= 1; beats <= beats - 1; end
        else if (mr_req && !mr_ack) begin
            if (wait_m == 0) wait_m <= 1 + $urandom_range(0, 5);
            else if (wait_m == 1) begin wait_m <= 0; mr_ack <= 1; if (!mr_we) beats <= mr_n8 ? 8 : 4; end
            else wait_m <= wait_m - 1;
        end
    end
    // the clients: a new request after each one completes (write: ack; read: its last word)
    int a_left = 0, b_left = 0; logic a_rd = 0, b_rd = 0;
    always @(posedge clk) if (!rst) begin
        if (urg == 1 && $urandom_range(0, 7) == 0) b_urg <= !b_urg; else if (urg == 2) b_urg <= 1;
        // a
        if (a_req && a_ack) begin
            if (mr_we !== a_we || mr_addr !== {1'b0, a_addr} || a_we && mr_wdata !== a_wdata) begin errors++; $display("a mismatch"); end
            na++; a_req <= 0; if (!a_we) begin a_rd <= 1; a_left <= a_n8 ? 8 : 4; end
            else if (heavy) begin a_req <= 1; a_we <= 1; a_n8 <= 0; a_addr <= $urandom; a_wdata <= $urandom; end   // back to back (the GX DMA)
        end else if (a_rd) begin if (a_rvalid) begin a_left <= a_left - 1; if (a_left == 1) begin a_rd <= 0;
            if (heavy) begin a_req <= 1; a_we <= $urandom_range(0, 1); a_n8 <= 0; a_addr <= $urandom; a_wdata <= $urandom; end end end end
        else if (!a_req && $urandom_range(0, 2) != 0) begin
            a_req <= 1; a_we <= $urandom_range(0, 1); a_n8 <= $urandom_range(0, 3) == 0; a_addr <= $urandom; a_wdata <= $urandom;
        end
        if (a_req && a_n8 && a_we) a_n8 <= 0;   // (block writes are not issued)
        // b
        if (b_req && b_ack) begin
            if (mr_we !== b_we || mr_addr !== b_addr || b_we && mr_wdata !== b_wdata) begin errors++; $display("b mismatch"); end
            nb++; b_req <= 0; if (!b_we) begin b_rd <= 1; b_left <= 4; end
        end else if (b_rd) begin if (b_rvalid) begin b_left <= b_left - 1; if (b_left == 1) b_rd <= 0; end end
        else if (!b_req && $urandom_range(0, 2) != 0) begin
            b_req <= 1; b_we <= $urandom_range(0, 3) != 0; b_addr <= $urandom; b_wdata <= $urandom;
        end
        if (a_rvalid && b_rvalid) begin errors++; $display("both rvalid"); end
        if (a_rvalid && !a_rd || b_rvalid && !b_rd) begin errors++; $display("rvalid to a client not reading"); end
        // fairness while urgent: a side that requests waits through at most one grant to the other
        if (dut.own == 2'd0 && (a_req || b_req)) begin
            if (own_next_b) begin bw = 0; if (a_req) aw++; end else begin aw = 0; if (b_req) bw++; end
            if (b_urg) begin nc++; if (aw > maxw) maxw = aw; if (bw > maxw) maxw = bw; end
        end
    end
    initial begin
        void'($value$plusargs("urg=%d", urg)); void'($value$plusargs("heavy=%d", heavy)); void'($value$plusargs("seed=%d", seed)); void'($urandom(seed));
        repeat (3) @(posedge clk); rst = 0;
        repeat (200000) @(posedge clk);
        $display("%s urg %0d seed %0d: a %0d b %0d accesses, %0d urgent grants, longest wait %0d grants, errors %0d",
                 errors == 0 && na > 1000 && nb > 1000 && (urg != 2 || nc > 1000 && maxw <= 1) ? "PASS" : "FAIL", urg, seed, na, nb, nc, maxw, errors);
        $finish;
    end
endmodule
