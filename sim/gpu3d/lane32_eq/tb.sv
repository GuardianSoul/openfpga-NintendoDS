// gpu3d_lane32 (gpu3d_gxeng M32: a vector lane on 32-bit words, two DSP blocks) against the engine's scalar MAC (g_a4's three
// blocks) and against a plain 64-bit accumulator, bits 0..43, at every clock after the first load. Operands: random 32-bit words, small
// and near-boundary ones, and all pairs of the corner list; 1 to 6 accumulated steps with gaps (en low) between them.
module tb (input logic clk);
    logic [31:0] v = 0, w = 0;
    logic        en = 0, ld = 0;
    wire  [43:0] m;
    wire  [16:0] x;
    gpu3d_lane32 dut (.clk, .v, .w, .en, .ld, .m, .x);
    wire  [43:0] q = m + {x, 27'd0};
    // the scalar MAC as g_a4 builds it (LD, ADD)
    logic [31:0] a32; logic [47:0] a16; logic [63:0] a0;
    gpu3d_lmac  #(.WA(20), .WB(17), .WR(32)) u_m32 (.clk, .a(20'($signed(v[31:16]))), .b(17'($signed(w[31:16]))), .en, .ld, .q(a32));
    gpu3d_lmac2 #(.WA(17), .WB(17), .WR(48)) u_m16 (.clk, .a0(17'($signed(v[31:16]))), .b0({1'b0, w[15:0]}), .a1({1'b0, v[15:0]}), .b1(17'($signed(w[31:16]))), .en, .ld, .q(a16));
    gpu3d_lmac  #(.WA(20), .WB(17), .WR(64)) u_m0  (.clk, .a({4'd0, v[15:0]}), .b({1'b0, w[15:0]}), .en, .ld, .q(a0));
    wire  [63:0] acc = ({a32, 32'd0} + {a16, 16'd0} + a0) ^ 64'h8000_0000_0000_0000;
    logic [63:0] v_r = 0, w_r = 0, s = 0;
    logic        known = 0;
    localparam int NC = 24;
    logic [31:0] cv [0:NC-1];
    initial begin
        cv = '{32'h0, 32'h1, 32'hFFFFFFFF, 32'h7FFFFFFF, 32'h80000000, 32'h80000001, 32'h03FFFFFF, 32'h04000000, 32'h04000001, 32'h07FFFFFF,
               32'h08000000, 32'h08000001, 32'hF8000000, 32'hF7FFFFFF, 32'hFBFFFFFF, 32'hFC000000, 32'h0001FFFF, 32'h00020000, 32'hFFFE0000,
               32'hFFFDFFFF, 32'h00001000, 32'hFFFFF000, 32'h40000000, 32'hC0000000};
    end
    logic [31:0] lf = 32'h1ACE5EED;
    function automatic [31:0] nx(input [31:0] r); nx = r ^ (r << 13); nx = nx ^ (nx >> 17); nx = nx ^ (nx << 5); endfunction
    longint n = 0, chk = 0, loads = 0, big = 0, N = 0;
    int     bad = 0;
    initial if (!$value$plusargs("n=%d", N)) N = 4000000;
    logic [31:0] r0, r1, r2;
    always_ff @(posedge clk) begin
        r0 = nx(lf); r1 = nx(r0); r2 = nx(r1); lf <= r2;
        // the reference takes what the blocks take
        v_r <= {{32{v[31]}}, v}; w_r <= {{32{w[31]}}, w};
        if (en) begin s <= (ld ? 64'd0 : s) + v_r * w_r; known <= known || ld; end
        if (known) begin
            chk <= chk + 1;
            if (q != s[43:0] || acc != s) begin
                bad <= bad + 1;
                if (bad < 5) $display("lane32 differs at %0d: lane %011x scalar %016x sum %016x", n, q, acc, s);
            end
        end
        // operands (a load's or a step's enable is a clock behind its operands, as the lanes')
        if (n < NC * NC * 4) begin v <= cv[int'(n / 4) % NC]; w <= cv[int'(n / 4) / NC]; end
        else case (r2[2:0])
            3'd0, 3'd1, 3'd2: begin v <= r0; w <= r1; end
            3'd3: begin v <= {{16{r0[15]}}, r0[15:0]}; w <= r1; end
            3'd4: begin v <= r0; w <= {{16{r1[15]}}, r1[15:0]}; end
            3'd5: begin v <= cv[int'(r0[7:0]) % NC] + {{29{r0[10]}}, r0[10:8]}; w <= cv[int'(r1[7:0]) % NC] + {{29{r1[10]}}, r1[10:8]}; end
            3'd6: begin v <= cv[int'(r0[7:0]) % NC]; w <= r1; end
            default: begin v <= {{5{r0[26]}}, r0[26:0]}; w <= {{5{r1[26]}}, r1[26:0]}; end
        endcase
        ld <= n < 4 || r2[5:3] == 3'd0 || r2[5:3] == 3'd1; en <= r2[7:6] != 2'd0;
        if (en && ld) loads <= loads + 1;
        if (en && (v_r[31:26] != {6{v_r[31]}}) && (w_r[31:26] != {6{w_r[31]}})) big <= big + 1;
        n <= n + 1;
        if (n == N) begin
            $display("lane32: %0d clocks, %0d checked, %0d loads, %0d steps with both factors past 26 bits, %0d different: %s", n, chk, loads, big, bad,
                     bad == 0 && chk > N / 2 && loads > N / 20 && big > N / 20 ? "SAME" : bad != 0 ? "DIFFERENT" : "TOO LITTLE COVERED");
            $finish;
        end
    end
endmodule
