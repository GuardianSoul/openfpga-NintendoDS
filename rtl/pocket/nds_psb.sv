// SPDX-License-Identifier: MIT
// The PSRAM sync-burst qualification probe (plan-next §26.1; docs/results/psram-sbprobe-20261201): a step sequencer
// and a pattern engine on nds_psram's port (PSB = 1), run at boot while the DS is held, logging each step's result to
// the diagnostics slot (SDRAM, written to Saves/nds/common/<game>.ndg on quit). It writes only its own region, the
// upper half of PSRAM die 0 (A[21] = 1), which the DS never addresses.
//
// Steps, every pass (each starts with a profile load; every step's words are bounded):
//   1  control: the card's async profile; async word and 8-word block writes, 8- and 4-word reads (CTRL)
//   2  BCR to SB1/LC6, reads only: step 1's words read back with LC6 (CTRL)
//   3  4-word sync burst writes + reads: the retention block (RET), then sweeps of MAIN
//   4  8-word sync burst writes + reads: sweeps of MAIN
//   5  patterns: chunks of MAIN written (8-word or two 4-word bursts), read (critical word first from a random
//      word), rewritten with another pattern and read again (bank reuse); every pattern kind and address order
//   6  turnarounds at the shortest gap: per block W8 R8 W8 R8 W4 R4 W4 R4, each read right after its write and each
//      write right after a read of the same block
//   7  as 3/4 (4- and 8-word sweeps) with a CPU-like random read stream (8-word critical-word-first and 4-word reads
//      of CPU) between the bursts, with 0-3 idle clocks
//   8  the async profile again: RET (written by step 3) read back (retention across the switch and steps 4-7), then
//      async writes and reads
//   9-11  the burst-write latency scan: the SB profile with latency LC - 1, LC, LC + 1, 8-word bursts of SCAN read
//      back (the wrong latencies must fail; if LC fails on the Pocket, the one that passes names the latency)
// Pattern kinds (gen): address (chip 1 its inverse), its inverse, random (xorshift of address and seed), toggle (all
// DQ lines 0/1 on alternate words), walking 1, walking 0, checkerboard (5/A), inverse random. MAIN's address orders:
// sequential, half-area jumps (every burst another page and row), a scattered stride, descending.
//
// Hang safety: every request has a watchdog (WD_CLK clk_sys); nds_psram cuts a read whose WAIT never comes (its
// chips' and sequencer's timeouts, s_to). Either ends the step (status timeout or watchdog): the controller is reset
// (its INIT loads the card's BCR on both dies), the record is written, the next step runs. Each step's record is in
// the log before the next starts; the header (every second) holds the step and its last progress. At the next launch
// the old header comes back (the Pocket loads the slot into SDRAM): a step that made no progress for 2 s before the
// log ended is reported (a record with status hung), skipped from then on (the header's hung mask), and the run
// resumes after it. START held for 1 s stops the probe: the controller is reset to the card's profile, the record and
// header are written, and the DS boots.
//
// Log (32-bit words at SDRAM word LOG_W; tools/ds/psb_log.py):
//   header, words 0-15: 'PSB1', {version, LC, 0, M}, launches, {state (1 running, 2 stopped), step, pass, 0, launch},
//     seconds (16 bits), the second of the last progress, the step's words written, the step's errors, records
//     written, {resumed step, hung mask}, passes this launch, 0, 0, 0, the XOR of words 0-14
//   records from word 64, 16 words each (the record section below)
// The region's areas (region word addresses; each base's bits clear of its area's offsets, so base | offset):
//   CTRL 0, RET 2^CTRL_B, CPU 2^CTRL_B + 2^RET_B, SCAN 2^CTRL_B + 2^RET_B + 2^CPU_B (+ 2^SCAN_B per latency), MAIN 2^M
`default_nettype none
module nds_psb #(
    parameter integer SEC_CLK = 67_028_000,     // clk_sys clocks a second
    parameter integer M = 20,                   // MAIN: 2^M words at region word 2^M
    parameter integer W_MAIN = 201_326_592,     // words written per pass in each of steps 3-7 (3 x 2^26; 5 passes >= 10^9)
    parameter integer CTRL_B = 19,              // CTRL: 2^CTRL_B words at region word 0 (steps 1, 2, 8)
    parameter integer W1_B = 12,                // its first 2^W1_B words as async word writes
    parameter integer RET_B = 16,               // RET: 2^RET_B words after CTRL
    parameter integer CPU_B = 16,               // CPU: 2^CPU_B words after RET
    parameter integer SCAN_B = 12,              // SCAN: 3 x 2^SCAN_B words after CPU
    parameter integer CH_B = 6,                 // step 5: 2^CH_B blocks a chunk
    parameter integer LC = 6,                   // the SB profile's latency code (BCR[13:11])
    // WOFS: the burst writes' latency is LC + WOFS (WL). the test Pocket (MKDS cold run, 5 passes, 881 s; version 1 card
    // with WL = LC): every burst write landed a clock early at 6 (each half took its neighbour's word); the scan's
    // LC + 1 = 7 was clean in all 5 passes. The scan (steps 9-11) covers WL - 1, WL, WL + 1
    parameter integer WOFS = 1,
    parameter [15:0] BCR_A = 16'h6412,          // the card's profile (nds_psram's BCR_Q)
    parameter integer WD_CLK = 65535,           // a request unanswered for this many clk_sys: the watchdog
    parameter integer PASS_GOAL = 5,            // passes for >= 10^9 words in each of steps 3-7 (the screen's done)
    parameter [23:0] LOG_W = 24'h10_0000,       // the log's SDRAM word address (the diag slot's)
    parameter integer LOG_RECS = 8188           // records that fit the slot's 512 KiB after the 64-word header area
) (
    input wire clk, rst,
    input wire start,                       // the shell has loaded every slot (core_top_ds go)
    input wire stop_key,                    // START (held 1 s: stop and boot the DS)
    input wire ps_init,                     // nds_psram initialized (synchronised)
    output reg ps_rst = 0,                  // reset nds_psram (recovery: INIT loads the card's BCR)
    output reg own = 1,                     // the probe has the PSRAM port; the DS is held
    // nds_psram PSB port (clk_sys; s_be is all ones)
    output reg p_req = 0, output reg p_we = 0, output reg p_n8 = 0, output reg p_w4 = 0, output reg p_cfg = 0,
    output reg p_sbw = 0,
    output reg [23:0] p_addr = 0,
    output reg [31:0] p_wdata = 0,
    input wire p_ack, p_rvalid, p_wnext, p_done,
    input wire [31:0] p_rdata,
    input wire [7:0] p_mclk,
    input wire [1:0] p_to,
    // the log's SDRAM port (nds_sdram_xport, single words)
    output reg l_req = 0, output reg l_we = 0,
    output reg [23:0] l_addr = 0,
    output reg [31:0] l_wdata = 0,
    input wire l_ack, l_rvalid,
    input wire [31:0] l_rdata,
    // the status screen (core_top_ds overlay)
    output wire [3:0] d_step,               // the step running (1-11; 0 none)
    output wire [7:0] d_prog,               // its words written >> 20 (the bar of MAIN's steps)
    output reg [17:0] d_st = 0,             // bands 1-8 (steps 1-8) and 9 (step 10, the scan at LC): 0 not run, 1 clean,
                                            // 2 data errors, 3 timeout, skipped or hung
    output wire [3:0] d_pass,               // passes completed this launch (saturating)
    output wire d_beat,                     // seconds bit 0
    output wire d_done,                     // PASS_GOAL passes done
    output wire d_stopped,
    output wire d_resumed
);
    localparam [31:0] MAGIC = 32'h3142_5350;   // 'PSB1'
    localparam [7:0] VERSION = 8'd2;   // 2: the header's byte 1 is WL (version 1: 0, WL = LC)
    localparam integer WL = LC + WOFS;
    localparam [20:0] MAIN_A = 21'(1 << M);
    localparam [20:0] MMASK = 21'((1 << M) - 1);
    localparam [20:0] CTRL_MASK = 21'((1 << CTRL_B) - 1);
    localparam [20:0] RET_A = 21'(1 << CTRL_B);
    localparam [20:0] RET_MASK = 21'((1 << RET_B) - 1);
    localparam [20:0] CPU_A = 21'((1 << CTRL_B) + (1 << RET_B));
    localparam [20:0] CPU_MASK = 21'((1 << CPU_B) - 1);
    localparam [20:0] SCAN_A = 21'((1 << CTRL_B) + (1 << RET_B) + (1 << CPU_B));
    localparam [20:0] SCAN_MASK = 21'((1 << SCAN_B) - 1);
    localparam [11:0] NCH_MASK = 12'((1 << (M - 3 - CH_B)) - 1);   // chunks a sweep, minus 1
    localparam [15:0] BCR_SB = {BCR_A[15:14], 3'(LC), BCR_A[10:0]};
    // op kinds
    localparam [2:0] OK_CFG = 0, OK_W1 = 1, OK_WB4 = 2, OK_WB8 = 3, OK_R4 = 4, OK_R8 = 5;
    // record status
    localparam [3:0] ST_OK = 0, ST_ERR = 1, ST_TO = 2, ST_SKIPH = 3, ST_SKIPD = 4, ST_STOP = 5, ST_HUNG = 6, ST_WD = 7;

    // ---------------- seconds, the stop key ----------------
    reg [26:0] sec_c = 0;
    reg [15:0] secs = 0;
    reg sec_tick = 0;
    reg [1:0] key_s = 0;                     // whole seconds START has been held
    reg stop_req = 0;
    always @(posedge clk) begin
        sec_tick <= 0;
        if (rst) begin secs <= 0; sec_c <= 0; key_s <= 0; stop_req <= 0; end
        else begin
            if (sec_c == 27'(SEC_CLK - 1)) begin sec_c <= 0; secs <= secs + 16'd1; sec_tick <= 1; end else sec_c <= sec_c + 27'd1;
            if (!stop_key) key_s <= 0; else if (sec_tick && key_s != 2'd3) key_s <= key_s + 2'd1;
            if (key_s >= 2'd2 && own) stop_req <= 1;          // (held through a whole second)
        end
    end
    assign d_beat = secs[0];

    // ---------------- the pattern generator ----------------
    // gen(a, seed, kind): the word at region word address a; chip 0 takes bits 15:0, chip 1 bits 31:16
    function automatic [31:0] gen(input [20:0] a, input [15:0] s, input [2:0] k);
        reg [15:0] ad; reg [31:0] x; reg [3:0] w0, w1;
        ad = a[15:0] ^ {a[20:16], 11'd0} ^ s;
        x = {a[20:0], s[10:0]} ^ {s, s};
        x = x ^ (x << 13); x = x ^ (x >> 17); x = x ^ (x << 5);
        w0 = a[3:0] + s[3:0]; w1 = w0 + 4'd8;
        case (k)
            3'd0: gen = {~ad, ad};
            3'd1: gen = {ad, ~ad};
            3'd2: gen = x;
            3'd3: gen = {32{a[0] ^ s[0]}};
            3'd4: gen = {16'd1 << w1, 16'd1 << w0};
            3'd5: gen = ~{16'd1 << w1, 16'd1 << w0};
            3'd6: gen = a[0] ^ s[0] ? 32'hAAAA_5555 : 32'h5555_AAAA;
            default: gen = ~x;
        endcase
    endfunction

    // ---------------- the op unit ----------------
    reg [2:0] op_kind = 0;                   // the op in flight
    reg op_sbw = 0, op_cpu = 0;
    reg [20:0] op_a = 0;                     // its region word address
    reg [15:0] op_seed = 0;
    reg [2:0] op_pk = 0;
    reg [19:0] op_cfgv = 0;
    reg op_go = 0;                           // the conductor's start pulse (the fields above set with it)
    localparam [1:0] OS_IDLE = 0, OS_REQ = 1, OS_WAIT = 2;
    reg [1:0] os = OS_IDLE;
    reg [2:0] wk = 0;                        // block write: the word on p_wdata
    reg [3:0] rk = 0, rn = 0;                // read: words checked, words due
    reg seen_done = 0;
    reg [16:0] wd = 0;
    reg op_fin = 0, op_bad = 0, op_wd = 0;   // the op ended (bad: timeout or watchdog)
    wire op_rd = op_kind == OK_R4 || op_kind == OK_R8;
    wire op_w = op_kind == OK_W1 || op_kind == OK_WB4 || op_kind == OK_WB8;
    // (a block's words stay in its 32 bytes: only the low bits count)
    wire [20:0] rd_a = op_kind == OK_R8 ? {op_a[20:3], 3'(op_a[2:0] + rk[2:0])} : {op_a[20:2], 2'(op_a[1:0] + rk[1:0])};
    wire [20:0] wr_a = {op_a[20:3], 3'(op_a[2:0] + wk + 3'd1)};
    // the generator's address: the op about to start, the next block word, or the word being checked
    wire [20:0] ga = os == OS_IDLE ? op_a : op_rd ? rd_a : wr_a;
    wire [31:0] g_out = gen(ga, op_seed, op_pk);
    // the check, a clock behind the word: expected, read, its address
    reg ck_v = 0;
    reg [31:0] ck_e = 0, ck_g = 0;
    reg [20:0] ck_a = 0;
    wire [31:0] ck_x = ck_e ^ ck_g;
    wire ck_bad = ck_x != 32'd0;

    always @(posedge clk) begin
        op_fin <= 0; ck_v <= 0;
        if (rst) begin
            os <= OS_IDLE; p_req <= 0;
        end else case (os)
            OS_IDLE: if (op_go) begin
                os <= OS_REQ; p_req <= 1; wk <= 0; rk <= 0; seen_done <= 0; wd <= 0; op_bad <= 0; op_wd <= 0;
                p_cfg <= op_kind == OK_CFG; p_we <= op_w;
                p_n8 <= op_kind == OK_WB4 || op_kind == OK_WB8 || op_kind == OK_R8; p_w4 <= op_kind == OK_WB4;
                p_sbw <= op_sbw && (op_kind == OK_WB4 || op_kind == OK_WB8);
                p_addr <= {2'b00, 1'b1, op_a};
                p_wdata <= op_kind == OK_CFG ? {12'd0, op_cfgv} : g_out;   // (ga = op_a: the first word)
                rn <= op_kind == OK_R8 ? 4'd8 : op_kind == OK_R4 ? 4'd4 : 4'd0;
            end
            OS_REQ, OS_WAIT: begin
                wd <= wd + 17'd1;
                if (os == OS_REQ) begin
                    // a block write's words: the next on each s_wnext (word 0 went with the request)
                    if (p_wnext) begin wk <= wk + 3'd1; p_wdata <= g_out; end
                    if (p_ack) begin p_req <= 0; os <= OS_WAIT; end
                end
                if (p_done) begin seen_done <= 1; if (p_to != 2'd0) op_bad <= 1; end
                if (p_rvalid && op_rd) begin ck_v <= 1; ck_e <= g_out; ck_g <= p_rdata; ck_a <= rd_a; rk <= rk + 4'd1; end
                if (os == OS_WAIT && (seen_done || p_done) && rk == rn && !(p_rvalid && op_rd)) begin
                    os <= OS_IDLE; op_fin <= 1;
`ifdef PSB_WD_MUT
                end else if (wd == 17'(WD_CLK) && 1'b0) begin          // deliberate bug: no watchdog
