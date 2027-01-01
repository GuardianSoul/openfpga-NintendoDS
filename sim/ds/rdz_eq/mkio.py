#!/usr/bin/env python3
# mkio.py TB_IORAM NEW_TOP OLD_TOP: rdz_eq's bench of the I/O units, from sim/sys/ioram's (its random accesses of both CPUs, held as nds_fabric
# holds them): nds_io + nds_sys + nds_spi and nds_top's sound word and WiFi block (its own text, cut out of both versions of nds_top.sv)
# with RDZ against the versions before it. The other devices' words are random in every clock; nds_disp's and nds_cart's are 0 on the
# new side but in the clock after a read's request, as those blocks give them. Every clock: every other output the same; in the
# clock of a read's answer the word that the fabric makes of the new side's parts is the old side's; in every other clock all parts are 0
# (but the sound word in snd_ack's clock, the one before io_ack; mkall.py's bench has the fabric in it and shows that no load takes it)
import re, sys
s = open(sys.argv[1]).read()
def rep(a, b, n=1):
    global s
    assert s.count(a) == n, (s.count(a), a)
    s = s.replace(a, b)
def cut(f, a, b):
    t = open(f).read(); i = t.index(a); assert t.count(a) == 1, a
    return t[i + len(a):t.index(b, i)]
SND, WIF = [], []
for k, f in (('new', sys.argv[2]), ('old', sys.argv[3])):
    snd = cut(f, '        always_ff @(posedge clk) step <= !rst && sys_f1024;     // one clk (the timers\' divider)\n', '        wire [1:0]   r_size')
    wif = cut(f, '    end else if (WIFI == 3) begin : g_wifi_store\n', '    end else begin : g_wifi_none')
    if 'LDS' in wif: wif = "    localparam bit LDS = 0; wire ld_st = 0, ld_z = 0; logic [12:1] wl_pa;\n" + wif          # (nds_top's names outside the block)
    SND.append(f'module snd_{k} (input clk, rst, snd_req, io_ack, reg_ack_i, input [31:0] reg_rdata_i, output logic snd_ack, output logic [31:0] snd_rdata, output busy);\n'
               f'    localparam bit RDZ = 1; initial snd_rdata = 0;\n{snd}    assign reg_ack = reg_ack_i; assign reg_rdata = reg_rdata_i; assign busy = r_busy;\nendmodule\n')
    WIF.append(f'module wif_{k} (input clk, rst, wf_req, io_we, wf_on, wm_ack, input [3:0] io_be, input [23:2] io_addr, input [31:0] io_wdata, vs_rdata, output wf_ack, wf_irq, output [31:0] wf_rdata, output [1:0] wf_vr,\n'
               f'    output wm_req, wm_we, output [3:0] wm_be, output [31:0] wm_wdata, output [18:0] wm_addr);\n    localparam bit RDZ = 1; localparam integer WIFI_PORT = 1;\n'
               + ('' if 'assign wf_vr' in wif else '    assign wf_vr = 2\'d0;\n') + wif + 'endmodule\n')
assert 'RDZ' in SND[0] and 'RDZ' in WIF[0] and 'RDZ' not in SND[1].split('initial snd')[1] and 'RDZ ?' not in WIF[1]
rep('module tb_ioram;', 'module tb_rdz_io;')
for a, b in (("32'h2222_1111", 'D.disp'), ("32'h3333_1111", 'D.cart'), ("32'h4444_1111", 'D.spi'), ("32'h5555_1111", 'D.rtc'), ("32'h6666_1111", 'D.snd'), ("32'h7777_1111", 'D.gx'), ("32'h8888_1111", 'D.wf'),
             ('.snd_ack(dly)', '.snd_ack(D.sa)'), ('.wf_ack(dly)', '.wf_ack(D.wa)'), ('.gxp_rdata()', '.gxp_rdata(D.gxp)')): rep(a, b)
