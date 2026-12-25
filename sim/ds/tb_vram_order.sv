// nds_vram (the card's parameters) against a memory model of the DS rule that a VRAM write lands in the bank the
// VRAMCNT of its own time maps (sim/ds/vram_order.sh). A CPU/DMA write is complete on the DS when the bus takes it; a
// later VRAMCNT write cannot move or drop it. The core acks full-word and halfword writes from a buffer, a queue
// (VR_WB, VR_WBQ) and a halfword stage (VR_HPAIR) and resolves the bank only when the word leaves them.
// The bench: one bus master (a request at a time, held until its ack, as the fabric), random CPU/DMA reads and writes
// mostly through the LCDC view, 2D block reads beside them, VRAMCNT changes only between bus requests and often right
// after a write's ack (as KH 358/2 Days uploads a texture palette through LCDC and maps bank G back to the palette
// slot). VRAMCNT is nds_io's: the bench writes it through nds_io's port as the fabric does (the request held until
// io_ack, nothing else on the bus meanwhile), and nds_io holds it while nds_vram's acked words wait (wb_busy).
// The SDRAM side is a memory: posted words (cw_*) land at their ack, port writes at vm_ack, port reads return
// it. Checks: each read's answer against the model, and at the end (after the queue drained) every physical word.
`timescale 1ns/1ps
module tb_vram_order;
    parameter bit CBLK = 0;                  // nds_vram VR_CBLK: 30 % of the reads are blocks
    parameter bit RUP = 0;                   // nds_vram VR_RUP
    import gpu2d_pkg::*;
    localparam int WBQ = 16;
    localparam int NW = 32'h29000;           // physical words (656 KiB)
    logic clk = 1'b0, rst = 1'b1;
    always #5 clk = ~clk;

    logic [71:0] vramcnt;
    logic        c_req, c_cpu, c_dma, c_we;
    logic [23:2] c_addr;
    logic [3:0]  c_be;
    logic [31:0] c_wdata;
    logic        g_req;
    logic [17:0] g_blk;
    logic [1:0]  g_word;
    logic        cw_ack, vm_ack, vm_rvalid;
    logic [31:0] vm_rdata;
    logic        c_ack, g_ack, g_rvalid, cap_ready, cw_valid, sv_ack;
    logic [31:0] c_rdata, cw_data, sv_rdata, vm_wdata;
    logic [63:0] g_rdata;
    logic [23:0] cw_addr;
    logic [1:0]  cw_he, vramstat;
    logic        vm_req, vm_we, vm_blk, vm_tex;
    logic [20:2] vm_addr;
    logic [3:0]  vm_be;

    nds_vram #(.CAP_CHAIN(1'b1), .VR_POST(1'b1), .VR_RDB(1'b1), .VR_PASS(1'b1), .VR_WB(1'b1), .VR_WBQ(WBQ),
        .VR_HITB(1'b1), .VR_HPAIR(1'b1), .VR_CWF(1'b1), .VR_HIT(1'b0), .VR_YIELD(1'b1), .VR_PDRAIN(1'b0), .VR_PF(1'b1),
        .VR_PFS(1'b1), .VR_PH(1'b1), .RB_M10K(1'b1), .CAP_DB(1'b1), .G2D_CWF(1'b0), .WQ_FE(1'b1), .VR_RFIX(3), .VR_RUP(RUP), .VR_CBLK(CBLK)) u (
        .clk, .rst, .vramcnt, .c_req, .c_cpu, .c_dma, .c_we, .c_addr, .c_be, .c_wdata, .c_ack, .c_rdata, .c_n8, .c_rv,
        .g_req, .g_blk, .g_word, .g_ack, .g_rvalid, .g_rdata,
        .cap_we(1'b0), .cap_addr(18'd0), .cap_data(16'd0), .cap_ready, .cw_valid, .cw_addr, .cw_data, .cw_he, .cw_ack,
        .cw_drained(1'b1), .cw_fill(7'd0), .cw_pcnt(7'd0),
        .sv_req(1'b0), .sv_we(1'b0), .sv_addr(19'd0), .sv_be(4'd0), .sv_wdata(32'd0), .sv_ack, .sv_rdata,
        .vm_req, .vm_we, .vm_blk, .vm_tex, .vm_addr, .vm_be, .vm_wdata, .vm_ack, .vm_rvalid, .vm_rdata, .vramstat, .wb_busy);
    logic        wb_busy;
    logic        c_n8 = 0, c_rv; int bk = 0; longint unsigned n_bk = 0, n_bw = 0;

    // nds_io: VRAMCNT, written by the bench's I/O writes
    logic        io_req, io_ack;
    logic [23:2] io_addr;
    logic [31:0] io_wdata, io_rdata;
    logic [3:0]  io_be;
    nds_io u_io (.clk, .rst, .io_req, .io_pre(io_req), .io_cart_hit(1'b0), .io_cart_reg(3'd0), .io_cpu(1'b0), .io_we(1'b1),
        .io_be, .io_addr, .io_wdata, .io_ack, .io_rdata, .sys_rdata(32'd0), .disp_rdata(32'd0), .cart_rdata(32'd0),
        .spi_rdata(32'd0), .rtc_rdata(32'd0), .snd_ack(1'b0), .snd_rdata(32'd0), .snd_real(1'b0), .gx_ack(1'b0),
        .gx_rdata(32'd0), .gx_real(1'b0), .gx_park(1'b0), .gx_ovf(1'b0), .gx_udf(1'b0), .wf_ack(1'b0), .wf_rdata(32'd0),
        .keys(12'd0), .pen_down(1'b0), .lid_closed(1'b0), .rom_size(32'd0), .mem_dirty(1'b0), .save_info(8'd0),
        .rtc_valid(1'b0), .rtc_date(32'd0), .rtc_time(32'd0), .vramstat, .vr_busy(wb_busy), .ss_rd(5'd0), .vramcnt);
    // the I/O writes still to send: {word address, data, byte enables}
    logic [61:0] iq [$];
    bit          io_on;
    longint unsigned io_t0, hold_sum, hold_max;

    logic [31:0] phys [NW];                  // the SDRAM
    logic [31:0] ref_m [NW];                 // the DS: each write at its ack, in the bank its time's VRAMCNT maps
    int unsigned seed, cycles, chgp = 6, tw = 32'hFFFFFFFF;
    initial void'($value$plusargs("tw=%h", tw));   // trace one physical word
    int unsigned locp = 0;                   // +loc: % of requests that stay in the last one's 32-byte line (its writes mostly full words or halves)
    longint unsigned n_up = 0, n_uprd = 0; bit up_f [2];   // posted writes merged into the line; reads answered from a line merged into
    longint unsigned n, nw, nr, rbad, vchg, vchg_pend, mbad;

    function automatic bit pr(input int unsigned pct);
        return ($urandom % 100) < pct;
    endfunction
    function automatic logic [31:0] merge(input logic [31:0] o, input logic [31:0] d, input logic [3:0] be);
        for (int k = 0; k < 4; k++) if (be[k]) o[8*k +: 8] = d[8*k +: 8];
        return o;
    endfunction
    // VRAMCNT: each bank enabled mostly, any MST / offset; a change usually moves one bank (G mostly: LCDC <-> palette)
    logic [71:0] want;
    task automatic new_vramcnt(input bit all);
        want = vramcnt;
        if (all) for (int k = 0; k < 9; k++) want[8*k +: 8] = {pr(85), 2'd0, 2'($urandom), 3'($urandom)};
        else begin
            int k;
            k = pr(50) ? 6 : $urandom % 9;
            want[8*k +: 8] = pr(50) ? 8'h80 : {pr(85), 2'd0, 2'($urandom), 3'($urandom)};
        end
        // 0x240 A-D, 0x244 E-G (WRAMCNT's byte off), 0x248 H-I: only the words that change, as a game writes
        if (all || want[31:0] != vramcnt[31:0]) iq.push_back({22'h90, want[31:0], 4'hF});
        if (all || want[55:32] != vramcnt[55:32]) iq.push_back({22'h91, 8'd0, want[55:32], 4'h7});
        if (all || want[71:56] != vramcnt[71:56]) iq.push_back({22'h92, 16'd0, want[71:56], 4'h3});
    endtask
    task automatic new_c();
        logic [23:2] pa; pa = c_addr;
        c_cpu = pr(10); c_dma = !c_cpu && pr(50); c_we = pr(75);
        case ($urandom % 8)
            0, 1, 2, 3, 4: c_be = 4'hF;
            5: c_be = 4'b0011;
            6: c_be = 4'b1100;
            default: c_be = 4'($urandom);
        endcase
        // mostly LCDC (0x068xxxxx) over banks E-I and the start of A-D, in a small window so words repeat
        c_addr = pr(70) ? {4'h8, 4'(4'h9 + $urandom % 3), 14'($urandom % 2048)}
               : pr(50) ? {4'h8, 4'($urandom % 8), 14'($urandom % 1024)} : 22'($urandom);
        c_wdata = $urandom;
        if (locp != 0) if (pr(locp)) begin
            c_addr = {pa[23:5], 3'($urandom)}; c_cpu = 0; c_we = pr(50);
            if (pr(10)) c_addr[5] = !pa[5];
        end
    endtask
    always @(negedge clk) if (!rst) begin
        if (u.up_ok && cw_ack) begin n_up++; up_f[u.w_way[1]] = 1; end
        if (u.st == u.S_CRES && u.res_q[20] && !c_we && |u.lhit && up_f[u.lh]) n_uprd++;
        for (int w = 0; w < 2; w++) if (!u.lv[w]) up_f[w] = 0;
    end

    // the SDRAM side: port requests acked at random, read words returned in order (each acceptance taken at the
    // falling edge before the rising edge that takes it: the outputs settled, no race with the module's flip-flops)
    int unsigned rq [$];
    always @(negedge clk) begin
        if (cw_valid && cw_ack && cw_addr == tw) $display("  %0d: posted %h he %b", n, cw_data, cw_he);
        if (vm_req && vm_ack && vm_we && vm_addr == tw) $display("  %0d: port write %h be %b", n, vm_wdata, vm_be);
        if (vm_req && vm_ack && !vm_we && tw >= vm_addr && tw < vm_addr + (vm_blk ? 8 : 1)) $display("  %0d: port read (blk %b) at %h", n, vm_blk, vm_addr);
        if (cw_valid && cw_ack && cw_addr < NW)
            phys[cw_addr] = merge(phys[cw_addr], cw_data, {cw_he[1], cw_he[1], cw_he[0], cw_he[0]});
        if (vm_req && vm_ack) begin
            if (vm_we) begin if (vm_addr < NW) phys[vm_addr] = merge(phys[vm_addr], vm_wdata, vm_be); end
            else for (int k = 0; k < (vm_blk ? 8 : 1); k++) rq.push_back(32'(vm_addr) + k);
        end
    end

    logic [20:0] r;
    initial begin
        if (!$value$plusargs("seed=%d", seed)) seed = 1;
        if (!$value$plusargs("cycles=%d", cycles)) cycles = 400000;
        void'($value$plusargs("loc=%d", locp));
        void'($value$plusargs("chg=%d", chgp));   // VRAMCNT change after a write, %
        void'($urandom(seed));
        hold_sum = 0; hold_max = 0;
        n = 0; nw = 0; nr = 0; rbad = 0; vchg = 0; vchg_pend = 0; mbad = 0;
        for (int w = 0; w < NW; w++) begin phys[w] = 0; ref_m[w] = 0; end
        io_req = 0; io_on = 0; io_addr = 0; io_wdata = 0; io_be = 0;
        new_vramcnt(1);
        c_req = 0; g_req = 0; g_blk = 0; g_word = 0; cw_ack = 0; vm_ack = 0; vm_rvalid = 0; vm_rdata = 0; new_c();
        repeat (cycles + 3000) begin
            @(posedge clk);
            #1;
            n++;
            if (n == 12) rst = 1'b0;
            io_req = 0;
            if (io_on && io_ack) begin
                io_on = 0; void'(iq.pop_front());
                hold_sum += n - io_t0 - 1; if (n - io_t0 - 1 > hold_max) hold_max = n - io_t0 - 1;   // clocks past a plain ack
            end
            if (c_rv) begin                               // a block's word, in order from the request's
                r = u.resolve(vramcnt, u.c_view, u.c_off);
                r[4:2] = r[4:2] + 3'(bk);
                if (!c_req || !c_n8 || c_addr[4:2] + bk > 7 || c_rdata !== (r[20] ? ref_m[r[19:2]] : 32'd0) || (c_ack != (c_addr[4:2] + bk == 7))) begin
                    rbad++;
                    if (rbad <= 5) $display("READ block at clock %0d: %h word %0d gave %h ack %b, the DS %h", n, c_addr, bk, c_rdata, c_ack, r[20] ? ref_m[r[19:2]] : 32'd0);
                end
                bk++; n_bw++;
            end else if (c_req && c_ack && c_n8) begin rbad++; if (rbad <= 5) $display("READ block at clock %0d: an ack without a word", n); end
            if (c_req && c_ack && c_n8) begin nr++; n_bk++; c_req = 0; c_n8 = 0; bk = 0; end
            else if (c_req && c_ack) begin
                // the answer: the model at this moment (every earlier write applied, this request's VRAMCNT)
                r = u.resolve(vramcnt, u.c_view, u.c_off);
                if (r[19:2] == tw) $display("  %0d: %s ack %h be %b view %0d, data %h, the DS had %h", n, c_we ? "write" : "read", c_wdata, c_be, u.c_view, c_rdata, ref_m[r[19:2]]);
                if (c_we) begin
                    nw++;
                    if (r[20]) ref_m[r[19:2]] = merge(ref_m[r[19:2]], c_wdata, c_be);
                end else begin
                    nr++;
                    if (c_rdata !== (r[20] ? ref_m[r[19:2]] : 32'd0)) begin
                        rbad++;
                        if (rbad <= 5) $display("READ at clock %0d: %h (view %0d off %h phys word %h) gave %h, the DS %h", n, c_addr, u.c_view, u.c_off, r[19:2], c_rdata,
                                                r[20] ? ref_m[r[19:2]] : 32'd0);
                    end
                end
                c_req = 0;
                // the next bus access may be a VRAMCNT write (often after a write: an upload, then the bank mapped back)
                if (n < cycles && pr(c_we ? chgp : chgp / 6)) new_vramcnt(0);
            end else if (!c_req && !io_on && iq.size() != 0 && !rst) begin
                // a VRAMCNT write: the fabric's one-clock io_req, address and data held until io_ack
                {io_addr, io_wdata, io_be} = iq[0]; io_req = 1; io_on = 1; io_t0 = n;
                vchg++;
                if (u.wb_v || u.hp_v) vchg_pend++;
            end else if (!c_req && !io_on && n < cycles && !rst) begin
                c_req = pr(60); new_c();
                if (CBLK) begin c_n8 = !c_we && !c_dma && !c_cpu && pr(30); if (c_n8) c_be = 4'hF; end
            end
            if (!g_req || g_ack) begin g_req = n < cycles && pr(15); g_blk = 18'($urandom); g_word = 2'($urandom); end
            cw_ack = pr(40); vm_ack = pr(50);
            vm_rvalid = 0;
            if (rq.size() != 0 && pr(60)) begin
                int unsigned a;
                a = rq.pop_front();
                vm_rvalid = 1; vm_rdata = a < NW ? phys[a] : 32'd0;
            end
        end
        if (u.wb_v || u.hp_v || c_req || io_on) $display("not drained at the end");
        for (int w = 0; w < NW; w++) if (phys[w] !== ref_m[w]) begin
            mbad++;
            if (mbad <= 5) $display("WORD %05h (byte %05h): the core %h, the DS %h", w, 4 * w, phys[w], ref_m[w]);
        end
        $display("VRAMORDER seed %0d: %0d clocks, %0d writes, %0d reads (%0d answered wrong), %0d VRAMCNT writes (%0d with writes buffered), %0d words differ",
                 seed, n, nw, nr, rbad, vchg, vchg_pend, mbad);
        $display("VRAMCNT write held %0d clocks in all, %0d at most", hold_sum, hold_max);
        if (CBLK) $display("LINE blocks %0d, words %0d", n_bk, n_bw);
        if (CBLK && n_bk < 500) begin mbad++; $display("NOT EXERCISED"); end
        if (locp != 0) $display("LINE loc %0d: %0d posted writes merged into the read line, %0d reads from a line merged into", locp, n_up, n_uprd);
        if (RUP && locp != 0 && (n_up < 500 || n_uprd < 500)) begin mbad++; $display("NOT EXERCISED"); end
        if (mbad == 0 && rbad == 0 && vchg_pend > 0 && !(u.wb_v || u.hp_v || io_on)) $display("PASS"); else $display("FAIL");
        $finish;
    end
endmodule
