// nds_g3d_store's line stream against a reference model (sim/ds/store_stream_test.sh, docs/geometry-engine.md
// "Store pool: one line's polygons"). One frame of polygons goes in through the geometry side (header, then
// its vertices; render order from the sort), a frame is drawn line by line, and every beat must be the
// expected one: for each line, the polygons that cover it in render order, each as its header and its
// vertices, then the end-of-line beat. A line that takes more than LINE_CLK clocks fails (a stall).
//   +scene=0  random polygons, at most 3/4 of the pool's slots and chunks on any line (STREAM 0 and 1 pass)
//   +scene=1  the Burnout horizon in small: a line with 3x the pool's slots in one-line polygons beside
//             multi-line ones (STREAM 0 stalls, STREAM 1 passes)
//   +scene=2  a 2-line band (item 16): line 120-121 holds 2 << SL polygons spanning both lines (3 vertices each),
//             more than the pool holds: STREAM alone stalls; with DROP the frame goes on, the polygons the
//             pool can't take are dropped (whole: on none of their lines), the rest come out in order
//   +scene=4  a restart (DROP after a raster restart): lines 0-49 of a frame are drawn unchecked, the raster restarts
//             (abort, then frame_go: the same bank drawn again), and the whole frame is checked. 12 polygons start on
//             line 0, so its first arrivals come while the free lists refill after the clear (2^SL / 2^CL clocks);
//             DROP must not take that for a full pool (every beat expected)
//   +scene=5  2,048 quad-strip polygons (4 vertex records each: 8,192 records, past the 13-bit record numbers' 6,144;
//             the DS counts 4,098 vertices for them): every header and vertex comes back (before the FF4 fix, record
//             6,144 + k overwrote header k)
//   +scene=6  the bound: 2,048 polygons of 5 records, 10,240 records (NV + 2 NP at the DS's 6,144 / 2,048 limits)
//   +scene=7  1,536 quads, 6,144 records: the last frame size the 13-bit store handled (equivalence edge)
//   +scene=8  a late frame: the next swap's sort starts while the store draws line N of a 1,500-polygon frame (a frame the VBlank has
//             overtaken), once the loader is past that line: the line comes out whole over the old links, every later line empty,
//             and the next frame (2,048 polygons) right in full. The sort places the line's own positions first, the last one first
//   +scene=9  the same with the loader still in the line (N = 0, the sort a random time after the frame starts): that line is not
//             checked (its order is being replaced under the loader), the next frame is
//   +sgap=N   clocks between two sort writes (default 0: one a clock; the engine's sort takes several. ORDX: 1 or more; 8, 9: 4)
//   +seed=N   the random scene's seed
//   +beatlog=FILE  every beat and PSRAM access with its clock (old/new store equivalence: the logs must be identical)
//   -GNL=230: Fill Screen's 230 lines (l230)
//   +scene=12 six lists of random polygons one after the other, with NL 230 each of 192 or 230 lines at random: a bucket the last
//             lists left behind must not come back
module tb_g3d_store_stream #(parameter int NL = 192, parameter bit STREAM = 1'b1, parameter bit DROP = 1'b0, parameter int SL = 5, parameter int CL = 7,
    parameter int WQ_AW = 4, parameter bit URG = 1'b0, parameter bit FLINK = 1'b0, parameter bit ORDX = 1'b0);
    logic clk = 0;
    always #5 clk = !clk;
    logic rst = 1;
    localparam int LINE_CLK = 200000;

    // geometry side
    logic         po_valid = 0, po_type = 0, po_wv = 0;
    logic [127:0] po_data = '0;
    logic [10:0]  po_index = '0;
    logic [1:0]   po_wk = '0;
    logic [31:0]  po_wd = '0;
    logic         po_ready;
    logic         so_we = 0, so_done = 0;
    logic [10:0]  so_pos = '0, so_idx = '0;
    logic [11:0]  so_count = '0;
    // raster side
    logic         drawing, lists_bld, frame_go = 0, abort = 0;
    logic [3:0]   diag_ld;
    logic         ps_line_req = 0, ps_valid, ps_ready = 1;
    logic [7:0]   ps_line_y = '0;
    logic [8:0]   y_lim = 9'd255;
    logic [1:0]   ps_type;
    logic [127:0] ps_data;
