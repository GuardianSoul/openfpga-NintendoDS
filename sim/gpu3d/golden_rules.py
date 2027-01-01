#!/usr/bin/env python3
"""DS 3D rules of 2026-12-30 in the golden's copy of melonDS's renderer (after ds-rules.patch and golden_hooks.py), each
off unless its bit is set in g3d_rules (env G3D_RULES, or set by the test bench):

   1 ZSTEP_X  Z-buffer depth along a line: whole steps of 2 from the left end, ((|z1 - z0| >> 1) / pixels) * 2
   2 ZSTEP_Y  Z-buffer depth along an edge: a 9-bit factor, z0 + ((z1 - z0) * ((y * floor(2^18 / lines)) >> 9) >> 9), z0 the
              upper vertex (found on the DS's zedge pictures: docs/results/3d-rules-20261230/zedge.py)
   4 EDGEOWN  equally deep polygons sharing an edge: the one that owns the edge's pixels is on top, drawn first or last
   8 WODD     W-buffer factor along an edge: w without bit 0 (only w0 odd: its divisor term one step up)
  16 TEXRND8  the texture coordinates' rounding only where the ends are 8 units a pixel or more apart
  32 COV19    X-major coverage start from ceil(2^19 * lines / pixels)
 256 FD72     seven at once (docs/results/3d-rules-20261230/mister-fd72af86.md): linear texture coordinates go up to a whole texel only where they
              rise from one (in TEXRND8's place); W along a Z-buffered edge keeps half a step for the
              span's factor, whose w >> 8 is for spans 256 wide only (the DS's, not MiSTer's: "W along an edge" there); a Y-major edge's coverage without its 9 lowest bits, half at
              45 degrees; an X-major span's start without them; no coverage for a polygon without height; with 4, a polygon's first line over
              the inside of another's last one
1024 LITFRAC  toon and highlight take red with the light's four bits below its five, which a vertex has in green's place (gpu3d_gxfin LFR)
4096 SMALL16  small rules of NDS_MiSTer 1604cd06 (docs/results/3d-rules-20261230/mister-1604cd06.md): the coverage steps at every pixel of an edge,
              drawn or not; a palette texture's transparent texel is black in a wire frame; a mask clears its stencil line only where the last
              polygon of the shadow mode was no mask, for even and odd lines apart and from frame to frame; masks without an alpha test and with
              their inside at alpha 0, and the stencil's lower-layer bit only with antialiasing on; a shadow of alpha 0 shows nothing, one of alpha 31 is drawn as a translucent one

 The batch of 2026-12-31 (docs/results/3d-rules-20261230/ties.md), NDS_MiSTer 1604cd06's too:
  8192 FACE  the side a line shows in the depth test: front where the left slope's x is not right of the right one's (a back-facing polygon: where it is,
             or a column without width whose right slope is upright, or both sides are one edge); a polygon without height is front
 16384 EQD   equal depth passes only for a front line over an opaque back-facing pixel, no windows of 1
 32768 PAIR  4's pairs: at equal depth a pixel whose edge has its pixels by the fill rules goes over one whose edge has not, both flat (X-major) or both
             steep; inside, a polygon's first line over the inside of another's last one, and either against a flat edge (needs 4)
 65536 Z23   Z-buffer depth at a span's ends without its lowest bit
131072 WZ16  W-buffer depth from the pixel's 16-bit W, moved back by the polygon's normalization

 On the DS's dstrip2 pictures of 2026-12-31 (docs/results/3d-rules-20261230/masks.md), 262144 and 524288 NDS_MiSTer 1604cd06's too:
262144 SHQ   masks and shadows pass only where they are nearer, never at equal depth; a mask that fails on top leaves the lower layer's bit
524288 THIN  an edge the fill rules leave out is drawn where the pixel's alpha is below 31 (A3I5 and A5I3 with blending on)
1048576 FPUSH  with 8192: a front polygon's line is the back too where the slopes meet, the right one upright and the left one not

 The last four of NDS_MiSTer 1604cd06 (docs/results/3d-rules-20261230/four.md), 2026-01-01:
2097152 MIX6   a mixed color of a 4x4 block has 6 bits a channel, not 5
4194304 LAYID  each layer keeps the last translucent polygon's ID under an opaque pixel too, and a translucent one of that ID is not drawn there; a shadow
               of alpha 31 leaves a pixel's translucent flag, ID and depth as they are
8388608 EMPAIR edge marking without antialiasing keeps the lower layer too: where the fill rules give a left or right edge's pixel to its neighbour and the
               layer below has that neighbour's edge, equally flat or steep, its color shows, unless the pixel is marked
16777216 LOWT  a translucent pixel over an edge goes into the lower layer only if it passes the depth test there

Evidence: docs/results/mister-core-20261230. EDGEOWN, WODD, TEXRND8, COV19 and the whole steps of ZSTEP_X come from
NDS_MiSTer (and FD72, its commit fd72af86; Jamie Blanks and contributors, GPL-3.0; https://github.com/MiSTer-devel/NDS_MiSTer rtl/video3d)."""
import re, sys
from pathlib import Path
d = Path(sys.argv[1]).parent
def sub(s, a, b, n=1):
    assert s.count(a) == n, (a, s.count(a))
    return s.replace(a, b)
