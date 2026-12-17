// NDS geometry engine datapath (docs/geometry-engine.md): a scalar
// microcoded engine that runs the GX entries the timing model
// (gpu3d_gxfront) has executed, bit-exact against melonDS's GPU3D.cpp.
// All command state (matrices, stacks, lights, vertices, clip lists,
// polygon state) lives in the register file; the logic is one ALU, one
// multiply-accumulate unit and the divider.
//
// Pipeline, one microinstruction per cycle:
//   I  issue    sequencer; register-file read addresses (base + index
//               register) for ports A and B; write address; index and loop
//               counter operations (control slice A)
//   O  operand  operand selection, ALU -> R, MAC operands, divider start
//               (control slice B)
//   M           R -> register file and outputs; 32x32 product
//   A           64-bit accumulator
// Latencies: tools/gxasm/isa.py (the assembler enforces them).
//
// Register file: 2048 x 32, two copies for two read ports. Layout:
// tools/gxasm/ucode.py.
module gpu3d_gxeng #(
    parameter int EAW = 9,             // gpu3d_gxfront's entry RAM address bits (e_addr, dp, mx)
    // Area/speed trades of the geometry engine, switchable back (docs/geometry-engine.md, "SMALL"):
    // 0: the first version, 1: the smaller one (cycle-equivalent unless a trade states otherwise)
    parameter bit SMALL = 1'b1,
    // The three DS clipper rules below are 0, melonDS's clipping, since the playability-first relax (docs/plan-next.md
    // section 18, 2026-11-27: hwref runs 15-21 only, no game evidence; ds-rules R213-R215 KNOWN DIFFERENCE). The
    // microcode keeps both paths (DSR conditions); 1 restores the DS's rule. DS-visible differences with 0: a clipped
    // strip polygon can share its last two vertices with the next one; a strip polygon reusing two vertices whose new
    // vertex is beyond the far plane is kept as a polygon of 2 vertices; a clipped vertex's red keeps the colour fill
    // (1 LSB in 6 bits at most).
    // 1: the DS's strip rule, no vertex sharing after a clipped polygon (hwref runs 15-19, R213); 0: melonDS's
    parameter bit DS_STRIPCLIP = 1'b0,
    // 1: the DS's far plane, a strip polygon reusing two vertices is rejected too (hwref rand3d, R214); 0: melonDS's,
    // which keeps the reused pair as a polygon of 2 vertices
    parameter bit DS_FARREJ = 1'b0,
    // 1: the DS's clipper interpolates red without the colour fill (hwref rules3d clip_col, R215); 0: melonDS's
    parameter bit DS_CLIPRED = 1'b0,
    // 1: the polygon sort in microcode with the sort tables here (so_*; ucode.py USORT, the control store
    // gpu3d_gxrom_us); 0: gpu3d_gxsort beside the engine (ks_*, sort_*)
    parameter bit USORT = 1'b0,
    // 1 (with USORT): the lighting unit gpu3d_gxlight computes NORMAL's colour beside the engine
    // (the control store gpu3d_gxrom_ul); while it works the engine dispatches only LU_SAFE commands
    parameter bit LUNIT = 1'b0,
    // 1: the vertex-finish unit gpu3d_gxvfin (with LUNIT): VPV's final colour, beat words and bounds beside the
    // engine (docs/geometry-engine.md, item D; the control store gpu3d_gxrom_uv)
    parameter int VFIN = 0,          // 2: VFIN-lite (gpu3d_gxvfin BOUNDS = 0; the control store gpu3d_gxrom_uw)
    parameter bit DIV_R4 = 1'b0,        // the divider takes two quotient bits per clock (gpu3d_gxdiv R4)
    parameter bit DIV_P2X = 1'b0,       // with DIV_R4: from one subtractor on clk_2x (gpu3d_gxdiv P2X)
    // 1 (with USORT, LUNIT and VFIN 1): the geometry redesign (docs/geometry-redesign.md): attribute latches, the
    // dispatcher's COLOR / TEXCOORD / vertex commands, the vector MAC, the polygon unit (PU below; the control store
    // gpu3d_gxrom_uf)
    parameter bit FF = 1'b0,
    parameter bit FF_VTX = 1'b0,       // FF: a vertex command is decoded into CurVertex's latch in the DISP clock and goes straight to
    // FU_SHDIV (PAR 3): the finish unit's three divisions per vertex (FZ, FX, FY) one after another on this
    // engine's divider, which the microcode leaves idle while it waits at jc FRUN, instead of on three of its own
    parameter bit FU_SHDIV = 1'b0,
    parameter bit FU_ZSH = 1'b0,
    parameter bit FU_XY1 = 1'b0,       // (FU_ZSH) the finish unit's X and Y on one own divider (gpu3d_gxfu XY1)
    // FU_A4 (PAR 3 with a4): the finish unit's two products a vertex on a4's three DSP blocks (the scalar MAC, idle while
    // the microcode waits at jc FRUN) instead of a 32x9 multiplier of its own (-2 DSP); same clocks
    parameter bit FU_A4 = 1'b1,       // (PAR 3, not FU_SHDIV) the finish unit's X and Y on two own dividers, its Z on this engine's divider
    parameter bit FF_TC1 = 1'b0,       // FF: a TEXCOORD in texture mode 1 is taken in the DISP clock (as mode 0) and its
                                       // texture-matrix product runs on lanes 0-1 (rows 4, 5, 6 and 8 = T12) in four steps
                                       // while the dispatcher holds; TexCoords' latch takes the result 7 clocks after
                                       // the pop, as the microcode's handler wrote it (docs/gx-speed-study.md C2)       // FF: a vertex command is decoded into CurVertex's latch in the DISP clock and goes straight to
                                       // the transform (SV1 with PU, else SUBV), without its microcode handler (docs/gx-speed-study.md C1)
    // VC_M10K (SMALL): the outcode unit's x, y, z (u_vc, 2 MLAB LABs in #886) in an M10K read two clocks
    // ahead (the stepper's position two clocks on, from the word in M) into its output register; 0: MLAB
    parameter bit VC_M10K = 1'b1,
    // STK_M10K (SMALL): the return stack (u_stk, 1 MLAB LAB in #886) in an M10K read at the top the next
    // clock has (ssp after this clock's CALL or RET); 0: MLAB
    parameter bit STK_M10K = 1'b1,
    // VOC_M10K: the outcode table u_voc (1 MLAB LAB in #886) in an M10K: the same registered read at xr1
    // (old data on a same-address write, which the MLAB left undefined); 0: MLAB
    parameter bit VOC_M10K = 1'b1,
    // GX_PAR (docs/geometry-engine-par.md "Step order"; with FF): the number of GX_PAR steps, cumulative; N runs the
    // control store gpu3d_gxrom_up<N>. 0: today's engine. 1 VREF: a strip's reused pair are references to the slot
    // groups that hold them instead of copies (the PU's list words for them are SLOT 4 and 5 as COMMIT writes them).
    // 2 TEST: POS_TEST on the vector MAC, POS/VEC_TEST results shadowed for gpu3d_geom (tst_res).
    // 3 FU: the polygon finish unit gpu3d_gxfu (VPORT to the vertex beats; replaces gpu3d_gxvfin)
    parameter bit RF_PUMP = 1'b0,     // one copy with the related 2x clock's intervening write
    // RF_W2 (RF_PUMP with SPLIT; engine31 gap section 5): the front's vertex words (its write queue, fgo) on a second
    // register-file write, port A pumped as port B is (gpu3d_gxrf W2): the front no longer waits for the microcode's or
    // the lighting unit's write slot, and the finish unit not for the front's. Its TEXIMAGE_PARAM words and PARAM
    // collects stay on the first (they can meet the microcode's temporaries). The two writes never meet one word: the
    // microcode writes a slot group's words in a stop (the front drained) or in a job whose groups the front cannot be
    // given, and nothing but the register file reads the vertex words as they are written
    parameter bit RF_W2 = 1'b0,
    // FU_BG (PAR 3, engine31 step 1, docs/plan-next.md §27): the finish unit's phase 1 (header and beats) in the
    // background for a polygon whose list is in the slot groups (gpu3d_gxfu BG); the microcode goes on after the
    // header's reads. Records keep the index of their phase 1 (COMMIT moves NP meanwhile), and the swap waits for it
    parameter bit FU_BG = 1'b0,
    // MS (PAR 3, docs/gx-speed-study.md §9): the clip-matrix rebuild on the vector MAC. Lane r keeps the position matrix's
    // row r in rows 8-11 (snooped from the register-file writes; FF_TC1's T12 moves to row 13) and takes the writes to
    // FF_A_S12 + r into row 12 (Pos[r][3] << 16, which CLIPL writes first when the translation row is beyond 16 bits);
    // while the projection fits (PFIT: its rows 0-2 within 16 bits, its translation row as hi << 16 + lo with both
    // halves within 16 bits, and the position matrix's column 3 within 16 bits unless the translation row is) CLIPUPD
    // runs CLIPL, 20 lane steps with MB the projection's word (control store gpu3d_gxrom_up3m); else MROWS as before
    parameter bit MS = 1'b0,
    // SPLIT (PAR 3 with PU, C1, C2, LUNIT; engine31 step 2, docs/plan-next.md §27): a hardwired vertex front beside the
    // microcode. The front pops COLOR, TEXCOORD (modes 0, 1), NORMAL (the lighting unit), the vertex commands of separate
    // polygons, END and NOP itself; it transforms a vertex on the lanes (lane 0' its own), writes its group through a
    // write queue in free write slots, and hands completed polygons to the microcode as tokens, in order with
    // TEXIMAGE_PARAM and PLTT_BASE (tokens too). Its groups alternate between two sets of four (0-3, 4-7), a set reused
    // once the microcode's job for its polygon has ended. Everything else (matrices, lights, tests, BEGIN, strips, a
    // vertex needing CLIPUPD or texture mode 3, ...) stops the front; the microcode pops it once the front and the
    // token queue are drained. The microcode's DISP takes tokens first: a polygon goes to SUBP with X1..X3 from it
    parameter bit SPLIT = 1'b0,
    // PU_CM (SPLIT with MS; engine31 gap roadmap step 2, the commit in the polygon unit): COMMIT is one instruction (out
    // NPNV with xsh 1, control store gpu3d_gxrom_up3mc) and the polygon unit counts the polygon and its vertices
    // (NumPolygons, NumVertices: np_r, nv_r) and chooses the next strip polygon's reused pair (LSREUSE, SLOT 4/5: lr,
    // r45) from its snoops of LA, LN, CS and POOL, at the instruction's stage O; the overflow tests and the swap read NP
    // and NV + LN from it. 0: COMMIT in microcode (gpu3d_gxrom_up3m). SPLIT 0 and MS 0 ignore it
    parameter bit PU_CM = 1'b1,
    parameter int PAR = 0
) (
    input  logic         clk,
    input  logic         clk_2x,        // DIV_P2X: 2 x clk, rising with it
    input  logic         rst,
    // entries
    output logic [EAW-1:0] e_addr,
    input  logic [39:0]  e_data,
    input  logic [EAW-1:0] mx,
    input  logic         e_avail,       // gpu3d_gxfront: an entry the model executed is ready (dp != mx, or SPILL's)
    output logic         e_pop,         // the engine pops an entry this clock (gpu3d_gxfront SPILL counts it)
    input  logic         e_more,        // gpu3d_gxfront: entries the model executed are not all popped (idle needs none)
    output logic [EAW-1:0] dp,
    input  logic [23:0]  zerodot,
    input  logic         swap_go,       // VBlank with a flush pending
    output logic         swap_ack,
    // polygon outcomes to the timing model
    output logic         oc_valid,
    output logic         oc_rej,
    output logic         oc_quad,
    // GXSTAT, RAM counts, DISP3DCNT overflow
    output logic         boxres,
    output logic         test_done,     // a test command's results are in
    output logic [11:0]  npoly,
    output logic [12:0]  nvert,
    output logic         ovf_set,
    // register-file-backed reads (clip/vector matrix, test results)
    input  logic         mrd_req,
    input  logic [4:0]   mrd_sel,
    output logic         mrd_ack,
    output logic [31:0]  mrd_data,      // R: the result in the clock mrd_cap is high (gpu3d_geom captures it)
    output logic         mrd_cap,
    input  logic [2:0]   tst_ra,        // GX_PAR TEST: the POS_TEST / VEC_TEST result word (POSTEST + tst_ra) to read
    output logic [31:0]  tst_q,         //   as written (combinational: an MLAB)
    // polygon records: header beat then vertex beats (gpu3d_raster ps_* format)
    output logic         po_valid,
    input  logic         po_ready,
    input  logic         s_draw,        // the polygon store draws a frame from its on-chip lists: a swap's sort output waits
    output logic         po_type,       // 0 header, 1 vertex
    output logic [127:0] po_data,
    output logic [10:0]  po_index,
    output logic         po_wv,         // the output word po_wk (0..3 of po_data) is written with po_wd
    output logic [1:0]   po_wk,
    output logic [31:0]  po_wd,
    // sort keys and start
    output logic         ks_we,
    output logic [10:0]  ks_idx,
    output logic [16:0]  ks_key,        // {translucent, ybot, ytop}
    output logic         sort_go,
    output logic         sort_manual,
    output logic [11:0]  sort_n,
    input  logic         sort_busy,
    // USORT: the sorted order, as gpu3d_gxsort's
    output logic         so_we,
    output logic [10:0]  so_pos,
    output logic [10:0]  so_idx,
    output logic         so_done,
    // test bench
    output logic [10:0]  dbg_upc,
    output logic         idle           // waiting for an entry, nothing in flight
);
    import gpu3d_gxu_pkg::*;

    // ------------------------------------------------------------------
    // control store
    // ------------------------------------------------------------------
    logic [10:0]     upc, upc_n;
    logic [A_W-1:0]  ua;
    logic [B_W-1:0]  ub;
    // slice B is read one cycle early and registered: the operand stage gets
    // its fields from flip-flops (the same cycle as reading it at upc); SMALL:
    // that register is the M10K's output register (gpu3d_gxrom B2)
    logic [B_W-1:0]  ub_q, ub_p;
    // slice B stores its immediate, with its mode applied, as an index (B_IMI) into the image's table of
    // distinct 32-bit operands (tools/gxasm emit, which checks every word): the control store reads the
    // table, an M10K ROM, at ub_n's index, so t_imm is ub's operand (the mode mux and a register gone)
    logic [B_IMI_W-1:0] imi_n;
    logic [IMX_W-1:0]   t_imm;
    // DICT (FF, SMALL, STK_M10K; docs/space-gxdict.md): the control store as an index ROM plus dictionaries
    // (gpu3d_gxrom_ufd: index 4 + dictionaries 8 + 1 M10K for A 14 + B 7; the fields grouped by how they vary together,
    // not by slice: docs/geom-area-2.md; DX_W must be the image's, tools/gxasm checks it). dx_n, the indices of the word at upc_n, is selected
    // as upc_n is (below): dx_s is the index ROM's (read at upc_n: the indices of the word at upc + 1),
    // dx_t the A word's target's, dx_k the return stack's, dx_h DISP handler e_hidx's, k_* the fixed entry
    // points'; a hold (the DISP stays) reads nothing: dre 0 keeps the dictionaries' current word, so no copy of its
    // indices is kept. The dictionaries are read at the old ROM's clock: ua, ub_q, ub_p and t_imm are
    // gpu3d_gxrom_uf's at every clock
    localparam bit DICT = FF && SMALL && STK_M10K;
    localparam bit PAR_ON = FF && PAR != 0;
    localparam bit VREF = PAR_ON && PAR >= 1;
    localparam bit PTEST = PAR_ON && PAR >= 2;
    localparam bit VFU = PAR_ON && PAR >= 3;
    localparam bit FUA4 = VFU && FU_A4 && SMALL && FF && LUNIT;   // (a4's condition, below)
    localparam bit MSX = VFU && PAR == 3 && MS;                    // MS: its control store and lanes (PAR 3 only)
    // D5 (docs/geom-area-2.md): MS's image gpu3d_gxrom_up3md in three dictionaries (12 M10K where two took 14, 26 index
    // bits); the other images keep two. tools/gxasm checks each image's width against its line here
    localparam int DXW_UP3M = 26;
    localparam int DXW_UP3MC = 25;      // (PU_CM's image, the same groups)
    localparam int DXW_DEF = 18;
    localparam bit CMX = PU_CM && MSX && SPLIT && FF && LUNIT && RF_PUMP && RF_W2;      // PU_CM: the commit in the polygon unit (the split only)
    localparam int DX_W = CMX ? DXW_UP3MC : MSX ? DXW_UP3M : DXW_DEF;
    wire [DX_W-1:0] dx_n;
    wire dre;                           // the dictionaries read at dx_n (0: a hold, they keep the current word)
    logic [DX_W-1:0] dx_s, dx_t, dx_k, dx_h, k_reset, k_dparam, k_subv, k_sv1, k_subp, k_subpc, k_subpr;
    logic stp_jf;                       // SPLIT: a polygon token's DISP (it enters the job at SUBPC, pushing SUBP + 1)
    logic [5:0] h_in;                   // the handler index the dictionaries look up (SPLIT: a state token's, while one waits)
    generate if (DICT && PAR_ON) begin : g_romdp
        // the GX_PAR images, one per step count (ucode.py PAR_MAX)
        if (PAR == 1) begin : g_p1
            gpu3d_gxrom_up1d #(.B2(SMALL)) u_rom (.clk, .s_addr(upc_n), .s_dx(dx_s), .dx(dx_n), .dre, .a_q(ua), .a_tdx(dx_t),
                                                  .b_q(ub_q), .b_p(ub_p), .t_idx(imi_n), .t_imm(t_imm),
                                                  .h(e_data[37:32]), .h_dx(dx_h), .k_reset, .k_dparam, .k_subv, .k_sv1, .k_subp(), .k_subpc(), .k_subpr());
        end else if (PAR == 2) begin : g_p2
            gpu3d_gxrom_up2d #(.B2(SMALL)) u_rom (.clk, .s_addr(upc_n), .s_dx(dx_s), .dx(dx_n), .dre, .a_q(ua), .a_tdx(dx_t),
                                                  .b_q(ub_q), .b_p(ub_p), .t_idx(imi_n), .t_imm(t_imm),
                                                  .h(e_data[37:32]), .h_dx(dx_h), .k_reset, .k_dparam, .k_subv, .k_sv1, .k_subp(), .k_subpc(), .k_subpr());
        end else if (CMX) begin : g_p3mc
            gpu3d_gxrom_up3mcd #(.B2(SMALL)) u_rom (.clk(clk), .s_addr(upc_n), .s_dx(dx_s), .dx(dx_n), .dre, .a_q(ua), .a_tdx(dx_t),
                                                    .b_q(ub_q), .b_p(ub_p), .t_idx(imi_n), .t_imm(t_imm),
                                                    .h(h_in), .h_dx(dx_h), .k_reset(k_reset), .k_dparam(k_dparam), .k_subv(k_subv), .k_sv1(k_sv1),
                                                    .k_subp(k_subp), .k_subpc(k_subpc), .k_subpr(k_subpr));
`ifndef SYNTHESIS
            // synthesis translate_off
            // D5: the old control store (the plain up3m ROM) beside the three dictionaries: every output equal at
            // every clock after the first reset (as g_romd's check)
            logic [A_W-1:0] o_ua; logic [B_W-1:0] o_ubq, o_ubp; logic [IMX_W-1:0] o_timm; logic o_seen = 1'b0;
            gpu3d_gxrom_up3mc #(.B2(SMALL)) u_old (.clk(clk), .a_addr(upc_n), .a_q(o_ua), .b_addr(upc_n), .b_q(o_ubq), .b_p(o_ubp),
                                                  .t_idx(imi_n), .t_imm(o_timm));
            always_ff @(posedge clk) begin
                if (rst) o_seen <= 1'b1;
                if (o_seen && (ua != o_ua || ub_q != o_ubq || ub_p != o_ubp || t_imm != o_timm))
                    $error("gpu3d_gxeng DICT: upc %03x: ua %018x/%018x ub_q %09x/%09x ub_p %09x/%09x t_imm %08x/%08x",
                           upc, ua, o_ua, ub_q, o_ubq, ub_p, o_ubp, t_imm, o_timm);
            end
            // synthesis translate_on
`endif
        end else if (MSX) begin : g_p3m
            gpu3d_gxrom_up3md #(.B2(SMALL)) u_rom (.clk(clk), .s_addr(upc_n), .s_dx(dx_s), .dx(dx_n), .dre, .a_q(ua), .a_tdx(dx_t),
                                                   .b_q(ub_q), .b_p(ub_p), .t_idx(imi_n), .t_imm(t_imm),
                                                   .h(h_in), .h_dx(dx_h), .k_reset(k_reset), .k_dparam(k_dparam), .k_subv(k_subv), .k_sv1(k_sv1),
                                                   .k_subp(k_subp), .k_subpc(k_subpc), .k_subpr(k_subpr));
`ifndef SYNTHESIS
            // synthesis translate_off
            // D5: the old control store (the plain up3m ROM) beside the three dictionaries: every output equal at
            // every clock after the first reset (as g_romd's check)
            logic [A_W-1:0] o_ua; logic [B_W-1:0] o_ubq, o_ubp; logic [IMX_W-1:0] o_timm; logic o_seen = 1'b0;
            gpu3d_gxrom_up3m #(.B2(SMALL)) u_old (.clk(clk), .a_addr(upc_n), .a_q(o_ua), .b_addr(upc_n), .b_q(o_ubq), .b_p(o_ubp),
                                                  .t_idx(imi_n), .t_imm(o_timm));
            always_ff @(posedge clk) begin
                if (rst) o_seen <= 1'b1;
                if (o_seen && (ua != o_ua || ub_q != o_ubq || ub_p != o_ubp || t_imm != o_timm))
                    $error("gpu3d_gxeng DICT: upc %03x: ua %018x/%018x ub_q %09x/%09x ub_p %09x/%09x t_imm %08x/%08x",
                           upc, ua, o_ua, ub_q, o_ubq, ub_p, o_ubp, t_imm, o_timm);
            end
            // synthesis translate_on
`endif
        end else begin : g_p3
            gpu3d_gxrom_up3d #(.B2(SMALL)) u_rom (.clk(clk), .s_addr(upc_n), .s_dx(dx_s), .dx(dx_n), .dre, .a_q(ua), .a_tdx(dx_t),
                                                  .b_q(ub_q), .b_p(ub_p), .t_idx(imi_n), .t_imm(t_imm),
                                                  .h(h_in), .h_dx(dx_h), .k_reset(k_reset), .k_dparam(k_dparam), .k_subv(k_subv), .k_sv1(k_sv1),
                                                  .k_subp(k_subp), .k_subpc(k_subpc), .k_subpr(k_subpr));
        end
    end else if (DICT) begin : g_romd
        gpu3d_gxrom_ufd #(.B2(SMALL)) u_rom (.clk, .s_addr(upc_n), .s_dx(dx_s), .dx(dx_n), .dre, .a_q(ua), .a_tdx(dx_t),
                                             .b_q(ub_q), .b_p(ub_p), .t_idx(imi_n), .t_imm(t_imm),
                                             .h(e_data[37:32]), .h_dx(dx_h), .k_reset, .k_dparam, .k_subv, .k_sv1, .k_subp(), .k_subpc(), .k_subpr());
