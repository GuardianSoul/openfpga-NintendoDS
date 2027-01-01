// SPDX-License-Identifier: MIT
// The DS save's write-back on quit (docs/saves.md, "Write-back"): APF 0x0080
// "request read" for the save slot, then the Pocket reads the slot's bridge
// window one word at a time and keeps the PREVIOUS read's answer.
//
// Adapted from openfpga-PlayStation's psx_memcard_os_read.sv (released since 0.5.3):
// the same prefill-a-ring-then-acknowledge order. What
// differs: PSX's memory port is on the host clock and its card has a fixed
// size; here the ring is filled on clk_bus straight from the SDRAM arbiter, so
// the ring is a dual-clock RAM with the two pointers crossed by nds_bundle_cdc
// (each side sees the other's pointer late, which only holds it back), and
// the word count follows the save chip. No freeze is needed: the DS has stopped
// writing the save by the time the Pocket quits, and a word the game writes
// meanwhile is read either before or after, as on a flashcart.
//
// Bridge read of word a (window offset / 4): ring[a mod 256], no checks: the Pocket reads in order, in 1 KiB pieces,
// each followed by a dummy read of the next word, and then reads that word again as the next piece's first. The fill
// stays at most AHEAD words past the last read, so that word and the BACK before it stay in the ring, and it is far
// faster than the Pocket reads. A read past the save's end (the last piece's dummy) returns a stale word the Pocket
// drops. A new 0x0080 restarts from word 0: gen, a Gray count of two bits, so the clk_74a side can take the SDRAM
// side's copy of it (done: that run's first words are in the ring) through plain synchronisers.
// The positions cross and are compared mod 512: wp - ra is 1 to AHEAD + BACK in a healthy run. (2026-12-16: before,
// both 19-bit pointers crossed and every read was range-checked, 98 ALMs; save_read_eq compares the two)
`default_nettype none
module nds_save_read #(
    parameter [15:0] SLOT_ID = 16'd10,
    parameter [7:0] WIN = 8'h60,              // bridge window, address[31:24]
    parameter [23:0] BASE_W = 24'h04_0000,    // SDRAM word address of save byte 0
    // TWO = 1: a second slot read the same way (the NDSDiag core's log, docs/diag.md): its ID, bridge window,
    // SDRAM base and size; the run serves whichever slot the 0x0080 asked for
    parameter bit TWO = 0,
    parameter [15:0] SLOT_ID2 = 16'd11,
    parameter [7:0] WIN2 = 8'h70,
    parameter [23:0] BASE_W2 = 24'h10_0000,
    parameter [18:0] WORDS2 = 19'h2_0000,     // (a power of two)
    // THREE = 1: a third slot the same way (the GBA slot's save, core_top_ds GBA_SLOT), in WIN as well (the Pocket reads
    // one slot at a time); BASE_W3's bits below WORDS3 clear
    parameter bit THREE = 0,
    parameter [15:0] SLOT_ID3 = 16'd14,
    parameter [23:0] BASE_W3 = 24'h03_0000,
    parameter [18:0] WORDS3 = 19'h1_0000,
    // DRY = 1: dry says that this run's reads came close to the fill or passed it: a word may have been read before it was in the
    // ring (the word 256 before it goes out instead, and once the reads are 128 ahead every later one is wrong)
    parameter bit DRY = 0,
    // LOW = 64 or 128: low says that fewer than that many words are left ahead of the reads: nds_bport_share then lets no new read of the
    // ROM cache or the service CPU go before the save's. Never before the run's first fill, nor once its last word is in
    parameter integer LOW = 0,
    // DEFER = 1: the state's run (fl3) waits while a read of the save is open: a save write the Pocket has taken up (tk), or a run it has read
    // from (its own 0x0080 from the start) and not to the end. The Pocket stops in the middle of such a read at Sleep, asks for the state and
    // reads the rest of the save after the answer, before the state (NDSPlay080: the .sav held the state's words from there on, and the state
    // came out shifted). A Pocket that reads the state first gets it: its first read starts the run (word 0 follows into bridge_data).
    // The state's run also comes back after the Pocket's own read of the save (0x0080) between the answer and the state: at that one's end, or
    // at the state's first read. Not after a save write (fl): one posted is not taken up yet, and nothing would keep the state's run off its ring
    parameter bit DEFER = 0
) (
    // APF side
    input wire clk, reset,
    input wire rq, input wire [15:0] rq_id,   // core_bridge_cmd dataslot_requestread(_id), held until ack
    output wire rq_ack,
    input wire fl3,                           // one clock: start a run of the save state's buffer (nds_ss)
    input wire flg,                           // with fl: the run is of the third slot (THREE)
    input wire fnm,                           // with fl: the run is of the 32 K words after the third slot's 128 KiB (a file name for the Pocket)
    input wire fl,                            // one clock: start a run without a 0x0080 (the save flush during play)
    input wire tk,                            // (DEFER) a save write is taken up and not finished
    output wire ready,                        // the run's first words are in the ring
    output reg low = 0,                       // (LOW; clk_bus)
    output wire dry,                          // DRY: as above, until the next run's first words (ready)
    input wire [18:0] words,                  // save size in words, a power of two: static (the boot program's save type), so
                                              // both clocks read it directly (as core_top_ds's save facts)
    input wire bridge_rd,
    input wire [31:0] bridge_addr,
    output wire selected,                     // bridge_addr is in WIN
    output reg [31:0] bridge_data = 0,        // the last read's word
    // SDRAM side
    input wire clk_bus, reset_bus,
    output wire m_valid,
    output wire [23:0] m_addr,
    input wire m_ready, m_rvalid,
    input wire [31:0] m_rdata
);
    localparam integer AHEAD = 240;           // most words filled past the last read; 256 - AHEAD stay readable behind it
    (* ramstyle = "M10K" *) reg [31:0] ring [0:255];

    // ---------------- APF side ----------------
    reg [1:0] gen = 0;
    reg rq_d = 0, rd_d = 0;
    reg sel3 = 0;
    reg sel2 = 0;                             // the run serves the second slot (TWO)
    reg seln = 0;
    reg selg = 0;                             // the run serves the third (THREE)
    reg [8:0] ra = 9'h1FF;                    // the last word read (a new run: -1)
    wire is1 = rq_id == SLOT_ID, is2 = TWO && rq_id == SLOT_ID2, is3 = THREE && rq_id == SLOT_ID3;
    wire strobe = bridge_rd && !rd_d && selected;
    wire in_st = bridge_addr[22];             // the state's window, 4 MiB above WIN
    reg open = 0, pend = 0, tk_d = 0, late = 0;
    wire end_a;                               // the run's last word has been read
`ifdef SAVE_DEFER_MUT
    wire run3 = fl3;                                                   // (mutant: the state's run under the save's read)