h = (d / 'GPU3D_Soft.h').read_text()
h = sub(h, "class SoftRenderer3D : public", "extern unsigned g3d_rules; extern bool g3d_wh;\nclass SoftRenderer3D : public")
i = h.index("InterpolateZ("); j = h.index("s64 f = ((s64)x << 17) / xdiff;", i)
h = h[:j] + """if (g3d_rules & (dir ? 2 : 1))
                    {
                        s64 a = z1 > z0 ? (s64)z1 - z0 : (s64)z0 - z1, o;
                        if (dir) return z0 + (s32)((((s64)z1 - z0) * ((x * ((1 << 18) / xdiff)) >> 9)) >> 9);
                        else o = ((a >> 1) / xdiff) * 2 * x;
                        return z1 > z0 ? z0 + (s32)o : z0 - (s32)o;
                    }
                    """ + h[j:]
i = h.index("constexpr s32 Interpolate("); j = h.index("if (y0 < y1)\n                        return y0 + (s32)(((s64)(y1-y0) * f + bias) >> 17);", i)
h = h[:j] + """if (bias && (g3d_rules & 256))
                    {
                        s64 p = (s64)(y1 - y0) * f, m = dir ? 0x1FE000 : 0x1F000;
                        return y0 + (s32)(p >> 17) + (y1 > y0 && !(y0 & (dir ? 1 : 15)) && (p & m) == m);
                    }
                    if (bias && (g3d_rules & 16))
                    {
                        s32 u = (((y0 & 0x1FFFF) >> 5) - ((y1 & 0x1FFFF) >> 5)) & 0xFFF, m = (u & 0x800) ? (~u & 0x7FF) : (u & 0x7FF);
                        if (m < (xdiff >> 2)) bias = 0;
                    }
                    """ + h[j:]
a = "this->w0n = w0;\n                this->w0d = w0;\n                this->w1d = w1;\n"
i = h.index(a)
h = h[:i + len(a)] + "                if (wbuffer && (g3d_rules & 8)) { this->w0n = w0 & ~1; this->w1d = w1 & ~1; this->w0d = (w0 & ~1) + ((w0 & ~w1 & 1) << 1); }\n" + h[i + len(a):]
i = h.index("*coverage = (1<<31) | ((startcov & 0x3FF) << 12)")
h = h[:i] + """if (g3d_rules & 32)
            {
                s32 q = ((ylen << 19) + xlen - 1) / xlen;
                s32 sx = dx >> 18, len = (side ^ Negative) ? (dx >> 18) - ((dx-Increment) >> 18) : ((dx+Increment) >> 18) - (dx >> 18);
                if (side) sx = Negative ? sx + len - 1 : sx - len + 1;
                if (Negative) sx--;
                startcov = (s32)((((s64)(2 * sx + 1) * q) >> 10) & 0x3FF) ^ (Negative ? 0x3FF : 0);
            }
            """ + h[i:]
