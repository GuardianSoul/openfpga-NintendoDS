// gpu2d_cgen GLF against the count, both the RTL's own module with the same inputs: the two numbers must go together one to one over
// three rounds (each value of the count always with the same value of the shift register, and the other way), 1,023 of them, never 0;
// the scrubber's outputs equal in every clock
module tb;
    logic clk = 0; always #5 clk = ~clk;
    logic clear = 0, idle = 0;
    wire [9:0] g0, g1; wire [19:0] o0, o1; wire [7:0] s0, s1, q0, q1; wire v0, v1;
    gpu2d_cgen #(.SW(8), .GW(10), .GLF(0)) u0 (.clk, .clear, .sel(1'b0), .idle, .gen(g0), .gen_o(o0), .scrub(s0), .scrub_q(q0), .scrub_v(v0));
    gpu2d_cgen #(.SW(8), .GW(10), .GLF(1)) u1 (.clk, .clear, .sel(1'b0), .idle, .gen(g1), .gen_o(o1), .scrub(s1), .scrub_q(q1), .scrub_v(v1));
    int to1[1024], to0[1024], n = 0, bad = 0, jobs = 0;
    initial begin
        u0.scrub = 8'd0; u1.scrub = 8'd0;                      // (as the chip powers up)
        for (int i = 0; i < 1024; i++) begin to1[i] = -1; to0[i] = -1; end
        while (jobs < 3 * 1023 + 7) begin
            @(negedge clk);
            if (to1[g0] == -1 && to0[g1] == -1) begin to1[g0] = g1; to0[g1] = g0; n++; end
            else if (to1[g0] != g1 || to0[g1] != g0) begin if (bad == 0) $display("job %0d: the count %0d goes with %0d, now %0d; that one was the count's %0d", jobs, g0, to1[g0], g1, to0[g1]); bad++; end
            if (g1 == 0 || o1 != {g1, g1} || s0 != s1 || q0 != q1 || v0 !== v1) bad++;
            clear = $urandom_range(0, 2) == 0; idle = 1'b1; jobs += int'(clear);
        end
        $display("%0d jobs, %0d pairs of numbers, %0d wrong", jobs, n, bad);
        if (bad == 0 && n == 1023) $display("CGEN PASS"); else $display("CGEN FAIL");
        $finish;
    end
endmodule
