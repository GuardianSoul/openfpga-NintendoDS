// SPDX-License-Identifier: MIT
// Pocket top of the DS core, NDS (docs/phase2-integration.md, "Pocket
// shell"): rtl/ds's nds_top on Phase 1's platform. The APF shell (rtl/apf)
// is the Analogue template from MIRLO64, as in Phase 1.
//
// Data slots (data.json order; slot k's size is data-table word 2k+1):
//   0  ROM (ID 1), deferred: read only by target commands (the ROM cache)
//   1  bios9.bin (ID 2) at bridge 0x10000000     \ not deferred: the Pocket
//   2  bios7.bin (ID 3) at bridge 0x10100000      | writes them into SDRAM
//   3  firmware.bin (ID 4) at bridge 0x10200000  / before the core runs
//   4  the log (ID 9), nonvolatile, at bridge 0x40000000
//   last: nds_boot.bin (ID 12, BOOT_SRAM) at bridge 0x10300000, after the save (and the diagnostics log)
//
// Memories (docs/phase2-integration.md, "Placement"):
//   SDRAM  VRAM (656 KiB at 0), the save (512 KiB at 0x100000), BIOS/firmware (0x0800000), ROM cache table
//          and slots (Phase 1 layout), the stacked layout's bottom screen
//   PSRAM  die 0: DS main RAM (4 MiB)
// Clocks: the DS core on clk_sys (67.03 MHz); memory clients on clk_bus,
// crossed synchronously (nds_x2b); PSRAM and SDRAM controllers on clk_mem.
`default_nettype none
module core_top #(
    parameter integer CACHE_SLOTS = 12288,          // 48 MiB of 4 KiB slots
    parameter bit CACHE_PREFETCH = 1,               // nds_cart_cache sequential prefetch
    parameter bit SND_CAPTURE = 1'b1,               // TEMPORARY for the test build (docs/ds-rules.md): no sound capture units
    parameter integer LINK_FIX = 32639,            // card commands without an answer, or failing: nds_apf_host LINK_FIX, one bit a part (2048: Sleep in the middle of a read of the save, nds_save_read DEFER; 4096: a load asked while the DS is still starting is answered at once, nds_ss BOOT; 8192: a save state waits for the game to end its save, not for the SD card, nds_fetch_hold SQ; 16384: a read of the card still with the Pocket when a save state is answered is withdrawn, or waited for if taken up; 127: all; 32: a block stops at a word lost to a full FIFO; 64: a save whose writes failed stays to be written)
    parameter integer SAVE_LOW = 128,              // 64, 128: a save's read-ahead of 240 words with fewer than that left lets no new read of the ROM cache or the service CPU go before its own, also when the Pocket reads the save at quit, which SAVE_DRY cannot repeat (nds_save_read LOW, nds_bport_share BLOW); 0: as before
    parameter integer SAVE_DRY = 1,              // 1: a save write whose words were read before they were there has failed and is made again (nds_save_read DRY, nds_apf_host SV_DRY)
    parameter integer SS_FHOLD = 1,             // 1: no card read goes to the Pocket while it is busy with a save state (nds_fetch_hold)
    parameter bit CART_PART = 1'b1,                 // the ROM cache reads a block while it lands (nds_cart_scpu PART)
    parameter bit SND_CAP_DS = 1'b1,                // the sound capture as the DS's (nds_top SND_CAP_DS)
    parameter integer SND_HOLD_DS = 2,              // the hold bit: 1 an ended one-shot keeps its last sample, 2 any stop, and with its volume: the DS's rule (nds_top SND_HOLD_DS)
    parameter bit SND_SHORT_DS = 1'b1,              // a PCM loop of 1 to 3 words plays, as on the DS (nds_top SND_SHORT_DS, R423)
    parameter bit SND_LAST_DS = 1'b1,               // a one-shot's last sample plays on after busy went off, as on the DS (nds_top SND_LAST_DS, R424)
    parameter integer SND_TM = 63,                   // 7: three of the sound's paths cut, timing only; 31: #4422's two as well (nds_top SND_TM); 32: up to four steps wait, none is lost
    parameter bit VCM_DS = 1'b1,                    // the VCOUNT match compared all the time, as on the DS (nds_top VCM_DS, R426)
    parameter bit SLEEP_DS = 1'b1,                  // the DS's sleep stops the ARM9, the timers, the sound and the display's interrupts (nds_top SLEEP_DS, R436)
    parameter bit IPC_DS = 1'b1,                    // a read of an empty IPC FIFO as the DS's (nds_top IPC_DS, R422)
    parameter bit SND_PAN_W0 = 1'b1,                // the mixer's pan from registers (nds_top SND_PAN_W0; exact, timing only)
    parameter integer SOUND = 1,                    // the DS sound engine (rtl/sound) to the Pocket's audio (on: the entry RAM's +6 M10K is paid by the sound reshape -3, LB1 -1 and the control store D5 -2)
    parameter integer GPU3D = 1,                    // the DS 3D engine (rtl/gpu3d, nds_gpu3d)
    parameter integer NDS_DEBUG = 0,                // 1: the debug log (nds_log, status streams)
    parameter integer ARM7_CACHE = 1,               // 1: ARM7 port caches (speed); 0: none (area, ARM7 ~1/4 speed)
    parameter integer DIAG = 0,                     // 1: the diagnostics recorder's SDRAM write port (bus port 7, diag_w_*; docs/diag.md)
    // 1: the PSRAM sync-burst probe card (plan-next 26.1, docs/results/psram-sbprobe-20261201; not with DIAG): at boot
    // the probe (nds_psb) has the PSRAM port and runs its steps with nds_psram PSB's run-time profiles while the DS
    // waits; its log goes to the diagnostics slot (DIAG's slot 11, bus port 7, loaded back at the next launch); a
    // status screen replaces the picture. START held 1 s stops it: the card's profile, then the DS boots
    parameter integer PSB = 0,
    parameter integer PSB_SIM = 0,                  // PSB in the Pocket model (sim/pocket_ds): the probe's areas and passes small
    // RAM chain (rel15, 2026-11-21): the ARM7 port's two tag stores double-pumped on clk_2x (-2 M10K, the same cycles;
    // Codex 36afc58d3), and the ARM9 register file's three copies in M10K (-6 MLAB LABs, +3 M10K, the same cycles)
    parameter integer A7_TPUMP = 1,
    parameter integer A9_ITCLK = 1,  // the ARM9 I-tag RAM's fetch port on clk_sys_e, clk_sys 1 ns early (nds_pll_ds output 8): the M10K's
                                     // launch skew off the I-tag -> q_w / q_cls cone (#3443: +0.42 ns at skew -1.23; its address side +1.86)
    parameter integer A7_ER = 2,     // the ARM7 fetch side's critical word first + early restart (nds_arm7_port ER, with A7_XB): a fill costs the CPU ~1 word, not 4; 2: the data side too (ERD)
    parameter integer A7_ITD = 1,    // the ARM7 fetch cache's {valid, tag} in its data RAMs' spare bits (nds_arm7_port ITD; -1 M10K, no fetch tag store)
    parameter integer GL_CUT = 2139095023,  // exact area cuts outside the CPUs (nds_top; from 65536 on: docs/results/room-blocks-20261231, 8388608 stays off, it saves little and excludes a queue of 2D lines; 4: the PSRAM's and SDRAM's timers as shift registers; 16: SET_RAW, not strictly exact, leave it out; 128: nds_cart_scpu QA; 256: one RAM for the system registers, the IPC FIFOs and the I/O mirror; 8192, 16384, 32768: docs/results/room-copies-20261230, 8192 needs its boot image)
    parameter integer GL_CUT2 = 2046,  // the same, continued (nds_top; docs/results/room-blocks-20261231): 1 RDC (off: its whole-core run has passed, a fit with it is still to come), 2 DN1, 4 LDS, 8 GLF, 16 T19 (on since 113), 32 the sound's run state in one M10K instead of four (on since 113; docs/results/room-sound-20261231), 64 LQ, 128 LQO, 256 LQL (on since 114; docs/results/line-queue-20261231), 1024 with them nds_ff WAIT2D (on since 115: Fast Forward loses no 2D line), 512 TXH and LQH (on since 116: the 3D's texture reads pause while the 2D lines are behind: no line lost with both screens rotated)
    parameter integer A9_CUT = 4095,   // exact area cuts of the ARM9 (arm_cpu; docs/results/room-cuts-20261223, room-a9pc-20261227; 256, 512: room-copies-20261230; 1024, 2048: room-twice-20261231)
    parameter integer CPU_TM = 16777215,   // 7: the CPUs' failing paths of #4394 shortened, timing only (nds_top CPU_TM; docs/results/tsp-cpu-20261223)
    parameter integer A7_CUT = 119,  // exact area cuts of the ARM7 (cpu_domain; docs/results/arm7-cuts-20261223), a bit each; 32 and 64: arm7_ds LOGA and LAR (docs/results/room-a7alf-20261224); 16: the port's small memories in M10K (docs/results/room-mlab2-20261230)
    parameter integer A7_DW = 3,     // DevZelda2: the ARM7 data cache 2-way (nds_arm7_port DW; with A7_DL 8: 8 KiB)
    parameter integer A7_QR = 3,     // the ARM7's loads of IME, IE, IF (1) and of SPICNT, SPIDATA (2) straight from the registers: 3 cycles, as on the DS, not 6 and more (nds_arm7_port QR; docs/results/arm7-109-20261230)
    parameter integer A7_CL = 127,    // the ARM7's main RAM and VRAM as the DS's (nds_arm7_port CL, nds_fabric A7_CL): 1 lines of 32 bytes for code and loads, gathered stores; +4: the ARM9 is not granted between the words of an ARM7 block store (nds_fabric A7_BH); +8: a store is taken in the clock the one before is answered; +16: out of a halt 5 cycles later (arm7_ds WKD); +32: an SPI byte's busy ends 3 ticks early (nds_spi TE); +64: code in main RAM at the DS's pace (arm7_ds FNS); 3: and no access faster than the DS's
    parameter integer A7_SB = 2,     // the ARM7's SRAM stores in 2 / 4 merging lines (nds_arm7_port SB): STR, STM4, SWP to WRAM at the DS's pace
    parameter integer A7_HS = 1,     // the ARM7 port keeps the SRAM between back-to-back accesses (nds_fr_arb HS, nds_arm7_port XH): 2 clk less a store / fill
    parameter integer A7_XB = 1,     // the ARM7 port's line fills as 4-word SRAM bursts (nds_sram burst; Zelda PH NDSDiag056: 40 -> ~26 clk a fill)
    parameter integer A7_IW = 4,     // the ARM7 fetch cache (4 KB) 2-way (4-way: #3366 5asR 1,859 LABs), its tags packed in the same pumped M10K (0.5.5j: Zelda PH ARM7 fetch
                                     // refusals 32 % of a frame with direct-mapped, docs/results/diag055-20261129)
    parameter         A9_RF = "M10K_BMLAB", // the ARM9 register file: ports A and C in M10K (rc15f room), port B in an MLAB read into fabric flops (its shifter -> adder cones started at the M10K output: #3739/#3778/#3780)
    parameter integer SYS_PUMP = 0,                 // nds_top SYS_PUMP: sys_math's results RAM written on clk_2x (-1 M10K) and its sqrt on clk_2x
    parameter integer DT_SDP = 0,                   // 1: the APF data table in one simple-dual-port M10K (core_bridge_cmd_lean DT_SDP, nds_dt_sdp): -1 M10K
    // the GBA slot (slot 2) with a .gba file in it (docs/results/gba-slot-20261219; nds_top GBA_SLOT): data slot 13 the
    // .gba (deferload, fetched through the ROM cache), 14 its save (gba-slot.sav, the 128 KiB flash), Core Setting GBA Slot.
    // 0: the slot is always empty (all ones, ds-rules R127), as before
    parameter integer GBA_SLOT = 1,
    // 1 (with GBA_SLOT): Core Setting "GBA Slot: Cartridge" makes a real GBA cartridge in the Pocket's slot the DS's GBA
    // slot (nds_gba_cart on the cart_tran_* pins; core.json must power the slot: tools/ds/package.py --gba-cart)
    parameter integer GBA_CART = 1,
    parameter integer SLOT_DEV = 1,                 // 1 (with GBA_CART): DS accessories in the slot too (no GBA header; nds_gba_cart DEV): ROM writes, PHI, undriven lines read 1
    // 1 (with GBA_CART, a diagnostic card): with "GBA Slot: Cartridge" the first 64 bytes of gba-slot.sav (written on
    // quit) are the cartridge check's results instead of the file's (docs/results/gba-slot-20261219, "GC_DIAG")
    parameter integer GC_DIAG = 0,
    parameter integer WIFI = 3,                     // the DS WiFi block (nds_top WIFI; 0: absent, games see no WiFi; 3: a game's WiFi start reads back, no radio)
    parameter integer G2D_MOSAIC = 1,               // the 2D engine's mosaic (nds_top G2D_MOSAIC)
    parameter integer G2D_CAPTURE = 1,              // the 2D display capture (nds_top G2D_CAPTURE; 0: none, a temporary fit setting)
    parameter integer G2D_TEX_IDXW = GPU3D != 0 ? 8 : 9,   // the 2D BG texel cache: log2 blocks (64 blocks = 2 + 1 M10K; 128 = 4 + 1; 256 = 8 + 1: docs/2d-engine.md "M10K")
    parameter integer G2D_THASH = GPU3D != 0 ? 5 : 0,  // the 2D BG texel cache's index (nds_top G2D_THASH; 4 and 5 need G2D_TEX_IDXW 8)
    parameter integer G2D_OHASH = 6,                // the 2D OBJ texel cache's index (nds_top G2D_OHASH; 6 needs G2D_OTEX_IDXW 8)
    parameter integer G2D_EHASH = 1,                // the 2D BG ext-palette cache's index (nds_top G2D_EHASH: two layers' palettes no longer evict each other)
    parameter integer DIAG_SEC = 60,                // DIAG: a per-second record every DIAG_SEC frames (fewer: the Pocket-model check)
    parameter integer A7_IO = 1,                    // 1: ARM7 requests before ARM9 DMA units (nds_fabric A7_IO; the DS's ARM7 bus)
    // SD_RLAT (plan-next 16.20, the miss latency): bit 0, the clk_sys word FIFO's write pointer through one flop (clk_mem and
    // clk_sys are one timed group: STA holds the first flop to the 3:2 edge pair); bit 1, the shared clk_sys ports hand
    // the FIFO's word on without a second register; bit 2, the SDRAM bus writes the FIFOs from the controller's
    // registered word, without its own register; bit 3, the ROM cache's port (clk_bus) hands the FIFO's word on without a
    // second register too (room: its words come a clk_bus earlier). 0: as before
    parameter integer SD_RLAT = 15,
    parameter integer VR_PDRAIN = 1,                // 1 (XA 8): a 2D block or CPU read waits only for nds_vram's own words in the write FIFO (nds_vram)
    parameter integer CHEATS = 1,                   // 1: the Cheat Manager's codes (nds_top CHEATS; docs/results/cheats-20261222)
    parameter integer SS_IF = 1,                    // 1: a save state's load puts every pending IRQ back (nds_top; not tested yet)
    parameter integer SS_Q = 1,                     // 1: the save states' SRAM copy of register writes from a queue, not on the bus (nds_fabric)
    parameter integer SS_FRO = 1,                    // 1: a save state's request waits for the end of the SRAM access under way, so no register copy is lost (nds_fabric)
    parameter integer FAB_TM = 1023,                 // 3: two of the fabric's address paths cut by registers, timing only (nds_top FAB_TM); 4, 8, 16: #4403's rows (nds_fabric GSEL, UGO, IOHQ); 256: nds_sram HNQ (#4429); 512: nds_fabric PWL
    parameter integer BLK_ST = 63,                  // ARM9 block reads (LDM8, line fills) as one request: bit 0 palette and OAM, bit 1 VRAM
    parameter integer DMA_WG = 1,                   // nds_fabric DMA_WG: a DMA's writes into main RAM gathered into 8-word blocks (fill 6.00 -> 2.07 cycles a unit with the DMA set)
    parameter integer A9_WG = 15,                   // nds_fabric A9_WG: 3: the ARM9's stores and evicted lines into main RAM as 8- and 4-word blocks (STM8 48 -> 16-23 cycles, counted)
    parameter integer DMA_PCR = 24,                 // nds_fabric DMA_PCR: clocks of a DMA unit's lateness the next units may make up
    parameter integer VR_EP = 0,                    // nds_vram VR_EP: the posted words' lines in this many groups (4), each done on its own
    parameter integer VR_RUP = 1,                   // 1: nds_vram VR_RUP (a posted write into the read line updates it)
    parameter integer VR_PFR = 1,                   // 1: nds_vram VR_PFR (the DMA's prefetch passes posted words outside its line)
    parameter integer DMA_PAIR = 1,                 // 1 (with DMA_UALL): two word-aligned 16-bit ARM9 DMA units as one word, paced as two (sys_dma PAIR)
    parameter integer DMA_RDL = 1,                  // 1: the DMA count's decrement in logic, one DSP block less, about 10 ALMs more (sys_dma RDL)
    parameter integer DMA_UALL = 1,                 // 1: every ARM9 DMA unit with a DS route in one fabric grant (nds_fabric/sys_dma; plan-next 16.15)
    parameter integer VR_RFIX = 3,                  // nds_vram VR_RFIX (bit 0: line invalidation by address; bit 1: reads wait on pr_hit): the VRAM DMA fix A+B (claude/dma-eng f1b5890f6)
    parameter integer DMA_FILL1 = 1,                // 1: a DMA run from a fill word (DMAxFILL) reads it once (sys_dma FILL1)
    parameter integer DMA_UNIT = 1,                 // 1: an ARM9 DMA unit from main RAM as one fabric request (sys_dma FAST)
    parameter integer DMA_RA = 1,                   // 1: DMA units read the next source quad ahead (nds_fabric)
    parameter integer DMA_B8 = 1,                   // 1: DMA lines of 32 bytes, one PSRAM burst (nds_fabric DMA_B8)
    parameter integer DMA_PACE = 95,                 // nds_fabric DMA_PACE: bit 4 a sound fetch's time in main RAM (without it 15), bit 6 palette fills at the DS's 3.00 (without it 31)
    parameter integer DMA_RAW = 1,                  // 1: the DMA read-ahead also after a unit's palette/OAM/I/O/GX-port write (nds_fabric DMA_RAW; dma-timing-20261201)
    parameter integer DMA_VRP = 7,                  // 1: a DMA unit's VRAM write taken in the fabric's S_GO, 2: the ARM9's, 4: the ARM9's reads asked for there (nds_fabric DMA_VRP; dma-timing-20261201)
    parameter integer DMA_PACE_GX = 33,             // nds_top DMA_PACE_GX: GX FIFO DMA words at 2.06 system cycles (the DS: 2.00 in runs up to 40 words, 2.08 over 2,048; 34 was 2.13)               // nonzero: DMA units at the DS.s measured rate per route (nds_fabric table; 0 off)
    parameter integer DMA_GX = 3,                   // 1: DMA units post GX FIFO words to the geometry engine (nds_fabric); 3: the ARM9's GX FIFO/command-port writes too
    parameter integer DMA_IOF = 5,                   // bit 0/1: DMA I/O / GX-port unit writes acked without S_DONE (nds_fabric DMA_IOF)
    parameter integer G2D_HBD = 1,                   // nds_disp HBD: the HBlank DMA after the line's BG jobs (Golden Sun title jump)
    parameter integer G2D_HBE = 1,                   // nds_disp HBE: a line's HBlank DMA is not started by the late line before it
    parameter integer G2D_HBA = 0,                   // nds_top G2D_HBA: the held HBlank DMA starts only channels enabled at its HBlank (1 loses the DMA of a handler that arms its channel every line)
    parameter integer TSP_2D = 511,                    // nds_top TSP_2D: 3 cuts two of the 2D unit's timing paths (same outputs). From #4403's: 4 the 3D ring's needed line, 8 the texel prefetch count, 16 the video port's waiting flag (nds_sdram_bus W0)
    parameter integer MEM_CUT = 3,                   // nds_top MEM_CUT: memory blocks saved without moving a clock (1: 2D line buffer, 2: polygon order)
    parameter integer G2D_L3X = 1,                   // nds_top G2D_L3X: the 3D layer's scroll once per line
    parameter integer GX_REL = 1,                    // nds_fabric GX_REL: an ARM9 waiting on the geometry engine releases the bus (NSMB intro parallax)
    parameter integer DMA_DS = 999,                    // nds_top DMA_DS: 1 the ARM9's turn beside an ARM7 DMA, 2 that DMA at the DS's pace in main RAM, 4 a restart takes the new count, 32 a CNT written 0 as its channel starts ends it, 64 two clocks between two channels for 6, 128 both CPUs in main RAM by EXMEMCNT bit 15, 256 an HBlank DMA into main RAM or WRAM starts at the HBlank
    parameter integer NO_MIR = 15,                     // nds_top NO_MIR: no mirrors where the DS has nothing, a bit each: 1 the ARM7 from 0x10000000 up, 2 the ARM9's high addresses but its BIOS, 4 the ARM7's low ones, 8 sound below main RAM. 15 is all
    parameter integer DMA_PMM = 36,                   // 0: main->main DMA unpaced (nds_fabric DMA_PMM; 36 = the DS's 18 system cycles a word). Playability-first relax
                                                     // (plan-next 18, AGENTS.md 2026-11-04): no game or scene depends on the floor; DS-visible difference: ARM9 main->main
                                                     // DMA is faster than the DS (dma_engine bench 6.88 against 18 bus cycles a 32-bit word, 5.69 against 16 a 16-bit one;
                                                     // R132 main->main a known difference). Proof: sim/ds/dma_engine/pmm_relax.sh
    parameter integer A7_FIRST = 0,                  // 0: the CPUs take turns on main RAM (nds_fabric A7_FIRST round-robin via last; 1 = the DS's ARM7 first, hwref run 30).
                                                     // Playability-first relax (plan-next 18, AGENTS.md 2026-11-04): no game or scene depends on it; DS-visible difference:
                                                     // an ARM9 main-RAM access waits at most one ARM7 access instead of the whole of an ARM7 load burst (tb_mrblock +lockout:
                                                     // 91 ARM9 blocks in a 3,000-clock ARM7 burst, longest wait 59 clk, against 0; R186 a known difference). Proof: sim/ds/mrblock_test.sh
    parameter integer PO_WD = 1,                     // 1: palette/OAM writes end a clock sooner (nds_fabric PO_WD)
    parameter integer DMA_PW = 1,                    // 1: a DMA's main-RAM word write is posted (nds_fabric DMA_PW)
    parameter integer GX_GATH16 = 1,    // nds_top GX_GATH16: the GX spill's gather 16 entries deep
    parameter integer GX_NOGAP = 1,     // nds_top GX_NOGAP: a posted GX word taken in the clock the one before completes (R130; only with GX_SKID2)
    parameter integer GX_EFLOOR = 1,     // nds_top GX_EFLOOR: posted GX words no closer than the DS's cost of the word before, 1 + its FIFO entries system cycles (R130)
    parameter integer GX_SKID2 = 1,     // nds_top GX_SKID2: one skid word between the fabric and the GX port, so dx_ready is a register (R130)
    parameter integer GX_FFVTX = 1,     // nds_top GX_FFVTX: the geometry engine's hardware vertex decode (docs/gx-speed-study.md C1; +14 ALMs); off in RC11 until proven on hardware (suspect for garbled vertices on RC11ns)
    parameter integer GX_EAW = 10,      // nds_top GX_EAW: the GX entry RAM 1,024 entries deep (058t3 option 2: +2 M10K, paid by D5; NDSDevBO's 11 was +6;
                                        // docs/results/burnout-gx-intake-20261203: Burnout's engine-behind GX stall ~60K a frame -> ~0)
    parameter integer GX_TC1 = 1,       // nds_top GX_TC1: TEXCOORD texture mode 1 on the vector MAC lanes (docs/gx-speed-study.md C2)
    parameter integer GX_RF_PUMP = 1,   // GX register file with related 2x write phase
    parameter integer GX_BEGF = 1,      // GX: a BEGIN of separate polygons in the vertex front (geo-speed 2026-12-19; gpu3d_geom BEGF)
    parameter integer GX_FBS = 1,       // GX: the finish unit's words in its beat store alone (geo-speed 2026-12-22; gpu3d_geom FBS)
    parameter integer GX_LPIPE = 1,     // GX: NORMALs and their lights overlapped (gpu3d_geom LPIPE)
    parameter integer GX_LSTATE = 1,      // GX: the light and material commands from the front to the lighting unit (gpu3d_gxeng LSTATE)
    parameter integer GX_MXF = 1,      // GX: matrix commands and clip-matrix rebuilds before the queued polygon jobs (gpu3d_gxeng MXF)
    parameter integer GX_BEGS = 1,      // GX: a strip's BEGIN, and the one after a strip, from the front too (gpu3d_gxeng BEGS; needs BEGF)
    parameter integer GX_VMM = 1,      // GX: matrix products on the vector lanes, in place, and mode 2's copies in pairs (gpu3d_gxeng VMM; needs FBS)
    parameter integer GX_CLU = 1,      // GX: the clip in a unit of its own (gpu3d_gxclip, gpu3d_gxrom_up3ml)
    parameter integer GX_DSCOST = 1,     // GX: the front's matrix command and test costs as the DS's, by matrix mode (R205, R206), not mode 2's in every mode
    parameter integer GX_DSCNT = 1,      // GX: RAM_COUNT past the RAMs and the overflow flag at the 2,048th polygon, as the DS (R218)
    parameter integer GX_CULU = 1,      // GX: the polygons' facing from a unit of its own, beside the microcode (gpu3d_gxcull, gpu3d_gxrom_up3mu; needs CLU)
    parameter integer GX_TG3 = 1,      // GX: texture coordinates from the vertex (mode 3) by the front as well (needs TGN and CULU)
    parameter integer GX_LFU = 1,      // GX: the finish unit gpu3d_gxfin (one divider for X, Y and Z; two M10K), step A's image alone so far (needs EPV and FBS)
    parameter integer GX_M32 = 1,      // GX: every matrix product and the clip matrix on lanes of 32-bit words, lane 0 no scalar MAC (gpu3d_gxeng M32, gpu3d_gxrom_up3mx; needs VMM, CLU, CULU, TG3 and LFU)
    parameter integer GX_CUL1 = 1,      // GX: the cull unit on one multiplier (gpu3d_gxcull1; needs CULU and TG3)
    parameter integer GX_CLU1 = 1,      // GX: the clip unit in less room (gpu3d_gxclip1; with CLU)
    parameter integer GX_LVO = 1,       // GX: LSTATE: LIGHT_VECTORs overlapped, 12 clocks each for 20 (gpu3d_gxlight3 LVO)
    parameter integer GX_SRCH1 = 1,     // GX: one search for a packed command word's next command, a clock after the word is taken (gpu3d_gxfront SRCH1); the same clocks
    parameter integer GX_TXW = 1,       // GX: a TEXIMAGE_PARAM token writes three words, not five: 4 clocks for 6
    parameter integer GX_TX1 = 1,       // GX: with GX_TXW, TEXIMAGE_PARAM's token writes TEXP alone: 2 clocks for 4 (the DS's one cycle); TEXM and TRT have no reader left
    parameter integer GX_STG = 6,       // GX: the slot groups a triangle strip may use, 4 to 6; 6 with GX_CUF: culled strips at the DS's rate
    parameter integer GX_CUF = 1,       // GX: the cull unit takes a polygon every 19 clocks for 29 (gpu3d_gxcull1 FAST): the DS's culled strip, 9.5 cycles a triangle
    parameter integer GX_CM2 = 1,       // GX: VIEWPORT, SHININESS and a BOX_TEST outside the view at the DS's rate (gpu3d_gxeng CM2)
    // Fill Screen (2026-12-30; docs/results/fill-screen-20261231): a third choice beside Stretch Screen, single screens unrotated only: the same
    // stretched picture, and a 3D scene drawn 6/5 as high in it, so it shows more of the world in the right shape. In the Dock as Stretch
    // Screen. 1 needs tools/ds/settings.py FILL3D = True (the menu's list; its --check says so)
    // 2 (docs/results/fill-230-20261231): instead, 230 real lines in the right shape and nothing stretched, in the Dock too: the DS's 192 as they are, on
    // Picture in Picture's canvas, and 19 lines of the 3D scene drawn above and below them (black where the screen's engine shows no 3D)
    parameter integer FILL3D = 2,
    // with FILL3D 2 (docs/results/fill-stretch-20261231): FILL_RD, a game reads the DS's clip matrix and test results back (gpu3d_gxeng F230R);
    // FILL_PIP, the 230 lines beside Picture in Picture's small screen too; FILL_STR, Aspect Ratio's value 3, Fill + Stretch (needs tools/ds/settings.py
    // FILL_STR = True; 0 since 2027-01-01, the maintainer: its stretched 192 lines skip some. A saved 3 is then Fill Screen, as 2)
    parameter integer FILL_RD = 1,
    parameter integer FILL_PIP = 1,
    parameter integer FILL_STR = 0,
    parameter integer GX_OCM = 1,       // GX: the vertex groups' outcodes in one MLAB, a job's list read one entry a clock, for 88 registers and eight-way gates (gpu3d_gxeng OCM)
    parameter integer GX_PSW = 1,       // GX: a SWAP_BUFFERS sorts before the VBlank it waits for (gpu3d_gxeng PSW)
    parameter integer GX_PTM = 1,       // GX: polygons take the DS's time in the cost model (gpu3d_gxfront PTM)
    parameter integer GX_MRS = 1,       // GX: the ARM9 reads the clip and vector matrix from a copy of their words, not through the engine's program (gpu3d_gxeng MRS; needs RAM_MOVE 32768)
    parameter integer GX_BOXT = 1,      // GX: a BOX_TEST takes the DS's time, whatever it cuts (gpu3d_gxeng BOXT, R208; needs FILL3D 1 and GX_CM3 1)
    parameter integer GX_CM3 = 1,       // GX: IDENTITY, SHININESS, POS_TEST, VEC_TEST and three polygon times at the DS's rate (gpu3d_gxeng, gpu3d_gxfront CM3)
    parameter integer GX_MTF = 1,       // GX: with MPC, LFU: a matrix command and the polygon behind it 9 to 12 clocks shorter: the finish unit's key goes before the collected parameters
    parameter integer GX_NALU = 1,      // GX: the microcode's ALU of 17 bits, all matrix products on the lanes (gpu3d_gxeng NALU, gpu3d_gxrom_up3my; needs M32 and CUL1)
    parameter integer GX_DSA = 1,      // GX: with NALU, the lanes' sums down two chains of four DSP blocks (gpu3d_gxeng DSA, gpu3d_gxrom_up3mz)
    parameter integer GX_TGN = 1,      // GX: texture coordinates from the normal (mode 2) by the front's TEXCOORD sequence, not the microcode (needs CMX, FF_TC1)
    parameter integer GX_MXH = 1,      // GX: the polygon jobs also wait while a matrix command runs, so that the clip-matrix rebuild goes first and the job runs beside the vertex (needs MXF)
    parameter integer GX_MPC = 1,      // GX: the front collects a matrix command's parameters but the last, beside the last vertex's transform and the polygon jobs (needs MXF)
    parameter integer GX_FWT = 1,       // GX: the front's word register without its late enable (gpu3d_gxeng FWT); the same clocks
    parameter integer GX_HC0R = 1,      // GX: no vertex in transform, in a register (gpu3d_gxeng HC0R); the same clocks
    parameter integer GX_VPE = 1,       // GX: VTX_16's first word loads while the count is 0 (gpu3d_gxeng VPE); the same clocks
    parameter integer GX_CWR = 1,       // GX: the divider's busy flag -> the clip unit's next write, one cell (gpu3d_gxclip1 CWR); the same clocks
    parameter integer GX_PWS = 1,       // GX: which word the first write takes, without whether it goes (gpu3d_gxeng PWS); the same clocks
    parameter integer GX_APA = 1,       // GX: POLYGON_ATTR's bits while it is the head (gpu3d_gxeng APA); the same clocks
    parameter integer GX_CWN = 1,       // GX: the clip unit's next write without the outcodes (gpu3d_gxclip1 CWN); the same clocks
    parameter integer GX_LTM = 1,       // GX: two shorter waits in the lighting unit (gpu3d_gxlight3 LTM); the same clocks
    parameter integer GX_LFP = 1,       // GX: the lighting unit's start from the front's own waits (gpu3d_gxeng LFP); the same clocks
    parameter integer GX_C0R = 1,       // GX: a chain's first step in a register (gpu3d_gxeng C0R); the same clocks
    parameter integer GX_RFA2 = 1,      // GX: the register file's port A select and address twice (gpu3d_gxeng RFA2); the same clocks
    parameter integer GX_BSYE = 1,      // GX: GXSTAT busy also while the engine still works on entries the timing model has charged for (I18)
    parameter integer GX_PFM = 1,       // GX: the 16-bit tests of the projection's and position matrix's words taken from the microcode's write, the only one those words have (gpu3d_gxeng PFM)
    parameter integer GX_EPV = 1,       // GX: the finish unit's phase 0 per vertex, early (geo-speed 2026-12-19; GX_RF_W2, GX_PAR 3)
    parameter integer GX_RF_W2 = 1,     // GX register file: the front's vertex words on a second write (port A pumped)
    parameter integer GX_PAR = 3,       // nds_top GX_PAR (3: the finish unit gpu3d_gxfu, docs/gx-speed-study.md §10; plan-next §9.3 G-B)
    parameter integer GX_FUSD = 0,      // nds_top GX_FUSD: with GX_PAR 3, the finish unit's divisions on the engine's divider
    parameter integer GX_FUZS = 1,      // nds_top GX_FUZS (G-C): the finish unit's X/Y on two own dividers, Z on the engine's
    parameter integer GX_FUBG = 1,      // nds_top GX_FUBG (engine31 step 1, plan-next §27): the finish unit's phase 1 (header and beats) in the background
    parameter integer GX_MS = 1,        // nds_top GX_MS: with GX_PAR 3, the clip-matrix rebuild on the vector MAC with its orthographic extension (docs/gx-speed-study.md §9)
    parameter integer GX_SPLIT = 1,     // nds_top GX_SPLIT (engine31 step 2, with GX_FUBG 1): the hardwired vertex front beside the microcode
    parameter integer GX_ENGM10K = 1,   // (NDSPlay057t room2: the VC table, 2 MLAB LABs, in the block G3D_VYSM10K 0 frees; VOC is not built with PU)  // nds_top GX_ENGM10K: 1: the geometry engine's VC and VOC tables in M10K (0: MLAB, -2 M10K; NDSPlay28)
    parameter integer G3D_VYSM10K = 0,   // (NDSPlay057t room2: back in its 1 MLAB LAB, the block to the geometry's VC table, 2 LABs; v44b had put it in M10K)  // nds_top G3D_VYSM10K: 1: the raster front's vertex y table in M10K (0: MLAB, -1 M10K; NDSPlay28)
    // nds_top GX_SPILL: the GX entries beyond the on-chip 512 spill to SDRAM (1). 0: the CPU's and DMA's GX writes wait
    // at 511 entries, as the DS's at its FIFO's 256 (Burnout's race: the spill's SDRAM path paced its GX DMA, plan-next 9.3)
    parameter integer GX_SPILL = 0,   // (spill off: GX writes wait at 511 entries, as the DS at its FIFO)
    parameter integer GX_SPLEAN = 1,    // nds_top GX_SPLEAN: with GX_SPILL 1, the spill's decisions from two counters (no 16-bit pointer subtracts)
    parameter integer GX_SPAW = 16,     // nds_top GX_SPAW: the GX spill ring, 16,384 entries (128 KiB at SDRAM 0x300000; free to 0x7FFFFF)
    parameter integer SHELL_CPU = 1,                // 1: the ROM cache's policy in firmware on SERV (nds_cart_scpu; its code in nds_boot.bin past 8 KiB); 0: nds_cart_cache
    parameter integer FW_BOOT = 1,                  // 1: the firmware start-up, Core Setting "Skip Firmware" Off (nds_top KEY1: the card's KEY1 start in SERV's firmware; needs SHELL_CPU)
    parameter integer BOOT_SRAM = 1,                // 1: the boot ROM from the data slot ID 12 into the external SRAM (nds_top BOOT_SRAM; frees 7 M10K)
    parameter integer OAM_SHARE = 1,                // 1: CPU OAM reads through the 2D engine's OAM, no fabric copy (nds_top OAM_SHARE; frees 2 M10K)
    parameter integer PSRAM_B8 = 1,                 // 1: an ARM9 32-byte block fill as one 8-word PSRAM burst (nds_psram B8)
    parameter integer VR_POST = 1,                  // 1: CPU and DMA word writes to VRAM through the same FIFO (nds_vram VR_POST)
    parameter integer VR_WB = 1,
    parameter integer VR_WBQ = 16,
    parameter integer VR_HITB = 1,                  // 1: CPU/DMA VRAM read-line hits answered while 2D block words drain (nds_vram VR_HITB)                   // >0: that many full-word VRAM writes queue behind VR_WB's buffer (nds_vram VR_WBQ)
    parameter integer VR_HPAIR = 1,                 // 1: a posted halfword waits for its word's other half; the pair posts as one word (nds_vram VR_HPAIR)                  // 1: CPU/DMA VRAM read-line hits answered while 2D block words drain (nds_vram VR_HITB)                   // >0: that many full-word VRAM writes queue behind VR_WB's buffer (nds_vram VR_WBQ)
    parameter integer VR_YIELD = 1,
    parameter integer VR_PH = 1,                    // 1: halfword VRAM writes posted with their half enables (nds_vram VR_PH; write FIFO 58 bits)
    parameter integer VR_PF = 1,
    parameter integer VR_PFS = 1,                   // 1: nds_vram VR_PFS (the prefetch's lines in sets by line bit 5, the read line in its M10K)
    parameter integer RB_M10K = 1,   // (v44b: one of the two M10K ITD freed, 2 MLAB LABs back)                  // 1: nds_vram's read line in an M10K (2 MLAB LABs -> 1 M10K, rc8-packing row 9)                    // 1: next VRAM line prefetched for DMA reads (nds_vram VR_PF)
    parameter integer VR_CWF = 1,                   // 1: a VRAM line fill acks the read with its word (nds_vram VR_CWF)                    // 1: a full-word VRAM write is acked from a one-word buffer (nds_vram VR_WB)
    parameter integer VR_PASS = 1,                  // 1: 2D reads wait only for posted words in their own lines (nds_vram VR_PASS)
    parameter integer VR_RDB = 1,                   // 1: VRAM reads from the CPUs and DMA through an 8-word line (nds_vram VR_RDB)
    parameter integer CAP_CHAIN = 1,                // 1: the display capture's word pairs go through the SDRAM write FIFO (nds_vram CAP_CHAIN)
    parameter integer VW_HOT = 1,                   // the stacked bottom screen's writer, when behind (nds_video w_hot), keeps the 3D ring's blocks out of the write FIFO and runs the SDRAM write chain before waiting ports (nds_sdram_mc HOT): its 2-line stage was overwritten from the next line but one (Chrono Trigger menus); 0: as before
    // Stacked 2:1 (issue 20, the maintainer 2026-12-18; docs/results/stacked-layout): VID2X clk_vid = clk_sys / 2 (33.5 MHz; the
    // other layouts' pixels every other clk_vid edge, the edge between with APF video_skip); S21 Screen Mode Focused Screen (the top
    // or the bottom screen large, nds_controls focus_bot), 512 x 576 in scaler slot 3 (needs VID2X); STK_FLIP stacked rotated right through the
    // rotated-left slot 2, turned over in nds_video (frees slot 3). 0, 0, 0: as before
    parameter integer VID2X = 1,
    parameter integer VID_ROOM = 1,             // nds_video ROOM: the picture's stage takes and gives single pixels; the same picture from less logic
    parameter integer S21 = 1,
    parameter integer BLOW = 1,             // the touch buttons' Blow: noise on the DS's microphone (nds_spi; docs/results/mic-blow-20261228)
    parameter integer FASTFWD = 1,          // Fast Forward (nds_ff; docs/results/fast-forward-20261227)
    parameter integer STK_FLIP = 1,
    parameter integer NOLEAD = 1,           // 1: no black line before the picture (nds_video NOLEAD: the Pocket shows it, and the DS's last line is lost). 0: as before
    parameter integer RING = 1,                     // 1: the 3D line ring's SDRAM ports (rg_*: block reads on bus port 6, writes into the write chain)
    parameter integer RING_VQ = 1,                  // the ring's port 6 waiting flag registered in the SDRAM arbiter (nds_sdram_bus RV: #2314 m_take[6]/take_t -> g_rb)
    parameter integer A9_EVB = 1,                   // 1: the ARM9's eviction buffer (nds_top A9_EVB)
    parameter integer A9_XD = 0,                    // ARM9 D cache: 2^XD times the sets (4 KB x 2^XD; the DS: 4 KB 4-way); RC12b: 8 KiB (track C: kh-kill lag, the D side is its unit; +4 M10K, #2551)
    parameter integer A9_XI = 0,                    // ARM9 I cache: 2^XI times the sets (8 KB x 2^XI); RC11: 16 KiB, RC7's size (playability over cache accuracy: RC9/RC10 slower than RC7 on HG Goldenrod, FF4, KH; ds-rules R94 known difference)
    parameter integer A9_DWAYS = 4,                 // ARM9 D-cache ways (0: 2; the DS: 4, R94)
    parameter integer A9_IWAYS = 4,                 // ARM9 I-cache ways (0: as the D-cache's, 2 with 3D; 4: the DS's). RC12c-gold: 4 (track C: Goldenrod reaches melonDS with the BIOS I-cache; +6 M10K, +71 ALMs, #2563 vs #2558)
    parameter integer A9_SOLO = 13,                 // nds_top A9_SOLO (bit 0 solo while the ARM7 is halted; bit 1 sim-only split of the CPUs; bit 3 the ARM9 is arm9_core: 13)
    parameter integer A9_OPT = 1711268835,               // ARM9 speed options (arm_core / arm9_mem bitmask): 4187107 + early restart (arm9_mem ERI bit 22, ERD bit 23, ERL 5 in bits 28:24), HUM bit 29, critical word first (CWF bit 30)
    parameter integer A9_RDP = 2147385343,               // (2026-12-31: 30 CMT, 10 ICR and 11 STN on; without them 1073640447) (bit 29: a store to IME, IE, IF waits until it is written, arm9_mem IOS; without it 536769535. Bit 28 on, the maintainer 2026-12-30: stores to the geometry ports at the DS's time; without it 268334079) ARM9 uncached reads (arm9_mem RDP): bit 0 the retry lands on the answer, bit 1 an LDM's main-RAM words as one burst; 3:2 STM / LDM in n clocks (arm9_core BLK1); 7:4 DS pacing (arm9_mem PACE), a test only; bit 9 an LDM's VRAM, palette and OAM words as one request; bit 12 the write buffer's words with no clock between (arm9_mem WBB); bits 25, 26 the DS's bus cycles and the display's own in BG VRAM and the palettes (arm9_mem VPA, VDW; nds_vslot; without them 33453055); bit 27 a sound fetch's time in main RAM (arm9_mem SNH; without it 134116351)
    parameter integer A9_EARLYD = 1,                // 1: the early fetch release of a refused D access (arm9_mem EARLYD)
    parameter integer PSRAM_SBW_LC = 4,             // SBW's latency code: 6 (0.6.0: burst writes at 7, reads +2 clk_mem); 4, the card's own BCR: burst writes at 5, reads as without SBW (NDSPSBProbe3/4 on the Pocket; from f6ab68327)
    parameter integer PSRAM_SBWE = 1,               // with PSRAM_SBW: a burst write goes to the chips with its last word (0), its first (1) or its request (2) (nds_psram SBW_EARLY)
    parameter integer MR_FG = 1,                    // 1: a main RAM request reaches nds_psram in the clock the arbiter grants it (nds_mr_arb FG)
    parameter integer PSRAM_B16 = 1,                // 1: 64-byte main-RAM reads for DMA, two chip bursts on one request (nds_psram B16, nds_top MR_B16)
    parameter integer PSRAM_STREAM = 31,            // 1: a block read's words to the fabric as they arrive, not after the whole burst (nds_psram STREAM)
    parameter integer PSRAM_SBW = 1,                // 1: block writes as synchronous bursts (nds_psram SBW, SB1 at LC 6, write latency 7: the 3D store's PSRAM time; Burnout's display-list DMA waits behind it, docs/results/diag-storec-20261202/burnout-limiter.md §5)
    parameter integer SDRAM_BMAP = 1,               // 1: SDRAM rows spread over the four banks, 1 KiB each in turn (nds_sdram_mc BMAP)
    parameter integer SDRAM_AHEAD = 1,              // 1: the next read's row opened during the current burst (nds_sdram_mc AHEAD)
    parameter integer SDRAM_OPEN = 1,               // 1: SDRAM reads leave their rows open (nds_sdram_mc OPEN; the 3D texture blocks' latency)
    // DL_PRI: display deadlines on the SDRAM bus (nds_sdram_bus HURRY): the 2D engine's VRAM blocks
    // (port 2) once its BG job has run G2D_HURRY clocks of the line's 4,260, and the 3D ring's
    // needed-line read (port 6) G3D_RH_AT clocks into the line, go before ports 1-5 and end a write
    // chain early (mkds-intro-cut: 216 2D lines late at sdlat 0, capture writes and texel blocks ahead)
    parameter integer DL_PRI = 1,
    parameter integer G2D_HURRY = 1,      // 1: the 2D blocks always first (gsdd-stats: 2800 left 8 late 2D lines with G2D_WSPLIT 2, 1400 2, 1 none)
    parameter integer G2D_CBD = 1,     // nds_top G2D_CBD (plan-next R1 d): display-mode-2 capture source B from the display's own lookup
    parameter integer G2D_TXF = 1,         // nds_top G2D_TXF: 3D texture blocks before 2D blocks at the VRAM port unless the 2D line is hurried (the 2D block-read fix)
    parameter integer G2D_VRL = 16,         // nds_top G2D_VRL: when G2D_WSPLIT 3's volatile state ends (bit 0) and how many written lines start it (bits 3:1); 16: only the 2 KB written turn volatile
    parameter integer G2D_WSPLIT = 3,      // nds_top G2D_WSPLIT: a BG-view write restarts only the 2D BG caches, an OBJ-view write only the OBJ caches; 2: and one BG cache generation per engine, a write through one engine's BG view restarts only its; 3: instead, an engine whose BG view is written turns volatile (job-local blocks), the other's persist (gsdd-stats: engine B's BG view written all frame restarted engine A's caches every line, 41 late 2D lines)
    parameter integer G2D_CFL = 1,         // nds_top G2D_CFL: a capture write does not start the 2D caches over (the 2D block-read fix: burnout-race's capture into the displayed bank cleared them every line)
    parameter integer G2D_OPFT = 1,        // nds_top G2D_OPFT: the OBJ prefetch queues only blocks its texel cache misses (the 2D block-read fix)
    parameter integer G2D_OTEX_IDXW = 8,  // nds_top G2D_OTEX_IDXW: the 2D OBJ texel cache, log2 blocks
    // (8, 2026-12-20: the firmware's Settings menus put 110-134 OBJ texel blocks on a line, both engines; 128 slots
    // refetched every block every line and their text lines were late; 256 hold them)
    parameter integer XA = 8,         // the write-chain FIFO x_vwr: log2 words (6: 64; 8: 256, the same 2 M10K at 58 bits)
    parameter integer X_SPLIT = 32,    // 32: x_vwr's data bits in a block of their own, where the fitter puts their 32 read registers too (nds_dcfifo SPLIT; the address bits have no time for it)
    parameter integer CAP_DB = 0,     // RC12c room: 0 (gsdd-battle and burnout-race unchanged without it on 74d9f0036, docs/rc12c-room.md). 1: an even capture halfword is taken while the previous capture word waits (nds_vram CAP_DB)
    parameter integer G2D_ER = 0,      // nds_top G2D_ER (plan-next R1 miss path A): the 2D caches' early restart (gsdd-battle late 2D 533 -> 156 on RC11's base; RC12c room: 0, gsdd-battle 0 late 2D lines without it on 74d9f0036, docs/rc12c-room.md)
    // TX_HURRY (with DL_PRI): a 3D texture/palette block waiting on the VRAM port (port 2): bit 0 hurries it as
    // the 2D engine's late blocks are (before ports 1-5); bit 1 lets it end a write chain early too; bit 2 keeps
    // a hurried ring read (port 6) ahead of it; bit 3 drops its hurry while the ring's needed line is hurried (Burnout race: 229 render-late rows, all texel-bound; the block
    // waited 12.3 clk_sys for the arbiter, docs/plan-full-core.md S2b)
    parameter integer TX_HURRY = 7,
    // WF_HOT (with VW_HOT): the write-chain FIFO at this many words (of 256, XA 8) goes before the waiting reads (all but
    // the bottom screen's) until it is down to half of it: 3D texture blocks, always before writes and four at a time with
    // VR_BF 4, let it fill up, and the display capture, last into it, made its 2D line late (Burnout's race). 0: off
    parameter integer WF_HOT = 192,
    parameter integer HOT_CARD = 1,                 // 1: the urgent write chain waits for a card word or a read of the save that waits (nds_sdram_bus m_hotw); 0: as before
    // HC_FILL (with HOT_CARD): a waiting card word goes before the urgent write chain only once this many of the bridge FIFO's 64 words wait
    // (the Pocket sends one a microsecond at the most, so 32 leave it 32 us), not each time: a game that loads while the 2D engine is busy
    // lost its lines' margin to it (Golden Sun's title). 0: each time, as before
    parameter integer HC_FILL = 32,
    // HC_FIRST (with HOT_CARD): a card word that turns the urgent chain off also goes before the hurried reads. Without it the chain stays
    // off for as long as the 2D engine, the texels and the ring's needed line keep the word waiting, with the write FIFO full behind it
    parameter integer HC_FIRST = 0,
    parameter integer SDB_WX = 10,                   // the SDRAM arbiter's ports (a bit each) whose waiting flag is a register, timing only, same clock (nds_sdram_bus WX). 10: the two that HOT_CARD can name (1, 3)
    parameter integer G3D_RH_AT = 2800,
    parameter integer SDRAM_OREG = 1,               // 1: a register stage between nds_sdram_mc's engine and the pins (OUT_REG; #1029/#1032/#1033 command decode)
    parameter integer CPU_FAST = GPU3D != 0 ? 0 : 1, // 1: the CPUs on clk_cpu, 89.37 MHz (rtl/arm/cpu_domain.sv); on with 3D off (KH's movie), off with 3D (area)
    // ARM7 caches: 2^A7_IL fetch lines and 2^A7_DL data lines of 16 bytes. With
    // 3D the small ones (512 B / 256 B, -33 LABs, nds-fit #198; fit plan step 4)
    parameter integer A7_IL = 9,      // 0.5.5: 4 KB ARM7 fetch cache (Zelda PH starts its first save a frame after melonDS: zph-file, game-faults Zelda; was 7: 2 KB, 2 more M10K) 2 KB ARM7 fetch cache with 3D too (was 5: 512 B; +1 M10K with A7_DL 6; ARM7 refused time -9.3 % of a frame, plan-next 19 / results/ramstudy-20261127)
    parameter integer A7_DL = 7,      // 0.5.5: 2 KB ARM7 data cache (with A7_IL 8: the 4K/2K the Zelda save needs; was 6: 1 KB, 1 more M10K; before 4: 256 B)
    // switchable 3D features (nds_top G3D_*; 1 = as the DS, 0 = the DS's
    // behaviour with the feature off; docs/budget-3d.md options table)
    parameter integer G3D_AA = 1,                   // anti-aliasing as the DS (the maintainer 2026-12-18: full AA), with G3D_LOWER on the lean final pass (gpu3d_raster LBA)
    parameter integer G3D_TOON = 1,                 // restore order item 6 (budget-3d), room: nds_g3d_store WQ_M10K
    parameter integer G3D_FOG = 1,                  // restore order (the maintainer 2026-12-01): toon > fog; gpu3d_fpass fog-lean (docs/results/fog-restore-20261201)
    parameter integer G3D_ATEST = 1,                // restore order item 1 (budget-3d): ~0 ALMs (Yosys −11 LUT)
    parameter integer G3D_EDGE = 1,                 // edge marking on the lean final pass (gpu3d_raster EDL)
    parameter integer G3D_SHADOW = 1,               // shadow polygons (with G3D_LOWER: the two-bit stencil, shadows on the lower layer)
    parameter integer G3D_REAR = 1,                 // the rear-plane bitmap (DISP3DCNT bit 14; docs/core-vs-ds.md J16)
    parameter integer G3D_LOWER = 1,                // the lower 3D layer (AA, shadows and translucent edges blend with it): gpu3d_raster LBA, 5 M10K
    parameter integer G3D_TCV2 = 1,                 // ... nds_g3d_cache2 (prefetch scanner; replaces FAST/MIF2)
    parameter integer G3D_NXB = 0,                  // 3D raster: no next-span register
    parameter integer G3D_VREG = 1,                 // 3D edge unit: vertex RAM output registered (timing)
    parameter integer G3D_DSHARE = 0,               // 3D front: one divider for the edge unit and the AA coverage start
    parameter integer G3D_LB2 = 0,                  // 3D raster: line buffers as two RAMs per layer (2:1 read muxes)
    parameter integer G3D_LB1 = 1,                  // 3D raster: the line buffers as one RAM a layer, 1024 x 60, no slot selects (2: 40 bits a slot + the rest 1024 deep, an M10K fewer a layer; 3 / 4: only the top / the lower layer as 1). The two M10Ks: the chip's spare one and the ARM7 SPSRs' (arm7_ds SP_M10K 0); -155 ALUTs for +1 MLAB, docs/results/aa-room-20261218. The final pass reads in the pipeline's free clocks (docs/results/m10k-census-video-20261203)
    parameter integer G3D_EDEPTH = 1,               // 3D raster: early depth, a 20-bit depth copy (plan-next §14 4a; +2 M10K): hidden pixels read no texel
    parameter integer G3D_LOV = 1,                  // 3D raster: the next line starts while this one's pixels drain
    parameter integer G3D_EDIV4 = 0,                // 3D edge unit: perspective divider four bits a clock
    parameter integer G3D_SPO = 0,                  // 3D: span overlap (0 for RC3: the 4-way cache alone clears the black lines, alt-speed-room 218-scene bench; overlap saves ~5% of 3D cycles) (the walker loads the next span at once; RC2's slots: #1847-#1849 with it and sound 1,897 LABs, 310 M10K)
    parameter integer G3D_EDGE2 = 0,                // 3D: a second edge unit (a polygon's two edges at once)
    parameter integer G3D_EP2 = 1,                  // 3D: the edge unit as two stages (two edges at once)
    parameter integer G3D_FDB = 1,                  // 3D: the raster's input stage one polygon ahead of the edge unit, the front at the DS's rate (EP2; budget-3d "FDB")
    parameter integer G3D_PUMP = 1,                 // 3D: the texture/palette caches' tag stores double-pumped on clk_2x (2 -> 1 M10K each)
    parameter integer G3D_SWHOLD = 1,               // 3D: a late swap (the engine behind the DS model) still drawn the next frame (nds_gpu3d SWHOLD)
    parameter integer G3D_SWPC = 1,                 // 3D: a late sort runs once the started frame is drawn, not at the next VBlank (nds_gpu3d SWPC)
    parameter integer G3D_TCV2W = 3,                // 3D: the texture cache's ways at the same 2^TL lines (nds_g3d_cache2 WAYS; budget-3d "Raster throughput against the DS's limits"). RC12c room: 2 (mkds-heavy 0 late lines as with 4; 1 gave 27-32 a frame, TCV2 0 163-164: docs/rc12c-room.md)
    parameter integer G3D_RFGI = 1,                 // 1: a 3D frame start (line 215, the raster still busy: G3D_RESTART) that meets the line ring's idle clock also cancels what that clock begins (nds_g3d_ring FGI). 0: as before
    parameter integer G3D_RAHD = 1,                 // 3D ring: the display line's read asks for its next block while the last one still comes, so its 32 blocks cost their place on the bus, not 32 round trips (nds_top G3D_RAHD). 0: as before
    parameter integer RG_HOLD = 1,                  // 1: the 3D ring's next block waits while the write FIFO is urgent (WF_HOT); 0: it goes in, as before 68b91e934
    parameter integer CAP_FIRST = 3,                // bit 1 (2): one posted VRAM word (CPU, DMA) goes in between two of the ring's 8-word blocks while the FIFO is under half full. Bit 0: a captured pair that waits for the write FIFO goes in before the 3D ring's next block, not only between two of its lines (the 2D engine stands while a captured word waits). 0: as before
    parameter integer G3D_RFENCE = 1,               // 3D ring: a line counts as in SDRAM once its own words have left the write FIFO, not when the whole FIFO is empty (nds_top G3D_RFENCE; XA 8)
    parameter integer G3D_TCSK = 0,                 // 3D: the texture and palette caches' scanners keep a miss they cannot ask for yet (nds_top G3D_TCSK; for G3D_EQT)
    parameter integer G3D_TCNRU = 0,                // 3D: with G3D_TCV2W 3, not-recently-used victims instead of the LFSR's (nds_top G3D_TCNRU)
    parameter integer G3D_TCHB = 0,                 // 3D: 16-byte blocks in the texture (bit 0) and palette (bit 1) caches (nds_top G3D_TCHB; needs VR_BF 4)
    parameter integer G3D_TCWF = 0,                 // 3D: the texture cache's miss from its texel's beat, the waiting head answered from that beat (nds_top G3D_TCWF; the SDRAM's VRAM port wraps its block reads)
    parameter integer G3D_TCNF = 2,                 // (C.O.P. step 1: 4 with VR_BF 4) 3D: texture/palette blocks on the way (nds_gpu3d TC_NF)
    parameter integer VR_BF = 4,                    // (C.O.P. step 1: 2 = the release, 4 = four blocks in flight) nds_vram VR_BF: blocks in flight on the VRAM port, 2D and 3D together
    parameter integer G3D_LMARK = 0,                // 3D (debug cards): a late 3D line in a colour by cause, not the rear plane (nds_gpu3d LMARK)
    parameter integer G3D_SWL = 15,                 // 3D: the late-swap window stays open this many lines past line 215 (nds_gpu3d SWHOLD; MKDS startline: sorts ending up to 118.6K clk, line 220)
    parameter integer G3D_SWROUTE = 1,              // 3D: a 3D frame shown late keeps its own frame's screen swap (POWCNT1 bit 15), not the live one (nds_top; ds-rules: a known difference)
    parameter integer G3D_LEAD = 192,               // 3D: the lines the raster may run ahead of the display (the DS's buffer: 46; 192: the whole frame, MKDS race intro corner)
    parameter integer G3D_CL = 10,                  // 3D: log2 polygon-store pool vertex chunks (11: ff4-newgame's peak line, NDSPlay28 with SOUND 0)
    parameter integer G3D_WQAW = 6,                 // 3D: log2 polygon-store write-queue records (nds_g3d_store WQ_AW; plan-next §24 A: 64, same M10Ks)
    parameter integer G3D_URG = 1,                  // 3D: the store's writes alternate with the CPUs/DMA on PSRAM when its queue is 3/4 full (§24 B)
    // 3D store on PSRAM as blocks (plan-next §26 option a, docs/psram-ds.md "BW"): bit 0 a record (or a polygon's
    // vertex records 2k, 2k+1) as one async block write (nds_psram BW, nds_mr_arb B_BLK), bit 1 the loader's vertex
    // pairs as one 8-word read (B8), bit 2 the block write's chips start on its first word (BW_EARLY). 0: as before
    parameter integer STORE_BW = 7,
    parameter integer G3D_DROP = 1,                 // 3D: a line's polygon the store pool can't hold is dropped instead of the frame (nds_g3d_store DROP; item 16)
    parameter integer G3D_FLINK = 1,                // 3D: polygon store's free slots and chunks as chains in its link RAMs, no free-list RAMs (nds_g3d_store FLINK; -2 M10K). 0: as before
    parameter integer G3D_SL = 9,                   // 3D: log2 polygon-store pool slots (MKDS race intro: up to 260 polygons on one line; ff4-newgame 308; NDSPlay28: 9)
    parameter integer G3D_TXD = 5,                  // 3D raster: texel request-to-use stages added (budget-3d)
    parameter integer G3D_PXD = 5,                  // 3D raster: palette request-to-use stages added (budget-3d)
    parameter integer G3D_RULES = 33554431,             // 3D: the DS's 3D rules of 2026-12-30, one bit each (docs/results/3d-rules-20261230): 1 to 32 gpu3d_raster RULES (whole depth steps X, Y; shared edges; W factor; texture rounding; coverage start), 64 gpu3d_gxfin VTXZ (vertex depth), 128 gpu3d_gxclip1 CLTU (a clipped vertex's texture coordinates rounded up), 256 gpu3d_raster RULES 256 (mister-fd72af86.md: six more, one bit), 512 its CLRF (its red from (c << 12) | 0FFh), 1024 LFR (needs 512; toon and highlight take red with the light's four bits below its five), 2048 gpu3d_gxclip1 CLXY (needs 256; a clipped vertex's Z and W to the nearest, Y down, X up), 4096 gpu3d_raster RULES 4096 (mister-1604cd06.md: coverage steps at undrawn pixels, shadow masks from frame to frame, a wire frame's transparent texel black); 1 only with 32 (one multiplier; alone it misses timing by 4.9 ns), 1 to 4 only with 64; 94 leaves out 1 and 32, +81 ALMs against +192 for 127; 94 from NDSPlay109 on (block fit #4668); 8192 to 131072 the batch of 2026-12-31 (docs/results/3d-rules-20261230/ties.md): 8192 facing by the line's width, 16384 equal depth only front over back, 32768 shared edges flat or steep alike (needs 4), 65536 the ends' depth without bit 0, 131072 W-buffer depth from the pixel's W
    parameter integer G3D_TSP = 7,                  // 3D: three paths cut by registers and nearer decodes, timing only (gpu3d_front, gpu3d_gxeng, gpu3d_gxfin TSP): off until a build needs it
    parameter integer G3D_TSR = 7,                  // 3D raster: bit 0 the late descriptor's load without the pipeline's stall, bit 1 the shade weights' tests before their register (timing only, gpu3d_raster TSR)
    parameter integer G3D_NP5 = 1,                  // 3D raster: the two-palette stall without the format test (timing only)
    parameter integer G3D_EQT = 32,                  // 3D raster: texture requests up to this many pixels ahead of their use, in place of TXD / PXD (0: off)
    parameter integer G3D_EQP = 16,                 // 3D raster: with G3D_EQT, palette requests ahead (pixels)
    parameter integer G3D_EQW = 5,                  // 3D raster: with G3D_EQT, log2 texture / palette words asked for ahead
    parameter integer G3D_EQWP = 5,                 // 3D raster: the same for the palette's alone (0: as G3D_EQW; 5: one MLAB deep)
    parameter integer G3D_TCP2 = 1,                 // 3D raster: with G3D_TCP, the 8 KiB palette cache in 2 ways: fewer blocks from the SDRAM (nds_g3d_tcp P2)
    parameter integer G3D_TCHX = 1,                 // 3D raster: with G3D_TCP, textures 8 KiB apart in different sets of the texture cache (nds_g3d_tcq HX)
    parameter integer G3D_TCPF = 1,                 // 3D raster: with G3D_TCP, a palette block is asked for before a texture block: it is used sooner (nds_g3d_tcp PF)
    parameter integer G3D_TCP = 1,                  // 3D raster: both texel caches as one that looks a request up once (nds_g3d_tcp; for G3D_TCV2 and its options)
    parameter integer G3D_FPSKIP = 1,               // 3D final pass: skips the fog steps a frame does not use
    parameter integer G3D_TRU = 0,                  // 3D raster: texture reads of the last two halfwords reused
    parameter integer G3D_FPCLR = 1,                // 3D final pass: its clear waits for a free write clock from F_3 on
    parameter integer G3D_YLIM2 = 1,                // 3D ring: the store two lines further past the ring's writes
    parameter integer G3D_RING3 = 0,                // 3D ring: three read slots, the line after the needed one read early (S2c RING3, claude/s2c-ring3 412034e1). RC12c room: 0, -1 M10K (gsdd-battle and mpp-game 0 late lines without it; docs/rc12c-room.md)
    parameter integer G3D_WYLD = 1,                 // 3D ring (with RPRI): a line's write gives way to the needed line's read at each 8-word block, and resumes there (nds_g3d_ring WYLD). A line write is 32 blocks; one begun just before the needed line's turn held its read 2,610 clk (MKDS Figure-8 in race, RC12f: line 49 delivery-late; 0 with 1). A resumed write reads its block's first word through W0's idle read
    parameter integer G3D_RPRI = 1,                 // 3D ring: the needed line's read before a staged line's write, as the DS's display reads its line buffer first. Needed with G3D_LEAD 192: a light frame's raster runs ~110 lines ahead and writes-first spends 3.0-3.8K of a line's 4,260 clk on writes (DoS intro text: lines 3-8 delivery-late, 26 in 30 frames with 0; 0 with 1; docs/results/dos-intro-delivery)
    parameter integer G3D_LLR = 0,                  // 3D ring: late lines show the polygons drawn so far (DS rule)
    // RAM_MOVE: MLAB arrays to M10K with a falling-edge read (docs/rc8-packing.md section 3; each bit one move, cycles
    // unchanged): 2 the cart's ROM line (nds_cart), 4 the GX spill (gpu3d_gxfront u_gat), 8 the raster's texel/palette
    // queues (u_tq/u_pq), 16 the texture and palette caches' request queues (nds_g3d_cache2 u_q0/u_q1/u_q2), 64 the
    // display's BG reference copy for CPU writes (nds_disp_refs FE: 2 MLAB LABs -> 1 M10K; RC11 room, route 2), 128 its
    // copy for the sequencer (FE_S; off: its reference-step adder path is half a cycle, #2436/#2438 -0.94 ns), 256 the
    // VRAM port's write queue (nds_vram WQ_FE, VR_WBQ's 16 x 56: 3 MLAB LABs -> 2 M10K; its head word feeds only the
    // buffer's load mux), 512 the raster front's left-slope ring u_er0 (5 MLAB LABs -> 3 M10K) and 1024 its u_eps (3 -> 2): registered reads
    // both, not falling-edge ones; 2048 the texture caches' arrived blocks (nds_g3d_tcp u_bb, 4 -> 2), 4096 the engine's collected parameters
    // (gpu3d_gxeng u_pcd, 2 -> 1), 8192 the PSRAM's write buffer (nds_psram BWM: bwd, 2 -> 1; a registered read, as its swq was),
    // 16384 the front's u_eps in one block for two (gpu3d_front EPS9: 39 bits of 48; needs G3D_RULES 256), 32768 the engine's test results in one for two
    // (gpu3d_gxeng TS1), 65536 the engine's word queue in 40 bits, two MLABs for three (WQ40)
    parameter integer RAM_MOVE = 261888,  // (2026-12-31, evening: 2048 on again and 131072 new, the raster's second edge memory in one block and an MLAB (gpu3d_front ER1S, about 10 ALMs): with GL_CUT2 2 and the 230-line picture's block 304. Without ER1S in the source, 2048 off) (2026-12-31, later: 4096 on again and 8192 new, for blocks that 16384, 32768 and GL_CUT 16777216 free: 303) (2026-12-31: 1024 on again, in the two blocks GL_CUT 65536 and 131072 free: 304 blocks as before) (2026-12-30, later: 1024, 2048 and 4096 off again: #4647 needed 308 of 308 blocks and its RAM cells found no legal place, 303 now; the two with the least time left went) (2026-12-30: 512, 1024, 2048 and 4096 new: the ARM9 caches at the DS's sizes left 9 blocks free; those with the most time behind them, docs/results/room-mlab2-20261230) (2026-12-20: bits 2 and 64 off, the cart's 4x32 ROM line and the display refs' CPU copy back in their MLAB forms (-2 M10K, +4 LABs) toward the 256-block OBJ texel cache's +4 (with nds_arm7_port u_sf, u_il); cart_eq QFE 0 vs 1 10/10 equal) (0.5.5: bit 32 (PSRAM B8 buffers) back on, the 2 M10K the room batch b1a7057b4 freed; rc15f room had it off for the ARM9 register file)               // RC8p2: the cart ROM line (2) and the PSRAM B8 buffers (32); RC11 room: + the display refs (64); RC12c room: + the VRAM write queue (256); 4/8 failed their blocks (#2265 +4 ALMs, #2263 -3.43 ns), 16 unpriced; 32 PSRAM B8 buffers
    parameter integer G3D_TL = 10,                 // 3D texture cache: log2 sets
    parameter integer G3D_PL = 8,                   // 256 palette lines for short reuse windows in the 3D raster
    // 1 (the Pocket): main RAM and VRAM power up random, so the boot program clears them.
    // 0 only in sim/pocket_ds's state import (docs/state-import.md): memories as loaded,
    // and the boot ROM's import check enabled
    parameter integer MEM_DIRTY = 1,
    // 1: when the DS switches itself off (the power manager's register 0 bit 6: the firmware after a changed setting, or a
    // game) it starts again as after loading the core: the DS menu, or the game with Skip Firmware On
    // (docs/results/pwr-restart-20261222). Needs SHELL_CPU. 0: nothing happens, the screens stay dark
    parameter integer PWR_RESTART = 1,
    // 1: the DS's firmware can change its user settings (nds_spi FWR, ds-rules R404): the writes go into the firmware image in
    // SDRAM, so they last until the core is closed
    parameter integer FW_WR = 1,
    parameter [31:0] MS_CLOCKS = 32'd74250
) (
    input wire [18:0] cnt74,             // apf_top's free-running count of clk_74a (GL_CUT2 16: the link's time-outs count its turns)
    input wire clk_74a,
    input wire clk_74b,
    inout  wire [7:0] cart_tran_bank2,
    output wire       cart_tran_bank2_dir,
    inout  wire [7:0] cart_tran_bank3,
    output wire       cart_tran_bank3_dir,
    inout  wire [7:0] cart_tran_bank1,
    output wire       cart_tran_bank1_dir,
    inout  wire [7:4] cart_tran_bank0,
    output wire       cart_tran_bank0_dir,
    inout  wire cart_tran_pin30,
    output wire cart_tran_pin30_dir,
    output wire cart_pin30_pwroff_reset,
    inout  wire cart_tran_pin31,
    output wire cart_tran_pin31_dir,
    input  wire port_ir_rx,
    output wire port_ir_tx,
    output wire port_ir_rx_disable,
    inout  wire port_tran_si,
    output wire port_tran_si_dir,
    inout  wire port_tran_so,
    output wire port_tran_so_dir,
    inout  wire port_tran_sck,
    output wire port_tran_sck_dir,
    inout  wire port_tran_sd,
    output wire port_tran_sd_dir,
    output wire [21:16] cram0_a,
    inout  wire [ 15:0] cram0_dq,
    input  wire         cram0_wait,
    output wire         cram0_clk,
    output wire         cram0_adv_n,
    output wire         cram0_cre,
    output wire         cram0_ce0_n,
    output wire         cram0_ce1_n,
    output wire         cram0_oe_n,
    output wire         cram0_we_n,
    output wire         cram0_ub_n,
    output wire         cram0_lb_n,
    output wire [21:16] cram1_a,
    inout  wire [ 15:0] cram1_dq,
    input  wire         cram1_wait,
    output wire         cram1_clk,
    output wire         cram1_adv_n,
    output wire         cram1_cre,
    output wire         cram1_ce0_n,
    output wire         cram1_ce1_n,
    output wire         cram1_oe_n,
    output wire         cram1_we_n,
    output wire         cram1_ub_n,
    output wire         cram1_lb_n,
    output wire [12:0] dram_a,
    output wire [ 1:0] dram_ba,
    inout  wire [15:0] dram_dq,
    output wire [ 1:0] dram_dqm,
    output wire        dram_clk,
    output wire        dram_cke,
    output wire        dram_ras_n,
    output wire        dram_cas_n,
    output wire        dram_we_n,
    output wire [16:0] sram_a,
    inout  wire [15:0] sram_dq,
    output wire        sram_oe_n,
    output wire        sram_we_n,
    output wire        sram_ub_n,
    output wire        sram_lb_n,
    input wire vblank,
    output wire dbg_tx,
    input  wire dbg_rx,
    output wire user1,
    input  wire user2,
    inout  wire aux_sda,
    output wire aux_scl,
    output wire vpll_feed,
    output wire [23:0] video_rgb,
    output wire        video_rgb_clock,
    output wire        video_rgb_clock_90,
    output wire        video_de,
    output wire        video_skip,
    output wire        video_vs,
    output wire        video_hs,
    output wire audio_mclk,
    input  wire audio_adc,
    output wire audio_dac,
    output wire audio_lrck,
    output wire        bridge_endian_little,
    input  wire [31:0] bridge_addr,
    input  wire        bridge_rd,
    output reg  [31:0] bridge_rd_data,
    input  wire        bridge_wr,
    input  wire [31:0] bridge_wr_data,
    input wire [31:0] cont1_key,
    input wire [31:0] cont2_key,
    input wire [31:0] cont3_key,
    input wire [31:0] cont4_key,
    input wire [31:0] cont1_joy,
    input wire [31:0] cont2_joy,
    input wire [31:0] cont3_joy,
    input wire [31:0] cont4_joy,
    input wire [15:0] cont1_trig,
    input wire [15:0] cont2_trig,
    input wire [15:0] cont3_trig,
    input wire [15:0] cont4_trig
);
    assign port_ir_tx = 0, port_ir_rx_disable = 1;
    // the cartridge slot: idle (inputs, controls high) unless GBA_CART's nds_gba_cart drives it (below)
    wire [15:0] gc_ad_o; wire [7:0] gc_a_o;
    wire gc_ad_oe, gc_a_oe, gc_ncs, gc_nrd, gc_nwr, gc_ncs2, gc_p30;
    wire [63:0] gc_dg;                      // nds_gba_cart's dg_* (GC_DIAG)
    wire [31:0] cart_note74;                // core_bridge_cmd_lean: 0x00B1's word (GC_DIAG)
    assign cart_tran_bank2 = gc_ad_oe ? gc_ad_o[15:8] : 8'bz, cart_tran_bank3 = gc_ad_oe ? gc_ad_o[7:0] : 8'bz;
    assign cart_tran_bank1 = gc_a_oe ? gc_a_o : 8'bz;
    assign cart_tran_bank1_dir = gc_a_oe, cart_tran_bank2_dir = gc_ad_oe, cart_tran_bank3_dir = gc_ad_oe;
    // PHI (bank0[7]) low while the cartridge is in use, as the GBA holds it (and kewalker/gba-core); high (the template's) otherwise
    assign cart_tran_bank0 = {!gc_p30 || gc_phi, gc_nwr, gc_nrd, gc_ncs}, cart_tran_bank0_dir = 1;
    assign cart_tran_pin30 = gc_p30 ? gc_ncs2 : 1'bz, cart_tran_pin30_dir = gc_p30, cart_pin30_pwroff_reset = gc_p30;
    assign cart_tran_pin31 = 1'bz, cart_tran_pin31_dir = 0;
    assign port_tran_si = 1'bz, port_tran_so = 1'bz, port_tran_sck = 1'bz, port_tran_sd = 1'bz;
    assign port_tran_si_dir = 0, port_tran_so_dir = 0, port_tran_sck_dir = 0, port_tran_sd_dir = 0;
    assign dbg_tx = 1'bz, user1 = 1'bz, aux_sda = 1'bz, aux_scl = 1'bz, vpll_feed = 1'bz;
    assign bridge_endian_little = 1;        // bridge words carry file bytes little-endian

    // data slot 9: the touch points (PTS; sw/scpu/cache.c pt_load): 16 bytes the Pocket loads at launch and writes back on
    // quit, at bridge 0x60200000, SDRAM word 0xE0000 (nds_apf_host, nds_save_read TWO); tools/ds/package.py POINTS_SLOT.
    // With NDS_DEBUG it is the debug log's slot (516 bytes at 0x40000000: 128 words + 4 spare for the one-word read lag)
    localparam PTS = NDS_DEBUG == 0 && DIAG == 0 && PSB_ON == 0;
    localparam [31:0] LOG_BYTES = NDS_DEBUG != 0 ? 32'd516 : 32'd16;
    localparam integer PSB_ON = PSB != 0 && DIAG == 0 ? 1 : 0;   // (the probe needs DIAG's port and slot: DIAG wins)

    // ---------------- clocks and resets ----------------
    reg [7:0] power_count = 0;
    reg power_reset_n = 0;
    always @(posedge clk_74a) begin
        if (!power_reset_n) power_count <= power_count + 1'b1;
        if (&power_count) power_reset_n <= 1;
    end
    wire clk_bus, clk_mem, clk_cram, clk_vid, clk_vid90, clk_sys, clk_cpu, clk_2x, clk_sys_e, pll_locked;
    nds_pll_ds #(.VID2X(VID2X != 0)) core_pll (.refclk(clk_74a), .rst(!power_reset_n), .clk_bus(clk_bus), .clk_mem(clk_mem),
        .clk_cram(clk_cram), .clk_vid(clk_vid), .clk_vid90(clk_vid90), .clk_sys(clk_sys), .clk_cpu(clk_cpu), .clk_2x(clk_2x), .clk_sys_e(clk_sys_e), .locked(pll_locked));
    (* async_reg = "true" *) reg [2:0] rst_bus_s = 3'b111, rst_mem_s = 3'b111, rst_sys_s = 3'b111;
    always @(posedge clk_bus or negedge pll_locked)
        if (!pll_locked) rst_bus_s <= 3'b111; else rst_bus_s <= {rst_bus_s[1:0], 1'b0};
    always @(posedge clk_mem or negedge pll_locked)
        if (!pll_locked) rst_mem_s <= 3'b111; else rst_mem_s <= {rst_mem_s[1:0], 1'b0};
    always @(posedge clk_sys or negedge pll_locked)
        if (!pll_locked) rst_sys_s <= 3'b111; else rst_sys_s <= {rst_sys_s[1:0], 1'b0};
    // the 3D engine's reset: its own last synchroniser stage (rst_sys_s[2]'s twin, the same value every clock), so the
    // release fans out from two registers (RC11 #2498 1asR: rst_sys_s[2] -> gpu3d_edge sd / gpu3d_fpass px_y -0.272 ns)
    (* async_reg = "true", dont_merge, preserve *) reg rst_3d_s = 1'b1;
    always @(posedge clk_sys or negedge pll_locked)
`ifdef RST3D_MUT
        if (!pll_locked) rst_3d_s <= 1'b1; else rst_3d_s <= rst_sys_s[2] || (PWR_RESTART != 0 && rs_on);   // (mutant: released a clock late)
