// A real GBA cartridge in the Pocket's cartridge slot as the DS's GBA slot (back end B; docs/results/gba-slot-20261219,
// core_top_ds GBA_CART, Core Setting "GBA Slot: Cartridge"). Written for this core from GBATEK ("GBA Cartridges",
// "GBA Cart Backup") and the Pocket's openFPGA cartridge pins (apf_top: bank2 AD[15:8], bank3 AD[7:0], bank1 A[23:16],
// bank0 [7] PHI [6] /WR [5] /RD [4] /CS, pin30 /CS2 (a GB cart's /RES), pin31 IRQ). The slot's 3.3 V comes from the
// Pocket's mechanical switch for a GBA cartridge's shape; core.json cartridge_adapter powers it (tools/ds/package.py).
//
// Nothing is driven onto a pin the cartridge may drive until the cartridge is known (with en, after F_PWR slow ticks, which covers
// the slot's power coming up; kewalker/gba-core, a GBA core that reads real cartridges on the Pocket, waits 14 ms):
//  1. a GB/GBC cartridge (its data bus is bank1, its address bank2/3): AD = 0x0104 with /RD low, bank1 an input; a GB
//     cartridge answers its header's first logo byte 0xCE there (a GBA cartridge with /CS and /CS2 high drives nothing).
//     Found: gb, and the pins stay inputs (/RD, /WR, /CS high) until en drops.
//  2. a GBA cartridge: the header's halfword 0x59 (bytes 0xB2, 0xB3); byte 0xB2 must be 0x96 (GBATEK: the fixed value
//     every cartridge has, which the DS's own check reads too). Then ok. (Until 2026-12-20 the header's complement byte
//     0xBD was checked as well, a 15-halfword read: 12 ALMs for no DS-visible difference; an empty slot's floating bus
//     reads 0x96 there no more than it would make a valid complement.)
//  3. neither: the pins back to inputs, and 1. again after F_RETRY, for as long as en (a slot powered late, a
//     cartridge pushed in after the setting: NDSPlay062 #4239 found no cartridge with one 1 ms attempt).
// After ok:
//  - ROM: 16-byte reads at a ROM byte address (r_*, the ROM cache's protocol: r_ack, then four r_rvalid words on rdata):
//    /CS falls with the halfword address on AD and A[23:16], then eight /RD pulses (the cartridge counts the address);
//  - save: one byte at x_addr (x_*: x_ack ends it; a read's byte on rdata, all four lanes): /CS2 low, A[15:0] on AD,
//    the byte on bank1 (A[23:16] pins), /RD or /WR pulsed. The cartridge's own SRAM or flash chip answers commands
//    and erase times itself (the game polls it, as on the DS). /CS2 falls T_LH + T_TA before the strobe and rises
//    T_HI after it, the address and the write's byte held until then: the ROM's /CS margins (2026-12-20: with one
//    clock before the strobe and two after, an Emerald cartridge's flash ID did not read back on the Pocket, "Error
//    reading the Game Boy Advance Game Pak's save file", while its ROM read; kewalker/gba-core, which reads and
//    writes these flash chips on the Pocket, keeps 16 and 8 slot clocks there).
// Timing (clk_sys 67 MHz): the address set up T_SU before /CS falls and held T_LH after it, then AD released T_TA
// before /RD falls; /RD and /WR low T_RD, high T_HI: 120 / 120 / 120 / 300 / 120 ns, near kewalker/gba-core's
// (108 / 108 / 108 / 269 / 108 ns at 74.25 MHz) and slower than the GBA's 4-cycle first access (240 ns): the Pocket's
// level translators sit between the pins and the cartridge.
// DEV 1 (docs/results/slot2-real-20261229): DS accessories in the slot too (Paddle Controller, Guitar Grip, Motion Pack, Rumble Pak), by the DS's bus
// alone, nothing per device:
//  - they have no GBA header; they pull a few data lines low (GBATEK, DeSmuME, BlocksDS: the paddle's ROM reads 0xEFFF, the grip's 0xF9FF, the motion
//    pack's 0xFCFF). ok: the header's halfword reads neither all ones nor all zeros;
//  - a line nobody drives must read 1, not the address that was on it: AD is driven to ones for T_TA between the address and the release, and
//    A[23:16] before a save read's /CS2 (/CS2 high: a GBA cartridge drives nothing then);
//  - a ROM write reaches the slot (x_rom: a halfword; /CS falls on the address, the data on AD, /WR pulsed): the Rumble Pak's motor, a cartridge's GPIO;
//  - a slot whose header reads all ones F_BLIND times is opened all the same (blind): what is in it may answer only at other addresses (the Slide
//    Controller answers with A19 high), and an empty slot reads all ones through it anyway. While blind the GB check and the header are done again
//    every F_RETRY between two accesses: a GB cartridge pushed in later is still found and left alone, its last access answered without the pins;
//  - PHI runs at EXMEMCNT bits 6:5's rate (off, 4.19, 8.38, 16.76 MHz): Arkanoid DS sets 4.19 for the paddle.
// dg_*: what the last attempt saw (core_top_ds GC_DIAG reads them back in gba-slot.sav); pruned when unconnected.
`default_nettype none
module nds_gba_cart #(
    parameter integer DEV = 0,          // 1: accessories without a GBA header, ROM writes, PHI (above)
    parameter integer F_PWR = 2,        // slow ticks (DS frames, 16.7 ms) from en to the first access: 17-33 ms
    parameter integer F_RETRY = 6,      // slow ticks between attempts: 84-100 ms
    parameter integer F_BLIND = 3,      // DEV: attempts that read all ones before the slot is opened blind
    parameter integer T_SU  = 8,
    parameter integer T_LH  = 8,
    parameter integer T_TA  = 8,
    parameter integer T_RD  = 20,
    parameter integer T_HI  = 8
) (
    input  logic        clk,
    input  logic        rst,
    input  logic        en,             // Core Setting "Insert Slot 2: Cartridge"
    input  logic        slow,           // the long waits' tick (core_top_ds: frame_pulse, the DS's frames)
    output logic        ok,             // a GBA cartridge with a valid header
    output logic        gb,             // a GB/GBC cartridge: left alone
    input  logic        r_req,          // ROM: 16 bytes at {r_addr, 4'h0}, held until r_ack
    input  logic [24:4] r_addr,
    output logic        r_ack,
    output logic        r_rvalid,
    input  logic        x_req,          // save: one byte, held until x_ack
    input  logic        x_we,
    input  logic        x_rom,          // DEV: with x_we a ROM halfword write at {x_ah, x_addr[15:1]}
    input  logic [24:16] x_ah,
    input  logic [15:0] x_addr,
    input  logic [15:0] x_wd,           // (the save: bits 7:0)
    input  logic [1:0]  phs,            // DEV: EXMEMCNT bits 6:5
    output logic        phi = 1'b0,     // the slot's PHI pin while pin30 is driven
    output logic        x_ack,
    output wire  [31:0] rdata,          // with r_rvalid the ROM word, with x_ack the save byte in every lane
    // the pins (core_top_ds drives cart_tran_* from these)
    // (power-up values: the controls high and every pin group an input before the first clock, as a powered
    // cartridge sees them while the PLL locks; a GB cartridge's RAM would take /WR with /CS low)
    output logic [15:0] ad_o,
    output logic        ad_oe = 1'b0,
    input  logic [15:0] ad_i,
    output logic [7:0]  a_o,
    output logic        a_oe = 1'b0,
    input  logic [7:0]  a_i,
    output logic        n_cs = 1'b1,
    output logic        n_rd = 1'b1,
    output logic        n_wr = 1'b1,
    output logic        n_cs2 = 1'b1,
    output logic        p30_oe,         // drive pin30 (/CS2) and release the GB /RES clamp (cart_pin30_pwroff_reset)
    output logic [7:0]  dg_n = 8'd0,    // attempts (saturating)
    output logic [7:0]  dg_gbb,         // bank1 at the GB check
    output logic [7:0]  dg_xw = 8'd0,   // save writes (saturating)
    output logic [7:0]  dg_xr = 8'd0,   // save reads (saturating)
    output logic [15:0] dg_id,          // the last bytes read at save address 1 (high) and 0 (low): a flash chip's ID
    output logic [15:0] dg_h            // halfword 0x59 (bytes 0xB2, 0xB3)
);
    typedef enum logic [3:0] { C_OFF, C_PWR, C_GB, C_HDR, C_IDLE, C_DEAD, C_CS, C_AD, C_RD, C_HI, C_X, C_XS, C_XH, C_XE } cst_t;
    cst_t        st = C_OFF;
    logic [4:0]  t;             // the phase's clocks
    logic [2:0]  f;             // C_PWR: slow ticks left
    logic [2:0]  n;             // halfwords left in the burst (the header: 1)
    logic        sig;           // byte 0xB2 was 0x96
    logic        hw;            // the word's high halfword
    logic        w = 1'b0;      // DEV: a ROM write
    logic        chk = 1'b0;    // the header is being read, not data
    logic        ones;          // DEV: it read all ones
    logic        bl = 1'b0;     // DEV: open blind
    logic [1:0]  bn = 2'd0;     // DEV: attempts that read all ones
    logic        pre;           // DEV: C_AD's second part (AD at ones, or the write's data)
    logic [3:0]  phc = 4'd0;    // DEV: PHI's divider (67.03 MHz / 16, 8, 4)
    generate if (DEV != 0) begin : g_phi
        always_ff @(posedge clk) begin
            phc <= phc + 4'd1;
`ifdef SD_PHI_MUT
            phi <= phs == 2'd1 && phc[2];                                                       // (mutant: twice the rate)
