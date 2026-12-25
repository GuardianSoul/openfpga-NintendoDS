// gpu3d_lane32 (gpu3d_gxeng M32: gpu3d_lmacu 27x27 unsigned and gpu3d_lmac2 18x18 twice) under Intel's model (lmac_vendor.py), against
// sum <= en ? (ld ? 0 : sum) + v_r w_r : sum, the operands a clock before, modulo 2^44
`timescale 1ns/1ps
module tb;
    reg clk = 0;
    always #5 clk = ~clk;
    reg [31:0] v = 0, w = 0;
    reg en = 0, ld = 0;
    wire [43:0] m; wire [16:0] x;
    gpu3d_lane32 dut (.clk(clk), .v(v), .w(w), .en(en), .ld(ld), .m(m), .x(x));
    wire [43:0] q = m + {x, 27'd0};
    reg [63:0] v_r, w_r; reg [43:0] s; reg known = 0;
    wire [63:0] p = v_r * w_r;
    integer seed = 83, checks = 0, loads = 0, holds = 0;
    always @(posedge clk) begin
        v_r <= {{32{v[31]}}, v}; w_r <= {{32{w[31]}}, w};
        if (en) begin
            s <= (ld ? 44'd0 : s) + p[43:0];
            if (ld) known <= 1;
        end
    end
    function automatic [31:0] corner(input integer k);
        case (k % 10)
            0: corner = 32'h80000000; 1: corner = 32'h7FFFFFFF; 2: corner = 32'hFFFFFFFF; 3: corner = 32'h07FFFFFF; 4: corner = 32'h08000000;
            5: corner = 32'hF8000000; 6: corner = 32'hF7FFFFFF; 7: corner = 32'h0001FFFF; 8: corner = 32'h00020000; default: corner = 32'h04000000;
        endcase
    endfunction
    initial begin
        for (integer i = 0; i < 40000; i++) begin
            @(negedge clk);
            if (known) begin
                if (q !== s) $fatal(1, "LMAC mismatch at %0d: lane %h sum %h", i, q, s);
                checks++;
            end
            v = $random(seed); w = $random(seed);
            if (i % 7 == 0) v = corner(i / 7);
            if (i % 11 == 0) w = corner(i / 11);
            en = ($unsigned($random(seed)) % 4) != 0;
            ld = i < 3 || ($unsigned($random(seed)) % 5) == 0;
            if (en && ld) loads++;
            if (!en) holds++;
        end
        if (checks < 39000 || loads < 1000 || holds < 1000) $fatal(1, "LMAC coverage checks %0d loads %0d holds %0d", checks, loads, holds);
        $display("PASS LMAC checks=%0d loads=%0d holds=%0d", checks, loads, holds);
        $finish;
    end
endmodule
