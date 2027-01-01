// nds_top's boot loader with and without LDS (sim/ds/lds/run.sh): the same SDRAM data and answers, and after the load the same WiFi accesses,
// to both; every output is compared in every clock. Whole loads, loads cut off by a reset, and WiFi traffic between them.
module tb;
    logic clk = 0; always #5 clk = !clk;
    logic rst = 1, go = 0, sr_ack = 0, l_done = 0, wf_req = 0, io_we = 0, wm_ack = 0;
    logic [3:0] io_be = 0; logic [23:2] io_addr = 0; logic [31:0] io_wdata = 0, vs_rdata = 0, sr_rdata = 0;
    wire wf_on = io_addr[23:16] == 8'h80;
    typedef struct packed { logic sr_req, sr_we, running, l_req; logic [1:0] sr_sel; logic [17:0] sr_addr; logic [15:0] l_addr; logic [31:0] l_wdata;
        logic wf_ack, wf_irq, wm_req, wm_we; logic [31:0] wf_rdata, wm_wdata; logic [3:0] wm_be; logic [20:2] wm_addr; } o_t;
    o_t n, o;
`define DUT(M, I, V) M I (.clk, .rst, .go, .sr_ack, .l_done, .wf_req, .io_we, .wf_on, .wm_ack, .io_be, .io_addr, .io_wdata, .vs_rdata, .sr_rdata, \
        .sr_req(V.sr_req), .sr_we(V.sr_we), .running(V.running), .l_req(V.l_req), .sr_sel(V.sr_sel), .sr_addr(V.sr_addr), .l_addr(V.l_addr), .l_wdata(V.l_wdata), \
        .wf_ack(V.wf_ack), .wf_irq(V.wf_irq), .wm_req(V.wm_req), .wm_we(V.wm_we), .wf_rdata(V.wf_rdata), .wm_wdata(V.wm_wdata), .wm_be(V.wm_be), .wm_addr(V.wm_addr));
    `DUT(ld_new, u_n, n)
    `DUT(ld_old, u_o, o)
    int bad = 0, clocks = 0, words = 0, loads = 0, cut = 0, wf = 0, ports = 0, seed;
    logic [31:0] ram [0:65535]; bit seen [0:65535];
    // the SDRAM's word at an address, and noise on the bus in every other clock
    function automatic [31:0] mem(input [1:0] s, input [17:0] a); return {s, a, 12'h5A3} * 32'h9E3779B1 ^ 32'(a); endfunction
    always @(negedge clk) begin                    // compared after everything has settled; the bus's unused fields only while they count
        clocks++;
        if ({n.sr_req, n.sr_we, n.running, n.l_req, n.wf_ack, n.wf_irq, n.wm_req} !== {o.sr_req, o.sr_we, o.running, o.l_req, o.wf_ack, o.wf_irq, o.wm_req}
            || o.sr_req && {n.sr_sel, n.sr_addr} !== {o.sr_sel, o.sr_addr} || o.l_req && {n.l_addr, n.l_wdata} !== {o.l_addr, o.l_wdata}
            || o.wf_ack && n.wf_rdata !== o.wf_rdata || o.wm_req && {n.wm_we, n.wm_be, n.wm_wdata, n.wm_addr} !== {o.wm_we, o.wm_be, o.wm_wdata, o.wm_addr}) begin
            bad++; if (bad < 4) $display("clock %0d differs: new %h old %h", clocks, n, o);
        end
    end
    int sl = 0, ll = 0, ml = 0;
    always @(posedge clk) begin                    // the SDRAM, the SRAM's arbiter and nds_vram's save port answer after some clocks
        #1 sr_ack = 0; l_done = 0; wm_ack = 0; sr_rdata = $urandom;
        if (o.sr_req && !rst) begin if (sl == 0) begin sr_ack = 1; sr_rdata = mem(o.sr_sel, o.sr_addr); sl = 1 + $urandom_range(12); end else sl--; end
        if (o.l_req && !rst) begin if (ll == 0) begin l_done = 1; ram[o.l_addr] = n.l_wdata; seen[o.l_addr] = 1; words++; ll = $urandom_range(6); end else ll--; end
        if (o.wm_req && !rst) begin if (ml == 0) begin wm_ack = 1; vs_rdata = $urandom; ml = 2 + $urandom_range(7); end else ml--; end
    end
    task wifi(input bit w, input [15:0] a, input [31:0] d);
        @(negedge clk); io_we = w; io_addr = {8'h80, 2'b00, a[13:2]}; io_be = a[1] ? 4'hC : 4'h3; io_wdata = d; wf_req = 1; wf++;
        @(negedge clk); wf_req = 0; while (!o.wf_ack) @(negedge clk);
    endtask
    task load(input int stop);                     // stop: clocks until a reset, 0: the whole load
        rst = 1; repeat (3 + $urandom_range(5)) @(negedge clk); rst = 0; go = 0; repeat ($urandom_range(20)) @(negedge clk); go = 1; words = 0;
        foreach (seen[i]) seen[i] = 0;
        if (stop != 0) begin repeat (stop) @(negedge clk); cut++; end
        else begin
            while (!o.running) @(negedge clk);
            loads++;
            for (int i = 0; i < 11264; i++) begin
                automatic logic [1:0] s = i < 1024 ? 2'd0 : i < 5120 ? 2'd1 : 2'd3;
                automatic logic [17:0] a = i < 1024 ? 18'(i) : i < 5120 ? 18'(i - 1024) : i < 7168 ? 18'(i - 5120) : 18'(i - 7168) | 18'h2000;
                automatic logic [15:0] l = i < 1024 ? 16'h7000 + 16'(i) : i < 5120 ? 16'h6000 + 16'(i - 1024) : i < 7168 ? 16'h7800 + 16'(i - 5120) : 16'h9000 + 16'(i - 7168);
                if (!seen[l] || ram[l] !== mem(s, a)) begin bad++; if (bad < 8) $display("load %0d: SRAM word %h is %h, not %h", loads, l, ram[l], mem(s, a)); end
            end
            if (words != 11264) begin bad++; $display("load %0d: %0d words", loads, words); end
        end
    endtask
    task traffic(input int k);                     // the pointer is written before a port is used, as by a game after a start
        wifi(1, 16'h0058, 32'($urandom) & 32'h1FFE1FFE);
        repeat (k) begin
            automatic int r = $urandom_range(9);
            case (r)
                0: wifi(1, 16'h0058, $urandom); 1: wifi(1, 16'h0068, $urandom);
                2, 3, 4: begin wifi(0, 16'h0060, 0); ports++; end
                5, 6: begin wifi(1, 16'h0070, $urandom); ports++; end
                7: wifi($urandom_range(1), 16'h4000 + 16'($urandom_range(8191)) & 16'hFFFE, $urandom);
                default: wifi($urandom_range(1), 16'($urandom_range(1023)) & 16'hFFFE, $urandom);
            endcase
        end
    endtask
    initial begin
        if (!$value$plusargs("seed=%d", seed)) seed = 1; void'($urandom(seed));
        load(0); traffic(300);
        repeat (6) begin load(1 + $urandom_range(120000)); if ($urandom_range(1)) load(1 + $urandom_range(40)); load(0); traffic(300); end
        $display("%0d clocks, %0d whole loads of 11,264 words, %0d cut off by a reset, %0d WiFi accesses (%0d of the data ports): %0d differences",
                 clocks, loads, cut, wf, ports, bad);
        if (bad == 0 && loads == 7 && ports > 500) $display("LDS PASS"); else $display("LDS FAIL");
        $finish;
    end
endmodule