`elsif SAVE_FIRST_MUT
    wire run3 = DEFER ? (fl3 || pend) && !(tk || open && !(end_a && ready)) : fl3;                      // (mutant: a state read first never gets its run)
`elsif SAVE_ORDER_MUT
    wire run3 = DEFER ? (fl3 || pend) && (!(tk || open && !(end_a && ready)) || strobe && in_st) : fl3;     // (mutant: the save's run ends the state's for good)
`else
    wire run3 = DEFER ? (fl3 || pend) && !(tk || open && !(end_a && ready)) || strobe && in_st && !sel3 : fl3;
`endif
    wire start = rq && (is1 || is2 || is3) && !rq_d || fl || run3;
    wire [1:0] done_a;
    assign ready = done_a == gen;
    // core_bridge_cmd samples the ack from the clock it raises rq and sets rq_id,
    // so a clock with rq low must not acknowledge
    assign rq_ack = rq && (!(is1 || is2 || is3) || rq_d && ready);
    assign selected = bridge_addr[31:24] == (sel2 ? WIN2 : WIN);
    wire rd_up = bridge_rd && !rd_d;
    always @(posedge clk) if (strobe || late) bridge_data <= ring[bridge_addr[9:2] & {8{!late || rd_up}}];
    always @(posedge clk) begin
        rq_d <= rq && (is1 || is2 || is3); rd_d <= bridge_rd;
        if (reset) begin gen <= 0; ra <= 9'h1FF; sel2 <= 0; selg <= 0; seln <= 0; end
        else if (start) begin gen <= {gen[0], !gen[1]}; ra <= 9'h1FF; sel2 <= is2 && !fl && !run3; sel3 <= run3; selg <= fl ? THREE && (flg || fnm) : is3 && !run3; seln <= fl && fnm; end
        else if (strobe && (!DEFER || in_st == sel3)) ra <= bridge_addr[10:2];
        tk_d <= tk;
`ifdef SAVE_ORDER_MUT
        pend <= DEFER && !reset && (fl3 || pend) && !run3;
`elsif SAVE_BACK_MUT
        pend <= DEFER && !reset && (fl3 || pend || start && sel3) && !run3;             // (mutant: after a posted save write too)
`else
        pend <= DEFER && !reset && (fl3 || pend || start && sel3 && !fl) && !run3;
`endif
`ifdef SAVE_LATE_MUT
        late <= DEFER && !reset && (run3 && strobe && in_st || late && !rd_up);         // (mutant: only for a run its first read starts)
`else
        late <= DEFER && !reset && ((run3 || bridge_addr[9:2] == 0) && strobe && in_st || late && !rd_up);      // (a run's first read can come before its word 0; ring[0] stays for 16 reads)