i = h.index("constexpr s32 InterpolateZ(")
h = h[:i] + """s32 InterpolateW(s32 a, s32 b) const
        {
            g3d_wh = !wbuffer && !linear && xdiff != 0 && (((s64)(b - a) * yfactor) >> 8 & 1);
            // (the core: W stays the upper vertex's on an edge that is linear because its w >> 8 are equal. 4 px of the DS's pictures see it)
            if ((g3d_rules & 256) && linear && !wbuffer) return a;
            return Interpolate(a, b);
        }

        // FD72, along X: w0, w1 with their half steps below 8000h; from there w >> 8 only on a span 256 wide
        void HalfW(s32 w0, s32 w1, bool h0, bool h1)
        {
            if (!(g3d_rules & 256) || wbuffer) return;
            if (w0 < 0x8000 && w1 < 0x8000) { w0n = w0d = w0 * 2 + h0; w1d = w1 * 2 + h1; }
            else if (xdiff < 256) { w0n = w0d = w0; w1d = w1; }
        }

        """ + h[i:]
h = sub(h, "            XMajor = false;\n", "            XMajor = false;\n            ylen = 0;\n")
h = sub(h, "            dx += (y - y0) * Increment;\n", "            dxn = y - y0; dxi = dx;\n            dx += XMajor && (g3d_rules & 256) ? (dxn * Increment) & ~511 : dxn * Increment;\n")
h = sub(h, "            dx += Increment;\n            y++;\n", "            dx += Increment;\n            y++;\n            if (XMajor && (g3d_rules & 256)) dx = dxi + ((++dxn * Increment) & ~511);\n")
h = sub(h, "        s32 dx;\n", "        s32 dx, dxn, dxi;\n")
h = sub(h, "if constexpr (swapped)\n                    *coverage = 0;", "if (swapped || ((g3d_rules & 256) && ylen == 0))\n                    *coverage = 0;")
h = sub(h, "                if (((dx + Increment - 1) >> 18) != (dx >> 18)) cov = 31;", """                if (g3d_rules & 256)
                {
                    if (Increment == 0x40000) cov = 15;
                    else if ((((dx & ~511) + Increment) >> 18) != (dx >> 18)) cov = 31;
                }
                else if (((dx + Increment - 1) >> 18) != (dx >> 18)) cov = 31;""")
(d / 'GPU3D_Soft.h').write_text(h)
c = (d / 'GPU3D_Soft.cpp').read_text()
for v in ("vlcur", "vlnext", "vrcur", "vrnext"):
    c = sub(c, v + "->FinalColor[0] & ~0xF", "ToonRed(" + v + ")")