rep('`define IO(M, NM, P, S, SR, RD, MP)', '`define IO(M, NM, D, P, S, SR, RD, MP)'); rep('.PWC(1), .NO_ID(1),', '.A7P(1), .PWC(1), .NO_ID(1),')
rep('`IO(nds_io, n_io, `CM .MR_X(1), n_i, n_sr, n_rd, `CM .mrs_o(msel)', '`IO(nds_io, n_io, nd, `CM .MR_X(1) `CM .RDZ(1), n_i, n_sr, n_rd, `CM .sys_rd(sys_rd) `CM .wf_on(wf_on) `CM .gx_on(gx_on) `CM .io_rdlo(rdlo) `CM .mrs_o(msel)')
rep('`SYS(nds_sys, n_sy, `CM .RG1(1) `CM .MA1(MA1), n_s, n_i.sq, n_sr, `CM', '`SYS(nds_sys, n_sy, `CM .RG1(1) `CM .RDZ(1) `CM .MA1(1), n_s, n_i.sq, n_sr, `CM .sys_rd(sys_rd) `CM')
rep('`IO(old_nds_io, o_io, , o_i, o_sr, o_rd, )', '`IO(old_nds_io, o_io, od, `CM .MR_X(1), o_i, o_sr, o_rd, `CM .mrs_o(omsel) `CM .mrr_o(omreq) `CM .mri_o(omi) `CM .mrb_o(omb) `CM .mrm_o(omk) `CM .mrv_o(omo))')
rep('`SYS(old_nds_sys, o_sy, , o_s, o_i.sq, o_sr, )', '`SYS(old_nds_sys, o_sy, `CM .RG1(1) `CM .MA1(1), o_s, o_i.sq, o_sr, `CM .mx_sel(omsel) `CM .mx_req(omreq) `CM .mx_i(omi) `CM .mx_be(omb) `CM .mx_mk(omk) `CM .mx_or(omo))')
rep('    logic msel, mreq;', '''    // the devices: their words, and the acks of the slow ones
    typedef struct packed { logic [31:0] disp, cart, spi, rtc, snd, gx, wf, gxp; logic sa, wa; } dw_t;
    dw_t nd, od; logic [31:0] rw [7]; logic sys_rd, wf_on, gx_on, omsel, omreq; logic [15:0] rdlo; logic [3:0] omi, omb; logic [31:0] omk, omo;
    always_ff @(posedge clk) for (int k = 0; k < 7; k++) rw[k] <= $urandom;
    logic q_disp = 0, q_cart = 0;                           // a read's request a clock ago
    always_ff @(posedge clk) begin q_disp <= n_i.dq && !io_we; q_cart <= n_i.cq && !io_we; end
    assign od.disp = rw[0], nd.disp = rw[0] & {32{q_disp}}, od.cart = rw[1], nd.cart = rw[1] & {32{q_cart}};
    assign od.rtc = {16'd0, rw[2][15:0]}, nd.rtc = od.rtc, od.gx = rw[3], nd.gx = rw[3];
    // nds_spi, both with the same firmware and pen
    typedef struct packed { logic irq, po, fr, fw, pd; logic [1:0] bl; logic [15:0] fa; logic [7:0] wd; logic [3:0] fb; } spo_t;
    spo_t ns_p, os_p;
    `define SPI(M, NM, P, D, S, O) M #(.FWR(1), .TCQ(1) P) NM (.clk, .rst, .tick, .io_req(S.spq), .io_we, .io_be, .io_wdata, .io_rdata(D.spi), .irq(O.irq), .pwr_off(O.po), .bl_off(O.bl), \\
        .fw_req(O.fr), .fw_addr(O.fa), .fw_half(1'b0), .fw_ack(rw[4][0]), .fw_rdata(rw[5]), .fw_we(O.fw), .fw_wd(O.wd), .fw_be(O.fb), .pen, .tx(8'h55), .ty(8'h33), .kx(S.kx), .ky(S.ky), .ox(S.ox), .oy(S.oy), .pen_down(O.pd));
    `define CM ,
    `SPI(nds_spi, n_sp, `CM .RDZ(1), nd, n_i, ns_p)
    `SPI(old_nds_spi, o_sp, , od, o_i, os_p)
    // nds_top's sound word and WiFi block
    wire nb, ob; wire [1:0] nvr, ovr; wire [53:0] nwm, owm; wire nwi, owi;
    snd_new n_sn (.clk, .rst, .snd_req(n_i.snq), .io_ack(n_i.ack), .reg_ack_i(dly), .reg_rdata_i(rw[6]), .snd_ack(nd.sa), .snd_rdata(nd.snd), .busy(nb));
    snd_old o_sn (.clk, .rst, .snd_req(o_i.snq), .io_ack(o_i.ack), .reg_ack_i(dly), .reg_rdata_i(rw[6]), .snd_ack(od.sa), .snd_rdata(od.snd), .busy(ob));
    wif_new n_wf (.clk, .rst, .wf_req(n_i.wq), .io_we, .wf_on, .wm_ack(dly && nwm[53]), .io_be, .io_addr, .io_wdata, .vs_rdata(rw[5]), .wf_ack(nd.wa), .wf_irq(nwi), .wf_rdata(nd.wf), .wf_vr(nvr), .wm_req(nwm[53]), .wm_we(nwm[52]), .wm_be(nwm[51:48]), .wm_wdata(nwm[47:16]), .wm_addr(nwm_a));
    wif_old o_wf (.clk, .rst, .wf_req(o_i.wq), .io_we, .wf_on(1'b0), .wm_ack(dly && owm[53]), .io_be, .io_addr, .io_wdata, .vs_rdata(rw[5]), .wf_ack(od.wa), .wf_irq(owi), .wf_rdata(od.wf), .wf_vr(ovr), .wm_req(owm[53]), .wm_we(owm[52]), .wm_be(owm[51:48]), .wm_wdata(owm[47:16]), .wm_addr(owm_a));
    wire [18:0] nwm_a, owm_a; assign nwm[15:0] = nwm_a[15:0], owm[15:0] = owm_a[15:0];
    // what the fabric makes of the new side's parts (nds_fabric RDZ; its own bench checks that)
    wire [31:0] n_w = n_rd | {16'd0, rdlo} | ({32{gx_on}} & nd.gxp) | {{16{nvr[1]}} & rw[5][31:16], {16{nvr[0]}} & rw[5][15:0]};
    longint zb = 0, kind [16]; initial for (int k = 0; k < 16; k++) kind[k] = 0;
    logic msel, mreq;''')
