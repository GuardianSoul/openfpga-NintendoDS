// gpu3d_gxlight2 with TSP2 (n) beside the one without it (o): busy, fin and the colour writes the same in every clock, and nr while the unit
// works, on random NORMALs, lights, materials and matrices, a start as soon as the unit is free, and other values on nrm between starts
module tb;
    logic clk = 0, clk_2x = 0, rst = 1;
    always begin clk = 1; clk_2x = 1; #5 clk_2x = 0; #5 clk_2x = 1; clk = 0; #5 clk_2x = 0; #5; end
    logic lm_we = 0, we = 0, start = 0, hold = 0; logic [3:0] lm_d = 0; logic [10:0] wa = 0; logic [31:0] wd = 0; logic [29:0] nrm = 0;
    typedef struct packed { logic busy, fin; logic [29:0] nr; logic cw; logic [10:0] cwa; logic [31:0] cwd; } out_t;
    out_t o, n, oc, nc;
    gpu3d_gxlight2 #(.LMF(1'b1), .TSP2(1'b0)) u_o (.*, .busy(o.busy), .fin(o.fin), .nr(o.nr), .cw(o.cw), .cwa(o.cwa), .cwd(o.cwd));
    gpu3d_gxlight2 #(.LMF(1'b1), .TSP2(1'b1)) u_n (.*, .busy(n.busy), .fin(n.fin), .nr(n.nr), .cw(n.cw), .cwa(n.cwa), .cwd(n.cwd));
    longint cyc = 0, bad = 0, nrms = 0, cols = 0, idle = 0, b2b = 0; int n_cyc, clr = 0, r, q = 0;
    initial begin
        if (!$value$plusargs("cycles=%d", n_cyc)) n_cyc = 3000000;
        repeat (6) @(posedge clk);
        while (cyc < n_cyc && bad < 1000) begin
            @(negedge clk);
            lm_we = 0; we = 0; start = 0; hold = $urandom_range(0, 9) == 0; nrm = 30'($urandom); wd = $urandom; r = $urandom_range(0, 99);
            if (rst) begin rst = 0; clr = 0; end
            else if (clr < 1024) begin we = 1; wa = 11'(clr); wd = 0; clr++; end
            else if ($urandom_range(0, 199999) == 0) rst = 1;
            else if (!n.busy) begin
                q++;
                if (r < (cyc[14] ? 90 : 30)) begin start = 1; nrms++; if (q == 1) b2b++; end
                else if (r < 95 && q > 3) begin
                    we = 1;
                    case ($urandom_range(0, 5))
                        0, 1: begin wa = 11'h020 + 11'($urandom_range(0, 15)); wd = 32'($urandom_range(0, 8191)) - 32'd4096; end
                        2: wa = 11'h180 + 11'($urandom_range(0, 127));
                        3: wa = 11'h161 + 11'($urandom_range(0, 2));
                        4: wa = 11'h0E1;
                        default: wa = 11'h100 + 11'($urandom_range(0, 63));
                    endcase
                end else if (r >= 95) begin lm_we = 1; lm_d = 4'($urandom); end
            end else q = 0;
            @(posedge clk); #1; cyc++; oc = o; nc = n;
            if (!o.busy) begin if (o.nr != n.nr) idle++; oc.nr = '0; nc.nr = '0; end
            if (o.cw) cols++; else begin oc.cwa = '0; oc.cwd = '0; end
            if (!n.cw) begin nc.cwa = '0; nc.cwd = '0; end
            if (oc != nc) begin bad++; if (bad < 4) $display("DIFFERENT clock %0d: old %h new %h", cyc, o, n); end
        end
        $display("LIGHT2 %0s: %0d clocks, %0d NORMALs (%0d in the first free clock), %0d colour words, %0d idle clocks with another nr, %0d differences",
            bad != 0 ? "DIFFERENT" : cols < nrms * 2 || idle == 0 || b2b == 0 ? "STUCK" : "SAME", cyc, nrms, b2b, cols, idle, bad);
        $finish;
    end
endmodule
