// nds_cart_scpu equivalence top: the working tree's cache (u_new) and a reference revision (nds_cart_scpu_ref,
// u_ref, 21c8d70e or later: the command's slots through fc_sel/fc_slot), each with its own firmware image, client, SDRAM and APF host in scpu_eq.cpp. Small SLOTS by default so
// that eviction and CLOCK wrap are exercised. CTL (scpu_eq.sh CTL=N): the new side gets a controls frame every N
// clocks (nds_controls FW = 1's registers modelled: the frame waits until read 4 takes it, random inputs), so its
// firmware runs the controls' steps between the cache's work (docs/space-ctl.md); 0: none.
module tb_scpu_eq #(parameter integer SLOTS = 24, parameter integer CTL = 0, parameter bit PART = 0, parameter bit QA = 0, parameter [1:0] OPTS = 0) (
    input  wire clk, clk_r, reset, start,    // (clk_r: the reference side's, stopped by scpu_eq.cpp --noref)
    input  wire [31:0] rom_size,
    input  wire c_valid_n, c_valid_r, fc_busy_n, fc_busy_r, mk_valid_n, mk_valid_r,
    input  wire [31:0] c_addr_n, c_addr_r,
    input  wire [2:0] mk_err_n, mk_err_r, fc_sel_n, fc_sel_r,
    input  wire d_acc,                       // the new side's drain: a word accepted (core_top_ds d_valid && c_ready[2])
    input  wire [23:0] d_addr,
    output wire c_use_n,                     // the new side still uses c_addr_n (scpu_eq.cpp changes it as soon as not)
    output wire [3:0] cov,                   // {the client waits for a quad whose command has already ended well, a block read while it lands, the client waits for its quad, SERV's access goes out then}
    input  wire m_ready_n, m_rvalid_n, m_ready_r, m_rvalid_r,
    input  wire [31:0] m_rdata_n, m_rdata_r,
    output wire ready_n, ready_r, fail_n, fail_r, c_ready_n, c_ready_r, r_valid_n, r_valid_r, fc_send_n, fc_send_r,
    output wire m_valid_n, m_valid_r, m_write_n, m_write_r, m_quad_n, m_quad_r,
    output wire [31:0] r_data_n, r_data_r, m_wdata_n, m_wdata_r,
    output wire [23:0] m_addr_n, m_addr_r,
    output wire [3:0] m_be_n, m_be_r,
    output wire [119:0] fc_data_n, fc_data_r,
    output wire [13:0] fc_slot_n, fc_slot_r,
    output wire dg_wait_n, dg_wait_r         // the client waits for a miss
);
    `define SCPU_PORTS(sfx) \
        .reset, .start, .rom_size, .ready(ready_``sfx), .fail(fail_``sfx), \
        .c_valid(c_valid_``sfx), .c_addr(c_addr_``sfx), .c_ready(c_ready_``sfx), .r_valid(r_valid_``sfx), .r_data(r_data_``sfx), \
        .fc_send(fc_send_``sfx), .fc_data(fc_data_``sfx), .fc_busy(fc_busy_``sfx), .mk_valid(mk_valid_``sfx), .mk_err(mk_err_``sfx), \
        .m_valid(m_valid_``sfx), .m_write(m_write_``sfx), .m_quad(m_quad_``sfx), .m_addr(m_addr_``sfx), \
        .m_wdata(m_wdata_``sfx), .m_be(m_be_``sfx), .m_ready(m_ready_``sfx), .m_rvalid(m_rvalid_``sfx), .m_rdata(m_rdata_``sfx), \
        .stat_clear(1'b0), .tick_ms(1'b0), .st_lookups(), .st_cmds(), .st_blocks(), .st_wait(), .dg_wait(dg_wait_``sfx), .dg_cmd()
    reg c_pend = 0;
    reg [31:0] c_cnt = 0, c_r0 = 32'h5A5A_1234;
    wire c_take, c_sel;
    always @(posedge clk) begin
        c_cnt <= c_cnt + 1;
        if (CTL != 0 && c_cnt % CTL == CTL - 1) begin
            c_pend <= 1; c_r0 <= {c_r0[30:0], c_r0[31] ^ c_r0[21] ^ c_r0[1] ^ c_r0[0]};
        end else if (c_take) c_pend <= 0;
    end
    // core_top_ds's own expression for dr_v (scpu_eq.sh compares the two)
`ifdef SCPU_DRV_MUT
    wire DRV = d_acc;                                       // deliberate bug: a save state's words count as the block's
`else
    wire DRV = d_acc && d_addr[23:22] != 2'd0;
`endif
    wire cw = u_new.st == 3'd3 && u_new.landing;
    reg ended = 0;                           // (the released block's own marker has come, without an error)
    always @(posedge clk) ended <= u_new.part && (ended || u_new.mk_v && !u_new.mk_e);
    assign cov = {cw && ended, u_new.part && !u_new.mk_v, cw, cw && u_new.sv_req && !u_new.mem_busy && !u_new.m_valid};
    nds_cart_scpu #(.SLOTS(SLOTS), .PART(PART), .QA(QA), .OPTS(OPTS)) u_new (.clk, .c_use(c_use_n), `SCPU_PORTS(n), .dr_v(DRV), .dr_a(d_addr[9:0]), .fc_sel(fc_sel_n), .fc_slot(fc_slot_n),
        .ctl_we1(), .rtc_we(), .ctl_take(c_take), .ctl_sel(c_sel), .ctl_pend(c_pend), .ctl_pen(c_r0[2]),
        .ctl_r0(c_sel ? {9'd0, c_r0[22:19], 1'b0, c_r0[17:0]} : c_r0));     // (no setup, the DS clock's port idle)
    nds_cart_scpu_ref #(.SLOTS(SLOTS)) u_ref (.clk(clk_r), `SCPU_PORTS(r), .fc_sel(fc_sel_r), .fc_slot(fc_slot_r), .ctl_pend(1'b0), .ctl_r0(32'd0), .ctl_pen(1'b0));
endmodule
