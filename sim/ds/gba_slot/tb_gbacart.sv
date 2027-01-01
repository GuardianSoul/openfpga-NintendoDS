// Back end B (rtl/pocket/nds_gba_cart.sv) behind nds_gbaslot (CART=1, ext), with core_top_ds's cache-port routing, against
// pin models of what can be in the Pocket's cartridge slot.
//   +mode=gba     a GBA cartridge (ROM with a valid header, an SRAM on /CS2): the slot comes up (ok), then the fabric's
//                 random ROM reads and save reads/writes beside the DS card's own cache traffic must return the model's
//                 bytes and words;
//   +mode=gb      a GB/GBC cartridge (data bus on A[23:16], drives it on /RD with A15 low, or with /CS low: its RAM):
//                 gb, never ok, and /CS, /CS2, /WR never low;
//   +mode=empty   nothing (the pins float high, the translators' pull-ups): never ok, never gb;
//   +mode=emptylo nothing, the pins reading low: never ok, never gb;
//   +mode=badsig  a GBA cartridge whose header byte 0xB2 is not 0x96: never ok;
//   +mode=flash   a GBA cartridge with a 128 KiB flash chip (Macronix MX29L010, ID 0xC2 0x09; GBATEK "GBA Cart Backup
//                 Flash ROM") as Pokemon Emerald's: the DS game's sequence (CTRDG_IdentifyAgbBackup, then reads): the ID
//                 through AA@5555 55@2AAA 90@5555 and bytes 0, 1, then F0; a bank switch (B0, bank at 0); a byte
//                 program (A0) and a sector erase (80 AA 55 30), each polled until done; reads of both banks. The chip
//                 sees /CS2 through a slower path than the strobes (pin30's own translator; 4 clocks here);
//   +mode=paddle, grip, motion, rumble (with -DDEV1): a DS accessory: no header; some data lines pulled low on a ROM read (0xEFFF, 0xF9FF, 0xFCFF, 0xFFFD), and
//                 a line nobody drives KEEPS what was on it (no pull-ups at all, the worst case). ROM reads at any address must return those bits, the
//                 save region its own bytes (paddle: the 12-bit count at 0, 1 and zeros, a write resets it, no answer without PHI at 4.19 MHz;
//                 grip: the keys at 0, which only pull lines low; motion: the next 2 bits at every read, so one /RD a read), ROM writes
//                 (halfwords) must arrive at their address once. PHI's period is measured at all four rates.
//   +mode=mempak (DEV1): the DS Memory Expansion Pak: a header with byte 0xB2 = 0x96, 8 MiB of RAM at 0x09000000 that answers and takes writes only after a 1 at
//                 0x08240000 (32 K halfwords modeled); 32-bit writes, one a clock group apart from 16-bit ones, must land in both halfwords in the low, high order;
//   +mode=slide (DEV1): an accessory that answers nothing at the header (as the Slide Controller, whose /RD gate wants A19): opened blind, its bit
//                 on AD0 read with A19 high, all ones elsewhere, ROM writes seen; the checks go on between the accesses;
//   +mode=hotgb (DEV1): an empty slot, opened blind, then a GB cartridge pushed in: found, left alone, and accesses running into the check still end.
//   +mode=late    a GBA cartridge whose power comes up after the first attempt (the pins float until then): ok by a
//                 later attempt, then as gba.
// Every access: the address on AD at least 6 clocks before /CS falls and 6 after, AD released 6 clocks before /RD.
// Every save access: /RD or /WR at least 12 clocks after /CS2 falls and /CS2 at least 6 clocks after they rise, the
// address (and a write's byte) driven and unchanged while /CS2 is low.
// Every mode: FAIL when the core drives a pin group the cartridge drives in the same clock.
//   +seed=N +ops=N
`timescale 1ns/1ps
module tb_gbacart;
    logic clk = 0, rst = 1, tick = 0;
    always #5 clk = !clk;
    always @(posedge clk) tick <= !tick;
    logic slow = 0; int sl = 0;                     // the long waits' tick (core_top_ds: frame_pulse), every 100 clocks here
    always @(posedge clk) begin sl <= sl == 99 ? 0 : sl + 1; slow <= sl == 99; end
    string mode;
    int seed, ops, errors = 0;
    task automatic fail(input string m);
        $display("FAIL %s at %0t", m, $time); errors++;
        if (errors > 5) $finish;
    endtask

    // ---------------------------------------------------------------- the slot unit and its fabric side
    logic [4:0]  tm = 5'd0;
    logic        req = 0, we = 0;
    logic [25:0] addr;
    logic [3:0]  be;
    logic [31:0] wd;
    wire         x_hi;
    logic [1:0]  phs = 0; wire phi;
`ifdef DEV1
    localparam DEV = 1;
