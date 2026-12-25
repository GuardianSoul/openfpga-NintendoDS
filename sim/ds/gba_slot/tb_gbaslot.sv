// nds_gbaslot (rtl/ds/nds_gbaslot.sv) on its own: the fabric's GBA-slot accesses against models of the ROM cache port
// and the VRAM save port, with the DS card's own cache and save requests running beside it at random.
//   +seed=N +ops=N
// Checks (FAIL on the first difference):
//  - every ROM read returns the ROM model's word, the card's cache reads their own words (arbitration on the shared port);
//  - the card's save reads return its own words and its writes land (the shared save port);
//  - every access takes at least the EXMEMCNT time (GBATEK) in 33.51 MHz ticks;
//  - the flash chip against a model of melonDS's: ID (0x62 0x13), program, bank, sector erase, F0 exit, reads.
`timescale 1ns/1ps
module tb_gbaslot;
    logic clk = 0, rst = 1, tick = 0;
    always #5 clk = !clk;
    always @(posedge clk) tick <= !tick;
    logic [4:0]  tm;
    logic        req = 0, we = 0;
    logic [25:0] addr;
    logic [3:0]  be;
    logic [7:0]  wd;
    logic        ack, dv, rom;
    logic        c_req = 0; logic [31:4] c_addr; logic c_ack, c_rvalid;
    logic        p_req; logic [31:4] p_addr; logic p_ack = 0, p_rvalid = 0; logic [31:0] p_rdata;
    logic        cs_req = 0, cs_we; logic [19:2] cs_addr; logic [3:0] cs_be; logic [31:0] cs_wdata; logic cs_ack;
    logic        s_req, s_we, s_gba; logic [19:2] s_addr; logic [3:0] s_be; logic [31:0] s_wdata; logic s_ack = 0;
    logic [31:0] vr_rdata;
    logic        ext = 0, x_ack = 0, x_req;     // (CART 0: the cartridge back end is not built)

    nds_gbaslot dut (.*);

    int seed, ops, errors = 0;
    task automatic fail(input string m, input string m2 = "");
        $display("FAIL %s at %0t%s", m, $time, m2); errors++;
        if (errors > 5) $finish;
    endtask

    // ---------------------------------------------------------------- the ROM cache port: byte address {p_addr, 4'h0}
    function automatic [31:0] romw(input [31:2] w);       // the cache's word at byte address w*4
        romw = {w[17:2], w[17:2]} ^ {w[31:18], 2'b01, 16'h5A5A} ^ (w * 32'h9E3779B1);
    endfunction
    logic [31:4] pq_a; int pq_n = -1, pq_d = 0;
    // (random numbers drawn first: Verilator splits a block per variable and would draw again in each copy)
    always @(posedge clk) begin
        automatic int r = $urandom, r2 = $urandom;
        p_ack <= 0; p_rvalid <= 0;
        if (pq_n < 0) begin
            if (p_req && !p_ack && r % 3 == 0) begin p_ack <= 1; pq_a <= p_addr; pq_n <= 0; pq_d <= r2 % 6; end
        end else if (pq_d > 0) pq_d <= pq_d - 1;
        else if (r % 4 != 0) begin
            p_rvalid <= 1; p_rdata <= romw({pq_a, pq_n[1:0]});
            if (pq_n == 3) pq_n <= -1; else pq_n <= pq_n + 1;
        end
    end
    bit trace; initial trace = $test$plusargs("trace");
    always @(negedge clk) if (trace && (p_req || p_ack || p_rvalid || req))
        $display("%0t req %0d st %0d p_req %0d p_ack %0d p_rv %0d own %0d fly %0d bt %0d c_req %0d pq_n %0d", $time, req, dut.st, p_req, p_ack, p_rvalid, dut.p_own, dut.p_fly, dut.p_bt, c_req, pq_n);
    // the port's request must not change while it waits
    logic        p_req_q; logic [31:4] p_addr_q;
    always @(posedge clk) begin
        p_req_q <= p_req && !p_ack; p_addr_q <= p_addr;
        if (!rst && p_req_q && (!p_req || p_addr != p_addr_q)) fail("cache port request changed before its ack");
        if (!rst && p_req && pq_n >= 0 && !p_ack) fail("cache port request while beats are due");
    end

    // ---------------------------------------------------------------- the save port: words of the VRAM port [20:2]
    logic [31:0] sram_m [0:(1<<19)-1];
    int sv_d = -1;
    always @(posedge clk) begin
        automatic int r = $urandom;
        s_ack <= 0;
        if (sv_d < 0) begin if (s_req && !s_ack) sv_d <= r % 5; end
        else if (sv_d > 0) sv_d <= sv_d - 1;
        else begin
            automatic logic [18:0] wa = {!s_gba, s_addr};              // (bit 20 of the port's address: 1 for the card)
            if (!s_req) fail("save request dropped before its ack");
            s_ack <= 1; sv_d <= -1;
            if (s_we) for (int i = 0; i < 4; i++) begin if (s_be[i]) sram_m[wa][8*i +: 8] <= s_wdata[8*i +: 8]; end
            else vr_rdata <= sram_m[wa];
        end
    end

    // ---------------------------------------------------------------- the DS card: random cache and save traffic
    logic [31:0] card_sv [0:1023];         // its shadow of save words {1, 0..1023}
    int c_left = 0, c_beat = 0; logic [31:4] c_a;
    always @(posedge clk) if (!rst) begin
        automatic int r = $urandom, r2 = $urandom;
        if (c_req && c_ack) c_req <= 0;
        else if (!c_req && c_left == 0 && r % 16 == 0) begin
            c_req <= 1; c_a <= r2 & 28'h1FF_FFFF; c_left <= 4; c_beat <= 0;
        end
        if (c_rvalid) begin
            if (c_left == 0) fail("card beat with no read");
            else if (p_rdata !== romw({c_a, c_beat[1:0]})) fail($sformatf("card cache word %0d of %h", c_beat, c_a));
            c_left <= c_left - 1; c_beat <= c_beat + 1; if (c_beat == 3) n_card_c++;
        end
    end
    logic [9:0] cs_w;
    int n_card_sv = 0, n_card_c = 0;
    always @(posedge clk) if (!rst) begin
        automatic int r = $urandom, r2 = $urandom, r3 = $urandom;
        if (cs_req && cs_ack) begin
            cs_req <= 0; n_card_sv++;
            if (cs_we) card_sv[cs_w] <= cs_wdata;
            else if (vr_rdata !== card_sv[cs_w]) fail($sformatf("card save word %0d: %h, wrote %h", cs_w, vr_rdata, card_sv[cs_w]));
        end else if (!cs_req && r % 12 == 0) begin
            cs_req <= 1; cs_we <= r3[31]; cs_w <= r2; cs_be <= 4'hF; cs_wdata <= r3;
        end
    end
    always_comb begin cs_addr = {8'h00, cs_w}; c_addr = c_a; end

    // ---------------------------------------------------------------- the flash chip's model (melonDS GBACart FLASH)
    logic [7:0]  fl [0:(1<<17)-1];
    int          f_st = 0; bit f_id = 0, f_bank = 0;
    function automatic [7:0] f_rd(input [15:0] a);
        f_rd = f_id ? (a[0] ? 8'h13 : 8'h62) : fl[{f_bank, a}];      // (ID mode: only 0 and 1 are read)
    endfunction
    task automatic f_wr(input [15:0] a, input [7:0] v);
        int s = f_st; f_st = 0;
        case (s)
            0: if (a == 16'h5555 && v == 8'hAA) f_st = 1; else if (a == 16'h5555 && v == 8'hF0) f_id = 0;
            1: if (a == 16'h2AAA && v == 8'h55) f_st = 2;
            2: if (a == 16'h5555) case (v) 8'h80: f_st = 3; 8'h90: f_id = 1; 8'hA0: f_st = 6; 8'hB0: f_st = 7; 8'hF0: f_id = 0; default: ; endcase
            3: if (a == 16'h5555 && v == 8'hAA) f_st = 4;
            4: if (a == 16'h2AAA && v == 8'h55) f_st = 5;
            5: if (v == 8'h30) for (int i = 0; i < 4096; i++) fl[{f_bank, a[15:12], 12'(i)}] = 8'hFF;
            6: fl[{f_bank, a}] = v;
            7: if (a == 16'h0000) f_bank = v[0];
            default: ;
        endcase
    endtask

    // ---------------------------------------------------------------- the fabric's accesses
    function automatic int t4(input [1:0] k); return k == 0 ? 10 : k == 1 ? 8 : k == 2 ? 6 : 18; endfunction
    int n_rom = 0, n_sv = 0, n_id = 0, n_er = 0, n_prg = 0;
    task automatic acc(input bit w, input [25:0] a, input [3:0] b, input [7:0] v, output logic [31:0] d);
        int clocks = 0, exp;
        bit got = 0;
        addr = a; we = w; be = b; wd = v; req = 1;           // (at a negedge)
        exp = a[25] ? t4(tm[1:0]) * (b == 4'hF ? 4 : (b == 4'h3 || b == 4'hC) ? 2 : 1)
                    : t4(tm[3:2]) + (b == 4'hF ? (tm[4] ? 4 : 6) : 0);
        do begin
            @(posedge clk); clocks++;
            @(negedge clk);
            if (clocks > 20000) begin
                $display("FAIL hang: %h we %0d be %h st %0d fs %0d p_own %0d p_fly %0d s_own %0d c_req %0d cs_req %0d", a, w, b,
                         dut.st, dut.fs, dut.p_own, dut.p_fly, dut.s_own, c_req, cs_req);
                $finish;
            end
            if (dv) begin
                if (got) fail("two data beats for one read");
                got = 1; d = rom ? p_rdata : vr_rdata;          // (the fabric: cr_rdata, or nds_vram's save answer)
            end
        end while (!ack);
        @(posedge clk); @(negedge clk);
        req = 0;
        if (!w && !got) fail($sformatf("read of %h without data", a));
        if (w && got) fail("data for a write");
        if (clocks < 2 * exp - 1) fail($sformatf("access of %h be %h took %0d clocks, EXMEMCNT %0d ticks", a, b, clocks, exp));
        @(negedge clk);
    endtask
    task automatic rd_rom(input [24:0] a, input [3:0] b);
        logic [31:0] d; acc(0, {1'b0, a}, b, 0, d); n_rom++;
        if (d !== romw({3'b001, 4'd0, a[24:2]})) fail($sformatf("ROM %h: %h, expected %h", a, d, romw({3'b001, 4'd0, a[24:2]})));
    endtask
    task automatic rd_sv(input [15:0] a);
        logic [31:0] d; int k; acc(0, {10'h200, a}, 4'b0001 << a[1:0], 0, d); n_sv++; if (f_id) n_id++;
        k = a[1:0];
        if ((!f_id || a[15:1] == 0) && d[8*k +: 8] !== f_rd(a)) fail($sformatf("flash %h (bank %0d id %0d; dut %0d %0d): %h, expected %h", a, f_bank, f_id, dut.bank, dut.idm, d[8*k +: 8], f_rd(a)), $sformatf(" mem %h", sram_m[19'h30000 + ({f_bank, a} >> 2)]));
    endtask
    task automatic wr_sv(input [15:0] a, input [7:0] v);
        logic [31:0] d; if (f_st == 5 && v == 8'h30) n_er++; if (f_st == 6) n_prg++;
        acc(1, {10'h200, a}, 4'b0001 << a[1:0], v, d); f_wr(a, v);
    endtask
    task automatic cmd(input [7:0] c); wr_sv(16'h5555, 8'hAA); wr_sv(16'h2AAA, 8'h55); wr_sv(16'h5555, c); endtask

    // the flash chip's memory in the save model starts as the file: random, mirrored in fl
    initial begin
        if (!$value$plusargs("seed=%d", seed)) seed = 1;
        if (!$value$plusargs("ops=%d", ops)) ops = 400;
        void'($urandom(seed));
        for (int i = 0; i < (1 << 19); i++) sram_m[i] = 32'hDEAD0000 | i;
        for (int i = 0; i < (1 << 17); i++) begin
            fl[i] = $urandom;
            sram_m[19'h30000 + (i >> 2)][8*(i % 4) +: 8] = fl[i];                        // VRAM port 0xC0000 + i
        end
        sram_m[19'h3A000] = 32'h13621362;                                                // 0xE8000, as sw/scpu/cache.c
        for (int i = 0; i < 1024; i++) begin card_sv[i] = $urandom; sram_m[19'h40000 + i] = card_sv[i]; end
        tm = 0;
        repeat (4) @(posedge clk); @(negedge clk); rst = 0;
        for (int op = 0; op < ops; op++) begin
            automatic int k = $urandom % 20;
            if ($urandom % 8 == 0) tm = $urandom;
            if (k < 5) rd_rom($urandom & 25'h1FF_FFFF, ($urandom % 3) == 0 ? 4'hF : ($urandom % 2) ? 4'h3 : 4'hC);
            else if (k < 10) rd_sv(($urandom % 4 == 0) ? 16'h0000 + ($urandom % 2) : $urandom);
            else if (k < 12) begin cmd(8'h90); rd_sv(16'h0000); rd_sv(16'h0001); if ($urandom % 2) cmd(8'hF0); else wr_sv(16'h5555, 8'hF0); end
            else if (k < 16) begin automatic logic [15:0] a = $urandom; cmd(8'hA0); wr_sv(a, $urandom); rd_sv(a); end
            else if (k < 17) begin cmd(8'hB0); wr_sv(16'h0000, $urandom); end
            else if (k < 18) begin
                automatic logic [15:0] s = $urandom & 16'hF000;
                cmd(8'h80); wr_sv(16'h5555, 8'hAA); wr_sv(16'h2AAA, 8'h55); wr_sv(s | ($urandom & 16'h0FFF), 8'h30);
                rd_sv(s); rd_sv(s | 16'h0FFF); rd_sv(s | ($urandom & 16'h0FFF)); rd_sv(s - 16'h0001); rd_sv(s + 16'h1000);
            end
            else begin automatic logic [15:0] a = $urandom; wr_sv(a, $urandom); rd_sv(a); end  // stray writes: no command
        end
        $display("%s errors=%0d rom=%0d save_reads=%0d id_reads=%0d programs=%0d erases=%0d card_cache=%0d card_save=%0d",
                 errors ? "FAIL" : "PASS", errors, n_rom, n_sv, n_id, n_prg, n_er, n_card_c, n_card_sv);
        $finish;
    end
endmodule
