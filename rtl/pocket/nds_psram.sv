// SPDX-License-Identifier: MIT
// DS main RAM on the Pocket's two PSRAM chips (docs/psram-ds.md, room item
// H1): nds_psram_port's clk_sys contract and psx_psram_pair's sequencer in
// one, for what the DS core issues: word writes with byte enables, 16-byte
// reads and 32-byte block reads (two 16-byte reads, or B8: one 8-word burst), die 0. The chips run
// psx_pq_psram (PocketQuake's timing) unchanged, and every pin and every
// s_* output is meant to match nds_psram_port + psx_psram_pair (PAIRED=1,
// LIVE_REQ=1, WRITE_GAP=0) clock for clock (sim/pocket/psram_eq/h1_eq.sh).
// Gone: halfword packets and odd starts, the map check, the fill stream and
// block writes (no DS client issues them: a block request with s_we is a
// sim error).
`default_nettype none
module nds_psram #(parameter real CLOCK_MHZ = 100.541946, parameter integer T_INIT = 16000,
    parameter [15:0] BCR = 16'h641F,
    parameter integer INIT_LFSR = 0,            // 1: the wait T_INIT by a shift register, no adder (the same clocks)
    // 1: a 32-byte block read is one 8-word chip burst (one request, one
    // crossing each way) instead of two 16-byte reads one after the other
    // (docs/psram-ds.md "B8"); 0: as before
    parameter integer B8 = 0,
    // 1: a 32-byte block write (s_n8 with s_we): the 8 words are taken on
    // s_wnext, one a clock, s_ack with the last, then written as 8 chip
    // writes in one request (one crossing) while the client goes on; 0: a
    // block write is an error, as before (docs/psram-ds.md "BW"). With s_w4
    // the block is 4 words (16 bytes at s_addr[20:2]: one 3D store record)
    parameter integer BW = 0,
    // BW: 1 sends the block to the chips with its first word (the toggle, busy) instead of its last: the chips write a
    // word in ~11 clk_mem and the client hands one over every clk_sys, so word k is in bwd long before the chips
    // reach it (the 3D store's records, core_top_ds STORE_BW 4); s_ack still comes with the last word
    parameter integer BW_EARLY = 0,
    // 1 (with B8): a block read's words go out on s_rvalid as they arrive
    // (a word count crosses to clk_sys, Gray-coded through two flops),
    // instead of after the whole burst is in and done_t has crossed
    // (docs/psram-ds.md "STREAM"); 0: as before. Bit 1: a 16-byte read's 4 words too;
    // bits 2, 3, 4: one synchronizer flop, no RD state, no register behind the counters (1 clk_sys, 1 and 1 clk_mem less each)
    parameter integer STREAM = 0,
    // 1: a block read starts at its first word (s_addr[2:0], the ARM9's missed word: nds_fabric A9_CWF), and the
    // chips burst 8 words wrapping at the 32-byte line (BCR wrap on, length 8): critical word first
    parameter integer CWF = 0,
    // B8's two 8x16 burst buffers in M10K (core_top_ds RAM_MOVE 32), read on clk_sys's falling edge: written on
    // clk_mem long before they are read (STREAM: the Gray count crosses after the write; else before done_t flips),
    // so the word is the same as the MLABs' read without a clock; s_rdata takes it at the next rising edge
    parameter integer FE_RD = 0,
    // 1: the sync-burst probe card's controller (core_top_ds PSB, rtl/pocket/nds_psb.sv; docs/results/
    // psram-sbprobe-20261201): a profile load at run time (s_cfg: the BCR to both dies and the burst writes' latency),
    // a block write as one synchronous burst (s_sbw: nds_pq_psram2 SB, the I28 sequence), the die's upper half
    // (s_addr[21]), timeouts on a read's WAIT-gated data phase (the chips' after PSB_TO clk_mem, the sequencer's after
    // PSB_RDTO: the read ends with whatever words are in, flagged), and each request's clk_mem with its answer
    // (s_done, s_mclk, s_to). 0: none of it, the controller as before
    parameter integer PSB = 0,
    parameter integer PSB_WLAT = 6,         // the burst writes' latency after a reset (a profile load sets it)
    parameter integer PSB_TO = 48,
    parameter integer PSB_RDTO = 127,
    // 1: synchronous burst writes in the game (store layout C's SB profile, plan-next §26 option c; qualified on the
    // Pocket by the probe, docs/results/psram-sbprobe-20261201): INIT loads the card's BCR with latency code SBW_LC
    // (SB1), and every block write (BW: the 3D store's 4-/8-word blocks, any client's) goes to the chips as one
    // synchronous burst at write latency SBW_LC + 1 (the Pocket's chips write a clock later than LC: probe v1/v2).
    // Single-word and byte writes stay asynchronous (mixed mode, as the card's sync reads with async writes).
    // No profile loads, timeouts or clk_mem measurement (PSB's). 0: the controller as before
    parameter integer SBW = 0,
    // BWM (SBW without PSB, where swq is the block words' only reader): 1: the words lie in an M10K instead of the bwd MLAB, written on clk_sys and
    // read on clk_mem at sw_kn: its address register takes swq's place, so a word comes out on the same clk_mem as from swq. The memory has another
    // name than bwd on purpose: build_ds.sh gives what leaves bwd two clocks, and here the way from the memory to the chips has one
    parameter integer BWM = 0,
    parameter integer SBW_LC = 6,
    // SBW alone (no PSB): when a burst write goes to the chips. 0: with its last word, as before. 1: with its first. 2: with its request,
    // a clock before that. s_wnext takes a word every clock from the clock after the request on, whoever writes (no client can hold one
    // back), and the chips' first word leaves bwd 8 clk_mem after the start at the earliest, then one a clk_mem against one each 1.5
    // clk_mem going in: the last of 8 words is the tightest (checked below; docs/results/psram-sbe-20261224). A 4-word write holds
    // the port 3 or 4 clk_sys less, an 8-word one 7 or 8
    parameter integer SBW_EARLY = 0,
    // 1 (with B8 and STREAM): a 64-byte read (s_n16 with s_n8, from s_addr[20:4]'s 16 words, never critical word first):
    // one request, two 8-word chip bursts one after the other (the BCR's 8-word wrap stays), so the second has no
    // crossing. Its words reuse the first's buffer: word k + 8 is written well after word k is handed out
    parameter integer B16 = 0) (
    input wire clk_sys, clk_mem, reset_sys, reset_mem,
    output reg initialized = 0,
    // clk_sys: s_req held until s_ack (one pulse); s_req drops the cycle after
    input wire s_req, s_we,
    input wire [23:0] s_addr,               // word address (die 0)
    input wire [31:0] s_wdata,
    input wire [3:0] s_be,
    output reg s_ack = 0,
    output reg s_rvalid = 0,
    output reg [31:0] s_rdata = 0,
    input wire s_n8,                        // a 32-byte block read (nds_fabric MR_BLOCK): 8 words; with s_we a block write (BW)
    input wire s_n16,                       // B16: with s_n8 (s_we low) a 64-byte block read: 16 words
    input wire s_w4,                        // BW: the block write is 4 words (with s_n8 and s_we)
    output wire s_wnext,                    // BW: the block write's word on s_wdata is taken at this edge
    input wire s_cfg,                       // PSB: with s_req (s_n8, s_we low) a profile load: s_wdata[15:0] the BCR,
                                            // [19:16] the burst writes' latency (edges from the address edge)
    input wire s_sbw,                       // PSB: with a block write (s_n8, s_we), one synchronous burst (BCR in sync mode)
    output reg s_done = 0,                  // PSB: a request's answer is in (busy ends; s_mclk and s_to are its)
    output reg [7:0] s_mclk = 0,            // PSB: its clk_mem from the sequencer's IDLE edge that took it to RSP (saturating)
    output reg [1:0] s_to = 0,              // PSB: [0] the read was cut by the sequencer's timeout, [1] a chip's WAIT timed out
    output wire chip_clk_en,
    output wire [21:16] cram0_a, cram1_a,
    inout wire [15:0] cram0_dq, cram1_dq,
    input wire cram0_wait, cram1_wait,
    output wire cram0_adv_n, cram1_adv_n, cram0_cre, cram1_cre,
    output wire cram0_ce0_n, cram0_ce1_n, cram1_ce0_n, cram1_ce1_n,
    output wire cram0_oe_n, cram1_oe_n, cram0_we_n, cram1_we_n,
    output wire cram0_ub_n, cram0_lb_n, cram1_ub_n, cram1_lb_n
);
    // CWF: BCR bit 3 = 0 (the burst wraps), bits 2:0 = 010 (8 words)
    localparam [15:0] BCR_Q = CWF != 0 ? {BCR[15:4], 4'b0010} : BCR;
    // SBP: the synchronous burst write path is there (the probe, PSB, or the game's, SBW); BCR_SBW: the card's BCR with
    // latency code SBW_LC (SB1/LC6: 16'h7412 from 16'h6412)
    localparam bit SBP = PSB != 0 || SBW != 0;
    // ABW: an async block write is possible (no SBW, or the probe's own choice per block): with SBW alone every block
    // write is a sync burst, so the async block loop (WR_WAIT's wi) and BW_EARLY's early start never run
    localparam bit ABW = !(SBW != 0 && PSB == 0);
    localparam integer SBE = SBW != 0 && PSB == 0 && BW != 0 ? SBW_EARLY : 0;
    localparam [15:0] BCR_SBW = {BCR_Q[15:14], 3'(SBW_LC), BCR_Q[10:0]};
    // BW: a block write's words, taken while bw_c, in an MLAB (written on clk_sys, read by the chips at wi without a
    // clock: build_ds.sh's two-edge rule, as b_wdata's), not 256 flops and an 8-way mux. A word write's word goes to
    // bwd[0] too (wi is 0 then): no b_wdata and no 32-bit select in front of the chips
    reg bw_c = 0;
    reg [2:0] bw_k = 0;
    localparam bit BMK = BWM != 0 && BW != 0 && SBP && !ABW;
`ifdef ALTERA_RESERVED_QIS
    localparam bit BWO = !BMK;               // bwd and swq go with BWM (in simulation they stay, to compare)