`else
                end else if (wd == 17'(WD_CLK)) begin
`endif
                    // no answer: end the op (the conductor resets the controller)
                    os <= OS_IDLE; op_fin <= 1; op_bad <= 1; op_wd <= 1; p_req <= 0;
                end
            end
            default: os <= OS_IDLE;
        endcase
    end

    // ---------------- the step record (16 words; log words 0-15 of a record) ----------------
    //   0 {A5, step, status, pass, wlat, launch[3:0]}   (built at the write)
    //   1 words written                 2 words checked             3 words with an error (saturating)
    //   4 {lane 3, 2, 1, 0} words with an error in that byte lane (8-bit saturating; lanes 0-1 chip 0, 2-3 chip 1)
    //   5 {bank 3, 2, 1, 0} the same by region word address bits 19:18
    //   6 {pos 7 .. pos 0} the same by word position in its 32-byte block (4-bit saturating)
    //   7 first error {op kind 3, cpu stream 1, 7'b0, region word address 21}   8 its expected word   9 the word read
    //   10 bits read 1 where 0 was written (OR)   11 bits read 0 where 1 was written (OR)
    //   12 the most clk_mem (nds_psram's IDLE to RSP, s_mclk) of a {4-word write, 8-word write, 4-word read, 8-word read}
    //   13 {word write's most clk_mem 8, profile load's 8, sequencer timeouts 4, chip WAIT timeouts 4, watchdogs 4,
    //      profile loads 4}
    //   14 the step's clk_sys / 256 (saturating)    15 words checked by the CPU-like stream (step 7)
    reg [31:0] r_wr = 0, r_ck = 0, r_lane = 0, r_bank = 0, r_pos = 0;
    reg [31:0] r_fe = 0, r_fg = 0, r_m01 = 0, r_m10 = 0, r_max = 0;
    reg [23:0] r_err = 0, r_dur = 0, r_cpu = 0;
    reg [24:0] r_fa = 0;
    reg [15:0] r_max2 = 0;
    reg [15:0] r_cnt = 0;
    reg [3:0] r_status = 0, r_step = 0, r_wlat = 0;
    reg [7:0] r_pass = 0;
    reg rec_clr = 0, step_live = 0;          // conductor: clear the record (a step starts); a step is running
    function automatic [7:0] sat8(input [7:0] v);
        sat8 = v != 8'hFF ? v + 8'd1 : v;
    endfunction
    function automatic [3:0] sat4(input [3:0] v);
        sat4 = v != 4'hF ? v + 4'd1 : v;
    endfunction
    function automatic [7:0] mx(input [7:0] a, input [7:0] b);
        mx = b > a ? b : a;
    endfunction
    always @(posedge clk) begin
        if (rec_clr) begin
            r_wr <= 0; r_ck <= 0; r_err <= 0; r_lane <= 0; r_bank <= 0; r_pos <= 0; r_fa <= 0; r_fe <= 0; r_fg <= 0;
            r_m01 <= 0; r_m10 <= 0; r_max <= 0; r_max2 <= 0; r_cnt <= 0; r_dur <= 0; r_cpu <= 0;
        end else begin
            if (step_live && sec_c[7:0] == 8'd0 && r_dur != 24'hFF_FFFF) r_dur <= r_dur + 24'd1;
            if (ck_v) begin
                r_ck <= r_ck + 32'd1;
                if (op_cpu) r_cpu <= r_cpu + 24'd1;
                if (ck_bad) begin
                    if (r_err != 24'hFF_FFFF) r_err <= r_err + 24'd1;
                    if (r_err == 24'd0) begin r_fa <= {op_kind, op_cpu, ck_a}; r_fe <= ck_e; r_fg <= ck_g; end
`ifdef PSB_LANE_MUT
                    if (ck_x[15:8] != 0) r_lane[7:0] <= sat8(r_lane[7:0]);          // deliberate bug: lane 0 counts lane 1's
`else
                    if (ck_x[7:0] != 0) r_lane[7:0] <= sat8(r_lane[7:0]);
`endif
                    if (ck_x[15:8] != 0) r_lane[15:8] <= sat8(r_lane[15:8]);
                    if (ck_x[23:16] != 0) r_lane[23:16] <= sat8(r_lane[23:16]);
                    if (ck_x[31:24] != 0) r_lane[31:24] <= sat8(r_lane[31:24]);
                    case (ck_a[19:18])
                        2'd0: r_bank[7:0] <= sat8(r_bank[7:0]);
                        2'd1: r_bank[15:8] <= sat8(r_bank[15:8]);
                        2'd2: r_bank[23:16] <= sat8(r_bank[23:16]);
                        default: r_bank[31:24] <= sat8(r_bank[31:24]);
                    endcase
                    case (ck_a[2:0])
                        3'd0: r_pos[3:0] <= sat4(r_pos[3:0]);     3'd1: r_pos[7:4] <= sat4(r_pos[7:4]);
                        3'd2: r_pos[11:8] <= sat4(r_pos[11:8]);   3'd3: r_pos[15:12] <= sat4(r_pos[15:12]);
                        3'd4: r_pos[19:16] <= sat4(r_pos[19:16]); 3'd5: r_pos[23:20] <= sat4(r_pos[23:20]);
                        3'd6: r_pos[27:24] <= sat4(r_pos[27:24]); default: r_pos[31:28] <= sat4(r_pos[31:28]);
                    endcase
                    r_m01 <= r_m01 | (ck_g & ~ck_e);
                    r_m10 <= r_m10 | (~ck_g & ck_e);
                end
            end
            if (p_done && os != OS_IDLE) begin
                case (op_kind)
                    OK_WB4: r_max[31:24] <= mx(r_max[31:24], p_mclk);
                    OK_WB8: r_max[23:16] <= mx(r_max[23:16], p_mclk);
                    OK_R4: r_max[15:8] <= mx(r_max[15:8], p_mclk);
                    OK_R8: r_max[7:0] <= mx(r_max[7:0], p_mclk);
                    OK_W1: r_max2[15:8] <= mx(r_max2[15:8], p_mclk);
                    default: begin r_max2[7:0] <= mx(r_max2[7:0], p_mclk); r_cnt[3:0] <= sat4(r_cnt[3:0]); end
                endcase
                if (p_to[0]) r_cnt[15:12] <= sat4(r_cnt[15:12]);
                if (p_to[1]) r_cnt[11:8] <= sat4(r_cnt[11:8]);
            end
            if (op_fin && op_wd) r_cnt[7:4] <= sat4(r_cnt[7:4]);
            if (op_fin && !op_bad && op_w)
                r_wr <= r_wr + (op_kind == OK_WB8 ? 32'd8 : op_kind == OK_WB4 ? 32'd4 : 32'd1);
        end
    end

    // ---------------- the conductor ----------------
    localparam [3:0] CS_WAIT = 0, CS_BRD = 1, CS_SESS = 2, CS_SBEGIN = 3, CS_RUN = 4, CS_OPW = 5, CS_GAP = 6, CS_SEND = 7,
                     CS_RECOV = 8, CS_RINIT = 9, CS_LOG = 10, CS_STOP = 11, CS_HALT = 12, CS_HUNGREC = 13;
    reg [3:0] cs = CS_WAIT;
    reg [3:0] step = 1;
    reg [7:0] pass = 0;
    reg [7:0] passes = 0;                    // passes completed this launch
    reg [3:0] launch = 0;                    // this launch's number (the log's launch count, 4 bits)
    reg [15:0] launches = 0;
    reg [10:0] hung = 0;                     // steps 1-11 that hung in an earlier launch (skipped)
    reg [3:0] resumed = 0;                   // the step found hung at this launch (0: none)
    reg a1_ok = 0, ret_ok = 0;               // step 1 wrote CTRL / step 3 wrote RET in this pass
    reg [13:0] nrec = 0;                     // records in the log
    reg [2:0] ph = 0;                        // the step's phase
    reg [2:0] sk = 0;                        // step 6: the op in the block's script
    // the phase's items: area base | item offset (pi, advanced by stride within pmask), items left (it)
    reg [20:0] base = 0, pi = 0, pi0 = 0, stride = 0, pmask = 0, it = 0;
    wire [20:0] pi_next = (pi + stride) & pmask;
    wire [20:0] opa = base | pi;
    reg [7:0] sweep = 0;
    reg [11:0] chunk = 0;
    reg fin_after = 0;                       // the step ends when the op in flight does
    reg aborted = 0;
    reg [3:0] ab_st = 0;
    reg [15:0] lfsr = 16'hACE1;
    reg [1:0] gap = 0;
    reg cpu_next = 0;                        // step 7: a CPU-like read goes next
    reg mix_hi = 0;                          // step 5: the block's second 4-word burst goes next
    reg [21:0] ri = 0;                       // the recovery's clocks
    reg [15:0] last_prog = 0;
    reg rec_pend = 0, hdr_pend = 0, boot_rd = 0;
    reg rec_done_p = 0, hdr_done_p = 0;      // logger (below)
    reg bdone = 0;
    // the old header (logger, at boot): checked as it comes in
    reg b_mag = 0, b_ver = 0, b_sum = 0, b_stale = 0;
    reg [15:0] b_launches = 0, b_secs = 0;
    reg [3:0] b_state = 0, b_step = 0;
    reg [7:0] b_pass = 0;
    reg [13:0] b_nrec = 0;
    reg [10:0] b_hung = 0;
    wire b_valid = b_mag && b_ver && b_sum;
    wire log_busy;
    reg hdr_s0 = 0;                          // secs[0] at the last header
    wire hdr_tick = cs != CS_WAIT && cs != CS_BRD && secs[0] != hdr_s0;
    reg ps_init_q = 0;
    always @(posedge clk) ps_init_q <= ps_init;
    // MAIN's orders: the stride in words for units of 4 or 8 words (odd in units: every unit once a sweep)
    function automatic [20:0] ord_stride(input [1:0] o, input u8);
        reg [20:0] su, mu;
        mu = u8 ? 21'((1 << (M - 3)) - 1) : 21'((1 << (M - 2)) - 1);   // units in MAIN, minus 1
        case (o)
            2'd0: su = 21'd1;                                  // sequential
            2'd1: su = ((mu + 21'd1) >> 1) + 21'd17;           // half the area on: every burst another page and row
            2'd2: su = (21'h2A5 & mu) | 21'd1;                 // scattered
            default: su = mu;                                  // descending
        endcase
        ord_stride = u8 ? su << 3 : su << 2;
    endfunction
    wire [15:0] sw_seed = {pass[3:0], step, sweep};
    wire [2:0] sw_kind = sweep[2:0];
    wire [1:0] sw_ord = sweep[4:3];
    wire done_w = r_wr >= 32'(W_MAIN);
    wire [19:0] cfg_async = {4'(LC), BCR_A};
    wire [19:0] cfg_sb = {4'(WL), BCR_SB};
    wire u8_37 = step == 4'd4 || (step == 4'd7 && sweep[0]);   // steps 3/4/7: the sweep's writes are 8-word bursts
    wire [20:0] cpu_r8 = CPU_A | (21'(lfsr[15:3]) & CPU_MASK);
    wire [20:0] cpu_r4 = CPU_A | (21'({lfsr[15:4], 2'b00}) & CPU_MASK);
    // a step's band on the screen: steps 1-8, and the scan at LC (step 10) as band 9
    function automatic [3:0] band(input [3:0] s);
        band = s >= 4'd1 && s <= 4'd8 ? s : s == 4'd10 ? 4'd9 : 4'd0;
    endfunction
    wire [3:0] rband = band(r_step);

    // an op from the conductor: its fields and op_go
    task issue(input [2:0] k, input [20:0] a, input sbw, input [15:0] seed, input [2:0] pk, input cpu);
        begin op_kind <= k; op_a <= a; op_sbw <= sbw; op_seed <= seed; op_pk <= pk; op_cpu <= cpu; op_go <= 1; end
    endtask
    // a phase's items: from offset 0 of an area, n of them, stride apart
    task phase(input [20:0] b, input [20:0] st, input [20:0] msk, input [20:0] n);
        begin base <= b; pi <= 21'd0; stride <= st; pmask <= msk; it <= n; end
    endtask

    always @(posedge clk) begin
        op_go <= 0; rec_clr <= 0; ps_rst <= 0;
        lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
        step_live <= cs == CS_RUN || cs == CS_OPW || cs == CS_GAP;
        if (rst) begin
            cs <= CS_WAIT; own <= 1; step <= 1; pass <= 0; passes <= 0; rec_pend <= 0; hdr_pend <= 0; boot_rd <= 0;
        end else begin
          case (cs)
            CS_WAIT: if (start && ps_init_q) begin boot_rd <= 1; cs <= CS_BRD; end
            CS_BRD: if (bdone) begin boot_rd <= 0; cs <= CS_SESS; end
            CS_SESS: begin
                // the old log: go on after it (launches, records, hung steps); a step that made no progress for 2 s
                // before its last header is reported and skipped from now on
                hdr_pend <= 1;
                if (b_valid) begin
                    launches <= b_launches + 16'd1; launch <= b_launches[3:0] + 4'd1; nrec <= b_nrec; hung <= b_hung;
                    if (b_state == 4'd1 && b_stale && b_step >= 4'd1 && b_step <= 4'd11) begin
                        resumed <= b_step; hung[b_step - 4'd1] <= 1'b1;
                        step <= b_step; pass <= b_pass;
                        cs <= CS_HUNGREC;
                    end else cs <= CS_SBEGIN;
                end else begin
                    launches <= 16'd1; launch <= 4'd1; nrec <= 14'd0; hung <= 11'd0; cs <= CS_SBEGIN;
                end
            end
            CS_HUNGREC: begin
                // the hung step's record (status hung); the run goes on with the step after it
                rec_clr <= 1; r_step <= step; r_status <= ST_HUNG; r_pass <= pass; r_wlat <= 4'd0;
                cs <= CS_LOG;
            end
            CS_SBEGIN: begin
                rec_clr <= 1; r_step <= step; r_pass <= pass; r_status <= ST_OK; aborted <= 0; fin_after <= 0;
                r_wlat <= step >= 4'd9 ? 4'(WL) + step - 4'd10 : step == 4'd1 || step == 4'd8 ? 4'd0 : 4'(WL);
                ph <= 0; sk <= 0; sweep <= 0; chunk <= 0; cpu_next <= 0; mix_hi <= 0; gap <= 0; ri <= 0;
                if (stop_req) cs <= CS_STOP;
                else if (hung[step - 4'd1]) begin r_status <= ST_SKIPH; cs <= CS_SEND; end
                else if ((step == 4'd2 && !a1_ok) || (step == 4'd8 && !ret_ok)) begin r_status <= ST_SKIPD; cs <= CS_SEND; end
                else begin
                    // every step loads its profile first
                    op_cfgv <= step == 4'd1 || step == 4'd8 ? cfg_async : step >= 4'd9 ? {4'(WL) + step - 4'd10, BCR_SB} : cfg_sb;
                    issue(OK_CFG, 21'd0, 1'b0, 16'd0, 3'd0, 1'b0);
                    if (step == 4'd1) a1_ok <= 0;
                    if (step == 4'd3) ret_ok <= 0;
                    cs <= CS_OPW;
                end
            end
            // an op in flight: when it ends, the next (CS_RUN), or the step ends (its last op, timeout, watchdog, stop)
            CS_OPW: if (op_fin) begin
                last_prog <= secs;
                if (op_bad) begin aborted <= 1; ab_st <= op_wd ? ST_WD : ST_TO; cs <= CS_SEND; end
                else if (stop_req) begin aborted <= 1; ab_st <= ST_STOP; cs <= CS_SEND; end
                else if (fin_after) cs <= CS_SEND;
                else if (gap != 2'd0) cs <= CS_GAP;
                else cs <= CS_RUN;
            end
            CS_GAP: begin gap <= gap - 2'd1; if (gap == 2'd1) cs <= CS_RUN; end
            CS_RUN: begin
                // the step's program: ph 0 follows the profile load; a phase setup without an op comes back here
                cs <= CS_OPW;
                case (step)
                // ---- 1: async words (W1) then async 8-word blocks over CTRL, read with 8- and 4-word reads
                4'd1: case (ph)
                    3'd0: begin phase(21'd0, 21'd1, CTRL_MASK, 21'(1 << W1_B)); ph <= 1; cs <= CS_RUN; end
                    3'd1: begin
                        issue(OK_W1, opa, 1'b0, {pass, 8'h01}, 3'd0, 1'b0); pi <= pi_next; it <= it - 21'd1;
                        if (it == 21'd1) begin ph <= 2; stride <= 21'd8; it <= 21'((1 << (CTRL_B - 3)) - (1 << (W1_B - 3))); end
                    end
                    3'd2: begin
                        issue(OK_WB8, opa, 1'b0, {pass, 8'h01}, 3'd0, 1'b0); pi <= pi_next; it <= it - 21'd1;
                        if (it == 21'd1) begin ph <= 3; pi <= 21'd0; it <= 21'(1 << (CTRL_B - 3)); end
                    end
                    3'd3: begin
                        a1_ok <= 1;                                    // (CTRL written: this read follows the last write)
                        issue(OK_R8, opa, 1'b0, {pass, 8'h01}, 3'd0, 1'b0); pi <= pi_next; it <= it - 21'd1;
                        if (it == 21'd1) begin ph <= 4; pi <= 21'd0; stride <= 21'd4; it <= 21'(1 << (W1_B - 2)); end
                    end
                    default: begin
                        issue(OK_R4, opa, 1'b0, {pass, 8'h01}, 3'd0, 1'b0); pi <= pi_next; it <= it - 21'd1;
                        if (it == 21'd1) fin_after <= 1;
                    end
                endcase
                // ---- 2: LC6 reads of step 1's words
                4'd2: case (ph)
                    3'd0: begin phase(21'd0, 21'd8, CTRL_MASK, 21'(1 << (CTRL_B - 3))); ph <= 1; cs <= CS_RUN; end
                    3'd1: begin
                        issue(OK_R8, opa, 1'b0, {pass, 8'h01}, 3'd0, 1'b0); pi <= pi_next; it <= it - 21'd1;
                        if (it == 21'd1) begin ph <= 2; pi <= 21'd0; stride <= 21'd4; it <= 21'(1 << (W1_B - 2)); end
                    end
                    default: begin
                        issue(OK_R4, opa, 1'b0, {pass, 8'h01}, 3'd0, 1'b0); pi <= pi_next; it <= it - 21'd1;
                        if (it == 21'd1) fin_after <= 1;
                    end
                endcase
                // ---- 3, 4, 7: sweeps of MAIN (write all, then read all), 3 in 4-word bursts, 4 in 8-word, 7 alternating;
                // 3 writes RET first, 7 writes CPU first and puts CPU-like reads between the bursts
                4'd3, 4'd4, 4'd7: case (ph)
                    3'd0: begin
                        cs <= CS_RUN;
                        if (step == 4'd3) begin phase(RET_A, 21'd4, RET_MASK, 21'(1 << (RET_B - 2))); ph <= 1; end
                        else if (step == 4'd7) begin phase(CPU_A, 21'd8, CPU_MASK, 21'(1 << (CPU_B - 3))); ph <= 1; end
                        else ph <= 2;
                    end
                    3'd1: begin
                        if (step == 4'd3) issue(OK_WB4, opa, 1'b1, {pass, 8'h3C}, 3'd2, 1'b0);
                        else issue(OK_WB8, opa, 1'b1, 16'hC0DE, 3'd0, 1'b1);
                        pi <= pi_next; it <= it - 21'd1;
                        if (it == 21'd1) ph <= 2;
                    end
                    3'd2: begin
                        // a sweep's write phase: its order and count (units of 4 or 8 words)
                        if (step == 4'd3) ret_ok <= 1;                 // (RET written: its last burst has ended)
                        phase(MAIN_A, ord_stride(sw_ord, u8_37), MMASK, u8_37 ? 21'(1 << (M - 3)) : 21'(1 << (M - 2)));
                        ph <= 3; cs <= CS_RUN;
                    end
                    3'd3, 3'd5: begin
                        if (step == 4'd7 && cpu_next) begin
                            cpu_next <= 0;
                            if (lfsr[1]) issue(OK_R8, cpu_r8, 1'b0, 16'hC0DE, 3'd0, 1'b1);
                            else issue(OK_R4, cpu_r4, 1'b0, 16'hC0DE, 3'd0, 1'b1);
                        end else begin
                            if (ph == 3'd3) begin
                                if (u8_37) issue(OK_WB8, opa, 1'b1, sw_seed, sw_kind, 1'b0);
                                else issue(OK_WB4, opa, 1'b1, sw_seed, sw_kind, 1'b0);
                            end else begin
                                if (!sweep[0]) issue(OK_R8, opa, 1'b0, sw_seed, sw_kind, 1'b0);
                                else issue(OK_R4, opa, 1'b0, sw_seed, sw_kind, 1'b0);
                            end
                            pi <= pi_next; it <= it - 21'd1;
                            cpu_next <= step == 4'd7 && lfsr[0];
                            if (it == 21'd1) begin
                                cpu_next <= 0;
                                if (ph == 3'd3) ph <= 4;
                                else begin sweep <= sweep + 8'd1; ph <= 2; if (done_w) fin_after <= 1; end
                            end
                        end
                        gap <= step == 4'd7 ? lfsr[3:2] : 2'd0;
                    end
                    3'd4: begin
                        // the read phase: 8-word reads on even sweeps, 4-word on odd, in the sweep's order
                        phase(MAIN_A, ord_stride(sw_ord, !sweep[0]), MMASK, !sweep[0] ? 21'(1 << (M - 3)) : 21'(1 << (M - 2)));
                        ph <= 5; cs <= CS_RUN;
                    end
                    default: cs <= CS_SEND;
                endcase
                // ---- 5: chunks of 2^CH_B blocks in the sweep's order: write (8-word or two 4-word bursts), read
                // (critical word first from a random word), rewrite with another pattern, read
                4'd5: case (ph)
                    3'd0: begin phase(MAIN_A, ord_stride(2'd0, 1'b1), MMASK, 21'(1 << CH_B)); pi0 <= 21'd0; ph <= 1; cs <= CS_RUN; end
                    3'd1, 3'd3: begin
                        if (mix_hi) begin
                            issue(OK_WB4, opa | 21'd4, 1'b1, ph == 3'd1 ? sw_seed : ~sw_seed, ph == 3'd1 ? chunk[2:0] : chunk[2:0] + 3'd3, 1'b0);
                            mix_hi <= 0;
                        end else if (lfsr[0]) begin
                            issue(OK_WB4, opa, 1'b1, ph == 3'd1 ? sw_seed : ~sw_seed, ph == 3'd1 ? chunk[2:0] : chunk[2:0] + 3'd3, 1'b0);
                            mix_hi <= 1;
                        end else issue(OK_WB8, opa, 1'b1, ph == 3'd1 ? sw_seed : ~sw_seed, ph == 3'd1 ? chunk[2:0] : chunk[2:0] + 3'd3, 1'b0);
                        if (mix_hi || !lfsr[0]) begin
                            pi <= pi_next; it <= it - 21'd1;
                            if (it == 21'd1) begin ph <= ph + 3'd1; pi <= pi0; it <= 21'(1 << CH_B); end
                        end
                    end
                    default: begin
                        // ph 2, 4: the chunk read back, each block from a random word (wrapping in its 32 bytes)
                        issue(OK_R8, opa | 21'(lfsr[2:0]), 1'b0, ph == 3'd2 ? sw_seed : ~sw_seed, ph == 3'd2 ? chunk[2:0] : chunk[2:0] + 3'd3, 1'b0);
                        pi <= pi_next; it <= it - 21'd1;
                        if (it == 21'd1) begin
                            it <= 21'(1 << CH_B);
                            if (ph == 3'd2) begin ph <= 3; pi <= pi0; end
                            else begin
                                // the next chunk; after a sweep's last, the next sweep (seeds, order)
                                ph <= 1; chunk <= chunk + 12'd1; pi0 <= pi_next;
                                if ((chunk & NCH_MASK) == NCH_MASK) begin
                                    sweep <= sweep + 8'd1; pi <= 21'd0; pi0 <= 21'd0; stride <= ord_stride(2'(sweep[1:0] + 2'd1), 1'b1);
                                end
                                if (done_w) fin_after <= 1;
                            end
                        end
                    end
                endcase
                // ---- 6: per block W8 R8 W8 R8 W4 R4 W4 R4 (each read right after its write, each write after a read)
                4'd6: case (ph)
                    3'd0: begin phase(MAIN_A, ord_stride(2'd1, 1'b1), MMASK, 21'd0); sk <= 0; ph <= 1; cs <= CS_RUN; end
                    default: begin
                        case (sk)
                            3'd0: issue(OK_WB8, opa, 1'b1, sw_seed, sw_kind, 1'b0);
                            3'd1: issue(OK_R8, opa, 1'b0, sw_seed, sw_kind, 1'b0);
                            3'd2: issue(OK_WB8, opa, 1'b1, ~sw_seed, sw_kind + 3'd3, 1'b0);
                            3'd3: issue(OK_R8, opa | 21'(lfsr[2:0]), 1'b0, ~sw_seed, sw_kind + 3'd3, 1'b0);
                            3'd4: issue(OK_WB4, opa, 1'b1, sw_seed ^ 16'h5A5A, sw_kind + 3'd5, 1'b0);
                            3'd5: issue(OK_R4, opa, 1'b0, sw_seed ^ 16'h5A5A, sw_kind + 3'd5, 1'b0);
                            3'd6: issue(OK_WB4, opa | 21'd4, 1'b1, sw_seed ^ 16'h5A5A, sw_kind + 3'd5, 1'b0);
                            default: issue(OK_R4, opa | 21'd4, 1'b0, sw_seed ^ 16'h5A5A, sw_kind + 3'd5, 1'b0);
                        endcase
                        sk <= sk + 3'd1;
                        if (sk == 3'd7) begin
                            pi <= pi_next;
                            if (pi_next == 21'd0) begin sweep <= sweep + 8'd1; stride <= ord_stride(2'(sweep[1:0] + 2'd2), 1'b1); end
                            if (done_w) fin_after <= 1;
                        end
                    end
                endcase
                // ---- 8: back to the async profile: RET (step 3's) read back, then async writes and reads of CTRL
                4'd8: case (ph)
                    3'd0: begin phase(RET_A, 21'd8, RET_MASK, 21'(1 << (RET_B - 3))); ph <= 1; cs <= CS_RUN; end
                    3'd1: begin
                        issue(OK_R8, opa, 1'b0, {pass, 8'h3C}, 3'd2, 1'b0); pi <= pi_next; it <= it - 21'd1;
                        if (it == 21'd1) begin ph <= 2; phase(21'd0, 21'd1, CTRL_MASK, 21'(1 << (W1_B - 1))); end
                    end
                    3'd2: begin
                        issue(OK_W1, opa, 1'b0, {pass, 8'h08}, 3'd6, 1'b0); pi <= pi_next; it <= it - 21'd1;
                        if (it == 21'd1) begin ph <= 3; stride <= 21'd8; it <= 21'(1 << (W1_B - 4)); end
                    end
                    3'd3: begin
                        issue(OK_WB8, opa, 1'b0, {pass, 8'h08}, 3'd6, 1'b0); pi <= pi_next; it <= it - 21'd1;
                        if (it == 21'd1) begin ph <= 4; pi <= 21'd0; it <= 21'(1 << (W1_B - 3)); end
                    end
                    default: begin
                        issue(OK_R8, opa, 1'b0, {pass, 8'h08}, 3'd6, 1'b0); pi <= pi_next; it <= it - 21'd1;
                        if (it == 21'd1) fin_after <= 1;
                    end
                endcase
                // ---- 9-11: the burst-write latency scan (LC - 1, LC, LC + 1), each in its own part of SCAN
                default: case (ph)
                    3'd0: begin
                        phase(SCAN_A | (21'(step - 4'd9) << SCAN_B), 21'd8, SCAN_MASK, 21'(1 << (SCAN_B - 3))); ph <= 1; cs <= CS_RUN;
                    end
                    3'd1: begin
                        issue(OK_WB8, opa, 1'b1, {pass, 8'h09}, 3'd2, 1'b0); pi <= pi_next; it <= it - 21'd1;
                        if (it == 21'd1) begin ph <= 2; pi <= 21'd0; it <= 21'(1 << (SCAN_B - 3)); end
                    end
                    default: begin
                        issue(OK_R8, opa, 1'b0, {pass, 8'h09}, 3'd2, 1'b0); pi <= pi_next; it <= it - 21'd1;
                        if (it == 21'd1) fin_after <= 1;
                    end
                endcase
                endcase
            end
            CS_SEND: begin
                // the step's end: its status; after a timeout, watchdog or stop, the controller back to the card's profile
                if (aborted) r_status <= ab_st;
                else if (r_status == ST_OK && r_err != 24'd0) r_status <= ST_ERR;
                ri <= 0;
                if (aborted) cs <= CS_RECOV; else cs <= CS_LOG;
            end
            CS_RECOV: begin
                // reset nds_psram (both sides) for 16 clocks: its INIT loads the card's BCR on both dies
                ri <= ri + 22'd1; ps_rst <= 1;
                if (ri == 22'd15) begin ri <= 0; cs <= CS_RINIT; end
            end
            CS_RINIT: begin
                ri <= ri + 22'd1;
                if ((ri > 22'd64 && ps_init_q) || &ri) cs <= CS_LOG;          // (bounded: ~62 ms)
            end
            CS_LOG: if (!rec_pend && !rec_done_p) rec_pend <= 1;            // the record goes to the log first
            CS_STOP: begin
                // stopped (START): the controller to the card's profile (reset: INIT), the header, then the DS
                ri <= ri + 22'd1; ps_rst <= 1;
                if (ri == 22'd15) begin ri <= 0; cs <= CS_HALT; hdr_pend <= 1; end
            end
            CS_HALT: if (!hdr_pend && !log_busy && ps_init_q) own <= 0;
            default: cs <= CS_WAIT;
          endcase
          // CS_LOG: once the logger has written the record, the next step (or the stop)
          if (cs == CS_LOG && rec_pend && rec_done_p) begin
              rec_pend <= 0; ri <= 0;
              if (rband != 4'd0)
                  d_st[(rband - 4'd1) * 2 +: 2] <= r_status == ST_ERR ? 2'd2 :
                      r_status == ST_OK ? (d_st[(rband - 4'd1) * 2 +: 2] == 2'd0 ? 2'd1 : d_st[(rband - 4'd1) * 2 +: 2]) :
                      d_st[(rband - 4'd1) * 2 +: 2] == 2'd2 ? 2'd2 : 2'd3;
              if (r_status == ST_STOP || stop_req) cs <= CS_STOP;
              else begin
                  cs <= CS_SBEGIN;
                  if (step == 4'd11) begin step <= 1; pass <= pass + 8'd1; passes <= passes == 8'hFF ? passes : passes + 8'd1; end
                  else step <= step + 4'd1;
              end
          end
          if (rec_done_p && nrec != 14'(LOG_RECS)) nrec <= nrec + 14'd1;
          if (hdr_done_p) hdr_pend <= 0;
          if (hdr_tick || rec_done_p) hdr_pend <= 1;              // (the header's record count follows each record)
        end
    end
    assign d_step = own && cs != CS_WAIT && cs != CS_BRD ? step : 4'd0;
    assign d_prog = r_wr[27:20];
    assign d_pass = passes[7:4] != 4'd0 ? 4'hF : passes[3:0];
    assign d_done = passes >= 8'(PASS_GOAL);
    assign d_stopped = !own;
    assign d_resumed = resumed != 4'd0;

    // ---------------- the logger ----------------
    // the header once a second, at the launch, after each record and at the stop; each record when its step ends; the
    // old header at boot
    localparam [2:0] LS_IDLE = 0, LS_BRD = 1, LS_BWAIT = 2, LS_HDR = 3, LS_REC = 4, LS_ACK = 5;
    reg [2:0] ls = LS_IDLE, ls_ret = LS_IDLE;
    reg [4:0] li = 0;
    reg [31:0] lsum = 0, bsum = 0;           // the XOR of the header's words 0-14 (written / read back)
    assign log_busy = ls != LS_IDLE;
    // the header's words
    reg [31:0] hw;
    always @* begin
        case (li[3:0])
            4'd0: hw = MAGIC;
            4'd1: hw = {VERSION, 8'(LC), 8'(WL), 8'(M)};
            4'd2: hw = {16'd0, launches};
            4'd3: hw = {cs == CS_HALT ? 4'd2 : 4'd1, step, pass, 12'd0, launch};
            4'd4: hw = {16'd0, secs};
            4'd5: hw = {16'd0, last_prog};
            4'd6: hw = r_wr;
            4'd7: hw = {8'd0, r_err};
            4'd8: hw = {18'd0, nrec};
            4'd9: hw = {12'd0, resumed, 5'd0, hung};
            4'd10: hw = {24'd0, passes};
            4'd15: hw = lsum;
            default: hw = 32'd0;
        endcase
    end
    // the record's words
    reg [31:0] rw;
    always @* begin
        case (li[3:0])
            4'd0: rw = {8'hA5, r_step, r_status, r_pass, r_wlat, launch};
            4'd1: rw = r_wr;      4'd2: rw = r_ck;      4'd3: rw = {8'd0, r_err};
            4'd4: rw = r_lane;    4'd5: rw = r_bank;    4'd6: rw = r_pos;
            4'd7: rw = {r_fa[24:21], 7'd0, r_fa[20:0]}; 4'd8: rw = r_fe;  4'd9: rw = r_fg;
            4'd10: rw = r_m01;    4'd11: rw = r_m10;    4'd12: rw = r_max;
            4'd13: rw = {r_max2, r_cnt};                4'd14: rw = {8'd0, r_dur};
            default: rw = {8'd0, r_cpu};
        endcase
    end
    always @(posedge clk) begin
        rec_done_p <= 0; hdr_done_p <= 0;
        if (rst) begin ls <= LS_IDLE; l_req <= 0; bdone <= 0; end
        else case (ls)
            LS_IDLE: begin
                li <= 0; lsum <= 0;
                if (boot_rd && !bdone) begin ls <= LS_BRD; bsum <= 0; end
                else if (rec_pend && cs == CS_LOG && !rec_done_p) ls <= nrec == 14'(LOG_RECS) ? LS_IDLE : LS_REC;
                else if (hdr_pend && !hdr_done_p) begin ls <= LS_HDR; hdr_s0 <= secs[0]; end
                if (rec_pend && cs == CS_LOG && !rec_done_p && nrec == 14'(LOG_RECS)) rec_done_p <= 1;   // (the log is full)
            end
            // boot: the old header's 16 words, a read each, checked as they come
            LS_BRD: begin l_req <= 1; l_we <= 0; l_addr <= LOG_W + 24'(li); ls <= LS_BWAIT; end
            LS_BWAIT: begin
                if (l_ack) l_req <= 0;
                if (l_rvalid) begin
                    case (li[3:0])
                        4'd0: b_mag <= l_rdata == MAGIC;
                        4'd1: b_ver <= l_rdata[31:24] == VERSION;
                        4'd2: b_launches <= l_rdata[15:0];
                        4'd3: begin b_state <= l_rdata[31:28]; b_step <= l_rdata[27:24]; b_pass <= l_rdata[23:16]; end
                        4'd4: b_secs <= l_rdata[15:0];
                        4'd5: b_stale <= b_secs - l_rdata[15:0] >= 16'd2;
                        4'd8: b_nrec <= l_rdata[13:0];
                        4'd9: b_hung <= l_rdata[10:0];
                        4'd15: b_sum <= l_rdata == bsum;
                        default: ;
                    endcase
                    bsum <= bsum ^ l_rdata;
                    li <= li + 5'd1;
                    if (li == 5'd15) begin ls <= LS_IDLE; bdone <= 1; end else ls <= LS_BRD;
                end
            end
            LS_HDR: begin
                l_req <= 1; l_we <= 1; l_addr <= LOG_W + 24'(li); l_wdata <= hw; lsum <= lsum ^ hw;
                ls <= LS_ACK; ls_ret <= LS_HDR;
            end
            LS_REC: begin
                l_req <= 1; l_we <= 1; l_addr <= LOG_W + 24'd64 + {6'd0, nrec, 4'd0} + 24'(li); l_wdata <= rw;
                ls <= LS_ACK; ls_ret <= LS_REC;
            end
            LS_ACK: if (l_ack) begin
                l_req <= 0; li <= li + 5'd1;
                if (li == 5'd15) begin
                    ls <= LS_IDLE;
                    if (ls_ret == LS_REC) rec_done_p <= 1; else hdr_done_p <= 1;
                end else ls <= ls_ret;
            end
            default: ls <= LS_IDLE;
        endcase
    end
endmodule
`default_nettype wire
