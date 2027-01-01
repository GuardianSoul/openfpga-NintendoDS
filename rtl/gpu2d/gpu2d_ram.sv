// Simple dual-port RAM: one write port, one registered read port that
// re-reads its address every clock (callers hold the address to stall).
// Maps to M10K/MLAB. Same-address read/write returns old data.
module gpu2d_ram #(
    parameter int W  = 8,
    parameter int AW = 8,
    parameter     STYLE = "AUTO"   // "MLAB": in LABs (small queues), as gpu3d_ram
) (
    input  logic          clk,
    input  logic          we,
    input  logic [AW-1:0] waddr,
    input  logic [W-1:0]  wdata,
    input  logic [AW-1:0] raddr,
    output logic [W-1:0]  rdata
);
    (* ramstyle = STYLE *) logic [W-1:0] mem [0:(1<<AW)-1];
    initial for (int i = 0; i < (1<<AW); i++) mem[i] = '0;
    always_ff @(posedge clk) begin
        if (we) mem[waddr] <= wdata;
        rdata <= mem[raddr];
    end
endmodule

// 32-bit words with byte enables (palette and OAM: the CPU writes bytes,
// halfwords and words). Written as Quartus's byte-enable RAM template --
// unrolled byte writes, no initialiser -- because the generic loop form did
// not infer M10K (nds-fit #27: palette and OAM became 16K ALUTs of
// registers and read muxes).
module gpu2d_ram_be #(
    parameter int AW = 8
) (
    input  logic          clk,
    input  logic          we,
    input  logic [3:0]    be,
    input  logic [AW-1:0] waddr,
    input  logic [31:0]   wdata,
    input  logic [AW-1:0] raddr,
    output logic [31:0]   rdata
);
    logic [3:0][7:0] mem [0:(1<<AW)-1];
    always_ff @(posedge clk) begin
        if (we) begin
            if (be[0]) mem[waddr][0] <= wdata[7:0];
            if (be[1]) mem[waddr][1] <= wdata[15:8];
            if (be[2]) mem[waddr][2] <= wdata[23:16];
            if (be[3]) mem[waddr][3] <= wdata[31:24];
        end
        rdata <= mem[raddr];
    end
endmodule

// MLAB that keeps gpu2d_ram's same-address read/write result (old data):
// no no_rw_check, so Quartus must honour it (a cache's tag RAM is read at
// the index its fill writes: the stalled lookup must see the old tag that
// clock, as the data RAM still holds the old block)
module gpu2d_mlab_od #(
    parameter int W  = 32,
    parameter int AW = 6
) (
    input  logic          clk,
    input  logic          we,
    input  logic [AW-1:0] waddr,
    input  logic [W-1:0]  wdata,
    input  logic [AW-1:0] raddr,
    output logic [W-1:0]  rdata
);
    (* ramstyle = "MLAB" *) logic [W-1:0] mem [0:(1<<AW)-1];
    initial for (int i = 0; i < (1<<AW); i++) mem[i] = '0;
    always_ff @(posedge clk) begin
        if (we) mem[waddr] <= wdata;
        rdata <= mem[raddr];
    end
endmodule

// Small register files: the same, kept in MLAB (M10K is the chip's scarce
// RAM; nds-fit #173).
module gpu2d_mlab #(
    parameter int W  = 32,
    parameter int AW = 6,
    // "M10K": the same registered read in a block (old data on a
    // same-address read and write), where the chip is short of LABs, not M10K
    parameter     STYLE = "MLAB, no_rw_check"
) (
    input  logic          clk,
    input  logic          we,
    input  logic [AW-1:0] waddr,
    input  logic [W-1:0]  wdata,
    input  logic [AW-1:0] raddr,
    output logic [W-1:0]  rdata
);
    (* ramstyle = STYLE *) logic [W-1:0] mem [0:(1<<AW)-1];
    always_ff @(posedge clk) begin
        if (we) mem[waddr] <= wdata;
        rdata <= mem[raddr];
    end
