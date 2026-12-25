// gpu3d_gxlight3 (new) against gpu3d_gxlight3_old (run.sh's REF), every output at every clock, on random traffic as the engine sends it
// (gpu3d_gxeng: the front's go_* conditions, the microcode's writes while the front waits). See run.sh.
module tb;
    parameter bit LST = 1'b1;
    logic clk = 0, clk_2x = 0, rst = 1;
    always begin
        clk = 1; clk_2x = 1; #5 clk_2x = 0; #5 clk_2x = 1; clk = 0; #5 clk_2x = 0; #5;
    end
    logic        lm_we = 0, we = 0, start = 0, start_lv = 0, st_we = 0, hold = 0;
    logic        dv_ok = 1;                // a direction can go: always for a REF without the port (before 5518ceecf), else at random
    wire         o_dw, n_dw;
    wire  [3:0]  o_da, n_da;
    wire  [10:0] o_dd, n_dd;
    logic [3:0]  lm_d = 0;
    logic [10:0] wa = 0;
    logic [31:0] wd = 0, st_d = 0;
    logic [1:0]  st_k = 0;
    wire  [29:0] nrm = st_d[29:0];
    typedef struct packed { logic rdy, busy, lvb, fin, land; logic [29:0] nr; logic cw; logic [10:0] cwa; logic [31:0] cwd; } out_t;
    out_t o, n, o_c, n_c;
    gpu3d_gxlight3_old #(.LMF(1'b1), .LST(LST)) u_o (
`ifdef REF_DV
        .dv_ok, .dv_we(o_dw), .dv_a(o_da), .dv_d(o_dd),
`endif
        .clk, .clk_2x, .rst, .lm_we, .lm_d, .we, .wa, .wd, .start, .nrm, .start_lv, .st_we, .st_k, .st_d, .hold,
        .rdy(o.rdy), .busy(o.busy), .lvb(o.lvb), .fin(o.fin), .land(o.land), .nr(o.nr), .cw(o.cw), .cwa(o.cwa), .cwd(o.cwd));
    gpu3d_gxlight3     #(.LMF(1'b1), .LST(LST)) u_n (.dv_ok, .dv_we(n_dw), .dv_a(n_da), .dv_d(n_dd), .clk, .clk_2x, .rst, .lm_we, .lm_d, .we, .wa, .wd, .start, .nrm, .start_lv, .st_we, .st_k, .st_d, .hold,
        .rdy(n.rdy), .busy(n.busy), .lvb(n.lvb), .fin(n.fin), .land(n.land), .nr(n.nr), .cw(n.cw), .cwa(n.cwa), .cwd(n.cwd));
    longint cyc = 0, bad = 0, nrms = 0, lvs = 0, cols = 0, mid = 0, stw = 0, resets = 0, both = 0;
    int n_cyc, quiet, clr, mode, r;
    function automatic logic [31:0] mtx(input int i);                       // a matrix word: near a turn, or anything
        if (mode % 3 == 0) return $urandom;
        if (mode % 3 == 1) return i % 5 == 0 ? ($urandom_range(0, 1) ? 32'h1000 : -32'h1000) : 32'($urandom_range(0, 1024)) - 32'd512;
        return 32'($urandom_range(0, 8191)) - 32'd4096;
    endfunction
    function automatic logic [9:0] comp();
        case ($urandom_range(0, 5))
            0: return 10'h1FF;
            1: return 10'h200;
            2: return 10'd0;
            3: return 10'($urandom_range(0, 200)) - 10'd100;
            default: return 10'($urandom);
        endcase
    endfunction
    initial begin
        if (!$value$plusargs("cycles=%d", n_cyc)) n_cyc = 1000000;
        repeat (6) @(posedge clk);
        quiet = 0; clr = 0; mode = 1;
        while (cyc < n_cyc) begin
            @(negedge clk);
            // half a clock after the edge; the outputs are registers of clk
