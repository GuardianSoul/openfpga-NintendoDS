// SPDX-License-Identifier: MIT
// APF side of the Phase 1 shell, on clk_74a (docs/phase1-foundation.md).
//
// Data table: after all-complete, the ID/size pairs (slot k at words 2k, 2k+1,
// data.json order) are scanned once for the ROM (ID 1), BIOS9 (2), BIOS7 (3)
// and firmware (4), looked up by ID, not position. From then on the log slot's
// size is written into word 2*LOG_POS+1 so the Pocket saves the log on quit
// (as tools/sd-probe did on hardware).
//
// Start-up loads: the Pocket writes BIOS9, BIOS7 and the firmware (slots not
// deferred) to bridge 0x10000000, 0x10100000 and 0x10200000. Each word goes
// into the write FIFO for SDRAM byte 0x0800000 + region * 1 MiB + offset, and
// into a per-region CRC-32 (in arrival order; a write that does not follow
// the previous one of its region counts as a jump and voids that CRC).
//
// ROM tables (slot 5, the plugin's <game>.ndt, docs/pocket-plugin.md): bridge
// words at NDT_WIN + o go into the FIFO for SDRAM word NDT_BASE_W + o/4, so the
// file's 4 KiB header lands just below the ROM cache's table and the table
// on the table. At power-up one write of 0 to NDT_BASE_W (the magic) goes
// first through the FIFO, ahead of any slot data: a table from an earlier
// session is never taken for this one's (nds_cart_cache checks the magic).
//
// Save (docs/saves.md, SAVE_POS >= 0): the nonvolatile save slot (ID 10) at
// bridge SAVE_WIN + o (o < 1 MiB) goes into the FIFO for SDRAM word
// SAVE_BASE_W + o/4, and the 1 MiB from SAVE_WIN + 2 MiB for SAVE_BASE_W +
// 0x100000 + o/4 (data slot 9, the touch points: core_top_ds PTS). The scan reads the loaded file's size (save_loaded, at
// most 1 MiB) and turns an exact chip size into a save type; the tables'
// header word 0x6C ({valid, type[2:0]}, from the plugin's database) is latched
// as it loads. save_info = {tables valid, tables type, size valid, size type}
// for the boot program. From then on the chip size of save_type (the type the
// boot program chose) is written into word 2*SAVE_POS+1, alternating with the
// log's, so the Pocket saves exactly the chip on quit (0 = none: no file).
//
// Cartridge fetches (from nds_cart_cache via nds_bundle_cdc): one APF
// target_dataslot_read of the ROM slot into the window FETCH_WIN. Bridge word
// at window offset o belongs to command block o/4096 and goes to SDRAM slot
// slot[o/4096] of the ROM cache. When the host reports done, a marker with
// the APF error code follows the data through the same FIFO, so the cache
// sees it only after every data word has been written.
//
// Pass A (PASS_A = 1, the Phase 1 test): before any fetch, the whole ROM is
// read in DIRECT_CHUNK commands
// into DIRECT_WIN, and every word is put into a CRC-32 (in file order) and
// the nds_sig signature at its file position. Bytes past the end of the file
// count as zero in the signature and not at all in the CRC. A command with an
// APF error is retried (up to 3 times) from a copy of the sums taken before it.
//
// Target commands: tgt_read is held from issue until done is seen low; done
// is trusted only after that (tools/sd-probe, "done trusted before it drops").
// The command's offset, bridge address and length are views, not registers
// (APF shell trim): of the fetch command as nds_bundle_cdc holds it (the ROM
// cache sends no new one before the last one's marker, which follows done),
// or of pass A's position. Both hold from tgt_read until done, so
// core_bridge_cmd_lean reads them directly.
`default_nettype none
module nds_apf_host #(
    parameter integer FC_RAM = 0,                   // 1: a block's slot from fc_slot (the ROM cache's MLAB), not fc_data
    parameter [31:0] FETCH_WIN = 32'h2000_0000,
    parameter [31:0] DIRECT_WIN = 32'h5000_0000,      // pass A (moved off slot 5's 0x30000000)
    parameter [31:0] NDT_WIN = 32'h3000_0000,         // slot 5, the ROM tables
    parameter [23:0] NDT_BASE_W = 24'h2F_FC00,        // = nds_cart_cache NDT_W (TABLE_W - 1024)
    parameter [31:0] DIRECT_CHUNK = 32'h0004_0000,
    parameter [23:0] CACHE_BASE_W = 24'h40_0000,     // SDRAM word address of slot 0
    parameter [23:0] SYS_BASE_W = 24'h20_0000,       // SDRAM word address of BIOS9
    parameter integer LOG_POS = 4,
    parameter integer SAVE_POS = -1,                // data.json position of the save slot; -1: none
    parameter [31:0] SAVE_WIN = 32'h6000_0000,
    parameter [23:0] SAVE_BASE_W = 24'h04_0000,     // SDRAM word address of save byte 0
    parameter [31:0] LOG_BYTES = 32'd256,
    parameter integer DIAG_POS = -1,                // data.json position of the NDSDiag log slot (docs/diag.md); -1: none
    parameter [31:0] DIAG_BYTES = 32'h0008_0000,
    // 1: the log slot's file comes back at launch (the Pocket loads a nonvolatile slot as it does the save): bridge
    // DIAG_WIN + o (o < DIAG_BYTES) goes into the FIFO for SDRAM word DIAG_BASE_W + o/4 (the PSRAM probe card, core_top_ds
    // PSB, reads its old header there to go on after it; docs/results/psram-sbprobe-20261201). 0: the window is ignored
    parameter integer DIAG_LOAD = 0,
    parameter [31:0] DIAG_WIN = 32'h7000_0000,
    parameter [23:0] DIAG_BASE_W = 24'h10_0000,
    parameter [31:0] MS_CLOCKS = 32'd74250,
    // T19 (core_top_ds GL_CUT2 16): no count of clocks and milliseconds of its own. tk19 and tk17 are one clock every 2^19 and 2^17 clocks, from apf_top's
    // free-running count: a turn is 145 of tk19 (1.0238 s for ms[9:0]'s 1.024 s); what waited for a millisecond's end waits for tk17 (1.77 ms: LINK_FIX 4's gap
    // is 1.77 to 3.5 ms, not 1 to 2); the slow turns have a count of their own. ms is 0 (the debug log alone shows it)
    parameter bit T19 = 0,
    parameter integer PASS_A = 1,                   // 0: no pass A (the DS core), fetches at once
    // 1: the save flush. On sv_dirty (about a second after the game's last write to its save memory) the save slot is written
    // back with a target "data slot write" (0x0184) from nds_save_read's bridge window (SAVE_WIN), so the file on the SD card
    // follows the game and not only the quit. 0: sv_dirty, sv_hold and sv_ready are unused
    parameter integer SAVE_FLUSH = 0,
    // GBA_ID >= 0 (core_top_ds GBA_SLOT; docs/results/gba-slot-20261219): the .gba file's slot ID; gba_loaded is set
    // when the scan finds it with a nonzero size. Its save (the 128 KiB flash, data slot 14) is the file the GBA cores
    // use, /Saves/<path of the .gba>.sav: the firmware (sw/scpu/cache.c gba_save) asks for the .gba's path and opens the
    // save with fetch commands whose offset has bits 29 and 28 set: bits 27:26 = 0 get the .gba's file name (the path
    // comes into the fetch window as a block does), 1 open into slot 14 the file named at the save's SDRAM words 0-65
    // (read by the Pocket through nds_save_read), 2 read slot 14 at offset[16:0]. sv_wok: the last such read had no
    // error (the firmware stops at the first error and reads 128 KiB), so the file is there and full size: with
    // gba_dirty (the DS wrote the flash) a flush writes it back too, sv_g. The Pocket's quit does not touch slot 14
    parameter integer GBA_ID = -1,
    // LINK_FIX: a card command the Pocket never answers, or answers late, no longer stops the core (docs/state-import.md "Card reads that get
    // no answer"). One bit a part, 0 as before:
    //  1  a command without a word for 2 to 3 s (three turns of ms[9:0]; not counted under fc_hold) is withdrawn (tgt_abort) and ends as an error,
    //     which the firmware asks again. The answer to a withdrawn command may still come: from the first error on, the number of the try (num,
    //     never 0 again) is in the ROM read's bridge address, words with another number are dropped, and a command ends only with its first
    //     and last word seen and the Pocket's "ok" standing (tgt_live)
    //  2  a save write that fails is made again, three times at most, at a turn of ms[9:0], ROM reads in between; and once more after a success
    //     then (a late answer to the first try may have read the ring in its middle)
    //  4  1 to 2 ms without a command after a save write
    //  8  slot 1's file name and open (offset bits 29:26 all set, bit 25: open), its name taken from GBA_SV's SDRAM window + 32 K words (sv_nm)
    // 16  the end marker waits for a clock in which nothing else goes into the FIFO and it has room; a word lost to a full FIFO is an error
    // 32  (with 16) after a word lost to a full FIFO nothing more of that block goes in: the ROM cache reads a block while it lands
    //     (nds_cart_scpu PART) by its last word written, so the words behind the gap would release the gap too, old SDRAM and all
    // 64  (with 2) a save whose four writes all failed stays to be written: again every 2^SV_SLOW turns (65 s), and at the game's next save. Without
    //     it the save counted as done, and only the game's next one or a proper quit wrote it
    // 256, 512, 1024  nds_fetch_hold's FIX 1, 2, 4. Here only 512: sv_busy, a save write is due or under way (not one that waits for a slow turn,
    //     nor one held for good after the Pocket read a slot itself)
    parameter integer SV_SLOW = 6,
    // 16384 (with 1): a read of a file the Pocket has not taken up when the hold (fc_hold) begins is withdrawn and goes out again after it, no error of
    //     the card's; one it has taken up is waited for (rd_fly, nds_ss), 3 s at most. Before, a read still posted as the state's read-out began was
    //     never answered (openfpga-PlayStation test41), and the game stood still for ever
    // SV_DRY (with LINK_FIX 2 and 64): a save write during which nds_save_read ran dry (sv_dry) has failed, whatever the Pocket says. No
    // answer of it can come late, so a good write after only such failures needs no other one after it
    parameter integer SV_DRY = 0,
    // MS_W: the bits of ms, and below 32 its clocks are counted in the bits MS_CLOCKS needs (17 at 74.25 MHz). All that reads ms but the debug
    // log is ms[9:0] and ms[10 +: SV_SLOW]: 16 is enough (a_ms, the load's time, then turns over every 65.5 s; only the log has it)
    parameter integer MS_W = 32,
    parameter integer LINK_FIX = 0
) (
    input wire clk, reset,
    input wire tk19, tk17,                      // (T19)
    input wire allcomplete,
    input wire bridge_wr,
    input wire [31:0] bridge_addr, bridge_wr_data,
    // save
    input wire [2:0] save_type,                 // BOOTCTL[6:4], synchronised to clk
    output reg [20:0] save_loaded = 0,          // bytes of the loaded .sav (valid with sizes_valid)
    output wire [7:0] save_info,
    output reg [20:0] save_bytes = 0,           // the chip size of save_type (the size word's value)
    // APF data table, port A
    output wire [9:0] dt_addr,
    output wire dt_wren,
    input  wire dt_hold,                         // core_bridge_cmd_lean DT_SDP: the last read was the bridge's: wait again
    output wire [31:0] dt_data,
    input wire [31:0] dt_q,
    // APF target command
    output reg tgt_read = 0,
    // save flush (SAVE_FLUSH)
    input wire sv_dirty,                        // one clock: the game wrote its save memory and has stopped
    input wire sv_hold,                         // no new flush (the Pocket has asked for the save itself)
    input wire sv_ready,                        // nds_save_read: the run sv_start began has its first words
    input wire sv_dry,                          // (SV_DRY) nds_save_read: the run's words may not have been there in time
    input  wire ss_on,                          // (LINK_FIX 2048) a save state is asked or read out: a save write the Pocket has taken up is not given up, it reads on after it
    input  wire sv_off,                         // (LINK_FIX 512) nds_fetch_hold: a save write the Pocket has not taken up is withdrawn, and made again
    output wire rd_fly,                         // (LINK_FIX 16384) a read of a file is with the Pocket
    output reg  sv_busy = 0,                    // (LINK_FIX 512) the game's save is on its way to the SD card
    output wire sv_start,                       // one clock: nds_save_read starts a run
    (* altera_attribute = "-name AUTO_CLOCK_ENABLE_RECOGNITION OFF; -name ALLOW_SYNCH_CTRL_USAGE OFF" *) output reg tgt_write = 0,
    (* altera_attribute = "-name AUTO_CLOCK_ENABLE_RECOGNITION OFF; -name ALLOW_SYNCH_CTRL_USAGE OFF" *) output reg tgt_sv = 0,                      // the target command in flight is the save's (slot, window and length)
    output wire [31:0] tgt_offset, tgt_bridge, tgt_length,
    input wire tgt_ack, tgt_done,
    input wire [2:0] tgt_err,
    output reg tgt_get = 0, tgt_open = 0,       // GBA_ID: get / open file (held as tgt_read)
    output reg sv_g = 0,                        // the save flush is slot 14's
    input wire gba_dirty,                       // the DS has written the GBA slot's flash (level)
    // SDRAM write FIFO: {marker, word address, data}; a marker's data[2:0] is the APF error
    output reg f_wr = 0,
    output reg [56:0] f_data = 0,
    // fetch command from the cache: {length[14:0], offset[31:0], blocks[2:0], slot4..slot0[13:0]}
    input wire fc_recv,
    input wire [119:0] fc_data,
    input wire fc_hold,                         // no ROM read goes to the Pocket now (nds_fetch_hold)
    input wire bridge_rd,                       // (LINK_FIX 1)
    input wire [3:0] tgt_live,                  // (LINK_FIX 1) core_bridge_cmd_lean: the Pocket's "ok" stands, its result code
    output reg tgt_abort = 0,                   // (LINK_FIX 1) one clock: the command is withdrawn
    output wire sv_nm,                          // (LINK_FIX 8) the run sv_start begins is of slot 1's name
    input wire f_full,                          // (LINK_FIX 16) the FIFO
    input wire [13:0] fc_slot,                  // FC_RAM: the slot of block bridge_addr[14:12] (not fc_data's)
    // results
    output reg sizes_valid = 0,
    output reg gba_loaded = 0,                  // GBA_ID: a .gba is loaded (valid with sizes_valid)
    output reg [31:0] rom_size = 0, bios9_size = 0, bios7_size = 0, fw_size = 0,
    output reg [31:0] crc9 = 32'hFFFF_FFFF, crc7 = 32'hFFFF_FFFF, crcfw = 32'hFFFF_FFFF,  // running (not inverted)
    output reg [15:0] load_jumps = 0,
    output reg [31:0] load_words = 0,
    output reg [1:0] a_state = 0,               // 0 waiting, 1 running, 2 done, 3 failed
    output reg [31:0] a_crc = 32'hFFFF_FFFF,    // running (not inverted)
    output wire [63:0] a_sig,
    output reg [31:0] a_words = 0, a_ms = 0,
    output reg [15:0] a_cmds = 0, a_errors = 0, a_jumps = 0,
    output reg [15:0] f_cmds = 0, f_errors = 0,
    output wire [31:0] ms                       // milliseconds since all-complete (MS_W bits)
);
    import nds_sig_pkg::*;

    // ---------------- millisecond clock ----------------
`ifdef APF_MSW_MUT
    localparam integer TKW = MS_W < 32 ? $clog2(MS_CLOCKS) - 1 : 32;          // (mutant: a millisecond never ends)
