/* cleardef.nds, ARM9: the rear plane's depth when the program never sets it.
   CLEAR_DEPTH (0x04000354) starts at 0x7FFF, the farthest value, and some
   games rely on it (Umihara Kawase Shun Second Edition never writes it): with
   0 there every polygon is behind the rear plane and only the 2D shows. Two
   triangles are drawn and captured to VRAM bank D; the checks read a pixel
   inside one of them and one beside them. */
#include "../common/con.h"
#include "../common/results.h"
#include "../common/ipc.h"

#define GX(o)          R32(0x04000400 + (o))
#define DISP3DCNT      R16(0x04000060)
#define CLEAR_COLOR    R32(0x04000350)
#define DISPCAPCNT     R32(0x04000064)
#define VRAMCNT_D      R8(0x04000243)
#define CAPTURE        ((volatile u16 *)0x06860000)
#define MTX_MODE       GX(0x040)
#define MTX_IDENTITY   GX(0x054)
#define COLOR          GX(0x080)
#define VTX_16         GX(0x08C)
#define POLYGON_ATTR   GX(0x0A4)
#define BEGIN_VTXS     GX(0x100)
#define END_VTXS       GX(0x104)
#define SWAP_BUFFERS   GX(0x140)
#define VIEWPORT       GX(0x180)

static void vtx(s32 x, s32 y, s32 z)     /* 1.3.12 fixed point */
{
    VTX_16 = (u32)(x & 0xFFFF) | ((u32)y << 16);
    VTX_16 = (u32)(z & 0xFFFF);
}

static void scene(void)
{
    MTX_MODE = 0; MTX_IDENTITY = 0;          /* projection */
    MTX_MODE = 2; MTX_IDENTITY = 0;          /* position and vector */
    POLYGON_ATTR = (31u << 16) | (3u << 6);  /* alpha 31, front and back */
    BEGIN_VTXS = 0;                          /* triangles */
    COLOR = 0x001F;                          /* red */
    vtx(-3072, -2048, 0); vtx(0, 3072, 0); vtx(-512, -3072, 0);
    COLOR = 0x7C00;                          /* blue */
    vtx(512, 2048, 0); vtx(3584, 3072, 0); vtx(3072, -2560, 0);
    END_VTXS = 0;
}

int main(void)
{
    con_init();
    IPCFIFOCNT = FIFO_ENABLE | FIFO_ERROR | FIFO_SEND_CLEAR;
    POWCNT1 = 0x820F;                        /* LCDs, 2D A, render, geometry, 2D B, A on top */
    res_begin("CLEAR DEPTH", 2);
    DISP3DCNT = 0;
    CLEAR_COLOR = (31u << 16) | 0x03E0;      /* opaque green */
                                             /* CLEAR_DEPTH: left alone */
    VIEWPORT = (191u << 24) | (255u << 16);  /* 0,0 - 255,191 */

    VRAMCNT_D = 0x80;                        /* the LCDC view */
    DISPCNT_A = 0x00010108;                  /* mode 0, BG0 on, BG0 = 3D */
    for (int f = 0; f < 4; f++) { scene(); SWAP_BUFFERS = 0; wait_vblank(); }
    DISPCAPCNT = (1u << 31) | (1u << 24) | (3u << 20) | (3u << 16) | 16;   /* the 3D picture, 256 x 192, to bank D */
    for (int f = 0; f < 2; f++) { scene(); SWAP_BUFFERS = 0; wait_vblank(); }
    while (DISPCAPCNT >> 31) ;
    res_check(0, "TRIANGLE", CAPTURE[112 * 256 + 91] & 0x7FFF, 0x001F);
    res_check(1, "REAR PLANE", CAPTURE[180 * 256 + 130] & 0x7FFF, 0x03E0);
    res_finish();

    for (;;) { wait_vblank(); scene(); SWAP_BUFFERS = 0; }
}
