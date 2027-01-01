// nds_spi FWR (the firmware's settings pages written, ds-rules R404) with nds_sr_port, against a model of the flash written
// from the rules: random commands (READ, FAST READ, RDSR, WREN, WRDI, PW, PP and any other byte) at addresses in and around
// the settings pages, each released after a random number of bytes (with the last byte or by turning the bus off). Checked:
// every answer byte, every write that reaches the memory (at the place, in the order and with the value the model has; no
// other), and at the end the whole image. HALF: a 128 KiB image, mirrored.
module tb_spi_fw #(parameter int SEED = 1, parameter int OPS = 40000, parameter int HALF = 0);
    logic clk = 0; always #5 clk = !clk;
    logic boot = 0;             // the boot program: every address can be written (changed between commands)
    logic rst = 1, tick = 0; always_ff @(posedge clk) tick <= !tick;
    logic io_req = 0, io_we = 0; logic [3:0] io_be = 0; logic [31:0] io_wdata = 0, rd;
    logic req, ack, we; logic [17:2] fa; logic [31:0] fd; logic [7:0] wd; logic [3:0] be;
    nds_spi #(.FWR(1'b1)) dut (.clk, .rst, .tick, .io_req, .io_we, .io_be, .io_wdata, .io_rdata(rd), .irq(), .pwr_off(), .bl_off(),
        .fw_req(req), .fw_addr(fa), .boot, .fw_half(HALF != 0), .fw_ack(ack), .fw_rdata(fd), .fw_we(we), .fw_wd(wd), .fw_be(be),
        .pen(1'b0), .tx(8'd0), .ty(8'd0), .kx(14'h1000), .ky(14'h1000), .ox(14'd8), .oy(14'd8), .pen_down());
    logic s_req, s_ack = 0, s_rvalid = 0; logic [23:0] s_addr; logic [31:0] s_rdata = 0;
    nds_sr_port port (.clk, .reset(rst), .sr_req(req), .sr_we(we), .sr_sel(2'd2), .sr_addr({2'd0, fa}), .sr_ack(ack), .sr_rdata(fd),
        .s_req, .s_addr, .s_ack, .s_rvalid, .s_rdata);
    localparam int N = HALF != 0 ? 131072 : 262144;
    logic [7:0] mem [N], ref_m [N];
    int errs = 0, nw = 0, xw = 0, lat = 0, cmds = 0, bytes = 0, wset = 0, wrap = 0, refused = 0, wips = 0, st = 0, wbt = 0;
    int unsigned rng = 32'(SEED) * 2654435761 + 1;
    function automatic int unsigned rnd(); rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5; return rng; endfunction
    function automatic void bad(string s); errs++; if (errs < 12) $display("FAIL %s at command %0d", s, cmds); endfunction
    // the memory behind the port: taken after a random time, a read's word some clocks later (x_sr's order: ack, then the word)
    logic [23:0] ra; bit rdp = 0;
    always_ff @(posedge clk) begin
        s_ack <= 0; s_rvalid <= 0;
        if (rdp) begin
            if (lat != 0) lat <= lat - 1;
            else begin rdp <= 0; s_rvalid <= 1; s_rdata <= {mem[{ra, 2'd3} % N], mem[{ra, 2'd2} % N], mem[{ra, 2'd1} % N], mem[{ra, 2'd0} % N]}; end
        end else if (s_req && !s_ack) begin
            if (lat != 0) lat <= lat - 1;
            else begin
                s_ack <= 1; lat <= int'(rnd() % 24);
                if (s_addr[23:16] != 8'h28 || (HALF != 0 && s_addr[15])) bad("address outside the image");
                if (we) begin
                    nw++;
                    for (int b = 0; b < 4; b++) if (be[b]) mem[int'({s_addr[15:0], 2'(b)}) % N] <= wd;
                    if ($countones(be) != 1) bad("write enables");
                end else begin ra <= {8'd0, s_addr[15:0]}; rdp <= 1; end
            end
        end
    end
    task automatic io(input logic w, input logic [3:0] b, input logic [31:0] d);
        @(posedge clk) begin io_req <= 1; io_we <= w; io_be <= b; io_wdata <= d; end
        @(posedge clk) io_req <= 0;
        repeat (2) @(posedge clk);
    endtask
    task automatic xfer(input logic [7:0] b, input logic hold, output logic [7:0] a);
        int w;
        io(1, 4'b0111, {8'd0, b, 1'b1, 3'd0, hold, 1'b0, 2'd1, 8'd0});
        w = 0;
        do begin io(0, 4'hF, 0); w++; end while (rd[7] && w < 2000);
        if (rd[7]) begin bad("busy for good"); $display("FAIL: stopped"); $finish; end
        a = rd[23:16]; bytes++;
    endtask
    bit wel = 0, wip = 0;
    task automatic command();
        logic [7:0] c, a, x, exp; int n, ad, k; bit cut; logic [17:0] p;
        k = int'(rnd() % 16); cut = rnd() % 2 == 0;
        c = k < 5 ? 8'h0A : k < 8 ? 8'h03 : k == 8 ? 8'h0B : k < 11 ? 8'h05 : k < 14 ? 8'h06 : k == 14 ? (rnd() % 3 == 0 ? 8'h02 : 8'h04) : 8'(rnd());
        // settings pages mostly (either mirror), their neighbors, anywhere
        ad = rnd() % 8 < 5 ? 32'h1FE00 + int'(rnd() % 512) + (rnd() % 4 != 0 ? 32'h20000 : 0) : rnd() % 3 == 0 ? int'(rnd() % 262144) : 32'h3FDE0 + int'(rnd() % 64);
        if (rnd() % 6 == 0) ad = (ad & ~255) | 32'hF8 + int'(rnd() % 8);
        n = c == 8'h06 || c == 8'h04 ? 0 : 3 + int'(rnd() % 20);
        if (rnd() % 10 == 0) n = int'(rnd() % 5);
        if (rnd() % 16 == 0) boot = !boot;
        if (boot && rnd() % 4 == 0) ad = int'(rnd() % 64);
        cmds++; p = 18'(ad);
        xfer(c, cut || n != 0, a); if (a != 0) bad("the command byte's answer");
        if (c == 8'h06) wel = 1;
        if (c == 8'h04) wel = 0;
        for (int i = 1; i <= n; i++) begin
            x = i == 1 ? 8'(ad >> 16) : i == 2 ? 8'(ad >> 8) : i == 3 ? 8'(ad) : 8'(rnd());
            xfer(x, cut || i != n, a);
            exp = 8'hFF;
            case (c)
                8'h03, 8'h0B: if (i <= 3 || (c == 8'h0B && i == 4)) exp = 0; else begin exp = ref_m[int'(p) % N]; p++; end
                8'h05: begin exp = {6'd0, wel, wip}; if (wip) wips++; wip = 0; end
                8'h9F: exp = i == 1 ? 8'h20 : i == 2 ? 8'h40 : i == 3 ? 8'h12 : 8'h00;
                8'h06, 8'h04: exp = 8'hFF;
                8'h0A: begin
                    exp = i <= 3 ? 8'h00 : x;
                    if (i > 3) begin
                        if (wel && (boot || (HALF != 0 ? p[16:9] == 8'hFF : p[17:9] == 9'h1FF))) begin
                            ref_m[int'(p) % N] = x; xw++; if (boot && p[17:8] == 0) wbt++; if (p[7:0] == 8'hFF) wrap++;
                        end else refused++;
                        p[7:0]++;
                    end
                end
                default: ;
            endcase
            if (a !== exp) bad($sformatf("answer %h, not %h: command %h byte %0d", a, exp, c, i));
        end
        if (cut) io(1, 4'b0011, 32'd0);
        if (c == 8'h0A && (n > 3 || n == 3 && cut)) begin wip = wel; wel = 0; end
        if (nw != xw) begin bad($sformatf("%0d writes, not %0d", nw, xw)); nw = xw; end
    endtask
    initial begin
        for (int i = 0; i < N; i++) begin mem[i] = 8'(rnd()); ref_m[i] = mem[i]; end
        repeat (6) @(posedge clk); rst <= 0; repeat (4) @(posedge clk);
        while (cmds < OPS && errs < 12) command();
        repeat (60) @(posedge clk);
        for (int i = 0; i < N; i++) if (mem[i] !== ref_m[i]) begin bad($sformatf("the image at %h: %h, not %h", i, mem[i], ref_m[i])); if (errs > 12) break; end
        if (xw < 1000 || wrap < 20 || refused < 1000 || wips < 50 || wbt < 200) bad("too little was tried");
        $display("%s: %0d commands, %0d bytes, %0d written (%0d page wraps), %0d refused, busy seen %0d times, %0d errors", errs == 0 ? "PASS" : "FAIL", cmds, bytes, xw, wrap, refused, wips, errs);
        $finish;
    end
endmodule