c = sub(c, "static thread_local u32 DsToonIndex;", """static thread_local u32 DsToonIndex;
static s32 ToonRed(const Vertex* v) { return (v->FinalColor[0] & ~0xF) | ((g3d_rules & 1024) ? v->FinalColor[1] >> 4 & 0xF : 0); }""")
i = c.index("bool DepthTest_Equal_Z")
c = c[:i] + """bool g3d_wh;   // the half step of the last InterpolateW
unsigned g3d_rules = getenv("G3D_RULES") ? strtoul(getenv("G3D_RULES"), nullptr, 0) : 0;
// EDGEOWN: the class of an opaque pixel, kept in attribute bits 18:16. An edge is {X-major, leaning left}; the fill rules
// give an edge's pixels to a left edge unless it is {1,0}, and to a right edge only if it is {1,0}. 0: none
//   1 / 2 / 4  a right edge {0,0} / {0,1} / {1,1}     3  a left edge {1,0}     5  inside, on the polygon's last line
static u32 OwnClass(bool edge, bool right, bool xm, bool neg, bool last)
{
    if (!edge) return last ? 5 : 0;
    if (right) return !xm ? (neg ? 2 : 1) : neg ? 4 : 0;
    return xm && !neg ? 3 : 0;
}
// a pixel at the same depth goes over dst when its edge owns the pixels and dst is the other polygon's side of it
static bool OwnTie(u32 dst, bool right, bool xm, bool neg, bool last)
{
    if (right) return xm && !neg && dst == 3;
    if (!xm) return dst == 1 || (neg && dst == 2);
    return neg && (dst == 4 || (last && dst == 5));
}
// FD72: and a polygon's first line, inside, goes over the inside of another's last line
#define OWNTIE(dz) ((g3d_rules & 4) && (own_e || (own_f && (g3d_rules & 256))) && !(polygon->Attr & (1<<14)) && !polygon->IsShadow && (s32)(dz) == z && \\
    !(dstattr & (1<<22)) && (polygon->FacingView || (dstattr & 16)) && (own_e ? OwnTie((dstattr >> 16) & 7, own_r, own_x, own_n, own_l) : ((dstattr >> 16) & 7) == 5))
""" + c[i:]
i = c.index("void SoftRenderer3D::RenderPolygonScanline"); r = c[i:]
j = r.index("    // part 1: left edge")
r = r[:j] + """    bool own_s = interp_start == &rp->SlopeR.Interp, own_f = y == (s32)polygon->YTop, own_l = y != (s32)polygon->YTop && y == (s32)polygon->YBottom - 1;
    bool own_e = true, own_r = false, own_x = own_s ? rp->SlopeR.XMajor : rp->SlopeL.XMajor, own_n = own_s ? rp->SlopeR.Negative : rp->SlopeL.Negative;
""" + r[j:]
r = sub(r, "    // part 2:", "    own_e = false;\n    // part 2:") if "    // part 2:" in r else sub(r, "    // part 2", "    own_e = false;\n    // part 2")
r = sub(r, "    // part 3: right edge", "    own_e = own_r = true; own_x = own_s ? rp->SlopeL.XMajor : rp->SlopeR.XMajor; own_n = own_s ? rp->SlopeL.Negative : rp->SlopeR.Negative;\n    // part 3: right edge")
e = r.index("\nvoid SoftRenderer3D::", 10) if "\nvoid SoftRenderer3D::" in r[10:] else len(r)
b, rest = r[:e], r[e:]
b = sub(b, "if (!fnDepthTest(DepthBuffer[pixeladdr], z, dstattr))", "if (!fnDepthTest(DepthBuffer[pixeladdr], z, dstattr) && !OWNTIE(DepthBuffer[pixeladdr]))", 6)
b = sub(b, "u32 attr = polyattr | edge;", "u32 attr = polyattr | edge | ((g3d_rules & 4) ? OwnClass(own_e, own_r, own_x, own_n, own_l) << 16 : 0);", 3)
c = c[:i] + b + rest
for v in 'LR':
    l = f's32 w{v.lower()} = rp->Slope{v}.Interp.Interpolate(polygon->FinalW[rp->CurV{v}], polygon->FinalW[rp->NextV{v}]);'
    c = sub(c, l, l.replace('Interpolate(', 'InterpolateW(') + f' bool h{v.lower()} = g3d_wh;', 2)
