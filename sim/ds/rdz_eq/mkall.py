#!/usr/bin/env python3
# mkall.py TB_FAB_TM NEW_TOP OLD_TOP: rdz_eq's bench of the whole read path, from fab_tm's fabric bench (random masters, card parameters).
# Each side is nds_fabric with its own nds_io, nds_sys, nds_spi and nds_top's sound word and WiFi block (that text cut out of the side's
# nds_top.sv), so nothing about the clocks in which an I/O word may be on is assumed here: old text and new text with RDZ get the same
# accesses of both CPUs, the DMA and the sound engine, the same devices behind them, and restarts at any clock (more of them between a
# sound answer and the end of its access). Every clock every output of the fabric, of nds_io, nds_sys, nds_spi and of the WiFi block
# must be the same (the masters' read data: from a read's load to the next load). nds_disp and nds_cart: a random word in the clock after a read's request, else 0, as they give it; the 3D engine:
# an answer after some clocks, its word held until the next one; WiFi and VRAM: one random word a clock on both.
import re, sys
s = open(sys.argv[1]).read()
def rep(a, b, n=1):
    global s
    assert s.count(a) == n, (s.count(a), a)
    s = s.replace(a, b)
def cut(f, a, b):
    t = open(f).read(); i = t.index(a); assert t.count(a) == 1, a
    return t[i + len(a):t.index(b, i)]
rep('module tb_fab_tm #(', 'module tb_rdz_all #('); rep('$display("fab_tm: %0d cycles,', '$display("rdz_all: %0d cycles,')
# the new side's parameters on both, and the ARM9's geometry flag
i = s.index('    nds_fabric #('); j = s.index(' u_b (', i); par = s[i + len('    nds_fabric #('):j]
a = s.index('    nds_fabric_ref #('); b = s.index(' u_a (', a); s = s[:a] + '    nds_fabric_ref #(' + par + s[b:]
i = s.index('    nds_fabric #('); s = s[:i] + '    nds_fabric #(.RDZ(1), ' + s[i + len('    nds_fabric #('):]
gx = re.search(r"\.a9_gx\(.*?a9_addr\[31\]\),", s).group(0)
i = s.index(' u_a ('); assert s[i:s.index(');\n', i)].count('.a9_tmr,') == 1; s = s[:i] + s[i:].replace('.a9_tmr,', '.a9_tmr, ' + gx, 1)
rep('.a9_tmr,', ".a9_tmr(a9_we && a9_addr[27:4] == 24'h400010 ? 4'd1 << a9_addr[3:2] : 4'd0),", 2)        # (arm9_mem's decode of a timer write)
# each fabric's answers from its own I/O side
for x in 'ab':
    i = s.index(f' u_{x} (.clk'); j = s.index(');\n', i); u = s[i:j]
    for p in ('io_ack', 'io_rdata', 'gxp_done', 'gxp_rdata'):
        assert u.count(f'.{p},') == 1, p
        u = u.replace(f'.{p},', f'.{p}({p}_{x}),')
    u = u.replace('.vr_rdata,', f'.vr_rdata, .io_cart_hit(io_hit_{x}), .io_cart_reg(io_creg_{x}), ' + ('.wf_vr(wf_vr_b), .gx_on(gx_on_b), .io_rdlo(io_rdlo_b), ' if x == 'b' else ''))
    s = s[:i] + u + s[j:]
decl = '''    // the two I/O sides (iob_old, iob_new below)
    wire io_ack_a, io_ack_b, gxp_done_a, gxp_done_b, io_hit_a, io_hit_b, gx_on_a, gx_on_b, sa_a, sa_b; wire [2:0] io_creg_a, io_creg_b; wire [1:0] wf_vr_a, wf_vr_b; wire [15:0] io_rdlo_a, io_rdlo_b;
    wire [31:0] io_rdata_a, io_rdata_b, gxp_rdata_a, gxp_rdata_b; wire [1023:0] obs_a, obs_b; wire [3:0] dq_a, dq_b;
    logic [31:0] rr [12]; always @(negedge clk) for (int k = 0; k < 12; k++) rr[k] <= $urandom;
    logic tick = 0; always @(negedge clk) tick <= !tick;
'''
for x, k in (('a', 'old'), ('b', 'new')):
    decl += (f'    iob_{k} u_io{x} (.clk, .rst, .tick, .io_pre(io_pre_{x}), .io_req(io_req_{x}), .io_tmr(io_tmr_{x}), .io_cpu(io_cpu_{x}), .io_we(io_we_{x}), .io_cart_hit(io_hit_{x}), .gx_park(gx_park_{x}), .tmr_oh(io_tmr_oh_{x}),\n'
             f'        .io_be(io_be_{x}), .io_addr(io_addr_{x}), .io_wdata(io_wdata_{x}), .io_cart_reg(io_creg_{x}), .rr, .vs(vr_rdata), .io_ack(io_ack_{x}), .io_rdata(io_rdata_{x}), .gxp_done(gxp_done_{x}), .gxp_rdata(gxp_rdata_{x}),\n'
             f'        .wf_vr(wf_vr_{x}), .gx_on(gx_on_{x}), .io_rdlo(io_rdlo_{x}), .obs(obs_{x}), .snd_a(sa_{x}), .dq(dq_{x}));\n')
