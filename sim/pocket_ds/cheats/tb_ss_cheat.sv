// nds_ss with the cheats' trap (docs/results/cheats-20261222), random register writes, VBlanks, sleep and savestate requests:
//   u0 (CHEATS 0) against the version before (old_ss): every output equal, ctrap and the two new status bits 0
//   u1 (CHEATS 1) against the version before, which never sees a turn-on's byte 3: every old output equal
//   u1's ctrap and con against a plain model
`default_nettype none
module tb_ss_cheat;
    reg clk = 0, clk74 = 0; always #15 clk = ~clk; always #6.7 clk74 = ~clk74;
    reg rst = 1, io_req = 0, io_we = 0, io_cpu = 0, vbl = 0, wake7 = 0, k1 = 0, off = 0, hv = 1, chen = 1, start = 0, load = 0, rn = 1, other = 0;
    reg [3:0] io_be = 0; reg [23:2] io_addr = 0; reg [31:0] io_wdata = 0;
    wire on_w = io_req && io_we && io_addr == 22'h0003C7 && io_be[3] && io_wdata[28];
    wire [6:0] r0, r1; wire [4:0] ro, rp; wire c0, c1;
    localparam W = 34;
    wire [W-1:0] o0, o1, oo, op;
`define P(o, be, r) .clk(clk), .rst(rst), .io_req(io_req), .io_we(io_we), .io_cpu(io_cpu), .io_be(be), .io_addr(io_addr), .io_wdata(io_wdata), .rd_bits(r), \
        .vbl(vbl), .wake7(wake7), .k1(k1), .off(off), .hv(hv), .c9rst(1'b0), .svw(1'b0), .gone(1'b0), .lid(o[0]), .trap(o[1]), .mode(o[2]), .page(o[6:3]), .gxpage(o[13:7]), .clk_74a(clk74), .start(start), .load(load), .rn(rn), \
        .other(other), .tsv(1'b0), .tack(1'b0), .fls(1'b0), .prq(1'b0), .blk(o[14]), .rerun(o[15]), .ack(o[16]), .busy(o[17]), .ok(o[18]), .err(o[19]), .pages(o[31:20]), .rd_run(o[32])
    nds_ss #(.CHEATS(0)) u0 (`P(o0, io_be, r0), .chen(chen), .ctrap(c0));
    nds_ss #(.CHEATS(1)) u1 (`P(o1, io_be, r1), .chen(chen), .ctrap(c1));
    old_ss uo (`P(oo, io_be, ro));
    old_ss up (`P(op, io_be & {!on_w, 3'b111}, rp));
    assign {o0[33], o1[33], oo[33], op[33]} = 0;
    reg m_con = 0, m_trap = 0, m_slp = 0; integer bad = 0, seen = 0, slept = 0, ons = 0, svt = 0, n = 200000, hcs = 0, offs = 0;
    wire hc = io_req && io_we && io_cpu && io_addr == 22'h0000C0 && io_be[1] && io_wdata[15:8] == 8'hC0;
    always @(posedge clk) begin
        // the model: at a VBlank with cheats on, the DS awake and not switched off the trap rises, and stays until the turn-on write or a reset
        if (rst || on_w) m_trap <= 0; else if (vbl && m_con && chen && !m_slp && !off) m_trap <= 1;
        if (on_w) m_con <= 1;
        if (rst) m_slp <= 0; else if (hc) m_slp <= 1; else if (wake7) m_slp <= 0;
        if (o0 !== oo || r0 !== {2'b00, ro} || c0 !== 1'b0) begin bad <= bad + 1; if (bad < 5) $display("%0t CHEATS 0: %h %h, before %h %h, ctrap %b", $time, o0, r0, oo, ro, c0); end
        if (o1 !== op || r1[4:0] !== rp) begin bad <= bad + 1; if (bad < 5) $display("%0t CHEATS 1: %h %h, before %h %h", $time, o1, r1, op, rp); end
        if (c1 !== m_trap || r1[6:5] !== {m_con, m_trap}) begin bad <= bad + 1; if (bad < 5) $display("%0t ctrap %b status %b, model %b %b", $time, c1, r1[6:5], m_con, m_trap); end
        if (vbl && m_con && chen && !m_slp) seen <= seen + 1; if (vbl && m_con && !chen) offs <= offs + 1; if (vbl && m_con && m_slp) slept <= slept + 1; if (on_w) ons <= ons + 1; if (o1[1]) svt <= svt + 1; if (hc) hcs <= hcs + 1;
    end
    initial begin
        repeat (8) @(negedge clk); rst = 0;
        repeat (n) begin
            @(negedge clk);
            rst = $urandom % 20000 == 0; vbl = $urandom % 50 == 0; wake7 = $urandom % 60 == 0; k1 = $urandom % 9 == 0; off = $urandom % 7 == 0; if ($urandom % 500 == 0) chen = $urandom % 3 != 0; if ($urandom % 800 == 0) hv = $urandom % 4 != 0;
            io_req = $urandom % 3 == 0; io_we = $urandom % 4 != 0; io_cpu = $urandom; io_be = $urandom % 3 == 0 ? 4'h8 : $urandom;
            io_addr = $urandom % 3 == 0 ? 22'h0000C0 : $urandom % 6 == 0 ? $urandom : 22'h0003C7;
            io_wdata = $urandom; if (io_addr == 22'h0000C0) io_wdata[15:8] = $urandom % 2 ? 8'hC0 : 8'h80;
            if ($urandom % 3 != 0) io_wdata[28] = 0;
        end
        if (seen < 1000 || slept < 50 || ons < 500 || svt < 200 || offs < 200) begin $display("too little happened: %0d %0d %0d %0d (%0d)", seen, slept, ons, svt, hcs); bad = bad + 1; end
        $display("%s: %0d clocks, %0d traps' VBlanks, %0d asleep, %0d turn-ons, %0d clocks of a savestate's trap, %0d wrong", bad ? "FAIL" : "PASS", n, seen, slept, ons, svt, bad);
        $finish;
    end
    always @(negedge clk74) begin start = $urandom % 3000 == 0; load = !start && $urandom % 3000 == 0; other = $urandom % 500 == 0; rn = $urandom % 20 != 0; end
endmodule
`default_nettype wire
