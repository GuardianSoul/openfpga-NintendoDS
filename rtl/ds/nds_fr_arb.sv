// The external SRAM's clients (docs/phase2-integration.md, "First fit with
// 3D"): the BIOS7 loader at start-up, the ARM7 port (its store FIFO and
// cache fills) and the fabric (ARM9, DMA, sound to shared WRAM, ARM7 WRAM,
// BIOS7). One access at a time, each request held until done.
//
// The ARM7's stores posted before an access go before it, so a reader never
// sees older data than the ARM7 wrote; otherwise the ARM7 port and the
// fabric take turns. A completed write from the fabric or the loader is
// reported to the ARM7 port (inv) so its caches forget that line.
module nds_fr_arb #(
    // 1: the ARM7 port keeps the SRAM after its access (the clock after its done, "hold") unless the loader or a fabric
    // access it does not have to wait for (no ARM7 stores queued) is waiting: its next access starts that clock instead
    // of after a release and a re-grant (2 clocks less a store drain, a fill or a fill's single word). The fabric's turn
    // comes when it did before: the hold clock hands it over as the idle clock did
    parameter bit HS = 1'b0,
    // 1: a waiting fabric access lets at most FIFO-depth (4) more ARM7 stores go first: those are all the stores that were
    // posted before it. 0: it waits until the ARM7's store FIFO is empty, which a long run of stores (an STMIA clear: a word
    // every 2 clocks into a 14-clock SRAM) never is: the fabric, and with it the ARM9, DMA and sound, stood still for the
    // whole run (4 KB: 3-4 lines)
    parameter bit FQ = 1'b1,
    // 1 (nds_arm7_port SB): a_stores says that the ARM7 port still holds a store to the waiting fabric access's own line, which it
    // writes next and keeps closed until the access is done: the fabric waits for that alone. In the hold clock it takes a register of
    // it, so the compare is no term of the SRAM's request (a fabric access asked for in that very clock comes an access later)
    parameter bit SNP = 1'b0
) (
    input  logic        clk,
    input  logic        rst,
    // loader (writes)
    input  logic        l_req,
    input  logic [17:2] l_addr,
    input  logic [31:0] l_wdata,
    output logic        l_done,
    // ARM7 port
    input  logic        a_req,
    input  logic        a_we,
    input  logic [17:2] a_addr,
    input  logic [3:0]  a_be,
    input  logic [31:0] a_wdata,
    input  logic        a_stores,
    input  logic        a_burst,        // with a_req: a 4-word read burst (the SRAM's done per word, last on the 4th)
    output logic        a_done,
    // fabric
    input  logic        f_req,
    input  logic        f_we,
    input  logic [17:2] f_addr,
    input  logic [3:0]  f_be,
    input  logic [31:0] f_wdata,
    output logic        f_done,
    // to the ARM7 port: someone else wrote this word
    output logic        inv,
    output logic [17:2] inv_addr,
    // the SRAM
    output logic        fr_req,
    output logic        fr_pre,         // someone owns the SRAM (a register; set whenever fr_req is): nds_sram AFREE
    output logic        fr_we,
    output logic [17:2] fr_addr,
    output logic [3:0]  fr_be,
    output logic [31:0] fr_wdata,
    input  logic        fr_done,
    input  logic        fr_last,        // with fr_done: the request's last word
    output logic        fr_burst
);
    typedef enum logic [1:0] { O_NONE, O_L, O_A, O_F } own_t;
    own_t own;
    logic last_f;                       // the fabric went last
    logic hold;                         // HS: the clock after the ARM7 port's last done; it still owns the SRAM
    logic [2:0] fw_n;                   // ARM7 stores done since the fabric asked (4: enough)
`ifdef FR_FQ_MUT
    wire  f_blk = a_stores && fw_n[1:0] != 2'd3;                // (mutant: a store too few)
`else
    wire  f_blk = a_stores && !(FQ && !SNP && fw_n[2]);
`endif
    always_ff @(posedge clk)
        if (rst || !f_req || f_done) fw_n <= 3'd0;
        else if (a_done && a_we && !fw_n[2]) fw_n <= fw_n + 3'd1;
    logic f_ok_q;
    always_ff @(posedge clk) f_ok_q <= !rst && f_req && !f_blk && !f_done;
    wire  h_yield = l_req || (SNP ? f_ok_q : f_req && !f_blk);
`ifdef FR_HS_MUT
    wire  h_go    = 1'b1;                                       // (mutant: the hold clock always starts an access)
`else
    wire  h_go    = a_req && !h_yield;                          // the port's next access starts in the hold clock
`endif
    always_ff @(posedge clk) begin
        inv <= 1'b0;
        hold <= 1'b0;
        if (rst) begin own <= O_NONE; last_f <= 1'b0; end
        else if (HS && hold && own == O_A) begin
            if (!h_go) begin
                if (l_req) own <= O_L;
                else if (f_req && !f_blk) begin own <= O_F; last_f <= 1'b1; end
                else own <= O_NONE;
            end
        end else if (own == O_NONE) begin
            if (l_req) own <= O_L;
            else if (a_req && (f_blk || last_f || !f_req)) begin own <= O_A; last_f <= 1'b0; end
            else if (f_req && !f_blk) begin own <= O_F; last_f <= 1'b1; end
        end else if (fr_done && (own != O_A || fr_last)) begin
            if (HS && own == O_A) hold <= 1'b1;
            else own <= O_NONE;
            if (own == O_L || (own == O_F && f_we)) begin inv <= 1'b1; inv_addr <= fr_addr; end
        end
    end
    assign fr_req   = own == O_A ? !(HS && hold) || h_go : own != O_NONE;
    assign fr_pre   = own != O_NONE;
    assign fr_we    = own == O_L ? 1'b1 : own == O_A ? a_we : f_we;
    assign fr_burst = own == O_A && a_burst && !a_we;
    assign fr_addr  = own == O_L ? l_addr : own == O_A ? a_addr : f_addr;
    assign fr_be    = own == O_L ? 4'hF : own == O_A ? a_be : f_be;
    assign fr_wdata = own == O_L ? l_wdata : own == O_A ? a_wdata : f_wdata;
    assign l_done   = own == O_L && fr_done;
    assign a_done   = own == O_A && fr_done;
    assign f_done   = own == O_F && fr_done;
endmodule
