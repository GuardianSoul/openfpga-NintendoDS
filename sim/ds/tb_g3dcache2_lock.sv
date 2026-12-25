// nds_g3d_cache2 against its version at a git ref (nds_g3d_cache2_ref with its own tag store and RAMs: g3dcache2_lock.sh)
// at the same parameters: the same requests, flushes and block port, every output compared on every clock.
//   +cycles=N +seed=S +flush=N (one flush in N clocks)
module tb_g3dcache2_lock;
    parameter int AW = 19, LW = 10, WAYS = 3, NF = 2, QL = 4;
    parameter bit SCAN = 1, PUMP = 1, QFE = 0;
    logic clk = 0, clk2 = 0;
    always begin #2.5 clk2 = 0; #2.5 clk2 = 1; clk = !clk; end
    logic rst = 1, flush = 0, req = 0, b_ack = 0, b_rvalid = 0;
    logic [AW-1:0] addr = '0;
    logic [63:0] b_rdata = '0;
    logic va, vb, qa, qb; logic [15:0] da, db; logic [13:0] ka, kb; logic [1:0] wb;
    nds_g3d_cache2_ref #(.AW(AW), .LW(LW), .WAYS(WAYS), .NF(NF), .QL(QL), .SCAN(SCAN), .PUMP(PUMP), .QFE(QFE), .TAG_TDP(WAYS == 2)) u_ref (.clk, .clk2, .rst, .flush, .req, .addr,
        .valid(va), .data(da), .b_req(qa), .b_blk(ka), .b_ack, .b_rvalid, .b_rdata, .pf_v(1'b0), .pf_a('0));
    nds_g3d_cache2 #(.AW(AW), .LW(LW), .WAYS(WAYS), .NF(NF), .QL(QL), .SCAN(SCAN), .PUMP(PUMP), .QFE(QFE), .TAG_TDP(WAYS == 2)) u_new (.clk, .clk2, .rst, .flush, .req, .addr,
        .valid(vb), .data(db), .b_req(qb), .b_blk(kb), .b_word(wb), .b_ack, .b_rvalid, .b_rdata, .pf_v(1'b0), .pf_a('0));
    int seed = 1, cycles = 400000, flush_1in = 3000, diff = 0, nans = 0, nblk = 0, infl = 0, run = 0, beat = 0;
    logic [AW-1:0] hot = '0, step = 2;
    logic [13:0] bq [$]; int bt [$]; int cyc = 0;
    initial begin
        void'($value$plusargs("seed=%d", seed)); void'($value$plusargs("cycles=%d", cycles)); void'($value$plusargs("flush=%d", flush_1in));
        void'($urandom(seed));
        repeat (5) @(negedge clk);
        rst = 0;
        for (cyc = 0; cyc < cycles; cyc++) begin
            @(negedge clk);
            // compared before the clock's new inputs, settled
            if ({va, qa} !== {vb, qb} || (va && da !== db) || (qa && ka !== kb) || wb !== 2'd0) begin
                diff++; if (diff < 5) $display("DIFF at %0d: valid %b/%b data %h/%h b_req %b/%b blk %h/%h word %0d", cyc, va, vb, da, db, qa, qb, ka, kb, wb);
            end
            if (va) begin nans++; infl--; end
            // texel walks: spans of steps, then a jump inside a 48 KiB area that moves
            if (run == 0) begin
                run = 4 + $urandom % 60; step = AW'(($urandom % 8 == 0 ? 512 : 1 + $urandom % 6) * 2);
                if ($urandom % 200 == 0) hot = AW'($urandom); addr = hot + AW'($urandom % 49152);
            end
            req = infl < (1 << QL) - 5 && $urandom % 5 != 0;
            if (req) begin addr = addr + step; run--; infl++; end
            flush = $urandom % flush_1in == 0;
            b_ack = 0; b_rvalid = 0;
            if (qa && bq.size() < NF && $urandom % 3 != 0) begin
                b_ack = 1; nblk++; bq.push_back(ka); bt.push_back(cyc + 8 + $urandom % 20);
            end else if (bq.size() != 0 && bt[0] <= cyc && $urandom % 4 != 0) begin
                b_rvalid = 1; b_rdata = {32'(bq[0]) * 32'h9E3779B1 + 32'(beat), 32'(bq[0]) * 32'h85EBCA77 ^ 32'(beat * 7)};
                if (beat == 3) begin beat = 0; void'(bq.pop_front()); void'(bt.pop_front()); end else beat++;
            end
        end
        $display("G3DC2LOCK AW %0d LW %0d ways %0d seed %0d: %0d clocks, %0d answers, %0d blocks, %0d differ", AW, LW, WAYS, seed, cycles, nans, nblk, diff);
        if (diff == 0 && nans > cycles / 20 && nblk > 500) $display("PASS"); else $display("FAIL");
        $finish;
    end
endmodule
