`timescale 1ps/1ps
// Save states against the save's own I/O (docs/state-import.md "Save states and save I/O"): core_top_ds's APF side as
// built (core_bridge_cmd_lean, nds_apf_host with the save flush, nds_save_read's one ring, nds_ss) with a Pocket model and
// a model of the DS's save program (it takes the trap, works, then answers done with the state's size). +case=N:
//   1 the save flush comes due while the Pocket reads the blob             (the blob must read whole, the flush later right)
//   2 a flush the Pocket is reading when the program answers done         (both read right: the answer waits)
//   3 a flush posted before the request, a Pocket that serves no target command during the savestate, so it reads the
//     flush after the blob                                                (both read right: the flush's run again at "bu")
//   4 a wake: the load asked while the Pocket holds the core in reset and waits for OK before it lets the core go
//   5 a load asked while the card is still in its KEY1 start-up: no trap until it leaves it
//   6 nds_ss against its version before (old_ss) on random traffic with no flush, no held load, no KEY1: every output equal
//   7 Sleep: a flush posted and not served, the state, the Pocket's own 0x0080 read of the save, then the flush served
//   8 quit: a flush posted and not served, the Pocket's 0x0080 read, then the flush served (before: 1,792 of 2,048 wrong)
//   9 the ROM cache's read-ahead asks for block after block (sw/scpu/cache.c fill: the next one 100 us after the marker of
//     the one before) and a flush comes due: at most one block goes first; then a save state and the Pocket's own 0x0080
//     read, each with a block's command posted and not served: all read right, and the block is served after them
//     (+fgap=0, the planted bug: a command always waits, and the flush never gets its turn)
//   10 a save state while the ROM cache asks for block after block, a Pocket that drops for good a command it finds posted
//     during the read-out (openfpga-PlayStation test41): none is posted then, blocks are served before and after (+nohold=1: before)
//   11 the same with a load, commands dropped while it is unanswered; the game's block is not held before a save's program
//   12 a read-out the Pocket gives up half-way: the hold ends by its time-out
//   13 the game's save write and the ROM cache's requests on top of each other: a block asked for in every state of the flush, the
//     game saving again during it: every block answered whole, every flush read right, the last one started after the last write
//   14 the game's save write, a block of the ROM asked for behind it, then three more, with the Pocket's answers as +k=N says: 0 late (the
//     flush 200 ms), 1 the flush ends in an error, 2 the first block does, 3 the flush is never answered, 4 the first block is never
//     answered, 5 every block fails from the save write on. Prints what came of it; fails if a block never gets its marker, or the save
//     write that failed is not made again
//   15 as 10, with a save write still being read as the save program ends: no block's command between it and the answer
//   16 a load asked while the DS cannot take it before it gets a block of the ROM: +k=0 the Pocket serves it (the load must work), +k=1 it
//     serves nothing while a load is open (the load must end as an error, and the blocks come again after it); +k=2 the program traps, but the
//     card is not quiet until long after 2^TG (the load must work, not end under it); +k=3 it traps five times and never again (an error at
//     2^TS). The DS's lid must be open after each
//   17 a save write taken up ("bu") and never finished, then +k=0 a save state, +k=1 a load: answered, the save made again after it (LINK_FIX 1, 2)
//   18 a save state asked after the DS switched itself off (core_top_ds PWR_RESTART): no program starts until the restart, then it is served
//   21 a save write due while the Pocket reads the blob, and a host command in the middle of the read-out: blob right; and with no host
//     command after it the save write comes by itself (LINK_FIX 256)
//   22 a save state asked right after the game's save (LINK_FIX 512): +k=0 the save is on the SD card before the program runs; +k=1 a Pocket that
//     serves nothing meanwhile: the state after the limit, the save after it; +k=2 a game that never stops writing: the state after the limit;
//     +k=3 as 1, and the Pocket looks for a command in the middle of the read-out: the save write must not be there
//   23 a save state the DS never takes: an error, not an endless wait (LINK_FIX 1024); then a save write and a state work again
//   24 a state answered later than nds_fetch_hold's last time-out: the save write is held all the same
//   25 the Pocket stops in the middle of a read of the save, asks for a save state (Sleep), and after its answer reads the rest of the save,
//     then the state (NDSPlay080: a .sav with the state's words from 0x61C00 on): both right. +k=0 a save write (0x0184), +k=1 its own read
//     (0x0080), +k=2 a save write, and the state is read first: the state right, the save write made again; +k=3 as 0, stopped before the first word;
//     +k=4 as 0 with nds_apf_host's turns every 2.8 ms: the save write's time-out (2 to 3 turns) comes before the wait's limit, as on the card
//   30 a state or Sleep asked right after the game's save, the Pocket serving nothing before the answer (LINK_FIX 8192): answered soon, the save's write after it
//   29 a held load (LINK_FIX 4096) under VBlanks with the ARM9's own vectors: it waits, it is not refused; +k 0, 1, 2: asked before Reset Exit,
//     right at it, later. A save asked meanwhile takes its place
//   28 a wake whose load is asked after Reset Exit (LINK_FIX 4096), the DS still starting, its boot program waiting for a block of the ROM, and a
//     Pocket that serves nothing while a load is unanswered: answered at once, the block comes, the program runs once. +k=1 the same with the block
//     posted before the load. Then a load with the DS started waits for the program
//   26 its own read of the save (0x0080) between the state's answer and the state's read-out, after a stopped save write or without one
//   31 a Pocket that serves no command from a state's request on and drops for good one still posted at the read-out (LINK_FIX 16384)
// +lat=N: the Pocket's wait between taking a flush up and its first read in cases 3, 7, 8 (default 20,000; 20 passes)
// Prints "SSIO PASS" or "SSIO FAIL".
module tb_ss_io #(parameter integer LINK_FIX = 0, parameter bit T19 = 0);
    reg clk74 = 0, clkb = 0, clk = 0;
    always #6734 clk74 = !clk74;              // 74.25 MHz
    always #5000 clkb = !clkb;                // 100 MHz (the SDRAM side)
    always #7463 clk = !clk;                  // 67 MHz (the DS)
    integer tcase = 1, fails = 0, lat = 60, seed = 1, lat_r = 20000;
    initial void'($value$plusargs("lat=%d", lat_r));      // the Pocket's wait between accepting a flush and its first read, in the cases that set it
    initial begin void'($value$plusargs("case=%d", tcase)); void'($value$plusargs("seed=%d", seed)); void'($urandom(seed)); end
    task automatic fail(input string s); fails++; $display("FAIL: %0s", s); endtask

    // ---------------- the APF side (core_top_ds's wiring) ----------------
    reg rst74 = 1;
    reg [31:0] bridge_addr = 0, bridge_wr_data = 0;
    reg bridge_rd = 0, bridge_wr = 0;
    wire [31:0] cmd_rd, save_rd, bridge_rd_data;
    wire reset_n, allc, rq, rq_ack, host_other;
    wire [15:0] rq_id;
    wire ss_start, ss_load, sst_ack, sst_busy, sst_ok, sst_err, ss_run;
    wire [11:0] ss_pages;
    wire [9:0] dt_addr; wire dt_wren, dt_hold; wire [31:0] dt_data, dt_q;
    wire tgt_write, tgt_sv, sv_start, sv_ready, tgt_read, tgt_ack, tgt_done;
    wire [2:0] tgt_err; wire tgt_abort; wire [3:0] tgt_live;
    wire [31:0] tgt_offset, tgt_bridge, tgt_length;
    wire ss_blk, sv_rerun, save_sel;
    reg sv_dirty = 0, sv_hold = 0;
    wire fh_blk, fh_tmo, sv_busy74, sv_off74, sv_busy_s, fh_tmo_s;
    // (cases 21 to 23: core_top_ds's timer from the game's last write to the save write, 4 short frames for 64, half a frame before vbl)
    reg gw = 0, sv_act = 0, sv_tgl = 0; reg [1:0] sv_fr = 0; reg [2:0] sv_t74 = 0;
    always @(posedge clk)
        if (gw) begin sv_act <= 1; sv_fr <= 0; end
        else if (sv_act && vbl_n % 30000 == 15000) begin sv_fr <= sv_fr + 1'b1; if (&sv_fr) begin sv_act <= 0; sv_tgl <= !sv_tgl; end end
    always @(posedge clk74) sv_t74 <= {sv_t74[1:0], sv_tgl};
    wire sv_dirty74 = sv_dirty || sv_t74[2] ^ sv_t74[1];
    nds_sync #(.W(2)) s_svw (.clk(clk), .d({fh_tmo, sv_busy74}), .q({fh_tmo_s, sv_busy_s}));
`ifdef SVW_SD_MUT
    wire ss_svw = (LINK_FIX >> 9 & 1) != 0 && (sv_act || sv_busy_s) && !fh_tmo_s;       // (mutant: the SD card waited for)
`elsif SVW_ACT_MUT
    wire ss_svw = 1'b0;                                                                 // (mutant: a state in the middle of the game's save)
`else
    wire ss_svw = (LINK_FIX >> 9 & 1) != 0 && (sv_act || (LINK_FIX >> 13 & 1) == 0 && sv_busy_s) && !fh_tmo_s;