`else
            phi <= phs == 2'd1 ? phc[3] : phs == 2'd2 ? phc[2] : phs == 2'd3 && phc[1];
`endif
        end
    end endgenerate
    wire         tz = t == 5'd0;
    // the read data: the pins sampled every clock (no logic in front of the registers), the word's low halfword kept;
    // core_top_ds's choice between this and the ROM cache's word takes the rest in the same LUT
    logic [15:0] ad_q, lo;
    logic [7:0]  a_q;
    always_ff @(posedge clk) begin ad_q <= ad_i; a_q <= a_i; end
`ifdef GC_HW_MUT
    assign rdata = x_ack ? {4{a_q}} : {lo, ad_q};                                               // (mutant: halfwords swapped)
`else
    assign rdata = x_ack ? {4{a_q}} : {ad_q, lo};
`endif

    // pin30 is a GB cartridge's /RES: once one is found it goes back to the Pocket's own circuit (which holds it low at
    // power-off, the GB cartridge's save protection), as with the slot off
`ifdef GC_P30_MUT
    assign p30_oe = st != C_OFF;                                                                // (mutant: kept)
`else
    assign p30_oe = st != C_OFF && st != C_DEAD;
`endif
    wire         dead = DEV != 0 && st == C_DEAD;            // (a request made while the check found the GB cartridge)