`else
        if (!pll_locked) rst_3d_s <= 1'b1; else rst_3d_s <= rst_sys_s[1] || (PWR_RESTART != 0 && rs_on);
`endif
    wire rst_bus = rst_bus_s[2], rst_mem = rst_mem_s[2], rst_sys = rst_sys_s[2];
    // PWR_RESTART: the DS alone is reset (nds_top); the memory controllers, their crossings, the ROM cache with SERV and its
    // clock, the save flush and the video keep running, so every transfer the DS had open ends as it began (the crossings
    // hold their request themselves) and nothing is read from the SD card again. rs_on starts at the DS's line 0, so the
    // Pocket's picture keeps its frame, and ends RS_HOLD clocks after the last open card read (a block may still be coming
    // from the SD card). The two reset registers are rst_sys_s[2]'s twins, as rst_3d_s: one register to every DS flop
    localparam integer RS_HOLD = 1024;
    reg rs_pend = 1'b0, rs_on = 1'b0;
    reg rs_warm = 1'b0;                     // a start after a restart: the DS's clock ran on (nds_rtc_fw, SERV), so the boot program must
                                            // not set it to the launch's time again (it finds no time in 0xF24 and leaves it)
    reg [9:0] rs_n = 10'd0;
    wire pwr_off_sys, card_open, ss_busy_sys;
    (* async_reg = "true", dont_merge, preserve *) reg rst_ds_s = 1'b1;
    always @(posedge clk_sys or negedge pll_locked)
        if (!pll_locked) rst_ds_s <= 1'b1; else rst_ds_s <= rst_sys_s[1] || (PWR_RESTART != 0 && rs_on);
    wire rst_ds = PWR_RESTART != 0 ? rst_ds_s : rst_sys;
