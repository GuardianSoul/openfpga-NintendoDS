#!/usr/bin/env python3
# fab_rdor_eq's bench from fab_dsrc_eq's (one port list to keep): both sides take dm_src, the fabric's configuration
# is the bench's parameters, the masters' addresses fall in every region, an ARM9 block is a read when A9_BW is 0, a
# DMA unit is marked as sys_dma marks it, and rdata's loads are counted by source (through u_b's state: the numbers
# are st_t's and tgt_t's)
import re, sys
s = open(sys.argv[1]).read()
def rep(a, b, n=1):
    global s
    assert s.count(a) == n, (s.count(a), a)
    s = s.replace(a, b)
rep('module tb_fab_dsrc_eq #(parameter integer RA = 1, parameter integer B8 = 1);',
    'module tb_fab_rdor_eq #(parameter integer RA = 1, parameter integer B8 = 1, parameter integer BW = 1, parameter integer BS = 0,\n'
    '                        parameter integer CWF = 0, parameter integer POWD = 0, parameter integer PACE = 52, parameter integer PMM = 36,\n'
    '                        parameter integer A7F = 1, parameter integer UALL = 0, parameter integer GBA = 0);')
old = '#(.MR_BLOCK(1), .OAM_SHARE(1), .A7_IO(1), .DMA_FAST(1), .DMA_RA(RA), .DMA_B8(B8), .DMA_PACE(52), .DMA_PACE_GX(34), .DMA_GX(3), .DMA_PW(1), .DMA_IOF(1), .GX_REL(1), .DMA_PMM(36))'
new = ('#(.MR_BLOCK(1), .OAM_SHARE(1), .A7_IO(1), .DMA_FAST(1), .DMA_RA(RA), .DMA_B8(B8), .DMA_PACE(PACE), .DMA_PACE_GX(34), .DMA_GX(3), .DMA_PW(1), '
       '.DMA_IOF(1), .GX_REL(1), .DMA_PMM(PMM), .A9_BW(BW), .BOOT_SRAM(BS), .A9_CWF(CWF), .PO_WD(POWD), .A7_FIRST(A7F), .DMA_UALL(UALL), .GBA_SLOT(GBA))')
rep(old, new, 2)
rep('u_a (.clk, .rst, .wramcnt, .pb_busy, .dm_req, .dm_we, .dm_cpu, .dm_size32, .dm_addr, .dm_unit,',
    'u_a (.clk, .rst, .wramcnt, .pb_busy, .dm_req, .dm_we, .dm_cpu, .dm_size32, .dm_addr, .dm_src, .dm_unit,')
rep('.a9_n8,', '.a9_n8(a9_n8 && (BW != 0 || !a9_we)),', 2)
# without DMA_UALL sys_dma marks a unit only on a 32-bit ARM9 read of main RAM (sys_dma `unit`); a unit read of an I/O
# register never leaves S_GO (io_go2 waits for !u), in the reference too, and the bench would sit there
rep('.dm_unit,', ".dm_unit(dm_unit && (UALL != 0 || (dm_addr[31:24] == 8'h02 && dm_size32 && !dm_cpu && !dm_we))),", 2)
rep('''    function automatic logic [31:0] dmaddr(input logic [31:0] r);
        return (r[3:0] < 4'd12) ? {8'h02, 14'd0, r[9:2], 2'b00} : r;   // mostly a 256-byte main-RAM window
    endfunction''',
'''    function automatic logic [31:0] rgaddr(input logic [31:0] r, input logic [3:0] k);
        case (k)
            4'd0, 4'd1, 4'd2: return {8'h02, 14'd0, r[9:0]};    // the main-RAM window (line hits)
            4'd3:  return {8'h03, r[23:0]};
            4'd4, 4'd5: return {8'h04, r[23:0]};
            4'd6:  return {8'h05, r[23:0]};
            4'd7:  return {8'h06, r[23:0]};
            4'd8:  return {8'h07, r[23:0]};
            4'd9:  return {8'h08, r[23:0]};
            4'd10: return {8'h00, r[23:0]};
            4'd11: return {8'hFF, r[23:0]};
            default: return r;
        endcase
    endfunction
    function automatic logic [31:0] dmaddr(input logic [31:0] r);
        return (r[3:0] < 4'd9) ? {8'h02, 14'd0, r[9:2], 2'b00} : rgaddr(r, r[7:4]);   // mostly a 256-byte main-RAM window
    endfunction''')
for m in ('a9', 'a7', 'sn'):
    rep(f"        {m}_addr <= 32'($urandom);", f"        {m}_addr <= rgaddr($urandom, 4'($urandom));")
rep('    always @(posedge clk) if (cyc == ncyc) begin',
'''    // rdata's loads by source: line buffer, all ones (GBA slot), zeros, boot ROM, palette, OAM, main RAM, I/O, VRAM, WRAM/BIOS
    integer ld [10];
    initial for (int i = 0; i < 10; i++) ld[i] = 0;
    always @(posedge clk) if (!rst && u_b.rd_ld) begin
        if (u_b.st == 3'd1) ld[u_b.tgt == 4'd1 ? 0 : u_b.tgt == 4'd11 ? 1 : 2]++;
        if (u_b.st == 3'd2) ld[u_b.tgt_q == 4'd6 ? 3 : u_b.tgt_q == 4'd8 ? 4 : 5]++;
        if (u_b.st == 3'd4) ld[6]++;
        if (u_b.st == 3'd5) ld[u_b.tgt_q == 4'd7 ? 7 : 8]++;
        if (u_b.st == 3'd7) ld[9]++;
    end
    always @(posedge clk) if (cyc == ncyc) begin
        $display("fab_rdor_eq loads: lb %0d ones %0d zeros %0d boot %0d pal %0d oam %0d main %0d io %0d vram %0d wram/bios %0d",
                 ld[0], ld[1], ld[2], ld[3], ld[4], ld[5], ld[6], ld[7], ld[8], ld[9]);''')
rep('$display("fab_dsrc_eq: %0d cycles,', '$display("fab_rdor_eq: %0d cycles,')
# GBA_SLOT (NDSPlay062b): the slot's inputs random on both sides, its request outputs left open (rdata is what differs)
rep('.vr_ack, .vr_rdata,', '.vr_ack, .vr_rdata, .gb_on, .gb_own7, .gb_ack, .gb_dv, .gb_rom, .gb_rdata, .gb_req(), .gb_addr(),', 2)
rep('    logic  vr_ack;', '    logic  vr_ack;\n    logic  gb_on, gb_own7, gb_ack, gb_dv, gb_rom;\n    logic [31:0] gb_rdata;')
rep("        a9_req <= 1'($urandom);", "        a9_req <= 1'($urandom);\n        gb_on <= ($urandom % 4) != 0; gb_own7 <= 1'($urandom); gb_ack <= 1'($urandom); gb_dv <= 1'($urandom);\n        gb_rom <= 1'($urandom); gb_rdata <= 32'($urandom);")
sys.stdout.write(s)