l = 'Interpolator<0> interpX(xstart, xend+1, wl, wr, polygon->WBuffer);'
c = sub(c, l, l + ' interpX.HalfW(wl, wr, hl, hr);', 2)
c = sub(c, 'std::swap(wl, wr);', 'std::swap(wl, wr); std::swap(hl, hr);', 2)
# SMALL16
h = (d / 'GPU3D_Soft.h').read_text()
h = sub(h, "    u8 StencilBuffer[256*2];", "    static u8 StencilBuffer[256*2]; static bool PrevM[2];")
(d / 'GPU3D_Soft.h').write_text(h)
c = sub(c, "bool g3d_wh;   //", "u8 SoftRenderer3D::StencilBuffer[512]; bool SoftRenderer3D::PrevM[2];\nbool g3d_wh;   //")
i = c.index("void SoftRenderer3D::RenderShadowMaskScanline"); j = c.index("void SoftRenderer3D::RenderPolygonScanline"); m, r = c[i:j], c[j:]
m = sub(m, "if (!PrevIsShadowMask)", "if ((g3d_rules & 4096) ? !PrevM[y&1] : !PrevIsShadowMask)")
m = sub(m, "    PrevIsShadowMask = true;", "    PrevIsShadowMask = true; PrevM[y&1] = true;")
m = sub(m, "if (polyalpha <= GPU3D.RenderAlphaRef) return;", "if (polyalpha <= GPU3D.RenderAlphaRef && !(g3d_rules & 4096)) return;")
m, n = re.subn(r"if \(dstattr & (0xF|EdgeMask)\)", r"if ((dstattr & \1) && (!(g3d_rules & 4096) || (GPU3D.RenderDispCnt & 16)))", m); assert n == 3, n   # (without antialiasing nothing shows the lower layer)
m = sub(m, "            StencilBuffer[256*(y&0x1) + x] = 1;", "            StencilBuffer[256*(y&0x1) + x] = (g3d_rules & 262144) ? StencilBuffer[256*(y&0x1) + x] | 1 : 1;", 3)
m = sub(m, "if (wireframe && !edge) x", "if (wireframe && !edge && !(g3d_rules & 4096)) x")
r = sub(r, "    PrevIsShadowMask = false;", "    PrevIsShadowMask = false; if (polygon->IsShadow) PrevM[y&1] = false;\n    if ((g3d_rules & 4096) && polygon->IsShadow && !((polygon->Attr >> 16) & 0x1F)) { rp->XL = rp->SlopeL.Step(); rp->XR = rp->SlopeR.Step(); return; }")
r = sub(r, "        if (alpha == 31)\n", "        if (alpha == 31 && !((g3d_rules & 4096) && polygon->IsShadow))\n", 3)
r = sub(r, "if ((dstattr & 0xF) && (pixeladdr < BufferSize))", "if ((dstattr & 0xF) && (pixeladdr < BufferSize) && !((g3d_rules & 4096) && alpha == 31))", 3)
for e in "lr":
    a, b = r.split(f"xcov += ({e}_edgecov & 0x3FF);")
    k = a.rindex("xcov >> 5"); a = a[:k] + "xc0 >> 5" + a[k + 9:]
    k = a.rindex("        u32 pixeladdr = FirstPixelOffset")
    a = a[:k] + f"        s32 xc0 = xcov; if ((g3d_rules & 4096) && ({e}_edgecov & (1<<31))) xcov += {e}_edgecov & 0x3FF;\n" + a[k:]
    r = a + f"if (!(g3d_rules & 4096)) xcov += {e}_edgecov & 0x3FF;" + b