`ifdef SD_DEAD_MUT
    assign r_ack  = st == C_IDLE && r_req && !x_req;                                            // (mutant: it waits for ever)
`else
    assign r_ack  = (st == C_IDLE || dead && n == 3'd0) && r_req && !x_req;
`endif

    always_ff @(posedge clk) begin
        r_rvalid <= 1'b0; x_ack <= 1'b0;
        if (!tz) t <= t - 5'd1;
        if (slow && f != 3'd0) f <= f - 3'd1;
        unique case (st)
            C_OFF: if (en) begin st <= C_PWR; f <= 3'(F_PWR); end
            C_PWR: if (f == 3'd0) begin                             // the GB check: AD = 0x0104, /RD low, bank1 read
                       st <= C_GB; ad_o <= 16'h0104; ad_oe <= 1'b1; t <= 5'(T_SU + T_RD);
                       if (dg_n != 8'hFF) dg_n <= dg_n + 8'd1;
                   end
            C_GB:  if (t == 5'(T_RD)) n_rd <= 1'b0;
                   else if (tz) begin
                       n_rd <= 1'b1; dg_gbb <= a_i;
`ifdef GC_GB_MUT
                       if (1'b0) begin gb <= 1'b1; ok <= 1'b0; st <= C_DEAD; n <= 3'd0; ad_oe <= 1'b0; end          // (mutant: no GB check)
`else
                       if (a_i == 8'hCE) begin gb <= 1'b1; ok <= 1'b0; st <= C_DEAD; n <= 3'd0; ad_oe <= 1'b0; end
`endif
                       else begin                            // the header's halfword 0x59 (byte 0xB2)
                           st <= C_CS; ad_o <= 16'h0059; a_o <= 8'h00; a_oe <= 1'b1; t <= 5'(T_SU);
                           n <= 3'd0; sig <= 1'b0; chk <= 1'b1;
                       end
                   end
            C_IDLE: if (DEV != 0 && x_req && x_rom) begin   // a ROM write (x_ack is its end: not again in that clock)
                       if (!x_ack) begin
                           st <= C_CS; ad_o <= {x_ah[16], x_addr[15:1]}; ad_oe <= 1'b1; a_o <= x_ah[24:17]; a_oe <= 1'b1; t <= 5'(T_SU);
                           n <= 3'd0; w <= 1'b1;
                       end
                    end else if (x_req) begin               // the save: /CS2 with A[15:0] on AD
                       st <= C_X; ad_o <= x_addr; ad_oe <= 1'b1; t <= 5'(T_SU);
`ifdef SD_PRE_MUT
                       a_o <= x_wd[7:0]; a_oe <= x_we;                                          // (mutant: what was on it stays)
`else
                       a_o <= x_wd[7:0] | {8{DEV != 0 && !x_we}}; a_oe <= x_we || DEV != 0;
`endif
                    end else if (r_req) begin
                       st <= C_CS; ad_o <= {r_addr[16:4], 3'd0}; ad_oe <= 1'b1; a_o <= r_addr[24:17]; a_oe <= 1'b1; t <= 5'(T_SU);   // halfword byte >> 1
                       n <= 3'd7; hw <= 1'b0;
                    end else if (DEV != 0 && bl && f == 3'd0) st <= C_PWR;      // blind: what is in the slot now?
            // a ROM burst: /CS falls on the address, AD turns around, then /RD pulses
            C_CS:  if (tz) begin n_cs <= 1'b0; st <= C_AD; t <= 5'(T_LH - 1); pre <= 1'b0; end
            C_AD:  if (tz) begin
                       if (DEV != 0 && ad_oe && !pre) begin
                           pre <= 1'b1; t <= 5'(T_TA - 1);
`ifdef SD_PRE_MUT
                           if (w) ad_o <= x_wd;                                                 // (mutant: the address stays on AD)
`else
                           ad_o <= w ? x_wd : 16'hFFFF;
`endif
                       end else if (DEV != 0 && w) begin n_wr <= 1'b0; st <= C_RD; t <= 5'(T_RD - 1); end
                       else if (ad_oe) begin ad_oe <= 1'b0; t <= 5'(T_TA - 1); end
                       else begin n_rd <= 1'b0; st <= C_RD; t <= 5'(T_RD - 1); end
                   end
            C_RD:  if (tz) begin
                       n_rd <= 1'b1; st <= C_HI; t <= 5'(T_HI - 1);
                       if (DEV != 0) n_wr <= 1'b1;
                       if (DEV != 0 && w) ;
                       else if (!chk) begin                        // the ROM read: two halfwords a word (the high one is ad_q
                           if (!hw) lo <= ad_i;               // in the clock r_rvalid shows it)
                           hw <= !hw;
                           r_rvalid <= hw;
                       end else begin                         // the header's halfword
`ifdef GC_SIG_MUT
                           sig <= ad_i[7:0] != 8'h00;                                       // (mutant: any byte)
`else
                           sig <= DEV != 0 ? ad_i != 16'hFFFF && ad_i != 16'h0000 : ad_i[7:0] == 8'h96;
`endif
                           dg_h <= ad_i; ones <= ad_i == 16'hFFFF;
                       end
                   end
            C_HI:  if (tz) begin
                       if (n != 3'd0) begin n <= n - 3'd1; n_rd <= 1'b0; st <= C_RD; t <= 5'(T_RD - 1); end
                       else begin
                           n_cs <= 1'b1; a_oe <= 1'b0;
                           if (DEV != 0) begin ad_oe <= 1'b0; w <= 1'b0; x_ack <= w; end
                           chk <= 1'b0;
                           if (!chk) st <= C_IDLE;
                           else if (sig) begin ok <= 1'b1; bl <= 1'b0; st <= C_IDLE; end
`ifndef SD_BLIND_MUT
                           else if (DEV != 0 && (bl || ones && bn == 2'(F_BLIND - 1))) begin ok <= 1'b1; bl <= 1'b1; st <= C_IDLE; f <= 3'(F_RETRY); end
`endif
`ifdef GC_RETRY_MUT
                           else st <= C_DEAD;                                               // (mutant: one attempt)
`else
                           else begin st <= C_PWR; f <= 3'(F_RETRY); bn <= ones ? bn + 2'd1 : 2'd0; end    // again later
`endif
                       end
                   end
            // a save access
`ifdef GC_CS2_MUT
            C_X:   if (tz) begin n_cs2 <= 1'b0; st <= C_XS; t <= 5'd1; end                         // (mutant: the old margins)
`else
            C_X:   begin
                       if (tz) begin n_cs2 <= 1'b0; st <= C_XS; t <= 5'(T_LH + T_TA - 1); end
                       if (DEV != 0 && !x_we && t == 5'd1) a_oe <= 1'b0;   // (the ones on A[23:16]: off again before /CS2 falls)
                   end
`endif
            C_XS:  if (tz) begin
                       if (x_we) n_wr <= 1'b0; else n_rd <= 1'b0;
                       st <= C_XH; t <= 5'(T_RD - 1);
                   end
            C_XH:  if (tz) begin                             // /RD or /WR rises first, address and data held; the
`ifdef GC_XLATE_MUT
                       n_rd <= 1'b1; n_wr <= 1'b1; st <= C_XE;                             // (mutant: x_ack once the byte is gone)
`else
                       n_rd <= 1'b1; n_wr <= 1'b1; x_ack <= 1'b1; st <= C_XE;              // byte is a_q with x_ack
`endif
`ifdef GC_CS2_MUT
                       t <= 5'd2;
`else
                       t <= 5'(T_HI - 1);
`endif
                       if (x_we) begin if (dg_xw != 8'hFF) dg_xw <= dg_xw + 8'd1; end
                       else begin
                           if (dg_xr != 8'hFF) dg_xr <= dg_xr + 8'd1;
                           if (ad_o == 16'h0000) dg_id[7:0] <= a_i;
                           if (ad_o == 16'h0001) dg_id[15:8] <= a_i;
                       end
                   end
            C_XE:  if (tz) begin
                       n_cs2 <= 1'b1; ad_oe <= 1'b0; a_oe <= 1'b0; st <= C_HI; n <= 3'd0; t <= 5'(T_HI - 1);
`ifdef GC_XLATE_MUT
                       x_ack <= 1'b1;
`endif
                   end
            default: if (dead) begin                        // C_DEAD (a GB cartridge): until en drops
                if (x_req) x_ack <= !x_ack;
                if (r_ack) n <= 3'd4;
                else if (n != 3'd0) begin n <= n - 3'd1; r_rvalid <= 1'b1; end
            end
        endcase
        if (rst || !en && st != C_XE) begin                     // (C_XE: address and byte held after a write, /CS2 last)
            st <= C_OFF; ok <= 1'b0; gb <= 1'b0; t <= 5'd0; f <= 3'd0; w <= 1'b0; chk <= 1'b0; bl <= 1'b0; bn <= 2'd0;
            ad_oe <= 1'b0; a_oe <= 1'b0; n_cs <= 1'b1; n_rd <= 1'b1; n_wr <= 1'b1; n_cs2 <= 1'b1;
        end
    end
endmodule
`default_nettype wire
