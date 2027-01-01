// nds_fr_arb with nds_arm7_port's 4-entry store FIFO modelled: random and endless ARM7 stores, ARM7 reads, and fabric accesses.
//  - a fabric or ARM7 read returns every store posted before it was asked for (values rise per address: never an older one)
//  - a fabric access waits at most MAXW clocks, also while the ARM7 stores without a pause
// Verdict: PASS or FAIL. Run by sim/ds/fr_arb_test.sh
module tb_fr_arb #(parameter bit FQ = 1'b1, parameter bit HS = 1'b1, parameter int LAT = 13, parameter int MAXW = 110);
    logic clk = 0; always #5 clk = !clk;
    logic rst = 1;
    logic a_req, a_we, a_done, f_req = 0, f_we = 0, f_done, fr_req, fr_we, fr_done = 0, inv;
    logic [17:2] a_addr, f_addr = 0, fr_addr, inv_addr; logic [31:0] a_wdata, f_wdata = 0, fr_wdata, fr_rdata = 0; logic [3:0] fr_be;
    // the port: FIFO first, then a read
    logic [47:0] q [$]; logic su = 0; logic [47:0] su_d; logic xb = 0, xw = 0; logic rd_v = 0; logic [17:2] rd_a; int rd_need;
    logic a_stores = 0;
    assign a_req = xb; assign a_we = xw;
    assign a_addr = xw ? q[0][47:32] : rd_a; assign a_wdata = q[0][31:0];
    nds_fr_arb #(.HS(HS), .FQ(FQ)) dut (.clk, .rst, .l_req(1'b0), .l_addr('0), .l_wdata('0), .l_done(),
        .a_req, .a_we, .a_addr, .a_be(4'hF), .a_wdata, .a_stores, .a_burst(1'b0), .a_done,
        .f_req, .f_we, .f_addr, .f_be(4'hF), .f_wdata, .f_done, .inv, .inv_addr,
        .fr_req, .fr_pre(), .fr_we, .fr_addr, .fr_be, .fr_wdata, .fr_done, .fr_last(1'b1), .fr_burst());
    int mem [16]; int posted [16]; int seq = 1; int sc = 0;
    int errs = 0, maxw = 0, fw = 0, nf = 0, na = 0, f_need, mode = 0, t = 0;
    // the SRAM: LAT clocks an access
    always @(posedge clk) begin
        fr_done <= 0;
        if (fr_req && !fr_done) begin
            if (sc >= LAT + $urandom_range(0, 1)) begin sc <= 0; fr_done <= 1; if (fr_we) mem[fr_addr[5:2]] <= fr_wdata; else fr_rdata <= mem[fr_addr[5:2]]; end
            else sc <= sc + 1;
        end
    end
    always @(posedge clk) if (!rst) begin
        automatic int n = q.size();
        t <= t + 1; if (t % 4000 == 0) mode <= $urandom_range(0, 2);              // 0: random, 1: stores without a pause, 2: few
        // the port's side
        if (xb && a_done) begin
            if (xw) begin void'(q.pop_front()); n--; na++; end
            else begin rd_v <= 0; if (fr_rdata < rd_need) begin errs++; $display("%0t ARM7 read %0d older than %0d", $time, fr_rdata, rd_need); end end
        end
        if (!xb || a_done) begin
            if (n != 0) begin xb <= 1; xw <= 1; end else if (rd_v && !(xb && !xw)) begin xb <= 1; xw <= 0; end else xb <= 0;
        end
        if (su) q.push_back(su_d);
        su <= 0;
        if (n + (su ? 1 : 0) < 4 && !rd_v && (mode == 1 || $urandom_range(0, mode == 0 ? 7 : 60) == 0)) begin
            automatic logic [3:0] w = 4'($urandom); su <= 1; su_d <= {12'd0, w, 32'(seq)}; posted[w] = seq; seq++;
        end else if (!rd_v && !su && mode != 1 && $urandom_range(0, 9) == 0) begin
            automatic logic [3:0] w = 4'($urandom); rd_v <= 1; rd_a <= {12'd0, w}; rd_need = posted[w];
        end
        a_stores <= q.size() != 0;
        // the fabric
        if (f_req && f_done) begin
            f_req <= 0; nf++;
            if (!f_we && fr_rdata < f_need) begin errs++; if (errs < 5) $display("%0t fabric read %0d older than %0d", $time, fr_rdata, f_need); end
        end
        if ((!f_req || f_done) && $urandom_range(0, 20) == 0) begin
            automatic logic [3:0] w = 4'($urandom);
            f_req <= 1; f_we <= 0; f_addr <= {12'd0, w}; f_need = 0; fw = 0;
            foreach (q[i]) if (q[i][35:32] == w && q[i][31:0] > f_need) f_need = q[i][31:0];
        end else if (f_req) begin fw++; if (fw > maxw) maxw = fw; end
    end
    initial begin
        foreach (mem[i]) begin mem[i] = 0; posted[i] = 0; end
        repeat (5) @(posedge clk); rst = 0;
        repeat (400000) @(posedge clk);
        if (maxw > MAXW) errs++;
        $display("%s: %0d fabric reads, %0d ARM7 stores, longest wait %0d clocks, %0d errors", errs == 0 ? "PASS" : "FAIL", nf, na, maxw, errs);
        $finish;
    end
endmodule
