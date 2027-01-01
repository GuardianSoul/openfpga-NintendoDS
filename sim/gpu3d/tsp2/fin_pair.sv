// two gpu3d_gxfin side by side, with TSP (o) and with TSP and TSP2 (n), under gxfin_unit's tb.cpp: every output the same in every clock
module fin_pair #(parameter bit FDIV = 1'b0, parameter bit DV0 = 1'b0) (
    input  logic        clk, rst,
    input  logic [14:0] zdl,
    input  logic        zdw, we,
    input  logic [10:0] wa,
    input  logic [31:0] wd,
    input  logic        f_u2, we_m,
    input  logic [10:0] wa2,
    input  logic [31:0] wd2,
    input  logic        ev, disp,
    output logic        hold,
    input  logic        run, xarg, kill, can,
    output logic        cond, busy, bgb, hcap, rd,
    output logic [10:0] ra,
    input  logic [31:0] qa,
    output logic        cw,
    output logic [10:0] cwa,
    output logic [31:0] cwd,
    input  logic        wfree, po_valid, po_ready,
    output logic        ow, opush, optype,
    output logic [1:0]  owk,
    output logic [31:0] owd,
    output logic [19:0] l_la,
    output logic [3:0]  l_ln,
    output logic [1:0]  l_cs,
    input  logic        dv_poll, dv_req, dv_take, dv_go,
    input  logic [32:0] dv_n,
    input  logic [31:0] dv_d,
    output logic        dv_busy,
    output logic [31:0] dv_q
);
    logic        hold_n, cond_n, busy_n, bgb_n, hcap_n, rd_n, cw_n, ow_n, opush_n, optype_n, dv_busy_n;
    logic [10:0] ra_n, cwa_n;
    logic [31:0] cwd_n, owd_n, dv_q_n;
    logic [1:0]  owk_n, l_cs_n;
    logic [19:0] l_la_n;
    logic [3:0]  l_ln_n;
    // (the bench's first-port writes are all the microcode's or the front's parameters'; the unit's own key comes back on that port)
    gpu3d_gxfin #(.FDIV(FDIV), .DV0(DV0), .TSP(1'b1)) o (.*, .we_u(we), .wa_u(wa), .wd_u(wd));
    gpu3d_gxfin #(.FDIV(FDIV), .DV0(DV0), .TSP(1'b1), .TSP2(1'b1)) n (.*, .we_u(we), .wa_u(wa), .wd_u(wd), .hold(hold_n), .cond(cond_n), .busy(busy_n), .bgb(bgb_n), .hcap(hcap_n),
        .rd(rd_n), .ra(ra_n), .cw(cw_n), .cwa(cwa_n), .cwd(cwd_n), .ow(ow_n), .opush(opush_n), .optype(optype_n), .owk(owk_n), .owd(owd_n), .l_la(l_la_n),
        .l_ln(l_ln_n), .l_cs(l_cs_n), .dv_busy(dv_busy_n), .dv_q(dv_q_n));
    int sg [4], cnt = 0;
    always_ff @(posedge clk) begin
        cnt <= cnt + 1;
        if (!rst && {hold, cond, busy, bgb, hcap, rd, cw, ow, opush, optype, dv_busy, ra, cwa, cwd, owd, dv_q, owk, l_cs, l_la, l_ln} !=
            {hold_n, cond_n, busy_n, bgb_n, hcap_n, rd_n, cw_n, ow_n, opush_n, optype_n, dv_busy_n, ra_n, cwa_n, cwd_n, owd_n, dv_q_n, owk_n, l_cs_n, l_la_n, l_ln_n})
            $error("fin_pair: an output differs");
        if (!rst && {o.p, o.q, o.sum, o.gt, o.b_adr, o.b_wl, o.b_wh, o.st, o.rv} != {n.p, n.q, n.sum, n.gt, n.b_adr, n.b_wl, n.b_wh, n.st, n.rv}) $error("fin_pair: a quotient, result or st differs");
        if (!rst && o.fst) sg[{o.p[34], o.p == '0}] <= sg[{o.p[34], o.p == '0}] + 1;
    end
    always_ff @(posedge clk) if (cnt[23:0] == 24'hFFFFFF) $display("fin_pair: %0d clocks, products above 0: %0d, 0: %0d, below: %0d", cnt, sg[0], sg[1], sg[2]);
endmodule