rep('    integer cyc = 0,', decl + '    integer cyc = 0,')
# restarts, and accesses to the registers of every device
rep('cyc <= cyc + 1; if (cyc == 20) rst <= 0;', '''cyc <= cyc + 1; if (cyc == 20) rst <= 0;
        else if (rst && cyc > 20 && $urandom % 4 == 0) rst <= 0;
        else if (!rst && ($urandom % 20000 == 0 || sa_a && $urandom % 40 == 0 || io_ack_a && $urandom % 4000 == 0)) begin rst <= 1; n_rst <= n_rst + 1; if (sa_a) n_rsa <= n_rsa + 1; end''')
rep('    function automatic logic [31:0] rgaddr(', '''    longint n_rst = 0, n_rsa = 0, n_odd = 0, n_early = 0, n_dev [16]; initial for (int k = 0; k < 16; k++) n_dev[k] = 0;
    // a register of any device: ARM9 (c = 0) or ARM7
    function automatic logic [31:0] dvaddr(input logic c, input logic [31:0] r);
        automatic logic [9:0] wr [] = '{10'h00F, 10'h057, 10'h060, 10'h085, 10'h018, 10'h01C, 10'h016, 10'h01A, 10'h056, 10'h123};
        automatic logic [31:0] b = 32'h0400_0000;
        case (r[31:28])
            4'd0: return b | 32'h180 | {28'd0, r[3:0]};                         // IPC
            4'd1: return b | 32'h100000 | {27'd0, r[4:0]};                      // the FIFO's end, the card's data
            4'd2: return b | 32'h100 | {28'd0, r[3:0]};                         // timers
            4'd3: return b | 32'h0B0 | {26'd0, r[5:0]};                         // DMA
            4'd4: return b | 32'h200 | {27'd0, r[4:0]};                         // interrupts, EXMEMCNT
            4'd5: return b | 32'h130 | {28'd0, r[3:0]};                         // keys, the clock
            4'd6: return b | 32'h1A0 | {27'd0, r[4:0]};                         // the card
            4'd7: return b | (r[8] ? 32'h300 : 32'h240) | {28'd0, r[3:0]};      // POSTFLG, POWCNT, VRAMCNT
            4'd8: return b | (c ? 32'h1C0 : 32'h280 + {26'd0, r[5:0]}) | {30'd0, r[1:0]};       // SPI; the divider and root
            4'd9, 4'd10: return b | (c ? 32'h400 + {24'd0, r[7:0]} : 32'h320 + {23'd0, r[8:0]});   // sound; the 3D engine
            4'd11, 4'd12: return c ? b | 32'h800000 | (r[7:4] == 4'd0 ? 32'h4000 : 0) | {20'd0, wr[r[27:8] % 10], r[1:0]} : b | 32'h600 | {27'd0, r[4:0]};   // WiFi; GXSTAT and the results
            4'd13: return b | {25'd0, r[6:0]};                                  // the 2D engine, the line counter
            4'd14: return b | 32'h1000 | {25'd0, r[6:0]};
            default: return b | 32'hF00 | {24'd0, r[7:0]};
        endcase
    endfunction
    function automatic logic [31:0] rgaddr(''')
for m, c in (('a9', 0), ('a7', 1)):
    rep(f"        {m}_addr <= rgaddr($urandom, 4'($urandom));", f"        {m}_addr <= $urandom % 2 ? dvaddr({c}, $urandom) : rgaddr($urandom, 4'($urandom));")