`ifdef PS_ONE_PORT
    wire  [127:0] ps_d = ps_data;                          // a store with one beat port (before the split, OLD_SV)
`else
    logic [127:0] ps_vdata;                                // the vertex beats' own port
    wire  [127:0] ps_d = ps_type == 2'd1 ? ps_vdata : ps_data;
`endif
    // PSRAM
    logic         p_req, p_we, p_ack = 0, p_rvalid = 0;
    logic [22:2]  p_addr;
    logic [31:0]  p_wdata, p_rdata = '0;

    logic l230v = NL == 230;                               // scene 12 changes it from list to list
    nds_g3d_store #(.SL(SL), .CL(CL), .STREAM(STREAM), .DROP(DROP), .WQ_AW(WQ_AW), .URG(URG), .FLINK(FLINK), .ORDX(ORDX)) dut (.clk, .rst, .po_valid, .po_ready, .po_type, .po_data,
        .po_index, .po_wv, .po_wk, .po_wd, .so_we, .so_pos, .so_idx, .so_done,
`ifndef OLD_STORE
        .l230(l230v),
`endif
        .so_count, .drawing, .lists_bld,
        .frame_go, .abort, .diag_ld, .ps_line_req, .ps_line_y, .y_lim, .ps_valid, .ps_ready, .ps_type, .ps_data,
`ifndef PS_ONE_PORT
        .ps_vdata,
