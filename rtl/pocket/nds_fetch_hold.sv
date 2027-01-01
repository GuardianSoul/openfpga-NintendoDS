// SPDX-License-Identifier: MIT
// No target command to the Pocket while it is busy with a save state (docs/state-import.md "Save states and card reads").
// openfpga-PlayStation's test41, on hardware: a data slot read sent while the Pocket reads a Memory out is never answered, also not
// after it, and every later one waits behind it. The DS runs again from the save's answer on, and reads its card. So hold
// (nds_apf_host starts no ROM read, no GBA file command) is high
// - in a save: while the save program runs (the DS stands still, so only a read-ahead could come; before it the game may
//   need a block to reach a frame it can be saved at), and from the answer until the state has been read out
// - in a load: from the request until the Pocket has fetched the answer (it serves no slot read meanwhile). A wake's load is
//   answered at once and holds nothing. But the DS may need a block before it can take the load (its boot program still copies
//   the game, the card is in its KEY1 start-up, a .gba's block holds the ARM9): 2^TL clocks (1.8 s) after the request the reads
//   go out again until the save program runs (so SS_FHOLD needs LINK_FIX 1: a read the Pocket drops then comes back only by its
//   time-out). If the DS has not come to the save program at all by 2^TG (7.2 s), gone ends the load with an error (nds_ss).
//   From its first trap on (took) the program counts for itself, 300 frames, and answers: ended from here, it would leave the
//   DS's lid closed, or load the state after the Pocket was told of an error. gone then comes only at 2^TS (29 s: no more traps)
// The end: the state's last word has been read (a load: the Pocket has asked for the result again), then a bridge read outside
// the state's window has ended (the Pocket reads one word past the end, or not). Never a pause: the Pocket stops for more than
// 1.5 s in a read-out (test41). A Pocket that gives up: another host command, or no read of the state for 2^TS clocks (29 s),
// a load's answer not fetched for 2^TL (1.8 s)
// FIX (core_top_ds LINK_FIX 256, 512, 1024), one bit a part, 0 as before:
//  1  sv_blk, in place of nds_ss's blk: no new save write from the request until the state has been read out (rr: out without its end at
//     another host command). Before, any host command in the middle of a read-out let a save write take nds_save_read's ring under it (the
//     state damaged), and without one after the read-out no save write went out again. rr ends 2^TL clocks (1.8 s) after the last read of a state
//     read to its end: at Sleep the Pocket switches the core off then, and no save write should be under way
//  2  (with 1) a save state first lets the game's save reach the SD card: tmo ends that wait (core_top_ds ss_svw) 2^TG clocks (7.2 s) after
//     the request, and save writes are held from the program on, not from the request. One the Pocket has not taken up by then is withdrawn
//     (sv_off, nds_apf_host): taken up in the middle of the read-out it would restart the ring (nds_ss rerun)
//  SQ (2026-12-24) the wait of 2 for the SD card always ran out where the Pocket serves no save write before the state's answer, and the answer then came
//     too late for it: no state right after a game's save, and after a Sleep the game started over. With SQ the state waits only until the game has not
//     written its save for 64 frames (core_top_ds sv_act), tmo comes at half the time (3.6 s), and no save write starts from the request on
//  4  a save the DS has not answered at 2^TS (29 s), no program at work, ends with an error, as a load does
`default_nettype none
module nds_fetch_hold #(
    parameter bit ON = 1,
    parameter integer FIX = 0,
    parameter integer TS = 31, TL = 27, TG = 29, // (TS > TG > TL)
    parameter bit SQ = 0,                       // (core_top_ds LINK_FIX 8192) a save state waits for the game to end its save, not for the SD card (below)
    parameter integer TKB = 0,                  // (core_top_ds T19) only t's bits from TKB up, counted by tk, one clock every 2^TKB: a time-out comes up to 2^TKB clocks sooner (19: 7 ms). 0: t counts every clock
    parameter [31:0] WIN = 32'h6040_0000        // the state's bridge window (4 MiB)
) (
    input  wire        clk, reset,              // clk_74a
    input  wire        tk,                      // (TKB)
    input  wire        start, load,             // core_bridge_cmd: the Pocket asks (levels until the ack)
    input  wire        busy,                    // nds_ss: asked, not answered yet
    input  wire        prog,                    // nds_ss (a flop of the DS's clock): the program runs or has done a save, until the answer is out
    input  wire        took,                    // nds_ss (a flop of the DS's clock) lid: the program has trapped for this request, no answer yet
    input  wire        rd_run,                  // nds_ss: a save is answered, the read-out begins
    input  wire        other,                   // core_bridge_cmd host_other
    input  wire [11:0] pages,                   // the state's size, 2 KiB pages; still from the answer on
    input  wire        bridge_rd, bridge_wr,
    input  wire [31:0] bridge_addr,
    output wire        hold,
    output wire        sv_blk,                  // no new save write (FIX 1)
    output wire        sv_off,                  // (FIX 2) the save program runs: a save write not taken up is withdrawn
    output reg         tmo = 1'b0,              // the request has waited 2^TG clocks (FIX 2)
    output wire        gone                     // the DS has not taken the load: answer the Pocket with an error (a level until busy falls)
);
    wire prog_s, took_s;
    nds_sync #(.W(2)) s_prog (.clk(clk), .d({took, prog}), .q({took_s, prog_s}));
    reg isl = 1'b0, out = 1'b0, near = 1'b0, busy_d = 1'b0, rdo = 1'b0;
    reg [TS-TKB:0] tc = '0;
    wire [TS:0] t = (TS+1)'(tc) << TKB;
    wire        t1 = TKB == 0 || tk;
    localparam bit RO = FIX & 1, WS = FIX >> 1 & 1, GS = FIX >> 2 & 1;
`ifdef FH_T0_MUT
    wire t0 = 1'b0;                                                                // (mutant: an answer later than 2^TS loses the hold)
