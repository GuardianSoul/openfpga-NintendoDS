// The 2D caches against nds_vram's write queue: a CPU or DMA write is taken into the queue, a 2D block read passes it, and a job that
// starts in between clears its caches and reads the old words. nds_vram with the card's parameters, gpu2d_wdec (the restart rule),
// and a small model of the caches: cleared by a job's start if a restart is due, one block kept for each address. Each round writes a
// few blocks (OBJ view, or BG view in the VBlank), while jobs start and read them; then, writes over and the queue empty, one more
// job reads them: what the caches hold must be what was written. +define+G2D_VIS_MUT: restart at the ack only (as before)
`timescale 1ns/1ps
module tb_vram_vis;
    import gpu2d_pkg::*;
    reg clk = 0; always #1 clk = !clk;
    reg rst = 1;
    integer seed = 1, rounds = 4000;
    initial begin void'($value$plusargs("seed=%d", seed)); void'($value$plusargs("rounds=%d", rounds)); void'($urandom(seed)); end
    reg  c_req = 0; reg [23:2] c_addr = 0; reg [31:0] c_wdata = 0; wire c_ack, c_wack;
    reg  g_req = 0; reg [17:0] g_blk = 0; wire g_ack, g_rvalid; wire [63:0] g_rdata;
    wire vm_req, vm_we, vm_blk; reg vm_ack = 0, vm_rvalid = 0; wire [20:2] vm_addr; wire [3:0] vm_be; wire [31:0] vm_wdata; reg [31:0] vm_rdata = 0;
    wire cw_valid; wire [23:0] cw_addr; wire [31:0] cw_data; wire [1:0] cw_he; reg cw_ack = 0; reg [8:0] cw_fill = 0, cw_pcnt = 0;
    wire vis_v, vis_cpu; wire [23:2] vis_addr; wire wb_busy;
    // bank A as engine A's OBJ VRAM, bank B as its BG VRAM
    nds_vram #(.CAP_CHAIN(1), .VR_POST(1), .VR_RDB(1), .VR_PASS(1), .VR_WB(1), .VR_WBQ(16), .VR_HITB(1), .VR_HPAIR(1),
        .VR_CWF(1), .VR_HIT(0), .VR_YIELD(1), .VR_PDRAIN(1), .PDW(9), .VR_PF(1), .VR_PFS(1), .VR_PH(1), .RB_M10K(1), .CAP_DB(0)) u_vram (
        .clk, .rst, .vramcnt(72'h8182), .c_req, .c_cpu(1'b0), .c_dma(1'b1), .c_we(1'b1), .c_addr, .c_be(4'hF), .c_wdata, .c_ack, .c_wack, .c_n8(1'b0),
        .g_req, .g_blk, .g_word(2'd0), .g_ack, .g_rvalid, .g_rdata, .cap_we(1'b0), .cap_addr(18'd0), .cap_data(16'd0),
        .cw_valid, .cw_addr, .cw_data, .cw_he, .cw_ack, .cw_drained(f_a.size() == 0), .cw_fill, .cw_pcnt,
        .sv_req(1'b0), .sv_we(1'b0), .sv_addr(19'd0), .sv_be(4'd0), .sv_wdata(32'd0),
        .vm_req, .vm_we, .vm_blk, .vm_addr, .vm_be, .vm_wdata, .vm_ack, .vm_rvalid, .vm_rdata, .wb_busy, .vis_v, .vis_cpu, .vis_addr);
    reg vbl = 1; reg [5:0] w_vis = 0; wire r_bg, r_obj;
    always @(posedge clk) w_vis <= {1'b0, vis_v && !rst, vis_cpu, vis_addr[23:21]};     // (as nds_top)
    gpu2d_wdec #(.WSPLIT(3)) dec (.vram_wr(1'b0), .w_v(c_req && c_ack), .w_arm7(1'b0), .w_view(c_addr[23:21]), .w_vbl(vbl), .w_chg(1'b0), .w_vis,
        .bg(r_bg), .obj(r_obj), .eng());
    // ---- the write FIFO and the memory (tb_vram_wb)
    reg [31:0] mem [0:65535];
    integer f_a [$], f_d [$], f_gap = 0, cw_hold = 0;
    always @(posedge clk) begin
        // (other clients' words, the 3D ring's and the bottom screen's, go first for a while now and then)
        if (cw_hold != 0) cw_hold--; else if ($urandom % 24 == 0) cw_hold = $urandom_range(120, 20);
        cw_ack <= cw_valid && !cw_ack && cw_hold == 0 && f_a.size() < 60 && $urandom % 4 != 0;
        if (cw_valid && cw_ack) begin f_a.push_back(cw_addr[15:0]); f_d.push_back(cw_data); end
        if (f_a.size() != 0) begin
            if (f_gap == 0) begin mem[f_a.pop_front()] = f_d.pop_front(); cw_pcnt <= cw_pcnt + 9'd1; f_gap = $urandom % 5; end else f_gap--;
        end
        cw_fill <= 9'(f_a.size());
    end
    integer q_a [$], left = 0, cur = 0, gap = 0;
    always @(posedge clk) begin
        vm_ack <= vm_req && !vm_ack && $urandom % 3 == 0; vm_rvalid <= 0;
        if (vm_req && vm_ack) begin if (vm_we) mem[vm_addr[17:2]] = vm_wdata; else q_a.push_back({vm_addr[17:5], 3'd0}); end
        if (left == 0 && q_a.size() != 0) begin cur = q_a.pop_front(); left = 8; gap = 2 + $urandom % 6; end
        else if (left != 0) begin if (gap != 0) gap--; else begin vm_rvalid <= 1; vm_rdata <= mem[cur]; cur++; left--; end end
    end
    // ---- the caches of one side: 8 blocks
    reg dirty = 1; reg side = 0;           // side: 1 OBJ, 0 BG
    reg [31:0] kept [0:7][0:7]; reg [7:0] have = 0; reg [31:0] want [0:15][0:7];
    always @(posedge clk) if (side ? r_obj : r_bg) dirty <= 1;
    task automatic fetch(input int b);     // one block, unless the caches hold it
        if (have[b]) return;
        g_blk <= {side ? SP_OBJ : SP_BG, 1'b0, 14'(b)}; g_req <= 1;
        do @(posedge clk); while (!g_ack);
        g_req <= 0;
        for (int k = 0; k < 4; k++) begin while (!g_rvalid) @(posedge clk); {kept[b][2*k+1], kept[b][2*k]} = g_rdata; @(posedge clk); end
        have[b] = 1;
    endtask
    task automatic job;
        @(posedge clk);
        if (dirty) begin have = 0; if (!(side ? r_obj : r_bg)) dirty <= 0; end
        for (int b = 0; b < 8; b++) fetch(b);
    endtask
    // ---- the writer: w_n words in a row from w_s on, a DMA's pace
    int w_s, w_n, w_i, w_gap; bit w_go = 0, wdone = 0;
    always @(posedge clk) if (w_go) begin
        if (c_req) begin
            if (c_ack) begin want[(w_s + w_i) / 8][(w_s + w_i) % 8] = c_wdata; w_i++; c_req <= 0; w_gap = $urandom_range(2, 0); end
        end else if (w_i == w_n) begin wdone = 1; w_go = 0; end
        else if (w_gap != 0) w_gap--;
        else begin c_req <= 1; c_addr <= side ? 22'h100000 + 22'(w_s + w_i) : 22'(w_s + w_i); c_wdata <= $urandom; end
    end
    task automatic idle(input int n); for (int i = 0; i < n; i++) @(posedge clk); endtask
    int stale = 0, jobs = 0;
    initial begin
        for (int i = 0; i < 65536; i++) mem[i] = 0;
        repeat (10) @(posedge clk); rst <= 0; repeat (10) @(posedge clk);
        for (int r = 0; r < rounds; r++) begin
            side <= r[0]; @(posedge clk); @(posedge clk);
            for (int b = 0; b < 8; b++) for (int w = 0; w < 8; w++) want[b][w] = mem[{!side, 9'd0, 3'(b), 3'(w)}];
            w_s = $urandom_range(39, 0); w_n = $urandom_range(27, 4); w_i = 0; w_gap = $urandom_range(59, 0); wdone = 0; w_go = 1;
            while (!wdone) begin job(); jobs++; idle($urandom_range(19, 0)); end
            job();                          // (a job right after the last write, before the queue is empty)
            while (wb_busy || f_a.size() != 0) @(posedge clk);
            repeat (12) @(posedge clk);
            job();
            for (int b = 0; b < 8; b++) for (int w = 0; w < 8; w++) if (kept[b][w] !== want[b][w]) begin
                stale++; if (stale < 4) $display("STALE round %0d %s block %0d word %0d: kept %h, written %h", r, side ? "OBJ" : "BG", b, w, kept[b][w], want[b][w]);
            end
        end
        $display("%s: %0d rounds, %0d jobs while writing, %0d stale words", stale == 0 ? "PASS" : "FAIL", rounds, jobs, stale); $finish;
    end
    initial begin #20000000; $display("FAIL: timeout"); $finish; end
endmodule
