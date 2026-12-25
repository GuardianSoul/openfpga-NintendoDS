// The card's KEY1 start with the REAL firmware (sw/scpu/cache.c card() on SERV inside nds_cart_scpu K1 = 1), the card
// side (nds_cart R_ASK) as a model: a command waits with k1_q, its bytes on k1_sel/k1_byte, until SERV's answer (write
// 13, [15:12] = 1). Every answer against sim/ds/key1_model.h's (k1_ref.cpp, cmds.hex: the unencrypted start, the
// BIOS's own KEY1 commands from a melonDS trace, more of ours, its A), and after each secure-area block's answer its
// cache slot against the block as the card serves it (sa.hex: a decrypted dump's secure area encrypted back). The
// APF host writes the ROM's blocks into the slots it is asked for. k1_test.py runs it, also with planted bugs.
//   +frames=N: a controls frame every N clocks, pauses before the commands and slow markers, so that the ROM cache's
//   read-ahead has a command under way when a card command comes. The blocks a card command reads are then put out of the
//   cache first, so that it has to fetch while the read-ahead's command is still open (at least three such commands, or it
//   fails), and the words of a block land with its marker, into the slots that stand in the registers by then (nds_apf_host
//   reads them live, fc_slot): a second command sent too early puts the first one's words into its own slot
// +starts=N: the whole start N times, SERV running on (core_top_ds PWR_RESTART), the starts before the last cut after
// +cut=N commands (0: complete); a secure area found encrypted in its slot makes the boot program's copy worthless.
//   +dir=DIR (k1_ref's files) +fw=HEX (SERV's image, words) +rom_size=HEX +slow=N (extra clocks an SDRAM word)
`timescale 1ns/1ps
module tb_k1 #(parameter [1:0] OPTS = 0);
    reg clk = 0, reset = 1;
    always #5 clk = !clk;
    localparam [23:0] FW_W = 24'h2C_0800, NDT_W = 24'h30_0000 - 24'h400, TABLE_W = 24'h30_0000, CACHE_W = 24'h40_0000;
    localparam [23:0] BIOS7_W = 24'h24_0000;
    wire ready, fail, c_ready, r_valid, fc_send, m_valid, m_write, m_quad, dg_wait, rt_we;
    wire [31:0] r_data, m_wdata;
    wire [119:0] fc_data;
    wire [13:0] fc_slot;
    wire [23:0] m_addr;
    wire [3:0] m_be;
    wire [2:0] k1_sel;
    reg [7:0] cb [0:7];
    wire [7:0] k1_byte = cb[k1_sel];
    reg k1_q = 0;
    wire ctl_take;
    reg ctl_pend = 0;
    int frames = 0, fr_n = 0, in_fly = 0, cold = 0;
    initial void'($value$plusargs("frames=%d", frames));
    always @(posedge clk) begin
        fr_n <= fr_n + 1;
        if (ctl_take) ctl_pend <= 0;
        if (frames != 0 && fr_n >= frames) begin fr_n <= 0; ctl_pend <= 1; end
    end
    reg start = 0, fc_busy = 0, mk_valid = 0, m_ready = 0, m_rvalid = 0;
    reg [31:0] m_rdata = 0, rom_size = 0;
    nds_cart_scpu #(.SLOTS(256), .K1(1'b1), .OPTS(OPTS)) cache (.clk, .reset, .start, .rom_size, .ready, .fail,
        .c_valid(1'b0), .c_addr(32'd0), .c_ready, .r_valid, .r_data, .fc_send, .fc_data, .fc_sel(3'd0), .fc_slot, .fc_busy,
        .mk_valid, .mk_err(3'd0), .m_valid, .m_write, .m_quad, .m_addr, .m_wdata, .m_be, .m_ready, .m_rvalid,
        .m_rdata, .stat_clear(1'b0), .tick_ms(1'b0), .st_lookups(), .st_cmds(), .st_blocks(), .st_wait(),
        .dg_wait, .dg_cmd(), .ctl_we1(), .ctl_take(ctl_take), .ctl_sel(), .ctl_pend(ctl_pend),
        .ctl_r0(32'd0), .ctl_pen(1'b0), .rtc_we(rt_we), .k1_q, .k1_sel, .k1_byte);

    // SDRAM (as tb_walk)
    bit [31:0] mem [bit [23:0]];
    function automatic [31:0] rd(input [23:0] a); rd = mem.exists(a) ? mem[a] : 32'd0; endfunction
    int slow = 0;
    int left = 0, lat = 0, mwait = -1, mn = 0;
    reg [23:0] ma = 0;
    always @(posedge clk) begin
        m_ready <= 0; m_rvalid <= 0;
        if (reset) begin left = 0; mwait = -1; end
        else begin
            if (left > 0) begin
                if (lat > 0) lat--;
                else begin m_rvalid <= 1; m_rdata <= rd(ma + mn); mn++; left--; end
            end
            if (m_valid && left == 0 && !m_ready) begin
                if (mwait < 0) mwait = $urandom % 4;
                if (mwait-- == 0) begin
                    m_ready <= 1; mwait = -1;
                    if (m_write) begin
                        automatic reg [31:0] o = rd(m_addr);
                        for (int b = 0; b < 4; b++) if (m_be[b]) o[8 * b +: 8] = m_wdata[8 * b +: 8];
                        mem[m_addr] = o;
                    end else begin ma = m_addr; mn = 0; left = m_quad ? 4 : 1; lat = 1 + slow + $urandom % 4; end
                end
            end
        end
    end
    // the ROM: its first 32 KiB from the file, a pattern past them
    reg [31:0] rom [0:8191];
    function automatic [31:0] romw(input [31:0] w); romw = w < 8192 ? rom[w] : w * 32'h9E37_79B9; endfunction
    // the APF host: the blocks into the slots it was given, busy a few clocks, the marker later
    int mk_at = -1, busy_n = 0, blocks = 0;
    int q_n [$], q_lb [$];                                       // (+frames: the host takes one command after the other)
    always @(posedge clk) begin
        mk_valid <= 0;
        if (busy_n > 0) busy_n--;
        fc_busy <= busy_n > 0;
        if (mk_at > 0) mk_at--; else if (mk_at == 0) begin
            mk_valid <= 1; mk_at = -1;
            if (frames != 0) begin
                for (int k = 0; k < q_n[0]; k++) for (int i = 0; i < 1024; i++) mem[CACHE_W + cache.fc_slots[k] * 1024 + i] = romw((q_lb[0] + k) * 1024 + i);
                blocks += q_n[0]; void'(q_n.pop_front()); void'(q_lb.pop_front());
            end
        end
        if (frames != 0 && mk_at < 0 && q_n.size() != 0) mk_at = 100 + $urandom % frames;
        if (fc_send && frames != 0) begin q_n.push_back(fc_data[72:70]); q_lb.push_back(fc_data[102:85]); busy_n = 3 + $urandom % 6; end
        else if (fc_send) begin
            automatic int n = fc_data[72:70], lb = fc_data[102:85];
            for (int k = 0; k < n; k++) begin
                automatic int s = cache.fc_slots[k];
                for (int i = 0; i < 1024; i++) mem[CACHE_W + s * 1024 + i] = romw((lb + k) * 1024 + i);
                blocks++;
            end
            busy_n = 3 + $urandom % 6; mk_at = 100 + $urandom % 5000;
        end
        if (reset) begin mk_at = -1; busy_n = 0; q_n.delete(); q_lb.delete(); end
    end

    integer errors = 0;
    reg [31:0] bios [0:4095];
    reg [31:0] sa [0:4095];
    reg [31:0] keys2 [0:'h411];
    reg [31:0] csa [0:511];
    string dir, fwf;
    initial begin
        reg [31:0] img [0:3071];
        int fd, n = 0, starts = 1, cut = 0;
        reg [63:0] c;
        reg [31:0] want;
        longint t0, t1, setup = 0, worst = 0;
        if (!$value$plusargs("dir=%s", dir)) $fatal(1, "+dir= missing");
        if (!$value$plusargs("fw=%s", fwf)) $fatal(1, "+fw= missing");
        if (!$value$plusargs("rom_size=%h", rom_size)) $fatal(1, "+rom_size= missing");
        void'($value$plusargs("slow=%d", slow)); void'($value$plusargs("starts=%d", starts)); void'($value$plusargs("cut=%d", cut));
        for (int i = 0; i < 3072; i++) img[i] = 0;
        $readmemh(fwf, img);
        for (int i = 0; i < 3072; i++) mem[FW_W + i] = img[i];
        $readmemh({dir, "/bios7.hex"}, bios);
        for (int i = 0; i < 4096; i++) mem[BIOS7_W + i] = bios[i];
        $readmemh({dir, "/rom.hex"}, rom);
        $readmemh({dir, "/sa.hex"}, sa);
        $readmemh({dir, "/keys2.hex"}, keys2);          // VRAM bank C as the boot program leaves it (key1.s key1_fw)
        $readmemh({dir, "/csa.hex"}, csa);
        for (int i = 0; i < 512; i++) mem['h10800 + i] = csa[i];
        mem[NDT_W] = 32'h3154444E; mem[NDT_W + 1] = 1; mem[NDT_W + 3] = rom_size;   // the plugin's table: no start-up scan
        repeat (5) @(posedge clk); reset <= 0;
        @(posedge clk) start <= 1;
        while (!ready) @(posedge clk);
        for (int st = 1; st <= starts; st++) begin
        n = 0;
        fd = $fopen({dir, "/cmds.hex"}, "r");
        if (st > 1) begin                           // the boot program again: VRAM cleared, the secure area as the slot has it
            automatic reg [31:0] q = rd(TABLE_W + 4);
            for (int i = 0; i < 'h412; i++) mem['h10000 + i] = 0;
            for (int i = 0; i < 512; i++) mem['h10800 + i] = q[16] && rd(CACHE_W + q[13:0] * 1024) !== rom[4096] ? 32'hBAD0_0000 + i : csa[i];
        end
        while ((st == starts || cut == 0 || n < cut) && $fscanf(fd, "%h %h\n", c, want) == 2) begin
            repeat (1 + $urandom % (frames != 0 ? 8 * frames : 200)) @(posedge clk);
            for (int k = 0; k < 8; k++) cb[k] = c[63 - 8 * k -: 8];
            t0 = $time / 10;
            if (cache.pf_fly) in_fly++;
            if (frames != 0 && cache.pf_fly && q_n.size() != 0 && q_lb[0] > 7) begin      // the header's and the secure area's blocks evicted
                automatic bit r = n != 0 && want[31:30] == 2'd0 && want[29:16] >= 14'h1000 && want[29:16] < 14'h2000 || c[63:56] == 8'h3C;
                for (int b = 0; b < 8; b++) begin
                    automatic reg [31:0] q = rd(TABLE_W + b);
                    if (q[16]) mem[24'h340000 + q[13:0]] = 0;             // (the slot's owner)
                    mem[TABLE_W + b] = q & 32'hFF00_0000;
                end
                if (r) cold++;
            end
            k1_q <= 1;
            do @(posedge clk); while (!(rt_we && m_wdata[15:12] == 4'b0001));
            t1 = $time / 10 - t0;
            k1_q <= 0;
            if (n == 5) setup = t1; else if (t1 > worst) worst = t1;
            if (n == 0) begin                       // F0: the BIOS7 key table in bank C, then the ARM7's keys over it
                automatic int bad = 0;
                for (int i = 0; i < 'h412; i++) if (rd('h10000 + i) !== bios[12 + i]) bad++;
                if (bad) begin errors++; $display("ERROR F0: %0d words of the key table in bank C differ", bad); end
                for (int i = 0; i < 'h412; i++) mem['h10000 + i] = keys2[i];
            end
            if (m_wdata !== want) begin
                errors++; $display("ERROR command %0d %h: answer %h, expected %h", n, c, m_wdata, want);
            end
            if (want[31:30] == 2'd0 && want[29:16] >= 14'h1000 && want[29:16] < 14'h2000) begin   // a secure-area block
                automatic int b = want[27:26] + 4;
                automatic reg [31:0] q = rd(TABLE_W + b);
                automatic int bad = 0;
                if (!q[16]) begin errors++; $display("ERROR block %0d not cached at its answer", b); end
                else for (int i = 0; i < 1024; i++) if (rd(CACHE_W + q[13:0] * 1024 + i) !== sa[(b - 4) * 1024 + i]) bad++;
                if (bad) begin errors++; $display("ERROR block %0d: %0d words differ from the card's", b, bad); end
            end
            n++;
        end
        $fclose(fd);
        end
        repeat (2000) @(posedge clk);
        if (n < 10) begin errors++; $display("ERROR only %0d commands", n); end
        $display("%0d commands, %0d blocks fetched; 3C answered in %0d clocks, any other answer %0d at most",
                 n, blocks, setup, worst);
        if (frames != 0) $display("%0d commands came with a background command under way", in_fly);
        if (frames != 0) $display("%0d of them had to fetch a block while it was", cold);
        if (frames != 0 && cold < 3) begin errors++; $display("ERROR fewer than three fetched with a background command under way"); end
        if (errors) $display("K1 FAIL (%0d)", errors); else $display("K1 PASS");
        $finish;
    end
    initial begin #2000000000; $display("K1 FAIL (timeout)"); $finish; end
endmodule
