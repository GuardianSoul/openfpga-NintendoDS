// The ROM cache's SDRAM port as on the card (nds_sdram_words, nds_sdram_bport bp_cache, nds_bport_share) with RREG as given: two clients with random requests
// (A quads, singles and writes, B singles) and a controller that takes a request after a random wait and answers 5 clk_mem later at the earliest, a word every second clock at most.
// Every word must reach its client, in order, with its request's data, and never before its request's c_ready. sim/pocket_ds/bport_rreg/run.sh
`timescale 1ns/1ns
module tb #(parameter bit RREG = 1);
    logic clk_bus = 0, clk_mem = 0, reset = 1;
    always #15 clk_bus = !clk_bus;                          // (as on the card, nds_pll_ds: clk_mem is 3 x clk_bus, the edges of one PLL)
    always #5 clk_mem = !clk_mem;
    logic a_valid = 0, a_write = 0, a_quad = 0, b_valid = 0;
    logic [23:0] a_addr = 0, b_addr = 0; logic [31:0] a_wdata = 0; logic [3:0] a_be = 0;
    wire a_ready, a_rvalid, b_ready, b_rvalid, sh_valid, sh_write, sh_quad, sh_ready, sh_rvalid;
    wire [23:0] sh_addr; wire [31:0] sh_wdata, r_data; wire [3:0] sh_be;
    nds_bport_share x_share (.b_low(1'b0), .clk(clk_bus), .reset, .a_valid, .a_write, .a_quad, .a_addr, .a_wdata, .a_be, .a_ready, .a_rvalid, .b_valid, .b_addr, .b_ready, .b_rvalid,
        .c_valid(sh_valid), .c_write(sh_write), .c_quad(sh_quad), .c_addr(sh_addr), .c_wdata(sh_wdata), .c_be(sh_be), .c_ready(sh_ready), .r_valid(sh_rvalid), .b_own());
    wire m_valid, m_we; wire [23:0] m_addr; wire [3:0] m_n, m_be; wire [31:0] m_wdata;
    logic m_take = 0; logic [7:0] w_valid = 0; logic [31:0] w_data = 0; wire [7:0] o_v; wire [31:0] o_d;
    nds_sdram_words #(.N(8), .SEL(8'b00001010), .A(3)) words_bus (.clk_mem, .w_valid, .w_data, .rclk(clk_bus), .o_valid(o_v), .o_data(o_d));
    nds_sdram_bport #(.SHARED(1), .RREG(RREG)) bp_cache (.clk_bus, .clk_mem, .reset, .c_valid(sh_valid), .c_write(sh_write), .c_quad(sh_quad), .c_addr(sh_addr), .c_wdata(sh_wdata), .c_be(sh_be),
        .c_ready(sh_ready), .r_valid(sh_rvalid), .r_data, .m_valid, .m_nx(), .m_we, .m_addr, .m_n, .m_wdata, .m_be, .m_take, .w_valid(o_v[3]), .w_data(o_d));
    integer errors = 0, seed = 1, n = 400000, na = 0, nb = 0, nw = 0, words = 0, now = 0, lat = 0, latn = 0;
    task automatic err(input string m); errors++; if (errors < 6) $display("ERROR %0t %s", $time, m); endtask
    function automatic logic [31:0] val(input logic [23:0] a, input int k); return {a, 8'(k)} * 32'h9E3779B1; endfunction
    // the controller: one request at a time, up to two answers under way; a word is two of the memory's halves, so two clocks; now and then a word for the
    // bridge's port (1) in such a place
    integer wq_t [$]; logic [31:0] wq_d [$]; integer tk = -1, wl = 0;
    always @(posedge clk_mem) begin
        now <= now + 1; m_take <= 0; w_valid <= 0; w_data <= $urandom;
        if (m_valid && !m_take && tk < 0 && wq_t.size() < 5) tk <= now + $urandom % 6;
        if (tk >= 0 && now >= tk) begin
            m_take <= 1; tk <= -1;
            if (m_we) nw++; else for (int k = 0; k < m_n; k++) begin wq_t.push_back((k == 0 && wq_t.size() == 0 ? now + 5 + ($urandom % 3 ? 0 : $urandom % 20) : 0)); wq_d.push_back(val(m_addr, k)); end
        end
        if (wq_t.size() && now >= wq_t[0] && now > wl + 1) begin wl <= now; w_valid <= 8'b1000; w_data <= wq_d[0]; void'(wq_t.pop_front()); void'(wq_d.pop_front()); end
        else if (now > wl + 1 && $urandom % 9 == 0) begin wl <= now; w_valid <= 8'b0010; end
    end
    // the clients: a request held until its c_ready; the words asked for in order. A as nds_cart_cache (mem_busy): the next request possibly in the clock after a
    // write's c_ready or a read's last word; B's next one possibly in the clock after its c_ready. A and B never have the same address
    logic [31:0] ea [$], eb [$]; integer ta [$];
    integer bnow = 0;
    always @(posedge clk_bus) begin
        bnow <= bnow + 1;
        if (!reset) begin
            if (a_rvalid) begin words++; if (!ea.size()) err("A: a word before its c_ready, or one too many"); else begin if (r_data !== ea[0]) err($sformatf("A: word %h, not %h", r_data, ea[0])); void'(ea.pop_front()); lat += bnow - ta[0]; latn++; void'(ta.pop_front()); end end
            if (b_rvalid) begin words++; if (!eb.size()) err("B: a word before its c_ready, or one too many"); else begin if (r_data !== eb[0]) err($sformatf("B: word %h, not %h", r_data, eb[0])); void'(eb.pop_front()); end end
            if (a_valid && a_ready) begin
                na++; if (!a_write) for (int k = 0; k < (a_quad ? 4 : 1); k++) begin ea.push_back(val(a_addr, k)); ta.push_back(bnow); end
            end
            if (b_valid && b_ready) begin nb++; eb.push_back(val(b_addr, 0)); end
            if (a_valid && a_ready) a_valid <= 0;
            if ((!a_valid || a_ready) && ea.size() == 0) begin
                a_valid <= $urandom % 4 != 0; a_write <= $urandom % 5 == 0; a_quad <= $urandom % 3 != 0; a_addr <= {1'b0, 23'($urandom)}; a_wdata <= $urandom; a_be <= $urandom;
            end
            if (!b_valid || b_ready) begin b_valid <= $urandom % 9 == 0; b_addr <= {1'b1, 23'($urandom)}; end
        end
    end
    initial begin
        void'($value$plusargs("seed=%d", seed)); void'($value$plusargs("n=%d", n)); void'($urandom(seed));
        repeat (5) @(posedge clk_bus); reset <= 0; repeat (n) @(posedge clk_bus);
        if (ea.size() > 40 || eb.size() > 20) err($sformatf("%0d and %0d words never came", ea.size(), eb.size()));
        $display("%s RREG %0d: %0d and %0d requests, %0d writes, %0d words, %0d errors; A's words %0.3f clocks after c_ready", errors == 0 && words > 1000 ? "PASS" : "FAIL", RREG, na, nb, nw, words, errors, real'(lat) / latn);
        $finish;
    end
endmodule
