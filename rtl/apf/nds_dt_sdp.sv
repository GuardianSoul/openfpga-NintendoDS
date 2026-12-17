// The APF data table (mf_datatable's 256 x 32) in one simple-dual-port M10K instead of a true-dual-port pair of blocks
// (#3918: 2 M10K at 40 %). Both sides keep mf_datatable's read latency (the address registered in the block, the data
// registered out: two clocks after the address). The bridge has both ports first: the read port while its address is
// in the table's window (b_own, aligned with b_addr), the write port when it writes; the core's reads report hold for
// those clocks (nds_apf_host restarts its 4-clock scan wait), and a core write that meets a bridge write is dropped
// (nds_apf_host rewrites its three size words in rotation every few clocks, and the bridge writes other words).
// DT_SDP_OWN_MUT / DT_SDP_HOLD_MUT: the mutants (the core reads in the bridge's window / no hold).
module nds_dt_sdp (
    input  logic        clk,
    input  logic [7:0]  b_addr,     // the bridge's (registered, as mf_datatable's address_b)
    input  logic        b_own,      // the bridge's address is in the table's window (aligned with b_addr)
    input  logic        b_wren,
    input  logic [31:0] b_data,
    output logic [31:0] b_q,
    input  logic [7:0]  a_addr,
    input  logic        a_wren,
    input  logic [31:0] a_data,
    output logic [31:0] a_q,
    output logic        a_hold      // the core's read of the last two clocks was not served
);
    (* ram_init_file = "./apf/build_id.mif" *) logic [31:0] mem [0:255];
    logic [7:0]  ra;
    logic [31:0] q;
    logic [1:0]  own_d;
`ifdef DT_SDP_OWN_MUT
    wire [7:0] ra_n = a_addr;                                   // (mutant: the core keeps the read port)
`else
    wire [7:0] ra_n = b_own ? b_addr : a_addr;
`endif
    always_ff @(posedge clk) begin
        if (b_wren) mem[b_addr] <= b_data;
        else if (a_wren) mem[a_addr] <= a_data;
        ra <= ra_n;
        q <= mem[ra];
        own_d <= {own_d[0], b_own};
    end
    assign b_q = q;
    assign a_q = q;
`ifdef DT_SDP_HOLD_MUT
    assign a_hold = 1'b0;                                       // (mutant: the core's scan not told)
`else
    assign a_hold = b_own || |own_d;
`endif
endmodule
