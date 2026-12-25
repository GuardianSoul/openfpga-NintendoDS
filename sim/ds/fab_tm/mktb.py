#!/usr/bin/env python3
# fab_tm's bench from fab_rdor_eq's (which comes from fab_dsrc_eq's: one port list to keep): SS_Q 1 on both sides, SQ_T 1 on the
# new one, DMA_RAW and DMA_IOF as given, the save program's inputs random but slow, half of the masters' addresses in the I/O
# registers' page (a few registers each, so writes to the same one follow each other), the copy queue compared too.
import sys
s = open(sys.argv[1]).read()
def rep(a, b, n=1):
    global s
    assert s.count(a) == n, (s.count(a), a)
    s = s.replace(a, b)
rep('module tb_fab_rdor_eq #(', 'module tb_fab_tm #(parameter integer IOF = 1, parameter integer RAW = 1, parameter integer SQT = 1, parameter integer ACKQ = 0, parameter integer TM = 0, parameter integer FRO = 0, parameter integer SSM = 0, ')
rep('nds_fabric_ref #(', 'nds_fabric_ref #(.SS_Q(1), `CUTS .DMA_RAW(RAW), ')
rep('    nds_fabric #(', '    nds_fabric #(.SS_FRO(FRO), .SS_Q(1), `CUTS .DMA_RAW(RAW), .SQ_T(SQT), .ACKQ(ACKQ), .GSEL((TM & 4) != 0), .UGO((TM & 8) != 0), .IOHQ((TM & 16) != 0), .FQ3((TM & 32) != 0), .UGA((TM & 128) != 0), ')
# FQ3: the ARM9's flag for the geometry ports beside its address (arm9_mem b_gx), random when it asks for nothing
i = s.index('    nds_fabric #('); assert s[i:].count('.a9_tmr,') == 1; s = s[:i] + s[i:].replace('.a9_tmr,', '.a9_tmr, .a9_gx(a9_req ? a9_we && a9_addr[27:12] == 16\'h4000 && a9_addr[11:9] == 3\'b010 : a9_addr[31]),')
rep('.DMA_IOF(1)', '.DMA_IOF(IOF)', 2)
rep('.vr_ack, .vr_rdata,', '.vr_ack, .vr_rdata, .ss_mode, .ss_win, .ch_win(1\'b0),', 2)
rep('    logic  vr_ack;', '    logic  vr_ack;\n    logic  ss_mode = 0, ss_win = 0;')
rep("        a7_we <= 1'($urandom);", "        a7_we <= cyc[13] || 1'($urandom);"); rep("        a9_we <= 1'($urandom);", "        a9_we <= cyc[13] || 1'($urandom);")
rep("        a9_req <= 1'($urandom);", "        a9_req <= 1'($urandom); if (SSM == 0 || SSM == 2 && u_a.st == 0) begin if ($urandom % (SSM == 2 ? 40 : 400) == 0) ss_mode <= !ss_mode; if ($urandom % (SSM == 2 ? 40 : 400) == 0) ss_win <= !ss_win; end")
# SSM (SS_FRO): 0 the save program's inputs change at any clock, 1 never (no request), 2 only while the fabric is idle
# DMA runs with a read-ahead (dm_ln was open: with DMA_B16 none ever started): stretches with the DMA asking nearly every clock from a
# 256-byte window to outside main RAM (or, one in eight, posting to it) and the other masters rarely
rep('.dm_addr, .dm_src, .dm_unit(', '.dm_addr, .dm_src, .dm_ln, .dm_unit(', 2)
rep('    logic  vr_ack;', '    logic  vr_ack;\n    logic [1:0] dm_ln; wire strm = cyc[12:11] == 2\'d3;')
rep("        gb_on <= ", "        dm_ln <= 2'($urandom);\n        gb_on <= ")
rep("        oam_cq <= 32'($urandom);\n    end", '''        oam_cq <= 32'($urandom);
        if (strm) begin
            dm_req <= ($urandom % 8) != 0; dm_we <= ($urandom % 8) == 0; dm_cpu <= 1'b0; dm_size32 <= ($urandom % 8) != 0; dm_unit <= ($urandom % 8) != 0;
            dm_addr <= {8'h02, 16'd0, 8'($urandom) & 8'hFC}; dm_dst <= {5'd0, 3'(($urandom % 8) == 0 ? 2 : 4 + $urandom % 4), 14'd0, 8'($urandom) & 8'hFC, 2'b00};
            a9_req <= ($urandom % 16) == 0; a7_req <= ($urandom % 16) == 0; sn_req <= ($urandom % 32) == 0;
        end
    end''')
# the SRAM slow for stretches, so that the queue fills
rep("        fx_done <= 1'($urandom);", "        fx_done <= cyc[13] ? ($urandom % 1500) == 0 : 1'($urandom);")
rep('''        case (k)
            4'd0, 4'd1, 4'd2:''', '''        if (cyc[14] && r[31:29] != 3'd0) return {8'h04, 16'h0000, 4'd0, r[3:0]};      // stretches of the same four registers
        if (r[31] || cyc[13]) case (r[30:28])                               // the registers: 0x000, 0x400, 0x600, 0x610, 0xC00, 0x1000, any, near
            3'd0: return r[27] ? {8'h04, 16'h0001, r[26:25] == 2'd0 ? 8'hC0 : r[26:25] == 2'd1 ? 8'h38 : r[7:0]} : {8'h04, 16'h0000, r[7:0]};     // (0x1C0 SPI, 0x138 RTC)
            3'd1: return {8'h04, 16'h0004, r[7:0]};
            3'd2: return {8'h04, 16'h0006, 3'b000, r[4:0]};
            3'd3: return {8'h04, 16'h000C, r[7:0]};
            3'd4: return {8'h04, 16'h0010, r[7:0]};
            3'd5: return {8'h04, 10'd0, r[13:0]};
            3'd6: return {8'h04, 8'd0, 8'h20, 4'd0, r[3:0]};
            default: return {8'h04, 20'h00004, r[3:0]};
        endcase
        else case (k)
            4'd0, 4'd1, 4'd2:''')