rep("        a9_we <= cyc[13] || 1'($urandom);", "        a9_we <= cyc[13] && !cyc[15] || 1'($urandom);"); rep("        a7_we <= cyc[13] || 1'($urandom);", "        a7_we <= cyc[13] && !cyc[15] || 1'($urandom);")
rep("        a9_be <= 4'($urandom);", "        a9_be <= $urandom % 2 ? 4'hF : 4'($urandom);"); rep("        a7_be <= 4'($urandom);", "        a7_be <= $urandom % 2 ? 4'hF : 4'($urandom);")
# the comparison
rep('        if (u_b.ra_busy && dm_req && !dm_we) rd_ra++;', '''        if (u_b.ra_busy && dm_req && !dm_we) rd_ra++;
        if (obs_a !== obs_b || {io_ack_a, gxp_done_a} !== {io_ack_b, gxp_done_b}) begin errs++; if (errs < 10) $display("DIFF cycle %0d the I/O units' outputs (word %0d)", cyc, wdif(obs_a ^ obs_b)); end
        if (io_ack_b && !io_we_b) n_dev[u_iob.u_io.dev_q] <= n_dev[u_iob.u_io.dev_q] + 1;
        if (!io_ack_b && {io_rdata_b, io_rdlo_b, wf_vr_b, gx_on_b} != '0) begin if (sa_b) n_early <= n_early + 1; else n_odd <= n_odd + 1; end''')
rep('    integer cyc = 0,', '''    function automatic int wdif(input logic [1023:0] x); for (int k = 0; k < 1024; k++) if (x[k] !== 1'b0) return k; return -1; endfunction
    integer cyc = 0,''')
# a word loaded at a write's end is no answer (no master takes it): the read data of the four masters are compared from a read's load to the next load
for m in ('dm', 'a9', 'a7', 'sn'):
    rep(f'if ({m}_rdata_a !== {m}_rdata_b)', f"if ((rv{' || u_b.pk && gxp_done_b' if m == 'a9' else ''}) && {m}_rdata_a !== {m}_rdata_b)")
rep('    integer cyc = 0,', '''    logic rv = 0; longint n_rl = 0, n_wl = 0; always @(posedge clk) if (!rst && u_b.rd_ld) begin rv <= !u_b.we; if (u_b.we) n_wl <= n_wl + 1; else n_rl <= n_rl + 1; end
    integer cyc = 0,''')
