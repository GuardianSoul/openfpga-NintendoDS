/* dmaphase.nds: how long a DMA of 2,048 words from main RAM to VRAM (bank B as LCDC) takes, by the line it starts on.
   The Pocket's dmaslip runs showed some main->VRAM copies up to 1,900 cycles longer (docs/core-vs-ds.md, "main -> VRAM");
   the DS never does. GTA: Chinatown Wars counts on the DS's 2,600 bytes a line when it uploads textures in the VBlank.
   Copies run back to back through FRAMES frames; check b holds, for starts on lines 10b..10b+9, longest * 65536 + shortest
   (system cycles). Check 27 the shortest of all, 28 the number of copies, 29 those over 5 % longer than the shortest.
   It goes on after the first verdict and keeps the longest (for the Pocket: read them off the screen). */
#include "../common/con.h"
#include "../common/results.h"

#define TM0D  R16(0x04000100)
#define TM0C  R16(0x04000102)
#define TM1D  R16(0x04000104)
#define TM1C  R16(0x04000106)
#define VCOUNT (R16(0x04000006) & 0x1FF)
#define BINS 27
#define WORDS 2048
#define FRAMES 6

static inline u32 now32(void)
{
    u16 h = TM1D, l = TM0D, h2 = TM1D;
    if (h != h2) { l = TM0D; h = h2; }
    return ((u32)h << 16) | l;
}
static u32 src[WORDS] __attribute__((aligned(32)));
static u32 mx[BINS], mn[BINS];

int main(void)
{
    con_init();
    TM0C = 0; TM1C = 0; TM0D = 0; TM1D = 0;
    TM1C = (1 << 7) | (1 << 2);
    TM0C = (1 << 7);
    R8(0x04000241) = 0x80;                       /* VRAM B: LCDC, 0x06820000 */
    for (int b = 0; b < BINS; b++) mn[b] = 0xFFFF;
    res_begin("dmaphase: max/min by line", 30);
    u32 n = 0, slow = 0, best = 0xFFFF;
    for (int pass = 0;; pass++) {
        for (int f = 0, p = VCOUNT; f < FRAMES;) {
            int l = VCOUNT;
            if (l < p) f++;
            p = l;
            R32(0x040000D4) = (u32)src;
            R32(0x040000D8) = 0x06820000;
            u32 t0 = now32();
            R32(0x040000DC) = (1u << 31) | (1u << 26) | WORDS;
            while (R32(0x040000DC) & (1u << 31)) {}
            u32 t = now32() - t0;
            if (t > 0xFFFF) t = 0xFFFF;
            int b = l / 10;
            if (t > mx[b]) mx[b] = t;
            if (t < mn[b]) mn[b] = t;
            if (t < best) best = t;
            if (t > best + best / 20) slow++;
            n++;
        }
        for (int b = 0; b < BINS; b++) res_record(b, "LINES/10", mx[b] << 16 | mn[b], 1);
        res_record(27, "SHORTEST", best, 1);
        res_record(28, "COPIES", n, 1);
        res_record(29, "SLOW", slow, slow == 0);
        if (!pass) res_finish();
    }
}