`else
    localparam integer TKW = MS_W < 32 ? $clog2(MS_CLOCKS) : 32;
`endif
    reg [TKW-1:0]  tick = 0;
    reg [MS_W-1:0] ms_r = 0;
    reg ticking = 0;
    assign ms = T19 ? 32'd0 : 32'(ms_r);
    reg [7:0] tn = 0;                           // (T19) tk19 in this turn
    reg [SV_SLOW-1:0] tw = 0;                   // (T19) turns
    always @(posedge clk) begin
        if (allcomplete) ticking <= 1;
        if (reset || T19) begin tick <= 0; ms_r <= 0; ticking <= 0; end
        else if (ticking) begin
            if (tick == MS_CLOCKS - 1) begin tick <= 0; ms_r <= ms_r + 1'b1; end
            else tick <= tick + 1'b1;
        end
    end
`ifndef ALTERA_RESERVED_QIS
    generate if (MS_W < 32 && !T19) begin : g_msk               // the 32-bit counters as they were: the same turns, and the same ms in the bits kept
        reg [31:0] k_tick = 0, k_ms = 0;
        always @(posedge clk) begin
            if (reset) begin k_tick <= 0; k_ms <= 0; end
            else if (ticking) begin
                if (k_tick == MS_CLOCKS - 1) begin k_tick <= 0; k_ms <= k_ms + 1'b1; end
                else k_tick <= k_tick + 1'b1;
            end
            if ((k_tick == MS_CLOCKS - 1) != (tick == MS_CLOCKS - 1) || k_ms[MS_W-1:0] != ms_r) $error("nds_apf_host MS_W: %0d ms and %0d clocks, not %0d and %0d", ms_r, tick, k_ms, k_tick);
        end
    end endgenerate
`endif

    // ---------------- data table ----------------
    // the entry scanned: 0 to 15 (it stops at 15), so 4 bits (dt_e); dt_entry is its 5-bit view
    reg [3:0] dt_e = 0;