`ifndef SYNTHESIS
        // synthesis translate_off
        // the old control store beside it: every output equal at every clock after the first reset
        logic [A_W-1:0] o_ua; logic [B_W-1:0] o_ubq, o_ubp; logic [IMX_W-1:0] o_timm; logic o_seen = 1'b0;
        gpu3d_gxrom_uf #(.B2(SMALL)) u_old (.clk, .a_addr(upc_n), .a_q(o_ua), .b_addr(upc_n), .b_q(o_ubq), .b_p(o_ubp),
                                            .t_idx(imi_n), .t_imm(o_timm));
        always_ff @(posedge clk) begin
            if (rst) o_seen <= 1'b1;
            if (o_seen && (ua != o_ua || ub_q != o_ubq || ub_p != o_ubp || t_imm != o_timm))
                $error("gpu3d_gxeng DICT: upc %03x: ua %018x/%018x ub_q %09x/%09x ub_p %09x/%09x t_imm %08x/%08x",
                       upc, ua, o_ua, ub_q, o_ubq, ub_p, o_ubp, t_imm, o_timm);
        end
        // synthesis translate_on
`endif
    end else if (PAR_ON && PAR == 1) begin : g_romp1
        gpu3d_gxrom_up1 #(.B2(SMALL)) u_rom (.clk, .a_addr(upc_n), .a_q(ua), .b_addr(upc_n), .b_q(ub_q), .b_p(ub_p), .t_idx(imi_n), .t_imm(t_imm));
    end else if (PAR_ON && PAR == 2) begin : g_romp2
        gpu3d_gxrom_up2 #(.B2(SMALL)) u_rom (.clk, .a_addr(upc_n), .a_q(ua), .b_addr(upc_n), .b_q(ub_q), .b_p(ub_p), .t_idx(imi_n), .t_imm(t_imm));
    end else if (PAR_ON && CMX) begin : g_romp3mc
        gpu3d_gxrom_up3mc #(.B2(SMALL)) u_rom (.clk, .a_addr(upc_n), .a_q(ua), .b_addr(upc_n), .b_q(ub_q), .b_p(ub_p), .t_idx(imi_n), .t_imm(t_imm));
    end else if (PAR_ON && MSX) begin : g_romp3m
        gpu3d_gxrom_up3m #(.B2(SMALL)) u_rom (.clk, .a_addr(upc_n), .a_q(ua), .b_addr(upc_n), .b_q(ub_q), .b_p(ub_p), .t_idx(imi_n), .t_imm(t_imm));
    end else if (PAR_ON) begin : g_romp3
        gpu3d_gxrom_up3 #(.B2(SMALL)) u_rom (.clk, .a_addr(upc_n), .a_q(ua), .b_addr(upc_n), .b_q(ub_q), .b_p(ub_p), .t_idx(imi_n), .t_imm(t_imm));
    end else if (FF) begin : g_romf
        gpu3d_gxrom_uf #(.B2(SMALL)) u_rom (.clk, .a_addr(upc_n), .a_q(ua), .b_addr(upc_n), .b_q(ub_q), .b_p(ub_p), .t_idx(imi_n), .t_imm(t_imm));
    end else if (VFIN == 2) begin : g_romw
        gpu3d_gxrom_uw #(.B2(SMALL)) u_rom (.clk, .a_addr(upc_n), .a_q(ua), .b_addr(upc_n), .b_q(ub_q), .b_p(ub_p), .t_idx(imi_n), .t_imm(t_imm));
    end else if (VFIN != 0) begin : g_romv
        gpu3d_gxrom_uv #(.B2(SMALL)) u_rom (.clk, .a_addr(upc_n), .a_q(ua), .b_addr(upc_n), .b_q(ub_q), .b_p(ub_p), .t_idx(imi_n), .t_imm(t_imm));
    end else if (LUNIT) begin : g_roml
        gpu3d_gxrom_ul #(.B2(SMALL)) u_rom (.clk, .a_addr(upc_n), .a_q(ua), .b_addr(upc_n), .b_q(ub_q), .b_p(ub_p), .t_idx(imi_n), .t_imm(t_imm));
    end else if (USORT) begin : g_romu
        gpu3d_gxrom_us #(.B2(SMALL)) u_rom (.clk, .a_addr(upc_n), .a_q(ua), .b_addr(upc_n), .b_q(ub_q), .b_p(ub_p), .t_idx(imi_n), .t_imm(t_imm));
    end else begin : g_rom
        gpu3d_gxrom #(.B2(SMALL)) u_rom (.clk, .a_addr(upc_n), .a_q(ua), .b_addr(upc_n), .b_q(ub_q), .b_p(ub_p), .t_idx(imi_n), .t_imm(t_imm));
    end endgenerate
    generate if (!DICT) begin : g_nodict
        assign {dx_s, dx_t, dx_h, k_reset, k_dparam, k_subv, k_sv1} = '0;
    end endgenerate
    // ub_n: the word ub takes at the next clock (the operand-stage decodes below are registered from it)
    wire [B_W-1:0] ub_n = SMALL ? ub_p : ub_q;
    assign imi_n = B_IMI_W'((ub_n >> B_IMI_LO) & ((B_W'(1) << B_IMI_W) - 1));
    generate if (SMALL) begin : g_ub
        assign ub = ub_q;
    end else begin : g_ubr
        always_ff @(posedge clk) ub <= ub_q;
    end endgenerate
    assign dbg_upc = upc;

    function automatic [31:0] fa(input [A_W-1:0] w, input int lo, input int wd);
        fa = 32'((w >> lo) & ((64'd1 << wd) - 1));
    endfunction
    function automatic [31:0] fb(input [B_W-1:0] w, input int lo, input int wd);
        fb = 32'((w >> lo) & ((64'd1 << wd) - 1));
    endfunction

    wire [2:0]  a_nx   = fa(ua, A_NX_LO, A_NX_W);
    wire [10:0] a_tgt  = fa(ua, A_TGT_LO, A_TGT_W);
    wire [4:0]  a_cond = fa(ua, A_COND_LO, A_COND_W);
    wire [10:0] a_ra   = fa(ua, A_RA_LO, A_RA_W);
    wire [1:0]  a_rax  = fa(ua, A_RAX_LO, A_RAX_W);
    wire [10:0] a_rb   = fa(ua, A_RB_LO, A_RB_W);
    wire [1:0]  a_rbx  = fa(ua, A_RBX_LO, A_RBX_W);
    wire [10:0] a_wa   = fa(ua, A_WA_LO, A_WA_W);
    wire [1:0]  a_wx   = fa(ua, A_WX_LO, A_WX_W);
    wire        a_we   = fa(ua, A_WE_LO, A_WE_W);
    wire [2:0]  a_xop  = fa(ua, A_XOP_LO, A_XOP_W);
    wire [7:0]  a_xarg = fa(ua, A_XARG_LO, A_XARG_W);

    wire [3:0]  b_xs   = fb(ub, B_XS_LO, B_XS_W);
    wire [1:0]  b_ys   = fb(ub, B_YS_LO, B_YS_W);
    wire [4:0]  b_aop  = fb(ub, B_AOP_LO, B_AOP_W);
    wire        b_fl   = fb(ub, B_FL_LO, B_FL_W);
    wire        b_ma   = fb(ub, B_MA_LO, B_MA_W);
    wire [1:0]  b_mb   = fb(ub, B_MB_LO, B_MB_W);
    wire [2:0]  b_acc  = fb(ub, B_ACC_LO, B_ACC_W);
    wire [2:0]  b_xsh  = fb(ub, B_XSH_LO, B_XSH_W);
    wire [3:0]  b_out  = fb(ub, B_OUT_LO, B_OUT_W);
    // the divider's operation and quotient width as one code (isa.DV): 0 none, 1..4 D64 with 10/16/32/64
    // quotient bits, 5..7 D32 with 10/16/32
    wire [2:0]  b_dv   = fb(ub, B_DV_LO, B_DV_W);
    wire [1:0]  b_div  = b_dv == 3'd0 ? 2'(DIV_NONE) : b_dv >= 3'd5 ? 2'(DIV_D32) : 2'(DIV_D64);
    wire [1:0]  b_dqb  = b_dv >= 3'd5 ? 2'(b_dv - 3'd5) : 2'(b_dv - 3'd1);

    // Operand-stage decodes, registered from ub_n beside ub (so always the decode of ub): the X and Y
    // operand selects and the ALU operation one-hot, so ub's fields reach the ALU and R without a
    // decode (#491/#492: ROM b_q -> R, fzb). A sim check below holds od == odec(ub).
    // RO_LG: the logic unit, one LUT a bit: bit {x, y} of the truth table lgt (AND, OR, XOR, BIC, and PASSX with
    // the unused codes as x)
    localparam int RO_SUM = 0, RO_LG = 1, RO_SH = 2, RO_SX16 = 3, RO_SX11 = 4, RO_MAX = 5, RO_MIN = 6,
                   RO_SLT = 7, RO_MABS = 8, RO_K4 = 9;
    typedef struct packed {
        logic [15:0] xs;               // one-hot XS (ZERO and the unused codes: none)
        logic [2:0]  ys;               // one-hot YS (ZERO: none)
        logic        sub, rsub, shl, sar, fsh;
        logic        fls;              // fl_sort (below)
        logic [9:0]  ro;               // one-hot result select (RO_*)
        logic [3:0]  lgt;              // RO_LG's truth table, indexed {x, y}
        // the xsh-named sources of X, folded with their XS one-hot (#2276 1asR -0.460 ns: ROM b_q's xsh ->
        // the accx / at_q / vx_q selects -> xo -> the shifter -> R; registered here, X is one AND-OR level):
        // xa: ACCX's acc[31:0], acc[40:9], acc[43:12], acc[63:32] (xsh 0, bits 0-2: ORed, as accx was), and
        // (CLIPF, xsh 7) acc[62:31] with the clip interpolation's toward-zero carry (plan-next §21 option C);
        // xt (FF): ATR's at_c[0..2], at_t[0], at_t[1], pu_q; xv (FF): VXR's vx_l, acc[39:24] sign-extended, acc[43:12]
        logic [4:0]  xa;
        logic [5:0]  xt;
        logic [2:0]  xv;
    } odec_t;
    function automatic odec_t odec(input [B_W-1:0] w);
        logic [3:0] xs;
        logic [1:0] ys;
        logic [4:0] op;
        logic [2:0] xh;
        xs = fb(w, B_XS_LO, B_XS_W);
        ys = fb(w, B_YS_LO, B_YS_W);
        op = fb(w, B_AOP_LO, B_AOP_W);
        odec = '0;
        for (int k = 0; k < 16; k++) odec.xs[k] = xs == 4'(k) && k != XS_ZERO;
        for (int k = 0; k < 3; k++) odec.ys[k] = ys == 2'(k);
        odec.sub  = op != 5'(AOP_ADD);
        odec.rsub = op == 5'(AOP_RSUB);
        odec.shl  = op == 5'(AOP_SHL);
        odec.sar  = op == 5'(AOP_SAR);
        odec.fsh  = !CMX && op == 5'(AOP_FSH);           // (CMX: no FSH, MABS or K4 in up3mc; ucode.py CULLBIG)
        odec.fls  = USORT && (xs == 4'(XS_SBL) || xs == 4'(XS_SCT) || xs == 4'(XS_SNX) || xs == 4'(XS_SYB));
        xh = fb(w, B_XSH_LO, B_XSH_W);
        odec.xa = {5{xs == 4'(XS_ACCX)}} & {xh == 3'd7, xh[2] && xh != 3'd7, xh[1] && xh != 3'd7, xh[0] && xh != 3'd7, xh == 3'd0};
        if (FF) begin
            odec.xt = {6{xs == 4'(XS_ATR)}} & {PU && xh == 3'd7, xh == 3'd4 || xh == 3'd5 || xh == 3'd6 || (!PU && xh == 3'd7),
                                               xh == 3'd3, xh == 3'd2, xh == 3'd1, xh == 3'd0};
            odec.xv = {3{xs == 4'(XS_VXR)}} & {xh[1:0] == 2'd0 && !xh[2], xh[1:0] == 2'd0 && xh[2], xh[1:0] != 2'd0};
            // VXR's acc[43:12] (xv[2]) is ACCX's xa[2] source: folded into xa[2] here, in the registered decode, so xo has one
            // acc[43:12] term and od.xv[2] no fan-out (RC15f #2785 / #2757: od.xv[2] -> xo -> adder -> R, -0.088 ns)
`ifndef GXENG_XV_MUT
            odec.xa[2] = odec.xa[2] | odec.xv[2];
`endif
            odec.xv[2] = 1'b0;
        end
        case (op)
            5'(AOP_ADD), 5'(AOP_SUB), 5'(AOP_RSUB): odec.ro[RO_SUM] = 1'b1;
            5'(AOP_AND):  begin odec.ro[RO_LG] = 1'b1; odec.lgt = 4'b1000; end
            5'(AOP_OR):   begin odec.ro[RO_LG] = 1'b1; odec.lgt = 4'b1110; end
            5'(AOP_XOR):  begin odec.ro[RO_LG] = 1'b1; odec.lgt = 4'b0110; end
            5'(AOP_BIC):  begin odec.ro[RO_LG] = 1'b1; odec.lgt = 4'b0100; end
            5'(AOP_SHL), 5'(AOP_SHR), 5'(AOP_SAR), 5'(AOP_FSH): odec.ro[RO_SH] = 1'b1;
            5'(AOP_SX16): odec.ro[RO_SX16] = 1'b1;
            5'(AOP_SX11): odec.ro[RO_SX11] = !CMX;
            5'(AOP_MAX):  odec.ro[RO_MAX] = !CMX;
            5'(AOP_MIN):  odec.ro[RO_MIN] = !CMX;
            5'(AOP_SLT):  odec.ro[RO_SLT] = 1'b1;
            5'(AOP_MABS): odec.ro[RO_MABS] = !CMX;
            5'(AOP_K4):   odec.ro[RO_K4] = !CMX;
            default:      begin odec.ro[RO_LG] = 1'b1; odec.lgt = 4'b1100; end
        endcase
    endfunction
    odec_t od;
    always_ff @(posedge clk) od <= odec(ub_n);

    // ------------------------------------------------------------------
    // state
    // ------------------------------------------------------------------
    logic [31:0] P;                    // param of the last popped entry
    logic [4:0]  pi;                   // ExecParamCount (parameters collected): below 32 (it grows only while pi + 1 < hnp <= 32)
    logic [10:0] xr1, xr2, xr3;        // index registers
    logic [5:0]  lc;
    logic [10:0] stk [8];
    logic [2:0]  ssp;
    logic        dirty;                // the clip matrix needs updating
    logic [EAW-1:0] dp_r;
    logic [31:0] R;                    // ALU result
    logic        fz, fn, fc, flt;      // ALU flags
    // Z is not registered from the ALU: fl_p marks R as the result of the last flag-setting
    // instruction, and Z is then R == 0 (fz_h holds it after) (#491/#492: ROM b_q -> fzb)
    logic        fl_p, fz_h;
    assign fz = fl_p ? R == 32'd0 : fz_h;
    logic signed [63:0] acc;
    logic        a63, az, nfit;        // accumulator flags (registered)
    logic        div_busy;
    logic [31:0] div_q;
    logic [11:0] np_r;
    logic [12:0] nv_r;
    logic        box_r;
    logic [10:0] wa_o, wa_m;           // write address in O, M
    logic        we_o, we_m;
    logic [3:0]  out_m;
    logic [2:0]  sm_m;                 // USORT: the sort-table operation (xsh with out = KEY) in M
    logic [31:0] qa, qb;               // register-file read data (O)
    logic [31:0] at_q;                 // FF: the attribute latch named by xsh (O)
    logic [1:0]  at_m;                 // FF: TEXM's latch (the dispatcher's texture-mode test)
    logic [31:0] vx_q;                 // FF: the vector MAC lane named by xsh (O)
    logic [31:0] x_c0, x_c1, x_c2, x_t0, x_t1, x_vl;   // FF: at_q's and vx_q's sources for xo's folded selects (od.xt, od.xv)
    logic [15:0] at_v [3];             // FF: CurVertex's latch (x, y, z)
    logic [2:0]  v_row;                // FF: the vector MAC's row of the instruction in O
    logic        v_opo;                // FF: a vector MAC step in O
    logic [31:0] vm0_q;                // FF: lane 0's row (the scalar MAC is lane 0)
    // SPLIT (below, g_sp)
    localparam bit SP = SPLIT && FF && LUNIT && FF_VTX && FF_TC1 && SMALL && VFU;
    logic        fpop;                  // the front pops the head entry
    logic        sp_bar;                // the head stops the front, which is drained, and no token waits: the microcode pops it
    logic        q_ne;                  // a token waits for the microcode
    logic        q_rdy;                 // ... and the head token may go (a polygon token once its vertex is in)
    logic        tk_poly;               // the token at the head is a polygon
    logic [5:0]  tk_hidx;               // a state token's handler
    logic [31:0] tk_par;                // its parameter
    logic [11:0] tk_grp;                // a polygon token's groups (3 bits each, list entries 0..3)
    logic        tk_nc;                 // ... and its strip parity (NumConsecutivePolygons' once it stepped)
    logic        sp_drained;            // the front has nothing in flight (no vertex, write, TEXCOORD sequence, lighting)
    logic        f_w;                   // the front writes the register file this clock
    logic [10:0] f_wa;
    logic [31:0] f_wd;
    logic        f_vp, f_vp_o;          // that write is a position word (the outcode unit takes it); the same a clock ahead
    logic        f_p2;                  // RF_W2: that write is a vertex word, on the second write
    logic [1:0]  f_vp_oa;               //   and its word a clock ahead
    logic        f_lo, f_lm;            // a front lane step in O, in M
    logic [3:0]  f_row;                 // its row
    logic [15:0] f_mb;                  // its MB operand
    logic        f_ldm;                 // in M: a load (VLD)
    logic [3:0]  f_enm;                 // in M: the lanes it steps (0' .. 3)
    logic        lu_fin;                // the lighting unit's CURCOL writes are due
    logic [31:0] Pf;                    // SPLIT: the entry the dispatcher (front or microcode) popped last; P stays the microcode's
    logic [1:0]  f_rl;                  // the lane the front reads this clock
    logic        f_rd;                  // ... it reads one (the transform's hc 7..10)
    logic [43:0] f_rsum;                // its sum (lane 0': the front's own)
    logic [2:0]  hs_row;                // the front transform's row (its lane step)
    logic        pu_strip;              // the primitive is a strip (the microcode transforms its vertices)
    logic        pu_set_ok;             // a vertex may go to the front's current set (a polygon is open in it, or it is free)
    logic [11:0] pu_tok;                // the groups of the polygon the front's vertex completes
    logic        pu_tnc;                // ... and its strip parity
    logic [2:0]  pu_fg;                 // the group of the front's next vertex
    // FF_TC1: the mode-1 TEXCOORD sequence: tx_k 1-4 the lane steps (in O), 7 the capture; pops wait for 1-6
    logic [2:0]  tx_k;
    wire         tx_on   = FF && FF_TC1 && tx_k != 3'd0 && tx_k <= 3'd4;
    wire         tx_hold = FF && FF_TC1 && tx_k != 3'd0 && tx_k != 3'd7;
    wire [31:0]  tx_mb   = tx_k == 3'd1 ? 32'(signed'(SP ? Pf[15:0] : P[15:0])) : tx_k == 3'd2 ? 32'(signed'(SP ? Pf[31:16] : P[31:16])) : 32'd1;
    logic [15:0] tx_t0f;               // SPLIT: lane 0''s bits 12..27 (the TEXCOORD sequence's s)
    logic [15:0] tx_t1;                // lane 1's bits 12..27 (lane 0's are acc's)
    logic [15:0] pfit;                 // MS: each projection word within 16 bits (sign-extended), from its register-file writes
    logic [3:0]  phfit;                // MS: the translation row's words (12-15) as hi << 16 + lo, both within 16 bits
    logic [3:0]  pcfit;                // MS: the position matrix's column 3 (words 3, 7, 11, 15) within 16 bits
    logic [1:0]  ms_sp;                // MS: this lane step is CLIPL's row 11 (MB the word's lo) / row 12 (its hi)
    logic        ffw_m, fft_m, ffv_m;  // FF: the dispatcher's latch write in M (TEXCOORD, vertex; else COLOR)
    logic [31:0] ffd_m;
    logic [15:0] ffv_d [3];
    logic [31:0] s_bl, s_ct, s_nx, s_yb;   // USORT: sort-table read data as XS operands (below)
    wire         fl_sort = od.fls;
    // (by od's registered one-hots, ub's xs decoded, not by compares of ub's field: ub's xs bits have no other use)
    wire         s_sign  = od.xs[XS_SBL] ? s_bl[31] : od.xs[XS_SNX] ? s_nx[31] : od.xs[XS_SYB] ? s_yb[31] : s_ct[31];

    assign dp = dp_r;
    assign npoly = np_r;
    assign nvert = nv_r;
    assign boxres = box_r;
    wire ev_q = e_avail;
    logic lu_busy;                     // LUNIT: the lighting unit is busy
    logic vf_busy;                     // VFIN: the vertex-finish unit is busy
    // PU (FF with LUNIT): the polygon unit (below, g_pu)
    localparam bit PU = FF && LUNIT;
    logic        pu_done;               // the vertex at PSTEP completes a polygon
    logic        pu_triv;               // PTRIV: the polygon is wholly outside one plane (clipstart 0)
    logic [10:0] pu_cur;                // the group of the vertex the next vertex command transforms
    logic [10:0] pu_x1, pu_x2, pu_x3;   // a completed polygon's slots 0..2 (its groups), for X1..X3
    logic [31:0] pu_q;                  // the unit's register named by the immediate (XS = ATR, xsh 7)
    logic        cm_o;                  // PU_CM: the commit instruction is in stage O (np_r, nv_r step; lr, r45 below)
    logic [3:0]  cm_inc;                // ... the polygon's vertices for NumVertices
    // VFU (GX_PAR FU): the finish unit (below, g_fu): its jc condition, read ports, write requests, MAC operands and
    // polygon record words
    logic        fu_cond, fu_rd, fu_cw, fu_w, fu_mo, fu_ow, fu_push, fu_pt;
    logic        fu_bgb, fu_hcap;       // FU_BG: phase 1 in the background; its header's first word (the index taken)
    logic [10:0] fu_ra, fu_cwa;
    logic [9:0]  fu_rb;
    logic [31:0] fu_cwd, fu_ma, fu_owd;
    logic [8:0]  fu_mb;
    logic [31:0] a4_fpr;               // FUA4: the low word of a4's product, the finish unit's pr
    logic        a4_fq;                // FUA4: a4's blocks hold a finish-unit product (a4_fpr is it)
    logic [1:0]  fu_owk;
    logic        fu_ds;
    logic [19:0] fu_lla;                // the finish unit's list words (PU_CM's commit reads them)
    logic [3:0]  fu_lln;
    logic [1:0]  fu_lcs;
    logic [1:0]  fu_dqb;
    logic [63:0] fu_dnum;
    logic [31:0] fu_dden;

    // ------------------------------------------------------------------
    // I: sequencer
    // ------------------------------------------------------------------
    logic cond;
    // VFU: the up3 control store tests no C (fc has no reader: not built) and C_BIT only bits 0-7, 12, 13 and 31 of R
    // (r_bit: those bits by the argument's low bits; the sim checks below hold the image to it)
`ifdef GXENG_ROMT_MUT
    wire r_bit = a_xarg[4] ? R[31] : a_xarg[3] ? R[{3'b110, a_xarg[0]} + 4'd1] : R[{2'b00, a_xarg[2:0]}];   // (mutant: 13, 14)
`else
    wire r_bit = a_xarg[4] ? R[31] : a_xarg[3] ? R[{3'b110, a_xarg[0]}] : R[{2'b00, a_xarg[2:0]}];
`endif
    always_comb begin
        case (a_cond)
            C_Z:        cond = fz;
            C_N:        cond = fn;
            C_C:        cond = !VFU && fc;
            C_LT:       cond = flt;
            C_BIT:      cond = VFU ? r_bit : R[a_xarg[4:0]];
            C_A63:      cond = a63;
            C_AZ:       cond = az;
            C_NFIT:     cond = nfit;
            C_DBUSY:    cond = div_busy;
            C_OBUSY:    cond = !VFU && po_valid && !po_ready;   // (VFU: up3 never waits on it; the unit writes the records)
            // a matrix or test read is served at NOENT only with no entry waiting: NOENT is also where a waiting
            // entry's hold sends the engine (FF's CurVertex hazard, LUNIT's busy unit), and a read served there
            // overtakes the commands before it (GXSTAT, the DS timing model, already reads idle): NSMB and HG
            // read the clip matrix mid-sequence after polling GXSTAT bit 27. !e_more, not !ev_q: with SPILL, ev_q (e_avail)
            // is 0 while executed entries still wait in the gather or SDRAM ring or were written < 2 clocks ago
            C_MREQ:     cond = mrd_req && !mrd_ack && !e_more && !(SP && (!sp_drained || q_ne));   // (SPLIT: all executed)
            C_SWAPGO:   cond = swap_go && !(VFU && FU_BG && fu_bgb);   // (FU_BG: the last records out first)
            C_SORTBUSY: cond = sort_busy;
            C_DIRTY:    cond = dirty;
`ifndef GXENG_DSR_MUT
            C_DSR:      cond = a_xarg[1] ? DS_CLIPRED : a_xarg[0] ? DS_FARREJ : DS_STRIPCLIP;   // the DS rule named by the bit argument
`else
            C_DSR:      cond = a_xarg[1] ? DS_CLIPRED : a_xarg[0] ? DS_FARREJ : 1'b1;           // (mutant: the DS's strip rule on)
`endif
            C_LBUSY:    cond = lu_busy;
            C_SDRAW:    cond = s_draw;
            C_PSTEP:    cond = PU && pu_done;
            C_PTRIV:    cond = PU && pu_triv;
            C_TEX3:     cond = at_m == 2'd3;
            C_VBUSY, C_VARM: cond = vf_busy;
            C_FRUN:     cond = VFU && fu_cond;
            C_PFIT:     cond = !MSX || (&pfit[11:0] && &phfit && (&pfit[15:12] || &pcfit));   // (MS 0: as default)
`ifdef GXENG_S12_MUT
            C_PTF:      cond = 1'b1;                                                // (mutant: row 12 never written first)
`else
            C_PTF:      cond = !MSX || &pfit[15:12];
`endif
            default:    cond = 1'b1;
        endcase
    end

    // DISP pops the head entry. A parameter of a multi-parameter command goes
    // to PARAM + pi through this instruction's own write slot (R = P); only
    // the entry that completes the command (ExecParamCount >= CmdNumParams)
    // reaches its handler, with all its parameters in place.
    // the entry's command byte is gx_ecode (gpu3d_gxu_pkg): {multi-parameter, 0, handler entry}, so no
    // command decode lies between the entry RAM and the control-store address (#519)
    wire [5:0] e_hidx  = e_data[37:32];
    wire [5:0] hnp     = gx_np(e_hidx);
    wire       mp      = e_data[39];
    // (pi + 1 >= hnp as pi >= hnp - 1, the decrement in the handler's table: pi stays below 32, as hnp <= 32, so no
    // register of pi + 1)
    wire [5:0] hnpm    = hnp == 6'd0 ? 6'd0 : hnp - 6'd1;
`ifdef GXENG_PI_MUT
    wire       mp_last = {1'b0, pi} >= hnp;                                                     // (mutant: one parameter late)
`elsif GXENG_PI5_MUT
    wire       mp_last = {1'b0, pi[3:0]} >= hnpm;                                               // (mutant: pi's bit 4 lost)
`else
    wire       mp_last = {1'b0, pi} >= hnpm;
`endif
    // LUNIT: an entry waits while the lighting unit works, unless its command cannot change what it reads
    // FF: a vertex command waits while a register-file write to CurVertex is in flight (POS_TEST): the
    // dispatcher decodes it against CurVertex's latch
    wire ff_isv = e_hidx == FF_HV16 || e_hidx == FF_HV10 || e_hidx == FF_HVXY || e_hidx == FF_HVXZ ||
                  e_hidx == FF_HVYZ || e_hidx == FF_HVDF;
    // the write tests of M are O's a clock on (we_m, wa_m are we_o, wa_o registered): registered from O's tests
    // (ff_cvb_m, ff_tm_m below), not computed again from wa_m
    wire ff_cvb_o = we_o && wa_o >= FF_A_CURV && wa_o < FF_A_CURV + 11'd3;
    logic ff_cvb_m, ff_tm_m;
    wire ff_cvb = ff_cvb_o || ff_cvb_m;
    // LUNIT early start: a NORMAL the lighting unit already took (lu_pre) dispatches while it works
    // (a speculative one once confirmed, the clock after the check: the check's compare stays off this path);
    // lu_pk_q: e_data is the peeked entry, not the head
    logic lu_pre, lu_pk_q;
    wire ev_o = ev_q && !(LUNIT && lu_busy && !LU_SAFE[e_hidx] && !lu_pre) && !(FF && ff_isv && ff_cvb) &&
              !(LUNIT && lu_pk_q) && !tx_hold;
    // SPLIT: the microcode pops only an entry the front stopped at, once everything before it is done
    wire ev = SP ? ev_q && sp_bar && !(FF && ff_isv && ff_cvb) : ev_o;
    localparam logic [10:0] DPARAM = 11'd38;   // a plain DISP (ucode.py)
    localparam logic [10:0] RESET  = 11'd40;   // ucode.py
    localparam logic [10:0] PARAM  = 11'h080;  // collected parameters (ucode.py)
    // SMALL: the return stack in an MLAB, read combinationally as the registers were
    wire [10:0] stk_top;
    // ssp's next value: the register takes it too (no +1 / -1 of its own)
`ifdef GXENG_NXT_MUT
    wire [2:0] ssp_n = rst ? 3'd0 : ssp + 3'(a_nx == NX_CALL);                                  // (mutant: RET does not pop)
`else
    wire [2:0] ssp_n = rst ? 3'd0 : ssp + 3'(a_nx == NX_CALL || stp_jf) - 3'(a_nx == NX_RET);
`endif
    generate if (SMALL && STK_M10K) begin : g_stkm
        // a CALL writes ssp and a RET pops in the same clock as the MLAB's read; ssp only moves by them,
        // so the top a RET reads is the entry below ssp as this clock leaves it. A RET right after its
        // CALL would read the entry being written (no_rw_check: the simulation returns garbage)
        // DICT: with the return address's dictionary indices (dx_s: the index ROM's, of upc + 1)
        localparam int KW = DICT ? 11 + DX_W : 11;
        wire [KW-1:0] stk_rd;
        gpu3d_ram #(.W(KW), .AW(3), .STYLE("M10K, no_rw_check")) u_stk (.clk, .we(!rst && (a_nx == NX_CALL || stp_jf)), .waddr(ssp),
                                            .wdata(stp_jf ? KW'({k_subpr, PU_A_SUBP + 11'd1}) : KW'({dx_s, upc + 11'd1})),
                                            .raddr(ssp_n - 3'd1), .rdata(stk_rd));
        assign stk_top = stk_rd[10:0];
        if (DICT) begin : g_stkd
            assign dx_k = stk_rd[KW-1:11];
        end else begin : g_stkn
            assign dx_k = '0;
        end
`ifndef SYNTHESIS
        // synthesis translate_off
        logic [10:0] stk_s;
        gpu3d_lram #(.W(11), .AW(3)) s_stk (.clk, .we(!rst && (a_nx == NX_CALL || stp_jf)), .waddr(ssp),
                                            .wdata(stp_jf ? PU_A_SUBP + 11'd1 : upc + 11'd1), .raddr(ssp - 3'd1), .rdata(stk_s));
        always_ff @(posedge clk)
            if (!rst && a_nx == NX_RET && stk_top != stk_s)
                $error("gpu3d_gxeng STK_M10K: RET at ssp %0d: M10K %03x, MLAB %03x", ssp, stk_top, stk_s);
        // synthesis translate_on
`endif
    end else if (SMALL) begin : g_stk
        assign dx_k = '0;
        gpu3d_lram #(.W(11), .AW(3)) u_stk (.clk, .we(!rst && (a_nx == NX_CALL || stp_jf)), .waddr(ssp),
                                            .wdata(stp_jf ? PU_A_SUBP + 11'd1 : upc + 11'd1), .raddr(ssp - 3'd1), .rdata(stk_top));
    end else begin : g_stkr
        assign dx_k = '0;
        assign stk_top = stk[ssp - 3'd1];
    end endgenerate
    wire pop     = a_nx == NX_DISP && ev;
    wire popu    = pop || (SP && fpop);   // either dispatcher pops the head (SPLIT: the front, or the microcode at a stop)
    assign e_pop = popu;
    // SPLIT: the microcode's DISP takes a waiting token (tokens come before the entry the front stopped at)
    wire tk      = SP && a_nx == NX_DISP && q_rdy;
    // SPLIT: a TEXIMAGE_PARAM token is taken by the front's write path (TEXPARAM's five words, below), not dispatched
    wire tk_hw   = tk && !tk_poly && tk_hidx == 6'd24;
    wire tkd     = tk && !tk_hw;
    // FF: COLOR, and TEXCOORD in texture mode 0, go to the attribute latches in the DISP clock; the DISP stays
    // (no handler). TEXCOORD waits for its handler while a TEXM write is still in flight
    wire ff_tm_o = we_o && wa_o == FF_A_TEXM;
    wire ff_tm_busy = !SP && (ff_tm_o || ff_tm_m);   // (SPLIT: TEXM's latch is the front's, decoded from the entries)
    always_ff @(posedge clk) begin
        ff_cvb_m <= !rst && ff_cvb_o;
`ifdef GXENG_DEC_MUT
        ff_tm_m <= !rst && we_o && wa_o == FF_A_TEXM + 11'd1;                                       // (mutant: the next word)
`else
        ff_tm_m <= !rst && ff_tm_o;
`endif
    end
    wire ff_col = FF && popu && !mp && e_hidx == FF_HCOLOR;
    wire ff_tex0 = FF && popu && !mp && e_hidx == FF_HTEXC && at_m == 2'd0 && !ff_tm_busy;
    // FF_TC1: mode 1 too, when the DISP word itself issues no MAC step (the sequence takes the MAC next)
    wire ff_tx1 = FF && FF_TC1 && popu && !mp && e_hidx == FF_HTEXC && at_m == 2'd1 && !ff_tm_busy && (SP || b_acc == 3'(ACC_NONE));
    wire ff_tex = ff_tex0 || ff_tx1;
    always_ff @(posedge clk)
        if (rst || !(FF && FF_TC1)) tx_k <= 3'd0;
        else if (ff_tx1) tx_k <= 3'd1;
        else if (tx_k != 3'd0) tx_k <= tx_k == 3'd7 ? 3'd0 : tx_k + 3'd1;
`ifndef SYNTHESIS
    // synthesis translate_off
    always_ff @(posedge clk)
        if (!rst && tx_on && !SP && b_acc != 3'(ACC_NONE)) $error("gpu3d_gxeng FF_TC1: a MAC step at upc %03x during the TEXCOORD sequence", upc);
    // synthesis translate_on
`endif
    // FF: a NORMAL outside texture mode 2 only starts the lighting unit: the DISP stays (no handler)
    wire ff_nrm = FF && popu && !mp && e_hidx == LU_HNORMAL && at_m != 2'd2 && !ff_tm_busy;
    // FF: a vertex command (VTX_16 at its second parameter) is decoded into CurVertex's latch and goes
    // straight to SubmitVertex (SUBV)
    wire ff_vtx = FF && FF_VTX && popu && ff_isv && (!mp || mp_last);
    wire ff_hw  = ff_col || ff_tex || ff_vtx;
    // PU: a vertex command goes straight to the transform (SV1) with X1 set to its slot group, unless it must
    // wait for the lighting unit or the clip matrix, or a TEXM write is in flight (the transform tests TEXM's
    // latch): then to SUBV
    // A vertex the DISP of the instruction that sets dirty takes (DIRTYD: dirty(1) with its DISP, ending a matrix command in
    // modes 0-2) sees it set: it goes through SUBV's CLIPUPD, as on the DS (the clip matrix is updated before the vertex),
    // not the fast path with the clip matrix from before the command (engine31 step 2's identity, packgaps1-3)
`ifdef GXENG_DIRTYNOW_MUT
    wire dirty_now = 1'b0;                                                                      // (mutant: the old fast path)
`else
    wire dirty_now = a_xop == X_DIRTY && a_xarg[0] && !(LUNIT && a_xarg[1]);
`endif
    wire pu_fast = !lu_busy && !dirty && !dirty_now && !ff_tm_busy;
    wire pu_step = PU && a_nx == NX_JC && a_cond == C_PSTEP;
    wire collect = popu && mp;
    // (SPLIT: the microcode pops only a stop, never a COLOR, a TEXCOORD the hardware takes or a NORMAL the lighting
    // unit takes: those are the front's, so its DISP never holds)
`ifdef GXENG_SP_HOLD_MUT
    wire d_hold = SP ? ff_col || ff_tex || ff_nrm || mp : ff_col || ff_tex || ff_nrm;   // (mutant: a stop's parameter held)
`else
    wire d_hold = !SP && (ff_col || ff_tex || ff_nrm);
`endif
    always_comb begin
        case (a_nx)
            NX_JMP:  upc_n = a_tgt;
            NX_JC:   upc_n = cond ? a_tgt : upc + 11'd1;
            NX_JNC:  upc_n = cond ? upc + 11'd1 : a_tgt;
            NX_CALL: upc_n = a_tgt;
            NX_RET:  upc_n = stk_top;
`ifdef GXENG_SP_TQ_MUT
            NX_DISP: upc_n = tkd ? (tk_hidx != 6'd0 ? {5'd0, tk_hidx} : PU_A_SUBPC) :          // (mutant: a polygon token by its handler 0)
`else
            NX_DISP: upc_n = tkd ? (tk_poly ? PU_A_SUBPC : {5'd0, tk_hidx}) :
`endif
                             !ev ? a_tgt : ff_vtx ? (PU && pu_fast ? PU_A_SV1 : FF_A_SUBV) : d_hold ? upc :
                             (mp && !mp_last) ? DPARAM : {5'd0, e_hidx};
            NX_DJNZ: upc_n = (lc != 6'd1) ? a_tgt : upc + 11'd1;
            default: upc_n = upc + 11'd1;
        endcase
        if (rst) upc_n = RESET;
    end
    // DICT: the dictionary indices of the word at upc_n, selected as upc_n is (the same legs, one-hot AND-OR:
    // cond reaches each bit through s_t or s_s, one LUT each, then the bit's AND-OR)
    wire d_jc = a_nx == NX_JC, d_jnc = a_nx == NX_JNC, d_dj = a_nx == NX_DJNZ, d_ds = a_nx == NX_DISP;
    wire d_dj1 = lc == 6'd1;
    wire d_par = mp && !mp_last;
    wire s_t = a_nx == NX_JMP || a_nx == NX_CALL || (d_jc && cond) || (d_jnc && !cond) || (d_dj && !d_dj1) || (d_ds && !ev && !tkd);
    wire s_tp = tk && tk_poly, s_th = tkd && !tk_poly;   // SPLIT: a polygon token (SUBPC, as SUBP's call), a state token (its handler)
    assign stp_jf = s_tp;
    assign h_in = (SP && q_ne) ? tk_hidx : e_data[37:32];
    wire s_s = a_nx == NX_NEXT || (d_jc && !cond) || (d_jnc && cond) || (d_dj && d_dj1);
    wire s_k = a_nx == NX_RET;
    wire s_v = d_ds && ev && ff_vtx;
    wire s_q = d_ds && ev && !ff_vtx && d_hold;
    wire s_p = d_ds && ev && !ff_vtx && !d_hold && d_par;
    wire s_h = d_ds && ev && !ff_vtx && !d_hold && !d_par;
`ifndef SYNTHESIS
    // synthesis translate_off
    always_ff @(posedge clk) if (!rst && SP && d_ds && ev && (ff_col || ff_tex || ff_nrm))
        $error("gpu3d_gxeng SPLIT: the microcode popped a COLOR, TEXCOORD or NORMAL the hardware takes (hidx %0d)", e_hidx);
    // synthesis translate_on
`endif
    // (a hold, s_q, reads nothing: dre 0, and dx_n is free then)
    assign dx_n = rst ? k_reset : ({DX_W{s_t}} & dx_t) | ({DX_W{s_s}} & dx_s) | ({DX_W{s_k}} & dx_k) |
                  ({DX_W{s_h || s_th}} & dx_h) | ({DX_W{s_p}} & k_dparam) | ({DX_W{s_v}} & (PU && pu_fast ? k_sv1 : k_subv)) |
                  ({DX_W{s_tp}} & k_subpc);
`ifdef GXENG_DRE_MUT
    assign dre = 1'b1;                                                                           // (mutant: no hold)
`else
    assign dre = rst || !s_q;
`endif
    logic lu_peek;                      // LUNIT: read the entry after the head (below)
    assign e_addr = dp_r + ((popu || lu_peek) ? 9'd1 : 9'd0);

    // register-file addresses: base + index register
    function automatic [10:0] xv(input [1:0] k);
        case (k)
            2'd1: xv = xr1;
            2'd2: xv = xr2;
            2'd3: xv = xr3;
            default: xv = 11'd0;
        endcase
    endfunction
    // VFU: the finish unit's registered addresses while it runs (the microcode waits at jc FRUN)
    // (its address is the adder's base operand while it reads, the index term 0: no select after the adder)
    wire        u_rd = VFU && fu_rd;
`ifdef GXENG_URD_MUT
    wire [10:0] rf_ra = (u_rd ? fu_ra : a_ra) + xv(a_rax);                                         // (mutant: index kept)
`else
    wire [10:0] rf_ra = (u_rd ? fu_ra : a_ra) + (xv(a_rax) & {11{!u_rd}});
`endif
    wire [10:0] rf_rb = (u_rd ? {1'b0, fu_rb} : a_rb) + (xv(a_rbx) & {11{!u_rd}});
    wire [10:0] i_wa  = (collect && pop) ? PARAM + {6'd0, pi} : a_wa + xv(a_wx);   // (SPLIT: the front collects no word)
    wire        i_we  = (collect && pop) || a_we;
    // SETX: R; SETXI: the port-A address field; ADDX: the register plus a
    // signed 6-bit step; MOVX: another index register
    wire [10:0] x_new = (a_xop == X_SETX)  ? R[10:0] :
                        (a_xop == X_SETXI) ? a_ra :
                        (a_xop == X_ADDX || VFU) ? xv(a_xarg[1:0]) + {{5{a_xarg[7]}}, a_xarg[7:2]} : xv(a_xarg[3:2]);   // (VFU: up3 has no MOVX)

    always_ff @(posedge clk) begin
        if (rst) begin
            upc <= RESET; ssp <= 3'd0; dp_r <= 9'd0; P <= 32'd0; pi <= 5'd0;
            xr1 <= 11'd0; xr2 <= 11'd0; xr3 <= 11'd0; lc <= 6'd0; dirty <= 1'b1;
            we_o <= 1'b0;
        end else begin
            upc <= upc_n;
            if ((a_nx == NX_CALL || stp_jf) && !SMALL) stk[ssp] <= stp_jf ? PU_A_SUBP + 11'd1 : upc + 11'd1;
            ssp <= ssp_n;
            if (a_nx == NX_DJNZ) lc <= lc - 6'd1;
            if (popu) begin
                // (e_addr is dp_r + 1 in a pop's clock: its adder, not one of dp_r's own)
`ifdef GXENG_NXT_MUT
                dp_r <= e_addr + 9'd1;                                                              // (mutant)
`else
                dp_r <= e_addr;
`endif
            end
            if (pop) P <= e_data[31:0];
            if (s_th) P <= tk_par;                      // SPLIT: a state token's parameter for its handler
            if (collect) pi <= mp_last ? 5'd0 : pi + 5'd1;
            case (a_xop)
                X_SETX, X_SETXI, X_ADDX, X_MOVX: case (a_xarg[1:0])
                    2'd1: xr1 <= x_new;
                    2'd2: xr2 <= x_new;
                    2'd3: xr3 <= x_new;
                    default: ;
                endcase
                X_LCI:   lc <= a_xarg[5:0];
                X_LCR:   lc <= R[5:0];
                X_DIRTY: if (!(LUNIT && a_xarg[1])) dirty <= a_xarg[0];   // LUNIT: xarg 2 opens lu_win (below)
                default: ;
            endcase
            // PU: the dispatcher's vertex sets X1 to its slot group; a completed polygon sets X1..X3 to its
            // slots 0..2 (after the step instruction's own X1 use)
            if (PU && ff_vtx && pop) xr1 <= pu_cur;
            if (s_tp) begin xr1 <= 11'h200 + {tk_grp[2:0], 4'd0}; xr2 <= 11'h200 + {tk_grp[5:3], 4'd0}; xr3 <= 11'h200 + {tk_grp[8:6], 4'd0}; end
            if (pu_step && pu_done) begin xr1 <= pu_x1; xr2 <= pu_x2; xr3 <= pu_x3; end
            we_o <= i_we;
        end
        wa_o <= i_wa;
    end

    assign idle = (a_nx == NX_DISP && !e_more || a_nx == NX_JNC && a_cond == C_SWAPGO && !swap_go) &&
                  ssp == 3'd0 && !we_o && !we_m && out_m == O_NONE && !lu_busy && !vf_busy && !(VFU && FU_BG && fu_bgb) &&
                  !(SP && (!sp_drained || q_ne));

    // ------------------------------------------------------------------
    // register file
    // ------------------------------------------------------------------
    // LUNIT: the lighting unit's CURCOL words go in cycles the engine doesn't write
    logic        lu_quiet;              // no stop's register-file writes in flight at a NORMAL's start (it skips S_DLY)
    logic        lu_cw;
    logic [10:0] lu_cwa;
    logic [31:0] lu_cwd;
    // VFIN: the vertex-finish unit's words in cycles neither the engine nor LUNIT writes
    logic        vf_cw;
    logic [10:0] vf_cwa;
    logic [31:0] vf_cwd;
    // VFU: the finish unit in place of the vertex-finish unit (its words in cycles neither the engine nor LUNIT writes)
    localparam bit VF_ON = VFIN != 0 && !VFU;
    localparam bit W2X = RF_W2 && RF_PUMP && SPLIT && FF && LUNIT && PAR == 3;   // RF_W2 (the split, the pumped file)
    // RF_W2: the lighting unit's CURCOL writes on the second write as well (the front's vertex words yield to them while
    // the unit is in S_FIN): they no longer wait for the microcode's writes (6-11 clocks a NORMAL on lit strips)
    localparam bit LU2 = W2X;
    wire         lu_w  = LUNIT && lu_cw && !we_m && !LU2;
    wire         f_w1  = f_w && !(W2X && f_p2);    // the front's write on the first write
    wire         rf_we = we_m || (LUNIT && lu_cw && !LU2) || (VF_ON && vf_cw) || (VFU && fu_cw) || (SP && f_w1);
    // without VFIN, exactly the LUNIT form (and with LUNIT = 0 just wa_m / R): the address and data of
    // a cycle without a write are not don't-care to synthesis, so a third input left at 0 would gate R
    wire  [10:0] rf_wa = VFIN == 0 ? ((LUNIT && !we_m) ? lu_cwa : wa_m) : we_m ? wa_m : lu_w ? lu_cwa : (SP && f_w1) ? f_wa : VFU ? fu_cwa : vf_cwa;
    wire  [31:0] rf_wd = VFIN == 0 ? ((LUNIT && !we_m) ? lu_cwd : R)    : we_m ? R    : lu_w ? lu_cwd : (SP && f_w1) ? f_wd : VFU ? fu_cwd : vf_cwd;
    // RF_W2's second write: the front's vertex words, or (LU2) the lighting unit's CURCOL words
    wire         lu_w2  = LU2 && LUNIT && lu_cw;
    // CMX's pair copies (out PAIR, ucode.py CPYR, CPYS): a position matrix word on the first write and, beside it, the
    // vector matrix's from port B on this one, at the position word's address with POS -> VEC or POSST -> VECST
    localparam int O_PAIR = O_PUSHH;       // (an output VFU leaves free)
    wire         pair_o = CMX && b_out == 4'(O_PAIR);
    wire         pair2  = CMX && out_m == O_PAIR;   // (its word and address are in the front's write register, idle in a stop)
    wire         f_u2   = SP && f_w && f_p2;
    wire         rf_we2 = W2X && (f_u2 || lu_w2);
    // idle, it repeats the microcode's write (wa_m, R) for the units that watch it without its write enable: the outcode
    // unit (vp_wa, vp_d: the front's position words, and the microcode's: out VPOS, a stopped vertex) and the lighting
    // unit (its snooped copies, the vector matrix among them). Both watch it only in clocks nobody else has it (checked)
    wire  [10:0] rf_wa2 = lu_w2 ? lu_cwa : f_u2 ? f_wa : wa_m;
    wire  [31:0] rf_wd2 = lu_w2 ? lu_cwd : f_u2 ? f_wd : R;
    // FF: the attribute latches. Every register-file write to a latched word also writes its latch; the
    // dispatcher's COLOR / TEXCOORD go to the latches alone, in the M stage of their DISP (in order with
    // the writes before it). Readers of these words read the latches (XS = ATR; ucode.py ATR_ADDR)
    generate if (FF) begin : g_ff
        logic [4:0]  at_c [3];
        logic [15:0] at_t [2];
        // the command in O and M: 0 COLOR, 1 TEXCOORD, 2..7 VTX_16, 10, XY, XZ, YZ, DIFF; its parameter is P
        // in O (P holds the popped entry until the next pop), and the latch write is decoded in M
        logic        ffw_o;
        logic [2:0]  ffk_o, ffk_m;
        logic [31:0] vp0;               // ExecParams[0] (VTX_16), whatever entry filled it; [1] is the entry whose pop starts
                                        // the command, still in the command's parameter (ffd_v), so it needs no register of its own
        wire  [2:0]  ffk_n = ff_col ? 3'd0 : ff_tex ? 3'd1 : e_hidx == FF_HV16 ? 3'd2 : e_hidx == FF_HV10 ? 3'd3 :
                             e_hidx == FF_HVXY ? 3'd4 : e_hidx == FF_HVXZ ? 3'd5 : e_hidx == FF_HVYZ ? 3'd6 : 3'd7;
        assign fft_m = ffk_m == 3'd1;
        assign ffv_m = ffk_m >= 3'd2;
        // the vertex commands' CurVertex (ucode.py VTX16 ... VTXDIFF), against the latch (nothing else writes
        // CurVertex between the pop and M: a vertex command waits for register-file writes to it). PU: in O, from
        // P (the popped entry until the next pop), so the transform's first vector step (SV1, the clock after the
        // DISP) reads it in its O; a register-file write to CurVertex still in M then was in O at the pop (ff_cvb)
        // (logic + assign, not a net declaration assignment: Quartus 25.1std mis-synthesised `wire [2:0] ffk_v = PU ?
        // ffk_o : ffk_m;` here, the case selector below: C1's garbled vertices, docs/results/ffvtx-hw-fault "netlist")
        logic [2:0]  ffk_v;
        assign ffk_v = PU ? ffk_o : ffk_m;
        wire [31:0] Pp = SP ? Pf : P;     // (SPLIT: P is the microcode's; the dispatch decodes read the front's copy)
        wire [31:0] ffd_v = PU ? Pp : ffd_m;
        wire        ffv_w = PU ? ffw_o && ffk_o >= 3'd2 : ffw_m && ffv_m;
        // synthesis translate_off
        logic [31:0] vp1;       // (simulation) ExecParams[1] as it was held until 2026-12-16
        logic        vp_pi1;
        // synthesis translate_on
        always_comb begin
            for (int k = 0; k < 3; k++) ffv_d[k] = at_v[k];
            case (ffk_v)
`ifdef GXENG_VP1_MUT
                3'd2: begin ffv_d[0] = vp0[15:0]; ffv_d[1] = vp0[31:16]; ffv_d[2] = ffd_v[31:16]; end   // (mutant: the wrong half)
`else
                3'd2: begin ffv_d[0] = vp0[15:0]; ffv_d[1] = vp0[31:16]; ffv_d[2] = ffd_v[15:0]; end
`endif
                3'd3: for (int k = 0; k < 3; k++) ffv_d[k] = {ffd_v[10 * k +: 10], 6'd0};
                3'd4: begin ffv_d[0] = ffd_v[15:0]; ffv_d[1] = ffd_v[31:16]; end
                3'd5: begin ffv_d[0] = ffd_v[15:0]; ffv_d[2] = ffd_v[31:16]; end
                3'd6: begin ffv_d[1] = ffd_v[15:0]; ffv_d[2] = ffd_v[31:16]; end
`ifdef GXENG_FFVTX_MUT
                // mutant (simulation only): VTX_DIFF's offsets without their sign extension
                3'd7: for (int k = 0; k < 3; k++) ffv_d[k] = at_v[k] + {6'd0, ffd_v[10 * k +: 10]};
`else
                3'd7: for (int k = 0; k < 3; k++) ffv_d[k] = at_v[k] + {{6{ffd_v[10 * k + 9]}}, ffd_v[10 * k +: 10]};
`endif
                default: ;
            endcase
        end
        // synthesis translate_off
        always_ff @(posedge clk) begin
            if (collect && pi == 5'd1) vp1 <= e_data[31:0];
            // (only where the command's own first word is ExecParams[0]: after a multi-word command left incomplete, the DS's
            // count carries over and [1] is an older word; the engine takes the popped one, docs/core-vs-ds.md)
            if (popu) vp_pi1 <= pi == 5'd1;
            if (!rst && ffv_w && ffk_v == 3'd2 && vp_pi1 && ffd_v[15:0] !== vp1[15:0]) $error("gpu3d_gxeng: VTX_16's z is not the popped entry");
        end
        // synthesis translate_on
        always_ff @(posedge clk) begin
            ffw_o <= !rst && ff_hw; ffk_o <= ffk_n;
            ffw_m <= !rst && ffw_o; ffk_m <= ffk_o; ffd_m <= Pp;
            if (collect && pi == 5'd0) vp0 <= e_data[31:0];
            if (rf_we) begin
                for (int k = 0; k < 3; k++) if (rf_wa == FF_A_CURV + 11'(k)) at_v[k] <= rf_wd[15:0];
                for (int k = 0; k < 3; k++) if (rf_wa == FF_A_CURCOL + 11'(k)) at_c[k] <= rf_wd[16:12];
                for (int k = 0; k < 2; k++) begin
                    if (rf_wa == FF_A_TEXC + 11'(k)) at_t[k] <= rf_wd[15:0];
                end
`ifdef GXENG_SP_TEXM_MUT
                if (rf_wa == FF_A_TEXM) at_m <= rf_wd[1:0];                     // (mutant: SPLIT takes the microcode's late TEXM too)
`else
                if (!SP && rf_wa == FF_A_TEXM) at_m <= rf_wd[1:0];
`endif
            end
`ifndef GXENG_LU2_LATCH_MUT
            // LU2: the lighting unit's CURCOL words on the second write (mutant: the latch misses them)
            if (lu_w2) for (int k = 0; k < 3; k++) if (lu_cwa == FF_A_CURCOL + 11'(k)) at_c[k] <= lu_cwd[16:12];
`endif
            // SPLIT: TEXIMAGE_PARAM's texture mode as the front pops it (the microcode's TEXPARAM runs later, from a token)
            if (SP && rst) at_m <= 2'd0;
            else if (SP && popu && !mp && e_hidx == 6'd24) at_m <= e_data[31:30];
            if (ffv_w) begin
                for (int k = 0; k < 3; k++) at_v[k] <= ffv_d[k];
            end
            // FF_TC1: TexCoords = (Raw0 T0 + Raw1 T4 + T8 + T12) >> 12 as s16, from the lanes (bits 12..27; the
            // handler's scalar sum, mod 2^44 as lanes 1-3 keep it)
            if (FF_TC1 && tx_k == 3'd7) begin
                at_t[0] <= SP ? tx_t0f : acc[27:12]; at_t[1] <= tx_t1;   // (SPLIT: lane 0' in place of the scalar MAC)
            end
            if (ffw_m && fft_m) begin
                at_t[0] <= ffd_m[15:0]; at_t[1] <= ffd_m[31:16];
            end else if (ffw_m && !ffv_m) begin
                at_c[0] <= ffd_m[4:0]; at_c[1] <= ffd_m[9:5]; at_c[2] <= ffd_m[14:10];
            end
        end
        // xsh: 0-2 CURCOL, 3-4 TEXC (ucode.py ATR_ADDR); RawTexCoords lives in the vector MAC's lanes (row 7);
        // PU: 7 the polygon unit's register named by the immediate (asm.py PU_XSH)
        assign x_c0 = {15'd0, at_c[0], 12'hFFF}, x_c1 = {15'd0, at_c[1], 12'hFFF}, x_c2 = {15'd0, at_c[2], 12'hFFF};
        assign x_t0 = {{16{at_t[0][15]}}, at_t[0]}, x_t1 = {{16{at_t[1][15]}}, at_t[1]};
        always_comb case (b_xsh)
            3'd0:    at_q = {15'd0, at_c[0], 12'hFFF};
            3'd1:    at_q = {15'd0, at_c[1], 12'hFFF};
            3'd2:    at_q = {15'd0, at_c[2], 12'hFFF};
            3'd3:    at_q = {{16{at_t[0][15]}}, at_t[0]};
            3'd7:    at_q = PU ? pu_q : {{16{at_t[1][15]}}, at_t[1]};
            default: at_q = {{16{at_t[1][15]}}, at_t[1]};
        endcase
`ifndef SYNTHESIS
        // synthesis translate_off
        always_ff @(posedge clk) if (!rst && rf_we) begin
            for (int k = 0; k < 3; k++)
                // (0: the reset's register-file clear, RCLR, before RSTI writes the colour)
                if (rf_wa == FF_A_CURCOL + 11'(k) && rf_wd != {15'd0, rf_wd[16:12], 12'hFFF} && rf_wd != 32'd0)
                    $error("gpu3d_gxeng FF: CURCOL word %08x", rf_wd);
            for (int k = 0; k < 2; k++)
                if ((rf_wa == FF_A_TEXC + 11'(k) || rf_wa == FF_A_RAWTC + 11'(k)) && rf_wd != {{16{rf_wd[15]}}, rf_wd[15:0]})
                    $error("gpu3d_gxeng FF: texture coordinate word %08x", rf_wd);
            for (int k = 0; k < 3; k++)
                if (rf_wa == FF_A_CURV + 11'(k) && rf_wd != {{16{rf_wd[15]}}, rf_wd[15:0]})
                    $error("gpu3d_gxeng FF: CurVertex word %08x", rf_wd);
            if (rf_wa == FF_A_TEXM && rf_wd > 32'd3) $error("gpu3d_gxeng FF: TEXM %08x", rf_wd);
        end
        initial if (!(USORT && LUNIT && VFIN == 2)) $error("gpu3d_gxeng: FF needs USORT, LUNIT and VFIN 1");
        // synthesis translate_on
`endif
    end else begin : g_noff
        assign at_q = '0; assign at_m = '0; assign {x_c0, x_c1, x_c2, x_t0, x_t1} = '0;
        assign ffw_m = 1'b0; assign fft_m = 1'b0; assign ffv_m = 1'b0; assign ffd_m = '0;
        always_comb for (int k = 0; k < 3; k++) begin at_v[k] = '0; ffv_d[k] = '0; end
    end endgenerate

    generate if (RF_PUMP) begin : g_rf_pump
        gpu3d_gxrf #(.W2(W2X)) u_rf (.clk, .clk_2x, .ra(rf_ra), .rb({CMX && rf_rb[10], rf_rb[9:0]}),
                         .we(rf_we), .wa(rf_wa), .wd(rf_wd), .we2(rf_we2), .wa2(rf_wa2), .wd2(rf_wd2), .qa, .qb);
`ifndef SYNTHESIS
        // synthesis translate_off
        always_ff @(posedge clk) if (!rst && rf_we2 && rf_we && rf_wa == rf_wa2)
            $error("gpu3d_gxeng RF_W2: both writes to %03x", rf_wa2);
        always_ff @(posedge clk) if (!rst && lu_w2 && SP && f_w && f_p2)
            $error("gpu3d_gxeng RF_W2: the lighting unit's write beside the front's");
        // synthesis translate_on
`endif
    end else begin : g_rf_copy
        gpu3d_ram #(.W(32), .AW(11)) u_rfa (.clk, .we(rf_we), .waddr(rf_wa), .wdata(rf_wd), .raddr(rf_ra), .rdata(qa));
        // port B only reads below 0x400 (the matrix stacks above are copied through port A), so
        // its copy is half as deep
        gpu3d_ram #(.W(32), .AW(10)) u_rfb (.clk, .we(rf_we && !rf_wa[10]), .waddr(rf_wa[9:0]), .wdata(rf_wd), .raddr(rf_rb[9:0]), .rdata(qb));
    end endgenerate
    // LUNIT early start (docs/geometry-engine.md): lu_win opens at VADV (dirty(2): the transform has read
    // CURCOL; nothing up to the next DISP writes what the unit reads) and closes at the next pop other than a
    // TEXCOORD (which writes nothing the unit reads). In it, an idle unit starts on a NORMAL at the FIFO head,
    // as its pop would; lu_pre marks that entry taken, so its pop neither starts the unit again nor waits for
    // it (the handler only does texture mode 2).
    // Speculation: at VADV, with a TEXCOORD at the head, the next clock reads the entry after it (lu_peek;
    // that clock is VADV + 1, never a DISP, and ev is held off while e_data is not the head). If it is a
    // NORMAL, the idle unit starts on it (lu_spec) but holds its CURCOL writes. The entry read may be stale
    // (not yet written), so the start is only checked once the TEXCOORD has popped and the real head is
    // valid: a NORMAL with the same parameter confirms it (lu_conf: from then on as lu_pre), anything else
    // aborts the unit, which has written nothing; that head then dispatches as without the early start
    logic        lu_win, lu_spec, lu_tp;
    logic [29:0] lu_nr;                 // the normal the unit works on (gpu3d_gxlight nr)
    wire  lu_hn    = ev_q && e_hidx == LU_HNORMAL && !mp;
    wire  lu_vadv  = LUNIT && !SP && a_xop == X_DIRTY && a_xarg[1];   // (SPLIT: no early start; the front pops NORMAL itself)
    assign lu_peek = lu_vadv && ev_q && e_hidx == FF_HTEXC && !mp && !lu_busy && !lu_pre && !lu_spec;
    wire  lu_sst   = LUNIT && lu_pk_q && e_hidx == LU_HNORMAL && !mp;   // (lu_win is open: VADV opened it)
    wire  lu_chk   = LUNIT && lu_spec && lu_tp && ev_q && !lu_pk_q;
    wire  lu_conf  = lu_chk && lu_hn && e_data[29:0] == lu_nr;
    // (also when nothing follows the TEXCOORD: the engine must be able to go idle)
    wire  lu_abort = lu_chk && !lu_conf || LUNIT && lu_spec && lu_tp && !e_more;
    wire  lu_early = LUNIT && lu_win && lu_hn && !lu_pk_q && !lu_busy && !lu_pre && !lu_spec;
    // (a NORMAL cannot pop while a speculative start is unconfirmed: the unit is busy)
    wire  lu_start = lu_early || lu_sst || (popu && e_hidx == LU_HNORMAL && !lu_pre);
    always_ff @(posedge clk) begin
        if (rst || !LUNIT) begin
            lu_win <= 1'b0; lu_pre <= 1'b0; lu_spec <= 1'b0; lu_tp <= 1'b0; lu_pk_q <= 1'b0;
        end else begin
            lu_pk_q <= lu_peek;
            if (pop && !(e_hidx == FF_HTEXC && !mp)) lu_win <= 1'b0;
            else if (lu_vadv) lu_win <= 1'b1;
            if (pop) lu_pre <= 1'b0;
            else if (lu_early || lu_conf) lu_pre <= 1'b1;
            if (lu_conf || lu_abort) begin lu_spec <= 1'b0; lu_tp <= 1'b0; end
            else if (lu_sst) lu_spec <= 1'b1;
            else if (lu_spec && pop) lu_tp <= 1'b1;   // (the TEXCOORD)
        end
    end
`ifndef SYNTHESIS
    // synthesis translate_off
    // nothing the engine writes while the window is open or an early-started NORMAL waits may be read by the
    // lighting unit (its snooped copies) or be CURCOL
    always_ff @(posedge clk)
        if (LUNIT && !rst && we_m && (lu_win || lu_pre) &&
            (wa_m[10:4] == LU_A_VEC[10:4] || wa_m == LU_A_CATTR || wa_m == LU_A_USETAB ||
             (wa_m >= LU_A_MEMI && wa_m < LU_A_MEMI + 11'd3) || (wa_m >= LU_A_CURCOL && wa_m < LU_A_CURCOL + 11'd3) ||
             wa_m[10:6] == LU_A_LIGHT[10:6] || wa_m[10:7] == LU_A_SHIN[10:7]))
            $error("gpu3d_gxeng LUNIT early start: a write to %03x in the window", wa_m);
    // synthesis translate_on
`endif
    generate if (LUNIT) begin : g_lu
        gpu3d_gxlight #(.A_VEC(LU_A_VEC), .A_CATTR(LU_A_CATTR), .A_USETAB(LU_A_USETAB), .A_MEMI(LU_A_MEMI),
                        .A_CURCOL(LU_A_CURCOL), .A_LIGHT(LU_A_LIGHT), .A_SHIN(LU_A_SHIN), .LDIR(LU_LDIR),
                        .LRECIP(LU_LRECIP), .LDL(LU_LDL), .LSL(LU_LSL), .LAL(LU_LAL), .P2(LU2)) u_light (
            .clk, .rst, .we(we_m), .wa(W2X ? rf_wa2 : wa_m), .wd(W2X ? rf_wd2 : R), .start(lu_start), .quiet(lu_quiet), .nrm(e_data[29:0]),
            .hold(lu_spec), .abort(lu_abort),
            .busy(lu_busy), .fin(lu_fin), .nr(lu_nr), .cw(lu_cw), .cwa(lu_cwa), .cwd(lu_cwd));
    end else begin : g_nolu
        assign lu_busy = 1'b0; assign lu_nr = '0; assign lu_cw = 1'b0; assign lu_cwa = '0; assign lu_cwd = '0; assign lu_fin = 1'b0;
    end endgenerate
    // VFIN: the read addresses of the data in O (qa, qb), for the unit's snoop
    generate if (VF_ON) begin : g_vf
        logic [10:0] ra_o;
        logic [9:0]  rb_o;
        always_ff @(posedge clk) begin ra_o <= rf_ra; rb_o <= rf_rb[9:0]; end
        gpu3d_gxvfin #(.A_KT(VF_A_KT), .A_KB(VF_A_KB), .A_WOR(VF_A_WOR), .A_DEG(VF_A_DEG), .A_IDX(VF_A_IDX),
                       .A_IDXB(VF_A_IDXB), .G_C(VF_G_C), .G_W(VF_G_W), .G_T(VF_G_T), .G_FX(VF_G_FX), .G_FY(VF_G_FY),
                       .G_W1(VF_G_W1), .BOUNDS(VFIN == 1)) u_vfin (
            .clk, .rst, .arm(a_nx == NX_JC && a_cond == C_VARM && !vf_busy), .we(we_m), .wa(wa_m), .wd(R), .ra_o, .qa, .rb_o, .qb,
            .wfree(!we_m && !lu_w),
            .busy(vf_busy), .cw(vf_cw), .cwa(vf_cwa), .cwd(vf_cwd));
    end else begin : g_novf
        assign vf_busy = 1'b0; assign vf_cw = 1'b0; assign vf_cwa = '0; assign vf_cwd = '0;
    end endgenerate
    // VFU: the finish unit (gpu3d_gxfu): it runs while the microcode waits at jc FRUN, through the read ports, the
    // write port in cycles the engine and the lighting unit leave free, the scalar MAC and the record outputs
    generate if (VFU) begin : g_fu
        wire fu_run = a_nx == NX_JC && a_cond == C_FRUN;
        wire fu_kill = CMX && fu_run && a_xarg[1];          // (EFIN: bit 2 of the jc FRUN)
        logic fu_busy;
        assign fu_w = fu_cw && !we_m && !(lu_cw && !LU2) && !(SP && f_w1);
        // the unit's products (posX * Viewport[4], posY * Viewport[5]) on a multiplier of its own: with a4 the scalar
        // MAC's product lives in its DSP blocks' accumulators (no pr), so the operands are taken as ma/mb took them (the
        // clock after mo) and the product's low word is ready the clock after, as pr was
        // (FUA4: the same product from a4's blocks, the same clock; this multiplier is then a simulation reference only)
        logic [31:0] fu_ma_r, fu_pr, fu_prr;
        logic [8:0]  fu_mb_r;
        always_ff @(posedge clk) begin
            if (fu_mo) begin fu_ma_r <= fu_ma; fu_mb_r <= fu_mb; end
            fu_prr <= fu_ma_r * {23'd0, fu_mb_r};
        end
        assign fu_pr = FUA4 ? a4_fpr : fu_prr;
`ifndef SYNTHESIS
        always_ff @(posedge clk) if (!rst && FUA4 && a4_fq && a4_fpr != fu_prr)
            $error("gpu3d_gxeng FU_A4: a4's product %08x, the unit's %08x", a4_fpr, fu_prr);
        always_ff @(posedge clk) if (!rst && FUA4 && fu_mo && tx_on && !SP) $error("gpu3d_gxeng FU_A4: a unit product beside FF_TC1's sequence");
`endif
        gpu3d_gxfu #(.A_LA(FU_A_LA), .A_LN(FU_A_LN), .A_CS(CMX ? FU_A_CSP : FU_A_CS), .A_FATTR(FU_A_FATTR), .A_VP(FU_A_VP),
                     .A_TEXPAL(FU_A_TEXPAL), .A_FACING(FU_A_FACING), .A_CATTR(LU_A_CATTR), .A_TEXP(FU_A_TEXP),
                     .A_TRT(FU_A_TRT), .A_TRA(FU_A_TRA), .A_KEY(FU_A_T), .G_P(FU_G_P), .G_C(VF_G_C), .G_W(VF_G_W),
                     .G_T(VF_G_T), .G_FX(VF_G_FX), .G_FY(VF_G_FY), .G_W1(VF_G_W1), .G_FZ(FU_G_FZ), .SHDIV(FU_SHDIV), .ZSH(FU_ZSH), .XY1(FU_XY1),
                     .BG(FU_BG), .BG8(SP)) u_fu (
            .clk, .rst, .we(rf_we), .wa(rf_wa), .wd(rf_wd), .run(fu_run && !fu_kill), .xarg(a_xarg[0]), .kill(fu_kill), .l_la(fu_lla), .l_ln(fu_lln), .l_cs(fu_lcs), .can(!we_o && !we_m),
            .cond(fu_cond), .busy(fu_busy), .bgb(fu_bgb), .hcap(fu_hcap), .rd(fu_rd), .ra(fu_ra), .rb(fu_rb), .qa, .qb,
            .cw(fu_cw), .cwa(fu_cwa), .cwd(fu_cwd), .wfree(!we_m && !(lu_cw && !LU2) && !(SP && f_w1)),
            .mo(fu_mo), .mao(fu_ma), .mbo(fu_mb), .pr(fu_pr),
            .po_valid, .po_ready, .ow(fu_ow), .owk(fu_owk), .owd(fu_owd), .opush(fu_push), .optype(fu_pt),
            .ds(fu_ds), .dqb(fu_dqb), .dnum(fu_dnum), .dden(fu_dden), .dbusy(div_busy), .dq(div_q));
`ifndef SYNTHESIS
        // synthesis translate_off
        always_ff @(posedge clk) if (!rst) begin
            if ((fu_ow || fu_push) && (out_m >= 4'(O_O0) && out_m <= 4'(O_O3) || out_m == O_PUSHH && !CMX || out_m == O_PUSHV))
                $error("gpu3d_gxeng VFU: a finish-unit word beside output %0d", out_m);
            if (fu_rd && !CMX && !fu_run && !(a_nx == NX_JC && a_cond == C_FRUN))   // (CMX: EFIN, the microcode reads none; efin.py)
                $error("gpu3d_gxeng VFU: the unit reads outside the FRUN wait (upc %03x)", upc);
            if ((FU_SHDIV || FU_ZSH) && b_div != DIV_NONE && (fu_busy && !fu_bgb || fu_ds))
                $error("gpu3d_gxeng: a microcode division while the finish unit runs (FU_SHDIV)");
            if ((FU_SHDIV || FU_ZSH) && fu_ds && div_busy) $error("gpu3d_gxeng: a finish-unit division on the busy divider");
            if ((out_m >= 4'(O_O0) && out_m <= 4'(O_O3) || out_m == O_PUSHH && !CMX || out_m == O_PUSHV || a_xop == X_MOVX ||
                 a_nx == NX_JC && a_cond == C_OBUSY) && !rst)
                $error("gpu3d_gxeng VFU: the control store used an output, MOVX or OBUSY that VFU ties off (upc %03x)", upc);
            if (fu_mo && (b_acc != 3'(ACC_NONE) || acc_m != 3'(ACC_NONE)))
                $error("gpu3d_gxeng VFU: a unit product beside a MAC operation (upc %03x)", upc);
            if ((a_nx == NX_JC || a_nx == NX_JNC) && (a_cond == C_C || a_cond == C_BIT && r_bit !== R[a_xarg[4:0]]))
                $error("gpu3d_gxeng VFU: a C test or a bit test (%0d) the image's tie-offs do not serve (upc %03x)", a_xarg[4:0], upc);
        end
        // synthesis translate_on
`endif
    end else begin : g_nofu
        assign fu_cond = 1'b0; assign fu_rd = 1'b0; assign fu_ra = '0; assign fu_rb = '0; assign fu_cw = 1'b0;
        assign fu_bgb = 1'b0; assign fu_hcap = 1'b0;
        assign fu_lla = '0; assign fu_lln = '0; assign fu_lcs = '0;
        assign fu_cwa = '0; assign fu_cwd = '0; assign fu_w = 1'b0; assign fu_mo = 1'b0; assign fu_ma = '0;
        assign fu_mb = '0; assign fu_ow = 1'b0; assign fu_owk = '0; assign fu_owd = '0; assign fu_push = 1'b0;
        assign fu_pt = 1'b0; assign fu_ds = 1'b0; assign fu_dqb = '0; assign fu_dnum = '0; assign fu_dden = '0;
    end endgenerate
`ifndef SYNTHESIS
    // synthesis translate_off
    logic rb_hi_d;
    logic [10:0] rb_d, rb_pc;
    longint rb_cy = 0;
    always_ff @(posedge clk) begin
        rb_hi_d <= rf_rb[10]; rb_d <= rf_rb; rb_pc <= upc; rb_cy <= rb_cy + 1;
        if (!rst && !CMX && rb_hi_d && (b_ys == YS_QB || b_mb == MB_QB)) $error("RF port B used for an address above 0x3FF (address %03x, read at upc %03x, clock %0d)", rb_d, rb_pc, rb_cy);
    end
    // synthesis translate_on
`endif

    // ------------------------------------------------------------------
    // O: operands and ALU
    // ------------------------------------------------------------------
    logic [31:0] accx, imm, xo, yo;
    logic [11:0] qv;                   // outcodes of the vertex group in X1 (below)
    always_comb begin
        // XSH is one-hot for S9, S12, S32 (isa.py): select by bit, no decode (#466: ROM b_q -> fzb)
        accx = b_xsh == 3'd7 ? acc[62:31] :
               ({32{b_xsh[0]}} & acc[40:9]) | ({32{b_xsh[1]}} & acc[43:12]) | ({32{b_xsh[2]}} & acc[63:32]) |
               ({32{b_xsh == 3'd0}} & acc[31:0]);
        imm = t_imm;
        // one-hot selects (od): an AND-OR, no decode
        xo = ({32{od.xs[XS_QA]}} & qa) | ({32{od.xs[XS_R]}} & R) |
             ({32{od.xa[0]}} & acc[31:0]) | ({32{od.xa[1]}} & acc[40:9]) | ({32{od.xa[2]}} & acc[43:12]) | ({32{od.xa[3]}} & acc[63:32]) |
             ({32{od.xa[4]}} & acc[62:31]) |
             ({32{od.xs[XS_P]}} & P) | ({32{od.xs[XS_Q]}} & div_q) | ({32{od.xs[XS_ZDOT]}} & {8'd0, zerodot}) |
             ({32{od.xs[XS_MSEL]}} & {27'd0, mrd_sel}) | ({32{od.xs[XS_VOCW]}} & {26'd0, qv[5:0]}) |
             ({32{od.xs[XS_VOCS]}} & {26'd0, qv[11:6]});
        // SBL and SYB (sort RAM read data) only ever PASSX (asm.py checks): they join at the result
        // select below instead, off the adder and shifter (#677: -1.95 ns u_bl -> R)
        if (USORT) xo = xo | ({32{od.xs[XS_SNX]}} & s_nx);
        if (FF) xo = xo | ({32{od.xt[0]}} & x_c0) | ({32{od.xt[1]}} & x_c1) | ({32{od.xt[2]}} & x_c2) |
                         ({32{od.xt[3]}} & x_t0) | ({32{od.xt[4]}} & x_t1) |
                         ({32{od.xv[0]}} & x_vl) | ({32{od.xv[1]}} & {{16{acc[39]}}, acc[39:24]}) | ({32{od.xv[2]}} & acc[43:12]);
        yo = ({32{od.ys[YS_QB]}} & qb) | ({32{od.ys[YS_R]}} & R) | ({32{od.ys[YS_IMM]}} & imm);
    end
    // one adder: X + Y (ADD), X - Y (SUB, MAX, MIN, flags), Y - X (RSUB)
    wire        sub_n = od.sub;   // and SLT: X - Y
    // Y - X is ~X + Y + 1: RSUB inverts X where SUB inverts Y, so the operands are not swapped; each inversion is in
    // its operand of the adder (no select before the adder). (od's decode: RSUB is a SUB.)
    // SCT is only used by ADD and SUB (asm.py checks). It goes straight to the adder.
`ifdef GXENG_RSUB_MUT
    wire        y_inv = sub_n;                                          // (mutant: RSUB inverts Y as well)
`else
    wire        y_inv = sub_n && !od.rsub;
`endif
    wire [31:0] ax_i  = (xo ^ {32{od.rsub}}) | (USORT ? ({32{od.xs[XS_SCT]}} & s_ct) : 32'd0);
    wire [31:0] ay_i  = yo ^ {32{y_inv}};
    // CLIPF (ACCX xsh 7, with ADD): out + trunc0(acc / 2^31): acc[62:31] is the floor; a negative acc with nonzero low
    // bits rounds toward zero by the adder's carry (the clip factor's product, plan-next §21 option C)
`ifdef GXENG_A31_MUT
    wire        a31c  = 1'b0;                      // mutant: floor, not toward zero
`else
    wire        a31c  = od.xa[4] && acc[63] && |acc[30:0];
`endif
    wire [32:0] sum   = {1'b0, ax_i} + {1'b0, ay_i} + {32'd0, sub_n | a31c};
    // signed minuend < subtrahend (X < Y; RSUB: Y < X): with the signs unlike, the minuend's sign (SCT's word is
    // positive: bit 31 is X's alone)
    wire        lt_s  = (xo[31] != yo[31]) ? xo[31] ^ od.rsub : sum[31];
    // one shifter: right by Y[4:0] with zero or sign fill; left as a right
    // shift of the reversed operand
    // FSH: the low word of {Y, X} >> kreg (kreg: 0..32, set by K4); the big-normal cull of the
    // geometry microcode (ucode.py, CULLBIG) uses MABS, K4 and FSH
    logic [5:0]  kreg;
    wire  [31:0] mabs_h = yo ^ {32{yo[31]}};
    wire  [7:0]  k4_nz  = {|xo[31:28], |xo[27:24], |xo[23:20], |xo[19:16], |xo[15:12], |xo[11:8], |xo[7:4], |xo[3:0]};
    logic [5:0]  k4_k;
    always_comb begin
        k4_k = 6'd0;
        for (int i = 0; i < 8; i++) if (k4_nz[i]) k4_k = 6'(4 * (i + 1));
    end
    // one funnel, no reversal: the low word of {hi[30:0], lo} >> a, a = 0..31. SHL by n is that funnel at
    // a = 31 - n (~n) over {x[31:1], x[0], 0...}; FSH's kreg = 32 (K4: 0, 4, .., 32) is Y itself (sh32)
    logic [31:0] sh_lo, sh_res, sh_f;
    logic [30:0] sh_hi;
    logic [4:0]  sh_a;
    logic [62:0] sh_input;
    logic [46:0] sh16;
    logic [38:0] sh8;
    logic [34:0] sh4;
    logic [32:0] sh2;
    // In the PAR2 dictionary the assembler gives each literal shift
    // count its own value as the immediate index. Use the B output
    // register directly and keep the full immediate ROM off this path.
    localparam bit SHIFT_INDEX = DICT && PAR_ON && PAR >= 2;
    // VFU: no up3 word shifts by QB or R (SHL, SHR and SAR take an immediate count; the check below), so the count is
    // the index bits alone, off the Y selects
    wire [4:0] shift_y = SHIFT_INDEX ? (VFU ? ub[B_IMI_LO +: 5] :
        (({5{od.ys[YS_QB]}} & qb[4:0]) | ({5{od.ys[YS_R]}} & R[4:0]) |
         ({5{od.ys[YS_IMM]}} & ub[B_IMI_LO +: 5]))) : yo[4:0];
    // synthesis translate_off
    always_ff @(posedge clk)
        if (!rst && SHIFT_INDEX && od.ro[RO_SH] && !od.fsh && shift_y !== yo[4:0])
            $fatal(1, "gpu3d_gxeng: literal shift index differs from its immediate");
    // synthesis translate_on
    always_comb begin
        sh_hi  = od.fsh ? yo[30:0] : od.shl ? xo[31:1] : {31{od.sar && xo[31]}};
        sh_lo  = od.shl ? {xo[0], 31'd0} : xo;
        sh_a   = od.fsh ? kreg[4:0] : od.shl ? ~shift_y : shift_y;
        // Apply the widest shifts first. Each step keeps the low word and
        // just enough upper bits for the smaller shifts still to come.
        sh_input = {sh_hi, sh_lo};
        sh16 = sh_a[4] ? sh_input[62:16] : sh_input[46:0];
        sh8  = sh_a[3] ? sh16[46:8] : sh16[38:0];
        sh4  = sh_a[2] ? sh8[38:4] : sh8[34:0];
        sh2  = sh_a[1] ? sh4[34:2] : sh4[32:0];
        sh_f = sh_a[0] ? sh2[32:1] : sh2[31:0];
        sh_res = (od.fsh && kreg[5]) ? yo : sh_f;
    end
    // the logic unit (RO_LG): bit {x, y} of od.lgt
    logic [31:0] lg_res;
    always_comb for (int k = 0; k < 32; k++) lg_res[k] = od.lgt[{xo[k], yo[k]}];
    logic [31:0] res;
    // one-hot result select (od.ro): ADD, SUB, RSUB the sum; SHL, SHR, SAR, FSH the shifter; AND, OR, XOR,
    // BIC, PASSX and the unused codes the logic unit
    // the compare lt_s (the end of the sum's carry chain, #842: u_rfa -> R) selects last, between the
    // MAX/MIN/SLT terms for either outcome, so it passes one LUT on its way to R
    wire [31:0] res_e = ({32{od.ro[RO_SUM]}} & sum[31:0]) | ({32{od.ro[RO_LG]}} & lg_res) |
                 ({32{od.ro[RO_SH]}} & sh_res) |
                 ({32{od.ro[RO_SX16]}} & {{16{xo[15]}}, xo[15:0]}) | ({32{od.ro[RO_SX11]}} & {{21{xo[10]}}, xo[10:0]}) |
                 ({32{od.ro[RO_MABS]}} & {mabs_h[30:0], xo[31] ^ yo[31]}) |
                 ({32{od.ro[RO_K4]}} & {26'd0, k4_k}) |
                 // PU reads are PASSX (asm.py). All PU words fit in 11 bits (PU_CM's NP and NV + LN in 13),
                 // so their result sign is already zero on the flag path.
                 (FF && PU ? ({32{od.xt[5]}} & pu_q) : 32'd0) |
                 (USORT ? ({32{od.xs[XS_SBL]}} & s_bl) | ({32{od.xs[XS_SYB]}} & s_yb) : 32'd0);
    wire [31:0] res_l1 = ({32{od.ro[RO_MAX]}} & yo) | ({32{od.ro[RO_MIN]}} & xo) | {31'd0, od.ro[RO_SLT]};
    wire [31:0] res_l0 = ({32{od.ro[RO_MAX]}} & xo) | ({32{od.ro[RO_MIN]}} & yo);
    assign res = res_e | (lt_s ? res_l1 : res_l0);
    // N's sign bit beside the result's selects, in the style of aea5c1cc (the E result at the last
    // mux): the RC6 1asR critical path is the ROM's b_q -> xo -> the funnel shifter -> res[31] -> fn
    // (#2118 -0.214 ns, 11 levels; #2102 2asR -0.076 the same). fn_n is res[31]'s own expression at
    // bit 31 - the one-hot AND-OR of res_e's terms, lt_s' MAX/MIN mux last - so the register's cone
    // does not pass through the result's final OR: two LUTs after the shifter, not three.
    // Quartus shares the cones; the fit decides, so the effect is the fit's to read.
`ifdef GXENG_FN_MUT
    wire fn_e = od.ro[RO_SUM] & sum[31];      // (mutant: only the adder's term kept)
`else
    wire fn_e = (od.ro[RO_SUM] & sum[31]) | (od.ro[RO_LG] & lg_res[31]) | (od.ro[RO_SH] & sh_res[31]) |
                (od.ro[RO_SX16] & xo[15]) | (od.ro[RO_SX11] & xo[10]) |
                (od.ro[RO_MABS] & (xo[31] ^ yo[31])) |
                (USORT ? (od.xs[XS_SBL] & s_bl[31]) | (od.xs[XS_SYB] & s_yb[31]) : 1'b0);
`endif
    wire fn_n = fn_e | (lt_s ? (od.ro[RO_MAX] & yo[31]) | (od.ro[RO_MIN] & xo[31])
                             : (od.ro[RO_MAX] & xo[31]) | (od.ro[RO_MIN] & yo[31]));
    // synthesis translate_off
    always_ff @(posedge clk)
        if (!rst && FF && PU && od.xt[5] &&
            (b_aop != 5'(AOP_PASSX) || res != pu_q || pu_q[31:13] != '0 || fn_n))
            $fatal(1, "gpu3d_gxeng: PU read did not pass its result and sign unchanged");
    // synthesis translate_on
    logic signed [31:0] ma, mb;
    // MB's next value (FF: MB3 is CurVertex's latch by row, then 0x1000 for rows 3 and 7); a1x's lane blocks take it
    // into their own input registers, beside mb
    // the MB3 operand: CurVertex's latch by row, 0x1000 for row 3; SPLIT: the front's transform's row while it steps
    // (the microcode's MB3 steps come only while the front is drained)
`ifdef GXENG_SP_MB3_MUT
    wire  [1:0]  mb3_r = v_row[1:0];                                          // (mutant: the front's row not taken)
`else
    wire  [1:0]  mb3_r = (SP && f_lo && !tx_on) ? hs_row[1:0] : v_row[1:0];
`endif
    wire  [15:0] mb3_s = mb3_r == 2'd3 ? 16'h1000 : at_v[mb3_r];
`ifndef SYNTHESIS
    // synthesis translate_off
    always_ff @(posedge clk) if (!rst && SP && f_lo && !tx_on && b_mb == MB_MB3 && b_acc != 3'(ACC_NONE))
        $error("gpu3d_gxeng SPLIT: a microcode MB3 step beside the front's transform (upc %03x)", upc);
    // synthesis translate_on
`endif
    wire  signed [31:0] ma_n = (FF && (v_opo || (tx_on && !SP))) ? vm0_q : b_ma ? R : qa;   // MA's next value (a4's blocks take it too; FF_TC1: lane 0's row)
    // MS: a projection word v as hi << 16 + lo, lo = v[15:0] sign-extended (CLIPL's rows 11 and 12)
`ifdef GXENG_MSO_MUT
    wire  [15:0] qb_hi = qb[31:16];                       // (mutant: no carry from a negative lo)
`else
    wire  [15:0] qb_hi = qb[31:16] + 16'(qb[15]);
`endif
    wire  signed [31:0] mb_n = (tx_on && !SP) ? tx_mb : (b_mb == MB_R) ? R : (b_mb == MB_IMM) ? imm :
                               (FF && b_mb == MB_MB3) ? {{16{mb3_s[15]}}, mb3_s} :
                               (MSX && ms_sp[0]) ? {{16{qb[15]}}, qb[15:0]} : (MSX && ms_sp[1]) ? {{16{qb_hi[15]}}, qb_hi} : qb;
    logic signed [63:0] pr;
    logic [2:0] acc_m, acc_a;
    always_ff @(posedge clk) begin
        R <= res;
        if (od.ro[RO_K4]) kreg <= k4_k;
        fl_p <= b_fl && !fl_sort;
        fz_h <= fz;
        if (b_fl && !fl_sort) begin
            fn <= fn_n;
            fc <= !sum[32];            // minuend < subtrahend unsigned (a subtraction's borrow)
            flt <= lt_s;
        end
        // USORT: a sort-table operand's flags (PASSX only) are tested for N alone (ucode.py SWALK, SMAN):
        // N straight from the table's sign, the other flags kept (#483: sort RAM -> fzb)
        if (b_fl && fl_sort) fn <= s_sign;
        // FF: the scalar MAC is the vector MAC's lane 0: a vector step multiplies lane 0's row
        ma <= ma_n;
        // FF: MB3 (vector MAC) is CurVertex's latch by row, then 0x1000 (rows 3 and 7)
        mb <= mb_n;
        pr <= ma * mb;
        if (rst) begin acc_m <= ACC_NONE; acc_a <= ACC_NONE; we_m <= 1'b0; out_m <= O_NONE; end
        else begin acc_m <= (tx_on && !SP) ? (tx_k == 3'd1 ? 3'(ACC_VLD) : 3'(ACC_VADD)) : b_acc; acc_a <= acc_m; we_m <= we_o; out_m <= b_out; end
        sm_m <= b_xsh;
        wa_m <= wa_o;
    end

    // ------------------------------------------------------------------
    // outcodes of a transformed vertex: its position words leave the transform
    // with out = VPOS (x, y, z, then w; the write address names the group).
    // One adder works through the six sums comp - w and comp + w; the result
    // is two bits per plane, in the layout of OCV (x>w, y>w, z>w, x<-w, y<-w,
    // z<-w): outside at all, and outside by at least 7 (not for z > w), the
    // latter only when every coordinate is inside +-2^29 (ucode.py, "Trivial
    // reject"). Microcode reads them with XS = VOCW / VOCS, addressed by X1;
    // ready 8 clocks after the w word.
    // ------------------------------------------------------------------
    logic [31:0] vcx, vcy, vcz, vw;     // vcx..vcz: !SMALL (SMALL: x, y, z in an MLAB, u_vc)
    logic [2:0]  vg29;                  // SMALL: g29 of x, y, z as written
    // the stepper counts 0..7 (a w word starts it at 1, it stops at 0 after 7): a 3-bit register, vst its 4-bit view
    logic [2:0]  vsq;
`ifdef GXENG_VSQ_MUT
    wire  [3:0]  vst = {vsq[2], vsq};                    // (mutant: 4..7 seen as 12..15)
`else
    wire  [3:0]  vst = {1'b0, vsq};
`endif
    wire  [3:0]  vst_n;                 // vst's next value (below: the register and VC_M10K's lookahead take it)
    // the position words in M: the microcode's (out = VPOS) or, SPLIT, the front's (never in the same clock: the front writes
    // only in clocks the microcode does not); vp_o3: a w word a clock ahead (VC_M10K's lookahead)
    wire         vp_m  = out_m == O_VPOS || (SP && f_w && f_vp);
    // SPLIT: the register file's write port: the microcode's position words are its writes (we_m, R at wa_m), the
    // front's are its own (f_w, with no microcode or lighting-unit write beside them); read only with vp_m
`ifdef GXENG_SP_VPD_MUT
    wire  [10:0] vp_wa = SP ? rf_wa : wa_m;
    wire  [31:0] vp_d  = SP ? fu_cwd : R;                                     // (mutant: the wrong write source)
`else
    wire  [10:0] vp_wa = W2X ? rf_wa2 : SP ? rf_wa : wa_m;
    wire  [31:0] vp_d  = W2X ? rf_wd2 : SP ? rf_wd : R;
`endif
`ifndef SYNTHESIS
    // synthesis translate_off
    always_ff @(posedge clk) if (!rst && SP && out_m == O_VPOS && !we_m) $error("gpu3d_gxeng SPLIT: a position word without its write");
    always_ff @(posedge clk) if (!rst && W2X && out_m == O_VPOS && (lu_w2 || f_u2)) $error("gpu3d_gxeng RF_W2: a position word beside the second write");
    always_ff @(posedge clk) if (!rst && pair2 && (lu_w2 || !f_u2 || !we_m || !(wa_m[10:4] == FF_A_POS[10:4] || wa_m[10:9] == 2'b10)))
        $error("gpu3d_gxeng: a pair copy to %03x, beside the second write (%0d %0d) or without the first", wa_m, lu_w2, f_u2);
    always_ff @(posedge clk)
        if (!rst && W2X && LUNIT && we_m && (lu_w2 || f_u2) &&
            (wa_m[10:4] == LU_A_VEC[10:4] || wa_m == LU_A_CATTR || wa_m == LU_A_USETAB || (wa_m >= LU_A_MEMI && wa_m < LU_A_MEMI + 11'd3) ||
             wa_m[10:6] == LU_A_LIGHT[10:6] || wa_m[10:7] == LU_A_SHIN[10:7]))
            $error("gpu3d_gxeng RF_W2: the lighting unit misses the write to %03x", wa_m);
    // synthesis translate_on
`endif
    wire         vp_o3 = (b_out == 4'(O_VPOS) && wa_o[1:0] == 2'd3) || (SP && f_vp_o && f_vp_oa == 2'd3);
    logic [4:0]  vg;
    logic        vok;
    logic [5:0]  vweak, vstrong;
    function automatic logic g29(input logic [31:0] c);
        g29 = c[31] == c[30] && c[30] == c[29];
    endfunction
    wire [3:0]  vi    = vst - 4'd1;                      // 0..5: x-w, x+w, y-w, y+w, z-w, z+w
    // a w word in M starts the stepper at 1; it steps 1..7 and stops at 0
`ifdef GXENG_NXT_MUT
    assign vst_n = vp_m && vp_wa[1:0] == 2'd3 ? 4'd1 : vst == 4'd0 ? 4'd0 : vst + 4'd1;   // (mutant: no stop at 7)
`else
    assign vst_n = vp_m && vp_wa[1:0] == 2'd3 ? 4'd1 : vst == 4'd0 || vst == 4'd7 ? 4'd0 : vst + 4'd1;
`endif
    wire [31:0] vcomp;
    logic [31:0] vcomp_r;               // VC_M10K: u_vc's word, registered
    generate if (SMALL && VC_M10K) begin : g_vcm
        // vst one and two clocks on (as the always_ff below steps it: a w word in M starts it at 1, which
        // out_m, wa_m show one clock ahead as b_out, wa_o); the comparand is x, y, z by (vst - 1) / 2
        wire [3:0] vst1 = vst_n;
        // the word of vst2 - 1, vst2 = vst1 + 1, without the + 1 and - 1: vst1's own. Idle (0) or at its last step (7)
        // it rests on word 0, which a start reads: a w word comes in no other step (checked below), so the address
        // needs no look at the output port (vp_o3 here was the path out of gxlight and gxfu that missed timing in
        // #4082 and #4089)
`ifdef GXENG_VCR2_MUT
        wire [1:0] vr2  = vst1 == 4'd0 || vst1 == 4'd7 ? 2'd3 : vst1[2:1];                // (mutant: a start reads word 3, not 0)
`elsif GXENG_VCR3_MUT
        wire [1:0] vr2  = vst1 == 4'd0 ? 2'd0 : vst1[2:1];                                // (mutant: a start right after a vertex reads word 3)
`else
        wire [1:0] vr2  = vst1 == 4'd7 ? 2'd0 : vst1[2:1];
`endif
        logic [31:0] vc_q;
        gpu3d_ram #(.W(32), .AW(2), .STYLE("M10K, no_rw_check")) u_vc (.clk, .we(!rst && vp_m && vp_wa[1:0] != 2'd3),
                                           .waddr(vp_wa[1:0]), .wdata(vp_d), .raddr(vr2), .rdata(vc_q));
        always_ff @(posedge clk) vcomp_r <= vc_q;
        assign vcomp = vcomp_r;
`ifndef SYNTHESIS
        // synthesis translate_off
        // the MLAB's read as it was, against the M10K word while the stepper uses it
        logic [31:0] vc_s;
        gpu3d_lram #(.W(32), .AW(2)) s_vc (.clk, .we(!rst && vp_m && vp_wa[1:0] != 2'd3), .waddr(vp_wa[1:0]),
                                           .wdata(vp_d), .raddr(vi[2:1]), .rdata(vc_s));
        always_ff @(posedge clk)
            if (!rst && vp_o3 && vst1 != 4'd0 && vst1 != 4'd7) $error("gpu3d_gxeng VC_M10K: a w word at step %0d", vst1);
        always_ff @(posedge clk)
            if (!rst && vst != 4'd0 && vst != 4'd7 && vcomp != vc_s)
                $error("gpu3d_gxeng VC_M10K: vst %0d: M10K %08x, MLAB %08x", vst, vcomp, vc_s);
        // synthesis translate_on
`endif
    end else if (SMALL) begin : g_vc
        gpu3d_lram #(.W(32), .AW(2)) u_vc (.clk, .we(!rst && vp_m && vp_wa[1:0] != 2'd3), .waddr(vp_wa[1:0]),
                                           .wdata(vp_d), .raddr(vi[2:1]), .rdata(vcomp));
    end else begin : g_vcr
        assign vcomp = vi[2:1] == 2'd0 ? vcx : vi[2:1] == 2'd1 ? vcy : vcz;
    end endgenerate
    wire        vadd  = vi[0];
    wire [32:0] vr    = {vcomp[31], vcomp} + (vadd ? {vw[31], vw} : ~{vw[31], vw}) + {32'd0, !vadd};
    wire [32:0] vnr   = ~vr;
    wire        v_pw  = !vr[32] && vr[31:0] != 32'd0;           // comp > w
    wire        v_ps  = !vr[32] && (vr[31:3] != 29'd0 || vr[2:0] == 3'd7);
    wire        v_nw  = vr[32];                                  // comp < -w
    wire        v_ns  = vr[32] && (vnr[31:3] != 29'd0 || vnr[2:1] == 2'd3);
    wire        vwe   = vst == 4'd7;
    wire [5:0]  vweak_n   = vweak   | (vst != 4'd0 && vst != 4'd7 ? (vadd ? 6'(v_nw) << (3 + vi[2:1]) : 6'(v_pw) << vi[2:1]) : 6'd0);
    wire [5:0]  vstrong_n = vstrong | (vst != 4'd0 && vst != 4'd7 ? (vadd ? 6'(v_ns) << (3 + vi[2:1]) : (vi[2:1] == 2'd2 ? 6'd0 : 6'(v_ps) << vi[2:1])) : 6'd0);
`ifndef SYNTHESIS
    // synthesis translate_off
    // an outcode read of the group whose outcodes are still being computed (ready 8 clocks after its w word)
    always_ff @(posedge clk)
        if (!rst && (od.xs[XS_VOCW] || od.xs[XS_VOCS]) && vst != 4'd0 && xr1[8:4] == vg)
            $error("gpu3d_gxeng: outcodes of group %0d read before they are ready", vg);
    // synthesis translate_on
`endif
    // The outcode table u_voc is read only through XS = VOCW / VOCS. With PU no reachable control-store word
    // selects them: the polygon unit keeps groups 0..3's outcodes itself (oc, below), CULLOK is not assembled,
    // and OCVH (ucode.py) has no caller (asm.py's reachability from RESET, the handler table and the fixed
    // entries over the uf, up1 and up2 images: only OCVH's two words are unreached, and VOCW / VOCS appear in no
    // other word). So with PU the table is not built and qv is 0 (1 M10K; docs/plan-next.md "RC12b 3D room")
    generate if (!PU) begin : g_voc
        gpu3d_ram #(.W(12), .AW(5), .STYLE(VOC_M10K ? "M10K" : "MLAB")) u_voc (.clk, .we(vwe), .waddr(vg),
                                             .wdata({vstrong & {6{vok}}, vweak}), .raddr(xr1[8:4]), .rdata(qv));
    end else begin : g_novoc
        assign qv = 12'd0;
`ifndef SYNTHESIS
        // synthesis translate_off
        always_ff @(posedge clk)
            if (!rst && (od.xs[XS_VOCW] || od.xs[XS_VOCS]))
                $error("gpu3d_gxeng: VOCW/VOCS executed with PU (u_voc is not built; upc %03x)", upc);
        // synthesis translate_on
`endif
    end endgenerate
    always_ff @(posedge clk) begin
        if (rst) vsq <= 3'd0;
        else begin
            vsq <= vst_n[2:0];
            if (vst != 4'd0) begin
                vweak <= vweak_n; vstrong <= vstrong_n;
            end
            if (vp_m) case (vp_wa[1:0])
                2'd0: begin if (!SMALL) vcx <= vp_d; vg29[0] <= g29(vp_d); end
                2'd1: begin if (!SMALL) vcy <= vp_d; vg29[1] <= g29(vp_d); end
                2'd2: begin if (!SMALL) vcz <= vp_d; vg29[2] <= g29(vp_d); end
                default: begin
                    vw <= vp_d; vg <= vp_wa[8:4]; vweak <= 6'd0; vstrong <= 6'd0;
                    vok <= (SMALL ? &vg29 : g29(vcx) && g29(vcy) && g29(vcz)) && g29(vp_d);
                end
            endcase
        end
    end

    // GX_PAR TEST: the test results' words shadowed from the register-file writes; gpu3d_geom serves POS_TEST and
    // VEC_TEST reads from them once no test is in flight (its tpend), without the engine's MMIO service
    // a3 (docs/gx-area-map.md): the six words in an MLAB (8 x 32; POSTEST is 8-aligned), read by gpu3d_geom's word
    // address, in place of 192 registers and geom's word mux. The reset no longer clears them: the reset microcode's
    // register-file clear (RCLR, 0x000-0x3FF) writes them 0 through the same snoop before any command runs
    generate if (PTEST) begin : g_tres
        wire tw = rf_we && rf_wa[10:3] == PX_A_POSTEST[10:3] && rf_wa[2:0] < 3'd6;
`ifdef GXENG_A3_MUT
        gpu3d_lram #(.W(32), .AW(3)) u_tst (.clk, .we(tw), .waddr(rf_wa[2:0] + 3'd1), .wdata(rf_wd), .raddr(tst_ra), .rdata(tst_q));   // (mutant: word + 1)
`else
        // (an M10K, read synchronously: gpu3d_geom holds tst_ra from the read's request and takes the word a clock or
        // more later, once tpend is 0; its a3 check compares every word taken with the registers it replaced)
        gpu3d_lram #(.W(32), .AW(3), .SY(1'b1)) u_tst (.clk, .we(tw), .waddr(rf_wa[2:0]), .wdata(rf_wd), .raddr(tst_ra), .rdata(tst_q));
`endif
`ifndef SYNTHESIS
        // synthesis translate_off
        // the registers it replaces, read the same way: equal whenever gpu3d_geom takes the word (dbg_tst_chk)
        logic [191:0] tst_res;
        always_ff @(posedge clk)
            if (rst) tst_res <= '0;
            else for (int k = 0; k < 6; k++) if (rf_we && rf_wa == PX_A_POSTEST + 11'(k)) tst_res[32 * k +: 32] <= rf_wd;
        wire [31:0] tst_old = tst_res[32 * tst_ra +: 32];
        // synthesis translate_on
`endif
    end else begin : g_notres
        assign tst_q = '0;
    end endgenerate

    // ------------------------------------------------------------------
    // PU: the polygon unit (docs/geometry-redesign.md "Polygon unit"; ucode.py PU). It keeps what the
    // microcode's VADV and SVSUB kept in the register file: VertexNumInPoly (vn), the slot order (s: slot ->
    // vertex group 0..3, TempVertexBuffer's swaps), NumConsecutivePolygons' parity (nc), with PolygonMode and
    // the last strip polygon's reuse flag snooped from the register-file writes (BEGIN, PREJ, COMMIT; the
    // reset's SLOT words). The transform's last instruction steps it (jc PSTEP): a completed polygon latches
    // its slots as SubmitPolygon sees them (pl: SVSUB's rotation before the call) and takes the rotation after
    // it at once. The outcodes of groups 0..3 are kept as the outcode unit writes them (u_voc's words); the
    // polygon's list (CULLOK: slots 0..3, or groups 4 and 5 then slots 2, 3 when the last strip polygon left its
    // two vertices there) gives OCM, SA and the trivial reject. Registers for the microcode (pu_q): 0-3 LA,
    // 4 LN, 5 CS, 6 OCM, 7 SA, 8 NCONS, 9 the next vertex's group (ucode.py PU_*)
    // ------------------------------------------------------------------
    generate if (PU) begin : g_pu
        logic [1:0]  pm, vn;
        logic        nc, lr, cs;
        logic [1:0]  s [4];
        logic [2:0]  pl [4];                            // the microcode's polygon's list groups (SPLIT: 0-7)
        // registers, not RAM: with SPLIT's 8 groups Quartus rebuilt the 4 read ports (oc[pl[k]]) from the registers as
        // 4 AUTO 8x12 RAMs in M10K, 309 of the device's 308 (#3577), whether declared with ramstyle "logic" (#3584) or
        // packed (#3595). With SPLIT they clear at reset (below), which a RAM cannot: a group's outcodes are always
        // written by its vertex before a polygon's list reads them, so the clear is never seen
        logic [7:0][11:0] oc;
        // SPLIT: the vertices' groups, held until the microcode's polygon jobs that read them end. Separate polygons: a
        // free group of 0-7 (busy), freed when its polygon's job ends; only a polygon's completing vertex
        // may take 6 or 7, so no open vertex is there when a stop runs (BOX_TEST's corners are groups 6-7). Strips: a
        // ring of groups 0-3, freed in order (a job frees its oldest vertex, a quad strip's two oldest; a strip's last
        // groups at BEGIN, which drains): its last vertices stay open across stops, and groups 4-5 are the clip's copies
        // of its reused pair (COPYV, in a job). The slots keep their rotation (SVSUB); each names its vertex's group
        logic [7:0]  busy;                  // separate polygons: the groups in use
        logic [7:0]  fmask;                 // ... the ones a job ending this clock frees (the choice below sees them free:
                                            // the dispatch takes a stopped vertex's group, X1, in the job's last DISP)
        logic [2:0]  rt;                    // strips: the ring's next group
        logic [3:0]  rn;                    // strips: its groups in use (the open polygon's and those of the jobs to come)
        logic [2:0]  sg [4];                // the slots' groups
        logic [2:0]  pcq [4];               // the groups each polygon handed on frees, oldest first
        logic [1:0]  pqr, pqw;
        // the microcode runs a polygon job (simulation only: the checks below). A job's end (je: the DISP at SUBPR)
        // always follows its start: SUBP's only predecessors are the transforms' jc PSTEP (taken: pu_step with
        // pu_done), SUBPR is reached only as the return of SUBP's call or of a token's DISP (which pushes it), and with
        // SPLIT every job's groups are the ring's; so the frees take je alone (no bvalid, bring flags in the hardware)
        logic        bvalid;
        logic        jnc;                   // the job's NumConsecutivePolygons parity (as at its step)
        logic        s_tp_d;                // a polygon token's DISP was last clock
        always_ff @(posedge clk) s_tp_d <= !rst && s_tp;
        // PU_CM: the words COMMIT reads, snooped as they are written (the list's first four groups, LN, CS, POOL), and its
        // decisions (below)
        logic [4:0]  cm_la [4];
        logic [3:0]  cm_ln;
        logic [1:0]  cm_cs;
        logic        cm_pmv;                // POOL moved past the first clip group: the clip took new vertices
        logic [12:0] cm_nvln;               // NV + LN (pu PU_NVLN), a clock after either moves
        logic        cm_reuse;              // the next strip polygon reuses two of this one's vertices (LSREUSE)
        logic [4:0]  cm_p0, cm_p1;          // ... their groups (SLOT 4, 5)
        wire         rg = SP;               // the ring is in use
        // VREF: the reused pair's list words (SLOT 4 and 5: references, or groups 4 and 5 as COPYV leaves them)
        // Kept as their groups (bits 8:4): the words are read only with clipstart 1 (pu_q's LA 0, 1), and LSREUSE is
        // set to 1 only by COMMIT's CMEND right after it writes SLOT 4 and 5 from T and T + 1, list words (LA), which
        // are group addresses 0x200 + 16 g (gpu3d_gxfu snoops them as wd[8:4] too); the reset's RCLR zeros come with
        // LSREUSE 0. A simulation check compares the full words wherever they are read
        logic [4:0]  r45g [2];
        logic [10:0] r45 [2];
        always_comb for (int k = 0; k < 2; k++) r45[k] = {2'b01, r45g[k], 4'd0};
        always_ff @(posedge clk)
            if (rst) begin r45g[0] <= 5'd4; r45g[1] <= 5'd5; end
            else if (CMX && cm_o) begin if (cm_reuse) begin r45g[0] <= cm_p0; r45g[1] <= cm_p1; end end   // PU_CM: COMMIT's
`ifdef GXENG_R45_MUT
            else if (rf_we && rf_wa == PU_A_SLOT + 11'd4) r45g[0] <= rf_wd[9:5];        // (mutant: the group one bit off)
`else
            else if (rf_we && rf_wa == PU_A_SLOT + 11'd4) r45g[0] <= rf_wd[8:4];
`endif
            else if (rf_we && rf_wa == PU_A_SLOT + 11'd5) r45g[1] <= rf_wd[8:4];
`ifndef SYNTHESIS
        // synthesis translate_off
        logic [10:0] r45s [2];
        always_ff @(posedge clk) begin
            if (rst) begin r45s[0] <= 11'h240; r45s[1] <= 11'h250; end
            else if (CMX && cm_o) begin if (cm_reuse) begin r45s[0] <= {2'b01, cm_p0, 4'd0}; r45s[1] <= {2'b01, cm_p1, 4'd0}; end end
            else if (rf_we && rf_wa == PU_A_SLOT + 11'd4) r45s[0] <= rf_wd[10:0];
            else if (rf_we && rf_wa == PU_A_SLOT + 11'd5) r45s[1] <= rf_wd[10:0];
            if (!rst && FF && od.xt[5] && cs && t_imm[3:1] == 3'd0 && r45s[t_imm[0]] != r45[t_imm[0]])
                $error("gpu3d_gxeng VREF: SLOT %0d read as %03x, written %03x", 4 + t_imm[0], r45[t_imm[0]], r45s[t_imm[0]]);
        end
        // synthesis translate_on
`endif
`ifndef SYNTHESIS
        // synthesis translate_off
        // VREF: a referenced group is read only while the reuse is pending (the next strip vertex takes the oldest
        // slot; the clip works on copies, NOTRIV)
        always_ff @(posedge clk) if (VREF && !rst && lr && rf_we && rf_wa[10:9] == 2'b01 &&
                                     (rf_wa[10:4] == r45[0][10:4] || rf_wa[10:4] == r45[1][10:4]) &&
                                     !(rf_wa == PU_A_SLOT + 11'd4 || rf_wa == PU_A_SLOT + 11'd5))
            $error("gpu3d_gxeng VREF: a write %03x into a referenced group (r45 %03x %03x, cs %0d, upc %03x)", rf_wa, r45[0], r45[1], cs, upc);
        // synthesis translate_on
`endif
        function automatic [10:0] gb(input [2:0] g);     // a group's base (ucode.py grp)
            gb = 11'h200 + {4'd0, g, 4'd0};
        endfunction
        wire        q4   = pm[0];                          // VLIM 4: quads
        assign pu_done   = vn == (q4 ? 2'd3 : 2'd2);
        // PU_CM: COMMIT's decisions (ucode.py's microcode COMMIT) at its instruction's stage O. This job's parity (jnc)
        // and clipstart hold there: the next token's DISP moves them at the end of that clock at the earliest
        // (the finish unit's copies of the list words: its CS is the job's own from the cull on (ucode.py CSP), CS's value for
        // any polygon that gets to COMMIT; checked below)
        always_comb begin
            for (int k = 0; k < 4; k++) cm_la[k] = fu_lla[5 * k +: 5];
            cm_ln = fu_lln;
`ifdef GXENG_CM_CS_MUT
            cm_cs = 2'd0;                                                       // (mutant: never a reused pair)
`else
            cm_cs = fu_lcs;
`endif
        end
`ifndef SYNTHESIS
        // synthesis translate_off
        logic [1:0] cm_css = 2'd0;
        always_ff @(posedge clk) begin
            if (rf_we && rf_wa == FU_A_CS) cm_css <= rf_wd[1:0];
            if (!rst && cm_o && cm_css != fu_lcs) $error("gpu3d_gxeng PU_CM: CS %0d, the finish unit's %0d", cm_css, fu_lcs);
        end
        // synthesis translate_on
`endif
        always_ff @(posedge clk) begin
            if (rf_we) begin
                if (rf_wa == PU_A_POOL) cm_pmv <= $signed(rf_wd) > $signed({21'd0, PU_POOL0});
            end
`ifdef GXENG_CM_NVLN_MUT
            cm_nvln <= nv_r;                                                    // (mutant: LN left out)
`else
            cm_nvln <= nv_r + 13'(cm_ln);
`endif
        end
        // DS (DS_STRIPCLIP): a polygon the clip took new vertices for shares none
        wire        cm_clpv = DS_STRIPCLIP && cm_pmv;
        wire  [3:0] cm_vlim = q4 ? 4'd4 : 4'd3;
        // NumVertices += LN - CS, and the reused pair's two copies (CS) when the vertex count differs from the last
        // polygon's or the polygon was clipped
`ifdef GXENG_CM_NV_MUT
        assign cm_inc  = cm_ln - {2'd0, cm_cs};                                // (mutant: the reused pair's copies left out)
`else
        assign cm_inc  = cm_ln - {2'd0, cm_cs} + ((cm_ln != cm_vlim || cm_clpv) ? {2'd0, cm_cs} : 4'd0);
`endif
        // strips: the next polygon reuses (3, 2) of a quad strip, (2, 1) of a triangle strip at odd parity, (0, 2) at
        // even, when the polygon kept its vertex count unclipped and both are slot groups (not the clip's)
        wire        cm_par = SP ? jnc : nc;
`ifdef GXENG_CM_PAIR_MUT
        assign cm_p0   = pm[0] ? cm_la[3] : cm_par ? cm_la[0] : cm_la[2];         // (mutant: the parities' pairs swapped)
        assign cm_p1   = pm[0] ? cm_la[2] : cm_par ? cm_la[2] : cm_la[1];
`else
        assign cm_p0   = pm[0] ? cm_la[3] : cm_par ? cm_la[2] : cm_la[0];
        assign cm_p1   = pm[0] ? cm_la[2] : cm_par ? cm_la[1] : cm_la[2];
`endif
`ifdef GXENG_CM_REUSE_MUT
        assign cm_reuse = pm[1] && !cm_clpv && {2'b01, cm_p0, 4'd0} < PU_POOL0 && {2'b01, cm_p1, 4'd0} < PU_POOL0;   // (mutant: a clipped vertex count reused)
`else
        assign cm_reuse = pm[1] && !cm_clpv && cm_ln == cm_vlim && {2'b01, cm_p0, 4'd0} < PU_POOL0 && {2'b01, cm_p1, 4'd0} < PU_POOL0;
`endif
        assign cm_o    = CMX && b_out == 4'(O_NPNV) && b_xsh == 3'd1;
        // SVSUB: triangle strips swap slots 0/1 before an odd polygon (the parity before its toggle), quad strips
        // 2/3; after it, triangle strips hold slots (1, 2, 0) of the order before the swap (either parity), quad
        // strips (3, 2, 1, 0) of the swapped order
        wire        st   = pm == 2'd2, sq = pm == 2'd3;
        logic [1:0] pre [4], post [4];
        always_comb begin
            for (int k = 0; k < 4; k++) pre[k] = s[k];
            if (st && nc) begin pre[0] = s[1]; pre[1] = s[0]; end
            if (sq) begin pre[2] = s[3]; pre[3] = s[2]; end
            for (int k = 0; k < 4; k++) post[k] = pre[k];
            if (st) begin post[0] = s[1]; post[1] = s[2]; post[2] = s[0]; end
            if (sq) begin post[0] = pre[3]; post[1] = pre[2]; post[2] = pre[1]; post[3] = pre[0]; end
        end
        // the stepping vertex's group: a strip's ring's next, or a separate polygon's lowest free one it may take
        wire  [7:0] amask = pu_done ? 8'hFF : 8'h3F;
`ifdef GXENG_SP_RING_MUT
        wire  [7:0] avail = amask & ~(busy & ~fmask & 8'h7F);   // (mutant: group 7 taken while the microcode's job still reads it)
`elsif GXENG_SP_FMASK_MUT
        wire  [7:0] avail = amask & ~busy;                      // (mutant: a stopped vertex's group chosen before its job's free)
`else
        wire  [7:0] avail = amask & ~(busy & ~fmask);
`endif
        // (a completing vertex takes the highest free group, so 6 and 7 go to completing vertices and 0-5 stay for
        // the open ones; an open vertex the lowest)
        logic [2:0] fg_s;
        always_comb begin
            fg_s = 3'd0;
            if (pu_done) begin for (int k = 0; k < 8; k++) if (avail[k]) fg_s = 3'(k); end
            else for (int k = 7; k >= 0; k--) if (avail[k]) fg_s = 3'(k);
        end
        wire  [2:0] g_new = pm[1] ? rt : fg_s;
        // list entry k's group: its slot's (the stepping vertex's slot: its new group), or the slot group
        logic [2:0] eg [4];
        always_comb for (int k = 0; k < 4; k++) eg[k] = rg ? (pre[k] == s[vn] ? g_new : sg[pre[k]]) : {1'b0, pre[k]};
        assign pu_fg = rg ? g_new : {1'b0, s[vn]};
        assign pu_cur = gb(pu_fg);
        assign pu_x1 = gb(eg[0]); assign pu_x2 = gb(eg[1]); assign pu_x3 = gb(eg[2]);
        assign pu_strip = pm[1];
        assign pu_tok = {eg[3], eg[2], eg[1], eg[0]};
        assign pu_tnc = st ? !nc : nc;                          // the parity once this polygon steps
        assign pu_set_ok = pm[1] ? rn < 4'd4 : avail != 8'd0;
        // SPLIT: the front's vertex steps the unit as the transform's PSTEP does; its completed polygon becomes a token
        wire pu_fs = SP && fpop && ff_vtx;
        wire je    = SP && a_nx == NX_DISP && upc == PU_A_SUBP + 11'd1;   // the microcode's polygon job has ended
        always_comb begin
            fmask = 8'd0;
`ifdef GXENG_JE_MUT
            if (je && !pm[1]) for (int k = 0; k < 4; k++) fmask[pl[k]] = 1'b1;                   // (mutant: a triangle's 4th entry freed)
`else
            if (je && !pm[1]) for (int k = 0; k < 4; k++) if (k < 3 || q4) fmask[pl[k]] = 1'b1;
`endif
        end
        // the list's outcodes: entries clipstart..LN - 1 (CULLOK, CR3)
        logic [5:0] ocm, sa;
        logic       fbz;                // every list vertex beyond the far plane (z > w: plain outcode bit 2)
        // SPLIT: the list's groups as a mask over the 8 groups, then each group's outcodes taken under it (OR and AND
        // are the same over a set as over the list, repeats included): 12 eight-way AND-ORs, not 4 x 12 eight-to-one
        // muxes and their 4-way reductions
        logic [7:0] om;
        always_comb begin
            ocm = 6'd0; sa = 6'h3F; om = 8'd0; fbz = 1'b1;
            if (SP) begin
                for (int k = 0; k < 4; k++)
`ifdef GXENG_OCPK_MUT
                    if ((k >= 2 || !cs) && (k < 3 || q4)) om[pl[k] ^ 3'd1] = 1'b1;           // (mutant: the neighbouring group's outcodes)
`elsif GXENG_SP_OM_MUT
                    if (k >= 2 || !cs) om[pl[k]] = 1'b1;                                 // (mutant: a triangle's 4th entry taken)
`else
                    if ((k >= 2 || !cs) && (k < 3 || q4)) om[pl[k]] = 1'b1;
`endif
`ifdef GXENG_FARREJ_MUT
                for (int g = 0; g < 8; g++) if (om[g]) begin ocm = ocm | oc[g][5:0]; sa = sa & oc[g][11:6]; end
                fbz = ocm[2];                                                    // (mutant: a polygon merely crossing far)
`else
                for (int g = 0; g < 8; g++) if (om[g]) begin ocm = ocm | oc[g][5:0]; sa = sa & oc[g][11:6]; fbz = fbz & oc[g][2]; end
`endif
            end else
            for (int k = 0; k < 4; k++)
`ifdef GXENG_OCPK_MUT
                if ((k >= 2 || !cs) && (k < 3 || q4)) begin ocm = ocm | oc[pl[k] ^ 3'd1][5:0]; sa = sa & oc[pl[k] ^ 3'd1][11:6]; fbz = fbz & oc[pl[k] ^ 3'd1][2]; end   // (mutant: the neighbouring group's outcodes)
`else
                if ((k >= 2 || !cs) && (k < 3 || q4)) begin ocm = ocm | oc[pl[k]][5:0]; sa = sa & oc[pl[k]][11:6]; fbz = fbz & oc[pl[k]][2]; end
`endif
        end
        // the trivial reject (PTRIV, clipstart 0): wholly outside one plane by more than the clip's rounding (the strong
        // bits, PU_TRIVM: not z > w), or every vertex beyond the far plane (z > w), which the DS drops whatever POLYGON_ATTR
        // bit 12 says (hidden when crossing far, or clipped to nothing: hwref gxmix r_*_far store no polygon); a
        // polygon only crossing far keeps the bit-12 rule (FARCK, R214)
        assign pu_triv = !cs && ((sa & PU_TRIVM) != 6'd0 || SP && fbz);   // (SPLIT 0 as before)
        always_comb case (t_imm[3:0])
            4'd0:    pu_q = {21'd0, cs ? (VREF ? r45[0] : 11'h240) : gb(pl[0])};
            4'd1:    pu_q = {21'd0, cs ? (VREF ? r45[1] : 11'h250) : gb(pl[1])};
            4'd2:    pu_q = {21'd0, gb(pl[2])};
            4'd3:    pu_q = {21'd0, gb(pl[3])};
            4'd4:    pu_q = q4 ? 32'd4 : 32'd3;
            4'd5:    pu_q = {30'd0, cs, 1'b0};
            4'd6:    pu_q = {26'd0, ocm};
            4'd7:    pu_q = {26'd0, sa};
            4'd8:    pu_q = {31'd0, SP ? jnc : nc};
`ifdef GXENG_CM_NP_MUT
            4'd10:   pu_q = CMX ? {20'd0, np_r - 12'd1} : {21'd0, pu_cur};  // (mutant: NumPolygons one low)
`else
            4'd10:   pu_q = CMX ? {20'd0, np_r} : {21'd0, pu_cur};         // PU_CM: NumPolygons
`endif
            4'd11:   pu_q = CMX ? {19'd0, cm_nvln} : {21'd0, pu_cur};      // PU_CM: NumVertices + LN
            default: pu_q = {21'd0, pu_cur};
        endcase
        always_ff @(posedge clk) begin
            if (pu_step || pu_fs) begin
                if (pu_done) begin
                    vn <= pm[1] ? 2'd2 : 2'd0;
                    if (st) nc <= !nc;
                    for (int k = 0; k < 4; k++) s[k] <= post[k];
                    if (pu_step) begin cs <= lr; for (int k = 0; k < 4; k++) pl[k] <= eg[k]; end
                end else vn <= vn + 2'd1;
            end
            if (SP) begin
                // a polygon token's list at the microcode's DISP (clipstart as COMMIT left it, as at PSTEP)
                // clipstart: LSREUSE as the previous job's COMMIT (or PREJ) leaves it. Its write lands up to two clocks
                // after the instruction, so up to a clock after this DISP (PREJ writes it beside its ret): taken a clock
                // later, with that write (the job reads CS-dependent words from the cull on, >= 10 clocks in)
`ifdef GXENG_SP_CS_MUT
                if (s_tp) cs <= lr;                                     // (mutant: at the DISP, before the write lands)
`else
                if (s_tp_d) cs <= rf_we && rf_wa == PU_A_LSREUSE ? rf_wd[0] : lr;
`endif
                if (s_tp) begin for (int k = 0; k < 4; k++) pl[k] <= tk_grp[3 * k +: 3]; jnc <= tk_nc; end
                if (pu_step && pu_done) jnc <= pu_tnc;
                begin
                    logic al_, fr_, ps_;
                    al_ = rg && (pu_step || pu_fs);                     // a vertex takes the ring's next group
                    ps_ = al_ && pu_done;                               // its polygon is handed on
                    fr_ = je;                                           // the oldest polygon's job has ended: its groups free
                    if (al_) sg[s[vn]] <= g_new;
                    if (al_ && pm[1]) rt <= (rt + 3'd1) & 3'd3;
                    // a separate polygon's job ends: its groups free (the list it was handed); a vertex takes a free one
                    // (the frees are fmask, the same list decode under the same condition: fr_ && !pm[1])
`ifdef GXENG_BUSY_MUT
                    busy <= (busy & ~(fmask & 8'h7F)) | ({8{al_ && !pm[1]}} & (8'd1 << g_new));   // (mutant: group 7 never freed)
`else
                    busy <= (busy & ~fmask) | ({8{al_ && !pm[1]}} & (8'd1 << g_new));
`endif
`ifdef GXENG_SP_FREE_MUT
                    if (ps_) begin pcq[pqw] <= st ? 3'd2 : sq ? 3'd2 : {1'b0, vn} + 3'd1; pqw <= pqw + 2'd1; end   // (mutant: a triangle strip's job frees two: a group one polygon early)
`else
                    if (ps_) begin pcq[pqw] <= st ? 3'd1 : sq ? 3'd2 : {1'b0, vn} + 3'd1; pqw <= pqw + 2'd1; end
`endif
                    if (fr_) pqr <= pqr + 2'd1;
                    rn <= rn + 4'(al_) - (fr_ ? {1'b0, pcq[pqr]} : 4'd0);
                    if (je) bvalid <= 1'b0;
                    if (s_tp || pu_step && pu_done) bvalid <= 1'b1;
                end
`ifdef GXENG_SP_RDBG
                // synthesis translate_off
                if (rg && (pu_step || pu_fs)) $display("RDBG %0d al g%0d vn %0d s %0d%0d%0d%0d slot %0d nc %0d pm %0d rn %0d done %0d %s list %0d%0d%0d%0d", g_sp.ncl, g_new, vn,
                                  s[0], s[1], s[2], s[3], s[vn], nc, pm, rn, pu_done, pu_fs ? "front" : "mcode", eg[0], eg[1], eg[2], eg[3]);
                if (je) $display("RDBG %0d free %0d (rn %0d)", g_sp.ncl, pcq[pqr], rn);
                if (s_tp) $display("RDBG %0d job tok %03x nc %0d lr %0d", g_sp.ncl, tk_grp, tk_nc, lr);
                if (s_tp_d) $display("RDBG %0d   cs %0d r45 %03x %03x pl %0d%0d%0d%0d", g_sp.ncl, rf_we && rf_wa == PU_A_LSREUSE ? rf_wd[0] : lr, r45[0], r45[1], pl[0], pl[1], pl[2], pl[3]);
                if (pu_step && pu_done) $display("RDBG %0d job mcode lr %0d r45 %03x %03x list %0d%0d%0d%0d", g_sp.ncl, lr, r45[0], r45[1], eg[0], eg[1], eg[2], eg[3]);
                if (rf_we && (rf_wa == PU_A_SLOT + 11'd4 || rf_wa == PU_A_SLOT + 11'd5 || rf_wa == PU_A_LSREUSE || rf_wa == PU_A_VNIP || rf_wa == PU_A_PMODE || rf_wa == PU_A_VNIP + 11'd6))
                    $display("RDBG %0d w %03x = %08x upc %03x", g_sp.ncl, rf_wa, rf_wd, upc);
                // synthesis translate_on
`endif
                // reset, and BEGIN (VNIP's write; the front has drained, so no job is left): the ring empty
                if (rst || rf_we && rf_wa == PU_A_VNIP) begin rt <= 3'd0; rn <= 4'd0; pqr <= 2'd0; pqw <= 2'd0; busy <= 8'd0; end
                if (rst) bvalid <= 1'b0;
            end
            if (rf_we) begin
                if (rf_wa == PU_A_PMODE) pm <= rf_wd[1:0];
                if (rf_wa == PU_A_VNIP) vn <= rf_wd[1:0];
                if (rf_wa == PU_A_NCONS) nc <= rf_wd[0];
                if (rf_wa == PU_A_LSREUSE) lr <= rf_wd[0];
                for (int k = 0; k < 4; k++) if (rf_wa == PU_A_SLOT + 11'(k)) s[k] <= rf_wd[5:4];
            end
            if (CMX && cm_o) lr <= cm_reuse;                // PU_CM: LSREUSE
`ifdef GXENG_VOC_MUT
            if (vwe && vg < (SP ? 5'd8 : 5'd4)) oc[vg[2:0]] <= qv;     // (mutant: the unit's outcodes from the table that is gone)
`else
            if (vwe && vg < (SP ? 5'd8 : 5'd4)) oc[vg[2:0]] <= {vstrong & {6{vok}}, vweak};
`endif
            if (SP && rst) oc <= '0;
        end
`ifndef SYNTHESIS
        // synthesis translate_off
        // SPLIT: the ring's groups in use, in allocation order (a model of rt/rn); a microcode write into one of them that
        // is not the vertex being transformed (the step's group, the last few clocks) nor in the running job's list is a
        // clobber (e.g. a BOX_TEST, whose corners are groups 6-7, between a strip's or a polygon's vertices)
        int rq [$];
        int rlast = -1, rage = 99;
        always_ff @(posedge clk) begin
            if (rst || rf_we && rf_wa == PU_A_VNIP) rq.delete();
            else if (SP) begin
                if (je) for (int k = 0; k < int'(pcq[pqr]); k++) void'(rq.pop_front());
                if (rg && (pu_step || pu_fs)) begin rq.push_back(int'(rt)); rlast <= int'(rt); rage <= 0; end
                else if (rage < 99) rage <= rage + 1;
            end
            if (!rst && SP && we_m && wa_m[10:7] == 4'b0100) begin
                automatic int g = int'(wa_m[6:4]);
                automatic bit inl = bvalid && (g == int'(pl[0]) || g == int'(pl[1]) || g == int'(pl[2]) || g == int'(pl[3]));
                foreach (rq[i]) if (rq[i] == g && !inl && !(g == rlast && rage < 6) && !(g == int'(rt)))
                    $error("gpu3d_gxeng SPLIT: a microcode write %03x into ring group %0d in use (upc %03x)", wa_m, g, upc);
            end
        end
        always_ff @(posedge clk) if (!rst && SP && je && !bvalid) $error("gpu3d_gxeng SPLIT: a polygon job's end with no job started");
        // a vertex's new group must not be one the running job's list holds
        always_ff @(posedge clk) if (!rst && SP && rg && (pu_step || pu_fs) && bvalid && !pu_step)
            for (int k = 0; k < 4; k++) if ((k < 3 || q4) && g_new == pl[k] && !fmask[g_new])
                $error("gpu3d_gxeng SPLIT: a vertex given group %0d, entry %0d of the running job's list (pm %0d)", g_new, k, pm);
        always_ff @(posedge clk) if (!rst) begin
            // the trivial reject reads every list vertex's outcodes: the last vertex's must be written
            if (a_nx == NX_JC && a_cond == C_PTRIV && vst != 4'd0 &&
                (!SP || vg < 5'd8 && (vg[2:0] == pl[0] || vg[2:0] == pl[1] || vg[2:0] == pl[2] || q4 && vg[2:0] == pl[3])))
                $error("gpu3d_gxeng PU: PTRIV while the outcode unit works (group %0d)", vg);
            if (pu_step && rf_we && (rf_wa == PU_A_PMODE || rf_wa == PU_A_VNIP || rf_wa == PU_A_NCONS ||
                                     rf_wa == PU_A_LSREUSE || (rf_wa >= PU_A_SLOT && rf_wa < PU_A_SLOT + 11'd4)))
                $error("gpu3d_gxeng PU: a step with a write to %03x", rf_wa);
            if ((ff_vtx && pop || pu_step && pu_done) && (a_xop == X_SETX || a_xop == X_SETXI || a_xop == X_ADDX || a_xop == X_MOVX))
                $error("gpu3d_gxeng PU: an index register set beside the unit's (upc %03x)", upc);
            if (rf_we && rf_wa >= PU_A_SLOT && rf_wa < PU_A_SLOT + 11'd4 && rf_wd != 32'(gb(rf_wd[5:4])) && rf_wd != 32'd0)
                $error("gpu3d_gxeng PU: SLOT word %08x", rf_wd);
            if (rf_we && rf_wa == PU_A_VNIP && rf_wd != 32'd0) $error("gpu3d_gxeng PU: VNIP word %08x", rf_wd);
            // PU_CM: the snooped list words are group bases (or 0, the reset's clear); nothing else writes what the commit decides beside it; the
            // NV + LN register has caught up when it is read
            if (CMX && rf_we && rf_wa >= FU_A_LA && rf_wa < FU_A_LA + 11'd4 && (rf_wd[31:9] != 23'd1 || rf_wd[3:0] != 4'd0) && rf_wd != 32'd0)
                $error("gpu3d_gxeng PU_CM: LA word %08x (upc %03x)", rf_wd, upc);
            if (CMX && cm_o && (rf_we && (rf_wa == PU_A_LSREUSE || rf_wa == PU_A_SLOT + 11'd4 || rf_wa == PU_A_SLOT + 11'd5 ||
                                          rf_wa == FU_A_LN || rf_wa == FU_A_CS || rf_wa == PU_A_POOL ||
                                          rf_wa >= FU_A_LA && rf_wa < FU_A_LA + 11'd4) || out_m == O_NPNV))
                $error("gpu3d_gxeng PU_CM: a write to %03x (out %0d) beside the commit", rf_wa, out_m);
            if (CMX && cm_o && cm_ln < {2'd0, cm_cs}) $error("gpu3d_gxeng PU_CM: LN %0d below CS %0d", cm_ln, cm_cs);
            if (CMX && od.xt[5] && t_imm[3:0] == 4'd11 && cm_nvln != nv_r + 13'(cm_ln))
                $error("gpu3d_gxeng PU_CM: NV + LN read a clock early (upc %03x)", upc);
        end
        // synthesis translate_on
`endif
    end else begin : g_nopu
        assign pu_done = 1'b0; assign pu_triv = 1'b0; assign pu_q = '0;
        assign pu_cur = '0; assign pu_x1 = '0; assign pu_x2 = '0; assign pu_x3 = '0;
        assign pu_strip = 1'b0; assign pu_set_ok = 1'b0; assign pu_tok = '0; assign pu_fg = '0; assign pu_tnc = 1'b0;
        assign cm_o = 1'b0; assign cm_inc = '0;
    end endgenerate

    // divider: the accumulator (or its low 32 bits) over Y
    gpu3d_gxdiv #(.SMALL(SMALL), .R4(DIV_R4), .P2X(DIV_P2X)) u_div (.clk, .clk2(clk_2x), .rst, .start(b_div != DIV_NONE || fu_ds), .qb(fu_ds ? fu_dqb : b_dqb),
                       .num(fu_ds ? fu_dnum : b_div == DIV_D32 ? {32'd0, acc[31:0]} : acc), .den(fu_ds ? fu_dden : yo),
                       .busy(div_busy), .q(div_q));

    // ------------------------------------------------------------------
    // A: accumulator
    // ------------------------------------------------------------------
    // one adder: acc + pr, acc - pr, or acc + the low 20 bits of pr
    wire        acc_sub = acc_a == ACC_SUB;
    wire [63:0] acc_opd = (acc_a == ACC_ADDM) ? {44'd0, pr[19:0]} : pr;
    // SMALL: the loads too (0 + pr), so the register takes only the sum, with a clock enable
    // (no hold/load/sum mux in front of it: #1685 64 LEs; docs/space-cg.md)
    wire        acc_vl  = acc_a == ACC_VLD || acc_a == ACC_VLDT;
    wire        acc_ld  = acc_a == ACC_LD || acc_vl;
    wire        acc_en  = acc_a == ACC_LD || acc_a == ACC_ADD || acc_a == ACC_SUB || acc_a == ACC_ADDM ||
                          (FF && (acc_vl || acc_a == ACC_VADD));
    wire [63:0] acc_sum = (acc_ld ? 64'd0 : acc) + (acc_sub ? ~acc_opd : acc_opd) + {63'd0, acc_sub};
    // a4 (docs/gx-area-map.md; FF with LUNIT, whose image has no ADDM): the scalar MAC's product and accumulator in its
    // three DSP blocks. MA = Ah 2^16 + Al (Al the low half zero-extended), MB (negated for SUB: acc - A B = acc + A (-B),
    // 33 bits) = Bh 2^16 + Bl. Three block accumulators step in M from the operand registers (as a1x's lanes): a32 the sum
    // of Ah Bh, a16 of Ah Bl + Al Bh (one block, two products), a0 of Al Bl; LD/VLD/VLDT load, ADD/SUB/VADD accumulate.
    // acc is (a32 << 32) + (a16 << 16) + a0 registered in A, the clock the soft accumulator took its sum: the same value
    // at the same clock. The loads add the preload constant 2^63 (gpu3d_lmac): above a32's and a16's kept bits, and
    // bit 63 of a0's, so the sum's bit 63 is flipped back
    localparam bit A4 = SMALL && FF && LUNIT;
    generate if (A4) begin : g_a4
        wire        sub_o = b_acc == 3'(ACC_SUB);
        // FUA4: a unit product's operands go in with mo (the microcode's MAC is idle then: g_fu's check), loaded the
        // clock after (fu_l), its low word out of the blocks the clock after that, as the unit's own multiplier had it
        wire        fu_in = FUA4 && fu_mo;
        logic       fu_l, qmc;
        always_ff @(posedge clk) fu_l <= !rst && fu_in;
        wire        a_ld  = acc_m == 3'(ACC_LD) || acc_m == 3'(ACC_VLD) || acc_m == 3'(ACC_VLDT) || fu_l;
        wire        a_en  = !rst && (a_ld || acc_m == 3'(ACC_ADD) || acc_m == 3'(ACC_SUB) || acc_m == 3'(ACC_VADD));
        // one adder: the unit's operand or MB, negated for SUB as (MB ^ s) + s, the select and the inversion in the adder's
        // operand (no mux after a negation)
`ifdef GXENG_NB_MUT
        wire        nb_c  = 1'b0;                                       // (mutant: SUB's +1 dropped)
`else
        wire        nb_c  = !fu_in && sub_o;
`endif
        wire [32:0] nb    = (fu_in ? {24'd0, fu_mb} : {mb_n[31], mb_n} ^ {33{sub_o}}) + {32'd0, nb_c};
        wire [16:0] bh    = nb[32:16];
`ifdef GXENG_A4_MUT
        wire [16:0] bl    = {nb[15], nb[15:0]};     // (mutant: Bl sign-extended)
`else
        wire [16:0] bl    = {1'b0, nb[15:0]};
`endif
        wire [16:0] al    = {1'b0, fu_in ? fu_ma[15:0] : ma_n[15:0]};
        wire [15:0] ah    = fu_in ? fu_ma[31:16] : ma_n[31:16];
        logic [31:0] a32;
        logic [47:0] a16;
        logic [63:0] a0;
        // (A 20 bits wide, past the 18x19 modes, so a32 and a0 each get a 27x27 block with its accumulator, as a1x's lanes:
        // #2356 with 16/17 bits packed them as two independent 18x18 with the accumulators in logic)
        gpu3d_lmac  #(.WA(20), .WB(17), .WR(32)) u_m32 (.clk, .a(20'($signed(ah))), .b(bh), .en(a_en), .ld(a_ld), .q(a32));
        gpu3d_lmac2 #(.WA(17), .WB(17), .WR(48)) u_m16 (.clk, .a0(17'($signed(ah))), .b0(bl), .a1(al), .b1(bh), .en(a_en), .ld(a_ld), .q(a16));
        gpu3d_lmac  #(.WA(20), .WB(17), .WR(64)) u_m0  (.clk, .a({3'd0, al}), .b(bl), .en(a_en), .ld(a_ld), .q(a0));
        // qmc: the blocks hold the microcode's sum (updated with them); acc keeps the microcode's value while they hold a
        // unit product, so the microcode never sees one (the soft accumulator check below holds either way)
        always_ff @(posedge clk) qmc <= rst ? 1'b1 : a_en ? !fu_l : qmc;
        wire [63:0] a4_sum = {a32, 32'd0} + {a16, 16'd0} + a0;
        always_ff @(posedge clk) if (!FUA4 || qmc) acc <= a4_sum ^ 64'h8000_0000_0000_0000;
`ifdef GXFU_A4_MUT
        assign a4_fpr = {a16[15:0], 16'd0};                         // (mutant: the Al Bl term dropped)
`elsif GXENG_FPR_MUT
        assign a4_fpr = a4_sum[32:1];                               // (mutant: the sum's word one bit up)
`else
        // a0 + (a16 << 16) mod 2^32 is the low word of acc's sum (a32 starts at bit 32): no adder of its own
        assign a4_fpr = a4_sum[31:0];
`endif
        assign a4_fq = FUA4 && !qmc;
`ifndef SYNTHESIS
        // synthesis translate_off
        // the soft accumulator it replaces, beside it; equal at every clock after the first load
        logic signed [63:0] acc_s;
        logic a4_seen = 1'b0;
        wire [63:0] acc_sum_s = (acc_ld ? 64'd0 : acc_s) + (acc_sub ? ~acc_opd : acc_opd) + {63'd0, acc_sub};
        always_ff @(posedge clk) begin
            if (acc_en) acc_s <= acc_sum_s;
            if (acc_en && acc_ld) a4_seen <= 1'b1;
            if (!rst && acc_a == ACC_ADDM) $error("gpu3d_gxeng a4: ADDM in an image built for the DSP accumulator");
            if (!rst && a4_seen && acc != acc_s) $error("gpu3d_gxeng a4: acc %016x, soft %016x (upc %03x)", acc, acc_s, upc);
        end
        // synthesis translate_on
`endif
    end else begin : g_soft
    assign a4_fpr = '0; assign a4_fq = 1'b0;
    always_ff @(posedge clk) begin
        if (SMALL) begin
            if (acc_en) acc <= acc_sum;
        end else case (acc_a)
            ACC_LD:   acc <= pr;
            ACC_VLD, ACC_VLDT: if (FF) acc <= pr;
            ACC_VADD: if (FF) acc <= acc + pr;
            ACC_ADD:  acc <= acc + pr;
            ACC_SUB:  acc <= acc - pr;
            ACC_ADDM: acc <= acc + {44'd0, pr[19:0]};
            default: ;
        endcase
    end
    end endgenerate
    always_ff @(posedge clk) begin
        a63 <= acc[63];
        az <= acc == 64'sd0;
        nfit <= acc[63:31] != {33{acc[63]}};
    end


    // ------------------------------------------------------------------
    // SPLIT: the hardwired vertex front (engine31 step 2)
    // ------------------------------------------------------------------
    generate if (SP) begin : g_sp
        // ---- the head entry's kind, as the front sees it
        wire k_col = !mp && e_hidx == FF_HCOLOR;
        wire k_tex = !mp && e_hidx == FF_HTEXC;
        wire k_nrm = !mp && e_hidx == LU_HNORMAL;
        wire k_vtx = ff_isv;                                       // (VTX_16's first parameter too: the front collects it)
        // TEXIMAGE_PARAM, PLTT_BASE, POLYGON_ATTR: tokens for the microcode (POLYGON_ATTR writes only PATTR, which only
        // BEGIN reads, and BEGIN stops the front)
        wire k_tok = !mp && (e_hidx == 6'd23 || e_hidx == 6'd24 || e_hidx == 6'd25);
        wire k_nop = !mp && (e_hidx == 6'd0 || e_hidx == 6'd32);   // NOP, END_VTXS
        // anything else, and these in a mode the front leaves to the microcode, stop the front
`ifdef GXENG_SP_NOSTRIP
        wire bar = !(k_col || k_tex || k_nrm || k_vtx || k_tok || k_nop) || (k_tex && at_m[1]) || (k_nrm && at_m == 2'd2) ||
                   (k_vtx && (pu_strip || at_m == 2'd3 || dirty));      // (simulation A/B only: strips to the microcode)
`else
        wire bar = !(k_col || k_tex || k_nrm || k_vtx || k_tok || k_nop) || (k_tex && at_m[1]) || (k_nrm && at_m == 2'd2) ||
                   (k_vtx && (at_m == 2'd3 || dirty));
`endif
        // ---- the transform: hc 1 the clock after the vertex's pop, 2..5 its four lane steps (rows 0-3 times CurVertex x,
        // y, z and 0x1000, as SV1), 7..10 its lanes read (x on lane 0', y, z, w); the latches taken at 2
        logic [3:0]  hc;
        logic [2:0]  hg;                    // its group
        logic        htag;                  // it completes a polygon (its w word carries the tag)
        logic [4:0]  sc1, sc2;
        // ---- the write queue (16 x 40 MLAB, two): {tag, group, word, data}; the address is the group's word (ga), and
        // words 0-3 are the position (its x, y, z, w)
        logic [3:0]  wr, wd_p;
        logic [4:0]  wc;
        logic        tp_v;                  // a polygon token queued but not ready (its vertex in flight)
        logic [2:0]  tp_a;                  // its queue entry
        // ---- the token queue (8 x 39 MLAB): {polygon, handler, parameter (a polygon's groups in its low 12 bits)}
        logic [2:0]  qr, qw;
        logic [3:0]  qc;
        wire  [38:0] qh;
        assign q_ne = qc != 4'd0;
        assign tk_poly = qh[38]; assign tk_hidx = qh[37:32]; assign tk_par = qh[31:0]; assign tk_grp = qh[11:0]; assign tk_nc = qh[12];
        wire ready = k_col ? !lu_busy :
`ifdef GXENG_SP_TEXL_MUT
                     k_tex ? (at_m == 2'd0 || hc == 4'd0 || hc >= 4'd6) :   // (mutant: a raw TEXCOORD's latch before the vertex's T words are queued)
`else
                     // a TEXCOORD's latch (mode 0: two clocks after its pop; mode 1: the sequence's capture) comes after the
                     // vertex in transform has queued its T words (hc 5, 6); mode 1's lane steps after the transform's (hc 2..5)
                     k_tex ? (hc == 4'd0 || hc >= (at_m == 2'd0 ? 4'd5 : 4'd6)) :
`endif
                     k_nrm ? !lu_busy :
`ifdef GXENG_SP_LU_MUT
                     k_vtx ? (hc == 4'd0 && wc <= 5'd7 || hc == 4'd10 && wc <= 5'd6) && !ff_cvb && pu_set_ok && !(pu_done && !mp && (tp_v || qc >= 4'd7)) :   // (mutant: no wait for the lighting unit)
`else
                     // (the queue takes the vertex's nine words with no drain promised: at most 7 waiting at its pop, 6 at
                     // hc 10, where the last vertex's w word goes in that clock)
                     k_vtx ? (hc == 4'd0 && wc <= 5'd7 || hc == 4'd10 && wc <= 5'd6) && !lu_busy && !ff_cvb && pu_set_ok &&
                             !((!mp || mp_last) && pu_done && (tp_v || qc >= 4'd7)) &&
                             !(mp && !pc_ok) :
`endif
                     k_tok ? qc < 4'd7 :
                     1'b1;
        // the microcode runs a command it popped: the front waits until it is back at a dispatch (DISP)
        logic mbusy;
        always_ff @(posedge clk)
            if (rst) mbusy <= 1'b0;
            else if (pop && (!mp || mp_last)) mbusy <= 1'b1;
`ifndef GXENG_SP_MMIO_MUT
            // a matrix or test read (MMIO, from NOENT): the front waits as for a stop, since its CLIPUPD runs on the lanes
            // (MS's CLIPL) and writes lane rows (CLIP, S12) the front's TEXCOORD and transform use; entries can arrive meanwhile
            else if (a_nx == NX_JC && a_cond == C_MREQ && cond) mbusy <= 1'b1;
`endif
            else if (a_nx == NX_DISP) mbusy <= 1'b0;
`ifdef GXENG_SP_DRAIN_MUT
        assign fpop = ev_q && !bar && ready && !(tx_hold && (k_tex || tx_k == 3'd1 || k_vtx && tx_k < 3'd4));   // (mutant: the front runs on beside the microcode's command)
`else
        assign fpop = ev_q && !bar && ready && !(tx_hold && (k_tex || tx_k == 3'd1 || k_vtx && tx_k < 3'd4)) && !mbusy;
`endif
        assign sp_drained = hc == 4'd0 && wc == 5'd0 && !f_w && tx_k == 3'd0 && !lu_busy && vst == 4'd0 && !tp_v && !tw_busy &&
                            pc_v == 2'd0;
        // BOX_TEST writes groups 6-7 (its corners, BOXV), whose beat words the finish unit's store copies: it waits
        // for a background phase 1 to end (the last polygon's completing vertex may be in group 6 or 7). So do POS_TEST
        // and VEC_TEST: their results (POSTEST, 0x278..0x27D) are group 7's words 8-13, FX, FY, W1 and W2 among them
        // (sim/gpu3d/gxdir_gen.py gxdir_testw: with the store refusing records the beats outlast COMMIT and the test)
`ifdef GXENG_SP_BOX_MUT
        wire box_w = 1'b0;                                  // (mutant: BOX_TEST beside a background phase 1)
`elsif GXENG_SP_TESTW_MUT
        wire box_w = e_hidx == PX_HBOX && fu_bgb;          // (mutant: POS_TEST and VEC_TEST beside a background phase 1)
`else
        wire box_w = (e_hidx == PX_HBOX || e_hidx == PX_HPOS || e_hidx == PX_HVEC) && fu_bgb;   // (their first entry, as their others, carries mp)
`endif
`ifdef GXENG_SP_DRAIN_MUT
        assign sp_bar = ev_q && bar && !q_ne;              // (mutant: a stop popped before the front has drained)
`else
        assign sp_bar = ev_q && bar && sp_drained && !q_ne && !box_w;
`endif
        always_ff @(posedge clk) if (popu) Pf <= e_data[31:0];
        // ---- lane steps: the transform's (hc 2..5) or the TEXCOORD sequence's (tx_on, lanes 0' and 1)
        wire hl = hc >= 4'd2 && hc <= 4'd5;
        assign hs_row = 3'(hc - 4'd2);
        assign f_lo = hl || tx_on;
        assign f_mb = tx_on ? tx_mb[15:0] : mb3_s;
        always_ff @(posedge clk) begin
            f_lm  <= !rst && f_lo;
            f_ldm <= tx_on ? tx_k == 3'd1 : hc == 4'd2;
            f_enm <= tx_on ? 4'b0011 : 4'b1111;
        end
        // a NORMAL needs no wait for a stop's writes in this image: no dispatch word writes a word the lighting unit snoops,
        // nor the word before one the light mask (tools/gxasm/luq.py checks the image; gpu3d_gxlight checks every start)
        assign lu_quiet = CMX;
        assign f_rl = 2'(hc - 4'd7);
        assign f_rd = hc >= 4'd7 && hc <= 4'd10;
        // ---- what the transform queues (one word a clock, hc 2..10)
        logic        wq_we;
        logic [39:0] wq_d;
        function automatic [10:0] ga(input [2:0] g, input int w);
            return 11'h200 + {4'd0, g, 4'(w)};
        endfunction
        always_comb begin
            wq_we = hc >= 4'd2 && hc <= 4'd10; wq_d = '0;
            case (hc)
                4'd2:    wq_d = {1'b0, hg, 4'd4, {15'd0, g_ff.at_c[0], 12'hFFF}};
                4'd3:    wq_d = {1'b0, hg, 4'd5, {15'd0, sc1, 12'hFFF}};
                4'd4:    wq_d = {1'b0, hg, 4'd6, {15'd0, sc2, 12'hFFF}};
                4'd5:    wq_d = {1'b0, hg, 4'd8, {{16{g_ff.at_t[0][15]}}, g_ff.at_t[0]}};
                4'd6:    wq_d = {1'b0, hg, 4'd9, {{16{g_ff.at_t[1][15]}}, g_ff.at_t[1]}};
                4'd10:   wq_d = {htag, hg, 4'(hc - 4'd7), f_rsum[43:12]};
                default: wq_d = {1'b0, hg, 4'(hc - 4'd7), f_rsum[43:12]};
            endcase
        end
        wire [39:0] wq_h;
        gpu3d_lram #(.W(40), .AW(4)) u_wq (.clk, .we(wq_we), .waddr(wr), .wdata(wq_d), .raddr(wd_p), .rdata(wq_h));
        wire [2:0]  wq_g = wq_h[38:36];
        wire [3:0]  wq_w = wq_h[35:32];
`ifdef GXENG_SP_WQ40_MUT
        wire        wq_p = wq_w == 4'd0;                                       // (mutant: only x as a position word)
`else
        wire        wq_p = wq_w[3:2] == 2'd0;                                  // a position word (to the outcode unit)
`endif
        // a word goes to the register file in the clock after it is chosen: chosen when the microcode does not write then
        // (we_o) and the lighting unit's writes are not due; a position x word waits for the outcode unit to be idle
`ifdef GXENG_LU2_MUT
        wire fgo = wc != 5'd0 && (W2X || !we_o && !lu_fin) && !(wq_p && wq_w[1:0] == 2'd0 && vst_n != 4'd0) && !tw_busy;   // (mutant: beside the unit's writes)
`else
        wire fgo = wc != 5'd0 && (W2X ? !(LU2 && lu_fin) : !we_o && !lu_fin) && !(wq_p && wq_w[1:0] == 2'd0 && vst_n != 4'd0) && !tw_busy;
`endif
        // ---- VTX_16's parameters as the microcode's dispatch collects them (PARAM + its count, pi: 0 and 1, or on
        // from a command a malformed stream cut short): a later stop's handler may read them (POS_TEST, BOX_TEST and
        // VTX_16 itself read PARAM words). Two pending words (a word of the same index replaces its pending one), written
        // in otherwise free slots after the queue; a stop waits until they are in, a third index until a slot frees
        logic [1:0]  pc_v;
        logic [4:0]  pc_i [2];
        logic [31:0] pc_d [2];
        wire         pc_k = !pc_v[0];                       // the slot written next
`ifdef GXENG_W2_TW_MUT
        wire         pcgo = pc_v != 2'd0 && (W2X || !we_o && !lu_fin) && !fgo && !twgo;   // (mutant: beside the microcode's writes)
`else
        wire         pcgo = pc_v != 2'd0 && !we_o && !lu_fin && !fgo && !twgo;
`endif
        wire         pc_m0 = pc_v[0] && pc_i[0] == pi, pc_m1 = pc_v[1] && pc_i[1] == pi;
        wire         pc_s = pc_m0 ? 1'b0 : pc_m1 ? 1'b1 : pc_v[0];   // the slot a collect takes
        wire         pc_ok = pc_m0 || pc_m1 || !pc_v[0] || !pc_v[1];
        logic f_tag;
        assign f_vp_o = fgo && wq_p;
        // synthesis translate_off
        always_ff @(posedge clk) if (!rst && pair_o && (fgo || twgo || pcgo)) $error("gpu3d_gxeng: a front write lost to a pair copy");
        // synthesis translate_on
        assign f_vp_oa = wq_w[1:0];
        always_ff @(posedge clk) begin
            f_w <= !rst && (fgo || twgo || pcgo || pair_o);
`ifdef GXENG_W2_TW_MUT
            f_p2 <= W2X;                                // (mutant: TEXIMAGE_PARAM's words and the collects on the second write too)
`else
            f_p2 <= W2X && (!twgo && fgo || pair_o);                // (RF_W2: the vertex words alone)
`endif
            // a pair copy's second word (port B's, beside the microcode's first write): no front write is due in a stop (checked)
            if (pair_o) begin
                f_tag <= 1'b0; f_vp <= 1'b0; f_wa <= wa_o[10] ? {2'b11, wa_o[8:0]} : {wa_o[10:6], 2'b10, wa_o[3:0]};
`ifdef GXENG_PAIR_MUT
                f_wd <= {qb[31:1], 1'b0};                        // (mutant: the word's low bit lost)
`else
                f_wd <= qb;
`endif
            end else if (twgo) begin f_tag <= 1'b0; f_vp <= 1'b0; f_wa <= tw_a; f_wd <= tw_d; end
            else if (fgo) begin f_tag <= wq_h[39]; f_vp <= wq_p; f_wa <= ga(wq_g, int'(wq_w)); f_wd <= wq_h[31:0]; end
            else if (pcgo) begin f_tag <= 1'b0; f_vp <= 1'b0; f_wa <= PARAM + 11'(pc_i[pc_k]); f_wd <= pc_d[pc_k]; end
            if (rst) pc_v <= 2'd0;
            else begin
                if (pcgo) pc_v[pc_k] <= 1'b0;
`ifndef GXENG_SP_PC_MUT
                if (fpop && collect) begin pc_v[pc_s] <= 1'b1; pc_i[pc_s] <= pi; pc_d[pc_s] <= e_data[31:0]; end
`endif
            end
            if (rst) begin wr <= 4'd0; wd_p <= 4'd0; wc <= 5'd0; end
            else begin
                if (wq_we) wr <= wr + 4'd1;
                if (fgo) wd_p <= wd_p + 4'd1;
                wc <= wc + 5'(wq_we) - 5'(fgo);
            end
        end
        // ---- the transform's progress
        always_ff @(posedge clk) begin
            if (rst) hc <= 4'd0;
            else if (fpop && ff_vtx) hc <= 4'd1;
            else if (hc != 4'd0) hc <= hc == 4'd10 ? 4'd0 : hc + 4'd1;
            if (fpop && ff_vtx) begin hg <= pu_fg; htag <= pu_done; end
            if (hc == 4'd2) begin sc1 <= g_ff.at_c[1]; sc2 <= g_ff.at_c[2]; end
        end
        // ---- polygon tokens: queued at the completing vertex's pop (so state tokens behind it queue at once), ready
        // once its w word is written and the outcode unit has its outcodes (it starts on that w and finishes at vst 7
        // before the next vertex's x may go); the microcode's DISP takes a head token only when it is ready
        wire tp_q = fpop && ff_vtx && pu_done;
        always_ff @(posedge clk) begin
            if (rst) tp_v <= 1'b0;
            else begin
                if (tp_q) begin tp_v <= 1'b1; tp_a <= qw; end
                // ready once its w word is in: the job reads the vertices' words from SUBPC on, and their outcodes
                // first at the cull's PTRIV, 8 clocks after the DISP, when the outcode unit (vst 1..7 from that w) is done
                if (f_w && f_tag) tp_v <= 1'b0;
            end
        end
        // ---- TEXIMAGE_PARAM's token: TEXPARAM's words (TEXP, TEXM, T, T + 1, TRT, in its order and values) through the
        // front's write slot; the microcode takes nothing else meanwhile (the next job's T and the FU's TEXP read after).
        // The parameter is the token queue's head: the queue's read side stays on it until its last word (qr moves then;
        // its count, qc, at the take as before), and no write reaches its entry (a write needs qc < 7)
        logic [2:0]  tw_n;                  // words left
        wire  [31:0] tw_p = qh[31:0];
        wire         tw_busy = tw_n != 3'd0;
`ifdef GXENG_W2_TW_MUT
        wire         twgo = tw_busy && (W2X || !we_o && !lu_fin);   // (mutant: beside the microcode's writes)
`else
        wire         twgo = tw_busy && !we_o && !lu_fin;
`endif
        wire [2:0]   tw_f = tw_p[28:26];
        logic [10:0] tw_a;
        logic [31:0] tw_d;
        always_comb case (tw_n)
            3'd5:    begin tw_a = FU_A_TEXP;        tw_d = tw_p; end
            3'd4:    begin tw_a = FF_A_TEXM;        tw_d = {30'd0, tw_p[31:30]}; end
            3'd3:    begin tw_a = FU_A_T;           tw_d = {29'd0, tw_f ^ 3'd1}; end
            3'd2:    begin tw_a = FU_A_T + 11'd1;   tw_d = {31'd0, tw_f == 3'd6}; end
            default: begin tw_a = FU_A_TRT;         tw_d = {31'd0, tw_f == 3'd1 || tw_f == 3'd6}; end
        endcase
        always_ff @(posedge clk)
            if (rst) tw_n <= 3'd0;
            else if (tk_hw) tw_n <= 3'd5;
            else if (twgo) tw_n <= tw_n - 3'd1;
`ifdef GXENG_SP_ORD_MUT
        assign q_rdy = q_ne;                                    // (mutant: a polygon token taken before its last vertex is in)
`elsif GXENG_SP_TW_MUT
        assign q_rdy = q_ne && !(tp_v && qr == tp_a);           // (mutant: the next token before TEXIMAGE_PARAM's words are in)
`else
        assign q_rdy = q_ne && !(tp_v && qr == tp_a) && !tw_busy;
`endif
        // ---- the token queue
        wire        q_we = tp_q || (fpop && k_tok);
`ifdef GXENG_SP_NC_MUT
        wire [38:0] q_d  = {tp_q, e_hidx, e_data[31:13], tp_q ? {1'b0, pu_tok} : e_data[12:0]};     // (mutant: the parity not carried)
`else
        // (a polygon token's other bits are the completing vertex's entry's: its handler and parameter are read only for
        // a state token, tk_poly 0)
        wire [38:0] q_d  = {tp_q, e_hidx, e_data[31:13], tp_q ? {pu_tnc, pu_tok} : e_data[12:0]};
`endif
        gpu3d_lram #(.W(39), .AW(3)) u_tq (.clk, .we(q_we), .waddr(qw), .wdata(q_d), .raddr(qr), .rdata(qh));
        always_ff @(posedge clk) begin
            if (rst) begin qr <= 3'd0; qw <= 3'd0; qc <= 4'd0; end
            else begin
                if (q_we) qw <= qw + 3'd1;
`ifdef GXENG_SP_TWQ_MUT
                if (tk) qr <= qr + 3'd1;                                // (mutant: the parameter's entry left at its take)
`else
                if (tk && !tk_hw || twgo && tw_n == 3'd1) qr <= qr + 3'd1;
`endif
                qc <= qc + 4'(q_we) - 4'(tk);
            end
        end
`ifndef SYNTHESIS
        // synthesis translate_off
        always_ff @(posedge clk) if (!rst) begin
            if (wq_we && wc == 5'd16 && !fgo) $error("gpu3d_gxeng SPLIT: write queue overflow");
            if (q_we && qc == 4'd8 && !tk) $error("gpu3d_gxeng SPLIT: token queue overflow");
            if (pop && !bar) $error("gpu3d_gxeng SPLIT: the microcode popped a front entry (hidx %0d)", e_hidx);
            if (fpop && pop) $error("gpu3d_gxeng SPLIT: both dispatchers popped");
            if (v_opo && (hc != 4'd0 || tx_k != 3'd0)) $error("gpu3d_gxeng SPLIT: a microcode lane step beside the front's");
            if (f_w1 && (we_m || lu_cw && !LU2)) $error("gpu3d_gxeng SPLIT: the front's write beside another's");
            if (f_w && f_vp && out_m == O_VPOS) $error("gpu3d_gxeng SPLIT: two position words at once");
            if (fpop && ff_vtx && (hl || hc != 4'd0 && hc != 4'd10)) $error("gpu3d_gxeng SPLIT: a vertex while the transform runs");
            if (tx_on && hl) $error("gpu3d_gxeng SPLIT: the TEXCOORD sequence beside the transform's steps");
            if ((hc == 4'd5 || hc == 4'd6) && tx_k != 3'd0) $error("gpu3d_gxeng SPLIT: texture words queued before the sequence's capture");
        end
`ifdef GXENG_SP_DBG
        // (simulation: records po_valid && po_ready counted as the testbench dumps them; the window by that count)
        int dbgc = 0, dbgr = 0;
        always_ff @(posedge clk) if (!rst) begin
            if (po_valid && po_ready) dbgr <= dbgr + 1;
            if (fpop) dbgc <= dbgc + 1;
        end
        always_ff @(posedge clk) if (!rst && dbgr >= `GXENG_SP_DBG - 40 && dbgr <= `GXENG_SP_DBG + 4) begin
            if (po_valid && po_ready) $display("SPDBG record %0d type %0d", dbgr + 1, po_type);
            if (fpop) $display("SPDBG fpop hidx %0d mp %0d par %08x hc %0d tx %0d atm %0d lu %0d", e_hidx, mp, e_data[31:0], hc, tx_k, at_m, lu_busy);
            if (pop) $display("SPDBG mpop hidx %0d par %08x", e_hidx, e_data[31:0]);
            if (f_w) $display("SPDBG fw [%03x] = %08x vp %0d tag %0d", f_wa, f_wd, f_vp, f_tag);
            if (tk) $display("SPDBG tk poly %0d hidx %0d grp %03x", tk_poly, tk_hidx, tk_grp);
            if (we_m && wa_m[10:9] == 2'b01 && wa_m[3:0] != 4'd7 && wa_m[3:0] < 4'd10) $display("SPDBG mw [%03x] = %08x upc %03x", wa_m, R, upc);
        end
`endif
        longint ncl = 0;                    // clocks (the traces' time stamps)
        always_ff @(posedge clk) ncl <= ncl + 1;
`ifdef GXENG_SP_PROF
        // the front's state a clock (all clocks; and those with the microcode in no polygon job and no command), printed
        // every 2^20 clocks: where the front's time goes (simulation only, +define+GXENG_SP_PROF)
        localparam int NFC = 17;
        longint fcl [3][NFC];
        int fc;
        always_comb begin
            if (!ev_q) fc = 0;
            else if (mbusy) fc = 1;
            else if (bar) fc = !sp_drained ? 2 : q_ne ? 3 : 4;
            else if (fpop) fc = 5;
            else if (tx_hold && (k_tex || tx_k == 3'd1 || k_vtx && tx_k < 3'd4)) fc = 6;
            else if (k_vtx) fc = hc != 4'd0 && hc != 4'd10 ? 7 : lu_busy ? 8 : ff_cvb ? 9 : wc > 5'd7 ? 10 : !pu_set_ok ? 11 : 12;
            else if (k_tex) fc = 13;
            else if (k_col || k_nrm) fc = 14;
            else if (k_tok) fc = 15;
            else fc = 16;
        end
        initial for (int i = 0; i < 3; i++) for (int k = 0; k < NFC; k++) fcl[i][k] = 0;
        always_ff @(posedge clk) if (!rst) begin
            fcl[0][fc] <= fcl[0][fc] + 1;
            if (!g_pu.bvalid && !mbusy) fcl[1][fc] <= fcl[1][fc] + 1;
            if (!g_fu.fu_busy) fcl[2][fc] <= fcl[2][fc] + 1;
        end
        // refill: microcode-idle clocks from a stop's end (mbusy falls) to the next polygon job; stops by handler index
        longint nref = 0, nrefc = 0;
        longint bh [64];
        logic refill = 1'b0, mb_q = 1'b0;
        initial for (int k = 0; k < 64; k++) bh[k] = 0;
        always_ff @(posedge clk) if (!rst) begin
            mb_q <= mbusy;
            if (mb_q && !mbusy) refill <= 1'b1;
            if (g_pu.bvalid) refill <= 1'b0;
            if (refill && !g_pu.bvalid && !mbusy) nref <= nref + 1;
            if (mb_q && !mbusy) nrefc <= nrefc + 1;
            if (pop && (!mp || mp_last)) bh[h_in] <= bh[h_in] + 1;
        end
        // (tb_geom runs no final blocks: the counts so far every 2^20 clocks; the last lines are the run's)
        always_ff @(posedge clk) begin
            if (ncl[19:0] == 20'hFFFFF) begin
                $display("SPPROF front: empty mcmd bar-drain bar-tok bar-go pop txhold vtx-hc vtx-lu vtx-cvb vtx-wq vtx-ring vtx-tpv tex colnrm-lu tok other");
                $write("SPPROF refill %0d clocks after %0d stops; stops by handler:", nref, nrefc);
                for (int k = 0; k < 64; k++) if (bh[k] != 0) $write(" %0d:%0d", k, bh[k]);
                $write("\n");
                for (int i = 0; i < 3; i++) begin
                    $write("SPPROF %s", i == 0 ? "all  " : i == 1 ? "midle" : "fidle");
                    for (int k = 0; k < NFC; k++) $write(" %0d", fcl[i][k]);
                    $write("\n");
                end
            end
        end
`endif
        // synthesis translate_on
`endif
    end else begin : g_nosp
        assign lu_quiet = 1'b0;
        assign fpop = 1'b0; assign sp_bar = 1'b0; assign q_ne = 1'b0; assign q_rdy = 1'b0; assign tk_poly = 1'b0; assign tk_hidx = '0;
        assign tk_par = '0; assign tk_grp = '0; assign tk_nc = 1'b0; assign sp_drained = 1'b1; assign f_w = 1'b0; assign f_wa = '0; assign f_wd = '0;
        assign f_vp = 1'b0; assign f_vp_o = 1'b0; assign f_vp_oa = '0; assign f_lo = 1'b0; assign f_lm = 1'b0; assign f_mb = '0;
        assign f_ldm = 1'b0; assign f_enm = '0; assign Pf = '0; assign f_rl = '0; assign f_rd = 1'b0; assign hs_row = '0;
    end endgenerate

    // FF: the vector MAC. Four lanes of 8 rows (MLAB), each times the scalar MAC's MB operand (16-bit signed:
    // CurVertex by row or 0x1000, MB3), accumulated in 44 bits (lanes 1-3; lane 0 is the scalar MAC). Rows 0-3: a clip-matrix column (written with
    // the register file's CLIP words, CLIP + 4 row + lane); lanes 0 and 1, rows 4-6: a texture-matrix column
    // (TEX + 4 (row - 4) + lane), row 7: RawTexCoords[lane] << 12 (with its word, or the dispatcher's
    // TEXCOORD). VLD starts at row 0, VLDT at row 4, VADD takes the next row; the stages are the scalar
    // MAC's (operands in O, product in M, sum in A), so a lane is read 3 after its last step (XS = VXR:
    // xsh 0-3 bits 12..43, 4-7 bits 24..39 sign-extended)
`ifdef GXENG_MW_DBG
    // (debug: register-file writes, pops and records in a window of records, the same in either build: A/B against the split)
    int mwr = 0;
    always_ff @(posedge clk) if (!rst) begin
        if (po_valid && po_ready) mwr <= mwr + 1;
        if (mwr >= `GXENG_MW_DBG - 12 && mwr <= `GXENG_MW_DBG + 4) begin
            if (po_valid && po_ready) $display("MW record %0d type %0d", mwr + 1, po_type);
            if (popu) $display("MW pop hidx %0d par %08x", e_hidx, e_data[31:0]);
            if (rf_we) $display("MW w [%03x] = %08x src %0d%0d%0d%0d%0d upc %03x", rf_wa, rf_wd, we_m, LUNIT && lu_cw, VF_ON && vf_cw, VFU && fu_cw, SP && f_w, upc);
            if (ffw_m && fft_m) $display("MW hwraw (the dispatcher's TEXCOORD into lane row 7)");
`ifdef GXENG_MW_UPC
            if (mwr == `GXENG_MW_DBG - 1) $display("MW c upc %03x nx %0d h_in %0d dx_s %0d ehidx %0d ev %0d fpop %0d mbusy %0d", upc, a_nx, h_in, dx_s, e_hidx, ev, fpop, g_sp.mbusy);
`endif
        end
    end
`endif
`ifdef GXENG_DIRTYHAZ
    // (simulation: each vertex the DIRTYD fix sends to SUBV, which the fast path took before)
    always_ff @(posedge clk) if (!rst && a_nx == NX_DISP && ev && ff_vtx && dirty_now && !dirty && !lu_busy && !ff_tm_busy)
        $display("DIRTYHAZ upc %03x hidx %0d", upc, e_hidx);
`endif
`ifdef GXENG_RFDUMP
    // (debug: every register-file write outside the vertex groups, in order, with the clock)
    integer rfd = 0; longint rfc = 0;
    initial rfd = $fopen("rfw.txt", "w");
    always_ff @(posedge clk) begin
        rfc <= rfc + 1;
        if (!rst && rf_we && (rf_wa[10:9] != 2'b01 || rf_wa[8:7] == 2'b00)) $fwrite(rfd, "%0d %03x %08x\n", rfc, rf_wa, rf_wd);
        if (!rst && fu_push) $fwrite(rfd, "%0d P%0d %08x\n", rfc, fu_pt, fu_ow ? 32'd0 : 32'd0);
        if (!rst && fu_ow) $fwrite(rfd, "%0d O%0d %08x\n", rfc, fu_owk, fu_owd);
        if (!rst && g_fu.u_fu.go) $fwrite(rfd, "%0d G%0d %0d %0d %02x %02x %02x %02x\n", rfc, a_xarg[0], g_fu.u_fu.ln, g_fu.u_fu.cs,
                                          g_fu.u_fu.la[0], g_fu.u_fu.la[1], g_fu.u_fu.la[2], g_fu.u_fu.la[3]);
    end
`endif
    generate if (FF) begin : g_vx
        wire        v_op = b_acc == 3'(ACC_VLD) || b_acc == 3'(ACC_VADD) || b_acc == 3'(ACC_VLDT);
        assign v_opo = v_op;
        // MS: a VLD with MB = QB starts at row 8 (CLIPL; the transform's VLD takes MB3, POS_TEST's too)
        logic [3:0] vcnt4;
        // MS: the 3-bit row counter is vcnt4's low bits (both step on every vector step, v_row4's low bits are v_row's
        // and both power up 0), so no counter of its own
        logic [2:0] vcnt;
`ifdef GXENG_VCNT_MUT
        wire  [2:0] vcnt_r = MSX ? {vcnt4[2:1], 1'b0} : vcnt;                    // (mutant: the row's bit 0 lost)
`else
        wire  [2:0] vcnt_r = MSX ? vcnt4[2:0] : vcnt;
`endif
        assign v_row = b_acc == 3'(ACC_VLD) ? 3'd0 : b_acc == 3'(ACC_VLDT) ? 3'd4 : vcnt_r;
        // FF_TC1, MS: the lanes' rows are 16 deep (the same blocks)
        localparam int VAW = (MSX || FF_TC1) ? 4 : 3;
        wire  [3:0] v_row4 = (b_acc == 3'(ACC_VLD) && b_mb == MB_QB) ? 4'd8 : b_acc == 3'(ACC_VLD) ? 4'd0 :
                             b_acc == 3'(ACC_VLDT) ? 4'd4 : vcnt4;
        always_ff @(posedge clk) begin
            if (MSX && v_op) vcnt4 <= v_row4 + 4'd1;
            if (rst) begin pfit <= '1; phfit <= '1; pcfit <= '1; end
            else if (MSX && rf_we && rf_wa[10:4] == FF_A_PROJ[10:4]) begin
                pfit[rf_wa[3:0]] <= rf_wd[31:15] == 17'd0 || rf_wd[31:15] == '1;
                // hi = v[31:16] + v[15] overflows 16 bits only for v[31:15] = 0x7FFF, 1
                if (rf_wa[3:2] == 2'd3) phfit[rf_wa[1:0]] <= rf_wd[31:15] != 17'h0FFFF;
            end else if (MSX && rf_we && rf_wa[10:4] == FF_A_POS[10:4] && rf_wa[1:0] == 2'd3)
                pcfit[rf_wa[3:2]] <= rf_wd[31:15] == 17'd0 || rf_wd[31:15] == '1;
        end
        assign ms_sp = MSX && b_acc == 3'(ACC_VADD) && b_mb == MB_QB ? {vcnt4 == 4'd12, vcnt4 == 4'd11} : 2'b00;
        logic signed [31:0] vm_q [4], vma [4];
        // lanes 1-3 keep bits 0..43 only: the readers take bits 12..43 and 24..39, which modulo 2^44
        // sums give exactly. Each lane accumulates in its two DSP blocks (docs/gx-area-map.md a1): vah the sum of
        // row[31:16] * MB (bits 16..43 of the lane), val the sum of row[15:0] * MB (the low half zero-extended), so
        // the lane is (vah << 16) + val mod 2^44. They step at M from the operand registers (vma, mb), a clock
        // before the A stage summed the product register: the DSP's multiply-accumulate with its own output
        // register as the accumulator, no soft adders. vah/val after a clock hold what vacc held a clock later
        logic [43:0] vah [4];          // a1x: the high sum's block keeps 44 bits too; bits 0..27 are read
        logic [43:0] val [4];
        assign vm0_q = vm_q[0];
        wire v_mvl = !rst && (acc_m == 3'(ACC_VLD) || acc_m == 3'(ACC_VLDT));
        wire v_men = v_mvl || (!rst && acc_m == 3'(ACC_VADD));
        // SPLIT: the front's lane steps (its transform, the TEXCOORD sequence) in place of the microcode's, which come only
        // while the front is drained; lane 0' (lane 0's blocks) is the front's alone, the scalar MAC stays the microcode's
        wire [15:0] lb = (SP && f_lo) ? f_mb : mb_n[15:0];
        wire        lld = (SP && f_lm) ? f_ldm : v_mvl;
        // FF_TC1: the sequence reads rows 4, 5, 6 and TC_T12 (8; with MS 13, since MS keeps the position matrix in
        // rows 8-12)
        localparam logic [3:0] TC_T12 = MSX ? 4'd13 : 4'd8;
        wire [VAW-1:0] vr_n = MSX ? VAW'(v_row4) : VAW'(v_row);
`ifdef GXENG_TC1_MUT
        // mutant (simulation only): the fourth step reads T8 again instead of T12
        wire [VAW-1:0] vr_l = tx_on ? VAW'(tx_k == 3'd4 ? 4'd6 : 4'(3 + tx_k)) : (SP && f_lo) ? VAW'(hs_row) : vr_n;
`else
        wire [VAW-1:0] vr_l = tx_on ? VAW'(tx_k == 3'd4 ? TC_T12 : 4'(3 + tx_k)) : (SP && f_lo) ? VAW'(hs_row) : vr_n;
`endif
        // lane 1's bits 12..27 of (vah << 16) + val (a1's halves)
        wire [27:0] tx_l1 = {vah[1][11:0], 16'd0} + val[1][27:0];
        assign tx_t1 = tx_l1[27:12];
        // SPLIT: the front's lane reads (the transform's x on lane 0', y, z, w at hc 7..10; the TEXCOORD sequence's
        // capture of lane 0' at tx_k 7) go through the microcode's lane reader below, whose select they take: the
        // microcode reads no lane then (it steps none beside the front, and reads lanes only after its own steps)
        genvar vc;
        // the lanes' copies watch every writer but the finish unit, which writes only vertex groups (0x200 up) and the key,
        // none of them copied here (checked): its pending-word priority stays out of the lane RAMs' write enables (#4118)
        localparam bit LNW = VFIN != 0 && VFU;
        wire         ln_we = LNW ? we_m || (LUNIT && lu_cw && !LU2) || (SP && f_w1) : rf_we;
        wire  [10:0] ln_wa = !LNW ? rf_wa : we_m ? wa_m : lu_w ? lu_cwa : f_wa;
`ifndef SYNTHESIS
        // synthesis translate_off
        always_ff @(posedge clk) if (!rst && LNW && fu_w && (rf_wa[10:4] == FF_A_CLIP[10:4] || rf_wa[10:4] == FF_A_TEX[10:4] ||
                                     rf_wa[10:4] == FF_A_POS[10:4] || rf_wa[10:2] == FF_A_S12[10:2] || rf_wa[10:1] == FF_A_RAWTC[10:1]))
            $error("gpu3d_gxeng: the finish unit wrote a copied word, %03x", rf_wa);
        // synthesis translate_on
`endif
        for (vc = 0; vc < 4; vc++) begin : g_lane
            wire rf_clip = ln_we && ln_wa[10:4] == FF_A_CLIP[10:4] && ln_wa[1:0] == 2'(vc);
            wire rf_tex  = vc < 2 && ln_we && ln_wa[10:4] == FF_A_TEX[10:4] && ln_wa[3:2] != 2'd3 && ln_wa[1:0] == 2'(vc);
            wire rf_raw  = vc < 2 && ln_we && ln_wa == FF_A_RAWTC + 11'(vc);
            wire hw_raw  = vc < 2 && ffw_m && fft_m;
            wire [15:0] hraw = ffd_m[16 * (vc % 2) +: 16];
            // FF_TC1: row TC_T12 (lanes 0 and 1) holds the texture matrix's T12 + lane
            wire rf_t12  = FF_TC1 && vc < 2 && ln_we && ln_wa[10:4] == FF_A_TEX[10:4] && ln_wa[3:2] == 2'd3 && ln_wa[1:0] == 2'(vc);
            // MS: lane r, row 8 + k: the position matrix's word 4 r + k
`ifdef GXENG_MS_MUT
            wire rf_pos  = MSX && ln_we && ln_wa[10:4] == FF_A_POS[10:4] && ln_wa[3:2] == (2'(vc) ^ 2'd1);   // (mutant: the next lane's row)
`else
            wire rf_pos  = MSX && ln_we && ln_wa[10:4] == FF_A_POS[10:4] && ln_wa[3:2] == 2'(vc);
`endif
            // MS: row 12 takes the writes to S12 + lane (CLIPL's Pos[r][3] << 16; the matrix products' row 3 otherwise,
            // which CLIPL never reads: it writes row 12 first when it multiplies it by a non-zero hi)
            // SPLIT: a polygon job's write to S12 + lane (TMP + 12..15, its temporaries) can meet the front's TEXCOORD in row
            // 7 (hw_raw): the row-12 copy of a write outside CLIPL is never read, so the front's write goes first (CLIPL's own
            // S12 writes come in a stop or a matrix read, with the front held)
`ifdef GXENG_SP_S12_MUT
            wire rf_s12  = MSX && ln_we && ln_wa[10:2] == FF_A_S12[10:2] && ln_wa[1:0] == 2'(vc);                  // (mutant)
`else
            wire rf_s12  = MSX && ln_we && ln_wa[10:2] == FF_A_S12[10:2] && ln_wa[1:0] == 2'(vc) && !(SP && hw_raw);
`endif
            wire [VAW-1:0] wa_l = rf_s12 ? VAW'(12) : rf_pos ? VAW'({2'b10, ln_wa[1:0]}) : rf_t12 ? VAW'(TC_T12) :
                                  (rf_raw || hw_raw) ? VAW'(7) : VAW'({rf_tex, ln_wa[3:2]});
            wire [31:0] wd_l = hw_raw ? {{4{hraw[15]}}, hraw, 12'd0} : rf_raw ? {rf_wd[19:0], 12'd0} : rf_wd;
            gpu3d_lram #(.W(32), .AW(VAW), .FE(1'b1)) u_vm (.clk, .we(rf_clip || rf_tex || rf_raw || hw_raw || rf_t12 || rf_pos || rf_s12), .waddr(wa_l),
                                                          .wdata(wd_l), .raddr(vr_l), .rdata(vm_q[vc]));
            // a1x: lanes 1-3's two sums in two DSP blocks each (gpu3d_lmac: altera_mult_add with its accumulator),
            // operands taken as vma and mb are, stepped in M: VLD/VLDT load the products, VADD adds them
            if (vc != 0 || SP) begin : g_mac
                // (A 20 bits wide, past the 18x19 modes, so each sum gets a 27x27 block with its accumulator: #2306 with 16/17
                // bits packed two products a block and built the accumulators in logic)
                // (SPLIT: lane 0' steps only with the front; lanes 1-3 with the front or the microcode)
                wire len = (SP && f_lm) ? f_enm[vc] : (vc != 0 && v_men);
                gpu3d_lmac #(.WA(20), .WB(16), .WR(44)) u_mh (.clk, .a(20'($signed(vm_q[vc][31:16]))), .b(lb), .en(len), .ld(lld), .q(vah[vc]));
`ifdef GXENG_A1X_MUT
                gpu3d_lmac #(.WA(20), .WB(16), .WR(44)) u_ml (.clk, .a({{4{vm_q[vc][15]}}, vm_q[vc][15:0]}), .b(lb), .en(len), .ld(lld), .q(val[vc]));   // (mutant: low half sign-extended)
`else
                gpu3d_lmac #(.WA(20), .WB(16), .WR(44)) u_ml (.clk, .a({4'd0, vm_q[vc][15:0]}), .b(lb), .en(len), .ld(lld), .q(val[vc]));
`endif
            end else begin : g_nomac
                assign vah[vc] = '0; assign val[vc] = '0;
            end
`ifndef SYNTHESIS
            // synthesis translate_off
            always_ff @(posedge clk)
                if (!rst && hw_raw && (rf_clip || rf_tex || rf_raw || rf_t12 || rf_pos || rf_s12)) $error("gpu3d_gxeng FF: lane %0d write conflict", vc);
            // synthesis translate_on
`endif
        end
        always_ff @(posedge clk) begin
            if (v_op && !MSX) vcnt <= v_row + 3'd1;
            for (int c = 1; c < 4; c++) begin      // lane 0: the scalar MAC (ma, pr, acc)
                vma[c] <= vm_q[c];
            end
        end
        // vx_l: lanes 1-3's VXR word, registered a clock early: the lane ub_n's xsh names (ub_n: the word ub takes at
        // the next clock), as the lanes leave this clock, so the lane select and the word's form are off the O path
        // (vacc -> xo -> R); lane 0, the scalar MAC's acc, stays combinational
        // (a1: the lane's sums as they leave this clock are vah/val's registers now; the lane is selected first,
        // then its two halves combined, one 28-bit adder for the three lanes; xsh 0: lane 0, the scalar acc, not here)
        wire [2:0] xsh_n = fb(ub_n, B_XSH_LO, B_XSH_W);
        // SPLIT: the front's reads take the select (lane 0' included), the microcode's xsh otherwise
        wire       vsel_f = SP && (f_rd || tx_k == 3'd7);
`ifdef GXENG_SP_VSEL_MUT
        wire [1:0] vsel = xsh_n[1:0];                                          // (mutant: the front's reads not selected)
`else
        wire [1:0] vsel = vsel_f ? (f_rd ? f_rl : 2'd0) : xsh_n[1:0];
`endif
        logic [27:0] vs_h;
        logic [43:0] vs_l;
        always_comb begin
            vs_h = '0; vs_l = '0;
            for (int c = SP ? 0 : 1; c < 4; c++) if (vsel == 2'(c)) begin vs_h = vah[c]; vs_l = val[c]; end
        end
        wire  [43:0] vs = {vs_h + vs_l[43:16], vs_l[15:0]};
        assign f_rsum = vs;
        assign tx_t0f = vs[27:12];
`ifndef SYNTHESIS
        // synthesis translate_off
        // the microcode never takes vx_l (formed from vs a clock before) after a clock the front's reads held the select
        logic vsel_fd = 1'b0, vsel_fdd = 1'b0;
        always_ff @(posedge clk) begin
            vsel_fd <= vsel_f; vsel_fdd <= vsel_fd;
            if (!rst && (vsel_fd || vsel_fdd) && (od.xs[XS_VXR] && b_xsh[1:0] != 2'd0 || od.xv[0]))
                $error("gpu3d_gxeng SPLIT: the microcode reads a lane after the front's read (upc %03x)", upc);
        end
        // synthesis translate_on
`endif
        logic [31:0] vx_l;
        always_ff @(posedge clk) vx_l <= xsh_n[2] ? {{16{vs[39]}}, vs[39:24]} : vs[43:12];
        assign vx_q = b_xsh[1:0] != 2'd0 ? vx_l : b_xsh[2] ? {{16{acc[39]}}, acc[39:24]} : acc[43:12];
        assign x_vl = vx_l;
`ifndef SYNTHESIS
        // synthesis translate_off
        // a1: the lanes as they were (vpr in M, vacc in A, 44 bits), beside the DSP form: vacc after a clock equals
        // the halves combined after the clock before, at every clock after the first reset
        logic signed [43:0] vpr [4], vacc [4];
        logic va_seen = 1'b0;
        always_ff @(posedge clk) begin
            for (int c = 1; c < 4; c++) begin
                vpr[c] <= 44'(vma[c] * $signed(mb[15:0]));
                if (acc_vl || acc_a == 3'(ACC_VADD)) vacc[c] <= (acc_vl ? 44'd0 : vacc[c]) + vpr[c];
            end
            if (rst) va_seen <= 1'b1;
        end
        logic [43:0] va_q [4];
        always_ff @(posedge clk) for (int c = 1; c < 4; c++) va_q[c] <= 44'({vah[c], 16'd0} + 44'(val[c]));
        always_ff @(posedge clk)
            if (va_seen && !rst && !SP) for (int c = 1; c < 4; c++)
                if (vacc[c] != va_q[c]) $error("gpu3d_gxeng a1: lane %0d DSP sums %011x, vacc %011x (upc %03x)", c, va_q[c], vacc[c], upc);
        // the select it replaces (vacc's lane at ub's xsh, this clock): equal at every clock after the first reset
        wire [43:0] o_vsel = b_xsh[1:0] == 2'd0 ? acc[43:0] : vacc[b_xsh[1:0]];
        wire [31:0] o_vxq  = b_xsh[2] ? {{16{o_vsel[39]}}, o_vsel[39:24]} : o_vsel[43:12];
        logic vx_seen = 1'b0;
        always_ff @(posedge clk) begin
            if (rst) vx_seen <= 1'b1;
            if (vx_seen && !rst && !SP && vx_q != o_vxq) $error("gpu3d_gxeng VXL: upc %03x xsh %0d vx_q %08x/%08x", upc, b_xsh, vx_q, o_vxq);
        end
        // synthesis translate_on
`endif
`ifndef SYNTHESIS
        // synthesis translate_off
        always_ff @(posedge clk)
            if (!rst && (acc_m == 3'(ACC_VLD) || acc_m == 3'(ACC_VADD) || acc_m == 3'(ACC_VLDT)) && mb != {{16{mb[15]}}, mb[15:0]})
                $error("gpu3d_gxeng FF: vector MAC operand %08x beyond 16 bits", mb);

        // synthesis translate_on
`endif
    end else begin : g_novx
        assign x_vl = '0; assign tx_t0f = '0; assign f_rsum = '0;
        assign vx_q = '0; assign v_row = '0; assign v_opo = 1'b0; assign vm0_q = '0; assign tx_t1 = '0;
        assign pfit = '1; assign phfit = '1; assign pcfit = '1; assign ms_sp = '0;
    end endgenerate

    // ------------------------------------------------------------------
    // USORT: the sort tables (ucode.py, "the polygon sort"; isa.py SM), at M
    // with R. Bucket lists BL {tag, head} and counts CT {tag, count} by
    // bucket; next pointers NX and {t, ybot} YB by polygon. Reads and writes
    // take no address muxes: a read at R, a write at the address of the
    // table's last read (or the polygon count np).
    // ------------------------------------------------------------------
    generate if (USORT) begin : g_sort
        wire       smo  = !rst && out_m == O_KEY;
        wire       s_rb = smo && sm_m == 3'(SM_RB);
        wire       s_rp = smo && sm_m == 3'(SM_RP);
        wire       s_cm = smo && sm_m == 3'(SM_COMMIT);
        wire       s_so = smo && sm_m == 3'(SM_SOW);
        wire       s_wc = smo && (sm_m == 3'(SM_WCT) || sm_m == 3'(SM_SOW));
        wire       s_wb = smo && (sm_m == 3'(SM_WBL) || sm_m == 3'(SM_COMMIT));
        wire       s_sd = smo && sm_m == 3'(SM_SOD);
        logic        stag;
        logic [8:0]  ab, ac;
        logic [10:0] ap;
        logic [11:0] bl_q;
        logic [12:0] ct_q;
        logic [10:0] nx_q;
        logic [8:0]  yb_q;
        wire         bl_ok = bl_q[11] == stag;
        wire  [10:0] head  = bl_ok ? bl_q[10:0] : 11'h7FF;
        gpu3d_ram_re #(.W(12), .AW(9))  u_bl (.clk, .we(s_wb), .waddr(ab), .wdata({stag, np_r[10:0]}),
                                              .re(s_rb), .raddr({R[16], R[7:0]}), .rdata(bl_q));
        gpu3d_ram_re #(.W(13), .AW(9))  u_ct (.clk, .we(s_wc), .waddr(ac), .wdata({stag, R[11:0]}),
                                              .re(s_rb), .raddr({R[16], R[15:8]}), .rdata(ct_q));
        gpu3d_ram_re #(.W(11), .AW(11)) u_nx (.clk, .we(s_cm), .waddr(np_r[10:0]), .wdata(head),
                                              .re(s_rp), .raddr(R[10:0]), .rdata(nx_q));
        gpu3d_ram_re #(.W(9), .AW(11))  u_yb (.clk, .we(s_cm), .waddr(np_r[10:0]), .wdata(ac),
                                              .re(s_rp), .raddr(R[10:0]), .rdata(yb_q));
        assign s_bl = bl_ok ? {21'd0, bl_q[10:0]} : 32'hFFFFFFFF;
        assign s_ct = ct_q[12] == stag ? {20'd0, ct_q[11:0]} : 32'd0;
        // NX is read two instructions or more before the microcode uses SNX (SWB, SWE), and the table holds
        // its output until the next read: a register of it, end test included, gives the same value at
        // the same clock and takes the RAM's clock-to-out off the operand path (#461-#463: RAM -> fzb)
        logic [31:0] s_nx_r;
        always_ff @(posedge clk) s_nx_r <= &nx_q ? 32'hFFFFFFFF : {21'd0, nx_q};
        assign s_nx = s_nx_r;
        assign s_yb = {yb_q[8], 14'd0, yb_q[8], yb_q[7:0], 8'd0};
        always_ff @(posedge clk) begin
            so_we <= s_so; so_done <= s_sd && R[0];
            if (s_so) begin so_pos <= R[10:0]; so_idx <= ap; end
            if (s_rb) begin ab <= {R[16], R[7:0]}; ac <= {R[16], R[15:8]}; end
            if (s_rp) ap <= R[10:0];
            if (rst) stag <= 1'b0;
            else if (s_sd) stag <= !stag;
        end
    end else begin : g_nosort
        assign {s_bl, s_ct, s_nx, s_yb} = '0;
        assign {so_we, so_pos, so_idx, so_done} = '0;
    end endgenerate

`ifndef SYNTHESIS
    always_ff @(posedge clk)
        if (!rst && USORT && od.xs[XS_SCT] && b_aop != 5'(AOP_ADD) && b_aop != 5'(AOP_SUB))
            $error("gpu3d_gxeng: SCT needs ADD or SUB (upc %03x)", upc);
    // the registered decodes are ub's (od, above)
    always_ff @(posedge clk)
        if (!rst && od != odec(ub)) $error("gpu3d_gxeng: operand decode od != odec(ub) (upc %03x)", upc);
    // xo's folded xsh selects (od.xa/xt/xv) against the selects they replace (od.xs with ub's xsh): equal X
    // at every clock after the first reset
    wire [31:0] o_xo_xsh = ({32{od.xs[XS_ACCX]}} & accx) | (FF ? ({32{od.xs[XS_ATR]}} & at_q) | ({32{od.xs[XS_VXR]}} & vx_q) : 32'd0);
    wire [31:0] n_xo_xsh = ({32{od.xa[0]}} & acc[31:0]) | ({32{od.xa[1]}} & acc[40:9]) | ({32{od.xa[2]}} & acc[43:12]) | ({32{od.xa[3]}} & acc[63:32]) |
                           ({32{od.xa[4]}} & acc[62:31]) |
                           (FF ? ({32{od.xt[0]}} & x_c0) | ({32{od.xt[1]}} & x_c1) | ({32{od.xt[2]}} & x_c2) | ({32{od.xt[3]}} & x_t0) |
                                 ({32{od.xt[4]}} & x_t1) | ({32{od.xt[5]}} & pu_q) | ({32{od.xv[0]}} & x_vl) |
                                 ({32{od.xv[1]}} & {{16{acc[39]}}, acc[39:24]}) | ({32{od.xv[2]}} & acc[43:12]) : 32'd0);
    logic xo_seen = 1'b0;
    always_ff @(posedge clk) begin
        if (rst) xo_seen <= 1'b1;
        else if (xo_seen && o_xo_xsh !== n_xo_xsh) $error("gpu3d_gxeng XSH: upc %03x xs %0d xsh %0d xo %08x/%08x", upc, b_xs, b_xsh, n_xo_xsh, o_xo_xsh);
    end
    // N's sign select beside the result's muxes is the result's sign bit (fn_n == res[31] at every
    // flag-setting clock; the mutant GXENG_FN_MUT is caught here)
    always_ff @(posedge clk)
        if (!rst && b_fl && !fl_sort && fn_n !== res[31])
            $error("gpu3d_gxeng: fn_n %b != res[31] %b (upc %03x)", fn_n, res[31], upc);
    // the shifter takes kreg as K4 leaves it (0, 4, .., 32): bit 5 alone means 32
    always_ff @(posedge clk)
        if (!rst && od.ro[RO_SH] && od.fsh && kreg[5] && kreg[4:0] != 5'd0) $error("gpu3d_gxeng: FSH with kreg %0d", kreg);
    // fl_sort keeps Z, C and LT: no test may read them before other flags are set; and the N shortcut
    // holds for PASSX only
    logic fl_stale;
    always_ff @(posedge clk) begin
        if (rst) fl_stale <= 1'b0;
        else if (b_fl) fl_stale <= fl_sort;
        if (!rst && b_fl && fl_sort && b_aop != 5'(AOP_PASSX)) $error("gpu3d_gxeng: flags from a sort-table operand need PASSX");
        if (!rst && fl_stale && (a_nx == NX_JC || a_nx == NX_JNC) && (a_cond == C_Z || a_cond == C_C || a_cond == C_LT))
            $error("gpu3d_gxeng: Z/C/LT tested after a sort-table operand set the flags (upc %03x)", upc);
    end
`endif

    // ------------------------------------------------------------------
    // M: outputs
    // ------------------------------------------------------------------
    logic [31:0] o0, o1, o2, o3;
    assign po_data  = {o3, o2, o1, o0};
    // VFU: the finish unit's words and pushes (while the microcode waits: none of its own)
    // (VFU: the up3 image has no O0..O3 / PUSHH / PUSHV; the unit writes every record word)
    assign po_wv    = !rst && (VFU ? fu_ow : out_m >= 4'(O_O0) && out_m <= 4'(O_O3));
    assign po_wk    = VFU ? fu_owk : 2'(out_m - 4'(O_O0));
    assign po_wd    = VFU ? fu_owd : R;
    assign mrd_data = R;
    assign mrd_cap  = out_m == O_MRES;
    // FU_BG: a record's index as at its phase 1's header (np_r moves at COMMIT, which runs beside the beats)
    logic [10:0] pidx;
    always_ff @(posedge clk) if (VFU && FU_BG && fu_hcap) pidx <= np_r[10:0];
`ifdef GXENG_FUBG_PIDX_MUT
    assign po_index = np_r[10:0];                                                   // (mutant: the live index)
`else
    assign po_index = (VFU && FU_BG) ? pidx : np_r[10:0];
`endif
    assign ks_idx   = np_r[10:0];
    assign sort_n   = np_r;
    always_ff @(posedge clk) begin
        ks_we <= 1'b0; oc_valid <= 1'b0; ovf_set <= 1'b0; swap_ack <= 1'b0; sort_go <= 1'b0;
        test_done <= 1'b0; mrd_ack <= 1'b0;
        if (rst) begin
            po_valid <= 1'b0; np_r <= 12'd0; nv_r <= 13'd0; box_r <= 1'b0; sort_manual <= 1'b0;
        end else begin
            if (po_valid && po_ready) po_valid <= 1'b0;
            case (out_m)
                O_O0:    if (!VFU) o0 <= R;
                O_O1:    if (!VFU) o1 <= R;
                O_O2:    if (!VFU) o2 <= R;
                O_O3:    if (!VFU) o3 <= R;
                O_PUSHH: if (!VFU) begin po_valid <= 1'b1; po_type <= 1'b0; end
                O_PUSHV: if (!VFU) begin po_valid <= 1'b1; po_type <= 1'b1; end
                O_KEY:   if (!USORT) begin ks_we <= 1'b1; ks_key <= R[16:0]; end
                O_NPNV:  if (!(CMX && sm_m == 3'd1)) begin np_r <= R[11:0]; nv_r <= R[28:16]; end   // (PU_CM: xsh 1 is the commit, at O)
                O_OC:    begin oc_valid <= 1'b1; oc_rej <= R[0]; oc_quad <= R[1]; end
                O_SWAP:  begin swap_ack <= 1'b1; sort_go <= 1'b1; sort_manual <= R[0]; end
                O_BOX:   box_r <= R[0];
                O_TDONE: test_done <= 1'b1;
                O_MRES:  mrd_ack <= 1'b1;
                O_OVF:   ovf_set <= 1'b1;
                default: ;
            endcase
            if (VFU && fu_ow) case (fu_owk)
                2'd0: o0 <= fu_owd;
                2'd1: o1 <= fu_owd;
                2'd2: o2 <= fu_owd;
                default: o3 <= fu_owd;
            endcase
            if (VFU && fu_push) begin po_valid <= 1'b1; po_type <= fu_pt; end
            // PU_CM: the commit (its instruction in stage O): NumPolygons and NumVertices step
            if (CMX && cm_o) begin np_r <= np_r + 12'd1; nv_r <= nv_r + 13'(cm_inc); end
        end
    end
`ifndef ALTERA_RESERVED_QIS
    // synthesis translate_off
    // +swapmon: per swap, the clocks it waited on SDRAW and its sort output's length (first SOW to SOD)
    bit swm_on; int swm_w = 0, swm_n = 0, swm_t = -1, swm_c = 0;
    initial swm_on = $test$plusargs("swapmon");
    always_ff @(posedge clk) if (swm_on && !rst) begin
        swm_c++;
        if (a_nx == NX_JC && a_cond == C_SDRAW && s_draw) swm_w++;
        if (so_we && swm_t < 0) swm_t = swm_c;
        if (so_done) begin
            $display("swapmon swap %0d sdraw_wait %0d sort %0d", swm_n, swm_w, swm_t < 0 ? 0 : swm_c - swm_t);
            swm_n++; swm_w = 0; swm_t = -1;
        end
    end
    // synthesis translate_on
`endif
endmodule
