// nds_io + nds_sys with one RAM for the system registers, the IPC FIFOs and the I/O mirror (nds_sys RG1, nds_io MR_X)
// against the two blocks of an earlier revision (old_*, ioram.sh) with their three RAMs: the same random accesses of both
// CPUs, requested and held as nds_fabric does (address from the clock before io_req to the ack), with DMA channels
// starting and running, timers, interrupts, keys, held VRAMCNT writes and restarts. Every clock every output must be the same.
// The new side's CPU also takes the register RAM's read port for a FIFO or mirror read. The DMA engine then waits one clock
// (nds_sys reg_gnt): old_nds_sys gets the same grant (ioram.sh ties it to n_rg), and such clocks are counted (waits).
`timescale 1ns/1ps
module tb_ioram;
    parameter bit MA1 = 0;        // the new side's divider and square root too (nds_sys MA1, GL_CUT 512)
    parameter bit RGL = 0;        // the new side's CPU words from one block (nds_sys RGL)
    logic clk = 0; always #5 clk = !clk;
    logic rst = 1, tick = 0;
    logic io_req = 0, io_we = 0, io_cpu = 0;
    logic [3:0]  io_be = 4'hF;
    logic [23:2] io_addr = 0;
    logic [31:0] io_wdata = 0;
    logic [11:0] keys = 0; logic pen = 0, lid = 0, vr_busy = 0, ovf = 0, udf = 0, gx_low = 0, hbw = 0;
    logic [7:1]  trig9 = 0, stop9 = 0; logic [3:1] trig7 = 0;
    logic        m_ack = 0; logic [31:0] m_rdata = 0, ext9 = 0, ext7 = 0;
    logic        dly = 0;                                   // the slow devices' ack (sound, WiFi, the geometry engine)
    // the fabric's early decodes: the card's registers, the timers
    wire  [21:0] wa = io_addr;
    wire         cw = !(io_cpu && wa[21]) && (wa == 22'h04_0004 || (wa[21:12] == 0 && wa[11:0] >= 12'h068 && wa[11:0] <= 12'h06E));
    wire  [2:0]  cr = wa == 22'h04_0004 ? 3'd4 : wa[2:0] <= 3'd3 ? wa[2:0] : 3'd5;
    logic        rst_d = 1; always_ff @(posedge clk) rst_d <= rst;
    wire         tma = wa[21:12] == 0 && wa[11:2] == 10'h010;
    wire         io_tmr = io_req && !rst_d && tma;
    wire  [7:0]  tmr_oh = io_req && io_we && tma ? 8'd1 << {io_cpu, io_addr[3:2]} : 8'd0;

    typedef struct packed {
        logic        ack, gxpd, sq, dq, cq, spq, rq, snq, gq, wq, exo, exg, ch, h7, k9, k7, gi;
        logic [2:0]  creg; logic [15:0] d3, p1; logic [13:0] kx, ky, ox, oy; logic [1:0] pw, p2, wc; logic [4:0] etm;
        logic [71:0] vc; logic [31:0] bc;
    } ioo_t;
    typedef struct packed {
        logic hit, mq, mwe, mcpu, m32, mu, mp, mm, i9, i7, w7, f1, ll; logic [1:0] ln, bz; logic [31:0] ma, ms, md, mw;
    } sys_t;
    ioo_t n_i, o_i; sys_t n_s, o_s;
    wire [31:0] n_rd, o_rd, n_sr, o_sr;
    logic msel, mreq; logic [3:0] mi, mb; logic [31:0] mk, mo;
    `define IO(M, NM, P, S, SR, RD, MP) M #(.PWC(1), .NO_ID(1), .CART_EARLY(1), .DISP_EARLY(1) P) NM (.clk, .rst, .io_pre(io_req), .io_cart_hit(cw), .io_cart_reg(cr), \
        .io_req, .io_cpu, .io_we, .io_be, .io_addr, .io_wdata, .io_ack(S.ack), .io_rdata(RD), .sys_req(S.sq), .sys_rdata(SR), \
        .disp_req(S.dq), .disp_rdata(32'h2222_1111), .cart_req(S.cq), .cart_reg(S.creg), .cart_rdata(32'h3333_1111), \
        .spi_req(S.spq), .spi_rdata(32'h4444_1111), .rtc_req(S.rq), .rtc_rdata(32'h5555_1111), .snd_req(S.snq), .snd_ack(dly), .snd_rdata(32'h6666_1111), .snd_real(1'b1), \
        .gx_req(S.gq), .gx_ack(dly), .gx_rdata(32'h7777_1111), .gx_real(1'b1), .gx_park(1'b0), .gxp_done(S.gxpd), .gxp_rdata(), .gx_ovf(ovf), .gx_udf(udf), \
        .wf_req(S.wq), .wf_ack(dly), .wf_rdata(32'h8888_1111), .disp3dcnt_o(S.d3), .tsc_kx(S.kx), .tsc_ky(S.ky), .tsc_ox(S.ox), .tsc_oy(S.oy), \
        .keys, .pen_down(pen), .lid_closed(lid), .rom_size(32'h0123_4567), .mem_dirty(1'b1), .fw_boot(1'b1), .save_info(8'h5A), .rtc_valid(1'b1), \
        .rtc_date(32'h2026_1223), .rtc_time(32'h0012_3456), .vramstat(2'd2), .vr_busy, .powcnt1(S.p1), .pow2d(S.pw), .powcnt2(S.p2), .exmem_o(S.exo), .exmem_g7(S.exg), \
        .exmem_tm(S.etm), .wramcnt(S.wc), .vramcnt(S.vc), .vramcnt_chg(S.ch), .bootctl(S.bc), .ss_rd(7'h15), .halt7(S.h7), .irq_key9(S.k9), .irq_key7(S.k7), .gx_irq(S.gi) MP);
    // (the release's parameters: DMA units combined, fills read once, HBlank DMA held)
    `define SYS(M, NM, P, S, RQ, SR, MP) M #(.DMA_HBA(1), .DMA_FAST(1), .DMA_FILL1(1), .DMA_UALL(1), .DMA_PAIR(1), .PUMP(0) P) NM (.clk, .clk2(1'b0), .rst, .tick, .f1024(S.f1), \
        .io_req(RQ), .io_pre(io_req), .io_tmr, .tmr_oh, .io_cpu, .io_we, .io_be, .io_addr(io_addr[20:2]), .io_wdata, .io_rdata(SR), .io_hit(S.hit), \
        .dma_trig9(trig9), .dma_hb_wait(hbw), .dma_gx_low(gx_low), .dma_stop9(stop9), .dma_trig7(trig7), \
        .m_req(S.mq), .m_we(S.mwe), .m_cpu(S.mcpu), .m_size32(S.m32), .m_addr(S.ma), .m_src(S.ms), .m_pair(S.mp), .m_unit(S.mu), .m_ln(S.ln), .m_more(S.mm), .m_dst(S.md), \
        .m_wdata(S.mw), .m_ack, .m_rdata, .dma_busy(S.bz), .irq_ext9(ext9), .irq_ext7(ext7), .if_put(1'b0), .irq9(S.i9), .irq7(S.i7), .wake7(S.w7), \
        .math_late(), .dbg_dma_run(), .dma_lat_lost(S.ll) MP);
    `define CM ,
    `IO(nds_io, n_io, `CM .MR_X(1), n_i, n_sr, n_rd, `CM .mrs_o(msel) `CM .mrr_o(mreq) `CM .mri_o(mi) `CM .mrb_o(mb) `CM .mrm_o(mk) `CM .mrv_o(mo))
    `SYS(nds_sys, n_sy, `CM .RG1(1) `CM .RGL(RGL) `CM .MA1(MA1), n_s, n_i.sq, n_sr, `CM .mx_sel(msel) `CM .mx_req(mreq) `CM .mx_i(mi) `CM .mx_be(mb) `CM .mx_mk(mk) `CM .mx_or(mo))
    `IO(old_nds_io, o_io, , o_i, o_sr, o_rd, )
    `SYS(old_nds_sys, o_sy, , o_s, o_i.sq, o_sr, )
    // the new side's CPU reads of the RAM, tied into old_nds_sys's reg_gnt (ioram.sh)
    wire n_rg = n_sy.cpu_rg;

    // ---------------------------------------------------------------- the accesses
    int unsigned seed = 1; longint cycles = 2000000;
    function automatic int unsigned R(input int unsigned n); return $urandom_range(n - 1, 0); endfunction
    static logic [11:0] mirr [] = '{12'h04C, 12'h04D, 12'h081, 12'h090, 12'h091, 12'h092, 12'h0C0, 12'h0C1, 12'h0C2, 12'h3C0, 12'h3C1, 12'h3C2,
                                    12'h3C3, 12'h3C6, 12'h3C7, 12'h3C8, 12'h3C9, 12'h3CA, 12'h018, 12'h093, 12'h083, 12'h0B0};
    static logic [3:0] bes [] = '{4'hF, 4'hF, 4'hF, 4'h3, 4'h3, 4'hC, 4'h1, 4'h2, 4'h4, 4'h8};
    task automatic pick(output logic c, output logic we, output logic [3:0] be, output logic [23:2] a, output logic [31:0] w);
        automatic int unsigned k = R(100);
        c = 1'(R(2)); we = 1'(R(2)); be = bes[R(bes.size())]; w = $urandom;
        if (k < 30) begin                                                                   // IPC: SEND, RECV, CNT, SYNC
            automatic int unsigned j = R(20);
            if (j < 8)       begin a = 22'h062; we = R(16) != 0; if (R(4) != 0) be = 4'hF; end
            else if (j < 16) begin a = 22'h04_0000; we = R(24) == 0; end
            else if (j < 19) begin a = 22'h061; w = {16'd0, R(8) != 0, R(6) == 0, 3'd0, 1'(R(2)), 6'd0, R(10) == 0, 1'(R(2)), 2'd0}; if (R(4) != 0) be = 4'h3; end
            else             a = 22'h060;
        end else if (k < 58) a = {10'd0, mirr[R(mirr.size())]};                             // nds_io's own registers
        else if (k < 72) begin                                                              // DMA (ARM9 also the fill words)
            a = 22'h02C + R(c ? 12 : 16);
            if (a < 22'h038) case ((a - 22'h02C) % 3)
                2: w = (w & 32'hFFE0_0000) | R(64);                                         // short runs
                0: w = R(2) ? 32'h0200_0000 | (w & 32'h003F_FFFC) : w & 32'h0FFF_FFFF;
                default: w = R(2) ? 32'h0600_0000 | (w & 32'h003F_FFFC) : w & 32'h0FFF_FFFF;
            endcase
        end else if (k < 79) begin a = 22'h040 + R(4); if (R(2)) w |= 32'hFFC0; be = bes[R(5)]; end
        else if (k < 85) begin automatic int unsigned j = R(3); a = j == 0 ? 22'h082 : j == 1 ? 22'h084 : 22'h085; end
        else if (k < 93) begin c = 0; a = 22'h0A0 + R(16); if (R(3) == 0) w = R(4) ? 0 : 32'hFFFF_FFFF; end
        else if (k < 97) a = R(12'h400);                                                    // any word of 0x000-0xFFF
        else if (k < 98) begin c = 1; a = 22'h20_0000 + R(4096); end                        // the WiFi block
        else a = {10'd0, 12'h400 + 12'(R(12'h400))};
    endtask

    longint n = 0, bad = 0, reads = 0, nfr = 0, nfs = 0, nme = 0, nmi = 0, nrg = 0, waits = 0, rstn = 0, ndma = 0, late = 0;
    logic [23:2] a_q; logic we_q = 0, c_q = 0; bit busy = 0; int gap = 0;
    logic ackd = 0; always_ff @(posedge clk) ackd <= n_i.ack || o_i.ack;
    initial begin
        void'($value$plusargs("cycles=%d", cycles)); void'($value$plusargs("seed=%d", seed));
        void'($urandom(seed));
        repeat (4) @(negedge clk);
        rst = 0;
        while (n < cycles) begin
            @(negedge clk);
            tick = !tick;
            if (R(97) == 0) keys = 12'($urandom);
            if (R(199) == 0) begin pen = !pen; lid = 1'(R(2)); end
            ovf = R(300) == 0; udf = R(300) == 0;
            vr_busy = vr_busy ? R(6) != 0 : R(30) == 0;
            trig9 = R(8) == 0 ? 7'd1 << R(7) : 7'd0; stop9 = R(64) == 0 ? 7'd1 << R(7) : 7'd0; trig7 = R(8) == 0 ? 3'd1 << R(3) : 3'd0;
            if (R(32) == 0) gx_low = !gx_low;
            if (R(16) == 0) hbw = !hbw;
            ext9 = R(16) == 0 ? 32'd1 << R(32) : 32'd0; ext7 = R(16) == 0 ? 32'd1 << R(32) : 32'd0;
            m_ack = 1'(R(2)); m_rdata = $urandom; dly = R(4) == 0;
            if (rst) begin if (R(4) == 0) rst = 0; end
            else if (R(20000) == 0) begin rst = 1; rstn++; io_req = 0; busy = 0; gap = 3; end
            else if (io_req) io_req = 0;                                                    // the request: one clock
            else if (busy && ackd) begin busy = 0; gap = R(3) == 0 ? R(12) : 0; end           // (held through the ack's clock)
            if (!rst && !busy && !io_req) begin
                if (gap > 0) gap--;
                else begin pick(io_cpu, io_we, io_be, io_addr, io_wdata); busy = 1; gap = -1; end     // the address, a clock before the request
            end else if (!rst && busy && gap == -1) begin io_req = 1; gap = 0; end
        end
        $display("%s: %0d clocks, %0d differing; %0d reads checked (FIFO %0d, mirror %0d, no mirror word %0d, registers %0d), %0d words sent, %0d restarts, %0d DMA requests, DMA held by a FIFO or mirror read %0d clocks",
                 bad == 0 && late == 0 ? "EQUIVALENT" : "DIFFER", n, bad, reads, nfr, nme, nmi, nrg, nfs, rstn, ndma, waits);
        if (late != 0) $display("rise without the grant: %0d", late);
        $finish;
    end
    always @(posedge clk) begin
        if (io_req) begin a_q <= io_addr; we_q <= io_we; c_q <= io_cpu; end
        if (!rst) begin
            automatic bit dr = (n_i.ack || o_i.ack) && !we_q && n_rd !== o_rd;
            automatic sys_t ns = n_s, os = o_s;
            if (!ns.mq) begin ns.mwe = 0; ns.mcpu = 0; ns.m32 = 0; ns.mu = 0; ns.mp = 0; ns.mm = 0; ns.ln = 0; ns.ma = 0; ns.ms = 0; ns.md = 0; ns.mw = 0; end
            if (!os.mq) begin os.mwe = 0; os.mcpu = 0; os.m32 = 0; os.mu = 0; os.mp = 0; os.mm = 0; os.ln = 0; os.ma = 0; os.ms = 0; os.md = 0; os.mw = 0; end
            n <= n + 1;
            if (n_i !== o_i || ns !== os || dr) begin
                bad <= bad + 1;
                if (bad < 6) $display("clock %0d: %s%s%s ARM%0d %s %07x rdata %08x / %08x", n, n_i !== o_i ? "io " : "", ns !== os ? "sys " : "", dr ? "read" : "",
                                      c_q ? 7 : 9, we_q ? "write" : "read", {a_q, 2'b00}, n_rd, o_rd);
            end
            if (n_i.ack && !we_q) begin
                reads <= reads + 1;
                if (a_q == 22'h04_0000) nfr <= nfr + 1;
                else if (n_io.dev_q == n_io.D_MISC) begin if (n_io.mr_i != 4'd15) nme <= nme + 1; else nmi <= nmi + 1; end
                else if (n_io.dev_q == n_io.D_SYS) nrg <= nrg + 1;
            end
            if (n_sy.u_ipc.xwe) nfs <= nfs + 1;
            if (n_s.mq && m_ack) ndma <= ndma + 1;
            if ((n_sy.u_dma.est == 3'd1 || n_sy.u_dma.est == 3'd2) && n_sy.cpu_rg && !(n_sy.rd && n_sy.rg_hit)) waits <= waits + 1;
            if (n_sy.u_dma.rise && !n_sy.u_dma.reg_gnt) late <= late + 1;
        end
    end
endmodule