rep('''    `define CM ,
    `IO(nds_io''', '''    `IO(nds_io''')
rep('(n_i.ack || o_i.ack) && !we_q && n_rd !== o_rd;', '(n_i.ack || o_i.ack) && !we_q && n_w !== o_rd;')
rep('            if (n_i !== o_i || ns !== os || dr) begin', '''            if (n_i.ack && !we_q) kind[n_io.dev_q] <= kind[n_io.dev_q] + 1;
            if (!n_i.ack && ({n_rd, rdlo, gx_on, nvr} !== '0 || n_w !== 32'd0) && !(nd.sa && n_w === nd.snd)) begin     // (the sound word comes a clock earlier, with snd_ack: the access is still waited for)
                zb <= zb + 1; bad <= bad + 1;
                if (zb < 4) $display("clock %0d: a word without an answer: %08x %04x %b %b (last access %07x)", n, n_rd, rdlo, gx_on, nvr, {a_q, 2'b00});
            end
            else if ({ns_p, nwm, nwm_a, nwi, nb, nd.sa, nd.wa} !== {os_p, owm, owm_a, owi, ob, od.sa, od.wa}) begin
                bad <= bad + 1; if (bad < 6) $display("clock %0d: SPI, sound or WiFi differs", n);
            end
            else if (n_i !== o_i || ns !== os || dr) begin''')
rep('n_rd, o_rd);', 'n_w, o_rd);')
rep('        if (late != 0)', '''        $write("reads by device:"); for (int k = 0; k < 16; k++) if (kind[k] != 0) $write(" %0d: %0d,", k, kind[k]); $display(" words without an answer %0d", zb);
        if (late != 0)''')
# more reads of the slow devices, and the WiFi registers whose answers are made up (0x03C, 0x15C, 0x180, 0x214, the data ports)
rep("        else if (k < 97) a = R(12'h400);", """        else if (k < 95) begin automatic logic [9:0] wr [] = '{10'h00F, 10'h057, 10'h060, 10'h085, 10'h018, 10'h01C, 10'h016, 10'h01A, 10'h056, 10'h123};
            c = 1; a = 22'h20_0000 + wr[R(10)] + (R(8) == 0 ? 22'h1000 : 0); end
        else if (k < 96) begin automatic int unsigned j = R(4); c = j != 3; a = j == 0 ? 22'h070 : j == 1 ? 22'h04E : j == 2 ? 22'h100 + R(64) : 22'h100 + R(256); end   // SPI, clock, sound, the 3D engine
        else if (k < 97) a = R(12'h400);""")
sys.stdout.write(s + ''.join(SND + WIF))