`endif
        .p_req, .p_we, .p_addr, .p_wdata, .p_ack, .p_rvalid, .p_rdata, .p_wdrained(1'b1), .p_urg);
    logic         p_urg;
    // +pslow=N: each PSRAM request waits 2..2+N clocks (default 3), so a slow memory fills the write queue
    int           pslow = 3;
    initial void'($value$plusargs("pslow=%d", pslow));
    int           n_urg = 0, n_full = 0;
    always @(posedge clk) begin n_urg += p_urg; n_full += po_valid && !po_ready && !dut.building; end
    final $display("STATS urg %0d queue-full %0d", n_urg, n_full);

    // PSRAM model: a request is taken after 2-5 clocks; a read then returns its 4 words a clock apart
    logic [31:0] mem [logic [22:2]];
    int          p_wait = 0, rd_left = 0;
    logic [22:2] rd_a;
    always @(posedge clk) begin
        p_ack <= 0; p_rvalid <= 0;
        if (rd_left > 0) begin
            p_rvalid <= 1; p_rdata <= mem.exists(rd_a) ? mem[rd_a] : 32'hDEAD0000; rd_a <= rd_a + 1; rd_left <= rd_left - 1;
        end else if (p_req && !p_ack) begin
            if (p_wait == 0) p_wait <= 2 + $urandom_range(0, pslow);
            else if (p_wait == 1) begin
                p_wait <= 0; p_ack <= 1;
                if (p_we) mem[p_addr] = p_wdata;
                else begin rd_a <= p_addr; rd_left <= 4; end
            end else p_wait <= p_wait - 1;
        end
    end

    // the frame
    localparam int NP_MAX = 2048;
    int          np;
    int          ytop [NP_MAX], ybot [NP_MAX], nv [NP_MAX];
    int          order [NP_MAX];                 // render position -> polygon index
    logic [31:0] vw [NP_MAX][10][4];             // vertex words (word 3: 20 bits kept)
    logic [31:0] hw [NP_MAX][4];                 // header words as geom writes them

    // lines a polygon goes out on (nds_g3d_store: ytop to ybot - 1, at least ytop)
    function automatic bit covers(int i, int y);
        return y >= ytop[i] && (y == ytop[i] || y < ybot[i]) && ytop[i] < NL;
    endfunction

    function automatic void make_header(int i);
        logic [127:0] h;
        h = '0;
        h[31:0] = 32'h1000 + i;                  // payload, so each header differs
        h[63:32] = $urandom;
        h[76:64] = 13'($urandom);
        h[80:77] = 4'(nv[i]);
        h[88:81] = 8'($urandom);
        h[96:89] = 8'(ytop[i]);
        h[104:97] = 8'(ybot[i]);
        h[106:105] = 2'($urandom);
        h[107] = 1'b0;
        for (int k = 0; k < 4; k++) hw[i][k] = h[k*32 +: 32];
        for (int v = 0; v < nv[i]; v++) begin
            vw[i][v][0] = $urandom; vw[i][v][1] = $urandom; vw[i][v][2] = $urandom;
            vw[i][v][3] = {12'd0, 20'($urandom)};
        end
    endfunction

    // scene 0: random, the pool never more than 3/4 full on a line (counted over everything that covers it)
    function automatic void scene_random();
        int lp [NL], lv [NL];
        foreach (lp[y]) begin lp[y] = 0; lv[y] = 0; end
        np = 0;
        for (int t = 0; t < 4000 && np < 600; t++) begin
            int a, h, n, ok, b;
            a = $urandom_range(0, (NL - 1));
            h = $urandom_range(0, 3) == 0 ? $urandom_range(0, 60) : $urandom_range(0, 6);
            n = $urandom_range(3, 10);
            ok = 1;
            b = a + h > (NL - 1) ? (NL - 1) : a + h;
            ytop[np] = a; ybot[np] = b; nv[np] = n;
            for (int y = 0; y < NL; y++) if (covers(np, y) && (lp[y] + 1 > (3 << SL) / 4 || lv[y] + n > (3 << CL) / 4)) ok = 0;
            if (ok) begin
                for (int y = 0; y < NL; y++) if (covers(np, y)) begin lp[y]++; lv[y] += n; end
                np++;
            end
        end
    endfunction

    // scene 1: line 100 holds 3 << SL one-line polygons (3 vertices each) between multi-line ones that
    // take half the slots; every other line is light
    function automatic void scene_horizon();
        int half = (1 << SL) / 2;
        np = 0;
        for (int i = 0; i < half; i++) begin ytop[np] = 90 + i % 8; ybot[np] = 110 + i % 7; nv[np] = 3; np++; end
        for (int i = 0; i < (3 << SL); i++) begin ytop[np] = 100; ybot[np] = 100 + (i % 2); nv[np] = 3; np++; end
        for (int i = 0; i < 20; i++) begin ytop[np] = $urandom_range(0, 180); ybot[np] = ytop[np] + 4; nv[np] = 4; np++; end
    endfunction

    // scene 4: the restart
    function automatic void scene_restart();
        np = 0;
        for (int i = 0; i < 12; i++) begin ytop[np] = 0; ybot[np] = 6; nv[np] = 4; np++; end
        for (int i = 0; i < 30; i++) begin
            ytop[np] = $urandom_range(10, 180); ybot[np] = ytop[np] + $urandom_range(0, 6); nv[np] = $urandom_range(3, 6); np++;
        end
    endfunction

    // scenes 10, 11: the restart trap: up to 1,100 quads below line 50, no line over 3/4 of the pool, so only what the loader
    // holds ahead at the abort exceeds the pool. 10: the abort 30,000 clocks after line 49 (without PARK: STALL at line 0);
    // 11: 20-2,000 clocks after it, a PSRAM read possibly in flight
    function automatic void scene_trap();
        int lp [NL], lv [NL];
        foreach (lp[y]) begin lp[y] = 0; lv[y] = 0; end
        np = 0;
        for (int i = 0; i < 12; i++) begin ytop[np] = 0; ybot[np] = 6; nv[np] = 4; np++; end
        for (int t = 0; t < 20000 && np < 1112; t++) begin
            int ok;
            ytop[np] = $urandom_range(50, 185); ybot[np] = ytop[np] + $urandom_range(0, 12); nv[np] = 4;
            ok = 1;
            for (int y = 50; y < NL; y++) if (covers(np, y) && (lp[y] + 1 > (3 << SL) / 4 || lv[y] + 4 > (3 << CL) / 4)) ok = 0;
            if (ok) begin for (int y = 50; y < NL; y++) if (covers(np, y)) begin lp[y]++; lv[y] += 4; end np++; end
        end
    endfunction

    // scenes 5-7: n polygons of k vertex records, one or two lines each, spread down the frame
    function automatic void scene_records(int n, int k);
        np = 0;
        for (int i = 0; i < n; i++) begin ytop[np] = (i * 3) % NL; ybot[np] = ytop[np] + (i % 2); nv[np] = k; np++; end
    endfunction

    // scene 2: the 2-line band
    function automatic void scene_band();
        np = 0;
        for (int i = 0; i < (2 << SL); i++) begin ytop[np] = 120; ybot[np] = 122; nv[np] = 3; np++; end
        for (int i = 0; i < 20; i++) begin ytop[np] = $urandom_range(0, 100); ybot[np] = ytop[np] + 4; nv[np] = 4; np++; end
    endfunction

    // DROP's check (scene 2): per line the polygons covering it in render order; a header names its polygon (payload
    // 0x1000 + index); polygons skipped before it, or left at the line's end, are dropped and may not come out on any line
    int dl_ptr = 0, dl_i = -1, dl_vk = 0, dl_vleft = 0, n_drop = 0;
    bit dropped [NP_MAX], seen [NP_MAX];
    function automatic int line_poly(int y, int k);   // the k-th polygon covering line y in render order, -1 past the end
        int c = 0;
        for (int p = 0; p < np; p++) if (covers(order[p], y)) begin if (c == k) return order[p]; c++; end
        return -1;
    endfunction
    function automatic void drop_beat(int y, logic [1:0] t, logic [127:0] d);
        if (t == 0) begin
            int i, q;
            i = int'(d[15:0]) - 32'h1000;
            if (i < 0 || i >= np || dropped[i]) begin errors++; $display("FAIL: line %0d: header of polygon %0d (dropped or unknown)", y, i); return; end
            while ((q = line_poly(y, dl_ptr)) != i && q >= 0) begin
                if (seen[q]) begin errors++; $display("FAIL: line %0d: polygon %0d missing after it came out", y, q); end
                if (!dropped[q]) n_drop++;
                dropped[q] = 1; dl_ptr++;
            end
            if (q < 0) begin errors++; $display("FAIL: line %0d: polygon %0d out of order or not on this line", y, i); return; end
            if (d[106:0] !== {hw[i][3][10:0], hw[i][2], hw[i][1], hw[i][0]}) begin errors++; $display("FAIL: line %0d: polygon %0d header", y, i); end
            seen[i] = 1; dl_i = i; dl_vk = 0; dl_vleft = nv[i]; dl_ptr++;
        end else if (t == 1) begin
            if (dl_vleft == 0 || d !== {12'd0, vw[dl_i][dl_vk][3][19:0], vw[dl_i][dl_vk][2], vw[dl_i][dl_vk][1], vw[dl_i][dl_vk][0]}) begin
                errors++; if (errors < 10) $display("FAIL: line %0d: vertex %0d of polygon %0d", y, dl_vk, dl_i);
            end
            dl_vk++; if (dl_vleft > 0) dl_vleft--;
        end else begin
            int q;
            if (dl_vleft != 0) begin errors++; $display("FAIL: line %0d ends inside polygon %0d", y, dl_i); end
            while ((q = line_poly(y, dl_ptr)) >= 0) begin
                if (seen[q]) begin errors++; $display("FAIL: line %0d: polygon %0d missing after it came out", y, q); end
                if (!dropped[q]) n_drop++;
                dropped[q] = 1; dl_ptr++;
            end
            dl_ptr = 0; dl_vleft = 0;
        end
    endfunction

    // the expected beats in a queue: {type, data}
    typedef struct { logic [1:0] t; logic [127:0] d; } beat_t;
    beat_t       exp_q [$];
    function automatic void expect_frame(int y0 = 0, int y1 = (NL - 1));
        for (int y = y0; y <= y1; y++) begin
            for (int p = 0; p < np; p++) begin
                int i;
                beat_t b;
                i = order[p];
                if (!covers(i, y)) continue;
                b.t = 0; b.d = '0; b.d[106:0] = {hw[i][3][10:0], hw[i][2], hw[i][1], hw[i][0]};
                exp_q.push_back(b);
                for (int v = 0; v < nv[i]; v++) begin
                    b.t = 1; b.d = {12'd0, vw[i][v][3][19:0], vw[i][v][2], vw[i][v][1], vw[i][v][0]};
                    exp_q.push_back(b);
                end
            end
            begin beat_t b; b.t = 3; b.d = 'x; exp_q.push_back(b); end
        end
    endfunction

    task automatic write_record(input bit typ, input int idx, input logic [31:0] w [4]);
        for (int k = 0; k < 4; k++) begin
            @(negedge clk); po_wv = 1; po_wk = 2'(k); po_wd = w[k];
        end
        @(negedge clk); po_wv = 0; po_valid = 1; po_type = typ; po_index = 11'(idx);
        po_data = {w[3], w[2], w[1], w[0]};
        @(posedge clk); while (!po_ready) @(posedge clk);
        @(negedge clk); po_valid = 0;
    endtask

    int scene = 0, seed = 1, beats = 0, errors = 0;
    int line = 0, line_clk = 0;
    bit running = 0, unchecked = 0;     // (scene 4: the lines before the restart)
    always @(posedge clk) begin
        if (running) begin
            line_clk++;
            if (line_clk > LINE_CLK) begin
                $display("STALL: line %0d took more than %0d clocks (%0d beats so far)", line, LINE_CLK, beats);
                $display("  loader state %0d line %0d | fetcher state %0d line %0d | free slots %0d chunks %0d",
                         dut.lst, dut.ly, dut.fst, dut.fy, dut.fs_n, dut.fc_n);
                begin int cp, cv; cp = 0; cv = 0; for (int i = 0; i < np; i++) if (covers(i, line)) begin cp++; cv += nv[i]; end
                $display("  line %0d: %0d polygons, %0d vertices cover it", line, cp, cv); end
                $finish;
            end
        end
        if (ps_valid && ps_ready && unchecked) begin
            if (ps_type == 2'd3) begin line++; line_clk = 0; end
        end else if (ps_valid && ps_ready && scene == 2 && DROP) begin
            drop_beat(line, ps_type, ps_d);
            beats++;
            if (ps_type == 2'd3) begin line++; line_clk = 0; end
        end else if (ps_valid && ps_ready) begin
            beat_t e;
            if (exp_q.size() == 0) begin $display("FAIL: beat after the frame's last"); errors++; end
            else begin
                e = exp_q.pop_front();
                if (ps_type != e.t || (e.t != 3 && ps_d !== e.d)) begin
                    if (errors < 10) $display("FAIL: line %0d beat %0d: type %0d data %h, expected type %0d data %h",
                                              line, beats, ps_type, ps_d, e.t, e.d);
                    if (errors < 10 && ps_type == 0 && e.t == 0)
                        for (int p = 0; p < np; p++) if (order[p] == int'(ps_d[15:0]) - 4096 || order[p] == int'(e.d[15:0]) - 4096)
                            $display("  position %0d: polygon %0d ytop %0d ybot %0d", p, order[p], ytop[order[p]], ybot[order[p]]);
                    errors++;
                end
            end
            beats++;
            if (ps_type == 2'd3) begin line++; line_clk = 0; end
        end
    end
    // +beatlog: beats and PSRAM accesses with their clock
    int blog = 0;
    longint cyc = 0;
    initial begin string fn; if ($value$plusargs("beatlog=%s", fn)) blog = $fopen(fn, "w"); end
    always @(posedge clk) begin
        cyc++;
        if (blog != 0 && ps_valid && ps_ready) $fdisplay(blog, "%0d beat %0d %h", cyc, ps_type, ps_type == 2'd3 ? 128'd0 : ps_d);
        // (a header's word 3 (written third) without its first-vertex record number, bits 31:12: 13 bits before the FF4 fix, 14 after)
        if (blog != 0 && p_req && p_ack) $fdisplay(blog, "%0d psram %s %h %h", cyc, p_we ? "W" : "R", p_addr,
            !p_we ? 32'd0 : p_addr[19:15] == 5'd0 && p_addr[3:2] == 2'd2 ? {20'd0, p_wdata[11:0]} : p_wdata);
    end
    // scenes 8, 9
    task automatic push_records();
        for (int i = 0; i < np; i++) begin
            write_record(0, i, hw[i]);
            for (int v = 0; v < nv[i]; v++) write_record(1, i, vw[i][v]);
        end
    endtask
    function automatic void shuffle_order();
        for (int i = 0; i < np; i++) order[i] = i;
        for (int i = np - 1; i > 0; i--) begin int j, t; j = $urandom_range(0, i); t = order[i]; order[i] = order[j]; order[j] = t; end
    endfunction
    task automatic ask_line(int y);
        @(negedge clk); ps_line_req = 1; ps_line_y = 8'(y);
        @(negedge clk); ps_line_req = 0;
    endtask
    task automatic sort_write(int p);
        @(negedge clk); so_we = 1; so_pos = 11'(p); so_idx = 11'(order[p]);
        @(negedge clk); so_we = 0;
        repeat (sgap > 0 ? sgap - 1 : 0) @(negedge clk);
    endtask
    task automatic late_frame();
        int  n, first [$];
        bit  done [NP_MAX];
        n = scene == 8 ? 3 * $urandom_range(1, 40) : 0;
        scene_records(1500, 4); for (int i = 0; i < np; i++) make_header(i);
        shuffle_order();
        repeat (5) @(posedge clk);
        @(negedge clk); rst = 0;
        repeat (5) @(posedge clk);
        push_records();
        for (int p = 0; p < np; p++) sort_write(p);
        @(negedge clk); so_done = 1; so_count = 12'(np);
        @(negedge clk); so_done = 0;
        while (lists_bld || !dut.ready) @(posedge clk);
        expect_frame(0, scene == 8 ? n : -1);
        // the line's positions, the last first
        for (int p = np - 1; p >= 0; p--) if (covers(order[p], n)) first.push_back(p);
        // the next frame's records go to the other bank before the frame starts
        scene_records(2048, 3); for (int i = 0; i < np; i++) make_header(i);
        shuffle_order(); push_records();
        while (dut.wq_n != 0) @(posedge clk);
        @(negedge clk); frame_go = 1;
        @(negedge clk); frame_go = 0;
        running = 1; unchecked = scene == 9;
        for (int y = 0; y < n; y++) begin ask_line(y); while (line == y) @(posedge clk); end
        ask_line(n);
        if (scene == 8) while (dut.ly <= 9'(n)) @(posedge clk);
        repeat ($urandom_range(0, scene == 8 ? 30 : 400)) @(posedge clk);
        if (line != n) $display("scene %0d: line %0d ended before the sort", scene, n);
        fork
            begin                                        // the raster goes on with the frame
                while (line == n) @(posedge clk);
                unchecked = 1;
                for (int y = n + 1; y < NL; y++) begin ask_line(y); while (line == y) @(posedge clk); end
            end
            begin
                foreach (first[k]) if (first[k] < np) begin sort_write(first[k]); done[first[k]] = 1; end
                for (int p = 0; p < np; p++) if (!done[p]) sort_write(p);
            end
        join
        running = 0;
        if (exp_q.size() != 0) begin $display("FAIL: line %0d of the late frame: %0d beats never came", n, exp_q.size()); errors++; end
        @(negedge clk); so_done = 1; so_count = 12'(np);
        @(negedge clk); so_done = 0;
        while (lists_bld || !dut.ready) @(posedge clk);
        @(negedge clk); abort = 1;                       // the raster's restart, as at every frame start (nds_gpu3d RESTART)
        @(negedge clk); abort = 0; frame_go = 1;
        @(negedge clk); frame_go = 0;
        expect_frame();
        unchecked = 0; line = 0; line_clk = 0; running = 1;
        for (int y = 0; y < NL; y++) begin ask_line(y); while (line == y) @(posedge clk); end
        running = 0;
        repeat (20) @(posedge clk);
        if (exp_q.size() != 0) begin $display("FAIL: %0d beats never came", exp_q.size()); errors++; end
        $display("%s: ORDX %0d scene %0d seed %0d: sort at line %0d, %0d of its positions first; next frame %0d polygons; %0d beats, %0d errors",
                 errors == 0 ? "PASS" : "FAIL", ORDX, scene, seed, n, first.size(), np, beats, errors);
        if (blog != 0) $fclose(blog);
        $finish;
    endtask
    task automatic many_lists();
        repeat (5) @(posedge clk);
        @(negedge clk); rst = 0;
        repeat (5) @(posedge clk);
        for (int k = 0; k < 6; k++) begin
            int nl;
            nl = NL == 230 && $urandom_range(0, 3) == 0 ? 192 : NL;
            scene_records($urandom_range(40, 200), 3); for (int i = 0; i < np; i++) make_header(i);
            for (int i = 0; i < np; i++) if ($urandom_range(0, 1) == 0 && ytop[i] > 150) begin ytop[i] -= 100; ybot[i] -= 100; make_header(i); end     // (many lines without an arrival)
            shuffle_order(); push_records();
            for (int p = 0; p < np; p++) sort_write(p);
            @(negedge clk); so_done = 1; so_count = 12'(np); l230v = nl == 230;
            @(negedge clk); so_done = 0;
            while (lists_bld || !dut.ready) @(posedge clk);
            expect_frame(0, nl - 1);
            @(negedge clk); frame_go = 1;
            @(negedge clk); frame_go = 0;
            line = 0; line_clk = 0; running = 1;
            for (int y = 0; y < nl; y++) begin ask_line(y); while (line == y) @(posedge clk); end
            running = 0;
            repeat (20) @(posedge clk);
            if (drawing) begin $display("FAIL: list %0d still drawn after its line %0d", k, nl - 1); errors++; end
            if (exp_q.size() != 0) begin $display("FAIL: list %0d of %0d lines: %0d beats never came", k, nl, exp_q.size()); errors++; exp_q.delete(); end
        end
        $display("%s: scene 12 seed %0d: %0d beats, %0d errors", errors == 0 ? "PASS" : "FAIL", seed, beats, errors);
        if (blog != 0) $fclose(blog);
        $finish;
    endtask
    int sgap = 0;
    // a random ready, so the fetcher's held beats are covered
    always @(negedge clk) ps_ready = $urandom_range(0, 3) != 0;

    initial begin
        void'($value$plusargs("scene=%d", scene));
        void'($value$plusargs("seed=%d", seed));
        void'($urandom(seed));
        if (!$value$plusargs("sgap=%d", sgap)) sgap = scene == 8 || scene == 9 ? 4 : 0;
        if (scene == 8 || scene == 9) late_frame();
        if (scene == 12) many_lists();
        if (scene == 0) scene_random(); else if (scene == 1) scene_horizon(); else if (scene == 2) scene_band();
        else if (scene == 5) scene_records(2048, 4); else if (scene == 6) scene_records(2048, 5);
        else if (scene == 7) scene_records(1536, 4); else if (scene == 10 || scene == 11) scene_trap(); else scene_restart();
        for (int i = 0; i < np; i++) make_header(i);
        // render order: a random permutation
        for (int i = 0; i < np; i++) order[i] = i;
        for (int i = np - 1; i > 0; i--) begin int j, t; j = $urandom_range(0, i); t = order[i]; order[i] = order[j]; order[j] = t; end
        expect_frame();
        $display("scene %0d: %0d polygons, %0d beats expected; first ytop %0d ybot %0d nv %0d", scene, np, exp_q.size(), ytop[0], ybot[0], nv[0]);
        repeat (5) @(posedge clk);
        @(negedge clk); rst = 0;
        repeat (5) @(posedge clk);
        // records: each header, then its vertices
        for (int i = 0; i < np; i++) begin
            write_record(0, i, hw[i]);
            for (int v = 0; v < nv[i]; v++) write_record(1, i, vw[i][v]);
        end
        for (int p = 0; p < np; p++) begin
            if (sgap > 0) sort_write(p);
            else begin @(negedge clk); so_we = 1; so_pos = 11'(p); so_idx = 11'(order[p]); end
        end
        @(negedge clk); so_we = 0; so_done = 1; so_count = 12'(np);
        @(negedge clk); so_done = 0;
        while (lists_bld || !dut.ready) @(posedge clk);
        repeat (10) @(posedge clk);
        @(negedge clk); frame_go = 1;
        @(negedge clk); frame_go = 0;
        running = 1;
        if (scene == 4 || scene == 10 || scene == 11) begin
            unchecked = 1;
            for (int y = 0; y < 50; y++) begin
                @(negedge clk); ps_line_req = 1; ps_line_y = 8'(y);
                @(negedge clk); ps_line_req = 0;
                while (line == y) @(posedge clk);
            end
            repeat (scene == 10 ? 30000 : scene == 11 ? $urandom_range(20, 2000) : 20) @(posedge clk);
            // the raster restarts: abort the clock before frame_go (nds_gpu3d RESTART)
            @(negedge clk); abort = 1;
            @(negedge clk); abort = 0; frame_go = 1;
            @(negedge clk); frame_go = 0;
            unchecked = 0; line = 0; line_clk = 0;
        end
        for (int y = 0; y < NL; y++) begin
            @(negedge clk); ps_line_req = 1; ps_line_y = 8'(y);
            @(negedge clk); ps_line_req = 0;
            while (line == y) @(posedge clk);
        end
        running = 0;
        repeat (20) @(posedge clk);
        if (scene == 2 && DROP) begin
            if (line != NL) begin $display("FAIL: %0d lines", line); errors++; end
            if (n_drop == 0) begin $display("FAIL: nothing dropped (the band exceeds the pool)"); errors++; end
            $display("DROP: %0d of %0d polygons dropped", n_drop, np);
        end else if (exp_q.size() != 0) begin $display("FAIL: %0d beats never came", exp_q.size()); errors++; end
        $display("%s: STREAM %0d DROP %0d SL %0d CL %0d scene %0d seed %0d: %0d polygons, %0d beats, %0d errors",
                 errors == 0 ? "PASS" : "FAIL", STREAM, DROP, SL, CL, scene, seed, np, beats, errors);
        if (blog != 0) $fclose(blog);
        $finish;
    end
endmodule