endmodule

// MLAB with byte enables (small register banks written by the CPU): one
// gpu2d_mlab per byte lane. (A single array with per-byte writes is not
// inferred as MLAB by Quartus: it became 205 ALMs of logic per 32 words in
// nds-fit #357.)
module gpu2d_mlab_be #(
    parameter int AW = 5
) (
    input  logic          clk,
    input  logic [3:0]    we,
    input  logic [AW-1:0] waddr,
    input  logic [31:0]   wdata,
    input  logic [AW-1:0] raddr,
    output logic [31:0]   rdata
);
    logic [31:0] q;
    genvar b;
    generate for (b = 0; b < 4; b = b + 1) begin : g_lane
        gpu2d_mlab #(.W(8), .AW(AW)) u_lane (.clk, .we(we[b]), .waddr, .wdata(wdata[b*8 +: 8]), .raddr, .rdata(q[b*8 +: 8]));
    end endgenerate
`ifdef VERILATOR
    // simulation: an MLAB's read of the address written at the same edge is
    // undefined, so it reads as garbage
    logic col;
    always_ff @(posedge clk) col <= we != 4'd0 && waddr == raddr;
    assign rdata = col ? ~q : q;
`else
    assign rdata = q;
`endif
endmodule

// M10K, explicitly (a small table Quartus would otherwise put in MLAB);
// a read of the address written at the same edge gives the old data
module gpu2d_m10k #(
    parameter int W  = 32,
    parameter int AW = 6
) (
    input  logic          clk,
    input  logic          we,
    input  logic [AW-1:0] waddr,
    input  logic [W-1:0]  wdata,
    input  logic [AW-1:0] raddr,
    output logic [W-1:0]  rdata
);
    (* ramstyle = "M10K" *) logic [W-1:0] mem [0:(1<<AW)-1];
    always_ff @(posedge clk) begin
        if (we) mem[waddr] <= wdata;
        rdata <= mem[raddr];
    end
endmodule

// Written 32 bits wide, read 8 bits wide (byte raddr[1:0] of word
// raddr[AW+1:2], little-endian): one M10K per 256 words, the same as a
// 32-bit RAM. A read of the word written at the same edge gives the old
// data, as gpu2d_ram. Quartus gets altsyncram directly (a mixed-width RAM).
module gpu2d_ram_w32r8 #(
    parameter int AW = 8
) (
    input  logic          clk,
    input  logic          we,
    input  logic [AW-1:0] waddr,
    input  logic [31:0]   wdata,
    input  logic          astall,     // the read address held (the M10K's address clock enable, as gpu2d_ram_as)
    input  logic [AW+1:0] raddr,
    output logic [7:0]    rdata
);
`ifdef ALTERA_RESERVED_QIS
    altsyncram #(
        .operation_mode                     ("DUAL_PORT"),
        .ram_block_type                     ("M10K"),
        .intended_device_family             ("Cyclone V"),
        .width_a                            (32),
        .widthad_a                          (AW),
        .numwords_a                         (1 << AW),
        .width_b                            (8),
        .widthad_b                          (AW + 2),
        .numwords_b                         (1 << (AW + 2)),
        .width_byteena_a                    (1),
        .outdata_reg_b                      ("UNREGISTERED"),
        .address_reg_b                      ("CLOCK0"),
        .address_aclr_b                     ("NONE"),
        .outdata_aclr_b                     ("NONE"),
        .clock_enable_input_a               ("BYPASS"),
        .clock_enable_input_b               ("BYPASS"),
        .clock_enable_output_b              ("BYPASS"),
        .read_during_write_mode_mixed_ports ("OLD_DATA"),
        .power_up_uninitialized             ("FALSE"),
        .lpm_type                           ("altsyncram")
    ) u_ram (
        .clock0    (clk),
        .address_a (waddr),
        .data_a    (wdata),
        .wren_a    (we),
        .address_b (raddr),
        .addressstall_b (astall),
        .q_b       (rdata)
    );
