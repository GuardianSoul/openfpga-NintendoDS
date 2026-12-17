// Geometry engine vertex-finish unit (docs/geometry-engine.md, "Fixed-function hot spots", item D):
// the per-vertex final colour, pre-packed beat words and polygon bounds of the viewport loop
// (ucode.py VPV: fcol, pack_words, BVX), bit for bit, beside the microcoded engine.
//
// It follows one viewport vertex at a time, from the engine's register-file traffic:
//   - VPV's VARM wait arms it, and the next write of a group's W (word G_W, VPV's next instruction)
//     starts it and names the group (other code writes G_W too: reset clears the groups);
//   - the vertex's colour words G_C+0..2 and texture coordinates G_T+0..1, which VPV reads on
//     otherwise idle ports (port A or B, data in stage O), give the beat words:
//       fc_c = (G_C+c >>> 12) == 0 ? 0 : ((G_C+c >>> 12) << 4 | 15) & 0x1FF
//       W1 = r << 25, W2 = r >> 7 | g << 2 | b << 11 | s << 20, W3 = ((s & 0xFFFF) | t << 16) >> 12
//   - VPV's write of G_FY (after G_FX) gives the bounds, with the list index IDX / IDXB:
//       KT = min(KT, y << 4 | IDX), KB = max(KB, (y << 9 | x) << 4 | IDXB)
//     and WOR |= w, DEG |= w == 0 already at the G_W write
// KT, KB, WOR and DEG are kept here as well as in the register file: the engine's own writes of them
// (VPORT's start values, the reused vertices' BVX, BOUNDS) are snooped. The unit's results go through
// the engine's write port in cycles the engine doesn't write. The microcode waits on busy before it
// starts a vertex or a polygon's viewport pass, and before BOUNDS.
module gpu3d_gxvfin #(
    parameter logic [10:0] A_KT = 11'h0, A_KB = 11'h0, A_WOR = 11'h0, A_DEG = 11'h0,
    parameter logic [10:0] A_IDX = 11'h0, A_IDXB = 11'h0,
    // vertex groups: GRP + 16 g, g < 32 (ucode.py), and the words of a group
    parameter int G_C = 4, G_W = 7, G_T = 8, G_FX = 10, G_FY = 11, G_W1 = 12,
    // 0 (VFIN-lite, gpu3d_gxeng VFIN = 2): the colour and beat words only; the bounds stay in microcode
    parameter bit BOUNDS = 1
) (
    input  logic        clk,
    input  logic        rst,
    input  logic        arm,               // VPV's VARM wait fell through: its next instruction writes G_W
    input  logic        we,                // the engine's register-file write (stage M)
    input  logic [10:0] wa,
    input  logic [31:0] wd,
    input  logic [10:0] ra_o,              // the register-file read addresses of the data in stage O
    input  logic [31:0] qa,
    input  logic [9:0]  rb_o,
    input  logic [31:0] qb,
    input  logic        wfree,             // the engine's write port is free this cycle (no engine or LUNIT write)
    output logic        busy,
    output logic        cw,                // a result write, in a free cycle
    output logic [10:0] cwa,
    output logic [31:0] cwd
);
    function automatic logic in_grp(input logic [10:0] a, input logic [4:0] g, input int off);
        return a[10:9] == 2'b01 && a[8:4] == g && a[3:0] == 4'(off);
    endfunction

    // ---- snooped polygon state
    logic [3:0]  idx, idxb;
    logic [11:0] kt;                   // min(y << 4 | i): y < 256
    logic [20:0] kb;                   // max((y << 9 | x) << 4 | 15 - i)
    logic [23:0] w_or;
    logic        deg;

    // ---- the vertex
    typedef enum logic [1:0] {V_IDLE, V_ARM, V_RUN, V_WB} vst_t;
    vst_t        vst;
    logic [4:0]  g;                    // its group
    logic [4:0]  got;                  // r, g, b, s, t captured
    logic [4:0]  fv [3];               // (G_C+c >>> 12)[4:0]
    logic [2:0]  fnz;                  // (G_C+c >>> 12) != 0
    logic [15:0] ts, tt;
    logic [8:0]  fx;
    logic        bnd;                  // the bounds are in (G_FY written)
    logic [6:0]  wq;                   // results still to write: W1, W2, W3, KT, KB, WOR, DEG

    wire wg = we && wa[10:9] == 2'b01 && wa[3:0] == 4'(G_W);    // VPV: a vertex's W
    function automatic logic [8:0] fcol(input int c);
        return fnz[c] ? {fv[c], 4'hF} : 9'd0;
    endfunction
    wire [8:0]  fr = fcol(0), fg = fcol(1), fb = fcol(2);
    wire [31:0] w1 = {fr[6:0], 25'd0};
    wire [31:0] w2 = {ts[11:0], fb, fg, fr[8:7]};
    wire [31:0] w3 = {12'd0, tt, ts[15:12]};

    // the next result in order, written when the engine leaves the port free
    logic [2:0]  wsel;
    always_comb begin
        wsel = 3'd7;
        for (int i = 6; i >= 0; i--) if (wq[i] && (BOUNDS || i < 3)) wsel = 3'(i);
    end
    always_comb begin
        cwa = '0; cwd = '0;
        unique case (wsel)
            3'd0: begin cwa = {2'b01, g, 4'(G_W1)};     cwd = w1; end
            3'd1: begin cwa = {2'b01, g, 4'(G_W1 + 1)}; cwd = w2; end
            3'd2: begin cwa = {2'b01, g, 4'(G_W1 + 2)}; cwd = w3; end
            3'd3: begin cwa = A_KT;  cwd = {20'd0, kt}; end
            3'd4: begin cwa = A_KB;  cwd = {11'd0, kb}; end
            3'd5: begin cwa = A_WOR; cwd = {8'd0, w_or}; end
            3'd6: begin cwa = A_DEG; cwd = {31'd0, deg}; end
            default: ;
        endcase
    end
    assign cw = wsel != 3'd7 && wfree;
    assign busy = vst != V_IDLE;

    // the colour and texture coordinate reads, either port: from the trigger cycle on (the instruction
    // after VPV's G_W write has its read data in O while that write is in M)
    wire        act = wg && vst == V_ARM || vst == V_RUN;
    wire [4:0]  gc = vst == V_ARM ? wa[8:4] : g;
    logic [4:0] got_n;
    always_comb begin
        got_n = '0;
        for (int k = 0; k < 2; k++) begin
            logic [10:0] a;
            a = k == 0 ? ra_o : {1'b0, rb_o};
            for (int c = 0; c < 3; c++) if (act && in_grp(a, gc, G_C + c)) got_n[c] = 1'b1;
            if (act && in_grp(a, gc, G_T))     got_n[3] = 1'b1;
            if (act && in_grp(a, gc, G_T + 1)) got_n[4] = 1'b1;
        end
    end
    always_ff @(posedge clk)
        for (int k = 0; k < 2; k++) begin
            logic [10:0] a;
            logic [31:0] q;
            a = k == 0 ? ra_o : {1'b0, rb_o};
            q = k == 0 ? qa : qb;
            for (int c = 0; c < 3; c++)
                if (act && in_grp(a, gc, G_C + c)) begin fv[c] <= q[16:12]; fnz[c] <= q[31:12] != 20'd0; end
            if (act && in_grp(a, gc, G_T))     ts <= q[15:0];
            if (act && in_grp(a, gc, G_T + 1)) tt <= q[15:0];
        end

    always_ff @(posedge clk) begin
        // the engine's writes of the polygon state (the unit's own results equal what it holds)
        if (BOUNDS && we) begin
            if (wa == A_IDX)  idx  <= wd[3:0];
            if (wa == A_IDXB) idxb <= wd[3:0];
            if (wa == A_KT)   kt   <= wd[11:0];
            if (wa == A_KB)   kb   <= wd[20:0];
            if (wa == A_WOR)  w_or  <= wd[23:0];
            if (wa == A_DEG)  deg  <= wd[0];
        end
        if (rst) begin vst <= V_IDLE; wq <= '0; end
        else unique case (vst)
            V_IDLE: if (arm) vst <= V_ARM;
            V_ARM: if (wg) begin
                g <= wa[8:4]; bnd <= 1'b0; vst <= V_RUN;
                if (BOUNDS) begin
                    w_or <= w_or | wd[23:0];    // W is known here: no copy of it is kept
                    deg <= deg | (wd[23:0] == 24'd0);
                end
                got <= got_n;
            end
            V_RUN: begin
                got <= got | got_n;
                if (BOUNDS && we && in_grp(wa, g, G_FX)) fx <= wd[8:0];
                if (BOUNDS && we && in_grp(wa, g, G_FY)) begin
                    // the bounds (y is the word being written; the list index is IDX / IDXB)
                    if ({wd[7:0], idx} < kt) kt <= {wd[7:0], idx};
                    if ({wd[7:0], fx, idxb} > kb) kb <= {wd[7:0], fx, idxb};
                    bnd <= 1'b1;
                end
                if (&got && (bnd || !BOUNDS)) begin wq <= BOUNDS ? 7'h7F : 7'h07; vst <= V_WB; end
            end
            V_WB: begin
                if (cw) wq[wsel] <= 1'b0;
                if (wq == 7'(1 << wsel) && cw) vst <= V_IDLE;
            end
            default: vst <= V_IDLE;
        endcase
    end
`ifndef SYNTHESIS
    // synthesis translate_off
    int bcnt = 0;
    always_ff @(posedge clk) begin
        bcnt <= busy ? bcnt + 1 : 0;
        if (bcnt == 400) $display("gxvfin: busy 400 clocks: state %0d group %0d got %b bounds %b queue %b", vst, g, got, bnd, wq);
    end
    // synthesis translate_on
`endif
endmodule

// GX_PAR step 3 (FU; docs/geometry-engine-par.md 7f/7g): the polygon finish in hardware while the microcode waits at
// jc FRUN. The formulas are ucode.py vp_ff's and the FF header and beats_ff's, bit for bit (as gx-lean2's gpu3d_gxfin,
// from which this is adapted for the card: no group copies, no snapshot, no own multipliers):
//   phase 0 (VPORT's jc FRUN, xarg 0), for the list entries i < LN (groups LA[i]):
//     a reused entry (i < CS): W, FX, FY read from its group;
//     a new entry: W = Position[3] & 0xFFFFFF; W == 0: FX = FY = 0, FZ = 0x7FFE00; else posX = x + W, posY = W - y,
//       den = W << 1, or with W > 0xFFFF posX >> 1, posY >> 1, den = W & ~1; FX = (((posX * Viewport[4]) mod 2^32)
//       / den + Viewport[0]) & 0x1FF, FY likewise with [5], [3] and 0xFF; FZ (not with W-buffering) =
//       clamp((((|z| << 14) / W) ^ zm) - zm + 0x3FFF) << 9, 0, 0xFFFFFF), zm = z >> 31; the beat words
//       W1 = r << 25, W2 = r >> 7 | g << 2 | b << 11 | s << 20, W3 = (s & 0xFFFF | t << 16) >> 12 (gpu3d_gxvfin's);
//       its W, FX, FY, FZ, W1..W3 go to its group (the zero-dot rule and the next strip polygon read them);
//     every entry: KT = min(y << 4 | i), KB = max((y << 9 | x) << 4 | 15 - i), WOR |= W, DEG |= W == 0;
//     last, the sort key (TRT | TRA) << 16 | ybot << 8 | ytop into A_KEY for the microcode's sort operations;
//   phase 1 (xarg 1): the header beat (CATTR, TEXP, words 2 and 3) and the vertex beats of entries 0..LN-1 (W
//     normalized by the W size, K4 of WOR), word by word as the microcode's O0..O3 and PUSHH / PUSHV.
// The vertex groups and CATTR / TEXP are read through the engine's two register-file ports, which the waiting
// microcode leaves idle (rd: the unit's registered addresses); the other words are snooped from the register-file
// writes. The products go through the engine's scalar MAC (mo: its operands, the product's low word back as pr three
// clocks later); the divisions on three gpu3d_gxdiv (R4, no clk_2x). The finished words go through the write port in
// clocks the engine and the lighting unit leave free (wfree).
// BG (docs/plan-next.md §27, engine31 step 1): phase 1 in the background. A copy of the words a beat reads (W, FX,
// FY, FZ, W1, W2, W3) of groups 0-3 (the PU's slot groups), written by every register-file write to them, in two
// MLABs read as the two ports read; a polygon whose list is all in those groups (LN <= 4, no clip-pool vertex)
// reads its beats there. Its header still reads CATTR and TEXP through the ports while the microcode waits at jc FRUN;
// with TEXP's read issued (and no record held) the unit sets fin, the jc falls through and the microcode goes on
// (COMMIT, the next vertices) while the beats leave. The list, LN and W-buffer bit are taken at phase 1's start; the
// next phase 0 starts only once phase 1 is done (go needs !p1), so records stay in order and no group's words change
// under a beat (the next writes to them are that phase 0's).
// hcap marks the header's first word (gpu3d_gxeng keeps the record index from it: COMMIT moves NP meanwhile).
module gpu3d_gxfu
    import gpu3d_gxu_pkg::*;
#(
    parameter logic [10:0] A_LA = 11'h0, A_LN = 11'h0, A_CS = 11'h0, A_FATTR = 11'h0, A_VP = 11'h0,
    parameter logic [10:0] A_TEXPAL = 11'h0, A_FACING = 11'h0, A_CATTR = 11'h0, A_TEXP = 11'h0,
    parameter logic [10:0] A_TRT = 11'h0, A_TRA = 11'h0, A_KEY = 11'h0,
    parameter int G_P = 0, G_C = 4, G_W = 7, G_T = 8, G_FX = 10, G_FY = 11, G_W1 = 12, G_FZ = 15,
    parameter bit SHDIV = 1'b0,         // the divisions one after another on the engine's divider (ds .. dq), not on three own
    parameter bit ZSH = 1'b0,           // (not SHDIV) X and Y on two own dividers, Z on the engine's (ds .. dq): the engine's
                                        // divider and a third own one never work at once (the microcode waits at jc FRUN)
    parameter bit XY1 = 1'b0,           // (ZSH) X and Y on one own divider, Y after X (its product held): one divider less
    parameter bit BG = 1'b0,            // phase 1 in the background (above)
    parameter bit BG8 = 1'b0            // (BG) the store and the background lists over groups 0-7 (the split's two slot sets)
) (
    input  logic         clk,
    input  logic         rst,
    input  logic         we,                // every register-file write (the snoops)
    input  logic [10:0]  wa,
    input  logic [31:0]  wd,
    input  logic         run,               // the jc FRUN is in I this clock
    input  logic         xarg,              // its phase
    // the snooped list words, for the polygon unit's commit (gpu3d_gxeng PU_CM): the first four groups, LN, CS
    output logic [19:0]  l_la,
    output logic [3:0]   l_ln,
    output logic [1:0]   l_cs,
    input  logic         kill,              // phase 0 is dropped (the polygon is rejected or clipped; ucode.py EFIN)
    input  logic         can,               // no engine write in flight (we_o, we_m): a phase may start
    output logic         cond,              // the jc's condition: the phase is not done
    output logic         busy,
    output logic         bgb,               // BG: phase 1 runs in the background mode (the microcode may have gone on)
    output logic         hcap,              // BG: the header's first word is written this clock (the record index is taken)
    // the read ports (registered: the addresses the RAMs take next clock; their data qa, qb the clock after)
    output logic         rd,
    output logic [10:0]  ra,
    output logic [9:0]   rb,
    input  logic [31:0]  qa,
    input  logic [31:0]  qb,
    // the write port: a request, taken when wfree
    output logic         cw,
    output logic [10:0]  cwa,
    output logic [31:0]  cwd,
    input  logic         wfree,
    // the engine's scalar MAC (registered operands; the product's low word in pr three clocks after mo)
    output logic         mo,
    output logic [31:0]  mao,
    output logic [8:0]   mbo,
    input  logic [31:0]  pr,
    // the polygon record words and pushes (registered, as the microcode's O0..O3 / PUSHH / PUSHV in M)
    input  logic         po_valid,
    input  logic         po_ready,
    output logic         ow,
    output logic [1:0]   owk,
    output logic [31:0]  owd,
    output logic         opush,
    output logic         optype,            // 0 header, 1 vertex
    // SHDIV: the engine's divider (start, its inputs; busy and the quotient back)
    output logic         ds,
    output logic [1:0]   dqb,
    output logic [63:0]  dnum,
    output logic [31:0]  dden,
    input  logic         dbusy,
    input  logic [31:0]  dq
);
    localparam bit BSM = BG && BG8;      // the beat store in one M10K (below)
    // ---------------- snooped words
    logic [4:0]  la [10];               // the list's groups (LA + k: 0x200 + 16 g)
    logic [3:0]  ln;
    logic [1:0]  cs;
    logic        wbuf, facing, trt, tra;
    logic [7:0]  vp0, vp3, vp5;
    logic [8:0]  vp4;
    logic [12:0] texpal;
    always_ff @(posedge clk) if (we) begin
        for (int k = 0; k < 10; k++) if (wa == A_LA + 11'(k)) la[k] <= wd[8:4];
        if (wa == A_LN) ln <= wd[3:0];
        if (wa == A_CS) cs <= wd[1:0];
        if (wa == A_FATTR) wbuf <= wd[1];
        if (wa == A_VP) vp0 <= wd[7:0];
        if (wa == A_VP + 11'd1) vp3 <= wd[7:0];
        if (wa == A_VP + 11'd2) vp4 <= wd[8:0];
        if (wa == A_VP + 11'd3) vp5 <= wd[7:0];
        if (wa == A_TEXPAL) texpal <= wd[12:0];
        if (wa == A_FACING) facing <= wd[0];
        if (wa == A_TRT) trt <= wd[0];
        if (wa == A_TRA) tra <= wd[0];
    end
    assign l_la = {la[3], la[2], la[1], la[0]};
    assign l_ln = ln;
    assign l_cs = cs;
    function automatic [10:0] ga(input [4:0] g, input int w);   // a group's word
        return {2'b01, g, 4'(w)};
    endfunction
    function automatic [8:0] fcol(input [31:0] c);
`ifdef GXFU_MUT
        return c[31:12] != 20'd0 ? {c[16:12], 4'hE} : 9'd0;   // mutant: the colour's low bits 14
`else
        return c[31:12] != 20'd0 ? {c[16:12], 4'hF} : 9'd0;
`endif
    endfunction

    // ---------------- phases
    logic p0, p1, fin;
    wire  gx = run && xarg;             // the phase a go starts (a kept request is phase 0's)
    logic kdone;                        // phase 0: the key is queued (the phase ends once it is written)
`ifdef GXFU_BG_ORD_MUT
    logic pend;
    wire  go = (run || pend) && !p0 && !(p1 && !(BG && bgm && !gx)) && !fin && can;   // (mutant: phase 0 beside a background phase 1)
`else
    // a phase 0 asked for while it could not start (a background phase 1, a write in flight) is kept: the microcode
    // may go on after its jc FRUN (ucode.py EFIN) and waits at VPORT's
    logic pend;
`ifdef GXFU_CAN_MUT
    wire  go = (run || pend) && !p0 && !p1 && !fin;                 // (mutant: beside a write in flight, CS's)
`else
    // (ZSH: and the engine's divider idle: a dropped phase 0 leaves its Z running there)
    wire  go = (run || pend) && !p0 && !p1 && !fin && can && !(ZSH && dbusy);
`endif
`endif
    assign cond = !fin;
    assign busy = p0 || p1;
    // bounds
    logic [11:0] kt;
    logic        kclr;                  // phase 0 started last clock: the bounds restart
    logic [20:0] kb;
    logic [5:0] weight_nibbles;
    logic        deg;

    // ---------------- phase 0, stage A: the reads of an entry (ak 0..4 for a new one, 0..1 for a reused one)
    logic [3:0]  ai;
    logic [2:0]  ak;
    logic        a_on;                  // entries left to read
    logic        a_hand;                // a new entry's data are not yet with stage B
    logic        a_rdy;                 // ... and its position words are in (B may take them)
    wire         anew = ai >= {2'd0, cs};
    // the finished words still to write: A's W, W1, W2, W3 (each with its group), B's FX, FY, FZ, the key
    logic        pw, pw1, pw2, pw3, pfx, pfy, pfz, pk;
    logic [4:0]  gw, gw1, gw3, gb;      // (W2 is written with gw1: W2's read waits for !pw1 && !pw2 and comes after W1's)
    logic        a_iss;
    always_comb begin
        a_iss = p0 && a_on;
        if (anew) case (ak)
            3'd0: a_iss = a_iss && !a_hand && !pw;
            3'd2: a_iss = a_iss && !pw1 && !pw2;
            3'd3: a_iss = a_iss && !pw2 && !pw3;
            3'd4: a_iss = a_iss && !pw3;
            default: ;
        endcase
    end
    wire a_last = anew ? ak == 3'd4 : ak == 3'd1;
    // a read's tag: as the address goes to the RAM (t1), as its data come back (t2). t1 has no group: a phase 0
    // read's address is its group's word (ra[8:4] the group; phase 1 never runs with phase 0), so t2 takes the
    // group from ra (it is read only with t2.v)
    typedef struct packed { logic v; logic nw; logic [2:0] k; logic [3:0] i; } tag1_t;
    typedef struct packed { logic v; logic nw; logic [2:0] k; logic [3:0] i; logic [4:0] g; } tag_t;
    tag1_t t1;
    tag_t  t2;

    // phase 1: record r (0 the header, 1..LN entry r - 1's beat), step s (0..7; the next record's steps 0 and 1 go
    // with this one's 6 and 7)
    logic [3:0]  r;
    logic [2:0]  s;
    wire         hdr  = r == 4'd0;
    // BG: phase 1's list, LN and W-buffer bit as at its start (bgm: this phase 1 in the background); the beats read
    // them for as long as the store holds records back. The header's palette and facing are read at its steps 5
    // and 6, three clocks after the jc falls through, where the microcode runs COMMIT, which writes neither (checked)
    logic        bgm;
    logic [2:0]  sla [4];
    logic [2:0]  sln;
    logic        swb;
    wire  [3:0]  lnx = (BG && bgm) ? {1'b0, sln} : ln;
    wire         wbx = (BG && bgm) ? swb : wbuf;
    wire         more = r != lnx;       // a beat follows
    wire         ofree = !(po_valid && !po_ready);

    // Phase 0 tags an issued read. Phase 1 reads the current beat in steps 0–4
    // and prefetches the next beat in steps 6–7. The phases never overlap.
    wire [3:0] list_index = p1 ? ((&s[2:1]) ? r : r - 4'd1) : ai;
`ifdef GXFU_BG_IDX_MUT
    wire [4:0] read_group = la[list_index];                                       // (mutant: the live list in the background)
`else
    wire [4:0] read_group = (BG && bgm && p1) ? {2'd0, sla[list_index[1:0]]} : la[list_index];
`endif

    // the read addresses (registered: rd, ra, rb). A group's word (the header's CATTR and TEXP aside), the word from
    // the phase's step; where no data are taken the word is whatever is cheapest, not zero: with rd low (outside the
    // phases; the register file's ports follow ra and rb only with rd), a phase 0 entry's word past its last (rb at
    // a new entry's ak 4 and a reused one's 1: their qb is not taken), and in phase 1 a header's step 0, step 5 and
    // steps 6-7 with no beat to follow (the store's line at bsi(ra) is taken only at a beat's steps 2-6, from its
    // steps 0-4 or the record before's 6-7; a header takes qa at steps 3-4 alone), and BSM's rb (the beats read the
    // store, the header port A alone). t2's group is ra's, read only with t2.v (phase 0's issues)
    logic        rd_n;
    logic [10:0] ra_n, rb_n;
    always_comb begin
        logic [3:0] wra, wrb;
        if (anew) case (ak)
            3'd0: begin wra = 4'(G_P + 3); wrb = 4'(G_P); end
            3'd1: begin wra = 4'(G_P + 1); wrb = 4'(G_P + 2); end
            3'd2: begin wra = 4'(G_C);     wrb = 4'(G_C + 1); end
            3'd3: begin wra = 4'(G_C + 2); wrb = 4'(G_T); end
            default: begin wra = 4'(G_T + 1); wrb = 4'(G_T); end
        endcase else begin
            wra = ak == 3'd0 ? 4'(G_W) : 4'(G_FY); wrb = 4'(G_FX);
        end
        rd_n = a_iss;
        if (p1) begin
            // BG: a background phase 1 uses the ports only for its header's CATTR and TEXP (the microcode waits then)
            rd_n = !(BG && bgm) || hdr && (s == 3'd1 || s == 3'd2);
            case (s)
                3'd0, 3'd6: wra = 4'(G_W);
                3'd1, 3'd7: wra = 4'(G_FY);
                3'd2:       wra = 4'(G_W1);
                3'd3:       wra = 4'(G_W1 + 1);
                default:    wra = 4'(G_W1 + 2);
            endcase
            if (!BSM) wrb = s[0] ? 4'(G_FZ) : 4'(G_FX);
        end
`ifdef GXFU_RDC_MUT
        if (p1 && s == 3'd2) wra = 4'(G_W1 + 1);                                  // (mutant: a beat's step 2 reads W2)
`endif
        ra_n = ga(read_group, wra);
        rb_n = ga(read_group, wrb);
        if (p1 && hdr && s == 3'd1) ra_n = A_CATTR;
        if (p1 && hdr && s == 3'd2) ra_n = A_TEXP;
    end

    // ---------------- stage A's data (t2), stage B
    logic [23:0] aw;                    // W
    logic [31:0] apx, apy;              // posX, posY (halved for W > 0xFFFF)
    logic [45:0] anz;                   // |z| << 14
    logic        azn, awb;
    // the divisor of X and Y (W << 1, or W & ~1 with W > 0xFFFF): a function of W and its size, formed from aw and awb
    // as B takes the entry (its register was loaded with them, in the same clock, so it always held this value)
`ifdef GXFU_ADEN_MUT
    wire  [24:0] aden = awb ? {1'b0, aw & ~24'd3} : {aw, 1'b0};    // (mutant: bit 1 dropped with W > 0xFFFF)
`else
    wire  [24:0] aden = awb ? {1'b0, aw & ~24'd1} : {aw, 1'b0};
`endif
    logic [3:0]  a_i;
    logic [8:0]  fr, fg, fb;
    logic [15:0] ts, tt;
    // a reused entry's (phase 1: the beat's) W: aw's register. Their lives never meet: a reused entry's W is taken at
    // its word 0 and read at its word 1 (its bound), the next clock; the reused entries precede the first new entry
    // (ai only counts up in a phase 0, and CS holds through it), whose W lives from its word 0 to B's take and its
    // write (pw), and the next new entry's word 0 waits for both; phase 1 never runs with phase 0 (go needs !p0, a
    // phase 0 ends with B and every write done), and its beats take their W at step 2 and read it at steps 3-4
    wire  [23:0] rw = aw;
    // ... and its FX: ts's low bits, the same way (a new entry's ts lives from its word 3 to its write, pw2)
    wire  [8:0]  rfx = ts[8:0];
    // stage B: the products (the engine's MAC), the divisions
    logic        b_on;
    logic [2:0]  bc;                    // clocks since B took the entry (saturating at 4)
    logic [23:0] bw;
    logic        bwz;                   // bw == 0, taken with it at B's take (from Z's start test on aw), read only with b_on
    logic        bzn;
    logic [24:0] bden;
    logic [3:0]  bi;
    logic [4:0]  bgr;
    logic [8:0]  ofx;
    logic [7:0]  ofy;
    logic [23:0] ofz;
    wire         b_fin;                 // B's entry is done
    wire         b_take = a_rdy && (!b_on || b_fin);
    // the products' first operand, read by the engine only with mo: posX the clock after B's take (bc 0), posY the
    // clock after (bc 1); apx and apy hold the entry's until the next entry's words 0 and 1 come in, which wait for
    // a_hand, which B's take clears (3 and 4 clocks on at the earliest)
`ifdef GXFU_MAO_MUT
    assign mao = bc[1] ? apy : apx;                 // (mutant: posY at bc 2)
`else
    assign mao = bc[0] ? apy : apx;
`endif
    // ... and the second, Viewport[4] / [5]: the engine writes no snooped word while the unit runs (the microcode
    // loops at its jc FRUN), so vp4 and vp5 hold from B's take to mo
`ifdef GXFU_MBO_MUT
    assign mbo = bc[0] ? vp4 : {1'b0, vp5};         // (mutant: the two swapped)
`else
    assign mbo = bc[0] ? {1'b0, vp5} : vp4;
`endif
    logic        dbx, dby, dbz;
    logic [31:0] dqx, dqy, dqz;
    wire         dsz = b_take && aw != 24'd0 && !wbuf;
    wire         dsx = b_on && bc == 3'd2 && !bwz;
    wire         dsy = b_on && bc == 3'd3 && !bwz;
    generate if (!SHDIV) begin : g_div3
        if (XY1) begin : g_xy1
            // one own divider for X and Y: X starts with dsx; Y's product is held (jy) and starts once X's division
            // is done (a clock after X's quotient is in, which is held); dbx / dby until each quotient is in
            logic        jy, ya, xa, dxyb;
            logic [31:0] hpy, hqx, hqy, dxyq;
            wire         xend = xa && !dxyb, yend = ya && !dxyb;
            wire         sy = jy && !dxyb && !dsx;   // (in X's last clock: its quotient is in q now, held as hqx)
            gpu3d_gxdiv #(.SMALL(1'b1), .R4(1'b1), .P2X(1'b0)) u_dxy (.clk, .clk2(1'b0), .rst, .start(dsx || sy), .qb(2'd0),
`ifdef GXFU_XY1_MUT
                                                                   .num({32'd0, pr}), .den({7'd0, bden}),   // (mutant: Y on the bus's product)
`else
                                                                   .num({32'd0, dsx ? pr : hpy}), .den({7'd0, bden}),
`endif
                                                                   .busy(dxyb), .q(dxyq));
            assign dbx = xa;
            assign dby = jy || ya;
            assign dqx = xend ? dxyq : hqx;
            assign dqy = yend ? dxyq : hqy;
            always_ff @(posedge clk) begin
                if (xend) begin hqx <= dxyq; xa <= 1'b0; end
                if (yend) begin hqy <= dxyq; ya <= 1'b0; end
                if (dsx) xa <= 1'b1;
                if (dsy) begin jy <= 1'b1; hpy <= pr; end
                if (sy) begin jy <= 1'b0; ya <= 1'b1; end
                if (rst) begin jy <= 1'b0; ya <= 1'b0; xa <= 1'b0; end
            end
        end else begin : g_xy2
            // the retry test of both (a quotient past 10 bits), on the product as each starts: X at bc 2, Y at bc 3
            wire xy_ovf = {3'b0, pr[31:11]} >= bden[24:1];
            gpu3d_gxdiv_xy u_dx (.clk, .rst(rst || kill), .start(dsx), .num(pr[31:1]), .den(bden[24:1]), .ovf(xy_ovf), .busy(dbx), .q(dqx));
`ifdef GXFU_XYOVF_MUT
            gpu3d_gxdiv_xy u_dy (.clk, .rst(rst || kill), .start(dsy), .num(pr[31:1]), .den(bden[24:1]), .ovf(1'b0), .busy(dby), .q(dqy));   // (mutant: Y never retries)
`else
            gpu3d_gxdiv_xy u_dy (.clk, .rst(rst || kill), .start(dsy), .num(pr[31:1]), .den(bden[24:1]), .ovf(xy_ovf), .busy(dby), .q(dqy));
`endif
        end
        if (ZSH) begin : g_zsh
            // Z starts when the engine divider is free. Stage B owns bw and
            // the divider's quotient until the entry finishes.
            // Z's numerator is anz itself, not a copy taken at B's take (hnz): Z starts the clock after the take (ds,
            // jz with the divider free; the divider latches it then), and anz changes only at the next new entry's
            // word 1, three clocks after the take at the earliest (its word 0 issues once the take clears a_hand). The
            // divider is free then: the unit's last Z ended before this entry's B could take it (b_fin waits !dbz), and
            // the microcode waits for every division of its own before a DISP, a jc FRUN or another division (DBUSY;
            // tools/gxasm over the card's image), so none runs beside phase 0 (a sim check below)
            logic        jz, zact;
            wire         zend = zact && !dbusy;
            assign ds   = jz && !dbusy && !rst;
            assign dqb  = 2'd1;
`ifdef GXFU_ZSH_MUT
            assign dnum = {18'd0, anz} >> 1;                // (mutant: half the numerator)
`elsif GXFU_HNZ_MUT
            assign dnum = {18'd0, anz[45:15], 15'd0};       // (mutant: |z|'s lowest bit lost)
`else
            assign dnum = {18'd0, anz};
`endif
            assign dden = {8'd0, bw};
            assign dbz  = jz || zact && dbusy;              // (zend's clock: the quotient is in dq)
            assign dqz  = dq;
            always_ff @(posedge clk) begin
                if (zend) zact <= 1'b0;
                if (ds) begin zact <= 1'b1; jz <= 1'b0; end
                if (dsz) jz <= 1'b1;
                if (kill) jz <= 1'b0;
                if (rst) begin jz <= 1'b0; zact <= 1'b0; end
            end
`ifndef SYNTHESIS
            // synthesis translate_off
            always_ff @(posedge clk) if (!rst && jz && dbusy) $error("gpu3d_gxfu ZSH: Z's start waits for the divider (anz may change)");
            // synthesis translate_on
`endif
        end else begin : g_zown
            gpu3d_gxdiv #(.SMALL(1'b1), .R4(1'b1), .P2X(1'b0)) u_dz (.clk, .clk2(1'b0), .rst, .start(dsz), .qb(2'd1),
                                                                   .num({18'd0, anz}), .den({8'd0, aw}), .busy(dbz), .q(dqz));
            assign ds = 1'b0; assign dqb = '0; assign dnum = '0; assign dden = '0;
        end
    end else begin : g_div1
        // one divider: the starts above become jobs, run in the order Z, X, Y (Z at once when it is taken, X and
        // Y on their products, held); dbx / dby / dbz stay set until the job's last divider clock, and its
        // quotient is the divider's q then (held for the jobs after it)
        logic        jz, jx, jy;                // pending
        logic        dact;                      // a job is on the divider
        logic [1:0]  dcur;                      // 0 Z, 1 X, 2 Y
        logic [45:0] hnz;
        logic [23:0] hzw;
        logic [31:0] hpx, hpy, hqx, hqy, hqz;
        wire         dend = dact && !dbusy;     // the job's quotient is in dq
        // Z starts from its held words a clock after stage B takes the entry (NDSPlay15g #2708: B's take -> the divider's
        // operand mux was the chip's worst cone, -0.454 ns); B takes an entry only once the last one's Z is done, so jz is free
        wire         sz = jz;
        wire         px_ = jx && !sz, py_ = jy && !sz && !jx;
        assign ds   = !dbusy && (sz || px_ || py_) && !rst;
        assign dqb  = sz ? 2'd1 : 2'd0;
`ifdef GXFU_SHDIV_MUT
        assign dnum = jz ? {18'd0, hnz} : {32'd0, hpx};        // mutant: Y on X's product
`else
        assign dnum = jz ? {18'd0, hnz} : {32'd0, px_ ? hpx : hpy};
`endif
        assign dden = jz ? {8'd0, hzw} : {7'd0, bden};
        assign dbz = jz || dact && dcur == 2'd0 && dbusy;
        assign dbx = jx || dact && dcur == 2'd1 && dbusy;
        assign dby = jy || dact && dcur == 2'd2 && dbusy;
        assign dqz = dend && dcur == 2'd0 ? dq : hqz;
        assign dqx = dend && dcur == 2'd1 ? dq : hqx;
        assign dqy = dend && dcur == 2'd2 ? dq : hqy;
        always_ff @(posedge clk) begin
            if (dend) begin
                case (dcur)
                    2'd0: hqz <= dq;
                    2'd1: hqx <= dq;
                    default: hqy <= dq;
                endcase
                dact <= 1'b0;
            end
            if (dsx) begin jx <= 1'b1; hpx <= pr; end
            if (dsy) begin jy <= 1'b1; hpy <= pr; end
            if (ds) begin
                dact <= 1'b1; dcur <= sz ? 2'd0 : px_ ? 2'd1 : 2'd2;
                if (sz) jz <= 1'b0; else if (px_) jx <= 1'b0; else jy <= 1'b0;
            end
            if (dsz) begin jz <= 1'b1; hnz <= anz; hzw <= aw; end
            if (rst) begin jz <= 1'b0; jx <= 1'b0; jy <= 1'b0; dact <= 1'b0; end
        end
    end endgenerate
    function automatic [23:0] fzc(input [31:0] q, input zn);
        // The shift discards the quotient's upper bits. Fold the
        // sign correction into the bias before forming the clamp.
        logic [22:0] z;
        z = (q[22:0] ^ {23{zn}}) + (zn ? 23'h4000 : 23'h3FFF);
        return z[22] ? 24'd0 : (|z[21:15]) ? 24'hFFFFFF : {z[14:0], 9'd0};
    endfunction
    assign b_fin = b_on && (bwz || bc == 3'd4 && !dbx && !dby && !dbz) && !pfx && !pfy && !pfz;

    // Reused entries precede the first new entry. Their A reads finish
    // before B can take a new entry, so there is only one bound update.
    wire       reuse_bound = t2.v && !t2.nw && t2.k != 3'd0;
    wire [8:0] next_fx = bwz ? 9'd0 : 9'(dqx + {24'd0, vp0});
    wire [7:0] next_fy = bwz ? 8'd0 : 8'(dqy + {24'd0, vp3});
    wire [7:0] bound_y = b_fin ? next_fy : qa[7:0];
    wire [8:0] bound_x = b_fin ? next_fx : rfx;
    wire [3:0] bound_index = b_fin ? bi : t2.i;
    wire [23:0] bound_width = b_fin ? bw : rw;

    // ---------------- the write port: the lowest pending word
    always_comb begin
        cw = 1'b1; cwa = '0; cwd = '0;
        if (pw)       begin cwa = ga(gw, G_W);       cwd = {8'd0, aw}; end
        else if (pw1) begin cwa = ga(gw1, G_W1);     cwd = {fr[6:0], 25'd0}; end
`ifdef GXFU_GW2_MUT
        else if (pw2) begin cwa = ga(gw, G_W1 + 1);  cwd = {ts[11:0], fb, fg, fr[8:7]}; end   // (mutant: W's group)
`else
        else if (pw2) begin cwa = ga(gw1, G_W1 + 1); cwd = {ts[11:0], fb, fg, fr[8:7]}; end
`endif
        else if (pw3) begin cwa = ga(gw3, G_W1 + 2); cwd = {12'd0, tt, ts[15:12]}; end
        else if (pfx) begin cwa = ga(gb, G_FX);      cwd = {23'd0, ofx}; end
        else if (pfy) begin cwa = ga(gb, G_FY);      cwd = {24'd0, ofy}; end
        else if (pfz) begin cwa = ga(gb, G_FZ);      cwd = {8'd0, ofz}; end
        else if (pk)  begin cwa = A_KEY;             cwd = {15'd0, trt | tra, kb[20:13], kt[11:4]}; end
        else cw = 1'b0;
    end
    wire wt = cw && wfree;
    // the word a record word goes to: steps 3..6 write words 0..3, registered, so in the clock ow is high s is 4..7
    // (s steps by one through them; only step 7 and a refused step 3, which writes nothing, move it otherwise): no
    // register of its own (the engine reads owk only with ow)
`ifdef GXFU_OWK_MUT
    assign owk = s[1:0] ^ 2'd1;                                         // (mutant: the neighbouring word)
`else
    assign owk = s[1:0];
`endif
    assign hcap = BG && p1 && hdr && s == 3'd3 && ofree;
    assign bgb = BG && p1 && bgm;

    // ---------------- phase 1's words
    wire [5:0] bound_nibbles;
    genvar weight_index;
    generate for (weight_index = 0; weight_index < 6; weight_index++) begin : g_weight_nibble
        assign bound_nibbles[weight_index] = |bound_width[4 * weight_index +: 4];
    end endgenerate
    wire [15:0] finw =
        ({16{weight_nibbles[5]}}                           & rw[23:8])           |
        ({16{!weight_nibbles[5] && weight_nibbles[4]}}      & rw[19:4])           |
        ({16{!(|weight_nibbles[5:4]) && weight_nibbles[3]}} & rw[15:0])           |
        ({16{!(|weight_nibbles[5:3]) && weight_nibbles[2]}} & {rw[11:0], 4'd0})  |
        ({16{!(|weight_nibbles[5:2]) && weight_nibbles[1]}} & {rw[7:0], 8'd0})   |
        ({16{!(|weight_nibbles[5:1]) && weight_nibbles[0]}} & {rw[3:0], 12'd0});
    // stage A's one adder on qb: posX = qb + W at a new entry's word 0 (t2.k 0), |z| = (qb ^ s) + s with s = qb[31] at
    // its word 1 (t2.k 1), the conditional negation in the adder's operand (no mux after it); t2.k[0] tells the two
    // apart (the other words take neither)
`ifdef GXFU_ABS_MUT
    wire        a_zs  = t2.k[0];                                   // (mutant: z negated whatever its sign)
`else
    wire        a_zs  = t2.k[0] && qb[31];
`endif
    wire [31:0] a_qs  = (qb ^ {32{a_zs}}) + {8'd0, qa[23:0] & {24{!t2.k[0]}}} + {31'd0, a_zs};
    // phase 1's read data: the ports, or (BG, a background beat) the beat store
    logic [31:0] p1a, p1b;
    logic [39:0] bm_q;                   // BSM: the store's line
    // the beat's fields (BSM: from the store's line, which every non-header beat reads; else p1a / p1b)
    wire [23:0] bt_w   = BSM ? bm_q[39:16] : p1a[23:0];                               // step 2: W
    wire [8:0]  bt_fx  = BSM ? bm_q[8:0]   : p1b[8:0];                                // step 2: FX
    wire [7:0]  bt_fy  = BSM ? bm_q[7:0]   : p1a[7:0];                                // step 3: FY
    wire [23:0] bt_fz  = BSM ? bm_q[39:16] : p1b[23:0];                               // step 3: FZ
    wire [31:0] bt_wk  = BSM ? {bm_q[9:8], bm_q[15:10], bm_q[39:16]} : p1a;           // steps 4-6: W1..W3
    wire [23:0] zb = wbx ? {rw[23:8], rw[7:4] & {4{!weight_nibbles[5]}},
                            rw[3:0] & {4{!(|weight_nibbles[5:4])}}} : bt_fz;
    logic [8:0]  zhi;
    wire  [7:0]  ybot = kb[20:13], ytop = kt[11:4];
    wire         deg2 = deg || ybot >= 8'd193;
    wire  [31:0] h2   = {ytop[6:0], 4'd15 - kb[3:0], kt[3:0], lnx, texpal};
    wire  [31:0] h3   = {20'd0, deg2, wbx, facing, ybot, ytop[7]};

    // ---------------- BG: the beat store, a copy of the beat words (W, FX, FY, W1, W2, W3, FZ) of the slot groups in two
    // RAMs (FE M10K), written by every register-file write to them, read as the ports read: A (W, FY, W1..W3) at the
    // unit's ra, B (FX, FZ) beside it (below), a clock after the unit registers ra (as the RAM takes it), so the data
    // come in the clock qa and qb would
    localparam int BGG = BG8 ? 3 : 2;   // the background lists' group bits
    // BG8 (the split): the store holds the beat words of all 32 groups (SGB, 256 x 32 and 256 x 24: one M10K each, as
    // 64 deep), and every beat reads them there, a background phase 1's or not; the ports serve the header alone. In a
    // phase 1 that is not in the background the microcode waits at its jc FRUN (no writes; none in flight at go, which
    // needs can), the lighting unit writes only CURCOL and the front only its vertices' words 0-6, 8, 9 and its
    // TEXIMAGE_PARAM / PARAM words, and the unit's phase 0 writes are done: no beat word is written, so the store's
    // word is the register file's. (The store has every register-file write since the reset: RCLR clears the groups.)
    localparam int SGB = BG8 ? 5 : BGG;
    // BSM (BG8): the store in one M10K (gpu3d_ram_be40, 256 x 40, 10-bit byte enables) instead of A's and B's two: a
    // line holds what a read at A's index gives both RAMs. W's line (index 1) W in bits 39:16 and FX in 8:0, FY's line
    // (3) FZ in 39:16 and FY in 7:0, W1..W3's (4..6) the word as {9:8, 15:10, 39:16}; FX and FZ go to W's and FY's
    // lines (B's indices), so lines 2 and 7 are unused. Every write takes the same 40 bits, {wd[23:0], wd[29:24],
    // W1..W3 ? wd[31:30] : wd[9:8], wd[7:0]}, and the field's bytes: W, FZ 39:10; FX, FY 9:0; W1..W3 all four (FX
    // and FY are within 9 bits, W and FZ within 24: the range checks below). The read is the block's own register
    // at the unit's ra (sa2's input) and an unregistered output, so the data come in the clock the FE copies gave
    // them (taken at the rising edge, not the falling one); the beat's fields are wired from the word.
    logic        bs_we;
    logic [SGB+2:0] bs_wa, sa2;
    logic [31:0] bs_qa;
    logic [23:0] bs_qb;
    function automatic [SGB+2:0] bsi(input [10:0] a);             // a beat word's index: group, word 7 -> 1, 10..15 -> 2..7
        return {a[SGB+3:4], a[3] ? a[2:0] : 3'd1};
    endfunction
    generate if (BSM) begin : g_bsm
        assign bs_we = we && wa[10:9] == 2'b01 && (wa[8:4] >> SGB) == 5'd0 && (wa[3:0] == 4'(G_W) || wa[3:0] >= 4'(G_FX));
        assign bs_wa = bsi(wa);                                  // (the simulation's bs_sim; the RAM's index is bm_wa)
        always_ff @(posedge clk) sa2 <= bsi(ra);                 // (simulation and the checks only: the block registers bsi(ra))
        wire        w13   = wa[3:0] >= 4'(G_W1) && wa[3:0] <= 4'(G_W1 + 2);
        wire        bm_lo = wa[3:0] == 4'(G_FX) || wa[3:0] == 4'(G_FY) || w13;          // bits 9:0
`ifdef GXFU_BSM_MUT
        wire        bm_hi = wa[3:0] == 4'(G_W) || wa[3:0] == 4'(G_FZ) || w13 || wa[3:0] == 4'(G_FX);   // (mutant: FX's write over W's bits)
`else
        wire        bm_hi = wa[3:0] == 4'(G_W) || wa[3:0] == 4'(G_FZ) || w13;           // bits 39:10
`endif
        // the line: W's for FX, FY's for FZ, else the word's own (bsi)
        wire [SGB+2:0] bm_i = bsi(wa);
        wire [2:0]  bm_w  = wa[3:0] == 4'(G_FX) ? 3'd1 : wa[3:0] == 4'(G_FZ) ? 3'd3 : bm_i[2:0];
        wire [SGB+2:0] bm_wa = {wa[SGB+3:4], bm_w};
        wire [39:0] bm_wd = {wd[23:0], wd[29:24], w13 ? wd[31:30] : wd[9:8], wd[7:0]};
        gpu3d_ram_be40 #(.AW(SGB + 3)) u_bsm (.clk, .we(bs_we), .be({bm_hi, bm_hi, bm_hi, bm_lo}), .waddr(bm_wa),
                                             .wdata(bm_wd), .raddr(bsi(ra)), .rdata(bm_q));
        // (the beat's fields as A and B gave them, for the range checks; the datapath takes them from bm_q below)
        // (W's line at step 2: W alone, bits 9:8 there are FX's; FY's at step 3; W1..W3's whole word at 4-6)
        assign bs_qa = s == 3'd2 ? {8'd0, bm_q[39:16]} : s == 3'd3 ? {24'd0, bm_q[7:0]} : {bm_q[9:8], bm_q[15:10], bm_q[39:16]};
        assign bs_qb = s == 3'd2 ? {15'd0, bm_q[8:0]} : bm_q[39:16];
        assign p1a = hdr ? qa : bs_qa;
        assign p1b = hdr ? qb : {8'd0, bs_qb};
    end else if (BG) begin : g_bs
`ifdef GXFU_BSALL_MUT
        assign bs_we = we && wa[10:9] == 2'b01 && (wa[8:4] >> BGG) == 5'd0 && (wa[3:0] == 4'(G_W) || wa[3:0] >= 4'(G_FX));   // (mutant: groups 8-31 not stored)
`else
        assign bs_we = we && wa[10:9] == 2'b01 && (wa[8:4] >> SGB) == 5'd0 && (wa[3:0] == 4'(G_W) || wa[3:0] >= 4'(G_FX));
`endif
        assign bs_wa = bsi(wa);
        always_ff @(posedge clk) sa2 <= bsi(ra);
        // B (FX, FZ) keeps each word at the index of the A word a beat reads beside it (FX at W's, FZ at FY's: steps 0
        // and 6 read W and FX, 1 and 7 FY and FZ, of one group), so B is read at A's index and needs no register of
        // its own (rb's; B's data are taken only at steps 2 and 3)
`ifdef GXFU_BSB_MUT
        wire [10:0] wa_b = {wa[10:4], 4'(G_W)};                                  // (mutant: FZ at FX's index too)
`else
        wire [10:0] wa_b = {wa[10:4], wa[3:0] == 4'(G_FX) ? 4'(G_W) : 4'(G_FY)};
`endif
        wire        bs_we_b = bs_we && (wa[3:0] == 4'(G_FX) || wa[3:0] == 4'(G_FZ));
        gpu3d_lram #(.W(32), .AW(SGB + 3), .FE(1'b1)) u_bsa (.clk, .we(bs_we), .waddr(bs_wa), .wdata(wd), .raddr(sa2), .rdata(bs_qa));
        gpu3d_lram #(.W(24), .AW(SGB + 3), .FE(1'b1)) u_bsb (.clk, .we(bs_we_b), .waddr(bsi(wa_b)), .wdata(wd[23:0]), .raddr(sa2), .rdata(bs_qb));
        wire bs_rd = BG8 ? !hdr : bgm && !hdr;
        assign p1a = bs_rd ? bs_qa : qa;
        assign p1b = bs_rd ? {8'd0, bs_qb} : qb;
    end else begin : g_nobs
        assign bs_we = 1'b0; assign bs_wa = '0; assign sa2 = '0; assign bs_qa = '0; assign bs_qb = '0;
        assign p1a = qa; assign p1b = qb;
    end endgenerate
    generate if (!BSM) begin : g_nobsm
        assign bm_q = '0;
    end endgenerate

    always_ff @(posedge clk) begin
        // the bounds start a clock after phase 0's go (kclr): go comes from the control store's word (run), and no
        // bound updates in the clock after it (the first read's data are 3 clocks on; a check below), so an update
        // compares with the bounds as they are, not with a restart's values (no mux before the comparators); the
        // ROM -> kb path ends at kclr
        if (kclr) begin
            kt <= 12'hC00;
`ifndef GXFU_KCLR_MUT
            kb <= 21'd15;             // (mutant: kb not reset)
`endif
            weight_nibbles <= '0; deg <= 1'b0;
        end else if (reuse_bound || b_fin) begin
            if ({bound_y, bound_index} < kt) kt <= {bound_y, bound_index};
            if ({bound_y, bound_x, ~bound_index} > kb) kb <= {bound_y, bound_x, ~bound_index};
            weight_nibbles <= weight_nibbles | bound_nibbles;
            deg <= deg | (bound_nibbles == 6'd0);
        end
        kclr <= go && !gx && !rst;
        pend <= !rst && !go && !kill && (pend || run && !xarg && !p0 && !fin);
        // the read tags and addresses
        rd <= rd_n; ra <= ra_n; rb <= rb_n[9:0];
        t1.v <= a_iss; t1.nw <= anew; t1.k <= ak; t1.i <= ai;
`ifdef GXFU_T1G_MUT
        t2 <= {t1, ra[7:3]};                         // (mutant: the group one bit low)
`else
        t2 <= {t1, ra[8:4]};
`endif
        mo <= 1'b0; ow <= 1'b0; opush <= 1'b0;
        if (wt) begin
            if (pw) pw <= 1'b0; else if (pw1) pw1 <= 1'b0; else if (pw2) pw2 <= 1'b0; else if (pw3) pw3 <= 1'b0;
            else if (pfx) pfx <= 1'b0; else if (pfy) pfy <= 1'b0; else if (pfz) pfz <= 1'b0; else pk <= 1'b0;
        end
        // ---- starts
        if (run && fin && !p0 && (!p1 || BG && bgm)) fin <= 1'b0;   // the jc falls through
        if (go && !gx) begin
            p0 <= 1'b1; ai <= 4'd0; ak <= 3'd0; a_on <= ln != 4'd0;
        end
        if (go && gx) begin p1 <= 1'b1; r <= 4'd0; s <= 3'd0; end
        // BG: a list all in groups 0-3 goes to the background (phase 0 wrote their rows: a reused entry's group was a new
        // entry of the polygon before it); its list, LN and W-buffer bit taken
        if (BG && go && gx) begin
            logic ok_;
            ok_ = ln <= 4'd4;
`ifndef GXFU_BG_IDX_MUT
            for (int k = 0; k < 4; k++) if (4'(k) < ln && la[k][4:BGG] != '0) ok_ = 1'b0;
            // BG8 (the split): groups 4 and 5 in a reused strip polygon (CS 2) are COPYV's copies, which the next such
            // polygon's job rewrites before its phase 0: waited, as without BG8
            if (BG8) for (int k = 0; k < 4; k++) if (4'(k) < ln && cs == 2'd2 && la[k][4:1] == 4'b0010) ok_ = 1'b0;
`endif
            bgm <= ok_;                                          // (mutant above: clip-pool groups taken as slot groups)
            for (int k = 0; k < 4; k++) sla[k] <= BG8 ? la[k][2:0] : {1'b0, la[k][1:0]};
            sln <= ln[2:0]; swb <= wbuf;
        end
        // ---- stage A: the issue
        if (a_iss) begin
            if (anew && ak == 3'd0) a_hand <= 1'b1;
            if (a_last) begin
                ak <= 3'd0; ai <= ai + 4'd1;
                if (ai + 4'd1 == ln) a_on <= 1'b0;
            end else ak <= ak + 3'd1;
        end
        // ---- stage A: the data
        if (t2.v) begin
            if (!t2.nw) begin
`ifdef GXFU_AWRW_MUT
                if (t2.k == 3'd1) aw <= qa[23:0];                 // (mutant: a reused entry's W a word late)
                if (t2.k == 3'd0) ts[8:0] <= qb[8:0];
`elsif GXFU_TSFX_MUT
                if (t2.k == 3'd0) aw <= qa[23:0];
                if (t2.k == 3'd1) ts[8:0] <= qb[8:0];             // (mutant: a reused entry's FX a word late)
`else
                if (t2.k == 3'd0) begin aw <= qa[23:0]; ts[8:0] <= qb[8:0]; end
`endif
            end else case (t2.k)
                3'd0: begin
                    logic [23:0] w_;
                    logic        big;
                    w_ = qa[23:0];
                    big = w_ >= 24'h10000;
                    aw <= w_; awb <= big;
                    apx <= big ? a_qs >> 1 : a_qs;          // (posX: qb + W)
                    pw <= 1'b1; gw <= t2.g;
                end
                3'd1: begin
                    logic [31:0] py;
                    py = {8'd0, aw} - qa;
                    apy <= awb ? py >> 1 : py;
                    azn <= qb[31];
                    anz <= {a_qs, 14'd0};                     // (|z|)
                    a_rdy <= 1'b1; a_i <= t2.i;
                end
                3'd2: begin fr <= fcol(qa); fg <= fcol(qb); pw1 <= 1'b1; gw1 <= t2.g; end
                3'd3: begin fb <= fcol(qa); ts <= qb[15:0]; pw2 <= 1'b1; end
                default: begin tt <= qa[15:0]; pw3 <= 1'b1; gw3 <= t2.g; end
            endcase
        end
        // ---- stage B
        if (b_take) begin
            b_on <= 1'b1; bc <= 3'd0; a_rdy <= 1'b0; a_hand <= 1'b0;
            // the entry's group is gw's (W's word, its word 0): the next entry's word 0 waits for a_hand, which B's take clears
`ifdef GXFU_AG_MUT
            bw <= aw; bzn <= azn; bden <= aden; bi <= a_i; bgr <= gw1;      // (mutant: W1's group)
`else
            bw <= aw; bzn <= azn; bden <= aden; bi <= a_i; bgr <= gw;
`endif
`ifdef GXFU_BWZ_MUT
            bwz <= aw[23:12] == 12'd0;                  // (mutant: W below 4096 taken as 0)
`else
            bwz <= aw == 24'd0;
`endif
            mo <= 1'b1;                                 // posX * Viewport[4]: pr at bc 2
        end
        if (b_on) begin
            if (bc != 3'd4 && !b_take) bc <= bc + 3'd1;
            if (bc == 3'd0) mo <= 1'b1;                 // posY * Viewport[5]: bc 3
        end
        if (b_fin) begin
            ofx <= next_fx; ofy <= next_fy; ofz <= bwz ? 24'h7FFE00 : fzc(dqz, bzn);
            pfx <= 1'b1; pfy <= 1'b1; pfz <= bwz || !wbuf; gb <= bgr;
            b_on <= b_take;
        end
        // ---- phase 0's end: everything read and finished: the key is queued behind B's last words; the phase ends as
        // the key is written
        if (p0 && !a_on && !a_hand && !t1.v && !t2.v && !b_on && !pw && !pw1 && !pw2 && !pw3 && !kdone) begin
            pk <= 1'b1; kdone <= 1'b1;
        end
        if (pk && wt && !(pw || pw1 || pw2 || pw3 || pfx || pfy || pfz)) begin p0 <= 1'b0; fin <= 1'b1; kdone <= 1'b0; end
        // ---- phase 1
        if (p1) begin
            s <= s + 3'd1;
            case (s)
                3'd2: begin
                    if (!hdr) begin aw <= bt_w; ts[8:0] <= bt_fx; end
                    // BG: TEXP's read is the header's last on the ports (they serve it at step 3): the jc falls through
                    // at step 3 and the microcode reads from step 4. With no record held now, step 3 writes the
                    // header's first word (only a push makes po_valid, and this phase has made none), so no restart
                    // reads the ports again
                    if (BG && bgm && hdr && ofree) fin <= 1'b1;
                end
                3'd3: if (!ofree) s <= 3'd0;                 // the store holds the last record: again
                      else begin
                          ow <= 1'b1;
                          // BG: the store refused at step 2 and took at step 3 (it freed between them): release the
                          // microcode now (the jc falls through at step 4). Without this its jc FRUN waited on, and once
                          // the phase ended (fin stays 0 in the background mode) started a second phase 1 for the same
                          // polygon: the record twice (kh-plaza --poready 90)
`ifndef GXFU_BG_FIN_MUT
                          if (BG && bgm && hdr && !fin) fin <= 1'b1;
`endif
                          owd <= hdr ? qa : {zb[14:0], bt_fy, rfx};
                          zhi <= zb[23:15];
                      end
                3'd4: begin ow <= 1'b1; owd <= hdr ? qa : {7'd0, finw, zhi} | bt_wk; end
                3'd5: begin ow <= 1'b1; owd <= hdr ? h2 : bt_wk; end
                3'd6: begin ow <= 1'b1; owd <= hdr ? h3 : bt_wk; end
                3'd7: begin
                    opush <= 1'b1; optype <= !hdr;
                    if (more) begin r <= r + 4'd1; s <= 3'd2; end
                    else begin p1 <= 1'b0; fin <= !(BG && bgm); end
                end
                default: ;
            endcase
        end
`ifdef GXFU_KILL_MUT
        if (rst) begin                              // (mutant: a dropped phase 0 runs on)
`else
        if (rst || kill) begin
`endif
            p0 <= 1'b0; fin <= 1'b0; a_on <= 1'b0; a_hand <= 1'b0; a_rdy <= 1'b0; b_on <= 1'b0;
            pw <= 1'b0; pw1 <= 1'b0; pw2 <= 1'b0; pw3 <= 1'b0; pfx <= 1'b0; pfy <= 1'b0; pfz <= 1'b0; pk <= 1'b0;
            kdone <= 1'b0; t1.v <= 1'b0; t2.v <= 1'b0; mo <= 1'b0;
            if (!p1 || rst) rd <= 1'b0;
        end
        if (rst) begin p1 <= 1'b0; ow <= 1'b0; opush <= 1'b0; bgm <= 1'b0; end
    end
`ifndef SYNTHESIS
    // synthesis translate_off
    always_ff @(posedge clk) if (!rst) begin
        if (p0 && p1) $error("gpu3d_gxfu: overlapping finish phases");
        if (go && !gx && (ln > 4'd10 || !(cs == 2'd0 || cs == 2'd2)))
            $error("gpu3d_gxfu: phase 0 with LN %0d CS %0d", ln, cs);
        if (wt && wa[10:9] == 2'b01 && wa[3:0] == 4'(G_FX) && wd > 32'h1FF) $error("gpu3d_gxfu: FX word %08x", wd);
        if (wt && wa[10:9] == 2'b01 && wa[3:0] == 4'(G_FY) && wd > 32'hFF) $error("gpu3d_gxfu: FY word %08x", wd);
        if (we && wa[10:9] == 2'b01 && wa[3:0] == 4'(G_FZ) && wd > 32'hFFFFFF && wt) $error("gpu3d_gxfu: FZ word %08x", wd);
        if (we && (wa == A_FACING || wa == A_TRT || wa == A_TRA) && wd > 32'd1) $error("gpu3d_gxfu: flag word %08x at %03x", wd, wa);
        if (we && wa == A_TEXPAL && wd > 32'h1FFF) $error("gpu3d_gxfu: TEXPAL %08x", wd);
        // phase 1 reads FX, FY and FZ as their bit fields: the words a beat takes must be in range
        if (p1 && s == 3'd2 && !hdr && (p1b > 32'h1FF || p1a > 32'hFFFFFF)) $error("gpu3d_gxfu: beat W %08x FX %08x", p1a, p1b);
        if (p1 && s == 3'd3 && !hdr && ofree && (p1a > 32'hFF || !wbx && p1b > 32'hFFFFFF)) $error("gpu3d_gxfu: beat FY %08x FZ %08x", p1a, p1b);
        if (we && !wt && (p0 || p1 && !(BG && bgm)) && wa[10:9] == 2'b01 && (!BG8 || inlist(wa[8:4])))
            $error("gpu3d_gxfu: a group write %03x by the engine while the unit runs", wa);
        // BG: only phase 0 writes the beat words of groups 0-3 (the store is their copy); a background phase 1 reads
        // rows phase 0 wrote; the header's palette and facing do not change before it reads them
        // (BG8, the split: a write to a row the phase reads; others' rows change beside it: COPYV's 4-5, BOX_TEST's
        // 6-7 when the phase's list has none of them)
        if (BG && bs_we && p1 && bgm && (!BG8 || slist(wa[8:4])))
            $error("gpu3d_gxfu BG: a write %03x to a beat word while a background phase 1 reads the store", wa);
        if (BG && p1 && bgm && rd && !hdr) $error("gpu3d_gxfu BG: a background beat on the ports");
        if (BG && p1 && bgm && hdr && we && (wa == A_TEXPAL || wa == A_FACING))
            $error("gpu3d_gxfu BG: a write to %03x before the background header read it", wa);
        if (BG && go && gx) for (int k = 0; k < 4; k++)
            if (4'(k) < ln && la[k][4:BGG] == '0 && !bs_sim[la[k][2:0]]) $error("gpu3d_gxfu BG: group %0d's rows not written", la[k]);
        if (reuse_bound && b_fin) $error("gpu3d_gxfu: two bounds updates in one clock");
        if (p0 && we && wa == A_CS && wd[1:0] != cs)
            $error("gpu3d_gxfu: retained-entry count changed during finish");
        if (ZSH && !SHDIV && b_on && we && wa == A_FATTR && wd[1] != wbuf)
            $error("gpu3d_gxfu: W-buffer mode changed while holding a finish result");
        if (!SHDIV && !XY1 && (dsx || dsy) && (bden[0] || bden == '0))
            $error("gpu3d_gxfu: invalid X/Y divisor");
        if (dsx && dbx || dsy && dby || dsz && dbz) $error("gpu3d_gxfu: a division started on a busy divider");
        if ((go || kclr) && (t2.v || b_fin)) $error("gpu3d_gxfu: a bound update at phase 0's start");
        if (kclr && (pk || p1)) $error("gpu3d_gxfu: the bounds read as they restart");
    end
    logic [7:0] bs_sim = 8'd0;          // BG (simulation): groups whose rows phase 0 (BG8: or COPYV) wrote since the reset
    always_ff @(posedge clk) if (rst) bs_sim <= 8'd0; else if (BG && (wt || BG8) && bs_we && bs_wa[2:0] == 3'd3 && wa[8:BGG+4] == '0) bs_sim[wa[BGG+3:4]] <= 1'b1;   // (FY's word; BG8: COPYV's too)
    function automatic logic inlist(input [4:0] g);   // (BG8: the split's front writes the other set's groups meanwhile)
        inlist = 1'b0;
        for (int k = 0; k < 10; k++) if (4'(k) < ln && la[k] == g) inlist = 1'b1;
    endfunction
    function automatic logic slist(input [4:0] g);    // a group in the background phase 1's list (sla, sln)
        slist = 1'b0;
        for (int k = 0; k < 4; k++) if (3'(k) < sln && g == {2'd0, sla[k]}) slist = 1'b1;
    endfunction
    int fcnt = 0;
    always_ff @(posedge clk) begin
        fcnt <= busy ? fcnt + 1 : 0;
        if (fcnt == 2000) $display("gpu3d_gxfu: busy 2000 clocks: p0 %0d p1 %0d ai %0d ak %0d a_on %0d hand %0d rdy %0d b_on %0d bc %0d pend %b%b%b%b%b%b%b%b r %0d s %0d",
                                   p0, p1, ai, ak, a_on, a_hand, a_rdy, b_on, bc, pw, pw1, pw2, pw3, pfx, pfy, pfz, pk, r, s);
    end
    // synthesis translate_on
`endif
endmodule
