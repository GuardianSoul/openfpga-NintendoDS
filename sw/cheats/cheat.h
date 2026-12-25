// The cheat programs: what the ARM9's reader (read9.c, at the start) and the ARM7's code runner (run7.s, once a frame) share
// (docs/results/cheats-20261222). nds_cheat.bin, 16 KiB, is loaded by the Pocket at bridge 0x60240000 (SDRAM byte 0x3C0000: the
// ARM9's 0x06840000, VRAM bank C with nds_ss's page 7), the Cheat Manager's nds.bin after it at 0x60244000.
//   0x0000 the ARM7's program   0x0800 the reader   0x3FC0 the header boot9.s looks for
// SRAM 0x28000, 16 KiB: the ARM7's 0x00018000, the ARM9's 0x03828000 in nds_ss's mode:
//   0x0000 the ARM7's program   0x0800 struct list   to 0x3E00 codes   0x4000 the ARM7's stack (down)
typedef unsigned char u8; typedef unsigned short u16; typedef unsigned int u32;
#define AT(t, a) ((t)(a))
#define R8(a)  (*AT(volatile u8*, a))
#define R16(a) (*AT(volatile u16*, a))
#define R32(a) (*AT(volatile u32*, a))
#define CTL 0x04000F1Cu                 // nds_ss: read bit 21 the cheats' trap, 22 cheats on; a byte write of CH_ACK to CTL + 3: on, and the trap taken
#define CH_ON 0x00400000u
#define CH_ACK 0x10u
#define HDR 0x027FFE00u                 // the cartridge header's copy in main RAM
// The DS's own menu first (Core Setting "Skip Firmware" Off): the header's copy is there from the start, and the boot indicator
// 0x027FFC40 is 1 long before the menu. Only as it starts the card does the firmware set its two boot messages to 7 and 6 (GBATEK,
// "BIOS RAM Usage"; traced with three games). The codes wait RUNS frames more, until the game has the DS
#define MSG9 0x027FF880u
#define MSG7 0x027FF884u
#define RUNS 8u
struct list { u32 id, n, started, counter, code[]; };      // the game code; codes (two words each); frames since the game's start, to RUNS; C5's counter
#define LIST7 AT(struct list*, 0x00018800u)
#define LIST9 AT(struct list*, 0x03828800u)
#define CODES_MAX ((0x3E00u - 0x0810u) / 8u)