`else
    logic [3:0][7:0] mem [0:(1<<AW)-1];
    logic [AW+1:0]   ra_h = '0;
`ifdef G2D_RAM_AS_MUT
    wire  [AW+1:0]   ra = raddr;
`else
    wire  [AW+1:0]   ra = astall ? ra_h : raddr;
`endif
    initial for (int i = 0; i < (1<<AW); i++) mem[i] = '0;
    always_ff @(posedge clk) begin
        if (we) mem[waddr] <= wdata;
        rdata <= mem[ra[AW+1:2]][ra[1:0]];
        if (!astall) ra_h <= raddr;
    end
`endif
endmodule

// gpu2d_ram with the M10K's read-address clock enable: while astall is high the block keeps its registered read
// address and reads that word again every clock (raddr ignored), so a write to it shows the clock after, as a caller
// that held raddr itself saw. Same-address read/write: old data. Always M10K: Quartus infers no address stall from HDL
// (an inferred `if (!astall) rdata <= ...` is a read clock enable, which freezes the output instead of re-reading).
// A caller's held-address mux goes into the block (aa-grind 2026-12-19)
module gpu2d_ram_as #(
    parameter int W  = 8,
    parameter int AW = 8
) (
    input  logic          clk,
    input  logic          we,
    input  logic [AW-1:0] waddr,
    input  logic [W-1:0]  wdata,
    input  logic          astall,
    input  logic [AW-1:0] raddr,
    output logic [W-1:0]  rdata
);
`ifdef ALTERA_RESERVED_QIS
    altsyncram #(
        .operation_mode                     ("DUAL_PORT"),
        .ram_block_type                     ("M10K"),
        .intended_device_family             ("Cyclone V"),
        .width_a                            (W),
        .widthad_a                          (AW),
        .numwords_a                         (1 << AW),
        .width_b                            (W),
        .widthad_b                          (AW),
        .numwords_b                         (1 << AW),
        .width_byteena_a                    (1),
        .outdata_reg_b                      ("UNREGISTERED"),
        .address_reg_b                      ("CLOCK0"),
        .address_aclr_b                     ("NONE"),
        .outdata_aclr_b                     ("NONE"),
        .clock_enable_input_a               ("BYPASS"),
        .clock_enable_input_b               ("BYPASS"),
        .clock_enable_output_b              ("BYPASS"),
        .read_during_write_mode_mixed_ports ("OLD_DATA"),
        .power_up_uninitialized             ("FALSE"),
        .lpm_type                           ("altsyncram")
    ) u_ram (
        .clock0         (clk),
        .address_a      (waddr),
        .data_a         (wdata),
        .wren_a         (we),
        .address_b      (raddr),
        .addressstall_b (astall),
        .q_b            (rdata)
    );
`else
    logic [W-1:0]  mem [0:(1<<AW)-1];
    logic [AW-1:0] ra_h = '0;           // the block's read-address register
    initial for (int i = 0; i < (1<<AW); i++) mem[i] = '0;
    always_ff @(posedge clk) begin
        if (we) mem[waddr] <= wdata;
`ifdef G2D_RAM_AS_MUT
        rdata <= mem[raddr];            // (mutant: the stall ignored)
`else
        rdata <= mem[astall ? ra_h : raddr];
`endif
        if (!astall) ra_h <= raddr;
    end