`ifdef HOST_DTE_MUT
    wire [4:0] dt_entry = {2'b0, dt_e[2:0]};                // (mutant: 3 bits, entries 8-15 lost)
`else
    wire [4:0] dt_entry = {1'b0, dt_e};
`endif
    reg dt_size = 0, scanning = 0, scanned = 0;
    reg [1:0] dt_wait = 0;
    // BIOS9, BIOS7 and the firmware also come from slots 18, 19 and 20, Assets/nds/common/bios/ (package.py; the maintainer 2026-12-27): the
    // IDs without bit 4. Of a pair the Pocket skips the file that is missing (its size 0); if both are there the folder's, loaded later, is used
    wire [14:0] dt_id = {dt_q[15:5], dt_q[3:0]};
    reg [5:0] dt_k = 0;                         // the entry's ID: 1, 2, 3, 4, 10, GBA_ID
    reg [1:0] dt_ph = 0;                        // after the scan, in turn: 0 the log's size word, 1 the save's, 2 the diag log's
    always @(posedge clk) begin
        dt_ph <= dt_ph == 2'd0 ? (SAVE_POS >= 0 ? 2'd1 : DIAG_POS >= 0 ? 2'd2 : 2'd0) :
                 dt_ph == 2'd1 && DIAG_POS >= 0 ? 2'd2 : 2'd0;
        case (save_type)
            3'd1: save_bytes <= 21'h00200;
            3'd2: save_bytes <= 21'h02000;
            3'd3: save_bytes <= 21'h10000;
            3'd4: save_bytes <= 21'h20000;
            3'd5: save_bytes <= 21'h40000;
            3'd6: save_bytes <= 21'h80000;
            3'd7: save_bytes <= 21'h100000;
            default: save_bytes <= 0;
        endcase
    end
    assign dt_addr = scanning ? {4'b0, dt_entry, dt_size} : dt_ph == 2'd1 ? 10'(2 * SAVE_POS + 1) :
                     dt_ph == 2'd2 ? 10'(2 * DIAG_POS + 1) : 10'(2 * LOG_POS + 1);
    assign dt_wren = scanned;
    assign dt_data = dt_ph == 2'd1 ? {11'b0, save_bytes} : dt_ph == 2'd2 ? DIAG_BYTES : LOG_BYTES;
    reg [3:0] size_type = 0;                    // {valid, type} from the loaded file's size
    reg [3:0] ndt_type = 0;                     // {valid, type} from the tables' header word 0x6C
    assign save_info = {ndt_type, size_type};
    always @(posedge clk) begin
        if (reset) begin scanning <= 0; scanned <= 0; sizes_valid <= 0; save_loaded <= 0; size_type <= 0; gba_loaded <= 0; end
        else if (!scanning && !scanned && allcomplete) begin
            scanning <= 1; dt_e <= 0; dt_size <= 0; dt_wait <= 0;
        end else if (scanning) begin
            if (dt_hold) dt_wait <= 0;                // (DT_SDP: the bridge had the read port: read again)
            else if (dt_wait != 2'd3) dt_wait <= dt_wait + 1'b1;
            else begin
                dt_wait <= 0;
                if (!dt_size) begin dt_k <= {GBA_ID >= 0 && dt_q[15:0] == 16'(GBA_ID), dt_q[15:0] == 16'd10, dt_id == 15'd4, dt_id == 15'd3, dt_id == 15'd2, dt_q[15:0] == 16'd1}; dt_size <= 1; end
                else begin
                    if (dt_k[0]) rom_size <= dt_q;
                    if (dt_k[1] && dt_q != 0) bios9_size <= dt_q;
                    if (dt_k[2] && dt_q != 0) bios7_size <= dt_q;
`ifdef APF_HOST_BIOS_MUT
                    if (dt_k[3]) fw_size <= dt_q;                       // (mutant: the last of the two, 0 if missing)
`else
                    if (dt_k[3] && dt_q != 0) fw_size <= dt_q;          // (the last that is there, as its bytes: loaded over the first's)
`endif
                    if (dt_k[5]) gba_loaded <= dt_q != 32'd0;
                    if (dt_k[4] && SAVE_POS >= 0) begin
                            save_loaded <= dt_q > 32'h10_0000 ? 21'h10_0000 : dt_q[20:0];
                            case (dt_q)
                                32'h0000_0200: size_type <= 4'h9;
                                32'h0000_2000: size_type <= 4'hA;
                                32'h0001_0000: size_type <= 4'hB;
                                32'h0002_0000: size_type <= 4'hC;
                                32'h0004_0000: size_type <= 4'hD;
                                32'h0008_0000: size_type <= 4'hE;
                                32'h0010_0000: size_type <= 4'hF;
                                default: size_type <= 0;
                            endcase
                    end
                    dt_size <= 0;
                    if (dt_entry == 5'd15) begin scanning <= 0; scanned <= 1; sizes_valid <= 1; end
                    else dt_e <= dt_e + 1'b1;
                end
            end
        end
    end

    // ---------------- target commands ----------------
    localparam [2:0] T_IDLE = 0, T_RUN = 1, T_MARK = 2, T_DONE = 3, T_SVS = 4, T_SVW = 5;
    // (no clock enables or synchronous clears of their own on the flush's registers: the device has no LAB to
    // spare for another control set, #1855 LABs of 1848 with them)
    (* altera_attribute = "-name AUTO_CLOCK_ENABLE_RECOGNITION OFF; -name ALLOW_SYNCH_CTRL_USAGE OFF" *) reg sv_pend = 0;
    reg [2:0] tst = T_IDLE;
    reg low_seen = 0, direct = 0;
    wire in_fetch;
    wire x_cmd = GBA_ID >= 0 && fc_data[102] && fc_data[101];     // offset bits 29, 28 (fc_data[73] is bit 0)
    localparam bit L_TMO = LINK_FIX & 1, L_SAVE = LINK_FIX >> 1 & 1, L_GAP = LINK_FIX >> 2 & 1, L_OPEN = LINK_FIX >> 3 & 1, L_MARK = LINK_FIX >> 4 & 1, L_STOP = LINK_FIX >> 5 & 1, L_KEEP = LINK_FIX >> 6 & 1;
    wire x_one = L_OPEN && x_cmd && fc_data[100] && fc_data[99];         // slot 1's (fc_data[98]: open)
    wire x_rd = x_cmd && fc_data[100] && !x_one;
    wire x_open = x_cmd && !fc_data[100] && fc_data[99] || x_one && fc_data[98];
    wire x_get = x_cmd && !fc_data[100] && !fc_data[99] || x_one && !fc_data[98];
    reg opn = 0, sv_pg = 0, sv_wok = 0;
    wire sv_gds = sv_pend && save_type != 0, sv_gg = GBA_ID >= 0 && sv_pg && sv_wok && gba_dirty;
    wire ms_end = T19 ? tk17 : tick == MS_CLOCKS - 1;
`ifdef HOST_TN_MUT
    wire turn = T19 ? tk19 && tn[4] : ms_end && &ms[9:0];                // (mutant: a turn eight times as often)
`else
    wire turn = T19 ? tk19 && tn[7] && tn[4] : ms_end && &ms[9:0];       // (every 1.024 s)
`endif
    always @(posedge clk) if (T19) begin if (tk19) tn <= turn ? 8'd0 : tn + 1'b1; if (turn) tw <= tw + 1'b1; end
    wire slowt = T19 ? &tw : &ms[10 +: SV_SLOW];                         // (every 65 s)
    reg sv_due = 0;                                                      // (a turn since the last one that failed)
    reg [1:0] sv_try = 0;                                                // save writes that failed in a row
    reg sv_slow = 0;                                                     // (L_KEEP: four failed, the next one at a slow turn)
    wire sv_go = SAVE_FLUSH != 0 && (sv_gds || sv_gg) && !sv_hold && (!L_SAVE || sv_try == 0 || sv_due);
    reg [1:0] gap = 0;
    reg [2:0] num = 0;
    reg [1:0] wd = 0;
    reg first = 0, last = 0, lost = 0;
    reg x_named = 0;                                                     // (the command under way is a file name's)
    wire rd_sv = bridge_rd && bridge_addr[31:22] == SAVE_WIN[31:22];     // (the save, or a file name)
    wire word_v = tgt_sv || opn ? rd_sv : bridge_wr && in_fetch;
    wire [18:0] w_off = {bridge_addr[20:16] & {5{tgt_sv}}, bridge_addr[15:2]};          // (a ROM read: num is above)
    wire w_first = word_v && w_off == 0;
    // w_off + 1 is the length in words, without the adder: bit 0 differs, and each bit above differs where the one below went from 1 to 0
`ifdef APF_WNEXT_MUT
    wire w_end = (w_off ^ tgt_length[20:2] ^ {w_off[17:0], 1'b1}) == 19'd0;                              // (mutant: where the one below was 1)
`else
    wire w_end = (w_off ^ tgt_length[20:2] ^ {w_off[17:0] & ~tgt_length[19:2], 1'b1}) == 19'd0;
`endif
    // (a file name or an open: no count of words to go by; the firmware looks at the name)
    wire whole = !L_TMO || num == 0 || tgt_live[3] && (last || opn || x_named && !tgt_sv || tgt_live[2:0] != 0);
    wire fin = low_seen && tgt_done && whole;
    wire bad = !fin || (L_TMO && num != 0 ? tgt_live[2:0] : tgt_err) != 0;
    wire sv_bad = bad || SV_DRY != 0 && sv_dry;
    reg sv_lt = 0;                                                       // (SV_DRY: one of the writes that failed in a row did so at the Pocket)
    assign sv_start = tst == T_SVS;
`ifdef HOST_OFF_MUT
    wire sv_wd = 1'b0;                                                   // (mutant: it stays posted through the state's read-out)
`else
    // (at a turn of the millisecond: the program's short "not yet" runs, a few clocks once a frame, leave the write alone)
    wire sv_wd = (LINK_FIX >> 9 & 1) != 0 && sv_off && ms_end && tgt_sv && low_seen && !tgt_ack && !tgt_done;
`endif
    always @(posedge clk) sv_busy <= SAVE_FLUSH != 0 && (LINK_FIX >> 9 & 1) != 0 && ((sv_gds || sv_gg) && !sv_slow && !sv_hold || tgt_sv || sv_start);
    wire mark_ok = !bridge_wr && (!L_MARK || !f_wr && !f_full);          // (T_MARK's clock)
    wire mark_now = L_MARK && tst == T_MARK && mark_ok;
    assign sv_nm = L_OPEN && opn && x_one;
    reg [2:0] err = 0;
    // (a block that is not whole although it ended "ok": a word lost to a full FIFO; a block of the GBA save without its last word, a file
    // shorter than 128 KiB for one. Its marker says so)
    wire x_bad = L_MARK && (lost || x_rd && !last);
    // pass A
    reg a_pending = 0;
    reg [31:0] a_off = 0, a_next = 0;
    reg [1:0] a_tries = 0;
    reg [31:0] a_crc_save = 0, a_next_save = 0, a_words_save = 0;
    reg [63:0] a_sig_save = 0;
    reg [31:0] a_t0 = 0;
    // fetch: fc_data as nds_bundle_cdc holds it until the next command
    reg fc_pending = 0;
    wire [119:0] fc = fc_data;
    // pass A's length is a register loaded at issue (as a view of a_off it made
    // a 15 ns path into T_DONE's end-of-file test, #285); without pass A it is
    // never loaded and drops out
    reg [31:0] a_len = 0;
    assign tgt_offset = tgt_sv ? 32'b0 : direct ? a_off : fc[104:73];
    // (as sv_wd, at a turn of the millisecond: the command has reached the bridge's register by then)
    localparam bit L_RDW = LINK_FIX >> 14 & LINK_FIX & 1;
`ifdef HOST_RDW_MUT
    wire rd_wd = 1'b0;                                                   // (mutant: it stays posted through the state's read-out)
`else
    wire rd_wd = L_RDW && fc_hold && ms_end && !tgt_sv && !direct && low_seen && !tgt_ack && !tgt_done && !word_v;
`endif
    assign rd_fly = L_RDW && tst == T_RUN && !tgt_sv;
    assign tgt_bridge = tgt_sv ? SAVE_WIN : direct ? DIRECT_WIN : L_TMO ? {FETCH_WIN[31:19], num, 16'b0} : FETCH_WIN;
    assign tgt_length = tgt_sv ? {11'b0, sv_g ? 21'h2_0000 : save_bytes} : direct ? a_len : {17'b0, fc[119:105]};
    wire [2:0] fc_blocks = fc[72:70];
    reg restore = 0;
    reg mark_wr = 0;
    wire [63:0] sig_now;
    always @(posedge clk) begin
        if (fc_recv) fc_pending <= 1;
        mark_wr <= 0; tgt_abort <= 0;
        // (the words of the command under way; a new one starts with none)
        if (tst == T_IDLE || tst == T_SVW) begin first <= 0; last <= 0; end
        else if (word_v) begin first <= first || w_first; last <= last || (first || w_first) && (w_end || tgt_length[20:2] == 0); end   // (a file's last 1 to 3 bytes: one word)
        // (under the hold it stands still, but not for a save write the Pocket has taken up: the hold's end waits for that one, nds_ss srv)
`ifdef HOST_WD_MUT
        if (tst != T_RUN || fc_hold || word_v) wd <= 0;             // (mutant, as before 2026-12-23: the two wait for each other)
`else
`ifdef HOST_ON_MUT
        if (tst != T_RUN || fc_hold && !(tgt_sv && tgt_ack) || word_v) wd <= 0;     // (mutant: given up and started again under the Pocket's read)
`else
        if (tst != T_RUN || ((LINK_FIX >> 11 & 1) != 0 && ss_on ? fc_hold && !(L_RDW && tgt_ack && !tgt_sv) || tgt_sv && tgt_ack : fc_hold && !((tgt_sv || L_RDW) && tgt_ack)) || word_v) wd <= 0;
`endif
`endif
        else if (turn) wd <= wd + 1'b1;
        if (tst == T_RUN && tgt_sv) sv_due <= 0; else if (turn && (!sv_slow || slowt) || sv_slow && sv_dirty) sv_due <= 1;
        if (tst == T_IDLE) lost <= 0; else if (f_wr && f_full) lost <= 1;
        if (tst == T_RUN && tgt_sv) gap <= 2'd2; else if (ms_end && gap != 0) gap <= gap - 1'b1;
        if (SAVE_FLUSH != 0 && sv_dirty) begin sv_pend <= 1; sv_pg <= 1; end
        if (reset) begin
            tst <= T_IDLE; tgt_read <= 0; a_state <= 0; a_pending <= 0; fc_pending <= 0;
            tgt_write <= 0; tgt_sv <= 0; sv_pend <= 0; tgt_get <= 0; tgt_open <= 0; opn <= 0; sv_pg <= 0; sv_wok <= 0;
            sv_try <= 0; num <= 0; x_named <= 0; sv_slow <= 0; sv_lt <= 0;
        end else case (tst)
            T_IDLE: begin
                // (fc_hold: nds_fetch_hold; the command waits here and goes out after it)
                if (sizes_valid && a_state == 0) begin
                    if (rom_size == 0) a_state <= 3;
                    else if (PASS_A == 0) a_state <= 2;
                    else begin a_state <= 1; a_off <= 0; a_tries <= 0; a_t0 <= ms; a_pending <= 1; end
                end else if (a_pending) begin
                    direct <= 1;
                    a_len <= rom_size - a_off > DIRECT_CHUNK ? DIRECT_CHUNK : rom_size - a_off;
                    a_crc_save <= a_crc; a_sig_save <= sig_now; a_next_save <= a_next; a_words_save <= a_words;
                    tgt_read <= 1; low_seen <= 0; tst <= T_RUN;
                end else if (L_GAP && gap != 0) begin
                end else if (fc_pending && a_state[1] && !fc_hold) begin
                    direct <= 0; fc_pending <= 0; x_named <= x_get;
                    tgt_read <= !x_open && !x_get; tgt_get <= x_get; opn <= x_open;
                    low_seen <= 0; tst <= x_open ? T_SVS : T_RUN;
                end else if (sv_go && a_state[1]) begin
                    // (writes during the flush bring another sv_dirty: the next flush follows them)
                    if (!sv_dirty && sv_gds) sv_pend <= 0;
                    if (!sv_dirty && !sv_gds) sv_pg <= 0;
                    sv_g <= !sv_gds;
                    tst <= T_SVS;
                end
            end
            T_RUN: begin
                if (!tgt_done) begin low_seen <= 1; tgt_read <= 0; tgt_write <= 0; tgt_get <= 0; tgt_open <= 0; end
                if (fin || L_TMO && turn && wd == 2'd2 && !word_v || sv_wd || rd_wd) begin
                    err <= !L_TMO ? tgt_err : !fin ? 3'd7 : num != 0 ? tgt_live[2:0] : tgt_err;
                    if (L_TMO && !fin) begin tgt_abort <= 1; tgt_read <= 0; tgt_write <= 0; tgt_get <= 0; tgt_open <= 0; end
                    if (L_TMO && bad) num <= &num ? 3'd1 : num + 1'b1;
                    tgt_sv <= 0; opn <= 0;
                    tst <= tgt_sv || rd_wd ? T_IDLE : direct ? T_DONE : T_MARK;
                    if (rd_wd) fc_pending <= 1;
                    if (L_SAVE && tgt_sv) begin
                        sv_try <= sv_wd ? sv_try : sv_bad && sv_try != 2'd3 ? sv_try + 1'b1 : L_KEEP && sv_bad ? 2'd3 : 2'd0;
                        sv_slow <= sv_wd ? sv_slow : L_KEEP && sv_bad && sv_try == 2'd3;
                        sv_lt <= bad || sv_bad && sv_lt;
                        if (sv_bad ? L_KEEP || sv_try != 2'd3 : SV_DRY != 0 ? sv_lt : sv_try != 0) begin if (sv_g) sv_pg <= 1; else sv_pend <= 1; end
                    end
                end
            end
            // nds_save_read drops the old run's fill count in the clock after sv_start, so sv_ready is the new run's
            // from T_SVW on; the parameters change one clock before the command's edge
            T_SVS: begin tgt_sv <= !opn; tst <= T_SVW; end
            T_SVW: if (sv_ready) begin tgt_write <= !opn; tgt_open <= opn; low_seen <= 0; tst <= T_RUN; end
            T_MARK: if (mark_ok) begin
                // after the command's last data word (FIFO order), in a clock
                // with no bridge write to share the FIFO port with
                mark_wr <= !L_MARK;
                f_cmds <= f_cmds + 1'b1;
                if (err != 0) f_errors <= f_errors + 1'b1;
`ifdef HOST_WOK_MUT
                if (x_cmd) sv_wok <= x_rd;                      // (mutant: a short or missing save counts as loaded)
`else
                if (x_cmd && !x_one) sv_wok <= x_rd && err == 0 && !x_bad;   // (the error its marker says)
`endif
                tst <= T_IDLE;
            end
            T_DONE: begin
                a_cmds <= a_cmds + 1'b1;
                tst <= T_IDLE;
                if (err != 0) begin
                    a_errors <= a_errors + 1'b1;
                    restore <= 1;
                    if (a_tries == 2'd3) begin a_state <= 3; a_pending <= 0; end
                    a_tries <= a_tries + 1'b1;
                end else begin
                    a_tries <= 0;
                    if (a_off + tgt_length >= rom_size) begin a_pending <= 0; a_state <= 2; a_ms <= ms - a_t0; end
                    else a_off <= a_off + tgt_length;
                end
            end
            default: tst <= T_IDLE;
        endcase
        if (tst != T_DONE) restore <= 0;
    end

    // ---------------- bridge writes ----------------
    // (window 3, 0x10300000: the boot ROM image, ID 12, for nds_top BOOT_SRAM; no CRC)
    wire in_load = bridge_addr[31:22] == 10'b0001_0000_00;
    assign in_fetch = tst == T_RUN && !direct && bridge_addr[31:19] == FETCH_WIN[31:19] && bridge_addr[18:16] == (L_TMO ? num : FETCH_WIN[18:16])
                    && bridge_addr[15:0] < tgt_length[15:0] && bridge_addr[14:12] < fc_blocks;
    wire in_direct = tst == T_RUN && direct && bridge_addr[31:18] == DIRECT_WIN[31:18];
    reg [13:0] fslot_m;
    always @* case (bridge_addr[14:12])
        3'd0: fslot_m = fc[13:0];
        3'd1: fslot_m = fc[27:14];
        3'd2: fslot_m = fc[41:28];
        3'd3: fslot_m = fc[55:42];
        default: fslot_m = fc[69:56];
    endcase
    wire [13:0] fslot = FC_RAM != 0 ? fc_slot : fslot_m;
    (* ramstyle = "logic" *) reg [19:0] load_next [0:2];
    wire in_ndt = bridge_addr[31:20] == NDT_WIN[31:20];
    wire in_save = SAVE_POS >= 0 && bridge_addr[31:22] == SAVE_WIN[31:22] && !bridge_addr[20];   // (+ 2 MiB: data slot 9)
    wire in_diag = DIAG_LOAD != 0 && bridge_addr[31:19] == DIAG_WIN[31:19];   // (512 KiB)
    reg clr_pend = 1;                       // the power-up write of 0 to the tables' magic
    always @(posedge clk) begin
        f_wr <= 0;
        if (reset) clr_pend <= 1;
        else if (clr_pend && !bridge_wr && !mark_wr && !mark_now) begin
            clr_pend <= 0; f_wr <= 1; f_data <= {1'b0, NDT_BASE_W, 32'h0};
        end
        // explicit: on the Pocket the declarations' 0xFFFFFFFF did not apply (#55)
        if (reset) begin crc9 <= 32'hFFFF_FFFF; crc7 <= 32'hFFFF_FFFF; crcfw <= 32'hFFFF_FFFF; load_words <= 0; load_jumps <= 0; end
        if (mark_wr || mark_now) begin f_wr <= 1; f_data <= {1'b1, 24'b0, 29'b0, x_bad ? 3'd7 : err}; end
        if (bridge_wr && in_load) begin
            f_wr <= 1;
            f_data <= {1'b0, SYS_BASE_W + {2'b0, bridge_addr[21:20], 18'b0} + {4'b0, bridge_addr[19:2]}, bridge_wr_data};
            load_words <= load_words + 1'b1;
            if (bridge_addr[19:0] != load_next[bridge_addr[21:20]]) load_jumps <= load_jumps + 1'b1;
            load_next[bridge_addr[21:20]] <= bridge_addr[19:0] + 20'd4;
            case (bridge_addr[21:20])
                2'd0: crc9 <= crc32_word(crc9, bridge_wr_data, 3'd4);
                2'd1: crc7 <= crc32_word(crc7, bridge_wr_data, 3'd4);
                2'd2: crcfw <= crc32_word(crcfw, bridge_wr_data, 3'd4);
                default: ;
            endcase
        end
        if (bridge_wr && in_ndt) begin
            f_wr <= 1;
            f_data <= {1'b0, NDT_BASE_W + {6'b0, bridge_addr[19:2]}, bridge_wr_data};
        end
        if (reset) ndt_type <= 0;
        else if (bridge_wr && in_ndt && bridge_addr[19:0] == 20'h6C) ndt_type <= {bridge_wr_data[31], bridge_wr_data[2:0]};
        if (bridge_wr && bridge_addr[31:22] == SAVE_WIN[31:22] + 10'd1) begin    // a save state to load
            f_wr <= 1;
            f_data <= {1'b0, 24'h10_0000 | {4'b0, bridge_addr[21:2]}, bridge_wr_data};
        end
        if (bridge_wr && in_save) begin
            f_wr <= 1;
            f_data <= {1'b0, SAVE_BASE_W + {4'b0, bridge_addr[21], 1'b0, bridge_addr[21] | bridge_addr[19], bridge_addr[18:2]}, bridge_wr_data};
        end
        if (bridge_wr && in_diag) begin
            f_wr <= 1;
            f_data <= {1'b0, DIAG_BASE_W + {7'b0, bridge_addr[18:2]}, bridge_wr_data};
        end
        if (bridge_wr && in_fetch) begin
            f_wr <= !(L_STOP && (lost || f_wr && f_full));
            f_data <= {1'b0, CACHE_BASE_W + {fslot, 10'b0} + {14'b0, bridge_addr[11:2]}, bridge_wr_data};
        end
    end

    // pass A sums: four stages per bridge word (the host's words are far
    // apart): window offset, file position, bytes left, then the CRC-32 (four
    // fixed-length trees, picked by the bytes in the file) and the signature.
    reg p0_v = 0, p1_v = 0, p2_v = 0;
    reg [17:0] p0_off = 0;
    reg [31:0] p0_d = 0, p1_d = 0, p2_d = 0, p1_pos = 0, p2_pos = 0, p2_left = 0;
    always @(posedge clk) begin
        p0_v <= bridge_wr && in_direct; p0_off <= bridge_addr[17:0]; p0_d <= bridge_wr_data;
        p1_v <= p0_v; p1_pos <= tgt_offset + {14'b0, p0_off}; p1_d <= p0_d;
        p2_v <= p1_v && p1_pos < rom_size; p2_pos <= p1_pos; p2_left <= rom_size - p1_pos; p2_d <= p1_d;
    end
    wire [31:0] a_pos = p2_pos;
    wire [2:0] a_bytes = p2_left >= 4 ? 3'd4 : p2_left[2:0];
    wire [31:0] a_mask = a_bytes == 3'd4 ? 32'hFFFF_FFFF : a_bytes == 3'd3 ? 32'h00FF_FFFF
                       : a_bytes == 3'd2 ? 32'h0000_FFFF : 32'h0000_00FF;
    wire a_take = p2_v;
    reg sig_v = 0;
    reg [31:0] sig_i = 0, sig_d = 0;
    always @(posedge clk) begin
        sig_v <= a_take;
        sig_i <= {2'b0, a_pos[31:2]};
        sig_d <= p2_d & a_mask;
        if (reset) begin
            a_crc <= 32'hFFFF_FFFF; a_next <= 0; a_words <= 0; a_jumps <= 0;
        end else if (restore) begin
            a_crc <= a_crc_save; a_next <= a_next_save; a_words <= a_words_save;
        end else if (a_take) begin
            a_words <= a_words + 1'b1;
            if (a_pos != a_next) a_jumps <= a_jumps + 1'b1;
            a_next <= a_pos + 32'd4;
            case (a_bytes)
                3'd4: a_crc <= crc32_word(a_crc, p2_d, 3'd4);
                3'd3: a_crc <= crc32_word(a_crc, p2_d, 3'd3);
                3'd2: a_crc <= crc32_word(a_crc, p2_d, 3'd2);
                default: a_crc <= crc32_word(a_crc, p2_d, 3'd1);
            endcase
        end
    end
    // signature with restore: sig_base holds the value to roll back to
    reg [63:0] sig_base = 0;
    wire [63:0] sig_acc;
    nds_sig sig_a (.clk(clk), .clear(reset || restore), .valid(sig_v), .index(sig_i), .data(sig_d), .sig(sig_acc));
    always @(posedge clk) if (reset) sig_base <= 0; else if (restore) sig_base <= a_sig_save;
    // sig_now = sig_base combined with the accumulator since the last restore
    assign sig_now = {sig_base[63:32] ^ sig_acc[63:32], sig_base[31:0] + sig_acc[31:0]};
    assign a_sig = sig_now;
endmodule
`default_nettype wire
