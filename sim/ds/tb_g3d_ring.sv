// nds_g3d_ring unit test: a raster that finishes lines after random render
// times (gated by y_lim, 256 pixels a line, one a clock), a display that
// composes line d at 4,260-clock intervals (frames start at line 215; l3d_go
// then l3d_line a clock later, as nds_disp) and reads its 256 pixels through
// l3d_raddr, and an SDRAM that serves 32-byte block reads and writes after
// random latencies. A line the ring holds complete when its composition
// starts must read back as that frame's pixels; the others are late. Some
// frames are cut short (a restart).
//   +seed=S +frames=N +heavy=P (one line in P renders 3-8 lines long) +slow=C (render time scale)
//   +wack0=1: a write word is taken the clock it is offered (the core's write FIFO: rg_go is
//   combinational), random gaps; else a clock after
//   +wlag=W (a written word reaches the memory 1..W clocks later; rg_wdrained when none is on its way)
//   +busy=1: another client (the bottom screen) keeps words in the same write FIFO, so rg_wdrained is hardly ever set;
//   +busy=N: ... offering a word one clock in N (1: in 4). +wslow=N: a word leaves it one clock in N at most (writes as slow as the lines)
//   256 words at most, two leave it a clock at most. The FIFO's counts (rg_wfill, rg_wpcnt) see a pop 3 clocks late
//   +cut=N: the display starts a new frame in the middle of a line's read, about every N lines, and shows it 4 lines later (a read's blocks are then on the way: nds_g3d_ring drop)
//   -GRA=1: the ring asks one block ahead; the SDRAM takes a request while the last one's words are still due (two at most)
//   -GLLR=1: the raster's four line buffers (lb: the clear colour, then a
//   line's pixels drawn left to right over its render time) behind the ll_*
//   port (refused one clock in four, as the final pass takes it); a late line
//   the ring copied must read back as drawn so far: a prefix of the line's
//   pixels, the clear colour after it
//   -GNL=230: Fill Screen's 230 lines (l230), the first composed in line 244 of the frame before
module tb_g3d_ring #(parameter int NL = 192, parameter int YLAG = 0, parameter bit LLR = 0, parameter bit RPRI = 0, parameter bit NX2 = 0, parameter bit TR3 = 0, parameter bit WYLD = 0, parameter bit FENCE = 0, parameter bit NDQ = 0, parameter bit RA = 0, parameter bit FGI = 0, parameter bit RING3 = 0, parameter bit CS = 0, parameter int LEAD = 46, parameter int RH_AT = 0);
    localparam int LS = TR3 ? 3 : 4;      // the raster's line buffer slots (TR3: line mod 3)
    logic clk = 0;
    always #5 clk = !clk;
    logic rst = 1;
    wire  l230 = NL == 230;
    localparam int V0 = NL == 230 ? 244 : 0;    // the display line that composes line 0
    logic        frame_go = 0, l3d_go = 0, again = 0;
    logic [8:0]  lv_fin = 0;           // the lines finished, as nds_gpu3d counts them
    logic [7:0]  l3d_line = 0, l3d_raddr = 0;
    logic [22:0] l3d_rdata;
    logic [8:0]  y_lim;
    wire         l3d_next;
    logic        px_valid = 0;
    logic [7:0]  px_x = 0, px_y = 0;
    logic [22:0] px_color = 0;
    logic        rg_wreq, rg_wack, wack_r = 0, rg_rreq, rg_rack = 0, rg_rvalid = 0;
    logic [23:0] rg_waddr, rg_raddr;
    logic [31:0] rg_wdata, rg_rdata = 0;
    logic        rg_wdrained;
    logic [8:0]  rg_wfill, rg_wpcnt, wcnt = 0, pcnt = 0, pq1 = 0, pq2 = 0, pq3 = 0;
    int          wslow = 0, busy = 0, sinced = 0, maxd = 0;          // clocks since rg_wdrained, the most
    assign rg_wpcnt = pq3; assign rg_wfill = wcnt - pq3;
    logic        rg_hurry;              // (RH_AT 0 here: never set)
    logic        l3d_have;
    logic [3:0]  st_busy;
    logic        ll_rd, ll_ack;
    logic [1:0]  ll_slot;
    logic [7:0]  ll_x, fp_line = 8'd0;
    logic [8:0]  r_go = 9'd0;
    logic        fp_act = 1'b0;
    logic [22:0] ll_q = '0;
    localparam logic [22:0] CLR = 23'h2A5A5A;
    int fp_fin [NL];                      // the frame whose final pass finished each line
    initial foreach (fp_fin[i]) fp_fin[i] = -1;
    // a copy may only start for a line the final pass has not finished (its slot is cleared)
    logic est_lc_q = 0;
    always @(posedge clk) if (LLR) begin
        est_lc_q <= dut.est == 3'd6;
        if (dut.est == 3'd6 && !est_lc_q && fp_fin[dut.lc_y] == frame) begin
            errs++;
            if (errs < 10) $display("frame %0d: a copy of line %0d, which the final pass has finished", frame, dut.lc_y);
        end
    end
    logic [22:0] lb [4][256];
    logic        ll_rnd = 1'b0;
    always @(posedge clk) ll_rnd <= $urandom % 4 != 0;
    // the raster refuses the read while the final pass reads that slot (its lines f-1, f, f+1; it keeps
    // them while it holds on a full staging slot)
    wire   fp_on_slot = fp_act && (int'(ll_slot) == (int'(fp_line) + LS - 1) % LS || int'(ll_slot) == int'(fp_line) % LS || int'(ll_slot) == (int'(fp_line) + 1) % LS);
    assign ll_ack = ll_rd && ll_rnd && !fp_on_slot;
    always @(posedge clk) ll_q <= lb[ll_slot][ll_x];      // (the ring holds line l3d_line; nds_gpu3d shows the rear plane otherwise)
    // YLAG (-GYLAG=2): the producer is the final pass, YLAG lines behind the
    // line the store streams (y_lim gates y + YLAG, up to 191), and it holds
    // each pixel while its line's staging slot is still full (st_busy)
    always_ff @(posedge clk) if (rst) lv_fin <= 0; else if (px_valid && px_x == 8'hFF) lv_fin <= {1'b0, px_y} + 9'd1; else if (frame_go) lv_fin <= 0;
    nds_g3d_ring #(.YLAG(YLAG), .LLR(LLR), .RPRI(RPRI), .NX2(NX2), .TR3(TR3), .WYLD(WYLD), .FENCE(FENCE), .RING3(RING3), .COPY_SHARE(CS), .LEAD(LEAD), .RH_AT(RH_AT), .NDQ(NDQ), .RA(RA), .FGI(FGI)) dut (.*);