`endif
        if (start) open <= DEFER && !fl && !run3;
        else if (strobe && !in_st && !sel3 && !seln) open <= DEFER;
        else if (reset || end_a && ready || tk_d && !tk) open <= 0;
    end
    wire sel2_c, sel3_c, selg_c, seln_c;
    reg sel3_b = 0, selg_b = 0, seln_b = 0;
    wire [1:0] gen_c;
    wire [8:0] ra_b;
    nds_bundle_cdc #(.W(15)) x_cmd (.a_clk(clk), .a_send(1'b1), .a_data({THREE && seln, THREE && selg, sel3, sel2, gen, ra}), .a_busy(),
        .b_clk(clk_bus), .b_recv(), .b_data({seln_c, selg_c, sel3_c, sel2_c, gen_c, ra_b}));

    // ---------------- SDRAM side ----------------
    reg [1:0] gen_b = 0, done = 0;
    reg busy = 0, issued = 0, sel2_b = 0;
    reg [20:0] wp = 0;                        // words filled
    wire [8:0] pos = wp[8:0] - ra_b;
    // (pos above 384: a read past the fill, which the Pocket never does; filling goes on)
    wire more = !(|(wp & (sel3_b ? 21'h10_0000 : {2'b0, THREE && selg_b ? WORDS3 : sel2_b ? WORDS2 : words}))) && (pos <= AHEAD || pos[8:7] == 2'b11);
    assign m_valid = busy;
    assign m_addr = (sel3_b ? 24'h10_0000 : THREE && selg_b ? BASE_W3 : sel2_b ? BASE_W2 : BASE_W) | {3'b0, wp} | {8'b0, THREE && seln_b, 15'b0};       // (bases at multiples of 1 MiB; BASE_W3 of WORDS3)
    always @(posedge clk_bus) begin
        if (reset_bus) begin gen_b <= 0; done <= 0; busy <= 0; issued <= 0; wp <= 0; selg_b <= 0; end
        else begin
            if (!busy && !issued) begin
                // a new run starts once no word of the old one is on its way
                if (gen_c != gen_b) begin gen_b <= gen_c; sel2_b <= TWO && sel2_c; sel3_b <= sel3_c; selg_b <= THREE && selg_c; seln_b <= THREE && seln_c; wp <= 0; end
                else if (more) busy <= 1;
                else done <= gen_b;
            end
            if (busy && m_ready) begin busy <= 0; issued <= 1; end
            if (issued && m_rvalid) begin
                issued <= 0;
                ring[wp[7:0]] <= m_rdata;
                wp <= wp + 1'b1;
            end
        end
    end
    wire all_w = |(wp & (sel3_b ? 21'h10_0000 : {2'b0, THREE && selg_b ? WORDS3 : sel2_b ? WORDS2 : words}));
`ifdef SAVE_LOW_MUT
    always @(posedge clk_bus) low <= 0;                       // (mutant)
`else
    always @(posedge clk_bus) low <= LOW != 0 && !reset_bus && done == gen_b && gen_c == gen_b && !all_w && (pos[8:7] == 0 && (LOW > 64 || !pos[6]) || pos[8:7] == 2'b11);
`endif
    reg end_b = 0;
    always @(posedge clk_bus) end_b <= DEFER && !reset_bus && done == gen_b && gen_c == gen_b && all_w && pos[8:1] == 0;
    nds_sync #(.W(3)) s_done (.clk(clk), .d({end_b, done}), .q({end_a, done_a}));
    // ra_b is a few clocks old and the fill goes on meanwhile, so a word read too early can look filled by now: fewer than 8 words
    // ahead counts. Not before the run's first fill (done) and not once the save's last word is in: an early read of the last words
    // was seen at the words before them
    generate if (DRY) begin : g_dry
        reg dry_b = 0;
        wire all_in = |(wp & (sel3_b ? 21'h10_0000 : {2'b0, THREE && selg_b ? WORDS3 : sel2_b ? WORDS2 : words}));
        always @(posedge clk_bus)
            if (reset_bus || done != gen_b) dry_b <= 0;
`ifndef SAVE_DRY_MUT
            else if (gen_c == gen_b && !all_in && (pos[8:3] == 0 || pos[8:7] == 2'b11)) dry_b <= 1;
`endif
        wire dry_a;
        nds_sync #(.W(1)) s_dry (.clk(clk), .d(dry_b), .q(dry_a));
        // a read before the run's first words are in: nds_ss starts a posted flush's run again as the Pocket takes the command up, and
        // nobody waits for ready then
        reg early = 0;
`ifndef SAVE_EARLY_MUT
        always @(posedge clk) early <= !reset && !start && (early || strobe && !ready);
`endif
        assign dry = dry_a || early;
    end else begin : g_nodry
        assign dry = 1'b0;
    end endgenerate
endmodule
`default_nettype wire