`ifdef REF_DV
            dv_ok = $urandom_range(0, 3) != 0;
`endif
            lm_we = 0; we = 0; start = 0; start_lv = 0; st_we = 0;
            hold = $urandom_range(0, 99) < (cyc[13] ? 5 : 30);
            if (rst) begin rst = 0; clr = 0; quiet = 0; end
            else if (clr < 1024) begin                                      // the reset routine's clear
                if ($urandom_range(0, 3) != 0) begin we = 1; wa = 11'(clr); wd = 0; clr++; end
            end else if ($urandom_range(0, 199999) == 0) begin rst = 1; resets++; mode++; end
            else begin
                quiet = n.busy || n.lvb ? 0 : quiet + 1;
                r = $urandom_range(0, 99);
                st_d = {2'($urandom), comp(), comp(), comp()};
                if (quiet > 3 && r < 25) begin                              // the microcode's writes (a run of them: the front waits)
                    we = 1; wd = $urandom;
                    case ($urandom_range(0, LST ? 3 : 7))
                        0, 1: begin r = $urandom_range(0, 15); wa = 11'h020 + 11'(r); wd = mtx(r); end
                        2: wa = 11'h180 + 11'($urandom_range(0, 127));
                        3: wa = 11'h200 + 11'($urandom_range(0, 255));
                        4: wa = 11'h161 + 11'($urandom_range(0, 2));
                        5: wa = 11'h0E1;
                        default: begin wa = 11'h100 + 11'($urandom_range(0, 63)); if ($urandom_range(0, 1)) wd &= 32'h3FF; end
                    endcase
                end else if (LST && !n.busy && r < 45) begin                // a material or a light's colour
                    st_we = 1; st_k = 2'($urandom_range(0, 2)); if (st_k == 2) st_k = 3; stw++;
                    if ($urandom_range(0, 3) == 0) st_d = st_d | 32'h3FFFFFFF;
                end else if (r < 49) begin lm_we = 1; lm_d = $urandom_range(0, 3) == 0 ? 4'd0 : 4'($urandom); end
                else if (n.rdy && r < (cyc[14] ? 100 : 60)) begin
                    start = 1; start_lv = LST && $urandom_range(0, 9) < (cyc[15] ? 5 : 1);
                    // straight along z: with a near turn a light's z of 511, whose SpecRecip is 2^18 (GXL3_RC18_MUT)
                    if ($urandom_range(0, 7) == 0) st_d[29:0] = {$urandom_range(0, 1) ? 10'h1FF : 10'h201, 20'd0};
                    if (start_lv) lvs++; else nrms++;
                    if (n.busy && n.lvb) both++;
                end
                if ($urandom_range(0, 9999) == 0) mode++;
                if (st_we || start || lm_we) quiet = 0;
            end
            @(posedge clk); #1;
            cyc++;
            o_c = o; n_c = n;
            if (n.cw) cols++;
            if (n.cw && n.cwd[16:12] != 5'd0 && n.cwd[16:12] != 5'd31) mid++;
            // (cwa and cwd belong to cw: the engine takes them with it)
            if (!o.cw) begin o_c.cwa = '0; o_c.cwd = '0; end
            if (!n.cw) begin n_c.cwa = '0; n_c.cwd = '0; end
`ifdef REF_DV
            if (o_c != n_c || o_dw != n_dw || n_dw && {o_da, o_dd} != {n_da, n_dd}) begin
`else
            if (o_c != n_c) begin
`endif
                bad++;
                if (bad < 10) $display("DIFFERENT clock %0d: old %h new %h", cyc, o, n);
                if (bad > 1000) break;
            end
        end
        if (bad == 0 && cols < cyc / 100) $write("LIGHT3 STUCK"); else if (bad == 0) $write("LIGHT3 SAME"); else $write("LIGHT3 DIFFERENT");
        $display(": %0d clocks, %0d NORMALs, %0d LIGHT_VECTORs (%0d starts beside both), %0d materials, %0d resets; %0d colour words (%0d neither 0 nor 31), %0d differences",
                 cyc, nrms, lvs, both, stw, resets, cols, mid, bad);
        $finish;
    end
endmodule
