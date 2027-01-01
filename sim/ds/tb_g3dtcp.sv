// nds_g3d_tcp (the texture and palette caches that look a request up once) on random requests, flushes and block latencies
// (sim/ds/g3dtcp.sh). VRAM's words change with every flush; a block holds what VRAM held when it was asked for. Checked:
// every request is answered in its order, with its own word, and never with one older than the last flush up to its own
// clock; at most four blocks are on the way; after a restart none is left once hold is over; no block is newly asked for in
// a clock after b_stop (+stop=N: one pause in N clocks, of up to 600).
//   +cycles=N +seed=S +flush=N (one flush in N clocks, 0 none) +pool=N (tags a set) +sets=N (sets used) +lat=N +gap=N +restart=N
module tb_g3dtcp;
    parameter int SB = 9, TQL = 5, PQL = 5;
    parameter bit PF = 1'b0, P2 = 1'b0, HX = 1'b0;
    logic clk = 0; always #5 clk = !clk;
    logic rst = 1, flush = 0, restart = 0, hold, b_req, b_pal, b_ack = 0, b_rvalid = 0;
    logic [14:0] b_blk;
    logic [63:0] b_rdata = 0;
    logic        req [2], valid [2];
    logic [18:0] addr [2];
    logic [15:0] data [2];
    logic        b_stop = 0, st_was = 0, rq_was = 0; int stop = 0, st_n = 0, st_w = 0;
    nds_g3d_tcp #(.SB(SB), .TQL(TQL), .PQL(PQL), .PF(PF), .P2(P2), .HX(HX)) u (.clk, .rst, .flush, .restart, .hold, .b_stop, .t_req(req[0]), .t_addr(addr[0]), .t_valid(valid[0]), .t_data(data[0]),
        .p_req(req[1]), .p_addr(addr[1][16:0]), .p_valid(valid[1]), .p_data(data[1]), .b_req, .b_pal, .b_blk, .b_ack, .b_rvalid, .b_rdata);
    // a word: 7 bits of its address's hash (one of them the top bit, which the data RAMs keep apart), 9 of the version
    function automatic logic [15:0] word(input bit k, input logic [17:0] a, input int ver);
        logic [31:0] x = {13'(k), a, 1'b1} * 32'h9E37_79B1; return {x[31:25], 9'(ver)};
    endfunction
    typedef struct { logic [17:0] a; int ver; } r_t;
    r_t q [2][$];
    typedef struct { bit k; logic [14:0] b; int ver; int at; } b_t;
    b_t f [$]; b_t fb;
    int cycles = 400000, seed = 1, fl = 2000, pool = 4, sets = 6, lat = 30, gap = 3, rs = 3000, nh = 0, cyc = 0, ver = 0, beat = 0, bad = 0, nr [2] = '{0, 0}, nb [2] = '{0, 0}, full [2] = '{0, 0}, nf = 0, run [2] = '{0, 0}, quiet = 0, hot = 0, off = 0;
    logic [18:0] base [2], ca [2]; bit was = 0;
    initial begin
        void'($value$plusargs("cycles=%d", cycles)); void'($value$plusargs("seed=%d", seed)); void'($value$plusargs("flush=%d", fl)); void'($value$plusargs("pool=%d", pool));
        void'($value$plusargs("sets=%d", sets)); void'($value$plusargs("lat=%d", lat)); void'($value$plusargs("gap=%d", gap)); void'($value$plusargs("restart=%d", rs)); void'($value$plusargs("stop=%d", stop));
        void'($urandom(seed)); req = '{0, 0}; addr = '{0, 0}; base[0] = 19'($urandom); base[1] = 19'($urandom); ca[0] = 0; ca[1] = 0;
        repeat (5) @(negedge clk); rst = 0;
        for (cyc = 0; cyc < cycles; cyc++) begin
            @(negedge clk);
            // the last clock's answers (registers: stable now)
            for (int k = 0; k < 2; k++) if (valid[k]) begin
                r_t r; int d;
                if (q[k].size() == 0) begin bad++; if (bad < 10) $display("%0d: cache %0d answers nobody", cyc, k); end
                else begin
                    r = q[k].pop_front(); nr[k]++; d = (int'(data[k][8:0]) - r.ver) & 511;
                    if (data[k][15:9] != 7'(word(k[0], r.a, 0) >> 9) || d > ver - r.ver) begin
                        bad++; if (bad < 10) $display("%0d: cache %0d word %05h: %04h, version %0d, now %0d", cyc, k, r.a, data[k], r.ver & 511, ver & 511); end
                    if (ver - r.ver > 500) begin bad++; if (bad < 10) $display("%0d: cache %0d word %05h waited for %0d flushes", cyc, k, r.a, ver - r.ver); end
                end
            end
            // (b_stop in the last clock: a request still up is the one that waited there)
            if (st_was && b_req && !rq_was) begin bad++; if (bad < 10) $display("%0d: a block is asked for in a pause", cyc); end
            if (st_was && !b_req && q[0].size() + q[1].size() != 0) st_w++;
            // (restart: no request from the next clock on until hold is over, and then none on the way)
            if (was && !hold && q[0].size() + q[1].size() != 0) begin bad++; if (bad < 10) $display("%0d: hold is over with %0d + %0d requests on the way", cyc, q[0].size(), q[1].size()); end
            was = hold; restart = !hold && rs != 0 && $urandom % rs == 0; nh += int'(restart);
            // this clock: a flush, requests (a run of texels, a jump to another block of a few sets, a pause)
            flush = fl != 0 && ($urandom % fl == 0 || (flush && $urandom % 3 == 0));
            if (flush) begin ver++; nf++; if ($urandom % (fl > (4 << SB) ? 2 : 32) == 0) quiet = (1 << SB) - 2 + $urandom % 6; end
            if (quiet != 0 && !flush) quiet--;
            if ($urandom % 512 == 0) off = $urandom % 4;                      // (1, 2: one cache's requests pause; the texture blocks go first)
            for (int k = 0; k < 2; k++) begin
`ifdef G3D_TCP_LIM_MUT
                automatic int lim = 1 << (k != 0 ? PQL : TQL);                  // (mutant: one request too many)
`else
                automatic int lim = (1 << (k != 0 ? PQL : TQL)) - 1;
`endif
                if (run[k] == 0) begin
                    run[k] = 1 + $urandom % 12; hot = $urandom % sets;
                    ca[k] = base[k] + 19'(($urandom % pool) << (SB + 4)) + 19'(hot << 4) + 19'(($urandom % 8) << 1);
                    if ($urandom % 8 == 0) ca[k][SB+3:4] = SB'(1) << (SB - 1);          // (the set the clearing ends with)
                end
                req[k] = q[k].size() < lim && quiet == 0 && !hold && off != k + 1 && $urandom % gap == 0;
                addr[k] = k != 0 ? {2'b00, ca[k][16:0]} : ca[k];
                if (q[k].size() == lim) full[k]++;
                if (req[k]) begin
                    r_t r; r.a = addr[k][18:1]; r.ver = ver; q[k].push_back(r); run[k]--;
                    ca[k] = ca[k] + ($urandom % 4 == 0 ? 19'd16 : 19'd2);
                end
            end
            // the block port
            if (st_n != 0) st_n--; else if (stop != 0 && $urandom % stop == 0) st_n = 1 + $urandom % 600;
            b_stop = st_n != 0;
            b_ack = 0; b_rvalid = 0; #1;
            if (b_req && $urandom % 3 != 0) begin
                b_ack = 1; fb.k = b_pal; fb.b = b_blk; fb.ver = ver; fb.at = cyc + 2 + $urandom % lat; f.push_back(fb); nb[b_pal]++;
                if (f.size() > 4) begin bad++; if (bad < 10) $display("%0d: %0d blocks on the way", cyc, f.size()); end
            end
            rq_was = b_req && !b_ack; st_was = b_stop;
            if (f.size() != 0 && f[0].at <= cyc && $urandom % 5 != 0) begin
                b_rvalid = 1;
                for (int i = 0; i < 4; i++) b_rdata[16*i +: 16] = word(f[0].k, {f[0].b, 1'(beat), 2'(i)}, f[0].ver);
                beat++; if (beat == 2) begin beat = 0; void'(f.pop_front()); end
            end
        end
        $display("g3dtcp SB %0d QL %0d/%0d seed %0d flush %0d: %0d + %0d requests, %0d + %0d blocks, %0d flushes, %0d restarts, %0d + %0d clocks at the limit, %0d wrong", SB, TQL, PQL, seed, fl, nr[0], nr[1], nb[0], nb[1], nf, nh, full[0], full[1], bad);
        if (stop != 0) begin $display("pauses: %0d clocks with a request waiting", st_w); if (st_w < cycles / 50) bad++; end
        if (bad == 0 && nr[0] > cycles / 40 && nr[1] > cycles / 40 && nb[0] > cycles / 500) $display("PASS"); else $display("FAIL");
        $finish;
    end
endmodule
