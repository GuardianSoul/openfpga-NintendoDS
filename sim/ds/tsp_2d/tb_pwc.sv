// nds_io PWC: pow2d (nds_disp's copy of POWCNT1 bits 9 and 1) against powcnt1 of the version before, every clock. Random accesses of
// both CPUs, a third of them to POWCNT1, all byte enables, held until io_ack as the fabric does; vr_busy at random, so that VRAMCNT
// writes wait (vc_wait) with the next access behind them; resets in between.
`timescale 1ns/1ps
module tb_pwc;
    logic clk = 0; always #5 clk = !clk;
    logic rst = 1, io_req = 0, io_we = 0, io_cpu = 0, vr_busy = 0, wt = 0;
    logic [3:0] io_be = 0; logic [23:2] io_addr = 0; logic [31:0] io_wdata = 0;
    wire a_n, a_o; wire [15:0] p_n, p_o; wire [1:0] c_n;
    `define P .clk, .rst, .io_req, .io_cpu, .io_we, .io_be, .io_addr, .io_wdata, .vr_busy, .snd_ack(1'b1), .snd_real(1'b1), .gx_ack(1'b1), .gx_real(1'b1), .wf_ack(1'b1)
    nds_io #(.NO_ID(1), .PWC(1)) u_new (`P, .io_ack(a_n), .powcnt1(p_n), .pow2d(c_n));
    old_nds_io #(.NO_ID(1)) u_old (`P, .io_ack(a_o), .powcnt1(p_o));
    longint bad = 0, wr = 0, held = 0, chg = 0, rs = 0; logic [1:0] l = 0;
    initial begin
        void'($urandom(7));
        repeat (4000000) begin
            @(negedge clk);
            if (c_n != {p_o[9], p_o[1]} || p_n != p_o || a_n != a_o) begin bad++; if (bad < 4) $display("MISMATCH %0t: copy %b, POWCNT1 %h", $time, c_n, p_o); end
            if (c_n != l) begin chg++; l = c_n; end
            rst = $urandom_range(0, 19999) == 0 || $time < 40; if (rst) begin rs++; wt = 0; end
            vr_busy = $urandom_range(0, 7) != 0;
            io_req = 0;
            if (wt && a_o) wt = 0;
            if (wt) held++;
            else if (!rst && $urandom_range(0, 2) == 0) begin
                io_req = 1; wt = 1; io_we = $urandom_range(0, 3) != 0; io_cpu = $urandom_range(0, 3) == 0; io_be = 4'($urandom); io_wdata = $urandom;
                case ($urandom_range(0, 5))
                    0, 1: io_addr = 22'h0C1;
                    2: io_addr = 22'h090 + 22'($urandom_range(0, 2));
                    3: io_addr = 22'h0C0 + 22'($urandom_range(0, 3));
                    4: io_addr = 22'($urandom_range(0, 1023));
                    default: io_addr = 22'h0C1 | 22'(1 << $urandom_range(0, 21));       // (one address bit off, or itself)
                endcase
                if (io_we && io_addr == 22'h0C1 && !io_cpu) wr++;
            end
        end
        $display("PWC: %0d writes of POWCNT1, %0d changes of the copy, %0d clocks an access waited, %0d reset clocks, %0d mismatches", wr, chg, held, rs, bad);
        if (bad == 0 && wr > 1000 && chg > 1000) $display("PASS"); else $display("FAIL");
        $finish;
    end
endmodule