`ifndef ALTERA_RESERVED_QIS
    initial if (PWR_RESTART != 0 && SHELL_CPU == 0) $error("core_top_ds: PWR_RESTART needs SHELL_CPU");
`endif
    wire rst_74 = !power_reset_n;
    wire take;
    nds_bus_phase phase (.clk_bus(clk_bus), .clk_sys(clk_sys), .take(take));

    // ---------------- APF commands ----------------
    wire reset_n, dataslot_allcomplete;
    wire [31:0] cmd_bridge_rd_data;
    wire rq, rq_ack;
    wire tgt_write, tgt_sv, sv_start, sv_ready, sv_dry, sv_dirty74;   // the save flush during play (nds_apf_host SAVE_FLUSH; ported from NDS Plus, GPL-3.0)
    (* altera_attribute = "-name AUTO_CLOCK_ENABLE_RECOGNITION OFF; -name ALLOW_SYNCH_CTRL_USAGE OFF" *) reg sv_hold = 1'b0;
    wire [15:0] rq_id;
    wire tgt_read, tgt_ack, tgt_done, tgt_get, tgt_open, sv_g, tgt_abort, sv_nm, fc_hold, f_full;
    wire [3:0] tgt_live;
    wire [2:0] tgt_err;
    wire [31:0] tgt_offset, tgt_bridge, tgt_length;
    wire [9:0] dt_addr;
    wire dt_wren;
    wire [31:0] dt_data, dt_q;
    wire sdram_ready, mem_ready74;
    wire [31:0] rtc_date74, rtc_time74;
    wire rtc_valid74;
    nds_sync s_memready (.clk(clk_74a), .d(sdram_ready), .q(mem_ready74));
    wire dt_hold;
    wire ss_start, ss_load, sst_ack, sst_busy, sst_ok, sst_err, ss_run;
    wire host_other;
    wire dock_note74;                       // FILL3D: 0x00B2, the Pocket is in the Dock
    (* async_reg = "true" *) reg [1:0] gba_dirty74 = 2'b0;
    wire ss_svw, fh_blk, fh_tmo, sv_busy74, sv_off74, rd_fly74;
    wire ss_blk, sv_rerun;             // (nds_ss: no new save flush during a savestate; a flush's run again after the blob's)
    wire [11:0] ss_pages;
    wire [3:0] ss_page;
    core_bridge_cmd_lean #(.DT_SDP(DT_SDP), .DOCK(FILL3D == 1 || FILL3D == 2 && FILL_STR != 0)) commands (    // the APF template minus copies of held inputs (tools/apf/bridge_cmd_lean.py)
        .clk(clk_74a), .reset_n(reset_n),
        .bridge_endian_little(bridge_endian_little), .bridge_addr(bridge_addr), .bridge_rd(bridge_rd),
        .bridge_rd_data(cmd_bridge_rd_data), .bridge_wr(bridge_wr), .bridge_wr_data(bridge_wr_data),
        .status_boot_done(power_reset_n), .status_setup_done(power_reset_n), .status_running(reset_n),
        .dataslot_requestread(rq), .dataslot_requestread_id(rq_id), .dataslot_requestread_ack(rq_ack), .dataslot_requestread_ok(1'b1),
        .dataslot_requestwrite(), .dataslot_requestwrite_id(), .dataslot_requestwrite_size(),
        .dataslot_requestwrite_ack(mem_ready74), .dataslot_requestwrite_ok(1'b1),
        .dataslot_update(), .dataslot_update_id(), .dataslot_update_size(),
        .dataslot_allcomplete(dataslot_allcomplete),
        .rtc_epoch_seconds(), .rtc_date_bcd(rtc_date74), .rtc_time_bcd(rtc_time74), .rtc_valid(rtc_valid74),
        .savestate_supported(1'b1), .savestate_addr(32'h6040_0000), .savestate_size({9'd0, ss_pages, 11'd0}), .savestate_maxloadsize(32'h0040_0000),
        .osnotify_inmenu(), .osnotify_cart(cart_note74), .osnotify_docked(dock_note74), .host_other(host_other),
        .savestate_start(ss_start), .savestate_start_ack(sst_ack), .savestate_start_busy(sst_busy), .savestate_start_ok(sst_ok), .savestate_start_err(sst_err),
        .savestate_load(ss_load), .savestate_load_ack(sst_ack), .savestate_load_busy(sst_busy), .savestate_load_ok(sst_ok), .savestate_load_err(sst_err),
        .target_dataslot_read(tgt_read), .target_dataslot_write(tgt_write),
        .target_dataslot_getfile(tgt_get), .target_dataslot_openfile(tgt_open),
        .target_dataslot_ack(tgt_ack), .target_dataslot_done(tgt_done), .target_dataslot_err(tgt_err),
        // (GBA_SLOT: a ROM-cache fetch of a block at 0x20000000+ is the .gba's, slot 13, at that offset less 0x20000000)
        // (bit 28 with it: the .gba's file name, or its save in slot 14: nds_apf_host GBA_ID)
        .target_abort(tgt_abort), .target_live(tgt_live),
        .target_dataslot_id(tgt_sv ? (sv_g ? GBA_SV : 16'd10) : GBA_SLOT != 0 && tgt_offset[29] && !(LINK_FIX[3] && &tgt_offset[28:26]) ?
                            (tgt_offset[28] && |tgt_offset[27:26] ? GBA_SV : GBA_DS) : 16'd1),
        .target_dataslot_slotoffset(GBA_SLOT != 0 ? {tgt_offset[31:30], 1'b0, tgt_offset[28:26] & {3{!tgt_offset[29]}}, tgt_offset[25:0]} : tgt_offset),
        .target_dataslot_bridgeaddr(tgt_bridge), .target_dataslot_length(tgt_length),
        .target_buffer_param_struct(32'h6000_0000), .target_buffer_resp_struct(LINK_FIX[0] ? tgt_bridge : 32'h2000_0000),
        .datatable_addr(dt_addr), .datatable_wren(dt_wren), .datatable_data(dt_data), .datatable_q(dt_q), .datatable_hold(dt_hold));

    // ---------------- APF side (clk_74a): loads and ROM-cache fetches ----------------
    wire f_wr;
    wire [56:0] f_wdata;
    wire fc_recv;
    wire [119:0] fc_data74;
    wire [13:0] fc_slot74;                  // (SHELL_CPU: from the cache's MLAB, read at the bridge's address)
    wire sizes_valid;
    wire gba_loaded74;                      // GBA_SLOT: a .gba is loaded (the host's scan)
    localparam [15:0] GBA_DS = 16'd13, GBA_SV = 16'd14;   // the GBA slot's data slots: the .gba, its save
    wire [31:0] rom_size, size9, size7, sizefw, ms;
    // the save (docs/saves.md): slot 10 at data.json position 6, its memory at
    // SDRAM byte 0x100000 (nds_vram's save port); the type is the boot
    // program's (BOOTCTL[6:4], static once the DS runs)
    wire [7:0] save_info;
    wire [20:0] save_loaded, save_bytes;
    wire [2:0] save_type_sys;
    // BOOTCTL[6:4] is written once by the boot program and static from then
    // on (the size word is read at quit), so two flops are enough for 3 bits
    (* async_reg = "true" *) reg [2:0] save_type_s1 = 0, save_type74 = 0;
    // (PWR_RESTART: BOOTCTL is 0 again from a restart until the boot program has run; the host keeps the type, so the Pocket
    // still saves the whole chip if it quits then, and a flush that waits still goes out)
    reg [2:0] save_type_h = 3'd0;
`ifdef RS_TYPE_MUT
    always @(posedge clk_sys) save_type_h <= save_type_sys;                 // (mutant: the type lost over the restart)
`else
    always @(posedge clk_sys) if (save_type_sys != 3'd0) save_type_h <= save_type_sys;
`endif
    always @(posedge clk_74a) begin save_type_s1 <= PWR_RESTART != 0 ? save_type_h : save_type_sys; save_type74 <= save_type_s1; end
    // T19: one clock at every turn of cnt74 (7.06 ms) and of its low 17 bits (1.77 ms)
    localparam bit T19 = (GL_CUT2 & 16) != 0 && NDS_DEBUG == 0;
    reg [1:0] c74_d = 2'b00;
    always @(posedge clk_74a) c74_d <= T19 ? {cnt74[18], cnt74[16]} : 2'b00;
    wire tk19 = c74_d[1] && !cnt74[18], tk17 = c74_d[0] && !cnt74[16];
    nds_apf_host #(.T19(T19), .MS_W((GL_CUT & 32768) != 0 && NDS_DEBUG == 0 ? 16 : 32), .FC_RAM(SHELL_CPU), .LOG_POS(4), .LOG_BYTES(LOG_BYTES), .MS_CLOCKS(MS_CLOCKS), .PASS_A(0), .SAVE_FLUSH(1),
                   .SAVE_POS(6), .SAVE_BASE_W(24'h04_0000), .LINK_FIX(LINK_FIX), .SV_DRY(SAVE_DRY), .GBA_ID(GBA_SLOT != 0 ? 13 : -1), .DIAG_POS(DIAG != 0 || PSB_ON != 0 ? 7 : -1), .DIAG_LOAD(PSB_ON != 0)) host (
        .clk(clk_74a), .reset(rst_74), .tk19(tk19), .tk17(tk17), .allcomplete(dataslot_allcomplete),
        .sv_dirty(sv_dirty74), .sv_hold(sv_hold || (LINK_FIX[8] ? fh_blk : ss_blk)), .ss_on(sst_busy || fh_blk), .rd_fly(rd_fly74), .sv_busy(sv_busy74), .sv_off(sv_off74), .sv_ready(sv_ready), .sv_dry(sv_dry), .sv_start(sv_start), .tgt_write(tgt_write), .tgt_sv(tgt_sv),
        .bridge_wr(bridge_wr), .bridge_addr(bridge_addr), .bridge_wr_data(bridge_wr_data),
        .save_type(save_type74), .save_loaded(save_loaded), .save_info(save_info), .save_bytes(save_bytes),
        .dt_addr(dt_addr), .dt_wren(dt_wren), .dt_data(dt_data), .dt_q(dt_q), .dt_hold(dt_hold),
        .tgt_read(tgt_read), .tgt_offset(tgt_offset), .tgt_bridge(tgt_bridge), .tgt_length(tgt_length),
        .tgt_ack(tgt_ack), .tgt_done(tgt_done), .tgt_err(tgt_err), .tgt_get(tgt_get), .tgt_open(tgt_open), .sv_g(sv_g), .gba_dirty(gba_dirty74[1]),
        .f_wr(f_wr), .f_data(f_wdata), .fc_recv(fc_recv), .fc_data(fc_data74), .fc_slot(fc_slot74), .fc_hold(fc_hold),
        .bridge_rd(bridge_rd), .tgt_live(tgt_live), .tgt_abort(tgt_abort), .sv_nm(sv_nm), .f_full(f_full),
        .sizes_valid(sizes_valid), .gba_loaded(gba_loaded74), .rom_size(rom_size), .bios9_size(size9), .bios7_size(size7), .fw_size(sizefw),
        .crc9(), .crc7(), .crcfw(), .load_jumps(), .load_words(),
        .a_state(), .a_crc(), .a_sig(), .a_words(), .a_ms(),
        .a_cmds(), .a_errors(), .a_jumps(), .f_cmds(), .f_errors(), .ms(ms));

    wire ss_prog, ss_took, ss_gone;
    nds_fetch_hold #(.TKB(T19 ? 19 : 0), .ON(SS_FHOLD != 0), .FIX(LINK_FIX >> 8 & 7), .SQ(LINK_FIX >> 13 & 1)) u_fhold (.tk(tk19), .sv_blk(fh_blk), .sv_off(sv_off74), .tmo(fh_tmo), .clk(clk_74a), .reset(rst_74), .start(ss_start), .load(ss_load), .busy(sst_busy), .prog(ss_prog), .took(ss_took),
        .rd_run(ss_run), .other(host_other), .pages(ss_pages), .bridge_rd(bridge_rd), .bridge_wr(bridge_wr), .bridge_addr(bridge_addr), .hold(fc_hold), .gone(ss_gone));

    // ---------------- crossings from clk_74a ----------------
    wire f_valid, f_rd, f_overflow;
    wire [56:0] f_rdata;
    wire [6:0] f_wfill;
    reg  f_deep = 1'b0;                     // HC_FILL: the FIFO is that full (clk_74a)
`ifdef HC_FILL_MUT
    always @(posedge clk_74a) f_deep <= 1'b0;                       // (mutant: the card's words never go first)
`else
    always @(posedge clk_74a) f_deep <= HC_FILL != 0 && f_wfill >= 7'(HC_FILL);
`endif
    wire f_deep_m;                          // (clk_mem)
    nds_sync #(.W(1)) s_deep (.clk(clk_mem), .d(f_deep), .q(f_deep_m));
    nds_dcfifo #(.W(57), .A(6)) wfifo (.wclk(clk_74a), .wreset(rst_74), .wr(f_wr), .wdata(f_wdata), .full(f_full), .overflow(f_overflow), .wfill(f_wfill),
        .rclk(clk_bus), .rd(f_rd), .valid(f_valid), .rdata(f_rdata));
    wire fc_send, fc_busy;
    wire [119:0] fc_data;
    // the cache holds fc_data from send until the command's marker returns,
    // after the host is done with it: only the toggles cross
    nds_bundle_cdc #(.W(120), .SOURCE_HOLDS(1)) x_fetch (.a_clk(clk_bus), .a_send(fc_send), .a_data(fc_data), .a_busy(fc_busy),
        .b_clk(clk_74a), .b_recv(fc_recv), .b_data(fc_data74));
    reg info_sent = 0;
    always @(posedge clk_74a) if (rst_74) info_sent <= 0; else if (sizes_valid) info_sent <= 1;
    wire info_recv;
    wire [31:0] rom_size_b;
    wire        fw_half_b;
    wire [2:0]  fs_miss_b;                  // firmware.bin, bios7.bin, bios9.bin not loaded (or far too short)
    wire        gba_loaded_b;               // (GBA_SLOT) with rom_size, static from then on
    // rom_size is written once, by the host's data-table scan before
    // sizes_valid, and never again: only the toggles cross
    // (with it, whether firmware.bin is 128 KiB, bit 17 of its size (a 256 KiB one has bit 18), a DSi/3DS DS-mode dump: nds_spi mirrors it across the 256 KiB)
    nds_bundle_cdc #(.W(37), .SOURCE_HOLDS(1)) x_info (.a_clk(clk_74a), .a_send(sizes_valid && !info_sent),
        .a_data({sizefw[19:17] == 3'd0, size7[17:14] == 4'd0, size9[15:12] == 4'd0, GBA_SLOT != 0 && gba_loaded74, sizefw[17], rom_size}),
        .a_busy(), .b_clk(clk_bus), .b_recv(info_recv), .b_data({fs_miss_b, gba_loaded_b, fw_half_b, rom_size_b}));
    reg info_ok = 0;
    always @(posedge clk_bus) if (rst_bus) info_ok <= 0; else if (info_recv) info_ok <= 1;
    // the APF's date and time, once, for the RTC
    // the RTC: core_bridge_cmd_lean keeps the first RTC command's date and time (rtc_valid74 a level from
    // it on, the registers never written again), so clk_sys reads them directly: rtc_valid74 through two
    // flops, then 8 clocks for the static values to settle on any route (clk_74a is asynchronous, the
    // paths unconstrained), then rtc_ok (nds_rtc loads them and keeps reading them). No 64-bit copy.
    (* async_reg = "true" *) reg rtc_v1 = 0, rtc_v2 = 0;
    reg [3:0] rtc_wait = 0;
    reg rtc_ok = 0;
    always @(posedge clk_sys) begin
        rtc_v1 <= rtc_valid74; rtc_v2 <= rtc_v1;
        if (rst_sys || !rtc_v2) begin rtc_wait <= 0; rtc_ok <= 0; end
        else if (!rtc_ok) begin rtc_wait <= rtc_wait + 1'b1; if (rtc_wait == 4'd7) rtc_ok <= 1; end
    end
    wire [63:0] rtc_sys = {rtc_date74, rtc_time74};
    reg tick_ms = 0;
    reg [15:0] bus_tick = 0;
    always @(posedge clk_bus) begin
        tick_ms <= bus_tick == 16'd33513;
        bus_tick <= bus_tick == 16'd33513 ? 16'd0 : bus_tick + 1'b1;
    end

    // ---------------- SDRAM and its clients (clk_bus) ----------------
    // 0 bottom-screen reads, 1 unused (the bottom-screen writes go through
    // the controller's write FIFO, bw_*), 2 bridge-write FIFO, 3 VRAM, 4 ROM
    // cache, 5 BIOS/firmware words, 6 the save's write-back (quit only)
    localparam integer NC = 7;
    wire bw_valid, bw_read, sd_ref_late;
    localparam integer XW = VR_PH != 0 ? 58 : 56;  // the write-chain FIFO's word: {half enables (VR_PH), address, data}
    wire [XW-1:0] bw_q;
    wire [1:0]  bw_he = VR_PH != 0 ? bw_q[XW-1 -: 2] : 2'b11;
    wire [NC-1:0] c_valid, c_write, c_quad, c_ready, r_valid;
    wire [NC*24-1:0] c_addr;
    wire [NC*32-1:0] c_wdata;
    wire [NC*4-1:0] c_be;
    wire [31:0] r_data;
    // The SDRAM bus (M1, nds_sdram_bus): nds_sdram_mc on clk_mem behind one
    // arbiter, one crossing per client. Ports, first served first: 0
    // bottom-screen reads, 1 bridge-write FIFO, 2 VRAM (32-byte blocks), 3 ROM
    // cache, 4 BIOS/firmware words, 5 the save's write-back. The clk_bus
    // clients keep nds_sdram's c_* contract (indices 2, 4, 6 below), the
    // clk_sys ones nds_x2b's.
`ifdef RING_GEN
    localparam integer RING_I = 1;          // (simulation: nds_ring_gen drives the ring's ports)
`else
    localparam integer RING_I = RING;
`endif
    localparam integer NP = DIAG != 0 || PSB_ON != 0 ? 8 : RING_I != 0 ? 7 : 6;   // (DIAG, PSB: port 6 is there, idle without RING)
    wire [NP-1:0] p_valid, p_we, p_take, p_w;
    wire [NP*24-1:0] p_addr;
    wire [NP*4-1:0] p_n, p_be;
    wire [NP*32-1:0] p_wdata;
    wire [31:0] p_wd, r_data4, r_data6;
    // DL_PRI: the deadline flags (levels from clk_sys registers) into clk_mem
    wire ds_hurry2d, ds_rg_hurry;          // nds_disp / nds_g3d_ring deadline flags (clk_sys)
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *) reg [1:0] hz2_s = 0, hzr_s = 0;
    always @(posedge clk_mem) begin hz2_s <= {hz2_s[0], ds_hurry2d}; hzr_s <= {hzr_s[0], ds_rg_hurry}; end
    wire vw_hot;                            // VW_HOT: nds_video's w_hot (clk_sys)
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *) reg [1:0] vwh_s = 0;
    reg vw_or_wf = 0, wf_hot = 0;           // WF_HOT (clk_sys): a register into the synchroniser
    always @(posedge clk_mem) vwh_s <= {vwh_s[0], VW_HOT != 0 && (WF_HOT != 0 ? vw_or_wf : vw_hot)};
    wire vm_half;                          // (G3D_TCHB: nds_vram's 16-byte block)
    wire vm_tex, vs_hot;                   // (TX_HURRY: nds_vram's 3D block flag, x_vram's held view of it)
    wire tx_hot = (TX_HURRY & 1) != 0 && vs_hot && !((TX_HURRY & 8) != 0 && hzr_s[1]);
    // (TX_HURRY: the VRAM port's waiting request is a 3D texture/palette block: m_hot, a view of x_vram's held
    // request like its m_addr)
    reg hc_go = 1'b0;                       // HC_FIRST: urgent, and a card word that waits would turn the chain off
`ifdef HC_FIRST_MUT
    always @(posedge clk_mem) hc_go <= HC_FIRST != 0 && HOT_CARD != 0;     // (mutant: also while nothing is urgent)
`else
    always @(posedge clk_mem) hc_go <= HC_FIRST != 0 && HOT_CARD != 0 && vwh_s[1] && (HC_FILL == 0 || f_deep_m);
`endif
    wire [NP-1:0] p_hurry = DL_PRI != 0 ? NP'({hzr_s[1], 3'b000, hz2_s[1] || tx_hot, hc_go, 1'b0}) : {NP{1'b0}};
    // a texture block's hurry ends write chains only with TX_HURRY bit 1 (the 2D and ring deadlines always do)
    wire [NP-1:0] p_soft  = NP'({1'b0, 3'b000, (TX_HURRY & 2) == 0 && !hz2_s[1] && tx_hot, 2'b00});   // (Quartus: no ~ before a cast)
    wire [NP-1:0] p_cut   = ~(p_soft | (HC_FIRST != 0 ? NP'(2) : NP'(0)));     // (a card word waits a running chain out)
    wire [NP-1:0] p_first = NP'({(TX_HURRY & 4) != 0, 4'b0000, HC_FIRST != 0, 1'b0});
    // HOT_CARD: the urgent write chain (VW_HOT, WF_HOT) lets a waiting card word (port 1) and a waiting read of the save for the Pocket
    // (port 3 while x_share serves the save, not the ROM cache's own reads) go first, as the video port
    wire sh_own;
    reg  sh_own_m = 1'b0;                   // (set a clk_bus or more before the port's request)
    // (from the save's request on, not only while it owns the port: x_share gives the port back between every two of its words, and a read of the
    //  ROM cache that goes in there would wait behind the urgent chain with the save's next word behind it. Not all of port 3: in normal play
    //  the ROM cache's reads stay behind the urgent chain, which keeps the display capture in time)