c = c[:i] + m + r
c = sub(c, "    PrevIsShadowMask = false;\n\n    SetupRenderThread();", "    PrevIsShadowMask = false;\n    static const bool keep = getenv(\"G3D_KEEP\");   // the bench keeps the stencil from picture to picture\n    if (!keep) { memset(StencilBuffer, 0, sizeof StencilBuffer); PrevM[0] = PrevM[1] = false; }\n\n    SetupRenderThread();")
c = sub(c, "        if (blendmode & 0x1)\n        {\n            // decal\n", "        if ((g3d_rules & 4096) && wireframe && !talpha && ((polygon->TexParam >> 26) & 0x7) != 7) tr = tg = tb = 0;\n        if (blendmode & 0x1)\n        {\n            // decal\n")
# THIN
i = c.index("void SoftRenderer3D::RenderPolygonScanline"); r = c[i:]
r = sub(r, "    // interpolate attributes along Y\n", """    bool lthin = false, rthin = false;
    { u32 tf = polygon->TexParam >> 26 & 7; if ((g3d_rules & 524288) && (GPU3D.RenderDispCnt & 9) == 9 && !wireframe && (tf == 1 || tf == 6)) { lthin = !l_filledge; rthin = !r_filledge; l_filledge = r_filledge = true; } }
    // interpolate attributes along Y
""")
a = "        if (alpha <= GPU3D.RenderAlphaRef) continue;\n"; q = r.split(a); assert len(q) == 4, len(q)
c = c[:i] + q[0] + a + "        if (alpha == 31 && lthin) continue;\n" + q[1] + a + q[2] + a + "        if (alpha == 31 && rthin) continue;\n" + q[3]
# FACE, EQD, PAIR, Z23, WZ16
c = sub(c, "    xend = rp->XR;\n", "    xend = rp->XR;\n    const bool face = G3dFace(rp); if (face) polyattr &= ~16u; else polyattr |= 16;\n", 2)
c = sub(c, "    if (!polygon->FacingView) polyattr |= (1<<4);\n", "", 2)
c, n = re.subn(r"!fnDepthTest\((.*?), z, ", r"!G3dPass(polygon, fnDepthTest, face, \1, z, ", c); assert n == 12, n
i = c.index("#define OWNTIE(dz)"); j = c.index("bool DepthTest_Equal_Z", i)
c = c[:i] + c[i:j].replace("#define OWNTIE(dz) (", "#define OWNTIE(dz) ((g3d_rules & 32768) ? PairTie(polygon, face, (s32)(dz) == z, dstattr, own_e, own_r, own_x, own_n, own_f) : ").replace("polygon->FacingView", "face") + """// PAIR: a pixel's kind for the ones after it, {its edge has it not, flat}
static u32 PairClass(bool edge, bool right, bool xm, bool neg, bool last)
{
    if (!edge) return last ? 3 : 1;
    return ((xm && !neg) != right ? 2 : 0) | (xm ? 1 : 0);
}
static bool PairTie(const Polygon* p, bool face, bool eq, u32 dst, bool edge, bool right, bool xm, bool neg, bool first)
{
    if (!eq || (p->Attr & (1<<14)) || p->IsShadow || (dst & (1<<22)) || !(face || (dst & 16))) return false;
    bool own = edge ? (xm && !neg) == right : first;
    return own && (dst & (2<<16)) && !(dst & (1<<16)) == !(edge ? xm : true);
}
static bool G3dPass(const Polygon* p, bool (*fn)(s32,s32,u32), bool face, s32 dz, s32 z, u32 da)
{
    if ((g3d_rules & 262144) && !(p->Attr & (1<<14)) && (p->Attr & 0x30) == 0x30) return z < dz;
    if ((p->Attr & (1<<14)) || !(g3d_rules & (8192|16384))) return fn(dz, z, da);
    bool db = (da & 0x400010) == 0x10, df = (da & 0x400010) == 0;
    if (p->WBuffer || (g3d_rules & 16384)) return face && db ? z <= dz : z < dz;
    return face ? (db ? z <= dz + 1 : z < dz) : df ? z < dz - 1 : z < dz;
}
// WZ16: the pixel's W back to 24 bits
static s32 G3dWz(const Polygon* p, s32 z)
{
    if (!p->WBuffer || !(g3d_rules & 131072)) return z;
    u32 m = 0; for (u32 i = 0; i < p->NumVertices; i++) m |= p->FinalZ[i];
    int s = m >> 20 ? 8 : m >> 16 ? 4 : m >> 12 ? 0 : m >> 8 ? -4 : m >> 4 ? -8 : -12;
    return s >= 0 ? z << s : z >> -s;
}
""" + c[j:]
c = sub(c, "? OwnClass(own_e, own_r, own_x, own_n, own_l) << 16", "? ((g3d_rules & 32768) ? PairClass : OwnClass)(own_e, own_r, own_x, own_n, own_l) << 16", 3)
c, n = re.subn(r"interpX\.InterpolateZ\(zl, zr\)", "G3dWz(polygon, interpX.InterpolateZ(zl, zr))", c); print("depth reads", n)
a = "polygon->FinalZ[rp->NextVR]);\n"
c = sub(c, a, a + "    if ((g3d_rules & 65536) && !polygon->WBuffer) { zl &= ~1; zr &= ~1; }\n    if ((g3d_rules & 131072) && polygon->WBuffer) { zl = wl; zr = wr; }\n", 2)
i = c.index("void SoftRenderer3D::RenderShadowMaskScanline")
c = c[:i] + """bool SoftRenderer3D::G3dFace(const RendererPolygon* rp)
{
    const Polygon* p = rp->PolyData;
    if (!(g3d_rules & 8192)) return p->FacingView;
    if (p->YTop == p->YBottom) return true;
    if (p->FacingView) return rp->XL < rp->XR || (rp->XL == rp->XR && !((g3d_rules & 1048576) && rp->SlopeR.Increment == 0 && rp->SlopeL.Increment != 0));
    return rp->XL > rp->XR || (rp->XL == rp->XR && rp->SlopeR.Increment == 0) || (rp->SlopeL.Increment == rp->SlopeR.Increment
        && rp->SlopeL.Negative == rp->SlopeR.Negative && p->Vertices[rp->NextVL]->FinalPosition[0] == p->Vertices[rp->NextVR]->FinalPosition[0]);
}
""" + c[i:]
h = (d / 'GPU3D_Soft.h').read_text()
h = sub(h, "    void RenderPolygonScanline(RendererPolygon* rp, s32 y);", "    void RenderPolygonScanline(RendererPolygon* rp, s32 y);\n    static bool G3dFace(const RendererPolygon* rp);")
(d / 'GPU3D_Soft.h').write_text(h)
# MIX6
i = c.index("            DsTex4x4Mode = (palinfo >> 14) & 1;\n")
c = c[:i] + "            DsMix = false;\n" + c[i:]
c = sub(c, "static thread_local bool DsTex4x4Mode = false;", "static thread_local bool DsTex4x4Mode = false; static thread_local bool DsMix; static thread_local unsigned char DsMix6[3];")
q = c.split("                    *color = r | g | b;\n"); assert len(q) == 4, len(q)
c = q[0]
for k, w in enumerate(("1, 1, 0", "5, 3, 2", "3, 5, 2")):
    c += "                    *color = r | g | b; DsMix = true; for (int i = 0; i < 3; i++) DsMix6[i] = G3dMix(color0 >> (5*i) & 31, color1 >> (5*i) & 31, " + w + ");\n" + q[k + 1]