i = s.index('        $display("rdz_all: %0d cycles,')
s = s[:i] + '''        $write("rdz_all: I/O reads by device:"); for (int k = 0; k < 16; k++) if (n_dev[k] != 0) $write(" %0d: %0d,", k, n_dev[k]);
        $display(" %0d restarts (%0d between a sound answer and io_ack); an I/O word outside io_ack: %0d clocks in the sound answer's, %0d other; words loaded: %0d reads', %0d writes' (not compared)", n_rst, n_rsa, n_early, n_odd, n_rl, n_wl);
''' + s[i:]
# fab_tm's own nds_io behind the new fabric is not needed here: this bench has the real ones
i = s.index('    wire gx_rq; wire cr = u_b.io_cr;'); j = s.index('\n    always @(posedge clk) if (!rst) begin', i)
s = s[:i] + '    wire gx_rq = u_iob.gx_req; wire cr = u_b.io_cr;' + s[j:]
s, n = re.subn(r'        if \(TM\[6\]\) \$display\("fab_tm A7P:.*\n', '', s); assert n == 1
SIDE = r'''
module iob_@K@ (input clk, rst, tick, io_pre, io_req, io_tmr, io_cpu, io_we, io_cart_hit, gx_park, input [7:0] tmr_oh, input [3:0] io_be, input [23:2] io_addr, input [31:0] io_wdata, input [2:0] io_cart_reg,
    input [31:0] rr [12], input [31:0] vs, output io_ack, gxp_done, gx_on, snd_a, output [31:0] io_rdata, gxp_rdata, output [1:0] wf_vr, output [15:0] io_rdlo, output [1023:0] obs, output [3:0] dq);
    wire sys_req, disp_req, cart_req, spi_req, rtc_req, snd_req, gx_req, wf_req, sys_rd, wf_on, msel, mreq, snd_ack, wf_ack, wf_irq, snd_busy; wire [31:0] sys_rdata, spi_rdata, snd_rdata, wf_rdata, mk, mo;
    wire [2:0] cart_reg; wire [3:0] mi, mb; wire [13:0] kx, ky, ox, oy;
    logic [31:0] disp_q, cart_q, gx_q = 0; logic gx_b = 0, gx_ack = 0; logic [11:0] keys = 0; logic vr_busy = 0;
    always_ff @(posedge clk) begin
        disp_q <= disp_req && !io_we ? rr[0] : 32'd0; cart_q <= cart_req && !io_we ? rr[1] : 32'd0;
        gx_ack <= 1'b0;
        if (rst) gx_b <= 1'b0; else if (gx_req) gx_b <= 1'b1; else if (gx_b && rr[8][1:0] == 0) begin gx_b <= 1'b0; gx_ack <= 1'b1; gx_q <= rr[2]; end
        if (rr[8][9:2] == 0) keys <= rr[9][11:0]; vr_busy <= rr[8][12:10] == 0 ? !vr_busy : vr_busy;
    end
    @OLD@nds_io #(@RDZ@.A7P(1), .PWC(1), .NO_ID(1), .CART_EARLY(1), .DISP_EARLY(1), .MR_X(1)) u_io (.clk, .rst, .io_pre, .io_cart_hit, .io_cart_reg,
        .io_req, .io_cpu, .io_we, .io_be, .io_addr, .io_wdata, .io_ack, .io_rdata, .sys_req, .sys_rdata, @IOP@ .mrs_o(msel), .mrr_o(mreq), .mri_o(mi), .mrb_o(mb), .mrm_o(mk), .mrv_o(mo),
        .disp_req, .disp_rdata(disp_q), .cart_req, .cart_reg, .cart_rdata(cart_q), .spi_req, .spi_rdata, .rtc_req, .rtc_rdata({16'd0, rr[3][15:0]}), .snd_req, .snd_ack, .snd_rdata, .snd_real(1'b1),
        .gx_req, .gx_ack, .gx_rdata(gx_q), .gx_real(1'b1), .gx_park, .gxp_done, .gxp_rdata, .gx_ovf(rr[8][20:13] == 0), .gx_udf(rr[8][28:21] == 0),
        .wf_req, .wf_ack, .wf_rdata, .disp3dcnt_o(obs[15:0]), .tsc_kx(kx), .tsc_ky(ky), .tsc_ox(ox), .tsc_oy(oy), .keys, .pen_down(keys[0]), .lid_closed(keys[1]), .rom_size(32'h0123_4567), .mem_dirty(1'b1), .fw_boot(1'b1),
        .save_info(8'h5A), .rtc_valid(1'b1), .rtc_date(32'h2026_1223), .rtc_time(32'h0012_3456), .vramstat(2'd2), .vr_busy, .powcnt1(obs[31:16]), .pow2d(obs[33:32]), .powcnt2(obs[35:34]), .exmem_o(obs[36]), .exmem_g7(obs[37]),
        .exmem_tm(obs[42:38]), .wramcnt(obs[44:43]), .vramcnt(obs[116:45]), .vramcnt_chg(obs[117]), .bootctl(obs[149:118]), .ss_rd(7'h15), .halt7(obs[150]), .irq_key9(obs[151]), .irq_key7(obs[152]), .gx_irq(obs[153]));
    assign obs[154 +: 56] = {kx, ky, ox, oy}, obs[210 +: 12] = {sys_req, disp_req, cart_req, spi_req, rtc_req, snd_req, gx_req, wf_req, cart_reg, snd_busy}, dq = {snd_req, gx_req, wf_req, spi_req};
    wire m_req, m_we; wire [170:0] mv;
    @OLD@nds_sys #(@RDZ@.DMA_HBA(1), .DMA_FAST(1), .DMA_FILL1(1), .DMA_UALL(1), .DMA_PAIR(1), .PUMP(0), .RG1(1), .MA1(1)) u_sys (.clk, .clk2(1'b0), .rst, .tick, .f1024(obs[222]), .io_req(sys_req), .io_pre, .io_tmr, .tmr_oh, .io_cpu, .io_we, .io_be,
        .io_addr(io_addr[20:2]), .io_wdata, .io_rdata(sys_rdata), .io_hit(obs[223]), @SYP@ .mx_sel(msel), .mx_req(mreq), .mx_i(mi), .mx_be(mb), .mx_mk(mk), .mx_or(mo),
        .dma_trig9(rr[10][31:29] == 0 ? 7'd1 << (rr[10][28:26] % 7) : 7'd0), .dma_hb_wait(rr[10][3:0] == 0), .dma_gx_low(rr[10][4]), .dma_stop9(rr[10][25:20] == 0 ? 7'd1 << (rr[10][28:26] % 7) : 7'd0), .dma_trig7(rr[10][19:17] == 0 ? 3'd1 << (rr[10][16:15] % 3) : 3'd0),
        .m_req, .m_we, .m_cpu(mv[0]), .m_size32(mv[1]), .m_addr(mv[2 +: 32]), .m_src(mv[34 +: 32]), .m_pair(mv[66]), .m_unit(mv[67]), .m_ln(mv[69:68]), .m_more(mv[70]), .m_dst(mv[71 +: 32]), .m_wdata(mv[103 +: 32]),
        .m_ack(rr[10][5]), .m_rdata(rr[4]), .dma_busy(obs[225:224]), .irq_ext9(rr[10][9:6] == 0 ? 32'd1 << rr[11][4:0] : 32'd0), .irq_ext7(rr[10][13:10] == 0 ? 32'd1 << rr[11][9:5] : 32'd0), .if_put(1'b0), .irq9(obs[226]), .irq7(obs[227]), .wake7(obs[228]),
        .math_late(), .dbg_dma_run(), .dma_lat_lost(obs[229]));
    assign mv[170:135] = '0, obs[230] = m_req, obs[231] = m_req && m_we, obs[232 +: 171] = m_req ? mv : '0;
    @OLD@nds_spi #(@RDZ@.FWR(1), .TCQ(1)) u_spi (.clk, .rst, .tick, .io_req(spi_req), .io_we, .io_be, .io_wdata, .io_rdata(spi_rdata), .irq(obs[403]), .pwr_off(obs[404]), .bl_off(obs[406:405]),
        .fw_req(obs[407]), .fw_addr(obs[408 +: 16]), .fw_half(1'b0), .fw_ack(rr[8][30]), .fw_rdata(rr[5]), .fw_we(obs[424]), .fw_wd(obs[425 +: 8]), .fw_be(obs[433 +: 4]), .pen(keys[0]), .tx(8'h55), .ty(8'h33), .kx, .ky, .ox, .oy, .pen_down(obs[437]));
    snd_@K@ u_snd (.clk, .rst, .snd_req, .io_ack, .reg_ack_i(rr[8][31] && rr[9][31]), .reg_rdata_i(rr[6]), .snd_ack, .snd_rdata, .busy(snd_busy)); assign snd_a = snd_ack, obs[438] = snd_ack, obs[439] = wf_ack;
    wire wm_req; wif_@K@ u_wf (.clk, .rst, .wf_req, .io_we, .wf_on, .wm_ack(wm_req && rr[9][30:29] == 0), .io_be, .io_addr, .io_wdata, .vs_rdata(vs), .wf_ack, .wf_irq(obs[440]), .wf_rdata, .wf_vr,
        .wm_req, .wm_we(obs[441]), .wm_be(obs[445:442]), .wm_wdata(obs[446 +: 32]), .wm_addr(obs[478 +: 19]));
    assign obs[497] = wm_req, obs[1023:498] = '0;
@TIE@endmodule
'''
new, old = sys.argv[2], sys.argv[3]
for k, f in (('new', new), ('old', old)):
    snd = cut(f, "        always_ff @(posedge clk) step <= !rst && sys_f1024;     // one clk (the timers' divider)\n", '        wire [1:0]   r_size')
    wif = cut(f, '    end else if (WIFI == 3) begin : g_wifi_store\n', '    end else begin : g_wifi_none')
    if 'LDS' in wif: wif = "    localparam bit LDS = 0; wire ld_st = 0, ld_z = 0; logic [12:1] wl_pa;\n" + wif          # (nds_top's names outside the block)
    assert ('RDZ' in snd) == (k == 'new') and ('RDZ ?' in wif) == (k == 'new')
    s += (f'module snd_{k} (input clk, rst, snd_req, io_ack, reg_ack_i, input [31:0] reg_rdata_i, output logic snd_ack, output logic [31:0] snd_rdata, output busy);\n'
          f'    localparam bit RDZ = 1; initial snd_rdata = 0;\n{snd}    assign reg_ack = reg_ack_i; assign reg_rdata = reg_rdata_i; assign busy = r_busy;\nendmodule\n')
    s += (f'module wif_{k} (input clk, rst, wf_req, io_we, wf_on, wm_ack, input [3:0] io_be, input [23:2] io_addr, input [31:0] io_wdata, vs_rdata, output wf_ack, wf_irq, output [31:0] wf_rdata, output [1:0] wf_vr,\n'
          f'    output wm_req, wm_we, output [3:0] wm_be, output [31:0] wm_wdata, output [20:2] wm_addr);\n    localparam bit RDZ = 1; localparam integer WIFI_PORT = 1;\n'
          + ('' if 'assign wf_vr' in wif else "    assign wf_vr = 2'd0;\n") + wif + 'endmodule\n')
    n = k == 'new'
    s += (SIDE.replace('@K@', k).replace('@OLD@', '' if n else 'old_').replace('@RDZ@', '.RDZ(1), ' if n else '')
          .replace('@IOP@', '.sys_rd, .wf_on, .gx_on, .io_rdlo,' if n else '').replace('@SYP@', '.sys_rd,' if n else '')
          .replace('@TIE@', '' if n else "    assign gx_on = 1'b0, wf_on = 1'b0, sys_rd = 1'b0, io_rdlo = 16'd0;\n"))
sys.stdout.write(s)