`ifdef HOTC_OWN_MUT
    always @(posedge clk_mem) sh_own_m <= sh_own;                   // (mutant)
`else
    always @(posedge clk_mem) sh_own_m <= sh_own | c_valid[6];
`endif
    wire [NP-1:0] p_hotw  = HOT_CARD != 0 ? NP'({sh_own_m, 1'b0, HC_FILL == 0 || f_deep_m, 1'b0}) : {NP{1'b0}};
    wire p_nx0;                 // (TSP_2D bit 4) x_vrd's request on the next clk_mem edge
    wire p_nx1, p_nx3;          // (SDB_WX) bp_bridge's and bp_cache's
    nds_sdram_bus #(.W0((TSP_2D & 16) != 0 ? 1 : 0), .WX(SDB_WX), .RT_LFSR((GL_CUT & 4) != 0 ? 1 : 0), .BMAP(SDRAM_BMAP), .AHEAD(SDRAM_AHEAD), .HOT(VW_HOT), .N(NP), .OPEN(SDRAM_OPEN), .OUT_REG(SDRAM_OREG), .OB_M10K(0), .HURRY(DL_PRI), .WRAP(G3D_TCWF != 0 ? 4 : 0), .WREG((SD_RLAT & 4) == 0 ? 1 : 0), .RV(RING_I != 0 && RING_VQ != 0 ? 6 : -1)) sdram (.m_hurry(p_hurry), .m_cut(p_cut), .m_first(p_first), .m_hotw(p_hotw), .clk(clk_mem), .init(rst_mem), .ready(sdram_ready),
        .m_valid(p_valid), .m_nx0(p_nx0), .m_nx(NP'({p_nx3, 1'b0, p_nx1, 1'b0})), .m_we(p_we), .m_addr(p_addr), .m_n(p_n), .m_wdata(p_wdata), .m_be(p_be), .m_take(p_take),
        .w_valid(p_w), .w_data(p_wd), .bw_hot(vwh_s[1]),
        .bw_valid(bw_valid), .bw_addr(bw_q[55:32]), .bw_data(bw_q[31:0]), .bw_he(bw_he), .bw_read(bw_read), .ref_late(sd_ref_late),
        .SDRAM_DQ(dram_dq), .SDRAM_A(dram_a), .SDRAM_BA(dram_ba), .SDRAM_DQML(dram_dqm[0]), .SDRAM_DQMH(dram_dqm[1]),
        .SDRAM_nWE(dram_we_n), .SDRAM_nRAS(dram_ras_n), .SDRAM_nCAS(dram_cas_n), .SDRAM_CKE(dram_cke), .SDRAM_CLK(dram_clk));
    // read words: one FIFO for the clk_bus clients (1, 3; port 5 is idle: the save shares port 3), one for the
    // clk_sys ones (0, 2, 4)
    wire [NP-1:0] wb_v, ws_v;
    wire [31:0] wb_d, ws_d;
    nds_sdram_words #(.N(NP), .SEL(NP'(8'b00001010)), .A(3)) words_bus (.clk_mem(clk_mem), .w_valid(p_w), .w_data(p_wd),
        .rclk(clk_bus), .o_valid(wb_v), .o_data(wb_d));
    // (PSB: port 7 reads too, the probe's log header at boot)
    nds_sdram_words #(.N(NP), .SEL(NP'(PSB_ON != 0 ? 8'b11010101 : 8'b01010101)), .A(4), .RS((SD_RLAT & 1) != 0 ? 1 : 2)) words_sys (.clk_mem(clk_mem), .w_valid(p_w), .w_data(p_wd),
        .rclk(clk_sys), .o_valid(ws_v), .o_data(ws_d));
    nds_sdram_bport #(.SHARED(1), .SYNC_TAKE(1)) bp_bridge (.clk_bus(clk_bus), .clk_mem(clk_mem), .reset(rst_bus),
        .c_valid(c_valid[2]), .c_write(c_write[2]), .c_quad(c_quad[2]), .c_addr(c_addr[71:48]), .c_wdata(c_wdata[95:64]),
        .c_be(c_be[11:8]), .c_ready(c_ready[2]), .r_valid(r_valid[2]), .r_data(),
        .m_valid(p_valid[1]), .m_nx(p_nx1), .m_we(p_we[1]), .m_addr(p_addr[47:24]), .m_n(p_n[7:4]), .m_wdata(p_wdata[63:32]),
        .m_be(p_be[7:4]), .m_take(p_take[1]), .w_valid(wb_v[1]), .w_data(wb_d));
    // the ROM cache (client 4) and the save's write-back at quit (client 6) share one port (nds_bport_share:
    // the cache's requests pass straight through; the save's single reads get the port while the cache is
    // idle), so bus port 5 is idle (budget-3d.md H2)
    wire sv_low;                            // (SAVE_LOW)
    wire sh_valid, sh_write, sh_quad, sh_ready, sh_rvalid;
    wire [23:0] sh_addr;
    wire [31:0] sh_wdata;
    wire [3:0] sh_be;
    nds_bport_share #(.BLOW(SAVE_LOW != 0)) x_share (.b_low(sv_low), .clk(clk_bus), .reset(rst_bus),
        .a_valid(c_valid[4]), .a_write(c_write[4]), .a_quad(c_quad[4]), .a_addr(c_addr[119:96]), .a_wdata(c_wdata[159:128]),
        .a_be(c_be[19:16]), .a_ready(c_ready[4]), .a_rvalid(r_valid[4]),
        .b_valid(c_valid[6]), .b_addr(c_addr[167:144]), .b_ready(c_ready[6]), .b_rvalid(r_valid[6]),
        .c_valid(sh_valid), .c_write(sh_write), .c_quad(sh_quad), .c_addr(sh_addr), .c_wdata(sh_wdata), .c_be(sh_be),
        .c_ready(sh_ready), .r_valid(sh_rvalid), .b_own(sh_own));
    nds_sdram_bport #(.SHARED(1), .RREG((SD_RLAT & 8) == 0)) bp_cache (.clk_bus(clk_bus), .clk_mem(clk_mem), .reset(rst_bus),
        .c_valid(sh_valid), .c_write(sh_write), .c_quad(sh_quad), .c_addr(sh_addr), .c_wdata(sh_wdata),
        .c_be(sh_be), .c_ready(sh_ready), .r_valid(sh_rvalid), .r_data(r_data4),
        .m_valid(p_valid[3]), .m_nx(p_nx3), .m_we(p_we[3]), .m_addr(p_addr[95:72]), .m_n(p_n[15:12]), .m_wdata(p_wdata[127:96]),
        .m_be(p_be[15:12]), .m_take(p_take[3]), .w_valid(wb_v[3]), .w_data(wb_d));
    assign r_data6 = r_data4;
    assign p_valid[5] = 1'b0, p_we[5] = 1'b0, p_addr[143:120] = 24'd0, p_n[23:20] = 4'd0, p_wdata[191:160] = 32'd0,
           p_be[23:20] = 4'd0;

    // client 2: the bridge-write FIFO
    wire mk_valid;
    wire [2:0] mk_err;
    wire d_valid;
    wire [23:0] d_addr;
    wire [31:0] d_wdata;
    nds_fifo_drain drain (.clk(clk_bus), .f_valid(f_valid), .f_data(f_rdata), .f_rd(f_rd),
        .mk_valid(mk_valid), .mk_err(mk_err), .m_valid(d_valid), .m_addr(d_addr), .m_wdata(d_wdata), .m_ready(c_ready[2]));
    assign c_valid[2] = d_valid, c_write[2] = 1'b1, c_quad[2] = 1'b0;
    assign c_addr[71:48] = d_addr, c_wdata[95:64] = d_wdata, c_be[11:8] = 4'hF;

    // client 4: the ROM cache; its client is the DS card (cr_*)
    wire cache_ready, cache_fail;
    wire cl_valid, cl_ready, cl_rvalid, cl_use;
    wire [31:0] cl_addr, cl_rdata;
    wire k_valid, k_write, k_quad;
    wire [23:0] k_addr;
    wire [31:0] k_wdata;
    wire [3:0] k_be;
    wire [31:0] st_lookups, st_cmds, st_blocks, st_wait;
    wire diag_k_wait, diag_k_cmd;           // NDSDiag: the ROM cache waits for an APF fetch; a fetch command (clk_bus)
    // the controls' per-frame work in SERV's firmware (nds_controls FW = 1, docs/space-ctl.md): its registers
    wire ctl_we1, ctl_take, ctl_sel, ctl_pend, ctl_pen;
    wire blow;                              // a Blow button is held (clk_bus, in phase with clk_sys, as pen)
    wire rtc_fw_we;                         // the DS clock's calendar is the firmware's too (nds_rtc_fw)
    wire [8:0] rtc_fw_r;
    wire [31:0] ctl_r0;
    wire k1_q;                              // (FW_BOOT) a card command waits for SERV's KEY1 answer; its bytes
    wire [2:0] k1_sel;
    wire [7:0] k1_byte;
    generate if (SHELL_CPU != 0) begin : g_scpu
    nds_cart_scpu #(.SLOTS(CACHE_SLOTS), .K1(FW_BOOT != 0), .PART(CART_PART), .QA((GL_CUT & 128) != 0), .OPTS({LINK_FIX[3], SS_FHOLD != 0})) cache (.clk(clk_bus), .reset(rst_bus), .fc_sel(bridge_addr[14:12]), .fc_slot(fc_slot74),
        .dr_v(d_valid && c_ready[2] && d_addr[23:22] != 2'd0), .dr_a(d_addr[9:0]),   // (the cache's words alone: CACHE_W on)
        .start(info_ok && rom_size_b != 0), .rom_size(rom_size_b),
        .ready(cache_ready), .fail(cache_fail),
        .c_valid(cl_valid), .c_addr(cl_addr), .c_ready(cl_ready), .c_open(card_open), .c_use(cl_use), .r_valid(cl_rvalid), .r_data(cl_rdata),
        .fc_send(fc_send), .fc_data(fc_data), .fc_busy(fc_busy), .mk_valid(mk_valid), .mk_err(mk_err),
        .m_valid(k_valid), .m_write(k_write), .m_quad(k_quad), .m_addr(k_addr), .m_wdata(k_wdata), .m_be(k_be),
        .m_ready(c_ready[4]), .m_rvalid(r_valid[4]), .m_rdata(r_data4),
        .stat_clear(1'b0), .tick_ms(tick_ms), .st_lookups(st_lookups), .st_cmds(st_cmds), .st_blocks(st_blocks),
        .st_wait(st_wait), .dg_wait(diag_k_wait), .dg_cmd(diag_k_cmd),
        .ctl_we1(ctl_we1), .ctl_take(ctl_take), .ctl_sel(ctl_sel), .ctl_pend(ctl_pend), .ctl_r0(ctl_sel ? ctl_r0 | {rtc_fw_r, 23'd0} : ctl_r0), .ctl_pen(ctl_pen), .rtc_we(rtc_fw_we),
        .k1_q(k1_q), .k1_sel(k1_sel), .k1_byte(k1_byte));
    end else begin : g_cache
    assign card_open = 1'b0, cl_use = 1'b0;
    assign fc_slot74 = 14'd0;
    assign ctl_we1 = 1'b0, ctl_take = 1'b0, ctl_sel = 1'b0, rtc_fw_we = 1'b0, k1_sel = 3'd0;
    nds_cart_cache #(.SLOTS(CACHE_SLOTS), .PREFETCH(CACHE_PREFETCH)) cache (.clk(clk_bus), .reset(rst_bus),
            .start(info_ok && rom_size_b != 0), .rom_size(rom_size_b),
            .ready(cache_ready), .fail(cache_fail), .init_capped(),
            .c_valid(cl_valid), .c_addr(cl_addr), .c_ready(cl_ready), .r_valid(cl_rvalid), .r_data(cl_rdata),
            .fc_send(fc_send), .fc_data(fc_data), .fc_busy(fc_busy), .mk_valid(mk_valid), .mk_err(mk_err),
            .m_valid(k_valid), .m_write(k_write), .m_quad(k_quad), .m_addr(k_addr), .m_wdata(k_wdata), .m_be(k_be),
            .m_ready(c_ready[4]), .m_rvalid(r_valid[4]), .m_rdata(r_data4),
            .stat_clear(1'b0), .tick_ms(tick_ms), .st_lookups(st_lookups), .st_fast(), .st_cmds(st_cmds), .st_blocks(st_blocks),
            .st_evict(), .st_wait(st_wait), .st_errors(), .st_spans(), .st_marks(), .dg_wait(diag_k_wait), .dg_cmd(diag_k_cmd));
    end endgenerate
    assign c_valid[4] = k_valid, c_write[4] = k_write, c_quad[4] = k_quad;
    assign c_addr[119:96] = k_addr, c_wdata[159:128] = k_wdata, c_be[19:16] = k_be;

    // ---------------- PSRAM: DS main RAM (die 0) ----------------
    // nds_psram (docs/psram-ds.md): the DS core's main-RAM port (clk_sys)
    // straight onto the two chips (clk_mem), PocketQuake's chip timing
    wire ps_clk_en;
    wire mr_req, mr_we, mr_ack, mr_rvalid, mr_n8, mr_n16, mr_w4, mr_wnext;
    wire [22:2] mr_addr;
    wire [3:0] mr_be;
    wire [31:0] mr_wdata, mr_rdata;
    // PSB: the probe has the port while it runs (psb_own: the DS waits for it, go_ds), and resets the controller to
    // recover (psb_rst; its INIT loads the card's BCR). Without PSB these are the DS's own signals.
    wire psb_own, psb_rst, ps_init, ps_done;
    wire pb_req, pb_we, pb_n8, pb_w4, pb_cfg, pb_sbw;
    wire [23:0] pb_addr;
    wire [31:0] pb_wdata;
    wire [7:0] ps_mclk;
    wire [1:0] ps_to;
    wire ps_ack, ps_rvalid, ps_wnext;
    wire pbo = PSB_ON != 0 && psb_own;
    wire psb_l_req, psb_l_we, psb_l_ack, psb_l_rvalid;   // (PSB) the probe's log on bus port 7
    wire [23:0] psb_l_addr;
    wire [31:0] psb_l_wdata, psb_l_rdata;
    reg [1:0] psb_rst_m = 2'b00;            // (PSB) psb_rst to clk_mem
    always @(posedge clk_mem) psb_rst_m <= {psb_rst_m[0], PSB_ON != 0 && psb_rst};
    assign mr_ack = ps_ack && !pbo, mr_rvalid = ps_rvalid && !pbo, mr_wnext = ps_wnext && !pbo;
    nds_psram #(.INIT_LFSR((GL_CUT & 4) != 0 ? 1 : 0), .FE_RD((RAM_MOVE & 32) != 0), .CLOCK_MHZ(100.541946), .CWF((A9_OPT >> 30) & 1), .B8(PSRAM_B8), .BW(PSB_ON != 0 || (GPU3D != 0 && (STORE_BW & 1) != 0)), .BW_EARLY(GPU3D != 0 && (STORE_BW & 5) == 5), .STREAM(PSRAM_STREAM), .PSB(PSB_ON), .SBW(PSB_ON == 0 && PSRAM_SBW != 0 && GPU3D != 0 && (STORE_BW & 1) != 0 ? 1 : 0), .SBW_LC(PSRAM_SBW_LC), .SBW_EARLY(PSRAM_SBWE), .B16(PSRAM_B16), .BWM((RAM_MOVE & 8192) != 0 ? 1 : 0)) psram (.clk_sys(clk_sys), .clk_mem(clk_mem),
        .reset_sys(rst_sys || (PSB_ON != 0 && psb_rst)), .reset_mem(rst_mem || (PSB_ON != 0 && psb_rst_m[1])),
        .initialized(ps_init),
        .s_req(pbo ? pb_req : mr_req), .s_we(pbo ? pb_we : mr_we), .s_addr(pbo ? pb_addr : {3'd0, mr_addr}),
        .s_wdata(pbo ? pb_wdata : mr_wdata), .s_be(pbo ? 4'hF : mr_be),
        .s_ack(ps_ack), .s_rvalid(ps_rvalid), .s_rdata(mr_rdata), .s_n8(pbo ? pb_n8 : mr_n8), .s_n16(!pbo && mr_n16), .s_w4(pbo ? pb_w4 : mr_w4), .s_wnext(ps_wnext),
        .s_cfg(pbo && pb_cfg), .s_sbw(pbo && pb_sbw), .s_done(ps_done), .s_mclk(ps_mclk), .s_to(ps_to),
        .chip_clk_en(ps_clk_en),
        .cram0_a(cram0_a), .cram1_a(cram1_a), .cram0_dq(cram0_dq), .cram1_dq(cram1_dq),
        .cram0_wait(cram0_wait), .cram1_wait(cram1_wait),
        .cram0_adv_n(cram0_adv_n), .cram1_adv_n(cram1_adv_n), .cram0_cre(cram0_cre), .cram1_cre(cram1_cre),
        .cram0_ce0_n(cram0_ce0_n), .cram0_ce1_n(cram0_ce1_n), .cram1_ce0_n(cram1_ce0_n), .cram1_ce1_n(cram1_ce1_n),
        .cram0_oe_n(cram0_oe_n), .cram1_oe_n(cram1_oe_n), .cram0_we_n(cram0_we_n), .cram1_we_n(cram1_we_n),
        .cram0_ub_n(cram0_ub_n), .cram0_lb_n(cram0_lb_n), .cram1_ub_n(cram1_ub_n), .cram1_lb_n(cram1_lb_n));
    // chip clock only while a burst read runs, LOW otherwise (Phase 1, openfpga-PlayStation)
    altddio_out #(.width(2), .intended_device_family("Cyclone V"), .lpm_type("altddio_out"), .power_up_high("OFF"),
        .extend_oe_disable("OFF"), .invert_output("OFF"), .oe_reg("UNREGISTERED")) cram_clock (
        .datain_h({2{ps_clk_en}}), .datain_l(2'b0), .outclock(clk_cram), .dataout({cram1_clk, cram0_clk}),
        .aclr(1'b0), .aset(1'b0), .oe(1'b1), .outclocken(1'b1), .sclr(1'b0), .sset(1'b0));

    // ---------------- controls (clk_bus) ----------------
    wire [1:0] layout_sel;
    wire pip_show;                          // Picture in Picture: the small screen shows, its place and transparency (nds_controls)
    wire [2:0] pip_pos;
    wire [2:0] pip_alpha;
    wire touch, cursor, pen;
    wire [7:0] cur_x, cur_y, pen_x, pen_y;
    wire [15:0] ds_keys;
    wire frame_pulse;
    reg frame_b = 0, pen_b = 0;
    // Core Settings (tools/ds/settings.py -> nds_settings.svh): bridge writes
    // to 0x500000xx on clk_74a, through two flops to clk_bus (they only change from the menu, a clock's mix of old
    // and new bits does nothing)
    `include "nds_settings.svh"
    reg [SET_BITS-1:0] set_a = SET_DEFAULT;
    // a setting's value (a small option number) from either end of the bridge
    // word: with bridge_endian_little the APF delivers it byte-swapped, in
    // bits 31:24 (#253: the settings never changed on hardware); the other
    // byte is zero either way
    function automatic [3:0] set_v(input integer w);
        set_v = (bridge_wr_data[3:0] | bridge_wr_data[27:24]) & ((4'd1 << w) - 4'd1);
    endfunction
    always @(posedge clk_74a)
        if (bridge_wr && bridge_addr[31:8] == 24'h500000)
            case (bridge_addr[7:2])
                SET_SELECT_LR_IDX:     set_a[SET_SELECT_LR_BIT +: SET_SELECT_LR_W] <= set_v(SET_SELECT_LR_W);
                SET_SELECT_ABXY_IDX:   set_a[SET_SELECT_ABXY_BIT +: SET_SELECT_ABXY_W] <= set_v(SET_SELECT_ABXY_W);
                SET_DPAD_CURSOR_IDX:   set_a[SET_DPAD_CURSOR_BIT +: SET_DPAD_CURSOR_W] <= set_v(SET_DPAD_CURSOR_W);
                SET_SCREEN_MODE_IDX:   set_a[SET_SCREEN_MODE_BIT +: SET_SCREEN_MODE_W] <= set_v(SET_SCREEN_MODE_W);
                SET_ASPECT_RATIO_IDX:  set_a[SET_ASPECT_RATIO_BIT +: SET_ASPECT_RATIO_W] <= set_v(SET_ASPECT_RATIO_W);
                SET_CLOSE_LID_IDX:     set_a[SET_CLOSE_LID_BIT +: SET_CLOSE_LID_W] <= set_v(SET_CLOSE_LID_W);
                SET_GBA_SLOT_IDX:      if (GBA_SLOT != 0) set_a[SET_GBA_SLOT_BIT +: SET_GBA_SLOT_W] <= set_v(SET_GBA_SLOT_W);
                SET_SETUP_POINTS_IDX:  set_a[SET_SETUP_POINTS_BIT +: SET_SETUP_POINTS_W] <= set_v(SET_SETUP_POINTS_W);
                SET_A_IN_TOUCH_MODE_IDX: set_a[SET_A_IN_TOUCH_MODE_BIT +: SET_A_IN_TOUCH_MODE_W] <= set_v(SET_A_IN_TOUCH_MODE_W);
                SET_B_IN_TOUCH_MODE_IDX: set_a[SET_B_IN_TOUCH_MODE_BIT +: SET_B_IN_TOUCH_MODE_W] <= set_v(SET_B_IN_TOUCH_MODE_W);
                SET_X_IN_TOUCH_MODE_IDX: set_a[SET_X_IN_TOUCH_MODE_BIT +: SET_X_IN_TOUCH_MODE_W] <= set_v(SET_X_IN_TOUCH_MODE_W);
                SET_Y_IN_TOUCH_MODE_IDX: set_a[SET_Y_IN_TOUCH_MODE_BIT +: SET_Y_IN_TOUCH_MODE_W] <= set_v(SET_Y_IN_TOUCH_MODE_W);
                SET_SKIP_FIRMWARE_IDX: set_a[SET_SKIP_FIRMWARE_BIT +: SET_SKIP_FIRMWARE_W] <= set_v(SET_SKIP_FIRMWARE_W);
                SET_ENABLE_CHEATS_IDX: if (CHEATS != 0) set_a[SET_ENABLE_CHEATS_BIT +: SET_ENABLE_CHEATS_W] <= set_v(SET_ENABLE_CHEATS_W);
                SET_FAST_FORWARD_IDX:  if (FASTFWD != 0) set_a[SET_FAST_FORWARD_BIT +: SET_FAST_FORWARD_W] <= set_v(SET_FAST_FORWARD_W);
                default: ;
            endcase
    wire [SET_BITS-1:0] set_b;
    // GBA_SLOT: a .gba in the slot (Core Setting GBA Slot: GBA ROM File, and one loaded). clk_bus, read on clk_sys (as lid)
    // GBA_CART: Cartridge (2), the slot filled once nds_gba_cart found a GBA cartridge (ms after the setting)
    // (the setting may change in the middle of an access: the cartridge unit then stopped without an answer and the DS stood still
    // for good. It is taken once nds_gbaslot has none; clk_sys)
    wire gba_quiet;
    reg  gba_ext = 1'b0;
    always @(posedge clk_sys) if (gba_quiet) gba_ext <= GBA_SLOT != 0 && GBA_CART != 0 && set_b[SET_GBA_SLOT_BIT +: SET_GBA_SLOT_W] == 2'd2;
    wire gc_ok;
    wire gba_on = GBA_SLOT != 0 && (gba_loaded_b && set_b[SET_GBA_SLOT_BIT +: SET_GBA_SLOT_W] == 2'd1 || gba_ext && gc_ok);
    // Screen Mode (2026-12-15): one list for what Screen Rotation, Screen Gap and Picture in Picture were.
    // The options are mutually exclusive, which is what the RTL wanted anyway: the gap and the rotation belong
    // to the stacked layout, PiP to a single one, and Fill keeps the normal layouts (nds_video dbl_g)
    wire [2:0] screen_mode = set_b[SET_SCREEN_MODE_BIT +: SET_SCREEN_MODE_W];
    wire [1:0] screen_rotation = screen_mode == 3'd4 ? 2'd2 : screen_mode == 3'd5 ? 2'd1 : 2'd0;   // Rotate CW the old Right, CCW the old Left
    wire screen_gap = screen_mode == 3'd1;
    wire focus_on = screen_mode == 3'd6;                  // S21: Focused Screen, the large screen swapped by SELECT + L/R (nds_controls)
    wire focus_bot;
    wire [1:0] big21 = {focus_bot, focus_on};
    wire foc_one = focus_on && !pip_show;                  // SELECT + L + R hid the other screen: the large one alone, on PiP's canvas
    // Screen Mode beats Fill Single Screen (the maintainer 2026-12-15): a PiP option is PiP whatever Fill says, and Fill
    // is then ignored for the frame (nds_video's fill only serves the normal single-screen layouts, slot 6)
    wire pip_on = screen_mode == 3'd2 || screen_mode == 3'd3;   // Picture in Picture (3: a saved PiP: Top Screen, one option since 2026-12-21)
    wire tp_setup, tp_card;                                        // Touch: Mark Points runs; its picture (help card, marks) is drawn (nds_controls)
    wire [2:0] cur_col;                                    // the cursor's colour (nds_video)
    // SET_RAW (GL_CUT 16): the four buttons' touch settings, the D-pad cursor's and Mark Points' straight from set_a. They only mask
    // or steer a button that is held, and the firmware's settings word; they change from the Pocket's menu alone, which has the buttons
    localparam bit SET_RAW = (GL_CUT & 16) != 0;
    localparam [SET_BITS-1:0] SET_NOSYNC = !SET_RAW ? '0 : (SET_BITS'(15) << SET_A_IN_TOUCH_MODE_BIT) | (SET_BITS'(15) << SET_B_IN_TOUCH_MODE_BIT) |
        (SET_BITS'(15) << SET_X_IN_TOUCH_MODE_BIT) | (SET_BITS'(15) << SET_Y_IN_TOUCH_MODE_BIT) |
        (SET_BITS'((1 << SET_DPAD_CURSOR_W) - 1) << SET_DPAD_CURSOR_BIT) | (SET_BITS'(1) << SET_SETUP_POINTS_BIT);
    genvar gset;
    generate for (gset = 0; gset < SET_BITS; gset = gset + 1) begin : g_set
        if (SET_NOSYNC[gset]) begin : g_raw
`ifdef SET_RAW_MUT
            assign set_b[gset] = !set_a[gset];                  // (mutant: the option turned round)
`else
            assign set_b[gset] = set_a[gset];
`endif
        end else begin : g_sync
            nds_sync #(.W(1)) set_sync (.clk(clk_bus), .d(set_a[gset]), .q(set_b[gset]));
        end
    end endgenerate
    // PWR_RESTART's steps (above, at the resets)
    always @(posedge clk_sys) begin
        if (PWR_RESTART != 0 && pwr_off_sys) rs_pend <= 1'b1;
        else if (rs_on) rs_pend <= 1'b0;
`ifndef RS_RTC_MUT                          // (mutant: the clock set back to the launch)
        if (rs_on) rs_warm <= 1'b1;
`endif
        if (!rs_on) rs_on <= PWR_RESTART != 0 && rs_pend && frame_pulse && !ss_busy_sys;    // (a save state under way ends first)
`ifdef RS_OPEN_MUT
        else if (rs_n == 10'(RS_HOLD - 1)) rs_on <= 1'b0;                    // (mutant: an open card read not waited for)
        rs_n <= !rs_on ? 10'd0 : rs_n + 1'b1;
`else
        else if (rs_n == 10'(RS_HOLD - 1) && !card_open) rs_on <= 1'b0;
        rs_n <= !rs_on || card_open ? 10'd0 : rs_n + 1'b1;
`endif
    end
    // Fast Forward: the request (none while Mark Points runs), then nds_ff's side (clk_sys): it runs or is about to, the output's
    // raster, and the frames' store in nds_video
    wire ctl_ff, ff_want, ff_on, ff_first, ff_store, ff_flip, ff_fresh, ff_take, ff_vbusy, ff_slow, o_ls;
    wire [7:0] ff_spd;
    wire [8:0] o_vc;
    nds_controls #(.FW(SHELL_CPU != 0)) controls (.ff_sel(FASTFWD != 0 ? set_b[SET_FAST_FORWARD_BIT +: SET_FAST_FORWARD_W] : 2'd0), .ff(ctl_ff),
        .clk(clk_bus), .reset(rst_bus), .apf_keys(cont1_key[15:0]), .apf_type(cont1_key[31:28]),
        .apf_joy(cont1_joy), .frame(frame_b),
        .combo_sel({set_b[SET_SELECT_ABXY_BIT], set_b[SET_SELECT_LR_BIT +: 2] != 2'd0}), .setup_t(set_b[SET_SETUP_POINTS_BIT]), .setup(tp_setup), .card(tp_card), .cur_col(cur_col),
               .gest({set_b[SET_Y_IN_TOUCH_MODE_BIT +: 4], set_b[SET_X_IN_TOUCH_MODE_BIT +: 4],
               set_b[SET_B_IN_TOUCH_MODE_BIT +: 4], set_b[SET_A_IN_TOUCH_MODE_BIT +: 4]}),
        .dpad(set_b[SET_DPAD_CURSOR_BIT +: SET_DPAD_CURSOR_W]), .rotation(screen_rotation), .layout_set(2'd0), .set_new(1'b0),
        .layout(layout_sel), .pip_on(pip_on), .focus_on(focus_on), .focus_bot(focus_bot), .pip_show(pip_show), .pip_pos(pip_pos), .pip_alpha(pip_alpha), .touch(touch), .cursor(cursor), .pen(pen), .cur_x(cur_x), .cur_y(cur_y), .pen_x(pen_x), .pen_y(pen_y), .ds_keys(ds_keys),
        .pen_take(pen_b), .io_we1(ctl_we1), .io_take(ctl_take), .io_sel(ctl_sel), .io_wd(k_wdata), .io_pend(ctl_pend),
        .io_r0(ctl_r0), .io_pen(ctl_pen), .blow(blow));
    // Aspect Ratio: 0 Original, 1 Stretch Screen, 2 (FILL3D) Fill Screen: stretched as well, and the 3D engine draws 6/5 of the height.
    // Docked: the notice (sent as the Pocket goes in or out), or a docked controller's type (2 up; the Pocket's own buttons are 1), for a
    // core started in the Dock
    wire fill3d;
    wire cv230;                                            // FILL3D 2: the canvas's 230 lines are chosen
    wire fill3d_s;                                         // FILL_STR: the 3D engine keeps the DS's 192 lines, for the stretched picture
    generate if (FILL3D == 2) begin : g_fill230
        reg fill_q = 0, fills_q = 0;
        // Fill + Stretch (3): NDSPlay110's picture beside this one: 192 lines, stretched by scaler mode 6. That mode is 16:9 in the Dock and has no
        // room for a small screen: Fill + Center there, and where a small screen can come back
        wire str;
        if (FILL_STR != 0) begin : g_str
            reg dock74 = 0;
            wire dock_b;
            always @(posedge clk_74a) dock74 <= dock_note74 || cont1_key[31:29] != 3'd0;
            nds_sync #(.W(1)) dock_sync (.clk(clk_bus), .d(dock74), .q(dock_b));
            assign str = set_b[SET_ASPECT_RATIO_BIT] && !dock_b && !pip_on && !focus_on;
        end else begin : g_nstr
            assign str = 1'b0;
        end
        // (2026-12-31) also Picture in Picture, with FILL_PIP while its small screen shows too (nds_video mid), and Focused Screen while
        // SELECT + L + R hides the other screen: nds_video then gets what the single layout with Fill Screen gives it, the same canvas and scaler slot
`ifdef FILL_HID_MUT
        wire one_up = pip_on || focus_on || layout_sel != 2'd0;                 // (mutant: with the other screen shown too)
`else
        wire one_up = FILL_PIP != 0 && pip_on || (pip_on || focus_on ? !pip_show : layout_sel != 2'd0);
`endif
        wire f_on = set_b[SET_ASPECT_RATIO_BIT + 1] && one_up && screen_rotation == 2'd0 && !tp_setup;
        assign cv230 = f_on && !str;
        always @(posedge clk_sys) begin
            fill_q <= f_on && (str || !ff_on);                                  // (Fast Forward: the canvas shows the DS's lines alone)
            fills_q <= str;
        end
        assign fill3d = fill_q;
        assign fill3d_s = fills_q;
    end else if (FILL3D != 0) begin : g_fill3d
        assign cv230 = 1'b0;
        assign fill3d_s = 1'b0;
        reg dock74 = 0, fill_q = 0;
        wire dock_b;
        always @(posedge clk_74a) dock74 <= dock_note74 || cont1_key[31:29] != 3'd0;
        nds_sync #(.W(1)) dock_sync (.clk(clk_bus), .d(dock74), .q(dock_b));
        always @(posedge clk_sys) fill_q <= set_b[SET_ASPECT_RATIO_BIT + 1] && !dock_b && layout_sel != 2'd0 && screen_rotation == 2'd0 && !pip_on && !focus_on && !tp_setup;
        assign fill3d = fill_q;
    end else begin : g_nofill3d
        assign cv230 = 1'b0;
        assign fill3d = 1'b0;
        assign fill3d_s = 1'b0;
    end endgenerate
    // APF order -> DS order (A B Sel Start Right Left Up Down R L X Y)
    wire [11:0] keys = {ds_keys[7], ds_keys[6], ds_keys[8], ds_keys[9], ds_keys[1], ds_keys[0],
                        ds_keys[2], ds_keys[3], ds_keys[15], ds_keys[14], ds_keys[5], ds_keys[4]};
    // the frame pulse for the controls, as one clk_bus pulse
    // (a toggle: a clk_sys flag cleared on `take` was cleared before clk_bus
    // saw it whenever the pulse fell just before a bus edge, and the DS
    // frame's length in clk_sys cycles keeps that phase, so the cursor never
    // moved on hardware)
    // frame_b: DS line 0; pen_b: line 40, where the pen changes: after the firmware's write for the frame and between the
    // touch reads of Nintendo's library (lines 0, 66, 131, 197; nds_controls pen_take)
    reg frame_t = 0, frame_tq = 0, pen_t = 0, pen_tq = 0;
    always @(posedge clk_sys) if (frame_pulse) frame_t <= !frame_t;
    always @(posedge clk_bus) begin
        frame_tq <= frame_t; frame_b <= frame_t != frame_tq;
        pen_tq <= pen_t; pen_b <= pen_t != pen_tq;
    end

    // ---------------- the DS (clk_sys) ----------------
    reg go = 0;
    always @(posedge clk_bus) go <= !rst_bus && cache_ready;
    wire go_ds = PSB_ON != 0 ? go && !psb_own : go;   // (PSB: the DS starts once the probe has stopped)
    wire vm_req, vm_we, vm_blk, vm_ack, vm_rvalid;
    wire [20:2] vm_addr;
    wire [3:0] vm_be;
    wire [31:0] vm_wdata, vm_rdata;
    wire sr_req, sr_ack;
    wire [1:0] sr_sel;
    wire sr_we;
    wire [7:0] sr_wd;
    wire [3:0] sr_be;
    wire [19:2] sr_addr;
    wire [31:0] sr_rdata;
    wire cr_req, cr_ack, cr_rvalid;
    wire [31:4] cr_addr;
    wire [31:0] cr_rdata;
    wire gbx_req, gbx_we, gbx_ack;
    wire [25:0] gbx_addr;
    wire [15:0] gbx_wd;
    wire [1:0] gbx_phs;
    wire gc_phi;
    wire px_valid, px_eng, line_start, running;
    wire [7:0] px_line, px_x;
    wire [17:0] px_rgb;
    wire [8:0] vcount;
    always @(posedge clk_sys) if (line_start && vcount == 9'd40) pen_t <= !pen_t;
    wire [15:0] powcnt1;
    wire        disp_swap;              // nds_top: the screens' POWCNT1 bit 15 (a late 3D frame's own, G3D_SWROUTE)
    wire        px_swap, px_full;       // GL_CUT2 64 (nds_disp LQ): the bit of the line whose pixels come; two lines wait to be copied
    wire dbg_retire, dbg_tid;
    wire stat_late;                         // the DS display missed a line (pulse)
    wire [31:0] dbg_pc;
    wire aud_pre;
    wire [15:0] aud_l, aud_r;
    wire [31:0] snd_late;
    wire [15:0] snd_wait_max;
    wire        fr_req, fr_pre, fr_we, fr_done, fr_last, fr_burst;
    wire [17:2] fr_addr;
    wire [3:0]  fr_be;
    wire [31:0] fr_wdata, fr_rdata;
    // the 3D line ring's SDRAM ports (RING): nds_top's (ds_rg_*), or RING_GEN's
    wire        rg_wreq, rg_rreq, rg_rack, rg_rvalid;
    wire [23:0] rg_waddr, rg_raddr;
    wire [31:0] rg_wdata, rg_rdata;
    wire        bw_full, bw_empty;
`ifndef ALTERA_RESERVED_QIS
    initial if (G3D_RFENCE != 0 && XA != 8) $error("core_top_ds: G3D_RFENCE needs XA 8 (9-bit FIFO counts)");
`endif
    wire        cw_cap;                          // cw_valid is a captured pair
    wire        cw_valid, cw_ack;                // nds_vram's capture word pairs for the write FIFO
    wire [23:0] cw_addr;
    wire [31:0] cw_data;
    wire [1:0]  cw_he;
    wire [XA:0] bw_fill_x, bw_pcnt_x;
    // the write-chain FIFO (bottom screen + ring): full, all written words popped
    // (VR_PDRAIN takes the counts mod 512: XA 8, whose count is that wide; a smaller XA would need the counts' own modulus)
    wire [8:0]  bw_fill = 9'(bw_fill_x), bw_pcnt = 9'(bw_pcnt_x);
    always @(posedge clk_sys) begin
        wf_hot   <= WF_HOT != 0 && !rst_sys && (bw_fill >= 9'(WF_HOT) || (wf_hot && bw_fill > 9'(WF_HOT / 2)));
        vw_or_wf <= WF_HOT != 0 && (vw_hot || wf_hot);
    end
`ifndef ALTERA_RESERVED_QIS
    initial if (WF_HOT != 0 && (XA != 8 || VW_HOT == 0 || WF_HOT > 255)) $error("core_top_ds: WF_HOT needs XA 8 and VW_HOT, at most 255");
`endif
    wire        ds_rg_wreq, ds_rg_rreq, ds_rg_wlast;
    wire [23:0] ds_rg_waddr, ds_rg_raddr;
    wire [31:0] ds_rg_wdata;
    // NDSDiag taps from the DS (docs/diag.md); unconnected below without DIAG, so pruned
    wire [4:0]  diag_d_ev;
    wire [15:0] diag_d_bgmax;
    wire        diag_v_start, diag_v_stop, diag_l2d_v;
    wire [8:0]  diag_l2d_line;
    wire [7:0]  diag_g_ev;
    wire [31:0] diag_g_val;
    wire [15:0] diag_g_used;
    wire [9:0]  diag_c_ev;
    wire [10:0] diag_r_ev;
    wire [31:0] diag_r_val;
    wire        diag_t_start, diag_t_stop, diag_l3d_v;
    wire [8:0]  diag_l3d_line;
    nds_top #(.VCM_DS(VCM_DS), .SLEEP_DS(SLEEP_DS), .NO_MIR(NO_MIR), .GX_MRS(GX_MRS), .GX_BOXT(GX_BOXT), .GX_F230(FILL3D == 2 ? 1 + 2 * (FILL_RD != 0) + 4 * (FILL_STR != 0) : 0), .GX_FILL(FILL3D != 0), .SLOT_DEV(SLOT_DEV), .DMA_DS(DMA_DS), .BLOW(BLOW), .FASTFWD(FASTFWD), .G2D_THASH(G2D_THASH), .G2D_OHASH(G2D_OHASH), .G3D_TCP2(G3D_TCP2), .G3D_TCPF(G3D_TCPF), .G3D_TCHX(G3D_TCHX), .BLK_ST(BLK_ST), .DMA_WG(DMA_WG), .A9_WG(A9_WG), .VR_RUP(VR_RUP), .G2D_HBE(G2D_HBE), .SS_FRO(SS_FRO), .GX_SRCH1(GX_SRCH1), .MEM_CUT(MEM_CUT), .G3D_RAHD(G3D_RAHD), .G3D_RFGI(G3D_RFGI), .DMA_RDL(DMA_RDL), .CPU_TM(CPU_TM), .GX_M32(GX_M32), .GX_CUL1(GX_CUL1), .GX_CLU1(GX_CLU1), .GX_LVO(GX_LVO), .GX_TXW(GX_TXW), .GX_TX1(GX_TX1), .GX_STG(GX_STG), .GX_CUF(GX_CUF), .GX_CM2(GX_CM2), .GX_OCM(GX_OCM), .GX_PSW(GX_PSW), .GX_PTM(GX_PTM), .GX_CM3(GX_CM3), .GX_MTF(GX_MTF), .GX_NALU(GX_NALU), .GX_DSA(GX_DSA), .TSP_2D(TSP_2D), .G3D_TSP(G3D_TSP), .G3D_RULES(G3D_RULES), .SND_TM(SND_TM), .FAB_TM(FAB_TM), .GL_CUT2(GL_CUT2), .GL_CUT(GL_CUT), .A9_CUT(A9_CUT), .A7_CUT(A7_CUT), .G2D_HBA(G2D_HBA), .G2D_L3X(G2D_L3X), .SS_IF(SS_IF), .G3D_FLINK(G3D_FLINK), .G3D_NP5(G3D_NP5), .G3D_TSR(G3D_TSR), .GX_PFM(GX_PFM), .CHEATS(CHEATS), .SS_DEFER(LINK_FIX >> 11 & 1), .SS_BOOT(LINK_FIX >> 12 & 1), .SND_HOLD_DS(SND_HOLD_DS), .SND_PAN_W0(SND_PAN_W0), .SND_SHORT_DS(SND_SHORT_DS), .SND_LAST_DS(SND_LAST_DS), .IPC_DS(IPC_DS), .A9_RDP(A9_RDP), .GX_SKID2(GX_SKID2), .G3D_TCNF(G3D_TCNF), .G3D_TCWF(G3D_TCWF), .G3D_TCHB(G3D_TCHB), .G3D_TCNRU(G3D_TCNRU), .G3D_TCSK(G3D_TCSK), .G3D_RFENCE(G3D_RFENCE), .VR_BF(VR_BF), .G3D_EQT(G3D_EQT), .G3D_EQP(G3D_EQP), .G3D_EQW(G3D_EQW), .G3D_EQWP(G3D_EQWP), .G3D_TCP(G3D_TCP), .GX_EFLOOR(GX_EFLOOR), .GX_NOGAP(GX_NOGAP), .MR_FG(MR_FG), .MR_B16(PSRAM_B16), .RTC_FW(SHELL_CPU != 0), .KEY1(FW_BOOT != 0 && SHELL_CPU != 0), .PWR(PWR_RESTART != 0), .FWR(FW_WR != 0), .G3D_BW(STORE_BW & 3), .A7_ITD(A7_ITD), .A7_DW(A7_DW), .A7_SB(A7_SB), .A7_CL(A7_CL), .A7_QR(A7_QR), .A7_HS(CPU_FAST == 0 ? A7_HS : 0), .A7_ER(CPU_FAST == 0 ? A7_ER : 0), .A7_XB(CPU_FAST == 0 ? A7_XB : 0), .A9_ITCLK(A9_ITCLK), .BOOTROM("bootrom.mif"), .RAM_MOVE(RAM_MOVE), .G3D_RING3(G3D_RING3), .A9_SOLO(A9_SOLO), .SOUND(SOUND), .SND_CAPTURE(SND_CAPTURE), .SND_CAP_DS(SND_CAP_DS), .GPU3D(GPU3D), .G3D_AA(G3D_AA), .G3D_TOON(G3D_TOON), .G3D_FOG(G3D_FOG), .G3D_ATEST(G3D_ATEST), .G3D_EDGE(G3D_EDGE), .G3D_SHADOW(G3D_SHADOW), .G3D_REAR(G3D_REAR), .G3D_LOWER(G3D_LOWER), .G3D_TCV2W(G3D_TCV2W), .G3D_SPO(G3D_SPO), .G3D_TXD(G3D_TXD), .G3D_PXD(G3D_PXD), .G3D_FPSKIP(G3D_FPSKIP), .G3D_TRU(G3D_TRU), .G3D_FPCLR(G3D_FPCLR), .G3D_YLIM2(G3D_YLIM2), .G3D_LLR(G3D_LLR), .G3D_RPRI(G3D_RPRI), .G3D_WYLD(G3D_WYLD), .G3D_TL(G3D_TL), .G3D_PL(G3D_PL), .G3D_TCV2(G3D_TCV2), .G3D_NXB(G3D_NXB), .G3D_VREG(G3D_VREG), .G3D_DSHARE(G3D_DSHARE), .G3D_LB2(G3D_LB2), .G3D_LB1(G3D_LB1), .G3D_LOV(G3D_LOV), .G3D_EDIV4(G3D_EDIV4), .G3D_EDGE2(G3D_EDGE2), .G3D_EP2(G3D_EP2), .G3D_FDB(G3D_FDB), .G3D_PUMP(G3D_PUMP), .G3D_SWHOLD(G3D_SWHOLD), .G3D_SWPC(G3D_SWPC), .G3D_LMARK(G3D_LMARK), .G3D_SWL(G3D_SWL), .G3D_SWROUTE(G3D_SWROUTE), .G3D_LEAD(G3D_LEAD), .G3D_SL(G3D_SL), .G3D_CL(G3D_CL), .CAP_CHAIN(CAP_CHAIN), .VR_POST(VR_POST), .VR_RDB(VR_RDB), .VR_PASS(VR_PASS), .VR_WB(VR_WB), .VR_WBQ(VR_WBQ), .VR_HITB(VR_HITB), .VR_HPAIR(VR_HPAIR), .VR_CWF(VR_CWF), .VR_YIELD(VR_YIELD), .G3D_RING(RING), .A9_EVB(A9_EVB), .A9_EARLYD(A9_EARLYD), .BOOT_SRAM(BOOT_SRAM), .A9_OPT(A9_OPT), .A9_XD(A9_XD), .A9_XI(A9_XI), .A9_DWAYS(A9_DWAYS), .A9_IWAYS(A9_IWAYS), .A7_IO(A7_IO), .DMA_UNIT(DMA_UNIT), .DMA_FILL1(DMA_FILL1), .DMA_UALL(DMA_UALL), .DMA_PAIR(DMA_PAIR), .DMA_PCR(DMA_PCR), .VR_PFR(VR_PFR), .VR_EP(VR_EP), .SS_Q(SS_Q), .VR_PDRAIN(XA == 8 ? VR_PDRAIN : 0), .VR_RFIX(VR_RFIX), .DMA_RA(DMA_RA), .DMA_B8(DMA_B8), .DMA_PACE(DMA_PACE), .DMA_RAW(DMA_RAW), .DMA_VRP(DMA_VRP), .DMA_PACE_GX(DMA_PACE_GX), .DMA_PW(DMA_PW), .DMA_PMM(DMA_PMM), .A7_FIRST(A7_FIRST), .DMA_IOF(DMA_IOF), .GX_REL(GX_REL), .G2D_HBD(G2D_HBD), .DMA_GX(DMA_GX), .GX_BEGF(GX_BEGF), .GX_FBS(GX_FBS), .GX_LPIPE(GX_LPIPE), .GX_LSTATE(GX_LSTATE), .GX_MXF(GX_MXF), .GX_BEGS(GX_BEGS), .GX_VMM(GX_VMM), .GX_CLU(GX_CLU), .GX_DSCNT(GX_DSCNT), .GX_DSCOST(GX_DSCOST), .GX_CULU(GX_CULU), .GX_TGN(GX_TGN), .GX_TG3(GX_TG3), .GX_LFU(GX_LFU), .GX_MXH(GX_MXH), .GX_MPC(GX_MPC), .GX_BSYE(GX_BSYE), .GX_FWT(GX_FWT), .GX_RFA2(GX_RFA2), .GX_LFP(GX_LFP), .GX_C0R(GX_C0R), .GX_HC0R(GX_HC0R), .GX_VPE(GX_VPE), .GX_LTM(GX_LTM), .GX_CWN(GX_CWN), .GX_CWR(GX_CWR), .GX_PWS(GX_PWS), .GX_APA(GX_APA), .GX_EPV(GX_EPV), .GX_GATH16(GX_GATH16), .GX_FFVTX(GX_FFVTX), .GX_TC1(GX_TC1), .GX_EAW(GX_EAW), .GX_PAR(GX_PAR), .GX_FUSD(GX_FUSD), .GX_FUZS(GX_FUZS), .GX_FUBG(GX_FUBG), .GX_MS(GX_MS), .GX_SPLIT(GX_SPLIT), .GX_ENGM10K(GX_ENGM10K), .GX_RF_PUMP(GX_RF_PUMP), .GX_RF_W2(GX_RF_W2), .G3D_VYSM10K(G3D_VYSM10K), .GX_SPAW(GX_SPAW), .GX_SPILL(GX_SPILL), .GX_SPLEAN(GX_SPLEAN), .ARM7_CACHE(ARM7_CACHE), .A7_IL(A7_IL), .A7_DL(A7_DL), .CPU_FAST(CPU_FAST), .WIFI(WIFI), .SYS_PUMP(SYS_PUMP), .G2D_MOSAIC(G2D_MOSAIC), .G2D_CAPTURE(G2D_CAPTURE), .OAM_SHARE(OAM_SHARE), .G2D_TEX_IDXW(G2D_TEX_IDXW), .G2D_EHASH(G2D_EHASH), .G2D_HURRY(DL_PRI != 0 ? G2D_HURRY : 0), .G2D_CBD(G2D_CBD), .G2D_ER(G2D_ER), .G3D_RH_AT(DL_PRI != 0 && RING != 0 ? G3D_RH_AT : 0), .VR_PF(VR_PF), .VR_PFS(VR_PFS), .RB_M10K(RB_M10K), .VR_PH(VR_PH), .PO_WD(PO_WD), .G3D_DROP(G3D_DROP), .G3D_WQAW(G3D_WQAW), .G3D_URG(G3D_URG), .CAP_DB(CAP_DB), .G2D_OTEX_IDXW(G2D_OTEX_IDXW), .G2D_OPFT(G2D_OPFT), .G2D_CFL(G2D_CFL), .G2D_TXF(G2D_TXF), .A7_TPUMP(A7_TPUMP), .A7_IW(A7_IW), .A9_RF(A9_RF), .G3D_EDEPTH(G3D_EDEPTH), .G2D_WSPLIT(G2D_WSPLIT), .G2D_VRL(G2D_VRL), .GBA_SLOT(GBA_SLOT), .GBA_CART(GBA_CART)) ds (.hurry2d(ds_hurry2d), .rg_hurry(ds_rg_hurry), .clk(clk_sys), .clk_cpu(clk_cpu), .clk_2x(clk_2x), .clk_sys_e(clk_sys_e), .rst(rst_ds), .rst_3d(rst_3d_s), .go(go),
        .cw_valid(cw_valid), .cw_cap(cw_cap), .cw_addr(cw_addr), .cw_data(cw_data), .cw_he(cw_he), .cw_ack(cw_ack), .rg_wlast(ds_rg_wlast), .rg_wreq(ds_rg_wreq), .rg_waddr(ds_rg_waddr), .rg_wdata(ds_rg_wdata), .rg_wack(rg_wack),
        .fill3d(fill3d), .fill3d_s(fill3d_s), .gba_on(gba_on), .gba_ext(gba_ext), .gba_quiet(gba_quiet), .gbx_req(gbx_req), .gbx_we(gbx_we), .gbx_addr(gbx_addr), .gbx_wd(gbx_wd), .gbx_phs(gbx_phs), .gbx_ack(gbx_ack), .rg_rreq(ds_rg_rreq), .rg_raddr(ds_rg_raddr), .rg_rack(rg_rack), .rg_rvalid(rg_rvalid), .rg_rdata(rg_rdata), .rg_wdrained(bw_empty), .rg_wfill(9'(bw_fill_x)), .rg_wpcnt(9'(bw_pcnt_x)), .rom_size(rom_size_b), .fw_half(fw_half_b), .mem_dirty(MEM_DIRTY != 0),
        .wx_req(), .wx_we(), .wx_be(), .wx_addr(), .wx_wdata(), .wx_ack(1'b0), .wx_rdata(32'd0), .wx_irq(1'b0), .wx_power(), .wx_rtl_ack(), .wx_rtl_rdata(), .wx_rtl_irq(),
        .save_info(save_info), .sv_loaded(save_loaded), .save_type(save_type_sys), .sv_wr(sv_wr_sys), .gba_dirty(gba_dirty_sys),
        .aud_valid(), .aud_pre(aud_pre), .aud_l(aud_l), .aud_r(aud_r), .snd_late(snd_late), .snd_wait_max(snd_wait_max),
        .clk_74a(clk_74a), .ss_start(ss_start), .ss_load(ss_load), .ss_rn(reset_n), .ss_other(host_other), .ss_tsv(tgt_sv), .ss_tack(tgt_ack), .ss_rfly(rd_fly74), .ss_fls(sv_start), .ss_prq(rq), .ss_gone(ss_gone), .ss_svw(ss_svw), .ss_blk(ss_blk), .ss_rerun(sv_rerun), .sst_ack(sst_ack), .sst_busy(sst_busy), .sst_ok(sst_ok), .sst_err(sst_err),
        .ss_run(ss_run), .ss_prog(ss_prog), .ss_took(ss_took), .ss_pages(ss_pages), .ss_page(ss_page), .lid(set_b[SET_CLOSE_LID_BIT]), .keys(keys), .blow(blow), .pen(pen), .pen_x(pen_x), .pen_y(pen_y),
        .rtc_fw_we(rtc_fw_we), .rtc_fw_d(k_wdata[15:0]), .rtc_fw_r(rtc_fw_r),
        // fw_boot: a 128 KiB firmware (a DSi/3DS DS-mode dump) has the user settings but no start-up code, so the game starts
        // directly whatever Skip Firmware says, as melonDS (SPI_Firmware IsBootable, NDS NeedsDirectBoot)
        .k1_dh(k_wdata[31:16]), .k1_q(k1_q), .k1_sel(k1_sel), .k1_byte(k1_byte), .chen(set_b[SET_ENABLE_CHEATS_BIT]), .fw_boot(FW_BOOT != 0 && SHELL_CPU != 0 && !set_b[SET_SKIP_FIRMWARE_BIT] && !fw_half_b), .fs_miss(fs_miss_b), .rtc_valid(rtc_ok && !rs_warm), .rtc_date(rtc_sys[63:32]), .rtc_time(rtc_sys[31:0]),
        .mr_req(mr_req), .mr_we(mr_we), .mr_addr(mr_addr), .mr_be(mr_be), .mr_wdata(mr_wdata),
        .mr_ack(mr_ack), .mr_rvalid(mr_rvalid), .mr_rdata(mr_rdata), .mr_n8(mr_n8), .mr_n16(mr_n16), .mr_w4(mr_w4), .mr_wnext(mr_wnext),
        .vm_req(vm_req), .vm_half(vm_half), .vm_we(vm_we), .vm_blk(vm_blk), .vm_tex(vm_tex), .vm_addr(vm_addr), .vm_be(vm_be), .vm_wdata(vm_wdata),
        .vm_ack(vm_ack), .vm_rvalid(vm_rvalid), .vm_rdata(vm_rdata),
        .fr_req(fr_req), .fr_pre(fr_pre), .fr_we(fr_we), .fr_addr(fr_addr), .fr_be(fr_be), .fr_wdata(fr_wdata),
        .fr_done(fr_done), .fr_last(fr_last), .fr_burst(fr_burst), .fr_rdata(fr_rdata),
        .sr_req(sr_req), .sr_sel(sr_sel), .sr_addr(sr_addr), .sr_ack(sr_ack), .sr_rdata(sr_rdata), .sr_we(sr_we), .sr_wd(sr_wd), .sr_be(sr_be),
        .cr_req(cr_req), .cr_addr(cr_addr), .cr_ack(cr_ack), .cr_rvalid(cr_rvalid), .cr_rdata(cr_rdata),
        .px_valid(px_valid), .px_eng(px_eng), .px_line(px_line), .px_x(px_x), .px_rgb(px_rgb), .px_swap(px_swap), .px_full(px_full),
        .ff_req(ctl_ff && !tp_setup), .ff_take(ff_take), .ff_slow(ff_slow), .ff_vbusy(ff_vbusy), .ff_spd(ff_spd), .o_ls(o_ls), .o_vc(o_vc), .ff_want(ff_want), .ff_on(ff_on), .ff_first(ff_first), .ff_store(ff_store), .ff_flip(ff_flip), .ff_fresh(ff_fresh),
        .line_start(line_start), .vcount(vcount), .powcnt1(powcnt1), .disp_swap(disp_swap), .pwr_off(pwr_off_sys), .rs_pend(PWR_RESTART != 0 && rs_pend), .ss_busy(ss_busy_sys), .running(running),
        .dbg_retire(dbg_retire), .dbg_tid(dbg_tid), .dbg_pc(dbg_pc), .dbg_cpsr(),
        .dbg_wen(), .dbg_wa(), .dbg_wd(),
        .mon_we(), .mon_master(), .mon_cpu(), .mon_addr(), .mon_be(), .mon_wdata(), .stat_late(stat_late),
        .diag_d_ev(diag_d_ev), .diag_d_bgmax(diag_d_bgmax), .diag_v_start(diag_v_start), .diag_v_stop(diag_v_stop),
        .diag_l2d_v(diag_l2d_v), .diag_l2d_line(diag_l2d_line),
        .diag_g_ev(diag_g_ev), .diag_g_val(diag_g_val), .diag_g_used(diag_g_used), .diag_c_ev(diag_c_ev), .diag_f_start(), .diag_f_stop(),
        .diag_r_ev(diag_r_ev), .diag_r_val(diag_r_val), .diag_t_start(diag_t_start), .diag_t_stop(diag_t_stop),
        .diag_l3d_v(diag_l3d_v), .diag_l3d_line(diag_l3d_line));

    // ARM7 WRAM, shared WRAM, BIOS7: the async SRAM on clk_sys
    nds_sram #(.AFREE((FAB_TM & 128) != 0), .HNQ((FAB_TM & 256) != 0)) sram (.clk(clk_sys), .rst(rst_sys), .req(fr_req), .pre(fr_pre), .burst(fr_burst), .last(fr_last), .we(fr_we), .addr(fr_addr), .be(fr_be),
        .wdata(fr_wdata), .done(fr_done), .rdata(fr_rdata),
        .sram_a(sram_a), .sram_dq(sram_dq), .sram_oe_n(sram_oe_n), .sram_we_n(sram_we_n),
        .sram_ub_n(sram_ub_n), .sram_lb_n(sram_lb_n));

    // VRAM: SDRAM client 3 (at SDRAM 0)
    wire vs_req, vs_we, vs_quad, vs_ack, vs_rvalid;
    wire [23:0] vs_addr;
    wire [31:0] vs_wdata, vs_rdata;
    wire [3:0] vs_be;
    nds_vm_split #(.BASE_W(24'h0), .OCT(1)) x_vsplit (.clk(clk_sys), .reset(rst_sys),
        .vm_req(vm_req), .vm_we(vm_we), .vm_blk(vm_blk), .vm_addr(vm_addr), .vm_be(vm_be), .vm_wdata(vm_wdata),
        .vm_ack(vm_ack), .vm_rvalid(vm_rvalid), .vm_rdata(vm_rdata),
        .s_req(vs_req), .s_we(vs_we), .s_quad(vs_quad), .s_addr(vs_addr), .s_wdata(vs_wdata), .s_be(vs_be),
        .s_ack(vs_ack), .s_rvalid(vs_rvalid), .s_rdata(vs_rdata));
    nds_sdram_xport #(.QW(8), .SHARED(1), .RREG((SD_RLAT & 2) == 0)) x_vram (.clk_sys(clk_sys), .clk_mem(clk_mem), .s_half(vm_half), .s_hot(TX_HURRY != 0 && vm_tex), .m_hot(vs_hot), .m_nx(), .reset(rst_sys),
        .s_req(vs_req), .s_we(vs_we), .s_quad(vs_quad), .s_addr(vs_addr | {3'd0, ss_page, 17'd0}), .s_wdata(vs_wdata), .s_be(vs_be),
        .s_ack(vs_ack), .s_rvalid(vs_rvalid), .s_rdata(vs_rdata),
        .m_valid(p_valid[2]), .m_we(p_we[2]), .m_addr(p_addr[71:48]), .m_n(p_n[11:8]), .m_wdata(p_wdata[95:64]),
        .m_be(p_be[11:8]), .m_take(p_take[2]), .w_valid(ws_v[2]), .w_data(ws_d));

    // BIOS/firmware words: SDRAM client 5
    wire ss_req, ss_ack, ss_rvalid;
    wire [23:0] ss_addr;
    wire [31:0] ss_rdata;
    nds_sr_port x_srport (.clk(clk_sys), .reset(rst_sys), .sr_req(sr_req), .sr_we(sr_we), .sr_sel(sr_sel), .sr_addr(sr_addr),
        .sr_ack(sr_ack), .sr_rdata(sr_rdata), .s_req(ss_req), .s_addr(ss_addr),
        .s_ack(ss_ack), .s_rvalid(ss_rvalid), .s_rdata(ss_rdata));
    nds_sdram_xport #(.QW(4), .SHARED(1), .RREG((SD_RLAT & 2) == 0)) x_sr (.clk_sys(clk_sys), .clk_mem(clk_mem), .s_half(1'b0), .s_hot(1'b0), .m_hot(), .m_nx(), .reset(rst_sys),
        .s_req(ss_req), .s_we(sr_we), .s_quad(1'b0), .s_addr(ss_addr), .s_wdata({4{FW_WR != 0 ? sr_wd : 8'd0}}), .s_be(FW_WR != 0 ? sr_be : 4'hF),
        .s_ack(ss_ack), .s_rvalid(ss_rvalid), .s_rdata(ss_rdata),
        .m_valid(p_valid[4]), .m_we(p_we[4]), .m_addr(p_addr[119:96]), .m_n(p_n[19:16]), .m_wdata(p_wdata[159:128]),
        .m_be(p_be[19:16]), .m_take(p_take[4]), .w_valid(ws_v[4]), .w_data(ws_d));

    // the save's write-back on quit: SDRAM client 6, the lowest; idle until
    // APF 0x0080 for slot 10, so no traffic while the game runs
    wire save_sel;
    wire [31:0] save_rd;
    // the read request's slot id (core_bridge_cmd_lean's parameter word 0x20, which it stores byte-swapped from
    // bridge_wr_data) compared where the host writes it: one flop for "slot 10" instead of the 16-bit id (DIAG's
    // second slot needs the id itself)
    localparam [15:0] SAVE_SLOT = 16'd10, PTS_SLOT = 16'd9;
    reg rq_save = 1'b0, rq_pts = 1'b0, rq_gsv = 1'b0;
    always @(posedge clk_74a)
        if (bridge_wr && bridge_addr[31:24] == 8'hF8 && bridge_addr[15:0] == 16'h0020) begin
            rq_pts <= PTS && {bridge_wr_data[23:16], bridge_wr_data[31:24]} == PTS_SLOT;
            rq_gsv <= GC_DIAG != 0 && GBA_SLOT != 0 && {bridge_wr_data[23:16], bridge_wr_data[31:24]} == GBA_SV;
`ifdef TOP_RQS_MUT
            rq_save <= {bridge_wr_data[23:16], bridge_wr_data[31:24]} == SAVE_SLOT + 16'd1;
`else
            rq_save <= {bridge_wr_data[23:16], bridge_wr_data[31:24]} == SAVE_SLOT;
`endif
        end
    wire [15:0] rq_sid = DIAG != 0 || PSB_ON != 0 ? rq_id : rq_save ? SAVE_SLOT : rq_pts ? PTS_SLOT : rq_gsv ? GBA_SV : 16'hFFFF;
    // the save flush (NDS Plus): 64 frames after the game's last save write a toggle to clk_74a; once the Pocket asks for a
    // slot itself (the quit) no new flush starts, so it cannot restart the ring under the Pocket's own read
    wire sv_wr_sys, gba_dirty_sys;
    always @(posedge clk_74a) gba_dirty74 <= {gba_dirty74[0], gba_dirty_sys};
    reg sv_tgl = 1'b0, sv_act = 1'b0;
    reg [5:0] sv_fr = 6'd0;
    always @(posedge clk_sys)
        if (sv_wr_sys) begin sv_act <= 1'b1; sv_fr <= 6'd0; end
        else if (sv_act && frame_pulse) begin
            sv_fr <= sv_fr + 1'b1;
            if (&sv_fr) begin sv_act <= 1'b0; sv_tgl <= !sv_tgl; end
        end
    // Fast Forward waits while the game saves (until 64 frames after its last save write) and while the lid is closed
    assign ff_slow = sv_act || set_b[SET_CLOSE_LID_BIT];
    // LINK_FIX 512: a save state (or Sleep) asked soon after a game's save waits at the trap until that save is on the SD card, 7.2 s at most
    // (sv_act ends at line 0, the trap rises at line 192: sv_busy is across by then). 8192: only until the game has ended its save, 3.6 s at most
    wire sv_busy_s, fh_tmo_s;
    nds_sync #(.W(2)) s_svw (.clk(clk_sys), .d({fh_tmo, sv_busy74}), .q({fh_tmo_s, sv_busy_s}));
    assign ss_svw = LINK_FIX[9] && (sv_act || !LINK_FIX[13] && sv_busy_s) && !fh_tmo_s;
    (* async_reg = "true" *) reg [2:0] sv_tgl74 = 3'b0;
    always @(posedge clk_74a) begin
        sv_tgl74 <= {sv_tgl74[1:0], sv_tgl};
        sv_hold <= sv_hold || rq;
    end
    assign sv_dirty74 = sv_tgl74[2] ^ sv_tgl74[1];
    nds_save_read #(.BASE_W(24'h04_0000), .TWO(DIAG != 0 || PSB_ON != 0 || PTS), .SLOT_ID(SAVE_SLOT),
        .SLOT_ID2(PTS ? PTS_SLOT : 16'd11), .WIN2(PTS ? 8'h60 : 8'h70), .BASE_W2(PTS ? 24'h0E_0000 : 24'h10_0000),
        .WORDS2(PTS ? 19'd4 : 19'h2_0000), .THREE(GBA_SLOT != 0), .SLOT_ID3(GBA_SV), .BASE_W3(24'h03_0000),
        .WORDS3(19'h1_0000), .DRY(SAVE_DRY != 0), .LOW(SAVE_LOW), .DEFER(LINK_FIX >> 11 & 1)) save_read (.tk(tgt_sv && tgt_ack), .low(sv_low), .clk(clk_74a), .reset(rst_74),
        .rq(rq), .rq_id(rq_sid), .rq_ack(rq_ack), .flg(sv_g), .fnm(sv_nm), .fl(sv_start || sv_rerun), .fl3(ss_run), .ready(sv_ready), .dry(sv_dry), .words(save_bytes[20:2]),
        .bridge_rd(bridge_rd), .bridge_addr(bridge_addr), .selected(save_sel), .bridge_data(save_rd),
        .clk_bus(clk_bus), .reset_bus(rst_bus), .m_valid(c_valid[6]), .m_addr(c_addr[167:144]),
        .m_ready(c_ready[6]), .m_rvalid(r_valid[6]), .m_rdata(r_data6));
    assign c_write[6] = 1'b0, c_quad[6] = 1'b0, c_wdata[223:192] = 32'b0, c_be[27:24] = 4'b0;
    // the shell's save facts to the DS: a plain two-flop synchroniser of a
    // multi-bit value, safe only because the host sets them in its data-table
    // scan before sizes_valid, so they are static long before go (cache_ready)
    // starts the DS; anything that changes them later needs a bundle crossing
    // (save_info, save_loaded: static before the DS starts, read directly on clk_sys, as the RTC words)

    // card ROM: the ROM cache's client (16-byte reads at a ROM byte address)
    wire [31:0] cr_c_wdata;
    wire [3:0] cr_c_be;
    wire cr_c_write, cr_c_quad;
    // GBA_CART: the GBA slot's ROM blocks (bit 29) from the cartridge with gba_ext; nds_gbaslot holds the port for the
    // cartridge's save too, so its words and the save's byte come back here with nothing else in flight
    wire gc_r = gba_ext && cr_addr[29];
    wire xc_ack, xc_rvalid, gc_rack, gc_rvalid, gc_xack;
    wire [31:0] xc_rdata, gc_rdata;
    assign cr_ack = xc_ack || gc_rack, cr_rvalid = xc_rvalid || gc_rvalid;
    assign cr_rdata = GBA_CART != 0 && (gc_rvalid || gc_xack) ? gc_rdata : xc_rdata;
    assign gbx_ack = gc_xack;
    generate if (GBA_SLOT != 0 && GBA_CART != 0) begin : g_gcart
        nds_gba_cart #(.DEV(SLOT_DEV)) gcart (.clk(clk_sys), .rst(rst_sys), .en(gba_ext), .slow(frame_pulse), .ok(gc_ok), .gb(),
            .r_req(cr_req && gc_r), .r_addr(cr_addr[24:4]), .r_ack(gc_rack), .r_rvalid(gc_rvalid),
            .x_req(gbx_req), .x_we(gbx_we), .x_rom(!gbx_addr[25]), .x_ah(gbx_addr[24:16]), .x_addr(gbx_addr[15:0]), .x_wd(gbx_wd), .phs(gbx_phs), .phi(gc_phi), .x_ack(gc_xack), .rdata(gc_rdata),
            .ad_o(gc_ad_o), .ad_oe(gc_ad_oe), .ad_i({cart_tran_bank2, cart_tran_bank3}), .a_o(gc_a_o), .a_oe(gc_a_oe), .a_i(cart_tran_bank1),
            .n_cs(gc_ncs), .n_rd(gc_nrd), .n_wr(gc_nwr), .n_cs2(gc_ncs2), .p30_oe(gc_p30),
            .dg_n(gc_dg[7:0]), .dg_gbb(gc_dg[15:8]), .dg_xw(gc_dg[23:16]), .dg_xr(gc_dg[31:24]), .dg_h(gc_dg[47:32]),
            .dg_id(gc_dg[63:48]));
    end else begin : g_nogcart
        assign gc_dg = 64'd0;
        assign gc_ok = 1'b0, gc_rack = 1'b0, gc_rvalid = 1'b0, gc_xack = 1'b0, gc_rdata = 32'd0;
        assign gc_phi = 1'b0, gc_ad_o = 16'd0, gc_ad_oe = 1'b0, gc_a_o = 8'd0, gc_a_oe = 1'b0;
        assign gc_ncs = 1'b1, gc_nrd = 1'b1, gc_nwr = 1'b1, gc_ncs2 = 1'b1, gc_p30 = 1'b0;
    end endgenerate
    nds_x2b #(.AW(32), .HOLD((GL_CUT & 128) != 0 && SHELL_CPU != 0)) x_cart (.c_use(cl_use), .clk_sys(clk_sys), .clk_bus(clk_bus), .reset(rst_bus), .take(take),
        .s_req(cr_req && !gc_r), .s_we(1'b0), .s_quad(1'b1), .s_addr({cr_addr, 4'd0}), .s_wdata(32'd0), .s_be(4'hF),
        .s_ack(xc_ack), .s_rvalid(xc_rvalid), .s_rdata(xc_rdata),
        .c_valid(cl_valid), .c_write(cr_c_write), .c_quad(cr_c_quad), .c_addr(cl_addr), .c_wdata(cr_c_wdata), .c_be(cr_c_be),
        .c_ready(cl_ready), .r_valid(cl_rvalid), .r_data(cl_rdata));

    // ---------------- video (clk_sys) ----------------
    wire vw_req, vw_ack, vr_req, vr_ack, vr_rvalid;
    wire [23:0] vw_addr, vr_addr;
    wire [31:0] vw_data, vr_rdata;
    wire [15:0] underruns;
    wire [1:0] layout;
    wire [23:0] s_rgb;
    wire s_de, s_hs, s_vs, s_skip;
    reg vid_t = 0;                          // nds_video's output phase
    always @(posedge clk_vid) vid_t <= !vid_t;
    nds_video #(.LQ((GL_CUT2 & 64) != 0), .X230(FILL3D == 2), .ROOM(VID_ROOM != 0), .VID2X(VID2X != 0), .S21(S21 != 0 && VID2X != 0), .STK_FLIP(STK_FLIP != 0), .FF(FASTFWD != 0), .NOLEAD(NOLEAD != 0)) video (.clk(clk_sys), .big21(big21), .reset(rst_sys), .vid_t(vid_t), .layout_in(tp_setup ? 2'd2 : pip_on || foc_one ? (focus_bot ? 2'd2 : 2'd1) : focus_on ? 2'd0 : layout_sel), .cur_col(cur_col), .rotation(tp_setup ? 2'd0 : screen_rotation), .fill((set_b[SET_ASPECT_RATIO_BIT] || FILL3D != 0 && set_b[SET_ASPECT_RATIO_BIT + 1]) && !pip_on && !foc_one && !tp_setup && !cv230), .gap(screen_gap), .dbl_in(pip_on || foc_one || tp_setup || cv230),   // (PiP with its small screen hidden: the same canvas, the large screen centered; the maintainer 2026-12-22)
        // setup: the bottom screen alone, upright, and the help card at the edge away from the cursor
        // (Fast Forward: no small screen, and the help card once it has stopped)
        .card(tp_setup && !ff_want), .pip((tp_setup ? tp_card : pip_on && pip_show && !pip_alpha[2]) && !ff_want), .pos(tp_setup || cv230 && !(FILL_PIP != 0 && pip_on) || !pip_show ? 3'd3 : pip_pos), .mid(FILL_PIP != 0 && cv230), .alpha(pip_alpha[1:0]), .touch(cursor), .mic(blow), .pen(pen),
        // the drawn cursor is the pen's point: it follows a gesture and returns to the cursor after it
        // (docs/touch-gestures.md; pen_x/pen_y are cur_x/cur_y when no gesture runs)
        .cur_x(pen_x), .cur_y(pen_y),
        .px_valid(px_valid), .px_eng(px_eng), .px_line(px_line), .px_x(px_x), .px_rgb(px_rgb), .px_swap(px_swap), .px_full(px_full),
        // (the output's raster, the DS's while Fast Forward is off. The marks' picture is in the top screen's buffer: no frame is
        // stored once their setup starts)
        .line_start(o_ls), .vcount(o_vc), .swap(disp_swap), .frame_pulse(frame_pulse),
        .ff_on(ff_on), .ff_first(ff_first), .ff_store(ff_store && !tp_setup), .ff_flip(ff_flip), .ff_fresh(ff_fresh), .ff_take(ff_take), .ff_vbusy(ff_vbusy), .ff_spd(ff_spd),
        .w_req(vw_req), .w_addr(vw_addr), .w_data(vw_data), .w_ack(vw_ack), .w_hot(vw_hot),
        .r_req(vr_req), .r_addr(vr_addr), .r_ack(vr_ack), .r_rvalid(vr_rvalid), .r_rdata(vr_rdata),
        .underruns(underruns), .layout(layout), .rgb(s_rgb), .de(s_de), .hs(s_hs), .vs(s_vs), .skip(s_skip));
    wire [31:0] vr_c_wdata;
    wire [3:0] vr_c_be;
    nds_sdram_xport #(.QW(4), .SHARED(1), .RREG((SD_RLAT & 2) == 0)) x_vrd (.clk_sys(clk_sys), .clk_mem(clk_mem), .s_half(1'b0), .s_hot(1'b0), .m_hot(), .reset(rst_sys),
        .s_req(vr_req), .s_we(1'b0), .s_quad(1'b1), .s_addr(vr_addr), .s_wdata(32'd0), .s_be(4'hF),
        .s_ack(vr_ack), .s_rvalid(vr_rvalid), .s_rdata(vr_rdata),
        .m_valid(p_valid[0]), .m_nx(p_nx0), .m_we(p_we[0]), .m_addr(p_addr[23:0]), .m_n(p_n[3:0]), .m_wdata(p_wdata[31:0]),
        .m_be(p_be[3:0]), .m_take(p_take[0]), .w_valid(ws_v[0]), .w_data(ws_d));
    // RING: the line ring's 32-byte block reads, bus port 6 (last: the others
    // keep their order)
    generate if (RING_I != 0) begin : g_ring
        nds_sdram_xport #(.QW(8), .SHARED(1), .RREG((SD_RLAT & 2) == 0)) x_rg (.clk_sys(clk_sys), .clk_mem(clk_mem), .s_half(1'b0), .s_hot(1'b0), .m_hot(), .m_nx(), .reset(rst_sys),
            .s_req(rg_rreq), .s_we(1'b0), .s_quad(1'b1), .s_addr(rg_raddr), .s_wdata(32'd0), .s_be(4'hF),
            .s_ack(rg_rack), .s_rvalid(rg_rvalid), .s_rdata(rg_rdata),
            .m_valid(p_valid[6]), .m_we(p_we[6]), .m_addr(p_addr[167:144]), .m_n(p_n[27:24]), .m_wdata(p_wdata[223:192]),
            .m_be(p_be[27:24]), .m_take(p_take[6]), .w_valid(ws_v[6]), .w_data(ws_d));
    end else begin : g_noring
        assign rg_rack = 1'b0; assign rg_rvalid = 1'b0; assign rg_rdata = 32'd0;
        if (NP > 6) begin : g_p6idle
            assign p_valid[6] = 1'b0; assign p_we[6] = 1'b0; assign p_addr[167:144] = 24'd0; assign p_n[27:24] = 4'd0;
            assign p_wdata[223:192] = 32'd0; assign p_be[27:24] = 4'd0;
        end
    end endgenerate
    // DIAG: the recorder's SDRAM writes (single words, lowest priority: bus port 7)
    wire        diag_w_req, diag_w_ack;
    wire [23:0] diag_w_addr;                // SDRAM word address (the log at byte 0x400000: word 0x100000)
    wire [31:0] diag_w_data;
    generate if (DIAG != 0) begin : g_diagport
        nds_sdram_xport #(.QW(4), .SHARED(1)) x_dg (.clk_sys(clk_sys), .clk_mem(clk_mem), .s_half(1'b0), .s_hot(1'b0), .m_hot(), .m_nx(), .reset(rst_sys),
            .s_req(diag_w_req), .s_we(1'b1), .s_quad(1'b0), .s_addr(diag_w_addr), .s_wdata(diag_w_data), .s_be(4'hF),
            .s_ack(diag_w_ack), .s_rvalid(), .s_rdata(),
            .m_valid(p_valid[7]), .m_we(p_we[7]), .m_addr(p_addr[191:168]), .m_n(p_n[31:28]), .m_wdata(p_wdata[255:224]),
            .m_be(p_be[31:28]), .m_take(p_take[7]), .w_valid(1'b0), .w_data(32'd0));
    end else if (PSB_ON != 0) begin : g_psbport
        // PSB: the probe's log, single-word writes and (the old header at boot) reads, lowest priority
        nds_sdram_xport #(.QW(4), .SHARED(1)) x_dg (.clk_sys(clk_sys), .clk_mem(clk_mem), .s_half(1'b0), .s_hot(1'b0), .m_hot(), .m_nx(), .reset(rst_sys),
            .s_req(psb_l_req), .s_we(psb_l_we), .s_quad(1'b0), .s_addr(psb_l_addr), .s_wdata(psb_l_wdata), .s_be(4'hF),
            .s_ack(psb_l_ack), .s_rvalid(psb_l_rvalid), .s_rdata(psb_l_rdata),
            .m_valid(p_valid[7]), .m_we(p_we[7]), .m_addr(p_addr[191:168]), .m_n(p_n[31:28]), .m_wdata(p_wdata[255:224]),
            .m_be(p_be[31:28]), .m_take(p_take[7]), .w_valid(ws_v[7]), .w_data(ws_d));
        assign diag_w_ack = 1'b0;
    end else begin : g_nodiagport
        assign diag_w_ack = 1'b0;
    end endgenerate
    // the ring's client: the 3D line ring (nds_gpu3d, through nds_top's rg_*);
    // RING_GEN (simulation) drives it with nds_ring_gen's checked traffic instead
`ifdef RING_GEN
    nds_ring_gen ring_gen (.clk(clk_sys), .rst(rst_sys), .en(go), .wdrained(bw_empty), .w_req(rg_wreq), .w_addr(rg_waddr), .w_data(rg_wdata), .w_ack(rg_wack),
        .r_req(rg_rreq), .r_addr(rg_raddr), .r_ack(rg_rack), .r_valid(rg_rvalid), .r_data(rg_rdata));
`else
    assign rg_wreq = ds_rg_wreq; assign rg_waddr = ds_rg_waddr; assign rg_wdata = ds_rg_wdata;
    assign rg_rreq = ds_rg_rreq; assign rg_raddr = ds_rg_raddr;
`endif
    // bottom-screen writes: {word address, data} into a FIFO to clk_mem, whose
    // head the SDRAM controller writes in row chains (#222: 128 single
    // writes per line fell behind VRAM traffic and lost lines)
    // RING: the line ring's block writes share this FIFO (the controller
    // chains a block's 8 consecutive words in one row opening). A block
    // starts only while the bottom screen isn't writing, then goes in whole
    // (the bottom screen waits up to 8 clocks).
    reg  [3:0]  rg_k = 0;                   // words of the ring block taken (0: none in progress)
    // (WF_HOT: no new block of the ring goes in while the FIFO is urgent either. The urgent chain goes before the card's words, and a raster that
    //  runs ahead over empty lines could keep it so for longer than the bridge's FIFO holds, 64 words: the block's other words were lost.
    //  Nothing is slower for it: the FIFO still has WF_HOT / 2 words when the ring goes on)
`ifdef WF_RG_MUT
    wire        rg_hold = 1'b0;                                              // (mutant: the ring keeps the chain urgent)
`else
    wire        rg_hold = RG_HOLD != 0 && WF_HOT != 0 && wf_hot;
`endif
    // (CAP_FIRST: a captured pair waited a clock ago. A register, so nds_vram's state does not reach the ring's staging RAM through rg_go; the
    //  ring's block and the pair cannot go in the same clock, since one needs it 0 and, while the ring asks, the other needs it 1)
    reg         cw_1st = 1'b0;
    // (CAP_FIRST bit 1: a post too, but only one between two of the ring's blocks: the clock after a block's last word is the post's if one waited
    //  in that block's last clock and the FIFO is under half full (without that the display's 3D line was late in sim/pocket_ds/ring_wait's
    //  worst loads: CAPF 3 against 4). The ring's line is 256 words without a break and nds_vram holds 16 words, so a 32-bit DMA from main RAM into
    //  VRAM stood still for up to 150 clocks at every line of the ring: 256 words in 900 system cycles on the Pocket (NDSPlay100), 841 on the DS)
    wire        rg_go  = RING_I != 0 && rg_wreq && !bw_full && (rg_k != 0 || (!vw_req && !(VW_HOT != 0 && vw_hot) && !rg_hold && !cw_1st));
    wire        rg_wack = rg_go;
    wire        rg_end = rg_go && (rg_k == 4'd7 || ds_rg_wlast);
    always @(posedge clk_sys) cw_1st <= (CAP_FIRST != 0 && cw_cap) || ((CAP_FIRST & 2) != 0 && rg_end && cw_valid && bw_fill_x < (XA+1)'(1 << (XA - 1)));
    // the display capture's word pairs (nds_vram CAP_CHAIN): the lowest priority, and never inside a ring block.
    // (CAP_FIRST: before the ring's next block. The ring asks without a break over a whole line, 256 words, also while rg_hold keeps it out, and
    //  a pair got in only between two lines while the 2D engine stood still. Not a post: nds_vram holds it, and with posts ahead too the
    //  FIFO stays urgent longer: sim/pocket_ds/ring_wait's worst load had 148 of 384 3D lines late, 0 with the pairs only)
`ifdef CAP_FIRST_MUT
    wire        cw_go = CAP_CHAIN != 0 && cw_valid && !bw_full && rg_k == 4'd0 && (CAP_FIRST != 0 || !rg_wreq) && !vw_req;   // (mutant: in the ring's clock too, the word is lost)
`else
    wire        cw_go = CAP_CHAIN != 0 && cw_valid && !bw_full && rg_k == 4'd0 && (cw_1st || !rg_wreq) && !vw_req;
`endif
    assign cw_ack = cw_go;
`ifndef ALTERA_RESERVED_QIS
    initial if (CAP_FIRST != 0 && (CAP_CHAIN == 0 || CAP_DB != 0)) $error("core_top_ds: CAP_FIRST needs CAP_CHAIN 1 and CAP_DB 0");
    always @(posedge clk_sys) if (rg_go && cw_go) $error("core_top_ds: the ring's word and nds_vram's taken in one clock (one is lost)");
`endif
    always @(posedge clk_sys) if (rst_ds) rg_k <= 0; else if (rg_go) rg_k <= rg_k == 4'd7 || ds_rg_wlast ? 4'd0 : rg_k + 1'b1;
    assign vw_ack = vw_req && !bw_full && !rg_go;
    wire [55:0] x_wd = rg_go ? {rg_waddr, rg_wdata} : cw_go ? {cw_addr | {3'd0, ss_page, 17'd0}, cw_data} : {vw_addr, vw_data};
    nds_dcfifo #(.W(XW), .A(XA), .SPLIT(X_SPLIT)) x_vwr (.wclk(clk_sys), .wreset(rst_sys), .wr(vw_ack || rg_go || cw_go),
        .wdata(XW'({cw_go ? cw_he : 2'b11, x_wd})),
        .full(bw_full), .wempty(bw_empty), .wfill(bw_fill_x), .wpcnt(bw_pcnt_x), .overflow(), .rclk(clk_mem), .rd(bw_read), .valid(bw_valid), .rdata(bw_q));
    // one pixel per clk_vid (clk_sys / 4, same PLL): nds_video changes s_* two clk_sys clocks after each clk_vid edge (vid_t)
    // (VID2X: clk_sys / 2, s_* change one clk_sys clock after a clk_vid edge, s_skip marks the repeated pixels)
    reg [23:0] o_rgb = 0;
    reg o_de = 0, o_hs = 0, o_vs = 0, o_skip = 0;
    wire psb_ov;                            // PSB: the probe's status screen in place of the picture (DE pixels only)
    wire [23:0] psb_rgb;
    always @(posedge clk_vid) begin o_rgb <= PSB_ON != 0 && psb_ov && s_de ? psb_rgb : s_rgb; o_de <= s_de; o_hs <= s_hs; o_vs <= s_vs; o_skip <= VID2X != 0 && s_skip; end
    assign video_rgb = o_rgb, video_de = o_de, video_hs = o_hs, video_vs = o_vs, video_skip = o_skip;
    assign video_rgb_clock = clk_vid, video_rgb_clock_90 = clk_vid90;

    // ---------------- audio ----------------
    // The DS mixer's 32,768 Hz samples are linearly interpolated on clk_sys
    // (from the previous sample to the newest over one 2,048-clock period,
    // one sample late) and the running value crosses to audio_sclk as held
    // words (nds_bundle_cdc), which the I2S takes at 48 kHz. Sample-and-hold
    // at 48 kHz repeated samples irregularly and sounded buzzy (#95, NSMB's
    // menu) although the DS output matched melonDS's spectrum.
    wire audio_sclk;
    mf_audio_pll audio_pll (.refclk(clk_74b), .rst(!power_reset_n), .outclk_0(audio_mclk), .outclk_1(audio_sclk), .locked());
    wire signed [15:0] ai_l, ai_r;
    wire [31:0] aud_s;
    wire aud_busy;
    nds_audio_interp audio_interp (.clk(clk_sys), .in_pre(aud_pre), .hold(aud_busy), .in_l(aud_l), .in_r(aud_r), .out_l(ai_l), .out_r(ai_r));
    nds_bundle_cdc #(.W(32), .SOURCE_HOLDS(1)) x_audio (.a_clk(clk_sys), .a_send(!aud_busy), .a_data({ai_l, ai_r}), .a_busy(aud_busy),
        .b_clk(audio_sclk), .b_recv(), .b_data(aud_s));
    sound_i2s #(.SIGNED_INPUT(1)) sound (.audio_sclk(audio_sclk), .audio_l(aud_s[31:16]), .audio_r(aud_s[15:0]),
        .audio_lrck(audio_lrck), .audio_dac(audio_dac));

    // ---------------- log (32 words, Saves/nds/common/nds-log.bin) ----------------
    // sys words: frames, retired instructions and the last PC of each CPU, video underruns
    // the debug log (NDS_DEBUG=1): status words, the per-second history and
    // nds_log behind the bridge at 0x40000000 (tools/ds/decode_log.py)
    wire [31:0] log_rd;
    generate if (NDS_DEBUG != 0) begin : g_log
        reg [31:0] frames = 0, ret9 = 0, ret7 = 0, pc9 = 0, pc7 = 0;
        always @(posedge clk_sys) begin
            if (frame_pulse) frames <= frames + 1'b1;
            if (dbg_retire) begin
                if (dbg_tid) begin ret7 <= ret7 + 1'b1; pc7 <= dbg_pc; end
                else begin ret9 <= ret9 + 1'b1; pc9 <= dbg_pc; end
            end
            if (rst_sys) begin frames <= 0; ret9 <= 0; ret7 <= 0; end
        end
        // per-second history (words 32..127, a ring by second; word 22 = seconds):
        // {ARM9, ARM7} instructions retired in each 60 DS frames, in 1,024s
        reg [5:0] sec_f = 0;
        reg [31:0] secs = 0, r9_0 = 0, r7_0 = 0, h_word = 0;
        reg [6:0] h_idx = 0, h_next = 7'd32;
        reg h_turn = 0;
        wire [31:0] d9 = ret9 - r9_0, d7 = ret7 - r7_0;
        always @(posedge clk_sys) begin
            if (frame_pulse) begin
                if (sec_f == 6'd59) begin
                    sec_f <= 0; secs <= secs + 1'b1;
                    h_idx <= h_next; h_next <= h_next == 7'd127 ? 7'd32 : h_next + 1'b1;
                    h_word <= {d9[25:10], d7[25:10]};
                    r9_0 <= ret9; r7_0 <= ret7;
                end else sec_f <= sec_f + 1'b1;
            end
            if (rst_sys) begin sec_f <= 0; secs <= 0; r9_0 <= 0; r7_0 <= 0; h_idx <= 0; h_next <= 7'd32; end
        end
        // DS lines not drawn in time (nds_disp stat_late): the total, the most
        // in one frame, and the last one's line and frame
        reg [31:0] late_n = 0, late_fr = 0;
        reg [15:0] late_f = 0, late_max = 0;
        reg [8:0]  late_line = 0;
        always @(posedge clk_sys) begin
            if (stat_late) begin late_n <= late_n + 1'b1; late_line <= vcount; late_fr <= frames; end
            if (frame_pulse) begin
                if (late_f > late_max) late_max <= late_f;
                late_f <= stat_late ? 16'd1 : 16'd0;
            end else if (stat_late) late_f <= late_f + 1'b1;
            if (rst_sys) begin late_n <= 0; late_f <= 0; late_max <= 0; end
        end
        wire [8*32-1:0] sys_words = {{14'd0, layout, underruns}, {31'd0, running}, pc7, pc9, ret7, ret9, frames, 32'h4E44_5332};
        wire ss_send, ss_busy, ss_recv, sw_send;
        wire [38:0] ss_data, ss_data74, sw_data;
        nds_status_stream #(.N(8), .BASE(7'd8)) sys_stream (.clk(clk_sys), .words(sys_words), .busy(ss_busy || h_turn),
            .send(sw_send), .data(sw_data));
        // after each round of the fixed words one more, in turn: the seconds
        // (word 22), sound steps that started late (23), the longest sound memory
        // access in clk_sys cycles (24), the newest history entry, late DS
        // lines (25), {the most in a frame, the last one's line} (26), the
        // last one's frame (27)
        reg [2:0] h_sel = 0;
        always @(posedge clk_sys)
            if (sw_send && sw_data[38:32] == 7'd15) h_turn <= 1;
            else if (h_turn && !ss_busy) begin h_turn <= 0; h_sel <= h_sel == 3'd6 ? 3'd0 : h_sel + 1'b1; end
        assign ss_send = sw_send || (h_turn && !ss_busy);
        assign ss_data = !h_turn ? sw_data : h_sel == 3'd0 ? {7'd22, secs} : h_sel == 3'd1 ? {7'd23, snd_late} :
                         h_sel == 3'd2 ? {7'd24, 16'd0, snd_wait_max} : h_sel == 3'd4 ? {7'd25, late_n} :
                         h_sel == 3'd5 ? {7'd26, late_max, 7'd0, late_line} : h_sel == 3'd6 ? {7'd27, late_fr} :
                         h_idx != 0 ? {h_idx, h_word} : {7'd22, secs};
        nds_bundle_cdc #(.W(39)) x_sys (.a_clk(clk_sys), .a_send(ss_send), .a_data(ss_data), .a_busy(ss_busy),
            .b_clk(clk_74a), .b_recv(ss_recv), .b_data(ss_data74));
        // bus words: ROM cache
        wire [6*32-1:0] bus_words = {st_wait, st_blocks, st_cmds, st_lookups, {30'd0, cache_fail, cache_ready}, rom_size_b};
        wire bs_send, bs_busy, bs_recv;
        wire [38:0] bs_data, bs_data74;
        nds_status_stream #(.N(6), .BASE(7'd16)) bus_stream (.clk(clk_bus), .words(bus_words), .busy(bs_busy),
            .send(bs_send), .data(bs_data));
        nds_bundle_cdc #(.W(39)) x_bus (.a_clk(clk_bus), .a_send(bs_send), .a_data(bs_data), .a_busy(bs_busy),
            .b_clk(clk_74a), .b_recv(bs_recv), .b_data(bs_data74));
        wire [8*32-1:0] local_words = {sizefw, size7, size9, rom_size, ms, {31'd0, f_overflow}, 32'h0200_0000, 32'h4E44_5331};
        nds_log #(.NLOCAL(8)) log (.clk(clk_74a), .local_words(local_words),
            .b_recv(bs_recv), .b_data(bs_data74), .m_recv(ss_recv), .m_data(ss_data74),
            .rd_addr(bridge_addr[8:2]), .rd_data(log_rd), .vclk(clk_74a), .v_addr(7'd0), .v_data());
    end else begin : g_nolog
        assign log_rd = 32'd0;
    end endgenerate
    reg log_window = 0;
    reg gd_on = 0;                          // GC_DIAG (below): the bridge read is one of the cartridge check's words
    reg [31:0] gd_w = 0;
    always @(posedge clk_74a) log_window <= bridge_addr[31:24] == 8'h40 && bridge_addr[23:9] == 0;
    always @* begin
        bridge_rd_data = 0;
        if (bridge_addr[31:24] == 8'hF8) bridge_rd_data = cmd_bridge_rd_data;
        else if (log_window) bridge_rd_data = log_rd;
        else if (save_sel) bridge_rd_data = gd_on ? gd_w : save_rd;
    end
    // GC_DIAG: with "GBA Slot: Cartridge", gba-slot.sav's words 0-15 (bridge 0x60100000-3F, slot 14) are the cartridge
    // check's: 'GBAC', 0x00B1's word (bits 24, 16, 15, 7:0), {ok, 7'd0, save writes, bank1 at the GB check, attempts},
    // {the last bytes read at save addresses 1 and 0 (a flash chip's ID in ID mode), halfword 0x59}, the setting,
    // save reads; the rest zero (counts saturate at 255). Registered on the read strobe as nds_save_read's word.
    // dg_* are read straight across (clk_sys to clk_74a, asynchronous groups): they change only during an attempt, at
    // most every 6 frames, and the Pocket reads the file after quitting
    generate if (GC_DIAG != 0 && GBA_CART != 0 && GBA_SLOT != 0) begin : g_gcdiag
        reg rd_q = 0;
        always @(posedge clk_74a) begin
            rd_q <= bridge_rd;
            if (bridge_rd && !rd_q && save_sel) begin
                gd_on <= set_a[SET_GBA_SLOT_BIT +: SET_GBA_SLOT_W] == 2'd2 && bridge_addr[23:6] == 18'h04000;
                case (bridge_addr[5:2])
                    4'd0: gd_w <= 32'h4341_4247;
                    4'd1: gd_w <= cart_note74;
                    4'd2: gd_w <= {gc_ok, 7'd0, gc_dg[23:0]};
                    4'd5: gd_w <= {24'd0, gc_dg[31:24]};
                    4'd3: gd_w <= gc_dg[63:32];
                    4'd4: gd_w <= {30'd0, set_a[SET_GBA_SLOT_BIT +: SET_GBA_SLOT_W]};
                    default: gd_w <= 32'd0;
                endcase
            end
        end
    end endgenerate

    // ---------------- PSB: the PSRAM sync-burst probe (docs/results/psram-sbprobe-20261201) ----------------
    generate if (PSB_ON != 0) begin : g_psb
        // START (held 1 s: stop) and nds_psram's initialized, to clk_sys
        reg [1:0] key_s = 2'b00, init_s = 2'b00;
        always @(posedge clk_sys) begin key_s <= {key_s[0], ds_keys[15]}; init_s <= {init_s[0], ps_init}; end
        wire [3:0] d_step, d_pass;
        wire [7:0] d_prog;
        wire [17:0] d_st;
        wire d_beat, d_done, d_stopped, d_resumed;
        nds_psb #(.BCR_A((A9_OPT >> 30) & 1 ? 16'h6412 : 16'h641F),
                  .SEC_CLK(PSB_SIM != 0 ? 200000 : 67028000), .M(PSB_SIM != 0 ? 10 : 20), .W_MAIN(PSB_SIM != 0 ? 4096 : 201326592),
                  .CTRL_B(PSB_SIM != 0 ? 8 : 19), .W1_B(PSB_SIM != 0 ? 5 : 12), .RET_B(PSB_SIM != 0 ? 6 : 16),
                  .CPU_B(PSB_SIM != 0 ? 6 : 16), .SCAN_B(PSB_SIM != 0 ? 5 : 12), .CH_B(PSB_SIM != 0 ? 2 : 6)) probe (.clk(clk_sys), .rst(rst_sys),
            .start(go), .stop_key(key_s[1]), .ps_init(init_s[1]), .ps_rst(psb_rst), .own(psb_own),
            .p_req(pb_req), .p_we(pb_we), .p_n8(pb_n8), .p_w4(pb_w4), .p_cfg(pb_cfg), .p_sbw(pb_sbw), .p_addr(pb_addr), .p_wdata(pb_wdata),
            .p_ack(ps_ack && pbo), .p_rvalid(ps_rvalid && pbo), .p_wnext(ps_wnext && pbo), .p_done(ps_done && pbo),
            .p_rdata(mr_rdata), .p_mclk(ps_mclk), .p_to(ps_to),
            .l_req(psb_l_req), .l_we(psb_l_we), .l_addr(psb_l_addr), .l_wdata(psb_l_wdata),
            .l_ack(psb_l_ack), .l_rvalid(psb_l_rvalid), .l_rdata(psb_l_rdata),
            .d_step(d_step), .d_prog(d_prog), .d_st(d_st), .d_pass(d_pass), .d_beat(d_beat), .d_done(d_done),
            .d_stopped(d_stopped), .d_resumed(d_resumed));
        // the status screen (clk_vid; the probe's state copied once a pixel, it changes slowly): stacked, the top
        // screen has a band per step (1-8 from the top, then the burst-write latency scan): dark grey not run yet, green
        // clean, red data errors, yellow timeout or skipped; the running step's band blue, with the words written as a
        // bar on MAIN's steps. The bottom screen: a box per finished pass (5 for the bar), then a wide bar once the
        // 5 are done (green: every step clean; red: an error; yellow: a timeout or skip), and a square blinking each
        // second
        reg [8:0] ox = 0, oy = 0;
        reg ode = 0;
        reg [17:0] v_st = 0;
        reg [3:0] v_step = 0, v_pass = 0;
        reg [7:0] v_prog = 0;
        reg v_beat = 0, v_done = 0, v_own = 0;
        always @(posedge clk_vid) begin
            ode <= s_de;
            if (s_vs) oy <= 9'd0; else if (ode && !s_de) oy <= oy + 9'd1;
            ox <= s_de ? ox + 9'd1 : 9'd0;
            v_st <= d_st; v_step <= d_step; v_pass <= d_pass; v_prog <= d_prog; v_beat <= d_beat; v_done <= d_done;
            v_own <= !d_stopped;
        end
        wire [8:0] ty = NOLEAD != 0 ? oy : oy - 9'd1;                          // the top screen's line (0-191), the bottom's 192-383
        wire [8:0] tb = ty - 9'd16;
        wire [3:0] band = tb[7:4];                          // bands 0-8 at lines 16-159, 12 of each band's 16 lines drawn
        wire in_band = ty >= 9'd16 && ty < 9'd160 && tb[3:0] < 4'd12 && ox >= 9'd16 && ox < 9'd240;
        wire [31:0] st_p = {14'd0, v_st};
        wire [1:0] bst = st_p[band * 2 +: 2];
        wire [3:0] cur = v_step >= 4'd1 && v_step <= 4'd8 ? v_step - 4'd1 : v_step >= 4'd9 ? 4'd8 : 4'd15;
        wire any_err = v_st[1] && !v_st[0] || v_st[3] && !v_st[2] || v_st[5] && !v_st[4] || v_st[7] && !v_st[6] || v_st[9] && !v_st[8] ||
                       v_st[11] && !v_st[10] || v_st[13] && !v_st[12] || v_st[15] && !v_st[14] || v_st[17] && !v_st[16];
        wire any_bad = &v_st[1:0] || &v_st[3:2] || &v_st[5:4] || &v_st[7:6] || &v_st[9:8] || &v_st[11:10] || &v_st[13:12] ||
                       &v_st[15:14] || &v_st[17:16];
        wire [23:0] overall = any_err ? 24'hE00000 : any_bad ? 24'hE0C000 : 24'h00C000;
        function automatic [23:0] scol(input [1:0] st);
            scol = st == 2'd1 ? 24'h00C000 : st == 2'd2 ? 24'hE00000 : st == 2'd3 ? 24'hE0C000 : 24'h303030;
        endfunction
        wire [8:0] by = ty - 9'd192;
        wire in_bot = ty >= 9'd192 && ty < 9'd384;
        wire box_y = by >= 9'd40 && by < 9'd104;
        wire [2:0] box = ox < 9'd8 ? 3'd7 : ox < 9'd48 ? 3'd0 : ox < 9'd56 ? 3'd7 : ox < 9'd96 ? 3'd1 : ox < 9'd104 ? 3'd7 :
                         ox < 9'd144 ? 3'd2 : ox < 9'd152 ? 3'd7 : ox < 9'd192 ? 3'd3 : ox < 9'd200 ? 3'd7 : ox < 9'd240 ? 3'd4 : 3'd7;
        reg [23:0] ov;
        always @* begin
            ov = 24'h000000;
            if (in_band) ov = band == cur ? (cur <= 4'd7 && cur >= 4'd2 && cur <= 4'd6 && ox - 9'd16 >= 9'(v_prog) ? 24'h102080 : 24'h3060FF) : scol(bst);
            else if (in_bot && box_y && box != 3'd7) ov = 4'(box) < v_pass ? overall : 24'h303030;
            else if (in_bot && by >= 9'd128 && by < 9'd160 && ox >= 9'd8 && ox < 9'd240 && v_done) ov = overall;
            else if (in_bot && by >= 9'd168 && by < 9'd184 && ox >= 9'd224 && ox < 9'd240 && v_beat) ov = 24'hFFFFFF;
        end
        assign psb_ov = v_own;
        assign psb_rgb = ov;
    end else begin : g_nopsb
        assign psb_own = 1'b0; assign psb_rst = 1'b0; assign psb_ov = 1'b0; assign psb_rgb = 24'd0;
        assign pb_req = 1'b0; assign pb_we = 1'b0; assign pb_n8 = 1'b0; assign pb_w4 = 1'b0; assign pb_cfg = 1'b0; assign pb_sbw = 1'b0;
        assign pb_addr = 24'd0; assign pb_wdata = 32'd0;
        assign psb_l_req = 1'b0; assign psb_l_we = 1'b0; assign psb_l_addr = 24'd0; assign psb_l_wdata = 32'd0;
    end endgenerate
    generate if (PSB_ON == 0 || DIAG != 0) begin : g_psbnolog
        assign psb_l_ack = 1'b0; assign psb_l_rvalid = 1'b0; assign psb_l_rdata = 32'd0;
    end endgenerate

    // ---------------- diagnostics taps (docs/diag.md; the DIAG recorder reads
    // them; unused, they are pruned) ----------------
    // clk_sys events, one bit per clock
    // the ROM cache (clk_bus = clk_sys / 2, same PLL): waiting for an APF fetch, in clk_sys clocks; a fetch
    // command, once (its clk_bus pulse spans two clk_sys clocks)
    reg dk_wait = 0, dk_cmd = 0, dk_cmd_d = 0;
    always @(posedge clk_sys) begin dk_wait <= diag_k_wait; dk_cmd <= diag_k_cmd; dk_cmd_d <= dk_cmd; end
    wire [1:0] diag_k_ev = {dk_cmd && !dk_cmd_d, dk_wait};
    wire [5:0] diag_i_ev = {
        !bw_empty,                          // [5] ring/bottom-screen writes not yet in the SDRAM controller
        rg_rreq && !rg_rack,                // [4] a ring read waiting
        rg_wreq && !rg_wack,                // [3] a ring write word waiting
        mr_req && !mr_ack,                  // [2] a main-RAM (PSRAM) request waiting
        mr_req && mr_ack,                   // [1] a main-RAM request taken
        vm_req && vm_blk && !vm_we && vm_ack};  // [0] a VRAM block read taken
    // clk_mem events (count them on clk_mem, cross per-frame totals)
    wire [2*NP:0] diag_m_ev = {sd_ref_late, p_take, p_valid & ~p_take};
    // values (clk_sys)
    wire [6:0]  diag_i_wfifo_fill = bw_fill;   // the write-chain FIFO's fill (a few clocks high); max it per frame
    wire [15:0] diag_i_underruns  = underruns;
    // latency pulses (clk_sys): a VRAM block read taken, then its 8th word;
    // a PSRAM read taken, then its first word
    reg  [1:0] dm_pend = 0;                 // VRAM blocks in flight (<= 2, in order)
    reg  [2:0] dm_w = 0;
    wire diag_m_start = vm_req && vm_blk && !vm_we && vm_ack;
    wire diag_m_stop  = vm_rvalid && dm_pend != 2'd0 && dm_w == 3'd7;
    always @(posedge clk_sys) begin
        if (rst_sys) begin dm_pend <= 0; dm_w <= 0; end
        else begin
            if (vm_rvalid && dm_pend != 2'd0) dm_w <= dm_w + 3'd1;
            dm_pend <= dm_pend + (diag_m_start ? 2'd1 : 2'd0) - (diag_m_stop ? 2'd1 : 2'd0);
        end
    end
    reg  dp_wait = 0;                       // a PSRAM read waiting for its first word
    wire diag_p_start = mr_req && mr_ack && !mr_we;
    wire diag_p_stop  = mr_rvalid && dp_wait;
    always @(posedge clk_sys)
        if (rst_sys) dp_wait <= 0;
        else if (diag_p_start) dp_wait <= 1;
        else if (diag_p_stop) dp_wait <= 0;

    // the recorder (nds_diag, docs/diag.md): events 0-41 one bit a clock (40-41: the ROM cache's APF waits and fetch commands), 42-48 the clk_mem counts
    // (the grant waits of bus ports 0-4 and 6, then refresh late; port 5, the save's quit read-back, and 7,
    // the recorder's own writes, are not crossed), 0-3 a clock; the 6 value words; 4 latency histograms.
    // The line histograms (late 3D/2D lines by position) are off (#608: ~150 ALMs; NL = 2 restores them).
    generate if (DIAG != 0) begin : g_diag
        wire [13:0] xm_inc;
        nds_diag_xmem #(.N(7)) xm (.clk_mem(clk_mem), .clk_sys(clk_sys), .rst_sys(rst_sys),
            .ev_mem({diag_m_ev[2*NP], diag_m_ev[6], diag_m_ev[4:0]}), .inc(xm_inc));
        wire [3:0] hv; wire [15:0] hb;
        nds_diag_lat #(.MODE(0))           lt_tex  (.clk(clk_sys), .rst(rst_sys), .start(diag_t_start), .stop(diag_t_stop), .v(hv[0]), .bin(hb[3:0]));
        nds_diag_lat #(.MODE(2))           lt_vm   (.clk(clk_sys), .rst(rst_sys), .start(diag_m_start), .stop(diag_m_stop), .v(hv[1]), .bin(hb[7:4]));
        nds_diag_lat #(.MODE(1), .STEP(4)) lt_ps   (.clk(clk_sys), .rst(rst_sys), .start(diag_p_start), .stop(diag_p_stop), .v(hv[2]), .bin(hb[11:8]));
        nds_diag_lat #(.MODE(3))           lt_v2d  (.clk(clk_sys), .rst(rst_sys), .start(diag_v_start), .stop(diag_v_stop), .v(hv[3]), .bin(hb[15:12]));
        // the write-chain FIFO's high-water mark in the last frame; DS frames since boot (line 192 starts)
        reg [6:0] wf_max = 0, wf_held = 0;
        reg [31:0] dsf = 0;
        always @(posedge clk_sys) begin
            if (rst_sys) begin wf_max <= 0; wf_held <= 0; dsf <= 0; end
            else begin
                if (frame_pulse) begin wf_held <= wf_max; wf_max <= diag_i_wfifo_fill; end
                else if (diag_i_wfifo_fill > wf_max) wf_max <= diag_i_wfifo_fill;
                if (line_start && vcount == 9'd192) dsf <= dsf + 1'b1;
            end
        end
        // the build's options (header word 3; tools/ds/diag_log.py)
        localparam [31:0] CFG = {G3D_TL[3:0], G3D_TXD[3:0], 3'd0, G3D_NXB != 0, G3D_TCV2 != 0, G2D_MOSAIC != 0, WIFI != 0,
            2'd1, 0 != 0, 0 != 0, G3D_LOWER != 0, G3D_SHADOW != 0, G3D_EDGE != 0,
            G3D_ATEST != 0, G3D_FOG != 0, G3D_TOON != 0, G3D_AA != 0, CPU_FAST != 0, ARM7_CACHE != 0,
            NDS_DEBUG != 0, RING != 0, SOUND != 0, GPU3D != 0};
        nds_diag #(.NE(42), .N2(7), .NV(6), .NH(4), .NL(0), .SEC_EVERY(DIAG_SEC), .CONFIG(CFG)) rec (.clk(clk_sys), .rst(rst_sys),
            .frame(frame_pulse),
            .ev({diag_k_ev, diag_i_ev, diag_d_ev, diag_c_ev, diag_g_ev, diag_r_ev}), .ev2(xm_inc),
            .val({32'd0, dsf, diag_d_bgmax, diag_i_underruns, diag_g_used, 9'd0, wf_held, diag_g_val, diag_r_val}),
            .h_v(hv), .h_bin(hb),
            .l_v(1'b0), .l_line(9'd0),
            .w_req(diag_w_req), .w_addr(diag_w_addr), .w_data(diag_w_data), .w_ack(diag_w_ack));
    end else begin : g_nodiag
        assign diag_w_req = 1'b0; assign diag_w_addr = 24'd0; assign diag_w_data = 32'd0;
    end endgenerate
endmodule
`default_nettype wire
