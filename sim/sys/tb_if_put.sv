// sys_irq's put (sim/sys/if_put_test.sh): while the save states' program runs, an IF write puts the written bits in place
// (a load gives back the IRQs pending at the save); otherwise a write of 1 clears, as before. A source pulse wins either way.
// Two controllers get the same accesses: dut with the ARM9's PUT (nds_top IF_SRC9), off with none (SS_IF 0), where a put is a
// game's write. Then the save program's if_back (ss.h) on both, as it finds out which one it has.
module tb_if_put;
    logic clk = 0, rst = 1, we = 0, put = 0;
    logic [3:0] be = 4'hF;
    logic [1:0] sel = 2'd2;
    logic [31:0] wdata = 0, src = 0, rd_ime, rd_ie, rd_if;
    logic irq;
    logic [31:0] off_if;
    localparam logic [31:0] P = 32'h002F_1F7F;
    sys_irq #(.PUT(P)) dut (.clk, .rst, .we, .be, .sel, .wdata, .src, .put, .rd_ime, .rd_ie, .rd_if, .irq);
    sys_irq off (.clk, .rst, .we, .be, .sel, .wdata, .src, .put, .rd_ime(), .rd_ie(), .rd_if(off_if), .irq());
    int fails = 0;
    task automatic step; #1 clk = 1; #1 clk = 0; endtask
    task automatic wr(input logic [1:0] s, input logic [31:0] v, input logic [3:0] b, input logic p, input logic [31:0] pulse);
        sel = s; wdata = v; be = b; put = p; src = pulse; we = 1; step; we = 0; put = 0; src = 0; be = 4'hF;
    endtask
    task automatic check(input string what, input logic [31:0] want);
        if (rd_if !== want) begin $display("FAIL %s: IF %h, want %h", what, rd_if, want); fails++; end
        else $display("ok   %s: IF %h", what, rd_if);
    endtask
    task automatic back(input logic [31:0] v);
        logic a, b;
        src = 32'h0020_0F7F; step; src = 0;                           // (flags of the DS as it was before the load)
        wr(2'd2, 32'hFFFF_FFFF, 4'hF, 1, 0); a = &(rd_if | ~32'hF01); b = &(off_if | ~32'hF01);
        if (!a || b) begin $display("FAIL if_back tells the core apart: %b with, %b without", a, b); fails++; end
        if (a) wr(2'd2, v, 4'hF, 1, 0);
    endtask
    initial begin
        step; rst = 0; step;
        src = 32'h0020_0009; step; src = 0;                          check("pulses set", 32'h0020_0009);
        wr(2'd2, 32'h0000_0001, 4'hF, 0, 0);                          check("a game's write clears its 1s", 32'h0020_0008);
        wr(2'd2, 32'h0010_0000, 4'hF, 0, 0);                          check("clearing a clear bit sets nothing", 32'h0020_0008);
        wr(2'd2, 32'h0000_0000, 4'hF, 1, 0);                          check("put 0: every flag goes", 32'h0000_0000);
        wr(2'd2, 32'h0028_000A, 4'hF, 1, 0);                          check("put: the saved flags back", 32'h0028_000A);
        wr(2'd2, 32'h0000_0004, 4'hF, 1, 0);                          check("put replaces, not adds", 32'h0000_0004);
        wr(2'd2, 32'hFFFF_FF00, 4'h2, 1, 0);                          check("put: only the bytes written, only bits with a source", 32'h0000_1F04);
        wr(2'd2, 32'h0000_0000, 4'hF, 1, 32'h0000_0001);              check("a pulse with a put stays", 32'h0000_0001);
        wr(2'd1, 32'h0000_0000, 4'hF, 1, 0);                          check("put with an IE write: IF untouched", 32'h0000_0001);
        wr(2'd2, 32'h0000_0001, 4'hF, 0, 32'h0000_0001);              check("a pulse with a clear stays", 32'h0000_0001);
        // if_back(v): ~0, then v if every DMA flag and VBlank read back
        back(32'h0009_0801);                                          check("if_back with SS_IF: the saved flags", 32'h0009_0801);
        if (off_if !== 32'd0) begin $display("FAIL if_back without SS_IF: IF %h, want 0", off_if); fails++; end
        else $display("ok   if_back without SS_IF: IF cleared, the timers left to the program");
        back(32'h0000_0000);                                          check("if_back: none pending", 32'h0000_0000);
        if (fails) $display("IF_PUT FAIL (%0d)", fails); else $display("IF_PUT PASS");
        $finish;
    end
endmodule
