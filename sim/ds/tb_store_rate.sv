// A steady stream of polygons into the store, beside a display list's DMA reads, on the card's memory path and settings.
`timescale 1ps/1ps
`default_nettype none
module tb_store_rate #(parameter integer SBW_EARLY = 0);
    reg clk_mem = 0, clk = 0, clk_cram = 0;
    always #4973 clk_mem = !clk_mem;
    initial begin #14919; forever begin clk = 1; #7460; clk = 0; #7459; end end
    always @(clk_mem) clk_cram <= #6838 clk_mem;
    reg rst = 1, rst_mem = 1;
    logic z1 = 0; logic [10:0] z11 = 0; initial if ($test$plusargs("never")) begin z1 = 1; z11 = 1; end
    logic po_valid = 0, po_type = 0, po_wv = 0; logic [10:0] po_index = 0; logic [1:0] po_wk = 0; logic [31:0] po_wd = 0; logic po_ready;
    logic g_req, g_we, g_ack, g_rvalid, g_urg, g_n8, g_w4, g_wnext; logic [22:2] g_addr; logic [31:0] g_wdata, mr_rdata;
    logic a_req = 0, a_ack, a_rvalid, a_wnext, a_n16 = 0; logic [21:2] a_addr = 0;
    nds_g3d_store #(.SL(9), .CL(10), .DROP(1), .WQ_AW(6), .URG(1), .VTX_RGB_PACK(1), .VTX_FIN(1), .WBLK(1), .LBLK(1), .FLINK(1), .ORDX(1)) dut (
        .clk, .rst, .po_valid, .po_ready, .po_type, .po_data(128'd0), .po_index, .po_wv, .po_wk, .po_wd,
        .so_we(z1), .so_pos(z11), .so_idx(z11), .so_done(z1), .l230(z1), .so_count({z1,z11}), .drawing(), .lists_bld(), .frame_go(z1), .abort(1'b0), .diag_ld(),
        .ps_line_req(z1), .ps_line_y(z11[7:0]), .y_lim(9'd255), .ps_valid(), .ps_ready(1'b1), .ps_type(), .ps_data(), .ps_vdata(),
        .p_req(g_req), .p_we(g_we), .p_addr(g_addr), .p_wdata(g_wdata), .p_n8(g_n8), .p_w4(g_w4), .p_wnext(g_wnext),
        .p_ack(g_ack), .p_rvalid(g_rvalid), .p_rdata(mr_rdata), .p_wdrained(1'b1), .p_urg(g_urg));
    wire mr_req, mr_we, mr_ack, mr_rvalid, mr_n8, mr_n16, mr_w4, mr_wnext; wire [22:2] mr_addr; wire [3:0] mr_be; wire [31:0] mr_wdata;
    nds_mr_arb #(.B_BLK(1), .FG(1), .A_N16(1)) arb (.clk, .rst, .a_req, .a_we(1'b0), .a_addr, .a_be(4'hF), .a_wdata(32'd0), .a_ack, .a_rvalid,
        .a_n8(1'b1), .a_w4(1'b0), .a_n16, .a_wnext, .b_req(g_req), .b_we(g_we), .b_addr(g_addr), .b_wdata(g_wdata), .b_urg(g_urg), .b_n8(g_n8), .b_w4(g_w4),
        .b_ack(g_ack), .b_rvalid(g_rvalid), .b_wnext(g_wnext), .mr_req, .mr_we, .mr_addr, .mr_be, .mr_wdata, .mr_ack, .mr_rvalid, .mr_n8, .mr_n16, .mr_w4, .mr_wnext);
    wire init, cke; wire [21:16] n0a, n1a; wire [15:0] n0dq, n1dq; wire n0w, n1w;
    wire n0adv, n1adv, n0cre, n1cre, n0ce0, n0ce1, n1ce0, n1ce1, n0oe, n1oe, n0we, n1we, n0ub, n0lb, n1ub, n1lb;
    nds_psram #(.T_INIT(200), .B8(1), .BW(1), .BW_EARLY(1), .STREAM(1), .CWF(1), .SBW(1), .SBW_LC(4), .SBW_EARLY(SBW_EARLY), .B16(1)) psram (.clk_sys(clk), .clk_mem,
        .reset_sys(rst), .reset_mem(rst_mem), .initialized(init), .s_req(mr_req), .s_we(mr_we), .s_addr({3'd0, mr_addr}), .s_wdata(mr_wdata), .s_be(mr_be),
        .s_ack(mr_ack), .s_rvalid(mr_rvalid), .s_rdata(mr_rdata), .s_n8(mr_n8), .s_n16(mr_n16), .s_w4(mr_w4), .s_wnext(mr_wnext),
        .s_cfg(1'b0), .s_sbw(1'b0), .s_done(), .s_mclk(), .s_to(),
        .chip_clk_en(cke), .cram0_a(n0a), .cram1_a(n1a), .cram0_dq(n0dq), .cram1_dq(n1dq), .cram0_wait(n0w), .cram1_wait(n1w),
        .cram0_adv_n(n0adv), .cram1_adv_n(n1adv), .cram0_cre(n0cre), .cram1_cre(n1cre), .cram0_ce0_n(n0ce0), .cram0_ce1_n(n0ce1), .cram1_ce0_n(n1ce0),
        .cram1_ce1_n(n1ce1), .cram0_oe_n(n0oe), .cram1_oe_n(n1oe), .cram0_we_n(n0we), .cram1_we_n(n1we), .cram0_ub_n(n0ub), .cram0_lb_n(n0lb), .cram1_ub_n(n1ub), .cram1_lb_n(n1lb));
    h1_chips #(.NAME("g"), .W_ADJ(1)) chips (.clk_mem, .clk_cram, .clk_en(cke), .c0a(n0a), .c1a(n1a), .c0dq(n0dq), .c1dq(n1dq), .c0w(n0w), .c1w(n1w),
        .c0adv(n0adv), .c1adv(n1adv), .c0cre(n0cre), .c1cre(n1cre), .c0ce0(n0ce0), .c0ce1(n0ce1), .c1ce0(n1ce0), .c1ce1(n1ce1), .c0oe(n0oe), .c1oe(n1oe),
        .c0we(n0we), .c1we(n1we), .c0ub(n0ub), .c0lb(n0lb), .c1ub(n1ub), .c1lb(n1lb));

    int nv = 3, w100 = 0, n16 = 1, np = 640, lead = 256;      // vertices, list words a polygon x100, 64- or 32-byte reads, polygons
    longint cyc = 0, t0 = 0, t1 = 0, asked = 0, busy_b = 0, busy_a = 0, idle = 0; int pushed = 0; bit on = 0, meas = 0;
    int pw = 0, rk = 0;
    int nw4 = 0, nw8 = 0, nr = 0;
    always @(posedge clk) begin
        cyc++;
        if (meas) begin
            if (mr_req && mr_ack) begin if (!mr_we) nr++; else if (mr_w4) nw4++; else nw8++; end
            if (!arb.a_req && !arb.b_req && arb.own == 0 && !psram.busy) idle++;
        end
    end
    // the list's DMA: a block read whenever less than `lead` words are ahead of the polygons pushed
    initial begin
        wait (on);
        forever begin
            @(posedge clk);
            if (w100 != 0 && asked * 100 < longint'(pushed) * w100 + longint'(lead) * 100) begin
                a_req <= 1; a_n16 <= n16 != 0; a_addr <= 20'(asked) & 20'hFFFF0;
                @(posedge clk); while (!a_ack) @(posedge clk);
                a_req <= 0;
                rk = 0; while (rk < (n16 != 0 ? 16 : 8)) begin if (a_rvalid) rk++; if (rk < (n16 != 0 ? 16 : 8)) @(posedge clk); end
                asked += n16 != 0 ? 16 : 8;
            end
        end
    end
    // what every block write handed over, against the chips' contents at the end
    logic [31:0] want [int]; int wa = 0, wn = 0; bit inw = 0;
    always @(posedge clk) begin
        if (mr_wnext) begin want[wa + wn] = mr_wdata; wn <= wn + 1; end
        else if (mr_req && mr_we && !psram.bw_c) begin wa <= int'({mr_addr[22:5], mr_w4 & mr_addr[4], 2'b00}); wn <= 0; end
    end
    function automatic logic [31:0] chipw(int a); return {chips.m1.peek(a), chips.m0.peek(a)}; endfunction
    task automatic rec(input bit t, input int i);
        for (int k = 0; k < 4; k++) begin
            @(negedge clk); po_wv = 1; po_wk = k == 2 ? 2'd3 : k == 3 ? 2'd2 : 2'(k); po_wd = $urandom;
            if (!t && po_wk == 2'd2) po_wd[16:13] = 4'(nv);
            if (k == 3) begin po_valid = 1; po_type = t; po_index = 11'(i); end
        end
        @(posedge clk);
        if (!po_ready) begin @(negedge clk); po_wv = 0; @(posedge clk); while (!po_ready) @(posedge clk); end
        @(negedge clk); po_wv = 0; po_valid = 0;
    endtask
    int bad = 0, i = 0, k = 0; logic [31:0] cw;
    initial begin
        if ($value$plusargs("nv=%d", nv)) begin end
        if ($value$plusargs("w100=%d", w100)) begin end
        if ($value$plusargs("n16=%d", n16)) begin end
        pw = w100;
    end
    initial begin
        #100000; rst_mem = 0;
        @(posedge clk); @(negedge clk); rst = 0;
        while (!init) @(posedge clk);
        on = 1;
        i = 0;
        while (i < np) begin
            if (i == 128) begin t0 = cyc; meas = 1; end
            rec(1'b0, i);
            k = 0;
            while (k < nv) begin rec(1'b1, i); k = k + 1; end
            i = i + 1;
            pushed = i;
        end
        t1 = cyc; meas = 0; w100 = 0;
        k = 0; while (k < 6000) begin @(posedge clk); k = k + 1; end
        foreach (want[a]) begin cw = chipw(a); if (cw !== want[a]) bad++; end
        $display("nv %0d words %0d.%02d read %0d early %0d: %0.2f system cycles a polygon; a polygon %0.2f 4-word and %0.2f 8-word writes, %0.3f reads, idle %0.1f pct; %0d words checked, %0d wrong, chip errors %0d",
            nv, pw / 100, pw % 100, n16 != 0 ? 64 : 32, SBW_EARLY, real'(t1 - t0) / 2.0 / 512.0, real'(nw4) / 512.0, real'(nw8) / 512.0, real'(nr) / 512.0,
            100.0 * real'(idle) / real'(t1 - t0), want.num(), bad, chips.m0.errors + chips.m1.errors);
        $finish;
    end
endmodule
`default_nettype wire
