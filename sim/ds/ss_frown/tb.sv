// A save state's request (ss_win) at every clock of an access of the fabric to the external SRAM, with register copies still in
// the queue (nds_fabric SS_Q, SS_FRO): the real nds_fabric, nds_fr_arb and nds_sram and a chip. No copy may be lost and no
// other byte change.  FRO 0 (as before) must fail.
module tb_ss_frown #(parameter integer FRO = 1, parameter integer TM = 511, parameter integer TRIALS = 40000);
    logic clk = 0, rst = 1; always #5 clk = !clk;
    logic a9_req = 0, a9_we = 0, a7_req = 0, a7_we = 0, ss_mode = 0, win_t = 0, win_p = 0;
    wire  ss_win = win_t || win_p;            // the request: at its clock of the access, or when the program starts
    logic [31:0] a9_addr = 0, a9_wdata = 0, a7_addr = 0, a7_wdata = 0;
    logic [3:0]  a9_be = 0, a7_be = 0;
    wire  a9_ack, a7_ack; wire [31:0] a9_rdata, a7_rdata;
    wire  fx_req, fx_we, fx_done, io_req; wire [17:2] fx_addr; wire [3:0] fx_be; wire [31:0] fx_wdata;
    logic io_ack = 0; always_ff @(posedge clk) io_ack <= io_req;
    wire  fr_req, fr_pre, fr_we, fr_done, fr_last, fr_burst; wire [17:2] fr_addr; wire [3:0] fr_be; wire [31:0] fr_wdata, fr_rdata;
    logic x_req = 0; logic [17:2] x_addr = 0; wire x_done;      // the ARM7 port beside it: reads
    nds_fabric #(.SS_FRO(FRO), .SS_Q(1), .SQ_T(TM & 1), .GSEL((TM & 4) != 0), .UGO((TM & 8) != 0), .IOHQ((TM & 16) != 0), .FQ3((TM & 32) != 0),
        .UGA((TM & 128) != 0), .DMA_IOF(1), .BOOT_SRAM(1), .CHEATS(1), .DMA_FAST(1), .DMA_RA(1), .PO_WD(1), .DMA_PW(1)) u_fab (.clk, .rst, .wramcnt(2'd0),
        .a9_req, .a9_we, .a9_addr, .a9_be, .a9_wdata, .a9_ack, .a9_rdata, .a7_req, .a7_we, .a7_addr, .a7_be, .a7_wdata, .a7_ack, .a7_rdata,
        .dx_ready(1'b1), .dx_idle(1'b1), .ss_mode, .ss_win, .ch_win(1'b0), .fx_req, .fx_we, .fx_addr, .fx_be, .fx_wdata, .fx_done, .fx_rdata(fr_rdata),
        .io_req, .io_ack, .io_rdata(32'd0));
    nds_fr_arb #(.HS(1'b1)) u_arb (.clk, .rst, .l_req(1'b0), .l_addr('0), .l_wdata('0), .a_req(x_req), .a_we(1'b0), .a_addr(x_addr), .a_be(4'hF),
        .a_wdata('0), .a_stores(1'b0), .a_burst(1'b0), .a_done(x_done), .f_req(fx_req), .f_we(fx_we), .f_addr(fx_addr), .f_be(fx_be), .f_wdata(fx_wdata),
        .f_done(fx_done), .fr_req, .fr_pre, .fr_we, .fr_addr, .fr_be, .fr_wdata, .fr_done, .fr_last, .fr_burst);
    wire [16:0] sa; wire [15:0] sd; wire oe_n, we_n, ub_n, lb_n;
    nds_sram #(.AFREE((TM & 128) != 0), .HNQ((TM & 256) != 0)) u_sram (.clk, .rst, .req(fr_req), .pre(fr_pre), .burst(fr_burst), .last(fr_last), .we(fr_we),
        .addr(fr_addr), .be(fr_be), .wdata(fr_wdata), .done(fr_done), .rdata(fr_rdata), .sram_a(sa), .sram_dq(sd), .sram_oe_n(oe_n), .sram_we_n(we_n),
        .sram_ub_n(ub_n), .sram_lb_n(lb_n));
    logic [15:0] chip [1 << 17], want [1 << 17];
    assign sd = !oe_n && we_n ? chip[sa] : 16'bz;
    always @(negedge clk) if (!we_n) begin if (!ub_n) chip[sa][15:8] <= sd[15:8]; if (!lb_n) chip[sa][7:0] <= sd[7:0]; end
    always_ff @(posedge clk) if (!rst) begin
        if (x_req) begin if (x_done) x_req <= 1'b0; end
        else if ($urandom % 24 == 0) begin x_req <= 1'b1; x_addr <= 16'($urandom); end
    end
    // the machine's own access: S_FR on anything but a register
    wire own = u_fab.st == 3'd7 && u_fab.addr[31:24] != 8'h04;
    wire wait_q = u_fab.sq_tv || !u_fab.sq_e;
    integer t = 0, k = 0; logic arm = 0, ssd = 0;
    integer hit = 0, hits[32], fails[32], lost = 0, wrong = 0, rdbad = 0, old = 0, n_own = 0, len = 0, maxlen = 0;
    always_ff @(posedge clk) begin
        ssd <= ss_win;
        t <= own ? t + 1 : 0;
        win_t <= arm && (win_t || own && t == k);
        if (own && t > maxlen) maxlen <= t;
    end
    logic was = 0;       // the request came up in a running access with a copy waiting and the queue not on the SRAM
    always @(posedge clk) if (ss_win && !ssd && own && wait_q && !u_fab.sq_on && u_arb.own == 2'd3) was = 1'b1;
    function automatic logic [3:0] rbe(); case ($urandom % 7)
        0: return 4'b0001; 1: return 4'b0010; 2: return 4'b0100; 3: return 4'b1000; 4: return 4'b0011; 5: return 4'b1100; default: return 4'hF; endcase endfunction
    task automatic put(input logic [17:2] a, input logic [3:0] be, input logic [31:0] d);
        for (int b = 0; b < 4; b++) if (be[b]) want[{a, b[1]}][8 * b[0] +: 8] = d[8 * b +: 8];
    endtask
    task automatic bus9(input logic we, input logic [31:0] a, input logic [3:0] be, input logic [31:0] d, output logic [31:0] q);
        a9_req = 1; a9_we = we; a9_addr = a; a9_be = be; a9_wdata = d;
        do @(negedge clk); while (!a9_ack); q = a9_rdata; @(posedge clk); #1 a9_req = 0;
    endtask
    task automatic bus7(input logic we, input logic [31:0] a, input logic [3:0] be, input logic [31:0] d, output logic [31:0] q);
        a7_req = 1; a7_we = we; a7_addr = a; a7_be = be; a7_wdata = d;
        do @(negedge clk); while (!a7_ack); q = a7_rdata; @(posedge clk); #1 a7_req = 0;
    endtask
    logic [31:0] q, d; logic [17:2] sad; logic [3:0] be; integer kind, n, bad; logic [4:0] rg; logic c7;
    initial begin
        for (int i = 0; i < (1 << 17); i++) begin chip[i] = 16'($urandom); want[i] = chip[i]; end
        for (int i = 0; i < 32; i++) begin hits[i] = 0; fails[i] = 0; end
        repeat (8) @(posedge clk); rst <= 0; repeat (8) @(posedge clk); #1;
        for (int r = 0; r < TRIALS; r++) begin
            k = r % 32; was = 0; bad = 0; arm = 1;
            n = 2 + $urandom % 4; kind = $urandom % 5;
            for (int i = 0; i < n; i++) begin                       // register writes of either CPU, one behind the other
                c7 = 1'($urandom); rg = 5'($urandom); be = rbe(); d = $urandom;
                put({4'b1000, c7, 6'd0, rg}, be, d);
                if (c7) bus7(1, {8'h04, 17'd0, rg, 2'b00}, be, d, q); else bus9(1, {8'h04, 17'd0, rg, 2'b00}, be, d, q);
            end
            be = rbe(); d = $urandom; sad = 16'($urandom);
            case (kind)                                             // the access the request falls into
                0: begin bus9(0, {8'h03, 18'd0, sad[5:2], 2'b00}, 4'hF, 0, q);
                         if (q !== {want[{3'b010, 9'd0, sad[5:2], 1'b1}], want[{3'b010, 9'd0, sad[5:2], 1'b0}]}) rdbad++; end
                1: begin put({3'b010, 9'd0, sad[5:2]}, be, d); bus9(1, {8'h03, 18'd0, sad[5:2], 2'b00}, be, d, q); end
                2: begin bus9(0, {16'hFFFF, 10'd0, sad[5:2], 2'b00}, 4'hF, 0, q);
                         if (q !== {want[{6'b011100, 6'd0, sad[5:2], 1'b1}], want[{6'b011100, 6'd0, sad[5:2], 1'b0}]}) rdbad++; end
                3: begin put({2'b00, 10'd0, sad[5:2]}, be, d); bus7(1, {8'h03, 8'h80, 10'd0, sad[5:2], 2'b00}, be, d, q); end
                default: begin bus7(0, {8'h03, 8'h80, 10'd0, sad[5:2], 2'b00}, 4'hF, 0, q);
                         if (q !== {want[{2'b00, 10'd0, sad[5:2], 1'b1}], want[{2'b00, 10'd0, sad[5:2], 1'b0}]}) rdbad++; end
            endcase
            // the save program: at once, a read of the last register's copy
            win_p = 1; ss_mode = 1; @(posedge clk); #1;
            bus9(0, {8'h03, 8'h82, 2'd0, c7, 6'd0, rg, 2'b00}, 4'hF, 0, q);
            if (q !== {want[{4'b1000, c7, 6'd0, rg, 1'b1}], want[{4'b1000, c7, 6'd0, rg, 1'b0}]}) old++;
            while (wait_q || u_fab.sq_on || fx_req || fr_req) @(posedge clk);
            repeat (2) @(posedge clk);
            for (int i = 0; i < 64; i++) begin                      // the copies (both CPUs' 32 registers): 0x20000, 0x22000
                automatic logic [16:0] a = {4'b1000, i >= 32, 6'd0, 5'(i), 1'b0};
                for (int h = 0; h < 2; h++) if (chip[a + 17'(h)] !== want[a + 17'(h)]) begin lost++; bad++; chip[a + 17'(h)] = want[a + 17'(h)]; end
            end
            for (int i = 0; i < 32; i++) begin                      // the memory round the access: ARM7 WRAM, shared WRAM, BIOS
                if (chip[i] !== want[i]) begin wrong++; bad++; chip[i] = want[i]; end
                if (chip[17'h8000 + i] !== want[17'h8000 + i]) begin wrong++; bad++; chip[17'h8000 + i] = want[17'h8000 + i]; end
                if (chip[17'hE000 + i] !== want[17'hE000 + i]) begin wrong++; bad++; chip[17'hE000 + i] = want[17'hE000 + i]; end
            end
            if (was) begin hit++; hits[k]++; if (bad != 0) fails[k]++; end
            win_p = 0; arm = 0; ss_mode = 0; repeat ($urandom % 4 + 2) @(posedge clk); #1;
        end
        bad = 0; for (int i = 0; i < (1 << 17); i++) if (chip[i] !== want[i]) bad++;
        $display("SS_FRO %0d FAB_TM %0d: %0d trials, the request inside a running access with a copy waiting in %0d; longest access %0d clocks", FRO, TM, TRIALS, hit, maxlen);
        $write("  clock of the access: requests/trials gone wrong:"); for (int i = 0; i < 32; i++) if (hits[i] != 0) $write(" %0d:%0d/%0d", i, hits[i], fails[i]); $write("\n");
        $display("  halfwords of register copies lost %0d, halfwords of memory wrong %0d, reads wrong %0d, the program's first read old %0d, elsewhere %0d", lost, wrong, rdbad, old, bad);
        if (hit < TRIALS / 50) $display("SS_FROWN FAIL: not reached"); else if (lost + wrong + rdbad + old + bad != 0) $display("SS_FROWN FAIL"); else $display("SS_FROWN PASS");
        $finish;
    end
    integer quiet = 0;
    always @(posedge clk) begin
        quiet <= a9_ack || a7_ack ? 0 : quiet + 1;
        if (quiet == 20000) begin
            $display("  stuck: st %0d addr %h a9 %b %b %h a7 %b %b %h own %0d fx %b sq_on %b tv %b w %0d r %0d x_req %b io %b %b", u_fab.st, u_fab.addr, a9_req, a9_we, a9_addr,
                a7_req, a7_we, a7_addr, u_arb.own, fx_req, u_fab.sq_on, u_fab.sq_tv, u_fab.sq_w, u_fab.sq_r, x_req, io_req, io_ack);
            $display("SS_FROWN FAIL: hang"); $finish;
        end
    end
endmodule
