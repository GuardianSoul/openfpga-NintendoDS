// SPDX-License-Identifier: MIT
// Fast Forward (docs/results/fast-forward-20261227): the DS's lines pass faster while it has nothing to do.
//
// nds_disp's raster is the DS's time as its games see it. While fast forward is on and both CPUs are halted, no DMA channel
// runs and the geometry engine and the 2D sequencer are idle, jump takes the raster to its next event (the HBlank, or the
// line's end), so every line, HBlank, VBlank and VCOUNT interrupt still comes, in order. The clocks, the timers, the sound,
// the card and the clock chip keep their pace.
//
// The Pocket needs its steady picture: o_ls and o_vc are the output's own raster, the DS's to the clock while fast forward
// is off. While it is on, nds_video writes both screens of a drawn frame into one of its two SDRAM buffers and shows the
// other. A frame is drawn when a buffer is free (the last one finished is the one shown; see best), from line 215, where the 3D
// raster starts, to line 214 of the next. Its lines pass faster too, each once its pixels are drawn and stored and the 3D of
// the next one is ready (rdy). The others are not drawn (no 2D lines, no 3D frame), unless the game captures them: those are
// drawn, at the DS's own pace but for the VBlank before line 215, and not shown when no buffer is free.
//
// WAIT2D: no line is lost to the speed. Both screens go through the SDRAM while it runs, which the 2D engines' reads feel, and the lines of a
// crowded picture can take longer than the DS gives them. The raster stays on its line's last clock until that line's picture has begun (late):
// behind the line before, its HBlank's DMA and its own 3D. But only for as long as the jumps since the last VBlank have saved: to a game no frame is
// longer than a DS's (games count on a VBlank to empty their lists in time). Not in the first frame, which is shown live.
//
// On: from line 215 on; the frame that starts there is still shown live, and is the first one written (first). Off: the DS
// waits at the end of its line 214 until the output's raster is there too (up to a frame, in the VBlank); the next frame is
// drawn and shown live as ever.
`default_nettype none
module nds_ff #(parameter int LINE = 4260, parameter bit WAIT2D = 0) (
    input  wire        clk, rst,
    input  wire        req,             // the player wants it
    input  wire        ss_busy,         // the save program runs: the DS's own pace
    input  wire        idle,            // nothing of the DS is at work, and nds_video has stored its line
    input  wire        rdy,             // the next line's 3D is ready
    input  wire        slow,            // the DS's own pace for now (the game saves, the lid is closed)
    input  wire        ev,              // nds_disp: the raster is at an event (its line's start or HBlank)
    input  wire        late,            // WAIT2D, nds_disp: the line ends, and its picture has not begun
    input  wire        ds_ls,           // nds_disp line_start, vcount
    input  wire  [8:0] ds_vc,
    input  wire        sw,              // pulse: the geometry engine takes a swap (at the VBlank)
    input  wire        cap,             // DISPCAPCNT bit 31: the next frame is captured
    output wire        jump,            // the raster goes to its next event
    output wire        hold,            // ... stays on its line's last clock
    output logic       skip,            // this frame is not drawn
    output wire        go3d,            // the 3D frame of line 215 is drawn
    input  wire        take,            // nds_video shows the fresh frame from here on
    output logic       o_ls,            // the output's raster, as line_start and vcount
    output logic [8:0] o_vc,
    output logic       on,              // fast forward runs (nds_video)
    output wire        want,            // ... or starts at the next line 215
    output logic       first,           // ... and its first frame is not finished
    output logic       store,           // this frame is written into the buffer
    output logic       flip,            // pulse: ... the other buffer, from here on
    output logic       fresh,           // a finished frame waits to be shown (until take)
    output logic [7:0] spd              // the speed reached, in tenths (BCD: 8'h14 is 1.4x)
);
    // the output's raster: nds_disp's hc and vc without the jumps
    logic [12:0] oc;
    logic        o_end;                 // oc is the line's last clock
    always_ff @(posedge clk) begin
        o_ls <= !rst && oc == 13'd0;
        o_end <= !rst && oc == LINE[12:0] - 13'd2;
        oc <= rst || o_end ? 13'd0 : oc + 13'd1;
        if (rst) o_vc <= 9'd0;
        else if (oc == 13'd0) o_vc <= o_vc == 9'd262 ? 9'd0 : o_vc + 9'd1;
    end

    logic rq;                           // req, taken at each VBlank
    logic at214, o_214, vb;             // the DS / the output on line 214; the DS on lines 192-214
    wire  t192 = ds_ls && ds_vc == 9'd192, t215 = ds_ls && ds_vc == 9'd215;
`ifdef FF_FREE_MUT
    wire  free = !store;                                    // (mutant: a frame drawn into the buffer that is shown)
`else
    wire  free = !store && !fresh;
`endif
    // a game with a new 3D picture every second frame works most in the frame after its swap: that one is drawn, and the other,
    // where there is more to skip, is not. So without a swap now, but one at the last VBlank, the next frame is drawn instead
    logic nsw, psw;                     // a swap at this VBlank, at the last one
