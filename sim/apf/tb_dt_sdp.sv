// nds_dt_sdp (one simple-dual-port M10K) against mf_datatable (two ports, sim/probe/mf_datatable_model.sv) on the
// traffic core_top_ds gives them: the bridge's writes (APF slot sizes) and reads (its address in the table's window for
// at least three clocks, the answer taken two clocks after the address); the core's nds_apf_host: the scan (16 entries,
// two words each, each read waited 4 clocks, restarted by hold) and then its three size words rewritten every clock in
// rotation (constant values). Every bridge answer and every scan sample must equal the reference's; at the end the 256
// words are read back through the bridge. +seed=N.
`timescale 1ns/1ps
module tb_dt_sdp;
    reg clk = 0; always #5 clk = !clk;
    reg [7:0] b_addr = 0; reg b_own = 0, b_wren = 0; reg [31:0] b_data = 0;
    reg [7:0] a_addr = 0; reg a_wren = 0; reg [31:0] a_data = 0;
    wire [31:0] nb, na, rb, ra; wire hold;
    nds_dt_sdp u_new (.clk, .b_addr, .b_own, .b_wren, .b_data, .b_q(nb), .a_addr, .a_wren, .a_data, .a_q(na), .a_hold(hold));
    mf_datatable u_ref (.address_a({2'b0, a_addr}), .address_b({2'b0, b_addr}), .clock_a(clk), .clock_b(clk), .data_a(a_data),
                        .data_b(b_data), .wren_a(a_wren), .wren_b(b_wren), .q_a(ra), .q_b(rb));
    integer seed = 1, errs = 0, breads = 0, ssamp = 0;
    function automatic integer rnd(input integer n); rnd = $urandom % n; endfunction
    // the bridge: 0 idle, 1 a write (slot sizes: words 0-127 except the host's), 2 a read held 3-6 clocks
    integer bmode = 0, bleft = 0;
    reg [1:0] bvalid = 0;           // a read's answer due (the address two clocks back was in the window)
    always @(posedge clk) begin
        bvalid <= {bvalid[0], b_own};
        if (bvalid[1] && nb !== rb) begin errs++; if (errs < 10) $display("FAIL bridge read %0d: new %08x ref %08x", b_addr, nb, rb); end
        if (bvalid[1]) breads++;
    end
    // the host: the scan, then the rotation (words 2*POS+1 for POS 4, 5, 6)
    integer phase = 0, e = 0, wsz = 0, wait_ = 0, rot = 0;
    always @(posedge clk) begin
        a_wren <= 0;
        if (phase == 1) begin
            if (hold) wait_ <= 0;
            else if (wait_ != 3) wait_ <= wait_ + 1;
            else begin
                wait_ <= 0; ssamp++;
                if (na !== ra) begin errs++; if (errs < 10) $display("FAIL scan %0d: new %08x ref %08x", a_addr, na, ra); end
                if (wsz == 1) begin wsz <= 0; e <= e + 1; if (e == 15) phase <= 2; a_addr <= 8'((e + 1) * 2); end
                else begin wsz <= 1; a_addr <= a_addr + 1; end
            end
        end else if (phase == 2) begin
            a_wren <= 1; rot <= (rot + 1) % 3;
            a_addr <= 8'(2 * (4 + rot) + 1); a_data <= 32'h1000 * (rot + 1);
        end
    end
    initial begin
        void'($value$plusargs("seed=%d", seed)); void'($urandom(seed));
        repeat (3) @(negedge clk);
        // load: the bridge writes the table
        for (int k = 0; k < 256; k++) begin b_addr = 8'(k); b_wren = 1; b_data = $urandom; @(negedge clk); end
        b_wren = 0;
        phase = 1; a_addr = 0;
        for (int t = 0; t < 20000; t++) begin
            if (bleft > 0) begin bleft--; if (bleft == 0) b_own = 0; end
            else begin
                bmode = rnd(10) < 7 ? 0 : rnd(2) + 1;
                b_wren = 0;
                if (bmode == 1) begin
                    automatic integer w = rnd(128);
                    if (w > 7 && w < 15 && w[0]) w = 0;                         // (not the host's words)
                    b_addr = 8'(w); b_wren = 1; b_data = $urandom;
                end else if (bmode == 2) begin b_addr = 8'(rnd(256)); b_own = 1; bleft = 3 + rnd(4); end
            end
            @(negedge clk);
            b_wren = 0;
        end
        b_own = 0; repeat (8) @(negedge clk);
        phase = 3;
        for (int k = 0; k < 256; k++) begin b_addr = 8'(k); b_own = 1; @(negedge clk); end
        b_own = 0; repeat (4) @(negedge clk);
        $display("%s errs %0d bridge reads %0d scan samples %0d (scan %s)", errs == 0 && ssamp == 32 ? "PASS" : "FAIL", errs, breads, ssamp, phase >= 2 ? "done" : "unfinished");
        $finish;
    end
endmodule