`else
    localparam bit BWO = 1'b1;
    initial if (BWM != 0 && !BMK) $fatal(1, "nds_psram: BWM needs BW and SBW without PSB");
`endif
    (* ramstyle = "MLAB, no_rw_check" *) reg [31:0] bwd [0:7];
    reg b_n8w = 0;                           // BW: the request is a block write (8 words from bwd)
    reg b_w4 = 0;                            // BW: ... of 4 words (held from the request, read by the mem side)
    wire [2:0] bw_last = {!b_w4, 2'b11};     // the block's last word
    assign s_wnext = BW != 0 && bw_c;

    // ---------------- sys side (nds_psram_port's, reads and word writes) ----------------
    reg req_t = 0, busy = 0;
    reg b_write = 0;
    // The request, formed here at the request edge and held until its answer
    // is in (busy); the mem side reads it two clk_mem edges after it changes
    // (a two-cycle path, build_ds.sh): the word address of the first word,
    // the write's data and byte enables.
    // (PSB: 22 bits, the die's upper half for the probe's own region)
    localparam integer BWW = PSB != 0 ? 22 : 21;
    reg [BWW-1:0] b_word = 0;
    reg [31:0] b_wdata = 0;
    // PSB: the request is a profile load (its value in b_wdata) / a synchronous burst write; the block being gathered is one
    reg b_cfg = 0, b_sbw = 0, b_sbwc = 0;
    // (BW: the request goes to the chips with the block's first word (BW_EARLY) or its last; a burst write with its last)
`ifdef PSRAM_SBWGO_MUT
    wire sbwc = ABW ? b_sbwc : 1'b0;   // (mutant: SBW's block writes taken as async ones, started with the first word)
    wire bw_go = BW_EARLY != 0 && !(SBP && sbwc) ? bw_k == 3'd0 : bw_k == bw_last;
`else
    // (SBW alone: b_sbwc is 1 for every block write, so the request always goes with the last word)
    wire sbwc = ABW ? b_sbwc : 1'b1;
    wire bw_go = SBE == 2 ? 1'b0 : SBE == 1 || BW_EARLY != 0 && ABW && !(SBP && b_sbwc) ? bw_k == 3'd0 : bw_k == bw_last;
`endif
    wire [7:0] m_clk;                        // PSB: mem side (below), final before done_t flips
    wire [1:0] m_to;
    reg [3:0] b_be = 0;
    reg blk = 0, half = 0;                   // a block read, and its second 16 bytes
    reg [3:0] out_n = 0;                     // words left to hand out
    reg [2:0] out_k = 0;
    reg done_t = 0, done_seen = 0;
    wire [255:0] rsp_raw;
    wire [15:0]  g0_q, g1_q;                 // B8: burst word out_k of chip 0 / 1 (MLABs below)                    // the read's 4 (B8 blocks: 8) words (mem side, final before done_t flips)
    reg b_n16 = 0, s_h2 = 0;                 // B16: the request is 16 words; its second 8 are being handed out
    reg b_n8 = 0;                            // B8: the request is a block (8 words; read with b_word)
    // STREAM: the block's words handed out so far (tot, mod 16, also the MLAB
    // index), the mem side's count of block words in (wc_g, Gray) seen here
    // through two flops, and a block being streamed
    reg [3:0] tot = 0;
    reg strm = 0;
    reg [3:0] wc_g = 0;                      // mem side (below)
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *) reg [3:0] wc_s1 = 0, wc_s2 = 0;
    // STREAM bit 2: the count from the first flop. clk_mem and clk_sys are one PLL's (3:2) and the path between them is timed
    // (build_ds.sh), so the second flop only costs a clock
    wire [3:0] wc_x = (STREAM & 4) != 0 ? wc_s1 : wc_s2;
    wire [3:0] wc_b = {wc_x[3], wc_x[3] ^ wc_x[2], wc_x[3] ^ wc_x[2] ^ wc_x[1], wc_x[3] ^ wc_x[2] ^ wc_x[1] ^ wc_x[0]};
    wire st_on = STREAM != 0 && B8 != 0;
    localparam bit S4 = (STREAM & 2) != 0 && B8 != 0;
    reg [2:0] sk = 0;                        // S4: the word of this request handed out next (tot is no multiple of 8 then)
    always @(posedge clk_sys) begin
        s_ack <= 0; s_rvalid <= 0; s_done <= 0;
        if (st_on) begin wc_s1 <= wc_g; wc_s2 <= wc_s1; end
        if (reset_sys) begin busy <= 0; out_n <= 0; done_seen <= done_t; blk <= 0; strm <= 0; tot <= wc_b; end
        else begin
            if (BW != 0 && !busy && !bw_c && s_req && !s_ack && out_n == 0 && !blk && !strm && s_n8 && s_we) begin
                bw_c <= 1; bw_k <= 3'd0; b_word <= {s_addr[BWW-1:3], s_w4 & s_addr[2], 2'b00}; b_w4 <= s_w4;
                if (PSB != 0) b_sbwc <= s_sbw; else if (SBW != 0) b_sbwc <= 1'b1;
                if (SBE == 2) begin        // (as a word write's request, the kind with the toggle)
                    busy <= 1; req_t <= !req_t;
                    b_write <= 1'b1; b_n8 <= 1'b0; b_n8w <= 1'b1; b_be <= 4'hF; b_sbw <= 1'b1;
                end
            end else if (!busy && !bw_c && s_req && !s_ack && out_n == 0 && !blk && !strm && s_n8) begin
                sk <= 3'd0;
                blk <= B8 == 0; half <= 0; b_write <= 1'b0; b_n8 <= B8 != 0; strm <= st_on;
                // (BW: a block write before left b_n8w set: its chip_addr would take wi, not the critical word)
`ifndef PSRAM_BWR_MUT
                b_n8w <= 1'b0;
`endif
                b_word <= B16 != 0 && s_n16 ? {s_addr[BWW-1:4], 4'b0000} : CWF != 0 ? s_addr[BWW-1:0] : {s_addr[BWW-1:3], 3'b000};
                b_n16 <= B16 != 0 && s_n16; s_h2 <= 1'b0;
                busy <= 1; s_ack <= 1; req_t <= !req_t;
                if (PSB != 0) b_cfg <= 1'b0;
                if (SBP) b_sbw <= 1'b0;
            end else if (PSB != 0 && !busy && !bw_c && s_req && !s_ack && out_n == 0 && !blk && !strm && s_cfg) begin
                // PSB: a profile load (one request; its value in b_wdata, read on clk_mem at the IDLE edge that takes it)
                busy <= 1; s_ack <= 1; req_t <= !req_t;
                b_write <= 1'b0; b_n8 <= 1'b0; b_n8w <= 1'b0; b_cfg <= 1'b1; b_sbw <= 1'b0; b_wdata <= s_wdata;
            end else if (!busy && !bw_c && s_req && !s_ack && out_n == 0 && !blk && !strm) begin
                busy <= 1; s_ack <= 1; req_t <= !req_t;
                b_write <= s_we; b_n8 <= 1'b0; b_n8w <= 1'b0;
                strm <= S4 && !s_we; sk <= 3'd0;
                if (s_we) begin if (BW == 0) b_wdata <= s_wdata; b_be <= s_be; end
                b_word <= s_we ? s_addr[BWW-1:0] : {s_addr[BWW-1:2], 2'b00};
                if (PSB != 0) b_cfg <= 1'b0;
                if (SBP) b_sbw <= 1'b0;
            end
            if (bw_c) begin
                bw_k <= bw_k + 1'b1;
                // the request to the chips: with the last word, or (BW_EARLY) with the first; its kind with it
                if (bw_go) begin busy <= 1; req_t <= !req_t; end
`ifdef PSRAM_BWE_MUT
                if (bw_k == bw_last) begin   // deliberate bug (BW_EARLY): the kind only with the last word, after the toggle
`else
                if (bw_go) begin
`endif
                    b_write <= 1'b1; b_n8 <= 1'b0; b_n8w <= 1'b1; b_be <= 4'hF;
                    if (PSB != 0) b_cfg <= 1'b0;
                    if (SBP) b_sbw <= sbwc;
                end
                if (bw_k == bw_last) begin bw_c <= 0; s_ack <= 1; end
            end
            if (busy && done_t != done_seen) begin
                done_seen <= done_t; busy <= 0;
                if (PSB != 0) begin s_done <= 1'b1; s_mclk <= m_clk; s_to <= m_to; end
                if (!b_write && !(st_on && b_n8) && !S4) begin out_n <= b_n8 ? 4'd8 : 4'd4; out_k <= 3'd0; end
            end
            // STREAM: word tot of the block once the mem side's count is past it
            if (strm && tot != wc_b) begin
                s_rvalid <= 1; s_rdata <= {g1_q, g0_q};
                tot <= tot + 4'd1; sk <= sk + 3'd1;
`ifdef PSRAM_S4_MUT
                if (S4 ? sk == 3'd7 : tot[2:0] == 3'd7) begin                    // deliberate bug: a 16-byte read never ends
`else
                if (S4 ? sk == (b_n8 ? 3'd7 : 3'd3) : tot[2:0] == 3'd7) begin
`endif s_h2 <= 1'b1; if (!(B16 != 0 && b_n16 && !s_h2)) strm <= 0; end
            end
            if (out_n != 0) begin
                s_rvalid <= 1; s_rdata <= B8 != 0 ? {g1_q, g0_q} : rsp_raw[out_k*32 +: 32];
                out_k <= out_k + 1'b1; out_n <= out_n - 1'b1;
                // block read: the second 16 bytes once the first are handed out
                if (out_n == 4'd1 && blk) begin
                    if (!half) begin half <= 1; b_word <= b_word + BWW'(4); busy <= 1; req_t <= !req_t; end
                    else blk <= 0;
                end
            end
        end
    end
    // BW: the MLAB's one write port: a block word as it is taken, or a word write's word (at its request, as b_wdata)
    wire bw_ww = BW != 0 && !reset_sys && !busy && !bw_c && s_req && !s_ack && out_n == 0 && !blk && !strm && !s_n8 && s_we;
    always @(posedge clk_sys)
        if (BW != 0 && BWO && !reset_sys && (bw_c || bw_ww)) bwd[bw_c ? bw_k : 3'd0] <= s_wdata;
    // synthesis translate_off
    always @(posedge clk_sys)
        if (BW == 0 && !reset_sys && s_req && s_n8 && s_we)
            $display("nds_psram: ERROR: a block write (no DS client issues them) at %0t", $time);
    // synthesis translate_on

    // ---------------- mem side: the request toggle ----------------
    reg req_valid = 0, req_write = 0, req_n8 = 0, req_n8w = 0, req_w4 = 0;
    reg req_n16 = 0, sec = 0;                // B16: 16 words; the second burst
    reg req_cfg = 0, req_sbw = 0;            // PSB: a profile load; a block write as one synchronous burst
    reg req_seen = 0, m_busy = 0;
    wire req_ready, rsp_valid;
    always @(posedge clk_mem) begin
        if (req_valid && req_ready) req_valid <= 0;
        // req_seen follows req_t while idle (04c4aa6: req_t straight to D)
        if (!m_busy) req_seen <= req_t;
        if (!m_busy && req_t != req_seen) begin
            m_busy <= 1; req_valid <= 1;
            req_write <= b_write; req_n8 <= B8 != 0 && b_n8; req_n8w <= BW != 0 && b_n8w; req_w4 <= BW != 0 && b_w4;
            req_n16 <= B16 != 0 && b_n8 && b_n16;
            if (PSB != 0) req_cfg <= b_cfg;
            if (SBP) req_sbw <= b_sbw;
        end
        if (m_busy && rsp_valid) begin
            m_busy <= 0; done_t <= !done_t;
        end
    end

    // ---------------- the two chip controllers, in lockstep ----------------
    reg bank = 0, write_en = 0, burst_en = 0, config_en = 0;
    reg [2:0] wi = 0;                        // BW: the block write's word
    // PSB: the profile (the BCR both dies get at INIT and at a profile load; the burst writes' latency), a burst write's
    // start (sw_en) and the word the chips load next (sw_kn), bwd's word sw_kn registered (swq: psx_pq_psram SYNC_WR's
    // #2073 form, off the cram_data mux path), a chip's WAIT timeout
    reg [15:0] bcr_rt = BCR_Q;
    reg [3:0] wlat_rt = 4'(PSB_WLAT);
    reg sw_en = 0;
    wire [2:0] sw_kn;
    wire c_to;
    reg [31:0] swq = 0;
    // The chips read the held request directly (b_word, b_wdata, b_be: their two-clk_mem-edge paths, build_ds.sh; no
    // copies here). The address pins follow b_word while the chips aren't selected.
    // (a 4-word block: b_word[2] keeps its half of the 32-byte line, wi counts 0-3)
    // (PSB: A[21] from the request, the probe's region; a burst write starts at its block's first word, wi 0)
    wire [21:0] chip_addr = {PSB != 0 ? b_word[BWW-1] : 1'b0, b_word[20:4], b_word[3] | (B16 != 0 && sec), ABW && req_n8w ? {wi[2] | b_word[2], wi[1:0]} : b_word[2:0]};
`ifdef PSRAM_BWW_MUT
    wire [15:0] wdata0 = BW != 0 ? bwd[wi ^ 3'(!req_n8w)][15:0] : b_wdata[15:0], wdata1 = BW != 0 ? bwd[wi ^ 3'(!req_n8w)][31:16] : b_wdata[31:16];   // deliberate bug: a word write's word from bwd[1]
`else
`ifdef PSRAM_SWQ_MUT
    wire [31:0] bwq = bwd[SBP && req_sbw ? sw_kn - 3'd1 : wi];   // deliberate bug: a burst write's words a word late
`else
    // (SBW alone, !ABW: wi stays 0 and sw_kn is 0 outside a burst, so a word write's word bwd[0] is bwd[sw_kn] too)
    wire [31:0] bwq = bwd[SBP && (!ABW || req_sbw) ? sw_kn : wi];   // (the word read whole, then split: Quartus Standard's analysis crashed on a part select of the array element)
`endif
    always @(posedge clk_mem) if (SBP && BWO) swq <= bwq;
    wire [31:0] swm;                         // BWM: the same word, out of the block
    generate if (BMK) begin : g_bmk
        (* ramstyle = "M10K, no_rw_check" *) reg [31:0] wbuf [0:7];
        reg [31:0] wb_q;
`ifdef PSRAM_BWM_WA_MUT
        always @(posedge clk_sys) if (!reset_sys && (bw_c || bw_ww)) wbuf[bw_c ? bw_k : 3'd1] <= s_wdata;     // (mutant: a word write's word into word 1)
`else
        always @(posedge clk_sys) if (!reset_sys && (bw_c || bw_ww)) wbuf[bw_c ? bw_k : 3'd0] <= s_wdata;
`endif
`ifdef PSRAM_BWM_KN_MUT
        reg [2:0] kn_d; always @(posedge clk_mem) begin kn_d <= sw_kn; wb_q <= wbuf[kn_d]; end                // (mutant: a clk_mem late)
`else
        always @(posedge clk_mem) wb_q <= wbuf[sw_kn];
`endif
        assign swm = wb_q;
`ifndef ALTERA_RESERVED_QIS
        // synthesis translate_off
        always @(posedge clk_mem) if (!reset_mem && wb_q !== swq) $display("nds_psram: ERROR: BWM: the block gives %h, the MLAB %h at %0t", wb_q, swq, $time);
        // synthesis translate_on
`endif
    end else begin : g_bmk0
        assign swm = swq;
    end endgenerate
    // SBW alone: a word write's data from swq too (bwd[0], held since the request was taken, a clk_mem behind; the chips
    // take it at STATE_WRITE_DATA_START, three or more clk_mem after the write starts; aa-grind 2026-12-19)
`ifdef PSRAM_WWQ_MUT
    wire wsq = SBP && req_sbw;                                 // (mutant label only: the old select)
    wire [15:0] wdata0 = wsq ? swq[15:0] : BW != 0 ? bwd[1][15:0] : b_wdata[15:0];     // (mutant: a word write's word from bwd[1])
    wire [15:0] wdata1 = wsq ? swq[31:16] : BW != 0 ? bwd[1][31:16] : b_wdata[31:16];
`else
    wire [15:0] wdata0 = SBP && (!ABW || req_sbw) ? swm[15:0] : BW != 0 ? bwq[15:0] : b_wdata[15:0];
    wire [15:0] wdata1 = SBP && (!ABW || req_sbw) ? swm[31:16] : BW != 0 ? bwq[31:16] : b_wdata[31:16];
`endif
`endif
    wire [1:0] avail, cbusy;
    wire [15:0] rdata0, rdata1;
    // (one sequencer for both chips, nds_pq_psram2 below: psx_pq_psram's pins on each, clock for clock)
    wire [1:0] c_adv, c_cre, c_ce0, c_ce1, c_oe, c_we, c_ub, c_lb;
    // (the pins' input capture registers keep psx_pq_psram's names, psram|chipN|cram_dq_r and cram_wait_r: the SDC's
    // multicycle from the chip clock, build_ds.sh)
    wire [15:0] dq_r0, dq_r1;
    wire [1:0] wait_r;
    nds_pq_cap chip0 (.clk(clk_mem), .dq(cram0_dq), .wt(cram0_wait), .cram_dq_r(dq_r0), .cram_wait_r(wait_r[0]));
    nds_pq_cap chip1 (.clk(clk_mem), .dq(cram1_dq), .wt(cram1_wait), .cram_dq_r(dq_r1), .cram_wait_r(wait_r[1]));
    nds_pq_psram2 #(.CLOCK_SPEED(CLOCK_MHZ), .EARLY(B8 != 0), .SB(SBP ? 1 : 0), .TO(PSB != 0 ? PSB_TO : 0)) chips (.dq_r0(dq_r0), .dq_r1(dq_r1), .wait_r(wait_r),
        .clk(clk_mem), .bank_sel(bank), .addr(chip_addr),
        .write_en(write_en), .data_in0(wdata0), .data_in1(wdata1), .be(b_be),
        .sync_burst_en(burst_en), .sync_burst_len(req_n8 || (SBP && req_sbw && !req_w4) ? 3'd7 : 3'd3),
        .sync_write_en(sw_en), .wlat(PSB != 0 ? wlat_rt : 4'(SBW_LC + 1)), .sw_kn(sw_kn), .to_hit(c_to), .abort(SBP && reset_mem),
        .config_en(config_en), .config_data(PSB != 0 ? bcr_rt : SBW != 0 ? BCR_SBW : BCR_Q),
        .read_avail(avail), .data_out0(rdata0), .data_out1(rdata1), .busy(cbusy),
        .cram0_a(cram0_a), .cram1_a(cram1_a), .cram0_dq(cram0_dq), .cram1_dq(cram1_dq),
        .cram_adv_n(c_adv), .cram_cre(c_cre), .cram_ce0_n(c_ce0), .cram_ce1_n(c_ce1), .cram_oe_n(c_oe), .cram_we_n(c_we),
        .cram_ub_n(c_ub), .cram_lb_n(c_lb));
    assign {cram1_adv_n, cram0_adv_n} = c_adv; assign {cram1_cre, cram0_cre} = c_cre;
    assign {cram1_ce0_n, cram0_ce0_n} = c_ce0; assign {cram1_ce1_n, cram0_ce1_n} = c_ce1;
    assign {cram1_oe_n, cram0_oe_n} = c_oe; assign {cram1_we_n, cram0_we_n} = c_we;
    assign {cram1_ub_n, cram0_ub_n} = c_ub; assign {cram1_lb_n, cram0_lb_n} = c_lb;

    // ---------------- sequencer (psx_psram_pair's states, DS packets only) ----------------
    localparam [3:0] INIT = 0, CFG0 = 1, CFG_WAIT = 2, IDLE = 3, WR = 4, WR_WAIT = 5, RD = 6, RD_DATA = 7, RSP = 8, SETTLE = 9,
                     SWR = 10, SW_RUN = 11;   // PSB: a synchronous burst write
    reg [3:0] state = INIT, after = INIT;
    // PSB: a profile load in progress (the configuration ends in RSP, not IDLE), the request's clk_mem and timeouts
    // (final before done_t flips, held until the next request: the sys side copies them when it sees the flip), the
    // read's clocks in RD_DATA
    reg m_cfgrt = 0;
    reg [7:0] m_clk_r = 0;
    reg [1:0] m_to_r = 0;
    reg [6:0] rd_cnt = 0;
    assign m_clk = m_clk_r; assign m_to = m_to_r;
    // the wait after reset, T_INIT clocks. INIT_LFSR (T_INIT at most 16382): a 14-bit shift register instead of a counter,
    // from 0 to the state T_INIT steps on (x^14 + x^13 + x^12 + x^2 + 1, the feedback inverted: all 16383 states but 3FFFh)
    reg [15:0] timer = 0;
    function automatic [13:0] li_step(input [13:0] x); li_step = {x[12:0], ~(x[13] ^ x[12] ^ x[11] ^ x[1])}; endfunction
    function automatic [13:0] li_at(input integer n);            // (two loops: Quartus ends one at 5000 rounds)
        li_at = 14'd0;
        for (int i = 0; i < n / 128; i++) for (int j = 0; j < 128; j++) li_at = li_step(li_at);
        for (int j = 0; j < n % 128; j++) li_at = li_step(li_at);
    endfunction
`ifdef PSR_LFSR_MUT
    localparam [13:0] LI_END = li_at(T_INIT - 1);                 // (mutant: a clock early)
`else
    localparam [13:0] LI_END = li_at(T_INIT);
`endif
`ifndef ALTERA_RESERVED_QIS
    integer c_ti = 0;                            // simulation: the wait as the binary count makes it (INIT_LFSR on or off)
    always @(posedge clk_mem) begin
        c_ti <= reset_mem ? 0 : c_ti + 1;
        if (!reset_mem && c_ti <= T_INIT && (state == INIT && (INIT_LFSR != 0 ? timer[13:0] == LI_END : timer == T_INIT[15:0])) !== (c_ti == T_INIT))
            $error("nds_psram: the wait after reset at clock %0d of %0d: shift register %h, end %h", c_ti, T_INIT, timer[13:0], LI_END);
    end
`endif
    reg [15:0] got0 [0:B8 ? 7 : 3], got1 [0:B8 ? 7 : 3];
    reg [3:0] n0 = 0, n1 = 0;
    reg [3:0] filled = 0;
    // words with both halves present (registered, one cycle behind the counters)
    // (STREAM bit 4: not registered: n0 and n1 step with the MLAB writes, and the count crosses a clock later still)
    reg [3:0] have_r = 0;
    wire [3:0] n_min = n0 < n1 ? n0 : n1;
    wire [3:0] have = (STREAM & 16) != 0 ? n_min : have_r;
    always @(posedge clk_mem) have_r <= state != RD_DATA ? 4'd0 : n_min;
    // STREAM: block words with both halves written (have, one behind the MLAB writes), counted mod 16 in Gray
    reg [3:0] wc = 0;
    always @(posedge clk_mem)
        if (STREAM != 0 && B8 != 0 && (req_n8 || S4) && state == RD_DATA && filled < have) begin
            wc <= wc + 4'd1; wc_g <= (wc + 4'd1) ^ ((wc + 4'd1) >> 1);
        end
    // B8: the burst words in MLABs (written on clk_mem as they arrive, read
    // by clk_sys at out_k without a clock: final before done_t flips, held
    // until the next read), not 256 flops and an 8-way read mux
    generate if (B8 != 0) begin : g_raw8
        wire [2:0] g_ra = strm ? (S4 ? sk : tot[2:0]) : out_k;
        if (FE_RD != 0) begin : g_fe
            (* ramstyle = "M10K, no_rw_check" *) reg [15:0] m0 [0:7];
            (* ramstyle = "M10K, no_rw_check" *) reg [15:0] m1 [0:7];
            reg [15:0] q0, q1;
            always @(posedge clk_mem) begin
                if (state == RD_DATA && avail[0]) m0[n0[2:0]] <= rdata0;
                if (state == RD_DATA && avail[1]) m1[n1[2:0]] <= rdata1;
            end
            always @(negedge clk_sys) begin q0 <= m0[g_ra]; q1 <= m1[g_ra]; end
`ifdef PSRAM_FE_MUT
            assign g0_q = q1; assign g1_q = q0;   // deliberate bug: the chips' halves swapped
`else
            assign g0_q = q0; assign g1_q = q1;
`endif
        end else begin : g_ml
            (* ramstyle = "MLAB, no_rw_check" *) reg [15:0] m0 [0:7];
            (* ramstyle = "MLAB, no_rw_check" *) reg [15:0] m1 [0:7];
            always @(posedge clk_mem) begin
                if (state == RD_DATA && avail[0]) m0[n0[2:0]] <= rdata0;
                if (state == RD_DATA && avail[1]) m1[n1[2:0]] <= rdata1;
            end
            assign g0_q = m0[g_ra];
            assign g1_q = m1[g_ra];
        end
        assign rsp_raw = 256'd0;
    end else begin : g_raw4
        assign g0_q = 16'd0; assign g1_q = 16'd0;
        assign rsp_raw = {128'd0, got1[3], got0[3], got1[2], got0[2], got1[1], got0[1], got1[0], got0[0]};
    end endgenerate
    assign req_ready = !reset_mem && state == IDLE;
    assign rsp_valid = !reset_mem && state == RSP;
    assign chip_clk_en = state == RD_DATA || (SBP && state == SW_RUN);
    // a read is 4 words, a write 1 (the pair's words = (halfwords + 1) / 2)
    wire [3:0] words = req_write ? 4'd1 : req_n8 ? 4'd8 : 4'd4;

    always @(posedge clk_mem) begin
        write_en <= 0; burst_en <= 0; config_en <= 0;
        if (SBP) sw_en <= 0;
        if (PSB != 0) begin
            if (state == IDLE && req_valid) begin m_clk_r <= 8'd0; m_to_r <= 2'd0; end
            else if (state != IDLE && state != RSP && m_clk_r != 8'hFF) m_clk_r <= m_clk_r + 8'd1;
            rd_cnt <= state == RD_DATA && rd_cnt != 7'h7F ? rd_cnt + 7'd1 : state == RD_DATA ? rd_cnt : 7'd0;
            if (reset_mem) begin bcr_rt <= BCR_Q; wlat_rt <= 4'(PSB_WLAT); m_cfgrt <= 1'b0; end
        end
        if (reset_mem) begin
            state <= INIT; timer <= 0; initialized <= 0; n0 <= 0; n1 <= 0; filled <= 0;
        end else case (state)
            INIT: begin
                timer <= INIT_LFSR != 0 ? {2'b00, li_step(timer[13:0])} : timer + 1'b1;
                if (INIT_LFSR != 0 ? timer[13:0] == LI_END : timer == T_INIT[15:0]) begin bank <= 0; state <= CFG0; end
            end
            CFG0: begin config_en <= 1; after <= bank ? (PSB != 0 && m_cfgrt ? RSP : IDLE) : CFG0; state <= SETTLE; end
            SETTLE: state <= CFG_WAIT;
            CFG_WAIT: if (cbusy == 2'b00) begin
                if (after == IDLE) begin initialized <= 1; state <= IDLE; end
                else if (PSB != 0 && after == RSP) state <= RSP;
                else begin bank <= 1; state <= CFG0; end
            end
            IDLE: if (req_valid) begin
                bank <= 1'b0; sec <= 1'b0;
                n0 <= 0; n1 <= 0; filled <= 0; wi <= 3'd0;
                if (PSB != 0 && req_cfg) begin
                    // PSB: a profile load, both dies as at INIT (b_wdata: held, the two-edge rule as WR's)
                    m_cfgrt <= 1'b1; bcr_rt <= b_wdata[15:0]; wlat_rt <= b_wdata[19:16]; state <= CFG0;
                end
                // STREAM bit 3: a read starts its burst here (b_word has stood for two clk_mem when the chips take it, a clock on)
                else if ((STREAM & 8) != 0 && !req_write) begin burst_en <= 1; state <= RD_DATA; end
                else state <= req_write ? (SBP && req_sbw ? SWR : WR) : RD;
            end
            // PSB: the burst write runs with the chip clock on (chip_clk_en), then answers
            SWR: if (SBP) begin sw_en <= 1; state <= SW_RUN; end else state <= INIT;
            SW_RUN: if (SBP) begin if (!sw_en && cbusy == 2'b00) state <= RSP; end else state <= INIT;
            // chip_addr moves in WR/RD, as the pair's: the chips' A pins follow it while idle
            WR: begin
                // (BW: a block write's word wi of bwd, all bytes)
                write_en <= 1; state <= WR_WAIT;
            end
            WR_WAIT: if (!write_en && cbusy == 2'b00) begin
                if (ABW && req_n8w && wi != {!req_w4, 2'b11}) begin wi <= wi + 3'd1; state <= WR; end
                else state <= RSP;
            end
            RD: begin burst_en <= 1; state <= RD_DATA; end
            RD_DATA: begin
                if (avail[0]) begin if (B8 == 0) got0[n0[1:0]] <= rdata0; n0 <= n0 + 1'b1; end
                if (avail[1]) begin if (B8 == 0) got1[n1[1:0]] <= rdata1; n1 <= n1 + 1'b1; end
                if (filled < have) filled <= filled + 1'b1;
                else if (filled == words) begin
                    // B16: the second 8 words, from the next line
                    if (B16 != 0 && req_n16 && !sec) begin sec <= 1'b1; n0 <= 0; n1 <= 0; filled <= 0; state <= RD; end
                    else state <= RSP;
                end
                // PSB: a read still short of its words after PSB_RDTO clocks (a chip's WAIT timeout ended its burst, or
                // none came) ends with the words it has (the rest are stale; STREAM's count still reaches the block's
                // end, so the sys side hands out every word), flagged
`ifdef PSRAM_RDTO_MUT
                if (PSB != 0 && rd_cnt == 7'(PSB_RDTO) && 1'b0) begin   // deliberate bug: no sequencer timeout
`else
                if (PSB != 0 && rd_cnt == 7'(PSB_RDTO)) begin
`endif
                    n0 <= words; n1 <= words; m_to_r <= {c_to, 1'b1};
                end
            end
            RSP: begin state <= IDLE; if (PSB != 0) m_cfgrt <= 1'b0; end
            default: state <= INIT;
        endcase
    end
    // synthesis translate_off
    // B16: a word of the second burst never lands on one of the first not handed out yet (tot: words handed out)
    reg [4:0] bk_r = 0;
    always @(posedge clk_mem) if (B16 != 0) begin
        if (sec && state == RD_DATA && avail != 2'b00 && strm && 5'(n0 > n1 ? n0 : n1) >= bk_r)
            $display("nds_psram: ERROR: a 64-byte read's word %0d lands before word %0d is handed out at %0t", 8 + n0, bk_r, $time);
    end
    always @(posedge clk_sys) if (!strm) bk_r <= 5'd0; else if (tot != wc_b) bk_r <= bk_r + 5'd1;
    // synthesis translate_on
    // synthesis translate_off
    // BW_EARLY: the chips never take a block word before the client has handed it over (bw_k counts them in)
    // synthesis translate_off
    always @(posedge clk_mem)
        if (BW != 0 && !reset_mem && bw_c && req_n8w && state == WR && wi >= bw_k)
            $display("nds_psram: ERROR: the block write's word %0d goes to the chips before it is taken at %0t", wi, $time);
    // synthesis translate_on
    // synthesis translate_on
`ifndef ALTERA_RESERVED_QIS
    // synthesis translate_off
    // SBW: a burst write's word is in bwd two clk_mem edges or more before swq takes it (build_ds.sh's two-edge rule on bwd), and it is this
    // block's. sb_t: when each word went in; swq's word (sb_k) and when it was taken (sb_c); the chips load it at the next edge with sws
    realtime sb_t [0:7];
    reg [7:0] sb_v = 0;
    reg [2:0] sb_k = 0;
    realtime sb_c = 0, sb_p = 0;
    real sb_min = 1000;                      // the least time in the buffer so far, in clk_mem
    integer sb_n = 0;
    always @(posedge clk_sys) if (BW != 0 && !reset_sys) begin
        if (bw_c) begin sb_t[bw_k] = $realtime; sb_v[bw_k] = 1'b1; end
        else if (!bw_c && !busy && s_req && !s_ack && s_n8 && s_we) sb_v = 8'd0;
    end
    always @(posedge clk_mem) if (SBP && !reset_mem) begin
        if (chips.sws) begin
            sb_n = sb_n + 1;
            if (sb_v[sb_k] && (sb_c - sb_t[sb_k]) / sb_p < sb_min) sb_min = (sb_c - sb_t[sb_k]) / sb_p;
            if (!sb_v[sb_k] || (sb_c - sb_t[sb_k]) < 1.45 * sb_p)
                $display("nds_psram: ERROR: a burst write's word %0d is taken %0.2f clk_mem after it went in (there: %b) at %0t", sb_k, (sb_c - sb_t[sb_k]) / sb_p, sb_v[sb_k], $time);
        end
        sb_k = sw_kn; sb_p = $realtime - sb_c; sb_c = $realtime;
    end
    // synthesis translate_on
`endif
endmodule

// Both chips' psx_pq_psram with one sequencer (docs/psram-ds.md, docs/space-io.md). The two controllers ran in
// lockstep but for a write's chips (a write to one chip leaves the other idle: on) and each chip's sync burst data
// phase, which follows its own WAIT (dp: data, en: the end state, bc: the halfwords left). The state counter, its
// decode and the latency count are shared; each chip's pins come from its view of the state (st), with
// psx_pq_psram's assignments in its order, so every pin is as before, clock for clock. Only what nds_psram uses:
// no async reads, LATCH_DATA 0, no debug counters.
module nds_pq_psram2 #(parameter CLOCK_SPEED = 48.0, parameter SYNC_LATENCY = 4, parameter EARLY = 0,
    // 1 (nds_psram PSB, the sync-burst probe card; docs/results/psram-sbprobe-20261201): synchronous burst writes
    // (sync_write_en, states 40-44: psx_pq_psram SYNC_WR's sequence from claude/store-burst, I28), their latency from
    // wlat at run time, and a timeout on a read burst's WAIT-gated data phase (TO clocks: the chips still in it end
    // their burst, to_hit is set until the next burst). 0: none of it, the module as before
    parameter integer SB = 0, parameter integer TO = 48) (
    input wire clk,
    input wire bank_sel,
    input wire [21:0] addr,
    input wire write_en,
    input wire [15:0] data_in0, data_in1,
    input wire [3:0] be,                    // {chip 1 high, low, chip 0 high, low}: a chip writes with either set
    input wire sync_burst_en,
    input wire [2:0] sync_burst_len,        // halfwords - 1: nds_psram's bursts are 4 or 8 halfwords (3 or 7)
    input wire sync_write_en,               // SB: a synchronous burst write of sync_burst_len + 1 words (both chips)
    input wire [3:0] wlat,                  // SB: edges from the address edge to the first word (the BCR's latency code)
    output wire [2:0] sw_kn,                // SB: the burst word data_in0/1 must hold after this edge (words loaded so far)
    output reg to_hit = 0,                  // SB: a read burst's data phase timed out (until the next burst starts)
    input wire abort,                       // SB: back to idle now (nds_psram's reset: the recovery returns every state to idle)
    input wire config_en,
    input wire [15:0] config_data,
    output wire [1:0] read_avail,
    output wire [15:0] data_out0, data_out1,
    output wire [1:0] busy,
    output wire [21:16] cram0_a, cram1_a,
    inout wire [15:0] cram0_dq, cram1_dq,
    input wire [15:0] dq_r0, dq_r1,         // the pins' capture registers (nds_pq_cap): DQ and WAIT a clock late
    input wire [1:0] wait_r,
    output wire [1:0] cram_adv_n, cram_cre, cram_ce0_n, cram_ce1_n, cram_oe_n, cram_we_n, cram_ub_n, cram_lb_n
);
    // psx_pq_psram's cycle counts (its CEIL: the integer conversion rounds, so an exact multiple gets one more)
    // (psx_pq_psram's form: Quartus takes no real-typed function argument, so the conversion is the call's)
    localparam PERIOD = 1000.0 / CLOCK_SPEED;
    function automatic integer pq_rtoi(input integer x);
        pq_rtoi = x;
    endfunction
`define PQ_CEIL(x) ((pq_rtoi(x) > (x)) ? pq_rtoi(x) : pq_rtoi(x) + 1)
    function automatic integer pq_max(input integer a, input integer b);
        pq_max = a > b ? a : b;
    endfunction
    localparam integer ADV_CYCLE_COUNT = pq_max(pq_max(`PQ_CEIL(5 / PERIOD), `PQ_CEIL((5 + 2) / PERIOD)), `PQ_CEIL(7 / PERIOD));
    localparam integer ADDR_HOLD_AFTER_ADV_CYCLE_COUNT = `PQ_CEIL(2 / PERIOD);
    localparam integer DATA_AFTER_ADDR_UNLATCH_CYCLE_COUNT = `PQ_CEIL(8 / PERIOD);
    localparam integer TOTAL_WRITE_CYCLE_COUNT = `PQ_CEIL(70 / PERIOD);
    localparam [7:0] STATE_NONE = 0;
    localparam [7:0] WRITE_INITIAL_COUNT = 1;
    localparam [7:0] STATE_WRITE_ADV_END = WRITE_INITIAL_COUNT - 1 + ADV_CYCLE_COUNT;
    localparam [7:0] STATE_WRITE_ADDR_LATCH_END = STATE_WRITE_ADV_END + ADDR_HOLD_AFTER_ADV_CYCLE_COUNT;
    localparam [7:0] STATE_WRITE_DATA_START = STATE_WRITE_ADDR_LATCH_END + DATA_AFTER_ADDR_UNLATCH_CYCLE_COUNT;
    localparam [7:0] STATE_WRITE_DATA_END = WRITE_INITIAL_COUNT + TOTAL_WRITE_CYCLE_COUNT;
    localparam [7:0] STATE_CONFIG_CRE_WAIT = 48, STATE_CONFIG_CRE_SETUP = 49, STATE_CONFIG_START = 50;
    localparam [7:0] STATE_CONFIG_ADV_END = STATE_CONFIG_START + ADV_CYCLE_COUNT - 1;
    localparam [7:0] STATE_CONFIG_HOLD_END = STATE_CONFIG_START + TOTAL_WRITE_CYCLE_COUNT;
    localparam [7:0] STATE_SYNC_CE_SETUP = 59, STATE_SYNC_SETUP = 60, STATE_SYNC_WAIT = 61, STATE_SYNC_DATA = 62, STATE_SYNC_END = 63;
    // SB: the burst write (psx_pq_psram SYNC_WR's 64-68, here below 64: the state is 6 bits): CE# low with the address
    // on A/DQ (from NONE), then ADV# and WE# low for the address edge (SW_CE), high again (SW_ADV), the latency
    // (SW_LAT), one word a clock (SW_DATA), CE# high before the edge after the last word (SW_END)
    localparam [7:0] STATE_SW_CE = 40, STATE_SW_ADV = 41, STATE_SW_LAT = 42, STATE_SW_DATA = 43, STATE_SW_END = 44;
    wire sw_go = SB != 0 && sync_write_en;  // (SB = 0: constant 0, every SB term below folds away)

    wire [1:0] we_c = {be[3:2] != 2'd0, be[1:0] != 2'd0};

    // A chip's view of the shared state: its own data phase in the burst's (data, then STATE_SYNC_END, then idle),
    // idle through a write it has no part in (the write states are 1-19: psx_pq_psram's async reads, never used
    // here, start at 20). The shared state never holds STATE_SYNC_END.

    // ---------------- the shared sequencer
    // the state in 6 bits: every state is below 64 (the sync burst's 59-62 are the last; STATE_SYNC_END is never held,
    // and a clock fast enough to push the configuration's states up to the burst's would overlap them anyway); state
    // is its view at psx_pq_psram's width, for sn and the decodes
    reg [5:0] sq = 6'd0;
    wire [7:0] state = {2'b00, sq};
    reg [7:0] sn;
    // the sync latency count, SYNC_LATENCY down to 0: $clog2(SYNC_LATENCY + 1) bits (3 for 4); latency_counter is
    // its view at psx_pq_psram's width
    localparam integer LW = $clog2(SYNC_LATENCY + 1);
    reg [LW-1:0] lq;
    wire [5:0] latency_counter = 6'(lq);
    reg [1:0] dp = 2'b00, en = 2'b00, on = 2'b00;
    reg [1:0] dp_n, en_n, on_n;
    // each chip's halfwords left: at most 7 (sync_burst_len), so 3 bits; bc0/bc1 are their views at psx_pq_psram's width
    reg [2:0] bq0, bq1;
    wire [5:0] bc0 = {3'd0, bq0}, bc1 = {3'd0, bq1};
    reg [1:0] wait_r2 = 2'b00;
    always @(posedge clk) wait_r2 <= wait_r;
    // SB: the write's latency count (lw: wlat - 3 down to 0, as psx_pq_psram's latency_counter in SW_LAT), its words
    // left (wbq), the read data phase's clocks (tq, for the timeout), the burst word count (swk) and its load flag
    // (sws: the next state is SW_DATA, as psx_pq_psram's st_swd)
    reg [3:0] lw = 4'd0;
    reg [2:0] wbq = 3'd0, swk = 3'd0;
    reg [5:0] tq = 6'd0;
    reg sws = 1'b0;
    assign sw_kn = SB != 0 ? swk + {2'b00, sws} : 3'd0;
    // the next state (combinational: the chips' cram_data flags take it, as psx_pq_psram's take its sn)
    always @* begin
        sn = state; dp_n = dp; en_n = en; on_n = on;
        if (state != STATE_NONE) sn = state + 8'd1;
        case (state)
            STATE_NONE:
                if (write_en && we_c != 2'b00) begin sn = WRITE_INITIAL_COUNT; on_n = we_c; end
                else if (config_en) sn = STATE_CONFIG_CRE_WAIT;
                else if (sw_go) sn = STATE_SW_CE;
                else if (sync_burst_en) sn = STATE_SYNC_CE_SETUP;
            // SB: SW_CE and SW_ADV count on; SW_LAT holds until the latency is out, SW_DATA until the last word
            STATE_SW_LAT: if (SB != 0) sn = lw == 4'd0 ? STATE_SW_DATA : STATE_SW_LAT;
            STATE_SW_DATA: if (SB != 0) sn = wbq == 3'd0 ? STATE_SW_END : STATE_SW_DATA;
            STATE_SW_END: if (SB != 0) sn = STATE_NONE;
            STATE_WRITE_DATA_END: sn = STATE_NONE;
            STATE_CONFIG_HOLD_END: sn = STATE_NONE;
            STATE_SYNC_CE_SETUP: sn = STATE_SYNC_SETUP;
            STATE_SYNC_SETUP: sn = STATE_SYNC_WAIT;
            STATE_SYNC_WAIT:
                if (latency_counter == 6'd0) begin sn = STATE_SYNC_DATA; dp_n = 2'b11; en_n = 2'b00; end
                else sn = STATE_SYNC_WAIT;
            STATE_SYNC_DATA: begin
                en_n = 2'b00;
                if (dp[0] && !wait_r2[0] && bc0 == 6'd0) begin dp_n[0] = 1'b0; en_n[0] = 1'b1; end
                if (dp[1] && !wait_r2[1] && bc1 == 6'd0) begin dp_n[1] = 1'b0; en_n[1] = 1'b1; end
                // SB: WAIT held TO clocks: the chips still in their data phase end it now (CE# high a clock later)
`ifdef PQ_TO_MUT
                if (SB != 0 && TO != 0 && tq == 6'(TO) && 1'b0) begin dp_n = 2'b00; en_n = dp; end   // deliberate bug: no timeout
`else
                if (SB != 0 && TO != 0 && tq == 6'(TO)) begin dp_n = 2'b00; en_n = dp; end
`endif
                sn = (dp_n != 2'b00 || en_n != 2'b00) ? STATE_SYNC_DATA : STATE_NONE;
            end
            default: ;
        endcase
    end
    always @(posedge clk) begin
`ifdef PQ_ST_MUT
        sq <= sn[5:0] ^ {5'd0, sn == 8'd5};                   // deliberate bug: write state 5 skipped to 4
`else
        sq <= sn[5:0];
`endif
        dp <= dp_n; en <= en_n; on <= on_n;
        if (SB != 0 && abort) begin sq <= 6'd0; dp <= 2'b00; en <= 2'b00; on <= 2'b00; end
        if (SB != 0) begin
            tq <= TO != 0 && state == STATE_SYNC_DATA ? tq + 6'd1 : 6'd0;   // (TO 0: no timeout, nds_psram SBW)
`ifdef PQ_TO_MUT
            if (TO != 0 && state == STATE_SYNC_DATA && tq == 6'(TO) && 1'b0) to_hit <= 1'b1;   // (the mutant above: no chip timeout at all)
`else
            if (TO != 0 && state == STATE_SYNC_DATA && tq == 6'(TO)) to_hit <= 1'b1;
`endif
            else if (state == STATE_NONE && !(write_en && we_c != 2'b00) && !config_en && !sw_go && sync_burst_en) to_hit <= 1'b0;
            if (state == STATE_NONE && !(write_en && we_c != 2'b00) && !config_en && sw_go) wbq <= sync_burst_len;
            if (state == STATE_SW_ADV) lw <= wlat - 4'd3;            // (wlat >= 3) SW_LAT then runs wlat - 2 clocks
            if (state == STATE_SW_LAT && lw != 4'd0) lw <= lw - 4'd1;
            if (state == STATE_SW_DATA && wbq != 3'd0) wbq <= wbq - 3'd1;
            sws <= sn == STATE_SW_DATA;
            if (state == STATE_NONE) swk <= 3'd0;
            else if (sws) swk <= swk + 3'd1;
        end
        if (state == STATE_NONE && !(write_en && we_c != 2'b00) && !config_en && !sw_go && sync_burst_en) begin
`ifdef PQ_LC_MUT
            lq <= SYNC_LATENCY[LW-1:0] - 1'b1;                    // deliberate bug: one latency clock short
`else
            lq <= SYNC_LATENCY[LW-1:0];
`endif
`ifdef PQ_BC_MUT
            bq0 <= sync_burst_len; bq1 <= 3'd3;                 // deliberate bug: chip 1's count ignores an 8-word burst
`else
            bq0 <= sync_burst_len; bq1 <= sync_burst_len;
`endif
        end
        if (state == STATE_SYNC_SETUP || (state == STATE_SYNC_WAIT && latency_counter != 6'd0)) lq <= lq - 1'b1;
        if (state == STATE_SYNC_DATA && dp[0] && !wait_r2[0] && bq0 != 3'd0) bq0 <= bq0 - 3'd1;
        if (state == STATE_SYNC_DATA && dp[1] && !wait_r2[1] && bq1 != 3'd0) bq1 <= bq1 - 3'd1;
    end
    // synthesis translate_off
    always @(posedge clk)
        if ((dp != 2'b00 || en != 2'b00) && state != STATE_SYNC_DATA)
            $display("nds_pq_psram2: ERROR: a chip's data phase outside the burst at %0t", $time);
    // synthesis translate_on

    // ---------------- each chip's pins: psx_pq_psram's assignments, on the chip's view of the state
    wire [21:16] ca0, ca1;
    wire [15:0] cd0, cd1, do0, do1;
    wire [1:0] doe;
    assign cram0_a = ca0; assign cram1_a = ca1;
    assign cram0_dq = doe[0] ? cd0 : 16'hZZZZ;
    assign cram1_dq = doe[1] ? cd1 : 16'hZZZZ;
    assign data_out0 = do0; assign data_out1 = do1;
    // the shared state's decode, once for both chips (eff above, as flags: a write state counts for a chip in it
    // (on), the burst's data state for a chip in its data phase (dp) or end state (en); else the chip is idle)
    wire s_none = state == STATE_NONE, s_wr = state != STATE_NONE && state < 8'd20;
    wire s_wadv = state == STATE_WRITE_ADV_END, s_wlat = state == STATE_WRITE_ADDR_LATCH_END;
    wire s_wdst = state == STATE_WRITE_DATA_START, s_wend = state == STATE_WRITE_DATA_END;
    wire s_ccs = state == STATE_CONFIG_CRE_SETUP, s_cadv = state == STATE_CONFIG_ADV_END, s_chold = state == STATE_CONFIG_HOLD_END;
    wire s_sce = state == STATE_SYNC_CE_SETUP, s_ssu = state == STATE_SYNC_SETUP, s_sdata = state == STATE_SYNC_DATA;
    wire n_none = sn == STATE_NONE, n_wr = sn != STATE_NONE && sn < 8'd20, n_wdst = sn == STATE_WRITE_DATA_START;
    wire n_ccs = sn == STATE_CONFIG_CRE_SETUP, n_sdata = sn == STATE_SYNC_DATA;
    genvar c;
    generate for (c = 0; c < 2; c = c + 1) begin : g_chip
        // The pin registers' decode, retimed (the clk_mem fix: the shared state's decode to both chips' pins, far
        // apart, failed clk_mem in 9 of 11 fits, #1761-#1771): each chip registers its own copy of every flag it
        // uses, from the next state (sn) and the next per-chip flags (on_n, dp_n, en_n), so a flag here equals the
        // decode of state the release used, clock for clock, and the long route ends in a flag beside the chip's
        // pins instead of crossing the pin logic. (st_none, below, was already this form: f_none's copy.)
        reg r_wadv = 0, r_wlat = 0, r_wdst = 0, r_wend = 0, r_ccs = 0, r_cadv = 0, r_chold = 0, r_sce = 0, r_ssu = 0;
        reg r_data = 0, r_end = 0;
        // SB: the burst write's flags (state == SW_CE / SW_ADV / SW_END; r_swd: SW_DATA, a word loads at the edge)
        reg r_swce = 0, r_swadv = 0, r_swd = 0, r_swend = 0;
        // The flags' next values (sn == K) from the state itself, not through sn's adder and case: a counted state
        // K is state K - 1; a write's first state (ADV_CYCLE_COUNT 1) and the sync burst's first state come from
        // STATE_NONE's start decode; the data state from SYNC_WAIT once the latency is out (both chips in their
        // data phase) or from SYNC_DATA for a chip still in it. st_none's no longer passes the latency count
        // (#3374: latency_counter -> st_none / r_data -0.571 ns). (With the card's 100.54 MHz cycle counts; other
        // clocks keep the sn decode.)
        wire nf_wadv, nf_wlat, nf_wdst, nf_wend, nf_ccs, nf_cadv, nf_chold, nf_sce, nf_ssu, nf_data, nf_end, nx_none;
        wire nf_swce, nf_swadv, nf_swd, nf_swend;
        if (ADV_CYCLE_COUNT == 1 && STATE_CONFIG_HOLD_END == STATE_SYNC_CE_SETUP - 8'd1) begin : g_nd
            wire ws = s_none && write_en && we_c != 2'b00;            // a write starts (sn = WRITE_INITIAL_COUNT)
            wire ss = s_none && !ws && !config_en && !sw_go && sync_burst_en;    // a sync burst starts (sn = STATE_SYNC_CE_SETUP)
            wire wsw = s_none && !ws && !config_en && sw_go;           // SB: a burst write starts (sn = STATE_SW_CE)
            wire s_lt19 = state[7:5] == 3'd0 && !(state[4] && (state[3:2] != 2'd0 || state[1:0] == 2'd3));   // state < 19, bit tests
            assign nf_wadv = ws && we_c[c];
            assign nf_wlat = state == STATE_WRITE_ADDR_LATCH_END - 8'd1 && on[c];
            assign nf_wdst = state == STATE_WRITE_DATA_START - 8'd1 && on[c];
            assign nf_wend = state == STATE_WRITE_DATA_END - 8'd1 && on[c];
            assign nf_ccs = state == STATE_CONFIG_CRE_SETUP - 8'd1;
            assign nf_cadv = state == STATE_CONFIG_ADV_END - 8'd1;
            assign nf_chold = state == STATE_CONFIG_HOLD_END - 8'd1;
            assign nf_sce = ss;
            assign nf_ssu = s_sce;
`ifdef PQ_DIRECT_MUT
            assign nf_data = (state == STATE_SYNC_WAIT && latency_counter == 6'd1) || (s_sdata && dp_n[c]);   // deliberate bug: a clock early
`else
            assign nf_data = (state == STATE_SYNC_WAIT && latency_counter == 6'd0) || (s_sdata && dp_n[c]);
`endif
            assign nf_end = s_sdata && en_n[c];
            assign nf_swce = wsw;
            assign nf_swadv = SB != 0 && state == STATE_SW_CE;
            assign nf_swd = SB != 0 && ((state == STATE_SW_LAT && lw == 4'd0) || (state == STATE_SW_DATA && wbq != 3'd0));
            assign nf_swend = SB != 0 && state == STATE_SW_DATA && wbq == 3'd0;
            // sn == STATE_NONE: idle with no start, a write's or the configuration's last state, the burst's end, the
            // count's wrap; a write state (1-19) without this chip; the data state with this chip done (SB: the burst
            // write's end)
            assign nx_none = (s_none && !ws && !config_en && !sw_go && !sync_burst_en) || s_wend || s_chold || state == 8'hFF ||
                             (s_sdata && !dp_n[c] && !en_n[c]) || (ws && !we_c[c]) ||
                             (state != STATE_NONE && s_lt19 && !s_wend && !on[c]) || (SB != 0 && state == STATE_SW_END);
        end else begin : g_ns
            assign nf_wadv = sn == STATE_WRITE_ADV_END && on_n[c]; assign nf_wlat = sn == STATE_WRITE_ADDR_LATCH_END && on_n[c];
            assign nf_wdst = sn == STATE_WRITE_DATA_START && on_n[c]; assign nf_wend = sn == STATE_WRITE_DATA_END && on_n[c];
            assign nf_ccs = sn == STATE_CONFIG_CRE_SETUP; assign nf_cadv = sn == STATE_CONFIG_ADV_END;
            assign nf_chold = sn == STATE_CONFIG_HOLD_END; assign nf_sce = sn == STATE_SYNC_CE_SETUP; assign nf_ssu = sn == STATE_SYNC_SETUP;
            assign nf_data = sn == STATE_SYNC_DATA && dp_n[c]; assign nf_end = sn == STATE_SYNC_DATA && en_n[c];
            assign nx_none = n_none || (n_wr && !on_n[c]) || (n_sdata && !dp_n[c] && !en_n[c]);
            assign nf_swce = SB != 0 && sn == STATE_SW_CE; assign nf_swadv = SB != 0 && sn == STATE_SW_ADV;
            assign nf_swd = SB != 0 && sn == STATE_SW_DATA; assign nf_swend = SB != 0 && sn == STATE_SW_END;
        end
        always @(posedge clk) begin
            r_wadv <= nf_wadv; r_wlat <= nf_wlat; r_wdst <= nf_wdst; r_wend <= nf_wend;
            r_ccs <= nf_ccs; r_cadv <= nf_cadv; r_chold <= nf_chold; r_sce <= nf_sce; r_ssu <= nf_ssu;
            r_data <= nf_data; r_end <= nf_end;
            r_swce <= nf_swce; r_swadv <= nf_swadv; r_swd <= nf_swd; r_swend <= nf_swend;
        end
        wire f_none, f_data = r_data, f_end = r_end;
        wire [15:0] din = c == 0 ? data_in0 : data_in1;
        wire [15:0] dqi = c == 0 ? dq_r0 : dq_r1;
        wire [1:0] cbe = c == 0 ? be[1:0] : be[3:2];
        wire wen = write_en && we_c[c];
        wire start_write = f_none && wen;
        wire start_config = f_none && !wen && config_en;
        wire start_read = f_none && !wen && !config_en && !sw_go && sync_burst_en;
        wire start_sw = f_none && !wen && !config_en && sw_go;       // SB: a burst write (both chips)
        wire select_chip = start_write || start_read || r_ccs || start_sw;
        wire end_access = r_wend || r_chold || f_end || r_swend;
        wire release_chip = f_none || end_access;
        wire read_word = f_data && !wait_r2[c];
        reg [21:16] cram_a;
        reg adv_n = 1, cre = 0, ce0_n = 1, ce1_n = 1, oe_n = 1, we_n = 1, ub_n = 1, lb_n = 1, bsy = 0;
        reg data_out_en = 0;
        reg [15:0] cram_data;
        reg [15:0] dq_r2;
        reg read_avail_r = 0;
        reg [15:0] data_out_r;
        reg st_none = 1, st_wdata = 0, st_cfg = 0;
        assign f_none = st_none;
        // synthesis translate_off
        always @(posedge clk)
            if (f_none != (s_none || (s_wr && !on[c]) || (s_sdata && !dp[c] && !en[c])) || r_data != (s_sdata && dp[c]) ||
                r_end != (s_sdata && en[c]) || r_wadv != (s_wadv && on[c]) || r_wlat != (s_wlat && on[c]) ||
                r_wdst != (s_wdst && on[c]) || r_wend != (s_wend && on[c]) || r_ccs != s_ccs || r_cadv != s_cadv ||
                r_chold != s_chold || r_sce != s_sce || r_ssu != s_ssu ||
                (SB != 0 && (r_swce != (state == STATE_SW_CE) || r_swadv != (state == STATE_SW_ADV) ||
                             r_swd != (state == STATE_SW_DATA) || r_swend != (state == STATE_SW_END) || r_swd != sws)))
                $display("nds_pq_psram2: ERROR: chip %0d's retimed pin decode differs from the state's at %0t", c, $time);
        // synthesis translate_on
        always @(posedge clk) dq_r2 <= dqi;
        always @(posedge clk) begin
            // The phases are exclusive. Each pin uses the transitions that
            // change its level, with the previous level on other phases.
            oe_n <= !r_ssu && (f_none || f_end || oe_n);
            adv_n <= !(start_write || r_ccs || r_sce || r_swce) && (adv_n || f_none || r_wadv || r_cadv || r_ssu || r_swadv);
            cre <= start_config || (cre && !f_none && !r_chold);
            ce0_n <= !(select_chip && !bank_sel) && (ce0_n || release_chip);
            ce1_n <= !(select_chip && bank_sel) && (ce1_n || release_chip);
            we_n <= !(start_write || r_ccs || r_swce) && (we_n || f_none || r_wend || r_chold || r_swadv);
            ub_n <= !(start_read || (start_write && cbe[1]) || start_sw) && (ub_n || f_none || r_wend || f_end || r_swend);
            lb_n <= !(start_read || (start_write && cbe[0]) || start_sw) && (lb_n || f_none || r_wend || f_end || r_swend);
            bsy <= !end_access && (!f_none || wen || config_en || sync_burst_en || sw_go);
            data_out_en <= !(r_wlat || r_wend || r_chold || r_ssu || r_swend) && (data_out_en || select_chip || r_wdst);
            if (f_none) cram_a <= addr[21:16];
            else if (r_ccs) cram_a <= {2'b00, 2'b10, 2'b00};       // A[19]: the BCR (64 Mbit die)
            read_avail_r <= read_word;
            if (read_word) data_out_r <= dq_r2;
            // (cram_data from flags registered with the next state, as psx_pq_psram's: its IOE timing)
            st_none  <= nx_none;
            st_wdata <= nf_wdst;
            st_cfg   <= nf_ccs;
            if (st_none) cram_data <= addr[15:0];
            else if (r_swd) cram_data <= din;                       // SB: burst word swk (nds_psram holds it on din)
            else if (st_wdata) cram_data <= din;
            else if (st_cfg) cram_data <= config_data;
        end
        if (c == 0) begin : g_o0
            assign ca0 = cram_a; assign cd0 = cram_data; assign do0 = EARLY != 0 ? dq_r2 : data_out_r;
        end else begin : g_o1
            assign ca1 = cram_a; assign cd1 = cram_data; assign do1 = EARLY != 0 ? dq_r2 : data_out_r;
        end
        assign doe[c] = data_out_en;
        assign cram_adv_n[c] = adv_n; assign cram_cre[c] = cre; assign cram_ce0_n[c] = ce0_n; assign cram_ce1_n[c] = ce1_n;
        assign cram_oe_n[c] = oe_n; assign cram_we_n[c] = we_n; assign cram_ub_n[c] = ub_n; assign cram_lb_n[c] = lb_n;
        assign busy[c] = bsy;
        assign read_avail[c] = EARLY != 0 ? read_word : read_avail_r;
    end endgenerate
`undef PQ_CEIL
endmodule

// a PSRAM chip's DQ and WAIT input registers (psx_pq_psram's, by its names)
module nds_pq_cap (input wire clk, input wire [15:0] dq, input wire wt, output reg [15:0] cram_dq_r, output reg cram_wait_r);
    always @(posedge clk) begin cram_dq_r <= dq; cram_wait_r <= wt; end
endmodule
`default_nettype wire
