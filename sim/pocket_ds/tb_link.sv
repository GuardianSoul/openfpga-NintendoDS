// Card commands the Pocket answers late, twice, half, with an error or never (nds_apf_host LINK_FIX, docs/state-import.md "Card reads that get
// no answer"): the real chain core_bridge_cmd_lean, nds_apf_host, nds_save_read, nds_dcfifo between a model of the Pocket and one of the ROM
// cache's firmware. The Pocket does one thing at a time, over the bridge; it keeps a command's parameters from when it took it up, whatever the
// core does since. The firmware asks for one block after another, after an error the same one or another one into the same slot. Checked:
//   a block whose marker says good has all its words, and no word goes into the slot of a good one after that
//   the game's saves: once everything is quiet, the file on the card is the save as the game last wrote it
//   the GBA save's load (now and then a block of slot 14): it counts as loaded only if its marker says so (else the flush would write over the file)
//   a save write that failed is made again soon, however busy the link is
//   nothing waits for ever: every block gets there, and a command ends within 12 s of the host's clock whatever the Pocket does (a save write
//   before it may time out first). A restart of the DS (core_top_ds PWR_RESTART) waits for that, with the host and the cache running on
//   link_test.py runs it, with planted bugs. +n=BLOCKS +verilator+seed+S +p=PERCENT of commands answered badly +stall=1 the SDRAM side stands still at times +stop=1 end at the first error +file=1 check the file without LINK_FIX 2 too
`timescale 1ps/1ps
`default_nettype none
module tb_link #(parameter integer LINK_FIX = 31, SAVE_DRY = 0);
    wire sv_dry;
    reg clk = 0, clkb = 0;
    always #6734 clk = !clk;
    always #5000 clkb = !clkb;
    reg rst = 1;
    reg [31:0] bridge_addr = 0, bridge_wr_data = 0; reg bridge_rd = 0, bridge_wr = 0;
    wire [31:0] cmd_rd, save_rd, bridge_rd_data;
    wire allc, tgt_read, tgt_write, tgt_get, tgt_open, tgt_ack, tgt_done, tgt_sv, tgt_abort, sv_start, sv_ready, sv_nm, sv_g, save_sel, dt_wren, dt_hold;
    wire [3:0] tgt_live; wire [2:0] tgt_err; wire [9:0] dt_addr; wire [31:0] dt_data, dt_q, tgt_offset, tgt_bridge, tgt_length;
    reg sv_dirty = 0;
    wire f_wr, f_full, f_ovf; wire [56:0] f_data;
    reg fc_recv = 0; reg [17:0] fc_b = 0; reg [1:0] slot = 0; reg [14:0] fc_l = 15'd4096;
    localparam SAVE_B = 2048;                       // the save's words
    core_bridge_cmd_lean #(.DT_SDP(1)) commands (.clk(clk), .reset_n(), .bridge_endian_little(1'b0), .bridge_addr(bridge_addr), .bridge_rd(bridge_rd),
        .bridge_rd_data(cmd_rd), .bridge_wr(bridge_wr), .bridge_wr_data(bridge_wr_data), .status_boot_done(1'b1), .status_setup_done(1'b1), .status_running(1'b1),
        .dataslot_requestread(), .dataslot_requestread_id(), .dataslot_requestread_ack(1'b1), .dataslot_requestread_ok(1'b1),
        .dataslot_requestwrite(), .dataslot_requestwrite_id(), .dataslot_requestwrite_size(), .dataslot_requestwrite_ack(1'b1),
        .dataslot_requestwrite_ok(1'b1), .dataslot_update(), .dataslot_update_id(), .dataslot_update_size(), .dataslot_allcomplete(allc),
        .rtc_epoch_seconds(), .rtc_date_bcd(), .rtc_time_bcd(), .rtc_valid(), .savestate_supported(1'b0), .savestate_addr(0), .savestate_size(0),
        .savestate_maxloadsize(0), .osnotify_inmenu(), .osnotify_cart(), .host_other(), .savestate_start(), .savestate_start_ack(1'b0),
        .savestate_start_busy(1'b0), .savestate_start_ok(1'b0), .savestate_start_err(1'b0), .savestate_load(), .savestate_load_ack(1'b0),
        .savestate_load_busy(1'b0), .savestate_load_ok(1'b0), .savestate_load_err(1'b0),
        .target_dataslot_read(tgt_read), .target_dataslot_write(tgt_write), .target_dataslot_getfile(tgt_get), .target_dataslot_openfile(tgt_open),
        .target_dataslot_ack(tgt_ack), .target_dataslot_done(tgt_done), .target_dataslot_err(tgt_err), .target_abort(tgt_abort), .target_live(tgt_live),
        .target_dataslot_id(tgt_sv ? 16'd10 : 16'd1), .target_dataslot_slotoffset(tgt_offset), .target_dataslot_bridgeaddr(tgt_bridge),
        .target_dataslot_length(tgt_length), .target_buffer_param_struct(32'h6000_0000), .target_buffer_resp_struct(tgt_bridge),
        .datatable_addr(dt_addr), .datatable_wren(dt_wren), .datatable_data(dt_data), .datatable_q(dt_q), .datatable_hold(dt_hold));
    nds_apf_host #(.FC_RAM(1), .LOG_POS(4), .PASS_A(0), .SAVE_FLUSH(1), .SAVE_POS(6), .SAVE_BASE_W(24'h04_0000), .GBA_ID(13), .LINK_FIX(LINK_FIX), .SV_SLOW(2), .SV_DRY(SAVE_DRY),
                   .MS_CLOCKS(500)) host (.clk(clk), .reset(rst), .allcomplete(allc),          // (150 times as fast: a time-out is 14 to 21 ms)
        .sv_dirty(sv_dirty), .sv_hold(1'b0), .sv_ready(sv_ready), .sv_dry(sv_dry), .sv_start(sv_start), .tgt_write(tgt_write), .tgt_sv(tgt_sv),
        .bridge_wr(bridge_wr), .bridge_addr(bridge_addr), .bridge_wr_data(bridge_wr_data), .save_type(3'd2), .save_loaded(), .save_info(), .save_bytes(),
        .dt_addr(dt_addr), .dt_wren(dt_wren), .dt_data(dt_data), .dt_q(dt_q), .dt_hold(dt_hold),
        .tgt_read(tgt_read), .tgt_offset(tgt_offset), .tgt_bridge(tgt_bridge), .tgt_length(tgt_length), .tgt_ack(tgt_ack), .tgt_done(tgt_done), .tgt_err(tgt_err),
        .tgt_get(tgt_get), .tgt_open(tgt_open), .sv_g(sv_g), .gba_dirty(1'b0), .f_wr(f_wr), .f_data(f_data), .fc_recv(fc_recv), .fc_hold(1'b0),
        .fc_data({fc_l, 2'b00, fc_b, 12'd0, 3'd1, 70'd0}), .bridge_rd(bridge_rd), .tgt_live(tgt_live), .tgt_abort(tgt_abort), .sv_nm(sv_nm), .f_full(f_full),
        .fc_slot({12'd0, slot}), .sizes_valid(), .gba_loaded(), .rom_size(), .bios9_size(), .bios7_size(), .fw_size(), .crc9(), .crc7(), .crcfw(), .load_jumps(),
        .load_words(), .a_state(), .a_crc(), .a_sig(), .a_words(), .a_ms(), .a_cmds(), .a_errors(), .a_jumps(), .f_cmds(), .f_errors(), .ms());
    wire mv; reg mr = 0, rv = 0; wire [23:0] ma; reg [31:0] md = 0;
    nds_save_read #(.BASE_W(24'h04_0000), .SLOT_ID(16'd10), .THREE(1), .DRY(SAVE_DRY != 0)) save_read (.dry(sv_dry), .clk(clk), .reset(rst), .rq(1'b0), .rq_id(16'd0), .rq_ack(),
        .fnm(sv_nm), .fl(sv_start), .flg(sv_g), .fl3(1'b0), .ready(sv_ready), .words(19'(SAVE_B)), .bridge_rd(bridge_rd), .bridge_addr(bridge_addr),
        .selected(save_sel), .bridge_data(save_rd), .clk_bus(clkb), .reset_bus(rst), .m_valid(mv), .m_addr(ma), .m_ready(mr), .m_rvalid(rv), .m_rdata(md));
    assign bridge_rd_data = save_sel ? save_rd : cmd_rd;

    integer errors = 0, nb = 200, pbad = 40, stall = 0, chk = 0, stop = 0, svbad = 0, svb0 = 0;
    // +svbad=N: the game saves once, and the first N save writes fail (an error or no answer): the save must be written all the same
    initial begin void'($value$plusargs("svbad=%d", svbad)); svb0 = svbad; end
    initial void'($value$plusargs("stop=%d", stop));
    initial begin void'($value$plusargs("n=%d", nb)); void'($value$plusargs("p=%d", pbad)); void'($value$plusargs("stall=%d", stall)); void'($value$plusargs("file=%d", chk)); end
    task automatic err(input string s); errors++; if (errors < 12) $display("[%0t us] ERROR %0s", $time / 1000000, s); if (stop != 0) finish_up(); endtask
    function automatic [31:0] hash(input [31:0] a); hash = (a ^ 32'h5bd1_e995) * 32'h9E37_79B1; endfunction

    // ---------------- the SDRAM: the save, version by version; the FIFO's far end ----------------
    reg [31:0] save [0:SAVE_B-1];
    integer ver = 0;
    initial for (integer i = 0; i < SAVE_B; i++) save[i] = hash(i);
    integer mst = 0, mw = 0; reg [23:0] la;
    always @(posedge clkb) begin
        mr <= 0; rv <= 0;
        if (mst == 0 && mv && !mr) begin mr <= 1; la = ma; mst = 1; mw = $urandom % 12; end
        else if (mst == 1) begin if (mw == 0) begin rv <= 1; md <= la[23:11] == 13'h80 ? save[la[10:0]] : hash({8'd0, la}); mst = 0; end else mw--; end
    end
    wire q_v; reg q_rd = 0; wire [56:0] q_d;
    nds_dcfifo #(.W(57), .A(6)) wfifo (.wclk(clk), .wreset(rst), .wr(f_wr), .wdata(f_data), .full(f_full), .wempty(), .wfill(), .wpcnt(), .overflow(f_ovf),
        .rclk(clkb), .rd(q_v && q_rd), .valid(q_v), .rdata(q_d));
    reg [31:0] mem [0:4095]; reg good [0:3]; reg [17:0] own [0:3];
    integer marks = 0, st_n = 0, stalls = 0; reg [2:0] mk_err = 0;
    // the ROM cache's view (nds_cart_scpu PART, cache.c EARLY): from the block's word 3 on, a word 3 of a group lets the groups before its own
    // be read, and the last word lets the whole block be marked as cached, the marker not yet here. Those words must be the block's
    integer pt_q = 0, pt_bad = 0, pt_mk = -1; reg pt_on = 0; reg [7:0] pt_n = 0;
    task automatic part_chk(input reg [1:0] s, input integer from, input integer to);
        for (integer i = from; i < to; i++) if (mem[{s, 10'(i)}] !== hash({2'b00, own[s], 12'd0} + 4 * i)) begin
            pt_bad++; if (pt_bad == 1) err($sformatf("word %0d of block %0d is read while the block lands, and it never landed", i, own[s])); end
    endtask
    initial for (integer i = 0; i < 4; i++) good[i] = 0;
    always @(posedge clkb) begin
        if (st_n > 0) st_n <= st_n - 1; else if (stall != 0 && $urandom % 40000 == 0) begin st_n <= 4000 + $urandom % 40000; stalls <= stalls + 1; end
        q_rd <= st_n == 0 && $urandom % 4 != 0;
        if (q_v && q_rd) begin
            if (q_d[56]) begin marks <= marks + 1; mk_err <= q_d[2:0]; end
            else if (q_d[55:44] == 12'h400) begin
                mem[q_d[43:32]] = q_d[31:0];
                if (q_d[43:42] == slot && own[slot] < 18'h38000 && fc_l == 15'd4096) begin
                    if (pt_mk != marks || q_d[41:32] == 0) begin pt_mk = marks; pt_on = 0; pt_n = 0; end
                    if (q_d[41:32] == 10'd3) pt_on = 1;
                    if (pt_on && q_d[33:32] == 2'd3) begin part_chk(slot, 4 * pt_n, 4 * q_d[41:34]); pt_q = pt_q + 1; pt_n = q_d[41:34]; end
                    if (q_d[41:32] == 10'd1023) part_chk(slot, 0, 1024);
                end
                if (good[q_d[43:42]]) err($sformatf("a word into slot %0d, which holds block %0d", q_d[43:42], own[q_d[43:42]]));
            end
        end
    end

    // ---------------- the Pocket ----------------
    integer fews = 0, aborts = 0, kinds [0:7];
    initial for (integer i = 0; i < 8; i++) kinds[i] = 0;
    always @(posedge clk) if (tgt_abort) aborts <= aborts + 1;
    task automatic wreg(input [31:0] a, input [31:0] d); @(negedge clk); bridge_addr = a; bridge_wr_data = d; bridge_wr = 1; @(negedge clk); bridge_wr = 0; repeat (15) @(negedge clk); endtask
    task automatic rreg(input [31:0] a, output [31:0] d); @(negedge clk); bridge_addr = a; bridge_rd = 1; repeat (4) @(negedge clk); bridge_rd = 0; repeat (12) @(negedge clk); d = bridge_rd_data; endtask
    reg [31:0] file [0:SAVE_B-1];
    typedef struct packed { reg [15:0] c; reg [31:0] off, addr, len; } cmd_t;
    task automatic get(output cmd_t c, output reg is);
        reg [31:0] s; rreg(32'hF800_1000, s); is = s[31:16] == 16'h636D; c.c = s[15:0];
        if (is) begin rreg(32'hF800_1024, c.off); rreg(32'hF800_1028, c.addr); rreg(32'hF800_102C, c.len); end
    endtask
    // words from..to of the command's transfer: a read's into the core, a save write's into the file
    task automatic words(input cmd_t c, input integer from, input integer to);
        reg [31:0] v;
        for (integer i = from; i < to; i++)
            if (c.c == 16'h0184) begin rreg(c.addr + 4 * i, v); file[i] = v; if (i % 256 == 255) rreg(c.addr + 4 * i + 4, v); end
            else wreg(c.addr + 4 * i, hash(c.off + 4 * i));
    endtask
    task automatic gone(input integer a0);          // wait until the core has withdrawn the command (or, without LINK_FIX, a while)
        for (integer i = 0; i < 4000000 && aborts == a0; i++) @(negedge clk);
    endtask
    reg pocket_idle = 0, pk_sv = 0;                 // (pk_sv: a save write is in the Pocket's hands)
    initial begin : pocket
        cmd_t c, c2; reg is, is2; integer k, n, m, a0;
        repeat (20) @(negedge clk); rst = 0;
        wreg(32'hF800_2000, 32'd1); wreg(32'hF800_2004, 32'h0010_0000); wreg(32'hF800_2030, 32'd10); wreg(32'hF800_2034, 32'd8192);
        wreg(32'hF800_0020, 32'd0); wreg(32'hF800_0000, 32'h434D_008F);
        forever begin
            get(c, is); pocket_idle = !is; pk_sv = is && c.c == 16'h0184;
            if (!is) begin repeat (100 + $urandom % 300) @(negedge clk); end
            else if (c.c == 16'h0140) wreg(32'hF800_1000, 32'h6F6B_0000);
            else begin
                n = (c.len + 3) / 4; a0 = aborts;
                k = $urandom % 100 >= pbad ? 0 : 1 + $urandom % (n > 1 ? 6 : 4); kinds[k]++;
                // (a block of the GBA save that ends "ok" although words are missing: a file shorter than 128 KiB)
                if (svb0 != 0) begin k = 0; if (c.c == 16'h0184 && svbad > 0) begin k = 1 + $urandom % 2; svbad--; end end
                if (pbad != 0 && c.off[29:26] == 4'hE && $urandom % 3 == 0) begin k = 7; fews++; end
                case (k)
                7: begin wreg(32'hF800_1000, 32'h6275_0000); words(c, 0, $urandom % n); wreg(32'hF800_1000, 32'h6F6B_0000); end
                0: begin wreg(32'hF800_1000, 32'h6275_0000); words(c, 0, n); wreg(32'hF800_1000, 32'h6F6B_0000); end
                1: begin wreg(32'hF800_1000, 32'h6275_0000); words(c, 0, $urandom % 2 ? 0 : $urandom % n); wreg(32'hF800_1000, 32'h6F6B_0002); end
                2: gone(a0);                                                                    // never answered
                3: begin gone(a0); repeat ($urandom % 400000) @(negedge clk);                 // answered after it was withdrawn, a new one overwritten or not
                    words(c, 0, n); wreg(32'hF800_1000, 32'h6F6B_0000); end
                4: begin gone(a0); is2 = 0;                                                     // the same, the new one taken up before
                    for (integer i = 0; i < 2000 && !is2; i++) begin get(c2, is2); if (is2 && c2.c == 16'h0184) pk_sv = 1; repeat (200) @(negedge clk); end
                    words(c, 0, n); wreg(32'hF800_1000, 32'h6F6B_0000);
                    if (is2) begin words(c2, 0, c2.len / 4); wreg(32'hF800_1000, 32'h6F6B_0000); end end
                5: begin m = 1 + $urandom % (n - 1); wreg(32'hF800_1000, 32'h6275_0000); words(c, 0, m);     // stands still halfway, then goes on
                    gone(a0); repeat ($urandom % 400000) @(negedge clk); words(c, m, n); wreg(32'hF800_1000, 32'h6F6B_0000); end
                default: begin m = 1 + $urandom % (n - 1); wreg(32'hF800_1000, 32'h6275_0000);                // slow, no fault: twice just under the time-out
                    repeat (900000) @(negedge clk); words(c, 0, m); repeat (900000) @(negedge clk); words(c, m, n);
                    if (aborts != a0) err("a slow answer was withdrawn"); wreg(32'hF800_1000, 32'h6F6B_0000); end
                endcase
            end
        end
    end

    // ---------------- the ROM cache's firmware, and the game's saves ----------------
    // a save write that failed: the blocks that come between the first turn after it and the next try
    reg sv_t = 0; integer sv_b = 0, sv_b_max = 0; reg sv_r = 0;
    always @(posedge clk) begin
        if (host.sv_try == 0 || sv_start || tgt_sv) begin sv_t <= 0; sv_b <= 0; end       // (a turn during the write itself does not count: the core waits for the first after it)
        else begin if (host.turn) sv_t <= 1; if (sv_t && f_wr && f_data[56]) begin sv_b <= sv_b + 1; if (sv_b + 1 > sv_b_max) sv_b_max <= sv_b + 1; end end
        if (LINK_FIX[1] && sv_b > 3 && !sv_r && !host.sv_slow) begin sv_r <= 1; err("a failed save write waits behind more than three blocks"); end
    end
    // the core counts a save as written (nothing pending, no try open) and the Pocket is through with it: the file is the save
    reg chg = 0, fc_d = 0; integer qt = 0, f_chk = 0, f_bad = 0;
    always @(posedge clk) begin
        if (chg || sv_dirty || host.sv_pend || host.sv_try != 0 || tgt_sv || host.tst >= 4 || pk_sv || ver == 0) begin qt <= 0; fc_d <= 0; end
        else if (!fc_d) begin
            qt <= qt + 1;
            if (qt == 3000) begin
                automatic integer w = 0;
                fc_d <= 1; f_chk <= f_chk + 1;
                for (integer i = 0; i < SAVE_B; i++) if (file[i] !== save[i]) w++;
                if (w) begin f_bad <= f_bad + 1; if (LINK_FIX[1] || chk != 0) err($sformatf("save %0d counts as written, but %0d words of the file differ", ver, w)); end
            end
        end
    end
    integer shorts = 0;
    integer done_n = 0, tries = 0, dirt = 0, worst = 0, worst_t = 0;
    initial begin : fw
        integer m0, t, w; reg again;
        wait (!rst); repeat (60000) @(negedge clk);
        while (done_n < nb) begin
            @(negedge clkb); slot = $urandom; good[slot] = 0; fc_b = 1 + $urandom % 131071; tries = 0; fc_l = 15'd4096;
            case ($urandom % 8) 0: fc_b = 18'h38000 + $urandom % 32; 1: begin fc_l = 1 + $urandom % 3; shorts++; end default: ; endcase
            do begin
                @(negedge clkb); m0 = marks; own[slot] = fc_b; tries++;
                @(negedge clk); fc_recv = 1; @(negedge clk); fc_recv = 0;
                for (t = 0; t < 40000000 && marks == m0; t++) @(negedge clk);
                if (marks == m0) begin err($sformatf("block %0d never answered (after %0d good ones)", fc_b, done_n)); finish_up(); end
                if (t > worst_t) worst_t = t;
                if (LINK_FIX[0] && t > 6000000) err($sformatf("block %0d had no answer, not even an error, for %0d ms of the host's clock", fc_b, t / 500));
                again = mk_err != 0;
                if (fc_b >= 18'h38000 && host.sv_wok !== !again) err($sformatf("the GBA save counts as loaded %0d, its marker's error %0d", host.sv_wok, mk_err));
                if (again && $urandom % 3 == 0) begin @(negedge clkb); fc_b = 1 + $urandom % 131071; fc_l = 15'd4096; end        // (a dropped prefetch: another block, the same slot)
            end while (again);
            w = 0; for (integer i = 0; i < (fc_l + 3) / 4; i++) if (mem[{slot, 10'(i)}] !== hash({2'b00, fc_b, 12'd0} + 4 * i)) w++;
            if (w) err($sformatf("block %0d marked good with %0d wrong words", fc_b, w));
            @(negedge clkb); good[slot] = 1; done_n++; if (tries > worst) worst = tries;
            repeat ($urandom % 3 == 0 ? $urandom % 100000 : $urandom % 400) @(negedge clk);
        end
        for (integer i = 0; i < 400 && svbad > 0; i++) repeat (100000) @(negedge clk);
        if (svbad > 0) err($sformatf("the save is given up: %0d more tries would have been needed", svbad + 1));
        // quiet: the file is the save
        pbad = 0; repeat (20) begin repeat (400000) @(negedge clk); end
        w = 0; for (integer i = 0; i < SAVE_B; i++) if (file[i] !== save[i]) w++;
        if (w && (LINK_FIX[1] || chk != 0)) err($sformatf("the file differs from the save in %0d words", w));
        else $display("the file differs from the save in %0d words", w);
        finish_up();
    end
    initial begin : game                                                                        // saves, now and then in two bursts
        wait (!rst); repeat (100000) @(negedge clk);
        while (done_n < nb - 3 && (svb0 == 0 || dirt == 0)) begin
            repeat (200000 + $urandom % 3000000) @(negedge clk);
            chg = 1; ver++; for (integer i = 0; i < 40; i++) begin automatic integer a = $urandom % SAVE_B; save[a] = hash(a + ver * 65536); end
            repeat (3000) @(negedge clk); sv_dirty = 1; @(negedge clk); sv_dirty = 0; dirt++; chg = 0;
        end
    end
    task automatic finish_up();
        $display("%0d blocks good, %0d saves, %0d withdrawn, worst %0d tries, %0d ms, FIFO stalls %0d overflow %0d; answers: right %0d, error %0d, never %0d, late %0d, late and the next %0d, halfway %0d, slow %0d",
                 done_n, dirt, aborts, worst, worst_t / 500, stalls, f_ovf, kinds[0], kinds[1], kinds[2], kinds[3], kinds[4], kinds[5], kinds[6]);
        $display("short blocks %0d, save blocks with too few words %0d, blocks before a save write's next try %0d at most; the file looked at after %0d saves, wrong %0d; groups read while they land %0d, words wrong %0d", shorts, fews, sv_b_max, f_chk, f_bad, pt_q, pt_bad);
        if (errors != 0) $display("LINK FAIL (%0d)", errors); else $display("LINK PASS"); $finish;
    endtask
endmodule
`default_nettype wire
