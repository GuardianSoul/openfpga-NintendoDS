// nds_vslot beside the real nds_disp: with the display's DISPCNT bits and line count it must say what a version with registers and a dot count
// of its own (nds_vslot_old, the first one) says, clock for clock, while an ARM9 writes DISPCNT and BGnCNT at random. +define+VSLOT_TB_MUT:
// engine B's layers swapped with engine A's.   sim/ds/vram_pace/slot.sh
`timescale 1ns/1ps
module tb_slot;
    reg clk = 0; always #1 clk = !clk;
    reg rst = 1, io_req = 0, e = 0; reg [31:0] io_wdata = 0; reg [3:0] be = 0; reg [4:0] w = 0;
    wire [8:0] vcount; wire line_start, act; wire [1:0][4:0] dc;
    nds_disp #(.AR_RAM(1), .HBD(1), .TEX_IDXW(7), .OTEX_IDXW(8)) d (.clk, .rst, .vram_wr(1'b0), .w_v(1'b0), .w_vis(6'd0), .w_arm7(1'b0), .w_vbl(1'b0), .w_chg(1'b0), .w_view(3'd0),
        .io_req, .io_cpu(1'b0), .io_we(1'b1), .io_be(be), .io_addr({e, 5'd0, w}), .io_wdata, .powcnt1(16'h8203), .lcdc_ab(4'd0),
        .vcount, .line_start, .vs_act(act), .vs_dc(dc), .vr_ack(1'b0), .vr_rvalid(1'b0), .vr_rdata(64'd0), .l3d_rdata('0),
        .cap_ready(1'b1), .pal_we(1'b0), .oam_we(1'b0), .po_waddr(9'd0), .po_wdata(32'd0), .po_be(4'd0), .oam_cre(1'b0));
    wire pa, pb; wire [2:0] ba, bb;
`ifdef VSLOT_TB_MUT
    wire [1:0][4:0] dx = {dc[0], dc[1]};
`else
    wire [1:0][4:0] dx = dc;
`endif
    nds_vslot     a (.clk, .rst, .line_start, .act, .dc(dx), .we(io_req), .e, .w, .be, .wdata(io_wdata), .ph(pa), .busy(ba));
    nds_vslot_old b (.clk, .rst, .line_start, .vcount, .we(io_req), .e, .w, .be, .wdata(io_wdata), .ph(pb), .busy(bb));
    int n = 0, bad = 0, seen[3]; int seed = 1;
    always @(posedge clk) begin
        #0.1; n++; if (n == 8) rst = 0;
        io_req = !rst && $urandom_range(0, 299) == 0; e = 1'($urandom); be = 4'($urandom);
        case ($urandom_range(0, 2)) 0: w = 5'd0; 1: w = 5'd2; default: w = 5'd3; endcase
        io_wdata = $urandom; if (w == 0 && $urandom_range(0, 3) != 0) begin io_wdata[17:16] = 2'd1; io_wdata[7] = 1'b0; end
    end
    always @(negedge clk) if (!rst && n > 20) begin
        for (int i = 0; i < 3; i++) seen[i] += int'(bb[i]);
        if (pa !== pb || ba !== bb) begin bad++; if (bad < 5) $display("BAD line %0d clock %0d: %b %b, own copy %b %b", vcount, d.hc, pa, ba, pb, bb); end
        if (n == 2300000) begin $display("%s: %0d clocks, %0d bad; busy A %0d B %0d palette %0d", bad == 0 ? "PASS" : "FAIL", n, bad, seen[0], seen[1], seen[2]); $finish; end
    end
endmodule