`endif
    integer fl_run = -1;                                       // the save writes done as the program starts
    always @(posedge clk) if (trap) fl_run = flushes;
    integer act_run = 0, req_c = 0, wrt_n = 0; reg twr_d = 0;   // (case 30) traps while the game still saves; the request; save writes posted under it
    always @(posedge clk) if (trap && sv_act) act_run = act_run + 1;
    always @(posedge clk74) begin twr_d <= tgt_write; if (tgt_write && !twr_d && sst_busy) wrt_n = wrt_n + 1; if (ss_start) req_c = cyc; end
    task automatic game_write(); @(posedge clk); gw <= 1; @(posedge clk); gw <= 0; endtask
    always @(posedge clk74) sv_hold <= sv_hold || rq;
    core_bridge_cmd_lean #(.DT_SDP(1)) commands (.clk(clk74), .reset_n(reset_n),
        .bridge_endian_little(1'b0), .bridge_addr(bridge_addr), .bridge_rd(bridge_rd), .bridge_rd_data(cmd_rd), .bridge_wr(bridge_wr),
        .bridge_wr_data(bridge_wr_data), .status_boot_done(1'b1), .status_setup_done(1'b1), .status_running(reset_n),
        .dataslot_requestread(rq), .dataslot_requestread_id(rq_id), .dataslot_requestread_ack(rq_ack), .dataslot_requestread_ok(1'b1),
        .dataslot_requestwrite(), .dataslot_requestwrite_id(), .dataslot_requestwrite_size(), .dataslot_requestwrite_ack(1'b1),
        .dataslot_requestwrite_ok(1'b1), .dataslot_update(), .dataslot_update_id(), .dataslot_update_size(), .dataslot_allcomplete(allc),
        .rtc_epoch_seconds(), .rtc_date_bcd(), .rtc_time_bcd(), .rtc_valid(),
        .savestate_supported(1'b1), .savestate_addr(32'h6040_0000), .savestate_size({9'd0, ss_pages, 11'd0}), .savestate_maxloadsize(32'h0040_0000),
        .osnotify_inmenu(), .osnotify_cart(), .host_other(host_other),
        .savestate_start(ss_start), .savestate_start_ack(sst_ack), .savestate_start_busy(sst_busy), .savestate_start_ok(sst_ok), .savestate_start_err(sst_err),
        .savestate_load(ss_load), .savestate_load_ack(sst_ack), .savestate_load_busy(sst_busy), .savestate_load_ok(sst_ok), .savestate_load_err(sst_err),
        .target_dataslot_read(tgt_read), .target_dataslot_write(tgt_write), .target_dataslot_getfile(1'b0), .target_dataslot_openfile(1'b0),
        .target_dataslot_ack(tgt_ack), .target_dataslot_done(tgt_done), .target_dataslot_err(tgt_err),
        .target_abort(tgt_abort), .target_live(tgt_live), .target_dataslot_id(tgt_sv ? 16'd10 : 16'd1), .target_dataslot_slotoffset(tgt_offset), .target_dataslot_bridgeaddr(tgt_bridge),
        .target_dataslot_length(tgt_length), .target_buffer_param_struct(32'h0), .target_buffer_resp_struct(32'h0),
        .datatable_addr(dt_addr), .datatable_wren(dt_wren), .datatable_data(dt_data), .datatable_q(dt_q), .datatable_hold(dt_hold));
    // T19: core_top_ds's ticks at this bench's pace (tk19, tk17: ten times the card's with MS_CLOCKS 7425; the hold's: 256 times, as its TS, TL and TG)
    reg [18:0] n19 = 0; reg [16:0] n17 = 0; reg [10:0] nfh = 0;
    localparam integer P19 = LINK_FIX != 0 ? 52429 : 524288, P17 = LINK_FIX != 0 ? 13107 : 131072;
    wire tk19 = 32'(n19) == P19 - 1, tk17 = 32'(n17) == P17 - 1, tkfh = &nfh;
    always @(posedge clk74) begin n19 <= tk19 ? 0 : n19 + 1'b1; n17 <= tk17 ? 0 : n17 + 1'b1; nfh <= nfh + 1'b1; end
    nds_apf_host #(.T19(T19), .FC_RAM(1), .LOG_POS(4), .PASS_A(0), .SAVE_FLUSH(1), .SAVE_POS(6), .SAVE_BASE_W(24'h04_0000), .GBA_ID(13), .LINK_FIX(LINK_FIX), .MS_CLOCKS(LINK_FIX != 0 ? 7425 : 74250)) u_host (
        .tk19(tk19), .tk17(tk17),
        .clk(clk74), .reset(rst74), .allcomplete(allc),
        .sv_dirty(sv_dirty74), .sv_hold(sv_hold || ((LINK_FIX >> 8 & 1) != 0 ? fh_blk : ss_blk)), .ss_on(sst_busy || fh_blk), .rd_fly(rd_fly), .sv_busy(sv_busy74), .sv_off(sv_off74), .sv_ready(sv_ready), .sv_start(sv_start), .tgt_write(tgt_write), .tgt_sv(tgt_sv),
        .bridge_wr(bridge_wr), .bridge_addr(bridge_addr), .bridge_wr_data(bridge_wr_data),
        .save_type(3'd2), .save_loaded(), .save_info(), .save_bytes(),
        .dt_addr(dt_addr), .dt_wren(dt_wren), .dt_data(dt_data), .dt_q(dt_q), .dt_hold(dt_hold),
        .tgt_read(tgt_read), .tgt_offset(tgt_offset), .tgt_bridge(tgt_bridge), .tgt_length(tgt_length),
        .tgt_ack(tgt_ack), .tgt_done(tgt_done), .tgt_err(tgt_err),
        .f_wr(f_wr), .f_data(f_data), .fc_recv(fc_recv), .fc_hold(fc_hold), .fc_data({15'd4096, 2'b00, 18'(fc_n), 12'd0, 3'd1, 70'd0}), .fc_slot(14'd0),
        .bridge_rd(bridge_rd), .tgt_live(tgt_live), .tgt_abort(tgt_abort), .sv_nm(), .f_full(1'b0),
        .sizes_valid(), .gba_loaded(), .rom_size(), .bios9_size(), .bios7_size(), .fw_size(),
        .crc9(), .crc7(), .crcfw(), .load_jumps(), .load_words(), .a_state(), .a_crc(), .a_sig(), .a_words(), .a_ms(),
        .a_cmds(), .a_errors(), .a_jumps(), .f_cmds(), .f_errors(), .ms());
    reg fc_ask = 0, fc_ask_d = 0;                             // (case 13) one block's command at each edge
    reg [5:0] st_req = 0;                                      // the host's states a request came in
    integer t_dirty = 0, t_fl = 0, cyc = 0;
    always @(posedge clk74) begin
        cyc <= cyc + 1; if (sv_dirty) t_dirty <= cyc; if (sv_start) t_fl <= cyc;
        if (fc_recv) st_req[u_host.tst] <= 1;
    end
    // (case 9) the ROM cache's side: a block's command, the next one fgap clocks after its marker
    wire f_wr; wire [56:0] f_data; reg fc_recv = 0; integer fc_n = 0, fc_w = 0, fgap = 7425, fwords = 0, fmarks = 0; reg fc_on = 0;
    initial void'($value$plusargs("fgap=%d", fgap));
    always @(posedge clk74) begin
        fc_recv <= 0; fc_ask_d <= fc_ask;
        if (fc_ask != fc_ask_d) begin fc_recv <= 1; fc_n <= fc_n + 1; end
        if (f_wr && !f_data[56] && f_data[55:32] >= 24'h40_0000) fwords <= fwords + 1;
        if (f_wr && f_data[56]) fmarks <= fmarks + 1;
        if (fc_on) begin
            if (fc_w > 0) fc_w <= fc_w - 1;
            if (fc_w == 1 || fgap == 0 && !fc_recv && f_wr) begin fc_recv <= 1; fc_n <= fc_n + 1; end
            if (f_wr && f_data[56] && fgap != 0) fc_w <= fgap;
        end
    end
    wire mv, mr_w; reg mr = 0, rv = 0; wire [23:0] ma; reg [31:0] md;
    nds_save_read #(.BASE_W(24'h04_0000), .TWO(1), .SLOT_ID(16'd10), .SLOT_ID2(16'd9), .WIN2(8'h60), .BASE_W2(24'h0E_0000), .WORDS2(19'd4),
        .THREE(1), .SLOT_ID3(16'd14), .BASE_W3(24'h03_0000), .WORDS3(19'h1_0000), .DEFER(LINK_FIX >> 11 & 1)) save_read (.tk(tgt_sv && tgt_ack), .clk(clk74), .reset(rst74),
        .rq(rq), .rq_id(rq_id), .rq_ack(rq_ack), .fnm(1'b0), .fl(sv_start || sv_rerun), .fl3(ss_run), .ready(sv_ready), .words(19'd2048),
        .bridge_rd(bridge_rd), .bridge_addr(bridge_addr), .selected(save_sel), .bridge_data(save_rd),
        .clk_bus(clkb), .reset_bus(rst74), .m_valid(mv), .m_addr(ma), .m_ready(mr), .m_rvalid(rv), .m_rdata(md));
    assign bridge_rd_data = save_sel ? save_rd : cmd_rd;
    // the SDRAM: a word's value from its address; random waits
    function automatic [31:0] mem(input [23:0] a); mem = {8'h5A, a} * 32'h9E37_79B1 ^ {a[7:0], 24'd0}; endfunction
    integer mst = 0, mw = 0, sdlat = 0; reg [23:0] la;
    initial void'($value$plusargs("sdlat=%d", sdlat));                                 // clocks more for every word of the ring's
    always @(posedge clkb) begin
        mr <= 0; rv <= 0;
        if (mst == 0 && mv && !mr) begin if ($urandom % 3 == 0) begin mr <= 1; la = ma; mst = 1; mw = (sdlat != 0 ? sdlat : $urandom % 40 == 0 ? 200 : $urandom % 10); end end
        else if (mst == 1) begin if (mw == 0) begin rv <= 1; md <= mem(la); mst = 0; end else mw--; end
    end

    // ---------------- the DS: nds_ss and the save program's model ----------------
    reg rst = 1, io_req = 0, vbl = 0, vbl6 = 0, k1 = 0, wake7 = 0, off = 0, hv = 1, c9rst = 0;
    reg [3:0] io_be = 0; reg [23:2] io_addr = 0; reg [31:0] io_wdata = 0; reg io_cpu = 0;
    wire [6:0] rd_bits; wire trap, lid, mode; wire [3:0] page; wire [6:0] gxpage;
    reg st = 0;                                                // the DS is still starting
    nds_ss #(.DEFER(LINK_FIX >> 11 & 1), .BOOT(LINK_FIX >> 12 & 1)) u_ss (.st(st), .svw(ss_svw), .clk(clk), .rst(rst), .io_req(io_req), .io_we(1'b1), .io_cpu(io_cpu), .io_be(io_be), .io_addr(io_addr), .io_wdata(io_wdata),
        .rd_bits(rd_bits), .vbl(tcase == 6 ? vbl6 : vbl), .wake7(wake7), .k1(k1), .off(off), .hv(hv), .c9rst(c9rst), .lid(lid), .trap(trap), .mode(mode), .page(page), .gxpage(gxpage),
        .clk_74a(clk74), .start(ss_start), .load(ss_load), .rn(reset_n), .other(host_other), .tsv(tgt_sv), .tack(tgt_ack), .rfly(rd_fly), .fls(sv_start), .prq(rq), .gone(ss_gone),
        .blk(ss_blk), .rerun(sv_rerun), .ack(sst_ack), .busy(sst_busy), .ok(sst_ok), .err(sst_err), .pages(ss_pages), .prog(ss_prog), .rd_run(ss_run));
    wire ss_prog, ss_gone, fc_hold; wire rd_fly;
    // the hold back again under a load, the program not at work, for 64 clocks or more (the program's "not yet" is a run of a few clocks:
    // the hold follows it through the clock crossing)
    integer again_n = 0, again_l = 0; reg fh_was0 = 0;
    always @(posedge clk74) if (tcase == 16) begin
        fh_was0 <= sst_busy && (fh_was0 || !fh);
        again_l <= fh_was0 && fh && sst_busy && !ss_prog ? again_l + 1 : 0;
        if (again_l == 64) again_n = again_n + 1;
    end
    reg fh_d = 0, trc = 0; initial trc = $test$plusargs("trace");
    always @(posedge clk74) begin
        fh_d <= fh;
        if (trc && fh != fh_d) $display("[%0t] hold %0d (busy %0d, program %0d)", $time, fh, sst_busy, ss_prog);
        if (trc && ss_run) $display("[%0t] the save's answer", $time);
        if (trc && tgt_read && commands.targ_st == 2'd1 && !tr_d) $display("[%0t] a block's command is out", $time);
        tr_d <= tgt_read && commands.targ_st == 2'd1;
    end
    reg tr_d = 0;
    integer nohold = 0; initial void'($value$plusargs("nohold=%d", nohold));
    wire fh; assign fc_hold = fh && nohold == 0;               // (+nohold=1: the core before nds_fetch_hold)
    nds_fetch_hold #(.TKB(T19 ? 11 : 0), .TS(22), .TL(19), .TG(20), .FIX(LINK_FIX >> 8 & 7), .SQ(LINK_FIX >> 13 & 1)) u_fh (.tk(tkfh), .sv_blk(fh_blk), .sv_off(sv_off74), .tmo(fh_tmo),    // (its time-outs 56, 7 and 14 ms here)
        .clk(clk74), .reset(rst74), .start(ss_start), .load(ss_load), .busy(sst_busy), .prog(ss_prog), .took(lid), .rd_run(ss_run),
        .other(host_other), .pages(ss_pages), .bridge_rd(bridge_rd), .bridge_wr(bridge_wr), .bridge_addr(bridge_addr), .hold(fh), .gone(ss_gone));
    // (case 6) the version before, on the same inputs
    wire [4:0] o_rd_bits; wire o_trap, o_lid, o_mode, o_ack, o_busy, o_ok, o_err, o_rd_run; wire [3:0] o_page; wire [6:0] o_gxpage; wire [11:0] o_pages;
    reg o_start = 0, o_load = 0;
    old_ss u_old (.clk(clk), .rst(rst), .io_req(io_req), .io_we(1'b1), .io_cpu(io_cpu), .io_be(io_be), .io_addr(io_addr), .io_wdata(io_wdata),
        .rd_bits(o_rd_bits), .vbl(tcase == 6 ? vbl6 : vbl), .wake7(wake7), .lid(o_lid), .trap(o_trap), .mode(o_mode), .page(o_page), .gxpage(o_gxpage),
        .clk_74a(clk74), .start(tcase == 6 ? o_start : ss_start), .load(tcase == 6 ? o_load : ss_load),
        .ack(o_ack), .busy(o_busy), .ok(o_ok), .err(o_err), .pages(o_pages), .rd_run(o_rd_run));
    integer vbl_n = 0, prog_d = 20000, traps = 0, prog_on = 1, prog_q = 0;
    always @(posedge clk) begin vbl_n <= vbl_n + 1; vbl <= vbl_n % 30000 == 0; end      // (a short frame)
    task automatic io_w(input [3:0] be, input [31:0] d);
        @(posedge clk); io_req <= 1; io_be <= be; io_addr <= 22'h0003C7; io_wdata <= d;
        @(posedge clk); io_req <= 0;
    endtask
    // the program (sw/savestate/ss9.c main9): at the trap the lid closed; prog_q: the card is not quiet, so it lets the trap fall and waits for
    // the next VBlank; else running; prog_d clocks of work; done with the size (a save: 8 pages, 4,096 words)
    initial if (tcase != 6) forever begin
        @(posedge clk);
        if (trap && prog_on) begin
            traps++;
            io_w(4'h2, 32'h8000);
            if (prog_q) begin io_w(4'h1, 32'h1); io_w(4'h1, 32'h0); continue; end
            io_w(4'h1, 32'h9);                                  // C_RUN | C_MODE: the trap falls
            repeat (prog_d) @(posedge clk);
            io_w(4'hF, rd_bits[1] ? 32'h2 : {4'd0, 12'd8, 16'h0002});
        end
    end

    // ---------------- the Pocket ----------------
    task automatic write_reg(input [31:0] a, input [31:0] v);
        @(negedge clk74); bridge_addr = a; bridge_wr_data = v;
        @(negedge clk74); bridge_wr = 1;
        @(negedge clk74); bridge_wr = 0;
    endtask
    task automatic read_reg(input [31:0] a, output [31:0] v);
        @(negedge clk74); bridge_addr = a; bridge_rd = 1;
        repeat (4) @(negedge clk74);
        v = bridge_rd_data; bridge_rd = 0;
    endtask
    task automatic host(input [15:0] c, input [31:0] p, output [15:0] res);
        reg [31:0] r;
        write_reg(32'hF800_0020, p);
        write_reg(32'hF800_0000, {16'h434D, c});
        r = 0;
        for (integer n = 0; n < 2000 && r[31:16] !== 16'h4F4B; n++) read_reg(32'hF800_0000, r);
        if (r[31:16] != 16'h4F4B) begin fail($sformatf("host command %h not answered", c)); $finish; end
        res = r[15:0];
    endtask
    // words of a window read as the Pocket reads (each read takes the answer to the read before); wrong ones counted
    task automatic read_win(input [31:0] win, input [23:0] base, input integer words, output integer bad);
        reg [31:0] prev;
        bad = 0;
        for (integer n = 0; n <= words; n++) begin
            @(negedge clk74); prev = bridge_rd_data;
            if (n != 0 && prev !== mem(base + n - 1)) begin bad++; if (bad < 4) $display("  word %0d of %h: %h, wanted %h", n - 1, win, prev, mem(base + n - 1)); end
            bridge_addr = win + 4 * n; bridge_rd = 1;
            repeat (4) @(negedge clk74);
            bridge_rd = 0;
            repeat (84) @(negedge clk74);
        end
    endtask
    reg tf = 0; integer tf_n = 0;
    always @(posedge clk74) begin tf_n <= tf_n == 207899 ? 0 : tf_n + 1; tf <= tf_n == 0; end
    initial begin #1; if (tcase == 25 && k14 == 4) force u_host.turn = tf; end
    // words from..to-1 of a window, with the dummy read behind them; got: the words
    reg [31:0] got [0:4095];
    task automatic read_part(input [31:0] win, input integer from, input integer to);
        for (integer n = from; n <= to; n++) begin
            @(negedge clk74); if (n != from) got[n - 1] = bridge_rd_data;
            bridge_addr = win + 4 * n; bridge_rd = 1;
            repeat (4) @(negedge clk74);
            bridge_rd = 0;
            repeat (84) @(negedge clk74);
        end
    endtask
    task automatic check(input string what, input [23:0] base, input integer words, output integer bad);
        integer f; f = -1; bad = 0;
        for (integer n = 0; n < words; n++) if (got[n] !== mem(base + n)) begin bad++; if (f < 0) f = n; end
        $display("%0s: %0d of %0d words wrong%0s", what, bad, words, bad ? $sformatf(", from word %0d on", f) : "");
        if (bad) fail(what);
    endtask
    // (case 27) the Pocket's own reads of the slots (which: 1 the touch points, 2 the save, 4 the GBA save without a read)
    task automatic slots(input integer which, input integer over, input integer short_, input bit quick);
        reg [15:0] r; integer b;
        if (which & 1) begin host(16'h0080, 9, r); read_part(32'h6020_0000, 0, 3 + over); check("the touch points", 24'h0E_0000, 4, b); end
        if (which & 2) begin host(16'h0080, 10, r); read_part(32'h6000_0000, 0, 2047 + over - short_); check("the save", 24'h04_0000, 2047 - short_, b); end
        if (which & 4) host(16'h0080, 14, r);
        if (!quick) repeat (20000) @(negedge clk74);
    endtask
    integer flushes = 0, blocks = 0, b0;
    reg fl_err = 0; reg [31:0] bk_err = 0; integer fl_try = 0, k14 = 0, em0 = 0;       // (case 14) an error as the answer to the next flush, the next bk_err blocks
    initial void'($value$plusargs("k=%d", k14));
    reg drop_on = 0, dropped = 0, drop_arm = 0;                // (drop_arm: from a save's answer on)
    always @(posedge clk74) if (drop_arm && ss_run) begin drop_on <= 1; drop_arm <= 0; end
    //                             // a command posted while drop_on is never answered
    always @(posedge clk74) if (drop_on && !dropped && commands.targ_st == 2'd1) begin dropped <= 1; $display("[%0t] a command dropped", $time); end
    // a target command, if one is posted: the flush (0x0184), read as the Pocket does
    task automatic serve(output integer done);
        reg [31:0] st, id, len, addr; integer bad;
        done = 0;
        if (dropped) return;
        read_reg(32'hF800_1000, st);
        if (st[31:16] !== 16'h636D) return;
        if (st[15:0] == 16'h0180) begin                         // a block of the ROM: 4 KiB written over the bridge
            read_reg(32'hF800_1028, addr); read_reg(32'hF800_102C, len);
            write_reg(32'hF800_1000, 32'h6275_0000);
            for (integer n = 0; n < len / 4; n++) begin write_reg(addr + 4 * n, n); repeat (20) @(negedge clk74); end
            write_reg(32'hF800_1000, bk_err != 0 ? 32'h6F6B_0002 : 32'h6F6B_0000); if (bk_err != 0) bk_err = bk_err - 1;
            blocks++; return;
        end
        if (st[15:0] == 16'h0140) begin write_reg(32'hF800_1000, 32'h6F6B_0000); return; end
        read_reg(32'hF800_1020, id); read_reg(32'hF800_1028, addr); read_reg(32'hF800_102C, len);
        if (st[15:0] != 16'h0184 || id != 10 || addr != 32'h6000_0000 || len != 8192) fail($sformatf("target %h id %0d %h %0d", st[15:0], id, addr, len));
        write_reg(32'hF800_1000, 32'h6275_0000);
        repeat (lat) @(negedge clk74);
        read_win(32'h6000_0000, 24'h04_0000, len / 4, bad);
        flushes++; done = 1;
        $display("[%0t] flush %0d read: %0d words wrong", $time, flushes, bad);
        if (bad) fail("the save flush read wrong words");
        write_reg(32'hF800_1000, fl_err ? 32'h6F6B_0002 : 32'h6F6B_0000); fl_try++; fl_err = 0;
    endtask
    task automatic posted(); reg [31:0] st;
        for (integer n = 0; n < ((LINK_FIX >> 8 & 1) != 0 ? 6000 : 1000); n++) begin read_reg(32'hF800_1000, st); if (st[31:16] == 16'h636D) return; repeat (200) @(negedge clk74); end
        fail("no flush posted");
    endtask
    task automatic dirty(); @(negedge clk74); sv_dirty = 1; @(negedge clk74); sv_dirty = 0; endtask
    // ask for a save or a load; polls (serving target commands between them if srv) until the answer; the result code
    task automatic ask(input [15:0] c, input bit srv, input integer limit, output [15:0] res);
        integer d;
        host(c, 1, res);
        for (integer n = 0; n < limit; n++) begin
            repeat (20000) @(negedge clk74);
            if (srv) serve(d);
            host(c, 0, res);
            if (res != 1) return;
        end
    endtask
    integer bad, d;
    reg [15:0] res;
    reg [31:0] v, w;
    initial begin
        if (tcase != 6) begin
            repeat (20) @(negedge clk74); rst74 = 0; rst = 0;
            write_reg(32'hF800_2000, 32'd1); write_reg(32'hF800_2004, 32'h0010_0000);
            write_reg(32'hF800_2030, 32'd10); write_reg(32'hF800_2034, 32'd8192);
            host(16'h008F, 0, res);
            if (tcase != 4 && tcase != 20) host(16'h0011, 0, res);
            repeat (2000) @(negedge clk74);
            // the flush on its own, first
            dirty(); posted(); serve(d);
        end
        case (tcase)
        1: begin
            prog_d = 50000;
            ask(16'h00A0, 1, 100, res);
            if (res != 2) fail($sformatf("save answered %0d", res));
            dirty();                                            // the flush comes due as the Pocket starts on the blob
            repeat (50) @(negedge clk74);
            read_reg(32'hF800_0044, v); read_win(v, 24'h10_0000, 4096, bad);
            $display("blob read: %0d words wrong", bad); if (bad) fail("the blob read wrong words");
            host(16'h00B0, 0, res);                             // the menu closes: the Pocket has gone on
            posted(); serve(d);
            if (flushes != 2) fail($sformatf("%0d flushes", flushes));
        end
        2: begin
            prog_d = 20000;
            dirty(); posted();                                  // posted, not yet taken up
            host(16'h00A0, 1, res);
            repeat (2000) @(negedge clk74);
            serve(d);                                           // the program answers while the Pocket reads this
            ask(16'h00A0, 1, 100, res);
            if (res != 2) fail($sformatf("save answered %0d", res));
            read_reg(32'hF800_0044, v); read_win(v, 24'h10_0000, 4096, bad);
            $display("blob read: %0d words wrong", bad); if (bad) fail("the blob read wrong words");
        end
        3: begin
            prog_d = 20000; lat = lat_r;
            dirty(); posted();
            ask(16'h00A0, 0, 100, res);                         // no target command served meanwhile
            if (res != 2) fail($sformatf("save answered %0d", res));
            read_reg(32'hF800_0044, v); read_win(v, 24'h10_0000, 4096, bad);
            $display("blob read: %0d words wrong", bad); if (bad) fail("the blob read wrong words");
            if ((LINK_FIX >> 9 & 1) != 0) posted();             // (withdrawn as the program started, and made again)
            serve(d);                                           // then the flush posted before
            if (!d) fail("the flush was not there");
        end
        4: begin
            prog_on = 0;                                        // the DS gets nowhere while the Pocket waits
            ask(16'h00A4, 0, 50, res);
            if (res != 2) fail($sformatf("a wake's load answered %0d before Reset Exit", res));
            if (!rd_bits[1]) fail("the load is not asked");
            host(16'h0011, 0, res);
            prog_on = 1;
            repeat (400000) @(posedge clk);
            if (traps != 1) fail($sformatf("the program ran %0d times", traps));
            if (rd_bits[1]) fail("the load still asked after the program");
            host(16'h00A4, 0, res); if (res != 2) fail($sformatf("then answered %0d", res));
        end
        7: begin
            // Sleep: a flush posted and not served; the state, then the Pocket reads the save itself (0x0080), and only then
            // serves the flush posted before
            prog_d = 20000; lat = lat_r;
            dirty(); posted();
            ask(16'h00A0, 0, 100, res);
            if (res != 2) fail($sformatf("save answered %0d", res));
            read_reg(32'hF800_0044, v); read_win(v, 24'h10_0000, 4096, bad);
            $display("blob read: %0d words wrong", bad); if (bad) fail("the blob read wrong words");
            host(16'h0080, 10, res);
            read_win(32'h6000_0000, 24'h04_0000, 2048, bad);
            $display("0x0080 read: %0d words wrong", bad); if (bad) fail("the Pocket's own save read wrong words");
            serve(d);
            if (!d && (LINK_FIX >> 9 & 1) == 0) fail("the flush was not there");      // (512: withdrawn; the Pocket's own read has saved it)
        end
        8: begin
            // quit: a flush posted and not served; the Pocket reads the save itself (0x0080), then serves the flush
            lat = lat_r;
            dirty(); posted();
            host(16'h0080, 10, res);
            read_win(32'h6000_0000, 24'h04_0000, 2048, bad);
            $display("0x0080 read: %0d words wrong", bad); if (bad) fail("the Pocket's own save read wrong words");
            serve(d);
            if (!d) fail("the flush was not there");
        end
        9: begin
            @(negedge clk74); fc_on = 1; fc_w = 2;
            while (blocks < 5) begin serve(d); repeat (500) @(negedge clk74); end
            posted();                                           // a block's command is there: now the flush comes due
            dirty(); b0 = blocks;
            for (integer n = 0; n < 200 && flushes < 2; n++) begin serve(d); repeat (500) @(negedge clk74); end
            $display("the flush after %0d blocks", flushes < 2 ? -1 : blocks - b0);
            if (flushes != 2 || blocks - b0 > 1) fail("the flush waits for more than one block");
            while (blocks < b0 + 4) begin serve(d); repeat (500) @(negedge clk74); end
            posted(); b0 = blocks;                              // a block's command posted, a Pocket that does not serve it
            prog_d = 20000;
            ask(16'h00A0, 0, 100, res);
            if (res != 2) fail($sformatf("save answered %0d", res));
            read_reg(32'hF800_0044, v); read_win(v, 24'h10_0000, 4096, bad);
            $display("blob read: %0d words wrong", bad); if (bad) fail("the blob read wrong words");
            host(16'h00B0, 0, res);
            serve(d); if (blocks != b0 + 1) fail("the block's command was lost");
            posted(); b0 = blocks;                              // and quit, the same way
            host(16'h0080, 10, res);
            read_win(32'h6000_0000, 24'h04_0000, 2048, bad);
            $display("0x0080 read: %0d words wrong", bad); if (bad) fail("the Pocket's own save read wrong words");
            serve(d); if (blocks != b0 + 1) fail("the block's command was lost");
            repeat (2000) @(negedge clk74); fc_on = 0;
            if (fmarks < blocks || fwords != 1024 * blocks) fail($sformatf("%0d blocks, %0d words, %0d markers", blocks, fwords, fmarks));
        end
        10: begin
            @(negedge clk74); fc_on = 1; fc_w = 2; prog_d = 300000;
            while (blocks < 3) begin serve(d); repeat (500) @(negedge clk74); end
            b0 = blocks; drop_arm = 1;
            ask(16'h00A0, 1, 200, res);
            if (res != 2) fail($sformatf("save answered %0d", res));
            if (!drop_on) fail("no answer seen");
            read_reg(32'hF800_0044, v); read_win(v, 24'h10_0000, 2048, bad);
            read_reg(32'hF800_1000, w); repeat (3000) @(negedge clk74);     // (a look at a register in the middle ends nothing)
            read_win(v + 32'd8192, 24'h10_0800, 2048, d); bad += d;
            read_reg(32'hF800_1000, v);                         // (the Pocket goes on: it looks for a command)
            if (trc) $display("[%0t] the state is read, with the read past its end", $time);
            if (bad) fail("the blob read wrong words");
            // (the last word is read: what is posted from here on is served)
            drop_on = 0; b0 = blocks;
            for (integer n = 0; n < 400 && blocks < b0 + 3; n++) begin serve(d); repeat (500) @(negedge clk74); end
            $display("blocks after the read-out: %0d", blocks - b0);
            if (blocks < b0 + 3) fail("the card is dead after the read-out");
        end
        // 31 (LINK_FIX 16384): a Pocket that serves no command of the core's from a state's request on, and drops for good one it finds posted at the read-out.
        // k=0 the block's command is posted when the state is asked: withdrawn, and served after the read-out; k=1 it is taken up before the request and
        // served while the answer is awaited: the answer waits for its end; k=2 taken up and never ended: the answer comes after the command's time-out
        31: begin
            integer m0; reg [31:0] a, l;
            @(negedge clk74); prog_d = 300000;
            for (integer n = 0; n < 3; n++) begin fc_ask = !fc_ask; b0 = blocks; for (integer i = 0; i < 400 && blocks == b0; i++) begin serve(d); repeat (500) @(negedge clk74); end end
            repeat (20000) @(negedge clk74); m0 = fmarks; fc_ask = !fc_ask;
            posted();
            if (k14 != 0) begin read_reg(32'hF800_1028, a); read_reg(32'hF800_102C, l); write_reg(32'hF800_1000, 32'h6275_0000); end
            drop_arm = 1;
            if (k14 != 1) ask(16'h00A0, 0, k14 == 2 ? 4000 : 200, res);
            else begin
                ask(16'h00A0, 0, 60, res);                      // (1.2 M clocks: the program took 0.3 M)
                if (res != 1) fail($sformatf("answered %0d under a read the Pocket serves", res));
                for (integer n = 0; n < l / 4; n++) begin write_reg(a + 4 * n, n); repeat (20) @(negedge clk74); end
                write_reg(32'hF800_1000, 32'h6F6B_0000);
                for (integer n = 0; n < 200 && res == 1; n++) begin repeat (2000) @(negedge clk74); host(16'h00A0, 0, res); end
                if (fmarks != m0 + 1) fail("the block the Pocket served has no end marker");
            end
            if (res != 2) fail($sformatf("save answered %0d", res));
            if (!drop_on) fail("no answer seen");
            read_reg(32'hF800_0044, v); read_win(v, 24'h10_0000, 4096, bad);
            read_reg(32'hF800_1000, v);
            if (bad) fail("the blob read wrong words");
            drop_on = 0; b0 = blocks;
            if (k14 == 1) fc_ask = !fc_ask;
            for (integer n = 0; n < 4000 && fmarks < m0 + 1 + (k14 == 1); n++) begin serve(d); repeat (500) @(negedge clk74); end
            $display("k=%0d: blocks after the read-out %0d, markers %0d, dropped %b", k14, blocks - b0, fmarks - m0, dropped);
            if (dropped || fmarks != m0 + 1 + (k14 == 1)) fail("the card is dead after the read-out");
        end
        13: begin
            lat = 300;
            for (integer i = 0; i < 90; i++) begin
                integer o1, o2, w0, m0, f0, again;
                w0 = fwords; m0 = fmarks; f0 = flushes;
                o1 = i < 24 ? i : $urandom % (i % 3 == 0 ? 260000 : 6000); again = i % 2; o2 = 1 + $urandom % (i % 5 == 0 ? 200000 : 5000);
                fork
                    dirty();
                    begin repeat (o1) @(negedge clk74); fc_ask = !fc_ask; end
                    if (again) begin repeat (o2) @(negedge clk74); dirty(); end
                    for (integer n = 0; n < 4000 && (fmarks == m0 || flushes == f0 || u_host.sv_pend || u_host.tst != 0 || n < 300 + (o1 + o2) / 200); n++) begin serve(d); repeat (200) @(negedge clk74); end
                join
                if (fmarks != m0 + 1 || fwords != w0 + 1024) fail($sformatf("request %0d clocks after the save write: %0d markers, %0d words", o1, fmarks - m0, fwords - w0));
                if (flushes == f0 || t_fl <= t_dirty) fail($sformatf("the save's last write not flushed (%0d flushes)", flushes - f0));
            end
            $display("requests came in the host's states (bits) %b, flushes %0d, blocks %0d", st_req, flushes, blocks);
            if ((st_req & 6'b110011) != 6'b110011) fail("a state of the flush without a request");
        end
        14: begin
            integer m0, f0, w, t0;
            for (integer n = 0; n < 300; n++) begin serve(d); repeat (200) @(negedge clk74); end      // (the start's 0140 and the flush before the cases: done)
            f0 = flushes; fl_err = k14 == 1; bk_err = k14 == 2 ? 1 : k14 == 5 ? 1000 : 0; lat = k14 == 0 ? 14850000 : 300; em0 = u_host.f_errors;
            drop_on = k14 == 3; dirty();
            repeat (40) @(negedge clk74);                       // the block is asked for as the flush is under way
            for (integer i = 0; i < 4; i++) begin
                m0 = fmarks; w = fwords; t0 = cyc; fc_ask = !fc_ask;
                if (k14 == 4 && i == 0) begin
                    while (flushes == f0) begin serve(d); repeat (200) @(negedge clk74); end
                    drop_on = 1;
                end
                for (integer n = 0; n < 1000000 && fmarks == m0; n++) begin
                    serve(d); repeat (200) @(negedge clk74);
                    if (dropped && cyc - t0 > 74250 * (LINK_FIX != 0 ? 1000 : 500)) break;       // (with LINK_FIX the lost save write and the lost block each end by a time-out of 0.3 s here)
                end
                $display("k %0d block %0d: %0d marker(s), %0d words, %0d us, errors so far %0d", k14, i, fmarks - m0, fwords - w, (cyc - t0) / 74, u_host.f_errors - em0);
                if (fmarks == m0) begin fail($sformatf("block %0d never answered", i)); break; end
            end
            // (LINK_FIX: a failed save write is made again at the next turn, 0.1 s here)
            for (integer n = 0; n < (LINK_FIX != 0 && k14 == 1 ? 80000 : 200) && !(LINK_FIX != 0 && flushes - f0 >= 2); n++) begin serve(d); repeat (200) @(negedge clk74); end
            $display("k %0d: the save written %0d time(s)", k14, flushes - f0);
            if (k14 == 1 && flushes - f0 < 2) fail("a save write that failed is not made again");
        end
        15: begin
            @(negedge clk74); fc_on = 1; fc_w = 2; prog_d = 60000; lat = lat_r;
            while (blocks < 2) begin serve(d); repeat (500) @(negedge clk74); end
            @(negedge clk74); dirty();
            // the save write is asked for
            v = 0; while (v != 32'h636D_0184) begin
                read_reg(32'hF800_1000, v); if (v != 32'h636D_0184) begin serve(d); repeat (50) @(negedge clk74); end
            end
            write_reg(32'hF800_1000, 32'h6275_0000);            // the save write taken up, then the save state
            host(16'h00A0, 1, res);
            while (!u_ss.fin) @(negedge clk74);
            repeat (3000) @(negedge clk74); drop_arm = 1;
            read_win(32'h6000_0000, 24'h04_0000, 2048, bad); if (bad) fail("the save flush read wrong words");      // the answer waits for this
            write_reg(32'hF800_1000, 32'h6F6B_0000);
            for (integer n = 0; n < 200; n++) begin host(16'h00A0, 0, res); if (res != 1) break; serve(d); repeat (2000) @(negedge clk74); end
            if (res != 2) fail($sformatf("save answered %0d", res));
            read_reg(32'hF800_0044, v); read_win(v, 24'h10_0000, 4096, bad);
            if (bad) fail("the blob read wrong words");
            read_reg(32'hF800_1000, v);
            if (dropped) fail("a block's command went out between the program and the answer");
            drop_on = 0; b0 = blocks;
            for (integer n = 0; n < 400 && blocks < b0 + 3; n++) begin serve(d); repeat (500) @(negedge clk74); end
            if (blocks < b0 + 3) fail("the card is dead after the read-out");
        end
        16: begin
            for (integer n = 0; n < 60; n++) begin serve(d); repeat (200) @(negedge clk74); end
            prog_on = 0; b0 = fmarks;
            host(16'h00A4, 1, res); repeat (3000) @(negedge clk74);
            fc_ask = !fc_ask;                                   // the DS's boot program needs a block, and polls for it
            again_n = 0; prog_q = k14 >= 2;
            for (integer n = 0; n < 600; n++) begin
                repeat (10000) @(negedge clk74);
                if (k14 != 1) serve(d);
                if (fmarks != b0) prog_on = k14 != 3 || traps < 5;
                if (k14 == 2 && n == 300) begin                 // 40 ms: gone's time is long over, the program still waits
                    if (!lid) fail("no lid closed by the program");
                    prog_q = 0;
                end
                host(16'h00A4, 0, res); if (res != 1) begin if (k14 == 2 && prog_q) fail("the load ended under the program"); break; end
            end
            prog_q = 0; repeat (100) @(posedge clk);
            if (lid) fail("the lid stays closed after the load's answer");
            if (again_n != 0) fail("the card's reads held a second time");
            $display("k %0d: the load answered %0d, traps %0d", k14, res, traps);
            if (res != (k14 == 0 || k14 == 2 ? 2 : 3)) fail("the load's answer");
            for (integer n = 0; n < 4000 && fmarks == b0; n++) begin serve(d); repeat (500) @(negedge clk74); end
            if (fmarks == b0) fail("the DS's block never came");
            // and the next load works
            prog_on = 1; ask(16'h00A4, 1, 100, res); if (res != 2) fail($sformatf("the next load answered %0d", res));
        end
        28: begin
            for (integer n = 0; n < 60; n++) begin serve(d); repeat (200) @(negedge clk74); end
            st = 1; prog_on = 0; b0 = fmarks; res = 1;
            if (k14 == 1) begin fc_ask = !fc_ask; repeat (3000) @(negedge clk74); end
            host(16'h00A4, 1, res);
            if (k14 != 1) fc_ask = !fc_ask;
            for (integer n = 0; n < 600 && (res == 1 || fmarks == b0); n++) begin
                repeat (10000) @(negedge clk74);
                if (res == 1) host(16'h00A4, 0, res);
                if (res != 1) serve(d);
            end
            $display("k %0d: the load answered %0d, the DS's block %0s, traps %0d", k14, res, fmarks != b0 ? "there" : "missing", traps);
            if (res != 2) fail("the wake's load");
            if (fmarks == b0) fail("the DS's block never came");
            if (!rd_bits[1] || traps != 0) fail("the load is not kept for the game");
            st = 0; prog_on = 1; repeat (400000) @(posedge clk);
            if (traps != 1) fail($sformatf("the program ran %0d times", traps));
            if (rd_bits[1]) fail("the load still asked after the program");
            host(16'h00A4, 0, res); if (res != 2) fail($sformatf("then answered %0d", res));
            prog_on = 0; host(16'h00A4, 1, res); if (res != 1) fail($sformatf("a load in a running game answered %0d before the program ran", res));
            prog_on = 1; ask(16'h00A4, 0, 100, res); if (res != 2 || traps != 2) fail($sformatf("then %0d, %0d traps", res, traps));
        end
        30: begin
            // k 0: a state asked right after the game's save. 1: Sleep: then the Pocket reads the save slot itself (0x0080), and its words are right.
            // 2: the save write is posted already. 3: the game goes on writing
            prog_d = 20000; b0 = 0; game_write();
            if (k14 == 2) posted(); else repeat (3000) @(negedge clk74);
            fork
                begin ask(16'h00A0, 0, 400, res); b0 = 1; end
                if (k14 == 3) while (b0 == 0) begin repeat (40000) @(posedge clk); game_write(); end
            join
            d = cyc - req_c;
            $display("k %0d: answered %0d after %0d clocks, %0d save writes posted meanwhile, traps in the game's save %0d", k14, res, d, wrt_n, act_run);
            if (res != 2) fail($sformatf("the state answered %0d", res));
            if (d >= (k14 == 3 ? 1 << 20 : 300000)) fail("the answer came too late for the Pocket");       // (0.16 M clocks; 0.56 M if it waits for the SD card)
            if (wrt_n != 0) fail("a save write posted under the request");
            if (k14 != 3 && act_run != 0) fail("a state in the middle of the game's save");
            b0 = flushes;
            read_reg(32'hF800_0044, v); read_win(v, 24'h10_0000, 4096, bad); if (bad) fail("the blob read wrong words");
            if (flushes != b0) fail("a save write under the read-out");
            read_reg(32'hF800_1000, w);
            if (k14 == 1) begin
                host(16'h0080, 10, res); read_win(32'h6000_0000, 24'h04_0000, 2047, bad); if (bad) fail("the Pocket's own read of the save got wrong words");
            end else begin
                for (integer n = 0; n < 4000 && flushes == b0; n++) begin serve(d); repeat (500) @(negedge clk74); end
                if (flushes == b0) fail("the save write never came");
            end
        end
        29: begin
            // a wake's load asked before Reset Exit (k 0), right at it (1) or later (2), the DS starting; other host commands follow; then the ARM9's
            // vectors are low over several VBlanks, the DS started: the load waits, and the program runs once, as the vectors are back
            prog_on = 0; st = 1; c9rst = 1; hv = 0;
            if (k14 == 0) host(16'h00A4, 1, res);
            if (k14 != 0) host(16'h0011, 0, res);
            if (k14 == 2) begin c9rst = 0; repeat (30) @(posedge clk); hv = 1; repeat (400000) @(posedge clk); end
            if (k14 != 0) host(16'h00A4, 1, res);
            repeat (2000) @(negedge clk74); host(16'h00A4, 0, res);
            if (res != 2) fail($sformatf("the wake's load answered %0d", res));
            if (k14 == 0) host(16'h0011, 0, res);
            host(16'h00B0, 0, res);
            c9rst = 0; repeat (30) @(posedge clk); hv = 1; repeat (400000) @(posedge clk);
            hv = 0; repeat (400000) @(posedge clk); st = 0; repeat (400000) @(posedge clk);
            if (!rd_bits[1]) fail("the state lost under the program's own vectors");
            if (traps != 0 || trap) fail("a trap for a program with its own vectors");
            hv = 1; prog_on = 1; repeat (400000) @(posedge clk);
            if (traps != 1) fail($sformatf("the program ran %0d times", traps));
            if (rd_bits[1]) fail("the load still asked after the program");
            ask(16'h00A0, 1, 100, res);
            if (res != 2 || traps != 2) fail($sformatf("then: save answered %0d, %0d traps", res, traps));
            // a held load the DS never takes: a save asked meanwhile is refused at once, and the next one works
            prog_on = 0; st = 1; repeat (100) @(posedge clk); host(16'h00A4, 1, res); repeat (2000) @(negedge clk74); st = 0; hv = 0; repeat (400000) @(posedge clk);
            if (!rd_bits[1]) fail("the second held load is gone");
            ask(16'h00A0, 1, 100, res); if (res != 3) fail($sformatf("a save under a held load answered %0d, not refused", res));
            hv = 1; prog_on = 1; ask(16'h00A0, 1, 100, res);
            if (res != 2 || traps != 3) fail($sformatf("then: save answered %0d, %0d traps", res, traps));
        end
        17: begin
            integer w17; w17 = 0;
            for (integer n = 0; n < 60; n++) begin serve(d); repeat (200) @(negedge clk74); end
            dirty(); posted();
            read_reg(32'hF800_1000, v); if (v != 32'h636D_0184) fail("no save write there");
            write_reg(32'hF800_1000, 32'h6275_0000);            // taken up, and never finished
            host(k14 ? 16'h00A4 : 16'h00A0, 1, res);
            for (integer n = 0; n < 1500; n++) begin repeat (20000) @(negedge clk74); host(k14 ? 16'h00A4 : 16'h00A0, 0, res); w17 = n; if (res != 1) break; end
            $display("k %0d: answered %0d after %0d x 20000 clocks", k14, res, w17);
            if (res != 2) fail("a save write never finished keeps the save state open");
            if (w17 < 2 * 1024 * 7425 / 20000 - 8) fail("a save write given up before two turns (2 s): the Pocket may be that slow");
            if (!k14) begin read_reg(32'hF800_0044, v); read_win(v, 24'h10_0000, 4096, bad); if (bad) fail("the blob read wrong words"); end
            host(16'h00B0, 0, res); b0 = flushes;
            for (integer n = 0; n < 60000 && flushes == b0; n++) begin serve(d); repeat (500) @(negedge clk74); end
            if (flushes == b0) fail("the save write is not made again");
        end
        25: begin
            integer stop; stop = k14 == 3 ? 0 : 1280;           // (word 256 of 512, as the card's 0x61C00)
            for (integer n = 0; n < 60; n++) begin serve(d); repeat (200) @(negedge clk74); end
            if (k14 == 1) host(16'h0080, 10, res);
            else begin dirty(); posted(); write_reg(32'hF800_1000, 32'h6275_0000); repeat (2000) @(negedge clk74); end
            if (stop != 0) read_part(32'h6000_0000, 0, stop);
            host(16'h00A0, 1, res);
            for (integer n = 0; n < 1500; n++) begin repeat (20000) @(negedge clk74); host(16'h00A0, 0, res); if (res != 1) break; end
            $display("k %0d: answered %0d", k14, res); if (res != 2) fail("no state");
            read_reg(32'hF800_0044, v);
            if (k14 != 2) begin
                read_part(32'h6000_0000, stop, 2048);
                if (k14 != 1) write_reg(32'hF800_1000, 32'h6F6B_0000);
                for (integer n = stop, c = 0; n < 2048 && c < 6; n++, c++)
                    if (got[n] !== mem(24'h04_0000 + n)) for (integer j = 0; j < 4096; j++) if (got[n] === mem(24'h10_0000 + j)) $display("  save word %0d is the state's word %0d", n, j);
                check("the save read around the answer", 24'h04_0000, 2048, bad);
                repeat (20000) @(negedge clk74);
            end
            read_part(v, 0, 4096); check("the state", 24'h10_0000, 4096, bad);
            if (k14 != 1) begin
                b0 = flushes; host(16'h00B0, 0, res); game_write();
                for (integer n = 0; n < 60000 && flushes == b0; n++) begin serve(d); repeat (500) @(negedge clk74); end
                if (flushes == b0) fail("no save write after it");
            end
        end
        26: begin
            // what else a Pocket may do between a save state's answer and its read-out. +k=0: its own read of the save (0x0080) from start to end;
            // 1: a save write stopped in the middle ends, then 0x0080, then the state; 2: that save write's rest and the state with no pause between;
            // 3: 0x0080 only started, the state, the save; 4: a save write posted and never taken up, 0x0080, the state
            for (integer n = 0; n < 60; n++) begin serve(d); repeat (200) @(negedge clk74); end
            if (k14 == 1 || k14 == 2 || k14 == 4) begin dirty(); posted(); end
            if (k14 == 1 || k14 == 2) begin write_reg(32'hF800_1000, 32'h6275_0000); repeat (2000) @(negedge clk74); read_part(32'h6000_0000, 0, 1280); end
            host(16'h00A0, 1, res);
            for (integer n = 0; n < 1500; n++) begin repeat (20000) @(negedge clk74); host(16'h00A0, 0, res); if (res != 1) break; end
            $display("k %0d: answered %0d", k14, res); if (res != 2) fail("no state");
            read_reg(32'hF800_0044, v);
            if (k14 == 3) begin host(16'h0080, 10, res); read_part(v, 0, 4096); check("the state", 24'h10_0000, 4096, bad); end
            if (k14 == 1 || k14 == 2) begin read_part(32'h6000_0000, 1280, 2048); if (k14 == 1) begin write_reg(32'hF800_1000, 32'h6F6B_0000); repeat (20000) @(negedge clk74); end end
            if (k14 != 2) begin host(16'h0080, 10, res); read_part(32'h6000_0000, 0, 2048); end
            check("the save", 24'h04_0000, 2048, bad);
            if (k14 != 2) repeat (20000) @(negedge clk74);
            read_part(v, 0, 4096); check("the state", 24'h10_0000, 4096, bad);
        end
        27: begin
            // Sleep with no save going on, in every order the Pocket may use: what of its own reads of the slots (0x0080) comes before the request (+k's
            // bits 2:0), between the answer and the state (5:3), after the state's first half (8:6), after the state (11:9); in each: 1 the touch points
            // (4 words), 2 the save, 4 the GBA save, asked for and never read. +over=N: N words read past each slot's end (default 1), +short=N: the
            // save's last N words not read, +quick: no pause between, +twice: the state read out a second time
            integer over, short_, half; bit quick; over = 1; short_ = 0; void'($value$plusargs("over=%d", over)); void'($value$plusargs("short=%d", short_)); quick = $test$plusargs("quick");
            for (integer n = 0; n < 60; n++) begin serve(d); repeat (200) @(negedge clk74); end
            half = k14 >> 6 & 7 ? 2048 : 0;
            slots(k14 & 7, over, short_, quick);
            host(16'h00A0, 1, res);
            for (integer n = 0; n < 1500; n++) begin repeat (20000) @(negedge clk74); host(16'h00A0, 0, res); if (res != 1) break; end
            if (res != 2) fail($sformatf("no state: answered %0d", res));
            slots(k14 >> 3 & 7, over, short_, quick);
            read_reg(32'hF800_0044, v);
            if (half != 0) begin read_part(v, 0, half); check("the state's first half", 24'h10_0000, half, bad); slots(k14 >> 6 & 7, over, short_, quick); end
            read_part(v, half, 4096); for (integer n = 0; n < half; n++) got[n] = mem(24'h10_0000 + n);
            check("the state", 24'h10_0000, 4096, bad);
            if ($test$plusargs("twice")) begin read_part(v, 0, 4096); check("the state once more", 24'h10_0000, 4096, bad); end
            slots(k14 >> 9 & 7, over, short_, quick);
        end
        12: begin
            // a read-out the Pocket gives up half-way, with nothing after it: the card must come back by the time-out
            @(negedge clk74); fc_on = 1; fc_w = 2; prog_d = 100000;
            while (blocks < 3) begin serve(d); repeat (500) @(negedge clk74); end
            ask(16'h00A0, 1, 200, res);
            if (res != 2) fail($sformatf("save answered %0d", res));
            read_reg(32'hF800_0044, v); read_win(v, 24'h10_0000, 2000, bad); b0 = blocks;
            for (integer n = 0; n < 12000 && blocks < b0 + 3; n++) begin serve(d); repeat (500) @(negedge clk74); end
            $display("blocks after the read-out given up: %0d", blocks - b0);
            if (blocks < b0 + 3) fail("the card is dead after a read-out given up");
        end
        11: begin
            @(negedge clk74); fc_on = 1; fc_w = 2; prog_d = 100000;
            while (blocks < 3) begin serve(d); repeat (500) @(negedge clk74); end
            // a save whose program waits for the game: its blocks go on
            prog_on = 0; b0 = blocks;
            ask(16'h00A0, 1, 6, res);
            if (blocks < b0 + 2) fail("the game's blocks held before the save's program");
            prog_on = 1; ask(16'h00A0, 1, 200, res);
            if (res != 2) fail($sformatf("save answered %0d", res));
            read_reg(32'hF800_0044, v); read_win(v, 24'h10_0000, 4096, bad);
            for (integer n = 0; n < 40; n++) begin serve(d); repeat (500) @(negedge clk74); end
            // the load: a block on its way ends first, then nothing until the answer
            while (commands.targ_st == 2'd1) serve(d);
            host(16'h00A4, 1, res); drop_on = 1;
            for (integer n = 0; n < 100; n++) begin repeat (20000) @(negedge clk74); host(16'h00A4, 0, res); if (res != 1) break; end
            if (res != 2) fail($sformatf("load answered %0d", res));
            drop_on = 0; b0 = blocks;
            for (integer n = 0; n < 400 && blocks < b0 + 3; n++) begin serve(d); repeat (500) @(negedge clk74); end
            $display("blocks after the load: %0d", blocks - b0);
            if (blocks < b0 + 3) fail("the card is dead after the load");
        end
        5: begin
            k1 = 1;
            host(16'h00A4, 1, res);
            repeat (300000) @(posedge clk);
            if (traps != 0) fail("a load trapped in the card's KEY1 start-up");
            k1 = 0;
            ask(16'h00A4, 1, 100, res);
            if (res != 2 || traps != 1) fail($sformatf("load answered %0d, %0d traps", res, traps));
        end
        18: begin
            // the DS has switched itself off, a restart follows: a request stays asked and starts no program until then
            off = 1;
            host(16'h00A0, 1, res);
            repeat (300000) @(posedge clk);
            if (traps != 0) fail("a save trapped after the DS switched itself off");
            if (!rd_bits[0]) fail("the save is not asked any more");
            off = 0;
            ask(16'h00A0, 1, 100, res);
            if (res != 2 || traps != 1) fail($sformatf("save answered %0d, %0d traps", res, traps));
        end
        19: begin
            // a program with its own exception vectors: a save and a load are refused, nothing is trapped, the next request works
            hv = 0;
            ask(16'h00A0, 1, 100, res);
            if (res != 3) fail($sformatf("save answered %0d, not refused", res));
            ask(16'h00A4, 1, 100, res);
            if (res != 3) fail($sformatf("load answered %0d, not refused", res));
            if (traps != 0 || trap) fail("a trap for a program with its own vectors");
            hv = 1;
            repeat (2000) @(negedge clk74);
            ask(16'h00A0, 1, 100, res);
            if (res != 2 || traps != 1) fail($sformatf("then: save answered %0d, %0d traps", res, traps));
        end
        20: begin
            // a wake: the load is answered before Reset Exit, and the ARM9 stays in reset, its vectors at 0, for some VBlanks more
            prog_on = 0; c9rst = 1; hv = 0;
            ask(16'h00A4, 0, 50, res);
            if (res != 2) fail($sformatf("a wake's load answered %0d before Reset Exit", res));
            host(16'h0011, 0, res);
            repeat (400000) @(posedge clk);
            if (!rd_bits[1]) fail("the wake's load is not asked any more");
            c9rst = 0; repeat (30) @(posedge clk); hv = 1; repeat (3000) @(posedge clk);
            prog_on = 1;
            repeat (400000) @(posedge clk);
            if (traps != 1) fail($sformatf("the program ran %0d times", traps));
            if (rd_bits[1]) fail("the load still asked after the program");
        end
        21: begin
            prog_d = 20000;
            ask(16'h00A0, 1, 100, res); if (res != 2) fail($sformatf("save answered %0d", res));
            read_reg(32'hF800_0044, v); read_win(v, 24'h10_0000, 1000, bad);
            dirty(); repeat (3000) @(negedge clk74);
            host(16'h00B0, 0, res);                             // the menu opened in the middle
            repeat (3000) @(negedge clk74);
            read_win(v + 32'd4000, 24'h10_0000 + 24'd1000, 3096, d); bad += d;
            $display("blob read: %0d words wrong", bad); if (bad) fail("the blob read wrong words");
            read_reg(32'hF800_1000, w);
            posted(); serve(d); if (flushes != 2) fail("no save write after the read-out");
            ask(16'h00A0, 1, 100, res);                         // again, and no host command at all after it
            read_reg(32'hF800_0044, v); read_win(v, 24'h10_0000, 4096, bad); if (bad) fail("the second blob read wrong words");
            read_reg(32'hF800_1000, w);
            dirty(); posted(); serve(d); if (flushes != 3) fail("no save write until a host command comes");
        end
        22: begin
            prog_d = 20000; b0 = 0;
            game_write();
            fork
                begin repeat (3000) @(negedge clk74); ask(16'h00A0, k14 != 1 && k14 != 3, 400, res); b0 = 1; end
                if (k14 == 2) while (b0 == 0) begin repeat (40000) @(posedge clk); game_write(); end
            join
            $display("answered %0d after %0d save writes (the program ran at %0d)", res, flushes, fl_run);
            if (res != 2) fail($sformatf("save answered %0d", res));
            if (k14 == 0 && (LINK_FIX >> 13 & 1) == 0 && fl_run != 2) fail("the program ran before the save was on the SD card");
            read_reg(32'hF800_0044, v); read_win(v, 24'h10_0000, 1000, bad);
            if (k14 == 3) begin serve(d); $display("in the middle of the read-out: %0d save writes there", d); end
            read_win(v + 32'd4000, 24'h10_0000 + 24'd1000, 3096, d); bad += d; if (bad) fail("the blob read wrong words");
            read_reg(32'hF800_1000, w);
            if (k14 != 0) begin b0 = flushes; for (integer n = 0; n < 4000 && flushes == b0; n++) begin serve(d); repeat (500) @(negedge clk74); end
                if (flushes == b0) fail("the save write never came"); end
        end
        23: begin
            prog_on = 0;
            ask(16'h00A0, 1, 400, res); if (res <= 2) fail($sformatf("a save state no program takes answered %0d", res));
            prog_on = 1; prog_d = 20000;
            dirty(); posted(); serve(d); if (flushes != 2) fail("no save write after the error");
            ask(16'h00A0, 1, 100, res); if (res != 2) fail($sformatf("then answered %0d", res));
            read_reg(32'hF800_0044, v); read_win(v, 24'h10_0000, 4096, bad); if (bad) fail("the blob read wrong words");
        end
        24: begin                                               // the program starts just before 2^TS and answers after it; a save write due in the read-out
            prog_on = 0; prog_d = 200000;
            fork
                begin repeat (4150000) @(negedge clk74); prog_on = 1; end
                ask(16'h00A0, 1, 400, res);
            join
            if (res != 2) fail($sformatf("save answered %0d", res));
            dirty(); repeat (3000) @(negedge clk74);
            read_reg(32'hF800_0044, v); read_win(v, 24'h10_0000, 4096, bad); if (bad) fail("the blob read wrong words");
            read_reg(32'hF800_1000, w);
            posted(); serve(d); if (flushes < 2) fail("no save write after the read-out");
        end
        6: begin
            repeat (20) @(posedge clk); rst = 0; rst74 = 0;
            for (integer n = 0; n < 400000; n++) begin
                @(posedge clk);
                io_req <= 0;
                case ($urandom % 64)
                0, 1: begin io_req <= 1; io_cpu <= $urandom; io_be <= $urandom; io_addr <= 22'h0003C7; io_wdata <= $urandom & 32'h0FFF_FFFF; end
                2: begin io_req <= 1; io_cpu <= $urandom; io_be <= 4'h2; io_addr <= 22'h0000C0; io_wdata <= $urandom % 2 ? 32'hC000 : $urandom; end
                3: wake7 <= $urandom;
                4: vbl6 <= 1;
                5: vbl6 <= 0;
                endcase
            end
        end
        endcase
        $display("%0s", fails ? "SSIO FAIL" : "SSIO PASS");
        $finish;
    end
    // case 6: the Pocket's requests as the bridge sends them (a level until the ack), at random; every output compared. Most
    // of them come a few clocks after the answer before (the DS's done must not answer the next request)
    initial if (tcase == 6) forever begin
        if ($urandom % 8 == 0) repeat ($urandom % 30000) @(negedge clk74);
        else begin while (o_busy) @(negedge clk74); repeat ($urandom % 40) @(negedge clk74); end
        if ($urandom % 2) o_start = 1; else o_load = 1;
        @(negedge clk74); while (!o_ack) @(negedge clk74);
        o_start = 0; o_load = 0;
    end
    integer diffs = 0;
    always @(posedge clk74) if (tcase == 6 && !rst74 && {sst_ack, sst_busy, sst_ok, sst_err, ss_pages, ss_run} !== {o_ack, o_busy, o_ok, o_err, o_pages, o_rd_run}) begin
        diffs++; if (diffs < 4) $display("[%0t] clk_74a outputs differ", $time); fails++; end
    // (the lid: opened when no request and no program is left, which the version before did not do; only this traffic's writes without a request
    // show it)
    reg x_lid = 0;
    always @(posedge clk) begin
        if (io_req && io_addr == 22'h0003C7 && io_be[1]) x_lid <= io_wdata[15];
        if (!u_old.ask && !u_old.run || rst) x_lid <= 0;
    end
    always @(posedge clk) if (tcase == 6 && !rst && {rd_bits, trap, lid, mode, page, gxpage} !== {o_rd_bits, o_trap, x_lid, o_mode, o_page, o_gxpage}) begin
        diffs++; if (diffs < 4) $display("[%0t] DS outputs differ", $time); fails++; end
    // (case 6 drives nds_ss's own request inputs through the bridge's wires: the bench forces them to old_ss's)
    initial if (tcase == 6) begin force ss_start = o_start; force ss_load = o_load; force reset_n = 1'b1; end
endmodule