`ifdef FF_SWAP_MUT
    wire  best = free;                                      // (mutant: whichever frame comes when a buffer is free)
`else
    wire  best = free && (nsw || !psw);
`endif
    wire  draw = !on || !rq || best || cap;
    assign want = on || rq;
    assign go3d = draw;
    // WAIT2D: until the line has begun, while the DS is ahead of the clock by a line or more. gn: the lines it has begun since its VBlank, less those the
    // output has ended, and one (without jumps it is 1 or 0). 15 at most, the rest is forgotten. So a frame's waits are always shorter than its jumps
    wire  wait2d;
    generate if (WAIT2D) begin : g_w2
        logic [3:0] gn;
`ifdef FF_W2FIRST_MUT
        wire  w = on && late && !ss_busy;                   // (mutant: in the frame that is shown live too)
`elsif FF_W2SS_MUT
        wire  w = on && late && !first;                     // (mutant: while the save program runs too)
`else
        wire  w = on && late && !first && !ss_busy;
`endif
        always_ff @(posedge clk)
`ifdef FF_W2CLR_MUT
            if (rst) gn <= 4'd1;                            // (mutant: with what the frames before have saved)
`else
            if (rst || t192) gn <= 4'd1;
`endif
            else if (ds_ls && !o_end) gn <= gn + {3'd0, !(&gn)};
            else if (!ds_ls && o_end) gn <= gn - {3'd0, |gn};
`ifdef FF_W2LIM_MUT
        assign wait2d = w;                                  // (mutant: without the limit)
`else
        assign wait2d = w && |gn[3:1];
`endif
    end else begin : g_nw2
        assign wait2d = 1'b0;
    end endgenerate
`ifdef FF_SYNC_MUT
    assign hold = wait2d;                                   // (mutant: off without waiting for the output)
`else
    assign hold = on && !rq && at214 && !(o_214 && o_end) || wait2d;
`endif
    always_ff @(posedge clk) begin
        flip <= 1'b0;
        if (take) fresh <= 1'b0;
        at214 <= ds_vc == 9'd214; o_214 <= o_vc == 9'd214;
        if (t192) begin rq <= req && !ss_busy && !slow; vb <= 1'b1; end
        if (t215) begin
            vb <= 1'b0;
            on <= rq; first <= rq && !on;
            store <= rq && (!on || best);
            flip <= rq && on && best;
            psw <= nsw;
            if (rq && on && store) fresh <= 1'b1;
            if (!rq) fresh <= 1'b0;
            skip <= !draw;
        end
        nsw <= sw || (nsw && !t215);
        if (rst) begin nsw <= 1'b0; psw <= 1'b0; rq <= 1'b0; on <= 1'b0; first <= 1'b0; store <= 1'b0; fresh <= 1'b0; skip <= 1'b0; vb <= 1'b0; flip <= 1'b0; end
    end

    // the speed for nds_video's mark: half the DS frames in 20 of the output's, 9.9 at most; new at a line 215, so it stands still
    // while a frame is drawn. (pr, cu, ct: the frames so far with the one that starts there, halved)
    logic [4:0] wn;
    logic       pr;
    logic [3:0] cu, ct;
    always_ff @(posedge clk) begin
        if (o_214 && o_end && !(wn[4] && wn[2])) wn <= wn + 5'd1;
        if (t215 && !(ct == 4'd9 && cu == 4'd9)) begin
            pr <= !pr;
            if (pr) begin cu <= cu == 4'd9 ? 4'd0 : cu + 4'd1; if (cu == 4'd9) ct <= ct + 4'd1; end
        end
        if (!on || (t215 && wn[4] && wn[2])) begin
            spd <= on ? {ct, cu} : 8'h10;
            wn <= 5'd0; pr <= 1'b1; cu <= 4'd0; ct <= 4'd0;
        end
    end

    // a jump: 16 clocks after the last event at the earliest (its interrupt reaches the CPUs, its DMA starts), and only
    // when nothing has moved since
    logic [3:0] n;
    logic       ok;
    always_ff @(posedge clk) begin
`ifdef FF_RDY_MUT
        ok <= on && rq && (skip || vb || !first && !cap) && idle && !ss_busy && !slow;     // (mutant: a drawn line without its 3D)
`else
        ok <= on && rq && (skip || vb || !first && !cap && rdy) && idle && !ss_busy && !slow;
`endif
        n <= !ok || ev || jump ? 4'd0 : n + {3'd0, n != 4'd15};
    end
    assign jump = &n && ok && !ev;
`ifndef ALTERA_RESERVED_QIS
    // off, the two rasters are one
    always_ff @(posedge clk) if (!rst && !on && {o_ls, o_vc} != {ds_ls, ds_vc}) $error("nds_ff: off, but the output's raster is not the DS's");
`endif
endmodule
`default_nettype wire
