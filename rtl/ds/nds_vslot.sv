// The display's fetches of BG VRAM and the palette, as the ARM9 meets them on the DS (docs/results/vram-pace-20261229; ds-rules R178, R198).
// A line is 355 dots of 6 bus cycles (12 clk_sys). In the first 256 dots of lines 0-191 each BG layer that is on has one cycle of the dot of its
// own (BG0-3: cycles 0, 2, 3, 4) and takes it in five dots of eight with 256 colors (the map, then a halfword every two dots: dots 0, 1, 3, 5, 7).
// A CPU's halfword in that memory waits for a free cycle. lat2d's loads and stores beside one and four such layers come out within 2 %.
// 16 colors take half the tile halfwords (dots 0, 1, 5): by the format, not measured. Affine and bitmap layers count as text here, and the OBJ
// fetches not at all (not measured either). The palette is read once a dot (cycle 0).
// arm9_mem uses it for its pacing count only: nothing here touches the VRAM port or the core's own display.
module nds_vslot (
    input  logic        clk, rst,
    input  logic        line_start,     // the first clock of a line
    input  logic        act,            // the drawn part: the first 256 dots of lines 0-191
    input  logic [1:0][4:0] dc,         // per engine, the display's own copy of DISPCNT: bits 11:8 the layers, 7 forced blank
    input  logic        we,             // an ARM9 write to 0x04000000 / 0x04001000 + {w, 2'b00}
    input  logic        e,              // engine
    input  logic [4:0]  w,
    input  logic [3:0]  be,
    input  logic [31:0] wdata,
    output logic        ph,             // the bus cycle's second clock
    output logic [2:0]  busy            // the display has the memory in the next bus cycle: engine A's BG, engine B's, the palette
);
    logic [3:0] c8 [2];                 // BGnCNT bit 7
    logic       n3 [2], md [2];         // DISPCNT bit 3 (BG0 is the 3D picture: no fetch), the BG layers are shown (mode 1)
    (* preserve *) logic [2:0] cy;      // the dot's cycle (preserve: a count, not a state machine; arm9_mem vq, fit #4615)
    logic [2:0] dot;
    always_ff @(posedge clk)
        if (rst) for (int x = 0; x < 2; x++) begin c8[x] <= 4'd0; n3[x] <= 1'b0; md[x] <= 1'b0; end
        else if (we) begin
            if (w == 5'd0) begin
                if (be[0]) n3[e] <= wdata[3];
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
        if (rst || line_start) begin ph <= 1'b0; cy <= 3'd0; dot <= 3'd0; busy <= 3'd0; end
        else begin
            ph <= !ph;
            if (ph) begin
                cy <= last ? 3'd0 : cy + 3'd1;
                if (last) dot <= dot + 3'd1;
                for (int x = 0; x < 2; x++)
                    busy[x] <= act && lv && md[x] && !dc[x][0] && dc[x][3'd1 + 3'(ly)] && !(n3[x] && ly == 2'd0) && (dot == 3'd0 || dot[0] && (c8[x][ly] || !dot[1]));
                busy[2] <= act && cy == 3'd0;
            end
        end
endmodule