`endif
endmodule

// gpu2d_ram_as in two 10-bit lanes with a write enable each (at AW 9: one M10K, 512 x 20): a sprite line buffer's upper block,
// whose top lane holds bits of the BG line buffer (gpu2d LBX)
module gpu2d_ram_l10_as #(
    parameter int AW = 9
) (
    input  logic          clk,
    input  logic          we,
    input  logic [1:0]    be,
    input  logic [AW-1:0] waddr,
    input  logic [19:0]   wdata,
    input  logic          astall,
    input  logic [AW-1:0] raddr,
    output logic [19:0]   rdata
);
`ifdef ALTERA_RESERVED_QIS
    altsyncram #(
        .operation_mode                     ("DUAL_PORT"),
        .ram_block_type                     ("M10K"),
        .intended_device_family             ("Cyclone V"),
        .width_a                            (20),
        .widthad_a                          (AW),
        .numwords_a                         (1 << AW),
        .width_b                            (20),
        .widthad_b                          (AW),
        .numwords_b                         (1 << AW),
        .width_byteena_a                    (2),
        .byte_size                          (10),
        .outdata_reg_b                      ("UNREGISTERED"),
        .address_reg_b                      ("CLOCK0"),
        .address_aclr_b                     ("NONE"),
        .outdata_aclr_b                     ("NONE"),
        .clock_enable_input_a               ("BYPASS"),
        .clock_enable_input_b               ("BYPASS"),
        .clock_enable_output_b              ("BYPASS"),
        .read_during_write_mode_mixed_ports ("OLD_DATA"),
        .power_up_uninitialized             ("FALSE"),
        .lpm_type                           ("altsyncram")
    ) u_ram (
        .clock0         (clk),
        .address_a      (waddr),
        .data_a         (wdata),
        .wren_a         (we),
        .byteena_a      (be),
        .address_b      (raddr),
        .addressstall_b (astall),
        .q_b            (rdata)
    );
`else
    logic [1:0][9:0] mem [0:(1<<AW)-1];
    logic [AW-1:0]   ra_h = '0;
    initial for (int i = 0; i < (1<<AW); i++) mem[i] = '0;
    always_ff @(posedge clk) begin
        if (we && be[0]) mem[waddr][0] <= wdata[9:0];
        if (we && be[1]) mem[waddr][1] <= wdata[19:10];
        rdata <= mem[astall ? ra_h : raddr];
        if (!astall) ra_h <= raddr;
    end
`endif
endmodule

// gpu2d_ram_be with the read-address clock enable (as gpu2d_ram_as): the OBJ palette copy
module gpu2d_ram_be_as #(
    parameter int AW = 8
) (
    input  logic          clk,
    input  logic          we,
    input  logic [3:0]    be,
    input  logic [AW-1:0] waddr,
    input  logic [31:0]   wdata,
    input  logic          astall,
    input  logic [AW-1:0] raddr,
    output logic [31:0]   rdata
);
`ifdef ALTERA_RESERVED_QIS
    altsyncram #(
        .operation_mode                     ("DUAL_PORT"),
        .ram_block_type                     ("M10K"),
        .intended_device_family             ("Cyclone V"),
        .width_a                            (32),
        .widthad_a                          (AW),
        .numwords_a                         (1 << AW),
        .width_b                            (32),
        .widthad_b                          (AW),
        .numwords_b                         (1 << AW),
        .width_byteena_a                    (4),
        .byte_size                          (8),
        .outdata_reg_b                      ("UNREGISTERED"),
        .address_reg_b                      ("CLOCK0"),
        .address_aclr_b                     ("NONE"),
        .outdata_aclr_b                     ("NONE"),
        .clock_enable_input_a               ("BYPASS"),
        .clock_enable_input_b               ("BYPASS"),
        .clock_enable_output_b              ("BYPASS"),
        .read_during_write_mode_mixed_ports ("OLD_DATA"),
        .power_up_uninitialized             ("FALSE"),
        .lpm_type                           ("altsyncram")
    ) u_ram (
        .clock0         (clk),
        .address_a      (waddr),
        .data_a         (wdata),
        .wren_a         (we),
        .byteena_a      (be),
        .address_b      (raddr),
        .addressstall_b (astall),
        .q_b            (rdata)
    );
`else
    logic [3:0][7:0] mem [0:(1<<AW)-1];
    logic [AW-1:0]   ra_h = '0;
    always_ff @(posedge clk) begin
        if (we) begin
            if (be[0]) mem[waddr][0] <= wdata[7:0];
            if (be[1]) mem[waddr][1] <= wdata[15:8];
            if (be[2]) mem[waddr][2] <= wdata[23:16];
            if (be[3]) mem[waddr][3] <= wdata[31:24];
        end