c = sub(c, "void SoftRenderer3D::TextureLookup(", "static u8 G3dMix(u32 a, u32 b, int ka, int kb, int sh) { return (a * ka + b * kb) >> sh; }\nvoid SoftRenderer3D::TextureLookup(")
a = "        if ((g3d_rules & 4096) && wireframe && !talpha"
c = sub(c, a, "        if ((g3d_rules & 2097152) && ((polygon->TexParam >> 26) & 0x7) == 5 && DsMix) { tr = DsMix6[0]; tg = DsMix6[1]; tb = DsMix6[2]; }\n" + a)
# LAYID
i = c.index("void SoftRenderer3D::PlotTranslucentPixel"); j = c.index("{\n", i) + 2
c = c[:i] + """// LAYID, EMPAIR: beside a pixel's attributes: bit 0 its layer had a translucent pixel (G3dTid its ID), 1 an edge that has its pixels by the fill rules
// (an upright right one too), 3 one that has not, 2 flat (X-major)
static u8 G3dTid[G3D_PIX * 2], G3dEx[G3D_PIX * 2];
static bool G3dEm(u32 dc) { return (g3d_rules & 8388608) && (dc & 0x30) == 0x20; }
""" + c[i:j] + """    if (g3d_rules & 4194304)
    {
        u32 da = AttrBuffer[pixeladdr], id = (polyattr >> 24) & 63; bool keep = (color >> 24) == 31;
        if (shadow && ((da >> 24) & 63) == id) return;
        if ((shadow ? (da >> 22) & 1 : G3dEx[pixeladdr] & 1) && G3dTid[pixeladdr] == id) return;
        u32 na = (da & 0xFF409F1F) | (da & (1<<22) ? 0 : da & 0x70000);
        if (!(polyattr & (1<<15))) na &= ~(1<<15);
        if (!keep) { na = (na & ~0x7F0000) | (1<<22) | id << 16; G3dEx[pixeladdr] |= 1; G3dTid[pixeladdr] = id; }
        ColorBuffer[pixeladdr] = AlphaBlend(color, ColorBuffer[pixeladdr], color >> 24);
        if (z != -1 && !keep) DepthBuffer[pixeladdr] = z;
        AttrBuffer[pixeladdr] = na;
        return;
    }
""" + c[j:]
c, n = re.subn(r"( +)AttrBuffer\[pixeladdr\+BufferSize\] = AttrBuffer\[pixeladdr\];\n", r"\1AttrBuffer[pixeladdr+BufferSize] = AttrBuffer[pixeladdr]; G3dTid[pixeladdr+BufferSize] = G3dTid[pixeladdr]; G3dEx[pixeladdr+BufferSize] = G3dEx[pixeladdr];\n", c); assert n == 3, n
a = "            DepthBuffer[pixeladdr] = z;\n            ColorBuffer[pixeladdr] = color;\n            AttrBuffer[pixeladdr] = attr;\n"
c = sub(c, a, """            if (G3dEm(GPU3D.RenderDispCnt) && (attr & 0xF) && pixeladdr < BufferSize)
            {
                ColorBuffer[pixeladdr+BufferSize] = ColorBuffer[pixeladdr]; DepthBuffer[pixeladdr+BufferSize] = DepthBuffer[pixeladdr];
                AttrBuffer[pixeladdr+BufferSize] = AttrBuffer[pixeladdr]; G3dTid[pixeladdr+BufferSize] = G3dTid[pixeladdr]; G3dEx[pixeladdr+BufferSize] = G3dEx[pixeladdr];
            }
            G3dEx[pixeladdr] = (G3dEx[pixeladdr] & 1) | (!own_e ? 0 : (((own_x && !own_n) == own_r || (own_r && !own_x && own_u)) ? 2 : 8) | (own_x ? 4 : 0));
""" + a, 3)
a = "    bool own_e = true, own_r = false,"
c = sub(c, a, "    const bool own_u = (own_s ? rp->SlopeL.Increment : rp->SlopeR.Increment) == 0;   // the right edge is upright\n" + a)
# (without antialiasing nothing shows the lower layer, but for EMPAIR)
c, n = re.subn(r"\(GPU3D\.RenderDispCnt & 16\)\)\)", "(GPU3D.RenderDispCnt & 16) || G3dEm(GPU3D.RenderDispCnt)))", c); assert n == 3, n
c = sub(c, "    if (GPU3D.RenderDispCnt & (1<<4))\n    {\n        // anti-aliasing\n", """    if (G3dEm(GPU3D.RenderDispCnt))
        for (int x = 0; x < 256; x++)
        {
            u32 a = FirstPixelOffset + (y*ScanlineWidth) + x, b = a + BufferSize, at = AttrBuffer[a];
            if (!(at & 0xF) || (at & (1<<22)) || (at & 0x1F00) == 0x1000 || !(G3dEx[a] & 8)) continue;
            if ((G3dEx[b] & 2) && (AttrBuffer[b] & 0xF) && !(G3dEx[b] & 4) == !(G3dEx[a] & 4)) ColorBuffer[a] = ColorBuffer[b];
        }

    if (GPU3D.RenderDispCnt & (1<<4))
    {
        // anti-aliasing
""")
i = c.index("void SoftRenderer3D::ClearBuffers()"); j = c.index("{\n", i) + 2
c = c[:j] + "    static_assert(G3D_PIX == BufferSize); memset(G3dTid, 0, sizeof G3dTid); memset(G3dEx, 0, sizeof G3dEx);\n" + c[j:]
# LOWT
a = "            if ((dstattr & 0xF) && (pixeladdr < BufferSize) && !((g3d_rules & 4096) && alpha == 31))\n"
c = sub(c, a, a.replace("alpha == 31))", "alpha == 31) && (!(g3d_rules & 16777216) || G3dLow(pixeladdr + BufferSize)))"), 3)
i = c.index("void SoftRenderer3D::RenderPolygonScanline")
c = c[:i] + sub(c[i:], "    // part 1: left edge\n", """    auto G3dLow = [&](u32 pixeladdr) { s32 z = G3dWz(polygon, interpX.InterpolateZ(zl, zr)); u32 dstattr = AttrBuffer[pixeladdr];
        return G3dPass(polygon, fnDepthTest, face, DepthBuffer[pixeladdr], z, dstattr) || OWNTIE(DepthBuffer[pixeladdr]); };
    // part 1: left edge
""")
c = c.replace("bool g3d_wh;   //", "enum { G3D_PIX = 258 * (G3D_LINES + 2) };\nbool g3d_wh;   //", 1)
if "#include <stdlib.h>" not in c: c = "#include <stdlib.h>\n" + c
(d / 'GPU3D_Soft.cpp').write_text(c)