`else
    wire t0 = rd_run;
`endif
    reg rr = 1'b0;                                                                 // the state is being read out (a load: its answer not fetched yet)
    wire ld = busy && isl;                                                         // a load asked, not answered
    wire in = bridge_addr[31:22] == WIN[31:22];
`ifdef FH_LAST_MUT
    wire last = bridge_rd && in;                                                   // (mutant: any read of the state)
`else
    // (the page + 1 is pages, without the adder: bit 0 differs, and each bit above differs where the one below went from 1 to 0)
    wire [11:0] pg = {1'b0, bridge_addr[21:11]};
`ifdef FHOLD_PAGE_MUT
    wire last = bridge_rd && in && &bridge_addr[10:2] && (pg ^ pages ^ {pg[10:0], 1'b1}) == 12'd0;       // (mutant: where the one below was 1)
`else
    wire last = bridge_rd && in && &bridge_addr[10:2] && (pg ^ pages ^ {pg[10:0] & ~pages[10:0], 1'b1}) == 12'd0;
`endif
`endif
    wire poll = bridge_wr && bridge_addr[31:24] == 8'hF8 && bridge_addr[15:0] == 16'd0;    // the next host command
`ifdef FH_TMR_MUT
    wire late = 1'b0;                                                              // (mutant: no time-out)
`else
    wire late = isl ? t[TL] : t[TS];
`endif
`ifdef FH_END_MUT
    wire done = near;                                                              // (mutant: at the last word itself)
`else
    wire done = near && rdo && !bridge_rd;                                         // a read outside the window has ended
`endif
    always @(posedge clk) begin
        busy_d <= busy;
        rdo <= bridge_rd && !in;
        if (start || load) isl <= load;
        if (!(RO ? rr : out)) near <= 1'b0; else if (isl ? poll : last) near <= 1'b1;
`ifdef FH_TK_MUT
        tc <= !(out || rr || ld || (WS || GS) && busy) || busy_d && !busy || (out || rr) && bridge_rd && in || FIX != 0 && (start || load || t0) ? '0 : tc + 1'b1;     // (mutant: every clock counts, 2^TKB times too fast)
`else
        tc <= !(out || rr || ld || (WS || GS) && busy) || busy_d && !busy || (out || rr) && bridge_rd && in || FIX != 0 && (start || load || t0) ? '0 : tc + (TS-TKB+1)'(t1);
`endif
        out <= !reset && (rd_run || isl && busy_d && !busy || out && !done && !late && !other && !start && !load);
`ifdef FH_RR_MUT
        rr <= RO && !reset && (rd_run || isl && busy_d && !busy || rr && !(isl ? done : near && t[TL]) && !late && !other && !start && !load);   // (mutant: as out)
`else
        rr <= RO && !reset && (rd_run || isl && busy_d && !busy || rr && !(isl ? done || other : near && t[TL]) && !late && !start && !load);
`endif
`ifdef FH_LIM_MUT
        tmo <= 1'b0;                                                               // (mutant: a game that always writes is waited for)
`else
`ifdef FH_TV_MUT
        tmo <= WS && busy && !isl && t[TS:TG] != '0;                               // (mutant: SQ's limit as long as before)
`else
        tmo <= WS && busy && !isl && t[TS:TG - SQ] != '0;
`endif
`endif
    end
    assign sv_off = WS && busy && !isl && prog_s;
`ifdef FH_GO_MUT
    wire nogo = 1'b0;                                                              // (mutant: a save write starts under an open request)
`else
    wire nogo = SQ;
`endif
    assign sv_blk = RO && (busy && (isl || !WS || nogo || prog_s) || isl && busy_d && !busy || rr);
`ifdef FH_PROG_MUT
    assign hold = ON && (busy && isl || out);                                      // (mutant: a read-ahead under the program)
`elsif FH_LOAD_MUT
    assign hold = ON && (busy && prog_s || out);                                   // (mutant: a read while a load is open)
`elsif FH_ASK_MUT
    assign hold = ON && (busy || out);                                             // (mutant: the game's reads held before the program)
`elsif FH_WAIT_MUT
    assign hold = ON && (busy && (isl || prog_s) || isl && busy_d || out);         // (mutant, as before 2026-12-23: a load holds the block the DS needs to take it)
`elsif FH_AGAIN_MUT
    assign hold = ON && (busy && (isl && t[TG:TL] == '0 || prog_s) || isl && busy_d && !busy || out);   // (mutant: held again from 2^(TG+1) on)
`else
    assign hold = ON && (busy && (isl && t[TS:TL] == '0 || prog_s) || isl && busy_d && !busy || out);
`endif
`ifdef FH_GONE_MUT
    assign gone = 1'b0;                                                            // (mutant: a load the DS never takes stays open)
`elsif FH_TOOK_MUT
    assign gone = ON && ld && t[TG] && !prog_s;                                    // (mutant: under a program that waits for a quiet card)
`elsif FH_GSV_MUT
    assign gone = ON && ld && (t[TG] && !took_s || t[TS]) && !prog_s;              // (mutant: a save waits for ever)
`else
    assign gone = ON && (ld && (t[TG] && !took_s || t[TS]) || GS && busy && !isl && t[TS]) && !prog_s;
`endif
endmodule
`default_nettype wire
