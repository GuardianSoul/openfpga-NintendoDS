// nds_dcfifo with SPLIT 32 against SPLIT 0: the same full, valid, fill counts and rdata at every edge, under random traffic at three clock ratios.
//   iverilog -g2012 -s tb_dcfifo_split -o t sim/ds/tb_dcfifo_split.sv rtl/pocket/nds_cdc.sv && vvp t [+seed=N]        (-DDCFIFO_SPLIT_MUT must FAIL)
`timescale 1ns/1ps
module tb_dcfifo_split;
    localparam W = 56, A = 8;
    reg wclk = 0, rclk = 0, wr = 0, rd = 0; reg [W-1:0] wdata = 0; integer seed = 1, bad = 0, n = 0, pops = 0, fulls = 0, empties = 0, wp = 0, rp = 0, phase = 0;
    real wh = 7.458, rh = 4.972;                                            // 67.03 and 100.55 MHz
    initial if (!$value$plusargs("seed=%d", seed)) seed = 1;
    initial forever #(wh) wclk = !wclk;
    initial begin #1.3; forever #(rh) rclk = !rclk; end
    wire f0, f1, e0, e1, v0, v1, o0, o1; wire [A:0] wf0, wf1, wc0, wc1; wire [W-1:0] q0, q1;
    nds_dcfifo #(.W(W), .A(A), .RS(1), .SPLIT(0)) u0 (.wclk(wclk), .wreset(1'b0), .wr(wr), .wdata(wdata), .full(f0), .wempty(e0), .wfill(wf0), .wpcnt(wc0), .overflow(o0), .rclk(rclk), .rd(rd && v0), .valid(v0), .rdata(q0));
    nds_dcfifo #(.W(W), .A(A), .RS(1), .SPLIT(32)) u1 (.wclk(wclk), .wreset(1'b0), .wr(wr), .wdata(wdata), .full(f1), .wempty(e1), .wfill(wf1), .wpcnt(wc1), .overflow(o1), .rclk(rclk), .rd(rd && v1), .valid(v1), .rdata(q1));
    always @(negedge wclk) begin
        wr <= $urandom(seed) % 100 < wp; wdata <= {$urandom(seed), $urandom(seed)};
        if ({f0, e0, o0, wf0, wc0} !== {f1, e1, o1, wf1, wc1}) begin bad = bad + 1; if (bad < 5) $display("write side differs at %t", $time); end
        if (f0) fulls = fulls + 1;
    end
    always @(negedge rclk) begin
        rd <= $urandom(seed) % 100 < rp; n = n + 1;
        if (v0 !== v1 || q0 !== q1) begin bad = bad + 1; if (bad < 5) $display("read side differs at %t: %b %h, %b %h", $time, v0, q0, v1, q1); end
        if (rd && v0) pops = pops + 1;
        if (!v0) empties = empties + 1;
        if (n % 3000 == 0) begin                                            // another traffic: fills up, runs empty, both at full rate, trickles
            phase = phase + 1; wp = (phase % 5 == 0) ? 100 : (phase % 5 == 1) ? 90 : (phase % 5 == 2) ? 10 : (phase % 5 == 3) ? 50 : 3;
            rp = (phase % 7 == 0) ? 100 : (phase % 7 == 1) ? 5 : (phase % 7 == 2) ? 60 : (phase % 7 == 3) ? 100 : (phase % 7 == 4) ? 0 : (phase % 7 == 5) ? 30 : 95;
            if (phase % 40 == 13) rh = 7.458; if (phase % 40 == 26) rh = 5.61; if (phase % 40 == 39) rh = 4.972;
        end
        if (n == 600000) begin
            $display("%0d read clocks, %0d words popped, full in %0d write clocks, empty in %0d read clocks: %0d differences", n, pops, fulls, empties, bad);
            if (bad == 0 && pops > 50000 && fulls > 1000 && empties > 1000) $display("PASS"); else $display("FAIL"); $finish;
        end
    end
endmodule