`ifdef G2D_RAM_AS_MUT
        rdata <= mem[raddr];
`else
        rdata <= mem[astall ? ra_h : raddr];
`endif
        if (!astall) ra_h <= raddr;
    end
`endif
endmodule

// The palettes (gpu2d PALH): written 32 bits wide with byte enables, read 16 bits wide (raddr[0] the half), so no half is chosen behind the RAM. The same
// two M10Ks, each with half the bits of every color. A read of a word written at the same edge gives the old one; astall holds the read address in the
// M10K. CPU: the write port also reads (the word at waddr, new data at a write), as nds_tdp_ram's port A.
module gpu2d_ram_pal #(
    parameter int AW = 9,
    parameter bit CPU = 0
) (
    input  logic          clk,
    input  logic          we,
    input  logic [3:0]    be,
    input  logic [AW-1:0] waddr,
    input  logic [31:0]   wdata,
    output logic [31:0]   wq,
    input  logic          astall,
    input  logic [AW:0]   raddr,
    output logic [15:0]   rdata
);
`ifdef ALTERA_RESERVED_QIS
    generate if (CPU) begin : g_td
    altsyncram #(
        .operation_mode                     ("BIDIR_DUAL_PORT"),
        .ram_block_type                     ("M10K"),
        .intended_device_family             ("Cyclone V"),
        .width_a                            (32),
        .widthad_a                          (AW),
        .numwords_a                         (1 << AW),
        .width_b                            (16),
        .widthad_b                          (AW + 1),
        .numwords_b                         (2 << AW),
        .width_byteena_a                    (4),
        .width_byteena_b                    (2),
        .byte_size                          (8),
        .outdata_reg_a                      ("UNREGISTERED"),
        .outdata_reg_b                      ("UNREGISTERED"),
        .address_reg_b                      ("CLOCK0"),
        .indata_reg_b                       ("CLOCK0"),
        .wrcontrol_wraddress_reg_b          ("CLOCK0"),
        .byteena_reg_b                      ("CLOCK0"),
        .read_during_write_mode_port_a      ("NEW_DATA_NO_NBE_READ"),
        .read_during_write_mode_port_b      ("NEW_DATA_NO_NBE_READ"),
        .read_during_write_mode_mixed_ports ("OLD_DATA"),
        .power_up_uninitialized             ("FALSE"),
        .lpm_type                           ("altsyncram")
    ) u_ram (
        .clock0         (clk),
        .address_a      (waddr),
        .data_a         (wdata),
        .wren_a         (we),
        .byteena_a      (be),
        .q_a            (wq),
        .address_b      (raddr),
        .addressstall_b (astall),
        .data_b         (16'd0),
        .wren_b         (1'b0),
        .byteena_b      (2'b11),
        .q_b            (rdata)
    );
    end else begin : g_sd
    assign wq = 32'd0;
    altsyncram #(
        .operation_mode                     ("DUAL_PORT"),
        .ram_block_type                     ("M10K"),
        .intended_device_family             ("Cyclone V"),
        .width_a                            (32),
        .widthad_a                          (AW),
        .numwords_a                         (1 << AW),
        .width_b                            (16),
        .widthad_b                          (AW + 1),
        .numwords_b                         (2 << AW),
        .width_byteena_a                    (4),
        .byte_size                          (8),
        .outdata_reg_b                      ("UNREGISTERED"),
        .address_reg_b                      ("CLOCK0"),
        .address_aclr_b                     ("NONE"),
        .outdata_aclr_b                     ("NONE"),
        .clock_enable_input_a               ("BYPASS"),
        .clock_enable_input_b               ("BYPASS"),
        .clock_enable_output_b              ("BYPASS"),
        .read_during_write_mode_mixed_ports ("OLD_DATA"),
        .power_up_uninitialized             ("FALSE"),
        .lpm_type                           ("altsyncram")
    ) u_ram (
        .clock0         (clk),
        .address_a      (waddr),
        .data_a         (wdata),
        .wren_a         (we),
        .byteena_a      (be),
        .address_b      (raddr),
        .addressstall_b (astall),
        .q_b            (rdata)
    );
    end endgenerate
`else
    logic [3:0][7:0] mem [0:(1<<AW)-1];
    // synthesis translate_off
    initial for (int i = 0; i < (1<<AW); i++) mem[i] = '0;
    // synthesis translate_on
    logic [AW:0]     ra_h = '0;
    wire  [AW:0]     ra = astall ? ra_h : raddr;
    always_ff @(posedge clk) begin
        logic [31:0] w;
        w = mem[waddr];
        for (int l = 0; l < 4; l++) if (we && be[l]) w[l*8 +: 8] = wdata[l*8 +: 8];
        if (we) mem[waddr] <= w;
        wq <= w;
        rdata <= ra[0] ? mem[ra[AW:1]][3:2] : mem[ra[AW:1]][1:0];
        if (!astall) ra_h <= raddr;
    end