`else
    localparam DEV = 0;
`endif
    logic        ack, dv, rom;
    logic        c_req = 0; logic [31:4] c_addr; logic c_ack, c_rvalid;
    logic        p_req; logic [31:4] p_addr; logic p_ack, p_rvalid;
    logic        cs_req = 0; logic cs_ack;
    logic        s_req, s_we, s_gba; logic [19:2] s_addr; logic [3:0] s_be; logic [31:0] s_wdata;
    logic        x_req, x_ack;
    logic        en = 0, want = 0, quiet;            // want: Core Setting "GBA Slot" at Cartridge; en: core_top_ds gba_ext
`ifdef GC_EXT_MUT
    always @(posedge clk) en <= want;                                             // (mutant: at once, as before)
`else
    always @(posedge clk) if (quiet) en <= want;
`endif
    nds_gbaslot #(.CART(1), .DEV(DEV)) slot (.clk, .rst, .tick, .tm, .req, .we, .addr, .be, .wd(wd[7:0]), .ack, .dv, .rom,
        .c_req, .c_addr, .c_ack, .c_rvalid, .p_req, .p_addr, .p_ack, .p_rvalid,
        .cs_req, .cs_we(1'b0), .cs_addr(18'd0), .cs_be(4'h0), .cs_wdata(32'd0), .cs_ack,
        .s_req, .s_we, .s_gba, .s_addr, .s_be, .s_wdata, .s_ack(1'b0), .ext(en), .quiet, .x_req, .x_hi, .x_ack);
    // core_top_ds: bit 29 to the cartridge, the rest to the ROM cache (x_cart, modeled), read data from whoever answers
    wire         gc_r = en && p_addr[29];
    logic        xc_ack = 0, xc_rvalid = 0; logic [31:0] xc_rdata;
    wire         gc_rack, gc_rvalid, gc_xack; wire [31:0] gc_rdata;
    assign p_ack = xc_ack || gc_rack, p_rvalid = xc_rvalid || gc_rvalid;
    wire [31:0]  cr_rdata = (gc_rvalid || gc_xack) ? gc_rdata : xc_rdata;
    assign x_ack = gc_xack;
    // the cartridge unit and its pins
    wire [15:0]  ad_o; wire ad_oe; wire [7:0] a_o; wire a_oe; wire n_cs, n_rd, n_wr, n_cs2, p30;
    logic [15:0] ad_bus; logic [7:0] a_bus;
    wire         ok, gb;
`ifdef GC_HOLD_MUT
    nds_gba_cart #(.DEV(DEV), .T_LH(2)) gcart                                                // (mutant: the address held 2 clocks)
