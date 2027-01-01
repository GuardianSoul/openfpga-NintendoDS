/* blacksweep.nds: does a late event turn a whole 3D frame black? A full-screen quad with a 256-colour texture (bank B, palette bank E),
   a new 3D frame every second DS frame, as GTA: Chinatown Wars. Three runs, a case a new 3D frame:
     T: the texture and palette banks are the CPU's from line 192 and go back at line 200 + n (n 0..39)
     S: SWAP_BUFFERS is written at line (170 + 2n) mod 263 (n 0..47), the scene before it
     P: as T, with 8 KiB copied into the texture by DMA right before the banks go back
   The bottom screen shows the case, a number that a screenshot gives beside its top picture: white-yellow stripes, or black. */
#include "../common/con.h"
#include "../common/results.h"
#include "../common/ipc.h"

#define GX(o)          R32(0x04000400 + (o))
#define DISP3DCNT      R16(0x04000060)
#define CLEAR_COLOR    R32(0x04000350)
#define CLEAR_DEPTH    R16(0x04000354)
#define MTX_MODE       GX(0x040)
#define MTX_IDENTITY   GX(0x054)
#define COLOR          GX(0x080)
#define TEXCOORD       GX(0x088)
#define VTX_16         GX(0x08C)
#define POLYGON_ATTR   GX(0x0A4)
#define TEXIMAGE_PARAM GX(0x0A8)
#define PLTT_BASE      GX(0x0AC)
#define BEGIN_VTXS     GX(0x100)
#define END_VTXS       GX(0x104)
#define SWAP_BUFFERS   GX(0x140)
#define VIEWPORT       GX(0x180)
#define VC             (R16(0x04000006) & 0x1FF)

/* the run it starts with, in the low byte: patched in the .nds for simulations that take one run each */
static const volatile u32 first = 0x5AFE7700;
static u32 src[2048] __attribute__((aligned(32)));
static void vtx(s32 x, s32 y) { VTX_16 = (u32)(x & 0xFFFF) | ((u32)y << 16); VTX_16 = 0; }
static void scene(void)
{
    MTX_MODE = 0; MTX_IDENTITY = 0; MTX_MODE = 3; MTX_IDENTITY = 0; MTX_MODE = 2; MTX_IDENTITY = 0;
    POLYGON_ATTR = (31u << 16) | (3u << 6);
    TEXIMAGE_PARAM = (3u << 16) | (5u << 20) | (4u << 23) | (4u << 26);     /* slot 0, 256 x 128, 256 colours, repeat */
    PLTT_BASE = 0;
    BEGIN_VTXS = 1; COLOR = 0x7FFF;
    TEXCOORD = 0;                             vtx(-4096, -4096);
    TEXCOORD = 128u * 16 << 16;               vtx(-4096,  4095);
    TEXCOORD = 256u * 16 | (128u * 16 << 16); vtx( 4095,  4095);
    TEXCOORD = 256u * 16;                     vtx( 4095, -4096);
    END_VTXS = 0;
}
static void at(int line) { while (VC == (u32)line) {} while (VC != (u32)line) {} }
static void take(void) { VRAMCNT(1) = 0x80; VRAMCNT(4) = 0x80; }
static void give(void) { VRAMCNT(1) = 0x83; VRAMCNT(4) = 0x83; }

int main(void)
{
    con_init();
    IPCFIFOCNT = FIFO_ENABLE | FIFO_ERROR | FIFO_SEND_CLEAR;
    POWCNT1 = 0x820F;
    for (int i = 0; i < 2048; i++) src[i] = 0x01010101u * (1 + (i >> 4 & 3));
    take();
    for (int i = 0; i < 8192; i++) ((volatile u32 *)0x06820000)[i] = src[i & 2047];
    for (int i = 0; i < 256; i++) ((volatile u16 *)0x06880000)[i] = i & 1 ? 0x7FFF : 0x03FF;
    give();
    DISP3DCNT = 1; CLEAR_COLOR = 31u << 16; CLEAR_DEPTH = 0x7FFF;          /* black behind it */
    VIEWPORT = (191u << 24) | (255u << 16);
    DISPCNT_A = 0x00010108;
    for (int f = 0; f < 3; f++) { scene(); SWAP_BUFFERS = 0; wait_vblank(); }
    for (;;) {
        for (int m = first & 3; m < 3; m++)
            for (int n = 0; n < (m == 1 ? 48 : 40); n++) {
                int l = m == 1 ? (170 + 2 * n) % 263 : 200 + n;
                scene();
                if (m == 1) { at(l); SWAP_BUFFERS = 0; con_printf(1, 1, 2, 0, "S %d    ", l); wait_vblank(); }
                else {
                    at(150); SWAP_BUFFERS = 0; con_printf(1, 1, 2, 0, "%s %d    ", m ? "P" : "T", l);
                    at(192); take(); at(l);
                    if (m == 2) {
                        R32(0x040000D4) = (u32)src; R32(0x040000D8) = 0x06820000; R32(0x040000DC) = (1u << 31) | (1u << 26) | 2048;
                        while (R32(0x040000DC) & (1u << 31)) {}
                    }
                    give();
                }
                wait_vblank();
            }
    }
}