rep('    always @(posedge clk) if (cyc == ncyc) begin', '''    // the queue itself, and what the run reached
    integer q_wr = 0, q_mg = 0, q_mv = 0, q_full = 0, q_x = 0;
    always @(posedge clk) if (!rst) begin
        if ({u_a.st, u_a.sq_tv, u_a.sq_on, u_a.sq_w, u_a.sq_r, u_a.fr_own, u_a.done} !== {u_b.st, u_b.sq_tv, u_b.sq_on, u_b.sq_w, u_b.sq_r, u_b.fr_own, u_b.done}
            || u_a.sq_tv && {u_a.sq_ta, u_a.sq_tb, u_a.sq_td} !== {u_b.sq_ta, u_b.sq_tb, u_b.sq_td}
            || u_a.sq_ev !== u_b.sq_ev || u_a.sq_mv !== u_b.sq_mv) begin errs++; if (errs < 10) $display("DIFF cycle %0d the copy queue", cyc); end
        if (u_a.sq_ev && u_a.sq_ok) begin
            q_wr++; if (u_a.sq_eq) q_mg++;
            if (u_a.sq_tv && !u_a.sq_eq && u_a.sq_ta[10:0] == u_a.addr[12:2]) q_x++;
        end
        if (u_a.sq_mv) q_mv++;
        if (u_a.sq_ev && !u_a.sq_ok) q_full++;
    end
    always @(posedge clk) if (cyc == ncyc) begin
        $display("fab_tm queue: %0d copies, %0d merged, %0d queued, %0d clocks a write waited for room, %0d after the other CPU's same register", q_wr, q_mg, q_mv, q_full, q_x);''')
# FAB_TM bits 2-4: what the run reached, and nds_io behind the new fabric: its request to nds_gpu3d on 0x340-35F is io_cr
rep('''    always @(posedge clk) if (cyc == ncyc) begin''', '''    integer t_hit = 0, t_a9 = 0, t_gx = 0, t_u = 0, t_cr = 0, t_hold = 0, t_pw = 0;
    wire gx_rq; wire cr = u_b.io_cr;
    nds_io #(.A7P((TM & 64) != 0)) u_io (.clk, .rst, .io_req(io_req_b), .io_pre(u_b.io_pre), .snd_real(1'b1), .io_cpu(io_cpu_b), .io_we(io_we_b), .io_be(io_be_b), .io_addr(io_addr_b), .io_wdata(io_wdata_b), .gx_req(gx_rq), .gx_real(1'b1), .io_cart_hit(1'b0), .io_cart_reg(3'd0));
    always @(posedge clk) if (!rst) begin
        if (u_b.st == 0 && u_b.grant[0] && u_b.ra_busy) t_hit++;
        if (u_b.st == 0 && u_b.grant[1]) begin t_a9++; if (u_b.a9gx) t_gx++; end
        if (u_b.st == 1 && u_b.u && u_b.tgt == 4'd1 && u_b.lb_hit) t_u++;
        if (u_b.st == 1 && u_b.u && u_b.pw_v) t_pw++;
        if (TM[4] && cr) t_cr++;
        if (TM[4] && cr !== (gx_rq && io_addr_b[11:5] == 7'b0011010)) begin errs++; if (errs < 10) $display("DIFF cycle %0d io_cr %b, nds_io's gx_req %b, address %h", cyc, cr, gx_rq, {io_addr_b, 2'b00}); end
        if (u_b.io_pre && (u_b.gx_hold || u_b.pk_hold)) t_hold++;
    end
    always @(posedge clk) if (cyc == ncyc) begin
        if (TM[6]) $display("fab_tm A7P: %0d requests to the ARM7's own devices, %0d clocks with a held request of the ARM9", u_io.n_a7p, u_io.n_hold);
        $display("fab_tm reached: %0d DMA grants in a read-ahead, %0d ARM9 grants (%0d to the GX port), %0d unit reads that hit, %0d requests on 0x340-35F, %0d clocks held, %0d clocks a unit's read waited for a posted word", t_hit, t_a9, t_gx, t_u, t_cr, t_hold, t_pw);''')
rep('''            3'd5: return {8'h04, 10'd0, r[13:0]};''', '''            3'd5: return r[27] ? {r[26:25] == 2'd0 ? 8'h02 : r[26:25] == 2'd1 ? 8'h07 : 8'h04, 16'h0003, 1'b0, 2'b10, r[4:0]} : {8'h04, 10'd0, r[13:0]};''')
rep('$display("fab_rdor_eq: %0d cycles,', '$display("fab_tm: %0d cycles,')
rep('fab_rdor_eq loads', 'fab_tm loads')
# (FQ3: main RAM and OAM at the 3D registers' offset too: they can hold S_GO)
# the card's DMA_B16 on both sides (PWSD's own check needs a sound request that holds still, which random inputs do not)
sys.stdout.write('`define CUTS .DMA_B16(1),\n' + s)