// The display's fetches of BG VRAM and the palette, as the ARM9 meets them on the DS (docs/results/vram-pace-20261229; ds-rules R178, R198).
// A line is 355 dots of 6 bus cycles (12 clk_sys). In the first 256 dots of lines 0-191 each BG layer that is on has one cycle of the dot of its
// own (BG0-3: cycles 0, 2, 3, 4) and takes it in five dots of eight with 256 colors (the map, then a halfword every two dots: dots 0, 1, 3, 5, 7).
// A CPU's halfword in that memory waits for a free cycle. lat2d's loads and stores beside one and four such layers come out within 2 %.
// 16 colors take half the tile halfwords (dots 0, 1, 5): by the format, not measured. Affine and bitmap layers count as text here, and the OBJ
// fetches not at all (not measured either). The palette is read once a dot (cycle 0).
// arm9_mem uses it for its pacing count only: nothing here touches the VRAM port or the core's own display.
module nds_vslot_old (
    input  logic        clk, rst,
    input  logic        line_start,     // the first clock of a line, vcount its number
    input  logic [8:0]  vcount,
    input  logic        we,             // an ARM9 write to 0x04000000 / 0x04001000 + {w, 2'b00}
    input  logic        e,              // engine
    input  logic [4:0]  w,
    input  logic [3:0]  be,
    input  logic [31:0] wdata,
    output logic        ph,             // the bus cycle's second clock
    output logic [2:0]  busy            // the display has the memory in the next bus cycle: engine A's BG, engine B's, the palette
);
    logic [3:0] on [2], c8 [2];         // DISPCNT 11:8; BGnCNT bit 7
    logic       n3 [2], md [2];         // DISPCNT bit 3 (BG0 is the 3D picture: no fetch), the BG layers are shown (mode 1, no forced blank)
    logic       fb [2];
    logic       act;                    // the line's first 256 dots
    (* preserve *) logic [2:0] cy;      // the dot's cycle (preserve: a count, not a state machine; arm9_mem vq, fit #4615)
    logic [7:0] dot;
    always_ff @(posedge clk)
        if (rst) for (int x = 0; x < 2; x++) begin on[x] <= 4'd0; c8[x] <= 4'd0; n3[x] <= 1'b0; md[x] <= 1'b0; fb[x] <= 1'b0; end
        else if (we) begin
            if (w == 5'd0) begin
                if (be[0]) begin n3[e] <= wdata[3]; fb[e] <= wdata[7]; end
                if (be[1]) on[e] <= wdata[11:8];
                if (be[2]) md[e] <= wdata[17:16] == 2'd1;
            end
            if (w == 5'd2) begin if (be[0]) c8[e][0] <= wdata[7]; if (be[2]) c8[e][1] <= wdata[23]; end
            if (w == 5'd3) begin if (be[0]) c8[e][2] <= wdata[7]; if (be[2]) c8[e][3] <= wdata[23]; end
        end
    // busy is the cycle the count has just left, shown in the one after it: the display's own cycle is the one after that
    wire last = cy == 3'd5;
    logic [1:0] ly;
    logic       lv;
    always_comb case (cy) 3'd0: {lv, ly} = 3'b100; 3'd2: {lv, ly} = 3'b101; 3'd3: {lv, ly} = 3'b110; 3'd4: {lv, ly} = 3'b111; default: {lv, ly} = 3'b000; endcase
    always_ff @(posedge clk)
        if (rst || line_start) begin ph <= 1'b0; cy <= 3'd0; dot <= 8'd0; act <= !rst && vcount < 9'd192; busy <= 3'd0; end
        else begin
            ph <= !ph;
            if (ph) begin
                cy <= last ? 3'd0 : cy + 3'd1;
                if (last) begin dot <= dot + 8'd1; if (dot == 8'd255) act <= 1'b0; end
                for (int x = 0; x < 2; x++)
                    busy[x] <= act && lv && md[x] && !fb[x] && on[x][ly] && !(n3[x] && ly == 2'd0) && (dot[2:0] == 3'd0 || dot[0] && (c8[x][ly] || !dot[1]));
                busy[2] <= act && cy == 3'd0;
            end
        end
endmodule