`ifdef RING_BASE
    // the ring before a change (its module renamed nds_g3d_ring_b) beside it, clock for clock (sim/ds/ring_eq.sh)
    logic [22:0] b_rd; logic [8:0] b_yl; logic b_hv, b_llr, b_wr, b_rr, b_hu; wire b_nx; logic [3:0] b_sb; logic [1:0] b_ls; logic [7:0] b_lx; logic [23:0] b_wa, b_ra; logic [31:0] b_wd;
    nds_g3d_ring_b #(.YLAG(YLAG), .LLR(LLR), .RPRI(RPRI), .NX2(NX2), .TR3(TR3), .WYLD(WYLD), .FENCE(FENCE), .RING3(RING3), .COPY_SHARE(CS), .LEAD(LEAD), .RH_AT(RH_AT), .NDQ(NDQ), .RA(RA), .FGI(FGI)) base (.*,
        .l3d_rdata(b_rd), .y_lim(b_yl), .l3d_have(b_hv), .l3d_next(b_nx), .st_busy(b_sb), .ll_rd(b_llr), .ll_slot(b_ls), .ll_x(b_lx), .rg_wreq(b_wr), .rg_waddr(b_wa), .rg_wdata(b_wd), .rg_rreq(b_rr), .rg_hurry(b_hu), .rg_raddr(b_ra));
    int eqn = 0, eqc = 0;
    always @(posedge clk) if (!rst) begin
        eqc++;
        if ({l3d_rdata, y_lim, l3d_have, l3d_next, st_busy, ll_rd, rg_wreq, rg_rreq, rg_hurry} !== {b_rd, b_yl, b_hv, b_nx, b_sb, b_llr, b_wr, b_rr, b_hu} || (ll_rd && {ll_slot, ll_x} !== {b_ls, b_lx}) ||
            (rg_wreq && {rg_waddr, rg_wdata} !== {b_wa, b_wd}) || (rg_rreq && rg_raddr !== b_ra)) eqn++;
    end
`endif
    // -GNDQ=1: the ring without it beside it, on the same inputs: every output the same on every clock (an address or word while it counts)
    generate if (NDQ) begin : g_ref
        logic r_wreq, r_rreq, r_hurry, r_have, r_llrd; logic [23:0] r_wa, r_ra; logic [31:0] r_wd; logic [22:0] r_q; logic [8:0] r_yl; logic [3:0] r_sb; logic [1:0] r_ls; logic [7:0] r_lx;
        nds_g3d_ring #(.YLAG(YLAG), .LLR(LLR), .RPRI(RPRI), .NX2(NX2), .TR3(TR3), .WYLD(WYLD), .FENCE(FENCE), .RING3(RING3), .COPY_SHARE(CS), .LEAD(LEAD), .RH_AT(RH_AT), .RA(RA), .FGI(FGI)) rf (.*,
            .rg_wreq(r_wreq), .rg_waddr(r_wa), .rg_wdata(r_wd), .rg_rreq(r_rreq), .rg_raddr(r_ra), .rg_hurry(r_hurry), .l3d_rdata(r_q), .l3d_have(r_have), .l3d_next(), .y_lim(r_yl), .st_busy(r_sb), .ll_rd(r_llrd), .ll_slot(r_ls), .ll_x(r_lx));
        longint nc = 0; int nd = 0, nw = 0, nr = 0, ncp = 0; logic cpq = 0;
        always @(negedge clk) if (!rst) begin
            nc++; if (rg_wreq && rg_wack) nw++; if (rg_rreq && rg_rack) nr++; cpq <= rf.est == 3'd5; if (rf.est == 3'd5 && !cpq) ncp++;
            if (r_wreq !== rg_wreq || r_rreq !== rg_rreq || r_hurry !== rg_hurry || r_have !== l3d_have || r_yl !== y_lim || r_sb !== st_busy || r_llrd !== ll_rd || r_q !== l3d_rdata
                || (rg_wreq && (r_wa !== rg_waddr || r_wd !== rg_wdata)) || (rg_rreq && r_ra !== rg_raddr) || (ll_rd && (r_ls !== ll_slot || r_lx !== ll_x))) nd++;
        end
        final $display("beside the old ring: %0d clocks, %0d words written, %0d blocks read, %0d copies: %0d clocks differ", nc, nw, nr, ncp, nd);
    end endgenerate

    function automatic logic [22:0] pix(input int f, input int y, input int x);
        logic [31:0] h = 32'(f) * 32'h9E3779B1 ^ 32'(y) * 32'h85EBCA6B ^ 32'(x) * 32'hC2B2AE35;
        return h[22:0] ^ h[31:9];
    endfunction

    int seed = 1, frames = 30, heavy = 40, slow = 100, wlag = 150, wfix = 0, skip = 0, wack0 = 0;
    longint yields = 0, copies = 0;
    always @(posedge clk) if (!rst) begin
        if (dut.est == 3'd2 && rg_wack && dut.w == 3'd7 && dut.blk != 5'd31 && !dut.drop && dut.RPRI && dut.r_pend) yields++;
        if (dut.est == 3'd5 && dut.cp_x == 9'd0) copies++;
    end
    longint part = 0, part_px = 0, errs = 0, late = 0, checked = 0, wblk = 0, rblk = 0, restarts = 0, stale = 0;
    initial begin
        void'($value$plusargs("seed=%d", seed));
        void'($value$plusargs("frames=%d", frames));
        void'($value$plusargs("heavy=%d", heavy));
        void'($value$plusargs("slow=%d", slow));
        void'($value$plusargs("wlag=%d", wlag));
        void'($value$plusargs("wfix=%d", wfix));
        void'($value$plusargs("wack0=%d", wack0));
        void'($value$plusargs("busy=%d", busy));
        void'($value$plusargs("wslow=%d", wslow));
        void'($value$plusargs("skip=%d", skip));     // the display skips a line's composition, one in N (a late 2D line)     // ... or exactly this many     // writes reach the memory up to this many clocks late
        void'($urandom(seed));
    end

    // SDRAM (integration's ring ports): writes take a word per rg_wack (random
    // gaps); a read is acked after a random wait, then 8 words (random gaps)
    logic [31:0] mem [int];
    int          wq_a [$];
    logic [31:0] wq_d [$];
    longint      wq_t [$];
    longint      cyc = 0;
    always @(posedge clk) cyc++;
    // drained: no write waiting to reach the memory (a clock late, as the Pocket's)
    logic wrnd = 0;
    always @(posedge clk) if (wack0 != 0) wrnd <= $urandom % 3 != 0;   // (no draw when off: the seeds' streams stay)
    assign rg_wack = wack0 != 0 ? rg_wreq && wrnd && wfree : wack_r;
    logic wfree = 1;
    always @(posedge clk) begin
        wfree <= busy == 0 || wq_t.size() < 250;
        pq1 <= pcnt; pq2 <= pq1; pq3 <= pq2;
        sinced <= rst || rg_wdrained ? 0 : sinced + 1; if (sinced > maxd) maxd <= sinced;
    end
    always @(posedge clk) rg_wdrained <= wq_t.size() == 0 && !rg_wack;
    int          cuts2 = 0, cut_n = 0; logic cut_h = 0;      // +cut: a frame cut short with two block reads out: the second one's words come only once the new frame's lines are read
    int          sm_st = 0, sm_cnt = 0, sm_k = 0, rq_w = 0, ahead = 0;
    logic [23:0] rq_a [$];
    logic [23:0] sm_a;
    always @(posedge clk) begin
        wack_r <= 0; rg_rack <= 0; rg_rvalid <= 0;
        if (rst) sm_st <= 0;
        else begin
            // writes: the word on rg_wdata is taken at an edge with rg_wack, and
            // reaches the memory (what reads see) 1-150 clocks later, in order
            if (rg_wack) begin
                wq_a.push_back(int'(rg_waddr)); wq_d.push_back(rg_wdata);
                wq_t.push_back(cyc + 1 + (wfix > 0 ? wfix : $urandom % wlag));
                if (rg_waddr[2:0] == 3'd7) wblk++;
            end
            if (busy != 0 && !rg_wack && wq_t.size() < 250 && (wq_t.size() < 3 || $urandom % (busy == 1 ? 4 : busy) == 0)) begin
                wq_a.push_back(-1); wq_d.push_back(32'd0); wq_t.push_back(cyc + 1 + $urandom % wlag); wcnt <= wcnt + 9'd1;
            end
            if (rg_wack) wcnt <= wcnt + 9'd1;
            for (int k = 0; (busy == 0 || k < 2) && (wslow == 0 || (k == 0 && $urandom % wslow == 0)) && wq_t.size() > 0 && wq_t[0] <= cyc; k++) begin
                pcnt = pcnt + 9'd1;
                mem[wq_a[0]] = wq_d[0]; void'(wq_a.pop_front()); void'(wq_d.pop_front()); void'(wq_t.pop_front());
            end
            if (wack0 == 0 && rg_wreq && !wack_r && $urandom % 3 != 0) wack_r <= 1;
            if (RA) begin
                // a request is taken after a random wait, at most two whose words are due; the words in order, with gaps,
                // two clocks after the request was taken at the soonest (so the words before the requests here)
                if (sm_cnt > 0) sm_cnt <= sm_cnt - 1;
                else if (rq_a.size() > 0 && !(rg_rack && rq_a.size() == 1) && (sm_k != 0 || $urandom % 2 == 0)) begin
                    rg_rvalid <= 1; rg_rdata <= mem.exists(int'(rq_a[0]) + sm_k) ? mem[int'(rq_a[0]) + sm_k] : 32'hDEADBEEF;
                    foreach (wq_a[i]) if (wq_a[i] == int'(rq_a[0]) + sm_k) begin stale++; break; end
                    if (sm_k == 7) begin sm_k <= 0; void'(rq_a.pop_front()); if ($urandom % 4 == 0) sm_cnt <= $urandom % 40; end else sm_k <= sm_k + 1;
                    if ($urandom % 4 == 0) sm_cnt <= $urandom % 3;
                    if (sm_k == 7 && cut_h) begin sm_cnt <= 30000; cut_h <= 0; end
                end
                if (cut_n != cuts2) begin cut_n <= cuts2; cut_h <= 1; end
                if (rq_w > 0) rq_w <= rq_w - 1;
                else if (rg_rreq && !rg_rack && rq_a.size() < 2) begin
                    rg_rack <= 1; if (rq_a.size() > 0) ahead++; rq_a.push_back(rg_raddr); rblk++; rq_w <= $urandom % 4 == 0 ? $urandom % 60 : $urandom % 6;
                end
            end else case (sm_st)
                0: if (rg_rreq && !rg_rack) begin sm_cnt <= 1 + $urandom % 30; sm_st <= 1; end
                1: if (sm_cnt > 1) sm_cnt <= sm_cnt - 1;
                   else begin rg_rack <= 1; sm_a <= rg_raddr; sm_k <= 0; rblk++; sm_cnt <= 8 + $urandom % 20; sm_st <= 3; end
                default: if (sm_cnt > 0) sm_cnt <= sm_cnt - 1;
                   else if ($urandom % 4 != 0) begin
                       rg_rvalid <= 1; rg_rdata <= mem.exists(int'(sm_a) + sm_k) ? mem[int'(sm_a) + sm_k] : 32'hDEADBEEF;
                       foreach (wq_a[i]) if (wq_a[i] == int'(sm_a) + sm_k) begin stale++; break; end
                       if (sm_k == 7) sm_st <= 0; else sm_k <= sm_k + 1;
                   end
            endcase
        end
    end

    // display
    int vline = 200, vpos = 0, frame = 0, cut = 0, cuta = 0, cuts = 0, cutw = 0;      // +cuta=1: cuts at any clock, not only in a read's words
    initial begin void'($value$plusargs("cut=%d", cut)); void'($value$plusargs("cuta=%d", cuta)); end
    always @(posedge clk) if (!rst && frame_go && dut.est == 3'd0 && (dut.st_full[dut.wdone[1:0]] && !(dut.RPRI && dut.r_pend) || dut.cp_ok || dut.rd_ok)) cutw++;    // a frame start in the clock an operation begins (FGI)
    int sweep_x = -1, sweep_d = 0;
    bit sweep_ok, sweep_p;
    bit sk;
    int sweep_k;                        // a partial line: its drawn prefix so far
    always @(posedge clk) if (!rst) begin
        l3d_go <= 0; frame_go <= 0;
        vpos++;
        if (cut > 0 && (vline > 12 && vline < 190 || NL == 230 && vline < 211) && vpos > 300 && (cuta != 0 || dut.est == 3'd4) && $urandom % (cut * 600) == 0) begin      // (in a block's words)
            vline = NL == 230 ? 240 : 259; vpos = 0; frame_go <= 1; frame++; cuts++; if (rq_a.size() > 1) cuts2++;
        end
        if (vpos == 4260) begin
            vpos = 0;
            vline = vline == 262 ? 0 : vline + 1;
            if (vline == 215) begin frame_go <= 1; frame++; end
            sk = 1'b0;
            if (skip > 0 && vline > 0) sk = $urandom % skip == 0;   // (no draw when off: the seeds' streams stay)
            if ((NL == 230 ? vline >= V0 || vline < 211 : vline < 192) && !sk) begin
                l3d_go <= 1;
                sweep_d = NL == 230 ? (vline >= V0 ? vline - V0 : vline + 19) : vline;
                sweep_ok = dut.rb_v[sweep_d[0]] && dut.rb_y[sweep_d[0]] == 8'(sweep_d);
                sweep_p = sweep_ok && dut.rb_p[sweep_d[0]];
                sweep_k = 0;
                sweep_x = 0;
            end
        end
        if (vpos == 1 && sweep_x == 0) l3d_line <= 8'(sweep_d);   // a clock after l3d_go
        // the read sweep: address at vpos 2..257, data a clock later
        if (sweep_x >= 0 && vpos >= 2) begin
            if (vpos >= 4) begin
                int x;
                x = vpos - 4;   // address set at vpos 2 + x, seen the clock after, data the next
                if (sweep_p) begin
                    // drawn so far: the line's pixels up to some x, the clear colour after
                    if (l3d_rdata == pix(frame, sweep_d, x) && sweep_k == x) sweep_k++;
                    else if (l3d_rdata != CLR) begin
                        errs++;
                        if (errs < 10) $display("frame %0d late line %0d x %0d: %h, neither its pixel (prefix to %0d) nor the clear colour", frame, sweep_d, x, l3d_rdata, sweep_k);
                    end
                end else if (sweep_ok && l3d_rdata != pix(frame, sweep_d, x)) begin
                    errs++;
                    if (errs < 10) $display("frame %0d line %0d x %0d: %h, expected %h", frame, sweep_d, x, l3d_rdata, pix(frame, sweep_d, x));
                end
                if (x == 255) begin
                    if (sweep_p) begin part++; part_px += sweep_k; end
                    else if (sweep_ok) checked++; else late++;
                    sweep_x = -1;
                end
            end
            if (vpos <= 257) l3d_raddr <= 8'(vpos - 2);
        end
    end

    // raster: one thread per frame (automatic: the threads share nothing)
    int rf_last = -1;
    task automatic draw_frame(input int f);
        r_go <= 9'd0;
        for (int y = 0; y < NL; y++) begin
            int t;
            t = ($urandom % heavy == 0) ? 4260 * (3 + $urandom % 6) : (600 + $urandom % 3000) * slow / 100;
            while (dut.y_lim < 9'(y + YLAG > NL - 1 ? NL - 1 : y + YLAG) && frame == f) @(posedge clk);
            // the line buffer: the clear colour, then the pixels left to right
            for (int x = 0; x < 256; x++) lb[y % LS][x] = CLR;
            r_go <= 9'(y + 1);
            for (int i = 0, k = 0; i < t; i++) begin
                if (frame != f) break;
                @(posedge clk);
                for (; k <= i * 256 / t; k++) lb[y % LS][k] = pix(f, y, k);
            end
            if (frame != f) begin restarts++; return; end
            fp_act <= 1'b1; fp_line <= 8'(y);         // the final pass reads lines y-1 .. y+1 from here on
            for (int x = 0; x < 256; x++) begin
                if (frame != f) break;
`ifndef YLAG_NOHOLD
                begin
                    int hc;
                    hc = 0;
                    while (YLAG > 0 && st_busy[y % 4] && frame == f) begin
                        px_valid <= 0; @(posedge clk);
                        if (++hc == 100000) begin $display("ERROR: the final pass held 100K clocks on staging slot %0d (est %0d)", y % 4, dut.est); errs++; $fatal(1); end
                    end
                end
                if (frame != f) break;
`endif
                px_valid <= 1; px_x <= 8'(x); px_y <= 8'(y); px_color <= pix(f, y, x);
                fp_act <= 1'b1; fp_line <= 8'(y);
                @(posedge clk);
            end
            px_valid <= 0; fp_act <= 1'b0;
            if (frame != f) begin restarts++; return; end
            // the final pass of line y has cleared line y-1's slot (FPCLR); line y is through it
            for (int x = 0; x < 256; x++) lb[(y + LS - 1) % LS][x] = CLR;
            fp_fin[y] = f;
        end
    endtask
    initial begin
        repeat (4) @(posedge clk);
        rst = 0;
        while (frame < frames) begin
            @(posedge clk);
            if (frame_go && frame != rf_last) begin
                rf_last = frame;
                fork draw_frame(frame); join_none
            end
        end
`ifdef RING_BASE
        $display("EQ: %0d of %0d clocks differ from the base", eqn, eqc);
`endif
        if (WYLD) $display("WYLD: %0d line writes paused for the needed line's read, %0d copies", yields, copies);
        if (cut > 0) $display("cut: %0d frames cut short, %0d with two block reads on the way, %0d in the clock an operation begins", cuts, cuts2, cutw);
        if (RA) $display("RA: %0d of the block reads taken while another's words were due", ahead);
        if (LLR) $display("LLR: %0d late lines copied as drawn so far (%0d pixels drawn of %0d)", part, part_px, part * 256);
        if (busy != 0) $display("busy: %0d clocks at most without rg_wdrained", maxd);
        $display("tb_g3d_ring: %0d frames, %0d lines checked, %0d late, %0d block writes, %0d block reads, %0d restarts, %0d words read before their write landed: %0d errors",
                 frames, checked, late, wblk, rblk, restarts, stale, errs);
        if (errs || stale || checked == 0) begin $display("FAIL"); $fatal(1); end
        $display("PASS");
        $finish;
    end
endmodule
