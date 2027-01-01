// Types shared by the 3D rasterizer's modules.
package gpu3d_pkg;
    // span descriptor: the span stage (gpu3d_front) -> the pixel pipeline
    typedef struct packed {
        logic [31:0]        attr, texparam;
        logic [12:0]        texpal;
        logic               facing, wbuf, lin;
        logic [3:0]         yedge;
        logic signed [11:0] xs;
        logic [2:0]         en;           // segments 1-3 (left edge, inside, right edge)
        logic signed [2:0][11:0] sb, se;  // segment k: [sb[k], se[k])
        logic [15:0]        wl, wr;
        logic [9:0]         xdiff;
        // The endpoint lane profile uses {alt, abase} for each signed left
        // endpoint and ad for the signed right endpoint at the same width.
        logic [4:0][15:0]   abase;        // r g b s t: min(left, right), modulo 2^16
        logic [4:0][16:0]   ad;           // |right - left|
        logic [4:0]         alt;          // left < right
        logic [4:0][15:0]   aqs;          // linear: ad / xdiff
        logic [4:0][9:0]    ars;          //         ad % xdiff
        // The endpoint profile uses left Z and signed {zlt, dz}.
        logic [23:0]        zbase, dz;
        logic               zlt;
        logic [22:0]        xrecip;
        // AA coverage start and step per edge (a Y-major edge's coverage as a start with step 0: gpu3d_front)
        logic [9:0]         l_cstart, r_cstart, l_cinc, r_cinc;
        // DS_TOON: toon/highlight polygon, and red without the vertex colours'
        // 0xF fill as a sixth attribute (the toon index)
        logic               toon, talt;
        logic [8:0]         tbase;
        logic [9:0]         tad;
        logic [5:0]         own;          // RULES 4: {RULES 256: its first line, the polygon's last line, the left edge's {X-major, leaning left}, the right edge's}
        logic [1:0]         trnd;         // RULES 16: s and t round
        logic [1:0]         thin;         // RULES 524288: {right, left} edge left out by the fill rules: only its pixels of alpha below 31
        logic               lp;           // its line's parity (gpu3d_raster LOV)
        // CVM (gpu3d_front): the four coverage fields above are 0 and the span's coverage start and step per side
        // are in gpu3d_front's u_cv MLAB at {ci, side}, read at P22 (cv_ra / cv_q)
        logic [3:0]         ci;       // (three bits without gpu3d_raster's EQT)
    } span_t;

    // gpu3d_raster RULES 16: linear texture coordinates a to b over n pixels or lines round only where the ends are about 8 units (half a
    // texel) a pixel or more apart (NDS_MiSTer, Jamie Blanks and contributors, GPL-3.0, rtl/video3d/gpu3d_pkg.sv)
    function automatic logic tex_round(input logic [16:0] a, b, input logic [9:0] n);
        logic [11:0] d;
        d = a[16:5] - b[16:5];
`ifdef G3D_TRND_MUT
        tex_round = d[10:0] >= 11'(n >> 2);                              // (mutant: no sign)
`else
        tex_round = (d[10:0] ^ {11{d[11]}}) >= 11'(n >> 2);
`endif
    endfunction

    // RULES 256 in its place: a linear coordinate from a to b goes up to a whole texel (1/16) from just below it only where it rises from one. Along
    // an edge an even a is enough (m = 1; along a span m = 15)
    function automatic logic tex_up(input logic [16:0] a, b, input logic [3:0] m);
`ifdef G3D_TXU_MUT
        tex_up = $signed(b) > $signed(a);                                // (mutant: from anywhere)
`else
        tex_up = $signed(b) > $signed(a) && (a[3:0] & m) == 4'd0;
`endif
    endfunction

    // A fog density of 127 counts as 128. The density is T0 + floor((T1 - T0) * f / 2^17), T0 and T1 table entries
    // (0-127), f the fraction (17 bits, so below 1), or T0 itself off the table (spec). It lies between T0 and T1, and
    // is 127 only where T0 is, and then off the table, with T1 127 too, or with f 0. So this is known from registers,
    // without the product (sim/gpu3d/fog_full.sh: all 2^32 cases)
    function automatic logic fog_full(input logic spec, input logic [6:0] t0, input logic [6:0] t1, input logic [16:0] f);
`ifdef G3D_FFULL_MUT
        fog_full = (&t0) && (spec || (&t1));                    // (mutant: f = 0 forgotten)
`else
        fog_full = (&t0) && (spec || (&t1) || f == 17'd0);
`endif
    endfunction
endpackage
