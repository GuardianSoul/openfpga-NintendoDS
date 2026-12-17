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
    parameter [18:0] WORDS2 = 19'h2_0000      // (a power of two)
) (
    // APF side
    input wire clk, reset,
    input wire rq, input wire [15:0] rq_id,   // core_bridge_cmd dataslot_requestread(_id), held until ack
    output wire rq_ack,
    input wire fl,                            // one clock: start a run without a 0x0080 (the save flush during play)
    output wire ready,                        // the run's first words are in the ring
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
    reg sel2 = 0;                             // the run serves the second slot (TWO)
    reg [8:0] ra = 9'h1FF;                    // the last word read (a new run: -1)
    wire is1 = rq_id == SLOT_ID, is2 = TWO && rq_id == SLOT_ID2;
    wire start = rq && (is1 || is2) && !rq_d || fl;
    wire [1:0] done_a;
    assign ready = done_a == gen;
    // core_bridge_cmd samples the ack from the clock it raises rq and sets rq_id,
    // so a clock with rq low must not acknowledge
    assign rq_ack = rq && (!(is1 || is2) || rq_d && ready);
    assign selected = bridge_addr[31:24] == (sel2 ? WIN2 : WIN);
    wire strobe = bridge_rd && !rd_d && selected;
    always @(posedge clk) if (strobe) bridge_data <= ring[bridge_addr[9:2]];
    always @(posedge clk) begin
        rq_d <= rq && (is1 || is2); rd_d <= bridge_rd;
        if (reset) begin gen <= 0; ra <= 9'h1FF; sel2 <= 0; end
        else if (start) begin gen <= {gen[0], !gen[1]}; ra <= 9'h1FF; sel2 <= is2 && !fl; end
        else if (strobe) ra <= bridge_addr[10:2];
    end
    wire sel2_c;
    wire [1:0] gen_c;
    wire [8:0] ra_b;
    nds_bundle_cdc #(.W(12)) x_cmd (.a_clk(clk), .a_send(1'b1), .a_data({sel2, gen, ra}), .a_busy(),
        .b_clk(clk_bus), .b_recv(), .b_data({sel2_c, gen_c, ra_b}));

    // ---------------- SDRAM side ----------------
    reg [1:0] gen_b = 0, done = 0;
    reg busy = 0, issued = 0, sel2_b = 0;
    reg [18:0] wp = 0;                        // words filled
    wire [8:0] pos = wp[8:0] - ra_b;
    // (pos above 384: a read past the fill, which the Pocket never does; filling goes on)
    wire more = !(|(wp & (sel2_b ? WORDS2 : words))) && (pos <= AHEAD || pos[8:7] == 2'b11);
    assign m_valid = busy;
    assign m_addr = (sel2_b ? BASE_W2 : BASE_W) | {5'b0, wp};       // (bases at multiples of 1 MiB)
    always @(posedge clk_bus) begin
        if (reset_bus) begin gen_b <= 0; done <= 0; busy <= 0; issued <= 0; wp <= 0; end
        else begin
            if (!busy && !issued) begin
                // a new run starts once no word of the old one is on its way
                if (gen_c != gen_b) begin gen_b <= gen_c; sel2_b <= TWO && sel2_c; wp <= 0; end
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
    nds_sync #(.W(2)) s_done (.clk(clk), .d(done), .q(done_a));
endmodule
`default_nettype wire
