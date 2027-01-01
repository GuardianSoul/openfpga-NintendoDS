// nds_disp's VCOUNT match (VCM, ds-rules R426): the DS probe's two steps vcm_chain and vcm_live (sw/hwref/dsunits/new.c, claude/dstrip-main)
// as a CPU model does them on DISPSTAT, VCOUNT and an IF bit, one access every 20 clocks. It prints the probe's own CSV rows, which
// sim/ds/vcm.sh compares with the DS's. +cpu=0/1: which CPU's registers and interrupt. Beside it a check of every clock: with VCM the flag
// is the comparison, one interrupt for each rise with the enable set, and none else.
`timescale 1ns/1ps
module tb_vcm #(parameter bit VCM = 1);
    reg clk = 0; always #1 clk = !clk;
    reg rst = 1; int cpu = 0;
    reg io_req = 0, io_we = 0; reg [3:0] io_be = 0; reg [31:0] io_wdata = 0;
    wire [31:0] io_rdata; wire [8:0] vcount; wire line_start; wire [1:0] irq_vcount;
    nds_disp #(.VCM(VCM), .HBD(1), .TEX_IDXW(7), .OTEX_IDXW(8)) d (.clk, .rst, .vram_wr(1'b0), .w_v(1'b0), .w_vis(6'd0), .w_arm7(1'b0), .w_vbl(1'b0), .w_chg(1'b0), .w_view(3'd0),
        .io_req, .io_cpu(cpu[0]), .io_we, .io_be, .io_addr(11'h001), .io_wdata, .io_rdata, .powcnt1(16'h8203), .lcdc_ab(4'd0),
        .vcount, .line_start, .irq_vcount, .vr_ack(1'b0), .vr_rvalid(1'b0), .vr_rdata(64'd0), .l3d_rdata('0), .ff_jump(1'b0), .ff_hold(1'b0), .ff_skip(1'b0),
        .cap_ready(1'b1), .pal_we(1'b0), .oam_we(1'b0), .po_waddr(9'd0), .po_wdata(32'd0), .po_be(4'd0), .oam_cre(1'b0));
    longint cyc = 0; reg ifl = 0, ifc = 0; wire irq = irq_vcount[cpu[0]];
    always @(posedge clk) begin cyc <= cyc + 1; ifl <= irq || ifl && !ifc; end
    // every clock
    int rise = 0, irqs = 0, bad = 0; reg on_d = 0, en_d = 0; reg [1:0] irq_o = 0;
    wire on = vcount == {d.dstat[cpu[0]][7], d.dstat[cpu[0]][15:8]};
    always @(negedge clk) if (!rst && VCM) begin
        if (d.dstat[cpu[0]][2] && !on_d) begin rise += int'(en_d); if (irq != en_d) bad++; end else if (irq) bad++;
        irqs += int'(irq); if (irq_vcount[!cpu[0]]) bad++;
        on_d <= d.dstat[cpu[0]][2]; en_d <= d.dstat[cpu[0]][5];
    end
    reg on_q = 0; always @(posedge clk) on_q <= on;
    int lag = 0; always @(negedge clk) if (!rst && VCM && cyc > 20) begin lag <= d.dstat[cpu[0]][2] != on ? lag + 1 : 0; if (lag > 1) bad++; end   // (a write's clock behind at most)
    function automatic int now(); return int'(cyc / 2); endfunction
    task automatic acc(input bit we, input [3:0] be, input [31:0] v, output [31:0] r);
        repeat (18) @(posedge clk); #0.1 io_req = 1; io_we = we; io_be = be; io_wdata = v;
        @(posedge clk); #0.1 io_req = 0; @(negedge clk); r = io_rdata; @(posedge clk);
    endtask
    logic [31:0] x;
    task automatic vc(output int l); acc(0, 4'hF, 0, x); l = int'(x[24:16]); endtask
    task automatic match(input int line, input bit ie); logic [31:0] s; acc(0, 4'h3, 0, s); acc(1, 4'h3, (s & 32'h18) | (ie ? 32'h20 : 0) | (line & 255) << 8 | (line >> 8) << 7, x); endtask
    task automatic ack(); repeat (10) @(posedge clk); #0.1 ifc = 1; @(posedge clk); #0.1 ifc = 0; endtask
    task automatic to_line(input int line, input int after);
        int l, t; do vc(l); while (l == line); do vc(l); while (l != line); t = now(); while (now() - t < after) @(posedge clk);
    endtask
    task automatic look(output int v); acc(0, 4'h3, 0, x); v = int'(x[2]) | int'(ifl) << 1; endtask
    task automatic chain();
        for (int add = 0; add < 3; add++) for (int late = 0; late < 2; late++) begin
            string nm;           // (not late ? "late" : "early" in the call: that pads "late" with a space)
            int at[8], hits, m, t0, t; hits = 0; m = 50; nm = "early"; if (late != 0) nm = "late";
            match(300, 1); to_line(40, 100); match(m, 1); ack(); t0 = now();
            while (now() - t0 < 560190 - 4 * 2130) begin
                repeat (8) @(posedge clk); if (!ifl) continue;
                vc(at[hits]); hits++; ack();
                if (late) begin t = now(); while (now() - t < 1000) @(posedge clk); end
                if (add != 0) begin m += add; match(m, 1); end
                if (hits == 8) break;
            end
            acc(1, 4'h3, 0, x); ack();
            $display("vcm_chain%0d_%s,hits,%0d", add, nm, hits);
            for (int i = 0; i < hits; i++) $display("vcm_chain%0d_%s,line%0d,%0d", add, nm, i, at[i]);
        end
    endtask
    task automatic live(input string n, input int m0, input bit ie0, input int m1, input bit ie1, input bit b, input int m2);
        for (int r = 0; r < 3; r++) begin
            int v[10], t;
            match(m0, ie0); to_line(45, 0); ack(); to_line(50, 300); t = now();
            look(v[0]); ack();
            if (b) acc(1, 4'h2, (m1 & 255) << 8, x); else match(m1, ie1);
            look(v[1]); while (now() - t < 200) @(posedge clk);
            look(v[2]); while (now() - t < 600) @(posedge clk);
            look(v[3]); ack(); if (m2 >= 0) match(m2, 1);
            look(v[4]); while (now() - t < 800) @(posedge clk);
            look(v[5]); to_line(51, 100); look(v[6]); to_line(52, 100); look(v[7]); ack();
            to_line(50, 100); look(v[8]); to_line(51, 100); look(v[9]);
            acc(1, 4'h3, 0, x); ack();
            $display("vcm_%s,ok%0d,1", n, r);
            for (int i = 0; i < 10; i++) $display("vcm_%s,%0d,%0d", n, 10 * r + i, v[i]);
        end
    endtask
    initial begin
        void'($value$plusargs("cpu=%d", cpu)); repeat (8) @(posedge clk); #0.1 rst = 0;
        chain();
        live("control", 50, 1, 50, 1, 0, -1); live("to_current", 200, 1, 50, 1, 0, -1); live("byte", 200, 1, 50, 1, 1, -1);
        live("away_back", 50, 1, 200, 1, 0, 50); live("enable", 50, 0, 50, 1, 0, -1);
        $display("# clocks: %0d bad, %0d interrupts for %0d rises", bad, irqs, rise); $finish;
    end
endmodule