`else
    nds_gba_cart #(.DEV(DEV)) gcart
`endif (.clk, .rst, .en, .slow, .ok, .gb,
        .r_req(p_req && gc_r), .r_addr(p_addr[24:4]), .r_ack(gc_rack), .r_rvalid(gc_rvalid),
        .x_req, .x_we(we), .x_rom(!addr[25]), .x_ah(addr[24:16]), .x_addr({addr[15:2], addr[1] || x_hi, addr[0]}), .x_wd(x_hi ? wd[31:16] : wd[15:0]), .phs, .phi, .x_ack(gc_xack), .rdata(gc_rdata),
        .ad_o, .ad_oe, .ad_i(ad_bus), .a_o, .a_oe, .a_i(a_bus), .n_cs, .n_rd, .n_wr, .n_cs2, .p30_oe(p30));

    // ---------------------------------------------------------------- the ROM cache (x_cart) and the DS card on it
    function automatic [31:0] romw(input [31:2] w);
        romw = {w[17:2], w[17:2]} ^ {w[31:18], 2'b01, 16'h5A5A} ^ (w * 32'h9E3779B1);
    endfunction
    logic [31:4] pq_a; int pq_n = -1, pq_d = 0;
    always @(posedge clk) begin
        automatic int r = $urandom, r2 = $urandom;
        xc_ack <= 0; xc_rvalid <= 0;
        if (pq_n < 0) begin
            if (p_req && !gc_r && !xc_ack && r % 3 == 0) begin xc_ack <= 1; pq_a <= p_addr; pq_n <= 0; pq_d <= r2 % 6; end
        end else if (pq_d > 0) pq_d <= pq_d - 1;
        else if (r % 4 != 0) begin
            xc_rvalid <= 1; xc_rdata <= romw({pq_a, pq_n[1:0]});
            if (pq_n == 3) pq_n <= -1; else pq_n <= pq_n + 1;
        end
    end
    int c_left = 0, c_beat = 0, n_card = 0; logic [31:4] c_a;
    always_comb c_addr = c_a;
    always @(posedge clk) if (!rst) begin
        automatic int r = $urandom, r2 = $urandom;
        if (c_req && c_ack) c_req <= 0;
        else if (!c_req && c_left == 0 && r % 24 == 0) begin
            c_req <= 1; c_a <= r2 & 28'h1FF_FFFF; c_left <= 4; c_beat <= 0;
        end
        if (c_rvalid) begin
            if (c_left == 0) fail("card beat with no read");
            else if (cr_rdata !== romw({c_a, c_beat[1:0]})) fail($sformatf("card cache word %0d of %h", c_beat, c_a));
            c_left <= c_left - 1; c_beat <= c_beat + 1; if (c_beat == 3) n_card++;
        end
    end
    always @(posedge clk) if (!rst && s_req) fail("the VRAM save port used with ext");

    // ---------------------------------------------------------------- the slot's contents (pins)
    logic [15:0] grom [0:65535];        // the GBA ROM's halfwords (mirrored past 128 KiB)
    logic [7:0]  gsram [0:65535];       // its save (an SRAM: the cartridge's own chip)
    logic [7:0]  gfl [0:131071];        // flash mode: the chip's two 64 KiB banks
    logic        fl_id = 0, fl_bank = 0, fl_prg = 0, fl_bk = 0;
    int          fl_cyc = 0, fl_busy = 0;   // the command's unlock cycle; clocks left of a program or erase
    logic [7:0]  fl_cmd;
    logic        fl_d7;                 // the byte's bit 7 being programmed (1 for an erase)
    logic [3:0]  cs2_d = 4'hF;          // /CS2 as the chip sees it, 4 clocks late
    always @(posedge clk) cs2_d <= {cs2_d[2:0], n_cs2};
    wire         n_cs2c = mode == "flash" ? cs2_d[3] : n_cs2;
    logic [7:0]  gbrom [0:65535];       // a GB cartridge's ROM and RAM
    logic [23:0] ca;                    // the GBA ROM's address counter
    logic        n_cs_q = 1, n_rd_q = 1, n_wr_q = 1;
    // the accessories
    wire         dev = mode == "paddle" || mode == "grip" || mode == "motion" || mode == "rumble";
    wire [15:0]  dv_id = mode == "paddle" ? 16'hEFFF : mode == "grip" ? 16'hF9FF : mode == "motion" ? 16'hFCFF : 16'hFFFD;
    wire         mp = mode == "mempak", sl_m = mode == "slide", hot = mode == "hotgb";
    logic [15:0] mram [0:32767]; logic mp_on = 0, sl_b = 0; bit gbin = 0;
    logic [11:0] pad = 12'h5A3; logic [7:0] keys = 8'hFF; int mstep = 0; logic [23:0] mval = 24'h8A41C7;
    int          phn = 0, phl = 0, php = 0; logic phi_q = 0;                   // PHI's period in clocks (0: none for 64 clocks)
    always @(posedge clk) begin phi_q <= phi; phn <= phn + 1; if (phi && !phi_q) begin php <= phn; phn <= 1; end else if (phn > 64) php <= 0; end
    logic [15:0] ad_k = 0; logic [7:0] a_k = 0;                                 // what the undriven lines keep
    always @(posedge clk) begin ad_k <= ad_bus; a_k <= a_bus; end
    int          n_ww = 0; logic [23:0] ww_a; logic [15:0] ww_d;               // ROM writes as the slot sees them
    logic        c_ad_oe, c_a_oe; logic [15:0] c_ad; logic [7:0] c_a8;
    always_comb begin
        c_ad_oe = 0; c_a_oe = 0; c_ad = 16'hx; c_a8 = 8'hx;
        if (mode == "gba" || mode == "switch" || mode == "badsig" || mode == "late" && powered) begin
            if (!n_cs && !n_rd) begin c_ad_oe = 1; c_ad = grom[ca[15:0]]; end
            if (!n_cs2 && !n_rd) begin c_a_oe = 1; c_a8 = gsram[ad_bus]; end
        end else if (mode == "flash") begin
            if (!n_cs && !n_rd) begin c_ad_oe = 1; c_ad = grom[ca[15:0]]; end
            if (!n_cs2c && !n_rd) begin
                c_a_oe = 1;
                c_a8 = fl_busy != 0 ? {~fl_d7, 7'h00} : fl_id ? (ad_bus[0] ? 8'h09 : 8'hC2) : gfl[{fl_bank, ad_bus}];   // (busy: Data# polling, DQ7 inverted)
            end
        end else if (dev) begin
            if (!n_cs2 && !n_rd) begin
                c_a_oe = mode != "grip" && mode != "rumble";
                c_a8 = mode == "paddle" ? (php != 16 ? 8'hFF : ad_bus == 0 ? pad[7:0] : ad_bus == 1 ? {4'h0, pad[11:8]} : 8'h00) : {6'd0, mval[(11 - mstep) * 2 +: 2]};
            end
        end else if (mp) begin
            if (!n_cs && !n_rd && (ca == 24'h59 || ca[23] && mp_on)) begin c_ad_oe = 1; c_ad = ca[23] ? mram[ca[14:0]] : 16'h0096; end
        end else if (sl_m) begin
            if (!n_rd && a_bus_o[3]) begin c_ad_oe = 1; c_ad = {15'h7FFF, sl_b}; end
        end else if (mode == "gb" || hot && gbin) begin
            if (!n_rd && (!ad_bus[15] || !n_cs)) begin c_a_oe = 1; c_a8 = gbrom[ad_bus]; end
        end
        ad_bus = ad_oe ? ad_o : c_ad_oe ? c_ad : mode == "emptylo" ? 16'h0000 : 16'hFFFF;   // (the transceivers' pull-ups:
        a_bus  = a_oe ? a_o : c_a_oe ? c_a8 : mode == "emptylo" ? 8'h00 : 8'hFF;             // floating reads ones)
        if (dev && !ad_oe) ad_bus = ad_k & (!n_cs && !n_rd ? dv_id : 16'hFFFF);
        if (dev && !a_oe && !c_a_oe) a_bus = a_k & (mode == "grip" && !n_cs2 && !n_rd && ad_bus == 0 ? keys : 8'hFF);
    end
    wire [7:0] a_bus_o = a_oe ? a_o : 8'h00;
    int n_drive = 0, ad_held = 0, ad_after = 0, ad_free = 0, cs2_lo = 0, str_hi = 0;
    logic n_cs2_q = 1, cs2_w = 0; logic [15:0] cs2_ad; logic [7:0] cs2_a;
    bit powered = 0;
    logic [15:0] ad_prev;
    always @(posedge clk) begin
        if (ad_oe && c_ad_oe) fail("AD driven by both sides");
        if (a_oe && c_a_oe) fail("A[23:16] driven by both sides");
        if (!rst && !p30 && !n_cs2) fail("/CS2 low with pin30 not driven");
        if (gb && (!n_cs || !n_cs2 || !n_wr)) fail("a GB cartridge selected or written");
        if (ad_oe || a_oe) n_drive++;
        // the bus timing the core keeps for the Pocket's translators
        ad_held <= ad_oe && ad_o == ad_prev ? ad_held + 1 : 0; ad_prev <= ad_o;
        if (n_cs_q && !n_cs && ad_held < 6) fail($sformatf("/CS fell %0d clocks after the address", ad_held));
        if (!n_cs_q && !n_cs) ad_after <= ad_after + 1; else ad_after <= 0;
        if (!n_cs && !ad_oe && ad_after > 0 && ad_after < 6 && ad_free == 0) fail($sformatf("AD released %0d clocks after /CS", ad_after));
        ad_free <= ad_oe ? 0 : ad_free + 1;
        if (!n_cs && n_rd_q && !n_rd && ad_free < 6) fail($sformatf("/RD fell %0d clocks after AD was released", ad_free));
        // the GBA cartridge: /CS falling latches the address, each /RD rising counts it; /WR rising writes the SRAM
        n_cs_q <= n_cs; n_rd_q <= n_rd; n_wr_q <= n_wr;
        if (n_cs_q && !n_cs) ca <= {a_bus, ad_bus};
        else if (!n_cs && !n_rd_q && n_rd) ca <= ca + 24'd1;
        if ((mode == "gba" || mode == "switch" || mode == "late") && !n_cs2 && !n_wr_q && n_wr) gsram[ad_bus] <= a_bus;
        // the flash chip: a write cycle ends on /WR rising with /CS2 low (as the chip sees it); commands per GBATEK
        if (fl_busy != 0) fl_busy <= fl_busy - 1;
        if (mode == "flash" && !n_cs2c && !n_wr_q && n_wr) begin
            if (fl_busy != 0) fail("flash written while busy");
            else if (fl_prg) begin gfl[{fl_bank, ad_bus}] <= gfl[{fl_bank, ad_bus}] & a_bus; fl_prg <= 0; fl_busy <= 200; fl_d7 <= a_bus[7]; end
            else if (fl_bk) begin if (ad_bus == 16'h0000) fl_bank <= a_bus[0]; fl_bk <= 0; end
            else if (fl_cyc == 0 && ad_bus == 16'h5555 && a_bus == 8'hAA) fl_cyc <= 1;
            else if (fl_cyc == 1 && ad_bus == 16'h2AAA && a_bus == 8'h55) fl_cyc <= 2;
            else if (fl_cyc == 2 && ad_bus == 16'h5555) begin
                fl_cyc <= 0;
                case (a_bus)
                    8'h90: fl_id <= 1;
                    8'hF0: fl_id <= 0;
                    8'hA0: fl_prg <= 1;
                    8'hB0: fl_bk <= 1;
                    8'h80: fl_cmd <= 8'h80;
                    default: ;
                endcase
            end else if (fl_cyc == 2 && fl_cmd == 8'h80 && a_bus == 8'h30) begin            // the sector erase
                for (int i = 0; i < 4096; i++) gfl[{fl_bank, ad_bus[15:12], 12'(i)}] = 8'hFF;
                fl_cmd <= 0; fl_cyc <= 0; fl_busy <= 2000; fl_d7 <= 1'b1;
            end else if (a_bus == 8'hF0) begin fl_id <= 0; fl_cyc <= 0; end
            else begin fl_cyc <= 0; fl_cmd <= 0; end
        end
        // a slot that is not a GBA cartridge: never filled, never written, never selected for the save (the DS sees Empty)
        if (dev && !n_cs2 && !n_wr_q && n_wr && mode == "paddle") pad <= 0;
        if (dev && !n_cs2 && !n_rd_q && n_rd) mstep <= mstep == 11 ? 0 : mstep + 1;
        if (mp && !n_cs && !n_wr_q && n_wr) begin if (ca == 24'h120000) mp_on <= ad_bus[0]; else if (ca[23] && mp_on) mram[ca[14:0]] <= ad_bus; end
        if (!n_cs && !n_wr_q && n_wr) begin n_ww++; ww_a <= ca; ww_d <= ad_bus; if (!ad_oe) fail("a ROM write without data on AD"); end
        if (!n_cs && n_wr_q && !n_wr && ad_held < 6) fail($sformatf("ROM /WR fell %0d clocks after the data", ad_held));
        if (!n_cs && !n_wr && !n_rd) fail("/RD and /WR low");
        if (!dev && !(mp || sl_m || hot || DEV != 0 && mode == "empty") && mode != "gba" && mode != "late" && mode != "flash" && mode != "switch" && (ok || !n_wr || !n_cs2))
            fail($sformatf("%s: ok %0d /WR %0d /CS2 %0d", mode, ok, n_wr, n_cs2));
        if (mode == "gb" && gb && (ad_oe || a_oe || !n_rd || !n_cs || p30)) fail("gb: the cartridge driven after the GB check");
        // the /CS2 margins (every save access)
        n_cs2_q <= n_cs2;
        if (n_cs2_q && !n_cs2) begin cs2_lo <= 0; cs2_ad <= ad_o; cs2_a <= a_o; cs2_w <= a_oe; end
        else if (!n_cs2) cs2_lo <= cs2_lo + 1;
        if (!n_cs2 && (n_rd_q && !n_rd || n_wr_q && !n_wr) && cs2_lo < 11) fail($sformatf("strobe %0d clocks after /CS2 fell", cs2_lo + 1));
        if (!n_cs2 && (!n_rd_q && n_rd || !n_wr_q && n_wr)) str_hi <= 0; else if (!n_cs2) str_hi <= str_hi + 1;
        if (!n_cs2_q && n_cs2 && str_hi < 5) fail($sformatf("/CS2 rose %0d clocks after the strobe", str_hi + 1));
        if (!n_cs2_q && !n_cs2 && (!ad_oe || ad_o !== cs2_ad || cs2_w && (!a_oe || a_o !== cs2_a))) fail("save address or byte not held while /CS2 is low");
    end
    bit trace; initial trace = $test$plusargs("trace");
    always @(negedge clk) if (trace && (gc_rvalid || xc_rvalid || gc_rack || xc_ack || dv || (gcart.st != gcart.C_IDLE && gcart.ok)))
        $display("%0t st %0d cst %0d hw %0d n_rd %0d n_cs %0d ca %h ad %h gc_rv %0d xc_rv %0d rack %0d xack %0d dv %0d bt %0d own %0d fly %0d rdata %h",
                 $time, slot.st, gcart.st, gcart.hw, n_rd, n_cs, ca, ad_bus, gc_rvalid, xc_rvalid, gc_rack, xc_ack, dv, slot.bt, slot.p_own, slot.p_fly, gc_rdata);
    // what the fabric expects
    logic [7:0] sh [0:65535];

    // ---------------------------------------------------------------- the fabric's accesses (nds_gbaslot)
    int n_rom = 0, n_svr = 0, n_svw = 0;
    task automatic acc(input bit w, input [25:0] a, input [3:0] b, input [31:0] v, output logic [31:0] d);
        int clocks = 0; bit got = 0;
        addr = a; we = w; be = b; wd = v; req = 1;
        do begin
            @(posedge clk); clocks++;
            @(negedge clk);
            if (clocks > 20000) begin $display("FAIL hang: %h st %0d cart %0d", a, slot.st, gcart.st); $finish; end
            if (dv) begin
                if (got) fail("two data beats");
                got = 1; d = rom ? cr_rdata : 32'hx;
                if (!rom) fail("a read answered from the VRAM port with ext");
            end
        end while (!ack);
        @(posedge clk); @(negedge clk);
        req = 0;
        if (!w && !got) fail($sformatf("read of %h without data", a));
        @(negedge clk);
    endtask
    task automatic rd_rom(input [24:0] a, input [3:0] b);
        logic [31:0] d, e; acc(0, {1'b0, a}, b, 0, d); n_rom++;
        e = {grom[{a[16:2], 1'b1}], grom[{a[16:2], 1'b0}]};
        if (d !== e) fail($sformatf("ROM %h: %h, expected %h", a, d, e));
    endtask
    task automatic rd_sv(input [15:0] a);
        logic [31:0] d; acc(0, {10'h200, a}, 4'b0001 << a[1:0], 0, d); n_svr++;
        if (d[8*a[1:0] +: 8] !== sh[a]) fail($sformatf("save %h: %h, expected %h", a, d[8*a[1:0] +: 8], sh[a]));
    endtask
    // flash mode: one byte read or written as the CPU does (no model update), and a command's unlock sequence
    logic [7:0] id0, id1;
    task automatic sv_rd(input [15:0] a, output logic [7:0] b);
        logic [31:0] d; acc(0, {10'h200, a}, 4'b0001 << a[1:0], 0, d); b = d[8*a[1:0] +: 8];
    endtask
    task automatic sv_wr(input [15:0] a, input [7:0] v);
        logic [31:0] d; acc(1, {10'h200, a}, 4'b0001 << a[1:0], v, d);
    endtask
    task automatic fcmd(input [7:0] c);
        sv_wr(16'h5555, 8'hAA); sv_wr(16'h2AAA, 8'h55); sv_wr(16'h5555, c);
    endtask
    task automatic wr_sv(input [15:0] a, input [7:0] v);
        logic [31:0] d; acc(1, {10'h200, a}, 4'b0001 << a[1:0], v, d); sh[a] = v; n_svw++;
        if (gsram[a] !== v) fail($sformatf("save write %h: the chip has %h, wrote %h", a, gsram[a], v));
    endtask

    initial begin
        if (!$value$plusargs("mode=%s", mode)) mode = "gba";
        if (!$value$plusargs("seed=%d", seed)) seed = 1;
        if (!$value$plusargs("ops=%d", ops)) ops = 300;
        void'($urandom(seed));
        for (int i = 0; i < 65536; i++) begin
            grom[i] = $urandom; gsram[i] = $urandom; sh[i] = gsram[i]; gbrom[i] = $urandom;
            gfl[i] = $urandom; gfl[65536 + i] = $urandom;
        end
        gbrom[16'h0104] = 8'hCE; gbrom[16'h0105] = 8'hED;
        grom[16'h59][7:0] = mode == "badsig" ? 8'h95 : 8'h96;    // the GBA header's fixed byte 0xB2
        repeat (4) @(posedge clk); @(negedge clk); rst = 0;
        repeat (10) @(negedge clk); want = 1;
        if (mode == "late") begin                       // powered once the first attempt is over (it reads ones)
            fork
                wait (gcart.dg_n == 1 && gcart.st == gcart.C_PWR);
                begin repeat (20000) @(negedge clk); fail("late: the first attempt never ended"); end
            join_any
            disable fork;
            @(negedge clk); powered = 1;
            if (ok) fail("late: ok before power");
            repeat (6000) @(negedge clk);
            if (gcart.dg_n < 2) fail("late: no second attempt");
        end
        repeat (2000) @(negedge clk);
        if (mode == "flash") begin
            automatic logic [31:0] d; automatic logic [7:0] b;
            if (!ok) begin fail("a GBA cartridge not found"); $finish; end
            // CTRDG_IdentifyAgbBackup(FLASH_1M): the ID, then back to reading
            fcmd(8'h90); sv_rd(16'h0000, b); id0 = b; sv_rd(16'h0001, b); id1 = b; fcmd(8'hF0);
            if ({id1, id0} !== 16'h09C2) fail($sformatf("flash ID %02x%02x, expected 09C2", id1, id0));
            for (int op = 0; op < ops; op++) begin
                automatic int k = $urandom % 8;
                automatic logic [15:0] a = $urandom;
                automatic logic bk = $urandom;
                fcmd(8'hB0); sv_wr(16'h0000, bk);              // the bank
                if (k < 5) begin
                    sv_rd(a, b); n_svr++;
                    if (b !== gfl[{bk, a}]) fail($sformatf("flash %0d:%h read %h, expected %h", bk, a, b, gfl[{bk, a}]));
                end else if (k < 7) begin                       // program a byte, poll until it reads back
                    automatic logic [7:0] v = $urandom & gfl[{bk, a}];
                    fcmd(8'hA0); sv_wr(a, v); n_svw++;
                    for (int p = 0; p < 1000; p++) begin sv_rd(a, b); if (b === v) break; end      // (polled, as a game does)
                    if (b !== v) fail($sformatf("flash program %0d:%h: reads %h, wrote %h", bk, a, b, v));
                end else begin                                  // erase the sector, poll for 0xFF
                    fcmd(8'h80); sv_wr(16'h5555, 8'hAA); sv_wr(16'h2AAA, 8'h55); sv_wr({a[15:12], 12'h000}, 8'h30); n_svw++;
                    for (int p = 0; p < 1000; p++) begin sv_rd({a[15:12], 12'h000}, b); if (b === 8'hFF) break; end
                    if (b !== 8'hFF || gfl[{bk, a[15:12], 12'h123}] !== 8'hFF) fail($sformatf("flash erase %0d:%h", bk, a[15:12]));
                end
            end
        end else if (mode == "switch") begin
            // the setting changed at any clock of an access: the access ends as it began, and the slot comes up again afterwards
            for (int op = 0; op < ops; op++) begin
                automatic int at = $urandom_range(250, 0);
                if (!ok) begin fail("switch: the cartridge not found again"); $finish; end
                fork
                    if (op % 3 == 0) rd_sv($urandom); else rd_rom($urandom & 25'h1FF_FFFF, 4'hF);
                    begin repeat (at) @(negedge clk); want = 0; end
                join
                repeat (4) @(negedge clk);
                if (en) fail("switch: the setting not taken");
                want = 1; repeat (1600) @(negedge clk);
            end
        end else if (dev) begin
            automatic logic [31:0] d; automatic logic [7:0] b; automatic int e = 0;
            if (!ok) begin fail("an accessory not found"); $finish; end
            for (int r = 0; r < 4; r++) begin
                phs = r; repeat (200) @(negedge clk);
                if (php != (r == 0 ? 0 : 32 >> r)) fail($sformatf("PHI %0d: period %0d clocks", r, php));
            end
            phs = mode == "paddle" ? 1 : 0; repeat (100) @(negedge clk);
            mstep = 0;
            for (int op = 0; op < ops; op++) begin
                automatic int k = $urandom % 10; automatic logic [24:0] a = $urandom;
                pad = mode == "paddle" && k != 9 ? $urandom : pad; keys = {1'b1, 4'($urandom), 3'b111};
                if (k < 4) begin acc(0, {1'b0, a}, 4'hF, 0, d); n_rom++; if (d !== {2{dv_id}}) fail($sformatf("ROM %h: %h, expected %h", a, d, dv_id)); end
                else if (k < 8) begin
                    automatic logic [15:0] sa = $urandom % 4;
                    sv_rd(sa, b); n_svr++;
                    if (mode == "paddle" && b !== (sa == 0 ? pad[7:0] : sa == 1 ? {4'h0, pad[11:8]} : 8'h00)) fail($sformatf("paddle %h: %h, count %h", sa, b, pad));
                    if (mode == "grip" && b !== (sa == 0 ? keys : 8'hFF)) fail($sformatf("grip %h: %h, keys %h", sa, b, keys));
                    if (mode == "motion") begin if (b !== {6'd0, mval[(11 - e) * 2 +: 2]}) fail($sformatf("motion step %0d: %h", e, b)); end
                    e = e == 11 ? 0 : e + 1;
                end else if (k == 8) begin
                    automatic logic [15:0] v = $urandom; automatic int q = n_ww;
                    acc(1, {1'b0, a[24:1], 1'b0}, 4'h3, v, d); n_svw++;
                    if (n_ww != q + 1 || ww_a !== a[24:1] || ww_d !== v) fail($sformatf("ROM write %h %h: %0d seen, %h %h", a, v, n_ww - q, ww_a, ww_d));
                end else begin
                    sv_wr(0, 0); if (mode == "paddle" && pad !== 0) fail("the paddle not reset");
                end
            end
        end else if (mp) begin
            automatic logic [31:0] d; automatic logic [15:0] sm [0:32767];
            if (!ok) begin fail("the memory pak not found"); $finish; end
            acc(1, 26'h1000000, 4'h3, 32'h12341234, d); acc(0, 26'h1000000, 4'hF, 0, d); if (d !== 32'hFFFFFFFF) fail($sformatf("locked: read %h", d));
            acc(1, 26'h0240000, 4'h3, 32'h00010001, d);
            for (int i = 0; i < 64; i++) begin acc(1, 26'h1000000 + 4 * i, 4'hF, {16'(i * 7 + 1), 16'(i * 3)}, d); sm[2 * i] = i * 3; sm[2 * i + 1] = i * 7 + 1; end
            for (int op = 0; op < ops; op++) begin
                automatic int i = $urandom % 64, k = $urandom % 4; automatic logic [31:0] v = $urandom; automatic int q = n_ww;
                if (k == 0) begin
                    acc(1, 26'h1000000 + 4 * i, 4'hF, v, d); {sm[2 * i + 1], sm[2 * i]} = v; n_svw++;
                    if (n_ww != q + 2 || ww_a !== 24'(24'h800000 + 2 * i + 1) || ww_d !== v[31:16]) fail($sformatf("32-bit write: %0d writes, last %h %h", n_ww - q, ww_a, ww_d));
                end else if (k == 1) begin
                    automatic int h = $urandom % 2;
                    acc(1, 26'h1000000 + 4 * i + 2 * h, h ? 4'hC : 4'h3, {2{v[15:0]}}, d); sm[2 * i + h] = v[15:0]; n_svw++;
                    if (n_ww != q + 1) fail($sformatf("16-bit write: %0d writes", n_ww - q));
                end else begin acc(0, 26'h1000000 + 4 * i, 4'hF, 0, d); n_rom++; if (d !== {sm[2 * i + 1], sm[2 * i]}) fail($sformatf("memory pak word %0d: %h, expected %h", i, d, {sm[2 * i + 1], sm[2 * i]})); end
            end
        end else if (sl_m || hot || DEV != 0 && mode == "empty") begin
            automatic logic [31:0] d; automatic int a0;
            repeat (4000) @(negedge clk);
            if (!ok) begin fail("a silent slot not opened"); $finish; end
            a0 = gcart.dg_n;
            for (int op = 0; op < ops; op++) begin
                automatic logic [24:0] a = $urandom; automatic logic [15:0] v = $urandom; automatic int q = n_ww;
                sl_b = $urandom; repeat ($urandom % 40) @(negedge clk);
                if (hot && op == ops / 2) gbin = 1;
                if (hot && gbin && !gb) begin                                   // (no access while it goes in; the next check finds it, with an access asked for in it)
                    wait (gcart.st == gcart.C_GB); @(negedge clk);
                    fork repeat ($urandom % 30) @(negedge clk); join
                    acc(0, {1'b0, a}, 4'hF, 0, d); acc(0, 26'h2000000, 4'h1, 0, d); acc(1, {1'b0, a[24:1], 1'b0}, 4'h3, v, d);
                    if (!gb || ok) fail("the GB cartridge not found by the next check");
                end else if (op % 5 == 4 && !gb) begin
                    acc(1, {1'b0, a[24:1], 1'b0}, 4'h3, v, d); n_svw++;
                    if (n_ww != q + 1 || ww_a !== a[24:1] || ww_d !== v) fail($sformatf("ROM write %h %h: %0d seen, %h %h", a, v, n_ww - q, ww_a, ww_d));
                end else if (!gb) begin
                    acc(0, {1'b0, a}, 4'hF, 0, d); n_rom++;
                    if (d !== (sl_m && a[20] ? {2{15'h7FFF, sl_b}} : 32'hFFFFFFFF)) fail($sformatf("silent slot %h: %h", a, d));
                end
            end
            if (!hot && gcart.dg_n - a0 < 3) fail("blind: the checks stopped");
        end else if (mode == "gba" || mode == "late") begin
            if (!ok) begin fail("a GBA cartridge not found"); $finish; end
            for (int op = 0; op < ops; op++) begin
                automatic int k = $urandom % 10;
                if (k < 5) rd_rom($urandom & 25'h1FF_FFFF, ($urandom % 3) == 0 ? 4'hF : ($urandom % 2) ? 4'h3 : 4'hC);
                else if (k < 8) rd_sv($urandom);
                else wr_sv($urandom, $urandom);
            end
        end else begin
            if (ok) fail($sformatf("%s: the slot came up", mode));
            if ((mode == "gb") != gb) fail($sformatf("%s: gb %0d", mode, gb));
            repeat (60000) @(negedge clk);                  // (100 attempts' worth of slow ticks)
            if (mode != "gb" && gcart.dg_n < 50) fail($sformatf("%s: only %0d attempts", mode, gcart.dg_n));
            if (mode == "gb" && gcart.dg_n != 1) fail($sformatf("gb: %0d attempts", gcart.dg_n));
        end
        $display("%s mode=%s errors=%0d ok=%0d gb=%0d rom=%0d save_reads=%0d save_writes=%0d card_cache=%0d driven=%0d",
                 errors ? "FAIL" : "PASS", mode, errors, ok, gb, n_rom, n_svr, n_svw, n_card, n_drive);
        $finish;
    end
endmodule