`endif
endmodule

// Simple dual-port RAM, four 9-bit lanes with a write enable each, one registered read that holds its word while re is low. A read of the
// address written at the same edge gives the OLD word, by name: Quartus inferred the ARM7 store buffer's block (nds_arm7_port g_sb.g_be)
// as "Don't care" although the RTL reads old data there, and on the Pocket a byte store merged into a word was lost (NDSPlay108, cpuduo.nds).
module gpu2d_ram_be9_old #(
    parameter int AW = 3
) (
    input  logic          clk,
    input  logic [3:0]    we,
    input  logic [AW-1:0] waddr,
    input  logic [35:0]   wdata,
    input  logic          re,
    input  logic [AW-1:0] raddr,
    output logic [35:0]   rdata
);
`ifdef ALTERA_RESERVED_QIS
    altsyncram #(
        .operation_mode                     ("DUAL_PORT"),
        .ram_block_type                     ("M10K"),
        .intended_device_family             ("Cyclone V"),
        .width_a                            (36),
        .widthad_a                          (AW),
        .numwords_a                         (1 << AW),
        .width_b                            (36),
        .widthad_b                          (AW),
        .numwords_b                         (1 << AW),
        .width_byteena_a                    (4),
        .byte_size                          (9),
        .outdata_reg_b                      ("UNREGISTERED"),
        .address_reg_b                      ("CLOCK0"),
        .rdcontrol_reg_b                    ("CLOCK0"),
        .address_aclr_b                     ("NONE"),
        .outdata_aclr_b                     ("NONE"),
        .clock_enable_input_a               ("BYPASS"),
        .clock_enable_input_b               ("BYPASS"),
        .clock_enable_output_b              ("BYPASS"),
        .read_during_write_mode_mixed_ports ("OLD_DATA"),
        .power_up_uninitialized             ("FALSE"),
        .lpm_type                           ("altsyncram")
    ) u_ram (
        .clock0         (clk),
        .address_a      (waddr),
        .data_a         (wdata),
        .wren_a         (|we),
        .byteena_a      (we),
        .address_b      (raddr),
        .rden_b         (re),
        .q_b            (rdata)
    );
`else
    logic [3:0][8:0] mem [0:(1 << AW) - 1];
    initial for (int i = 0; i < (1 << AW); i++) mem[i] = '0;
    always_ff @(posedge clk) begin
        for (int b = 0; b < 4; b++) if (we[b]) mem[waddr][b] <= wdata[9 * b +: 9];
        if (re) rdata <= mem[raddr];
`ifdef RAM_BE9_NEW_MUT
        for (int b = 0; b < 4; b++) if (re && we[b] && waddr == raddr) rdata[9 * b +: 9] <= wdata[9 * b +: 9];   // (mutant: the new word, as the chip did)
`endif
    end
`endif
endmodule
