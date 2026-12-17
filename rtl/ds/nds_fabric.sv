// Bus fabric of the integrated DS system (docs/phase2-integration.md,
// "Bus fabric"). Everything the CPUs and DMA reach outside the ARM9's TCMs
// and caches and the ARM7's fast RAMs goes through here, one access at a
// time:
//   masters, highest priority first: DMA (both CPUs' channels, nds_sys),
//   the ARM9 bus (arm9_mem), the ARM7's slow path (nds_arm7_port), the
//   sound engine's sample fetches (ARM7 map, reads only)
//   targets, decoded per CPU map (melonDS NDS::ARM9Read32/ARM7Read32):
//     main RAM (external, through a 16-byte line buffer per master class),
//     shared WRAM, ARM7 WRAM, BIOS9, BIOS7, boot ROM (port B of their
//     RAMs), I/O (nds_io), palette and OAM (CPU copies here, writes also go
//     to the 2D engine), VRAM (nds_vram), the GBA slot (empty)
// Every master holds its request until ack; read data comes with ack.
// DMA halfwords: data in [15:0] both ways (sys_dma's convention).
//
// Main RAM: reads fetch the aligned 16 bytes into the requesting class's
// line buffer (ARM9, ARM7, DMA), so a cache-line fill (eight word reads) or
// sequential ARM7 fetches cost two or four external reads. Any write to
// main RAM invalidates the buffers holding its line.
module nds_fabric #(
    // 1: no OAM copy here: a CPU OAM read waits in S_GO for the 2D engine's OAM read port (oam_cre/oam_cgnt,
    // the word in oam_cq; nds_top OAM_SHARE); 0: the copy u_oamc
    parameter integer OAM_SHARE = 0,
    // 1: the boot ROM is in the external SRAM at byte 0x1E000 (loaded with the BIOS, nds_top BOOT_SRAM),
    // read-only like the BIOS; 0: the M10K boot ROM on port B (boot_q)
    parameter integer BOOT_SRAM = 0,
    parameter integer MR_BLOCK = 0,     // 1: the ARM9's 32-byte main-RAM blocks (a9_n8; docs/phase2-integration.md, burst path)
    parameter integer A7_FIRST = 1,     // 1: an ARM7 main-RAM request goes before an ARM9 one (DS, hwref run 30; ds-rules)
    // 1: an ARM7 request goes before an ARM9 DMA unit. On the DS the ARM7's I/O
    // is on the ARM7's own bus, which ARM9 DMA never holds, and on main RAM the
    // ARM7 side has priority over the ARM9 side (A7_FIRST, hwref run 30), where
    // ARM9 DMA is. Without this a long ARM9 DMA held the ARM7 off its registers
    // and main RAM for up to 300K clocks (gsdd-title). ARM7 DMA still goes
    // first, as it owns the ARM7's bus
    parameter integer A7_IO = 0,
    // 1: a DMA unit (dm_unit) reads main RAM and writes dm_dst in one grant,
    // one ack (docs/phase2-integration.md "DMA_UNIT")
    parameter integer DMA_FAST = 0,
    // 1 (with DMA_FAST): while a unit's write waits for its target, the next
    // source quad is read into a second DMA line on the idle main-RAM port, as
    // the sound side path does (docs/phase2-integration.md "DMA read-ahead")
    parameter integer DMA_RA = 0,
    // DMA units start no closer than the DS's measured rate for their route
    // (0: no floor). In eighths of a clk_sys: the GX FIFO 80 (5.00 system
    // cycles a word, hwref run 35), other I/O and the GX command ports 34
    // (2.07-2.08, run 35), VRAM 51 (3.15, run 4), palette and OAM 52 (3.2,
    // run 4). Any nonzero value turns the table on
    parameter integer DMA_B8 = 0,       // 1 (with DMA_RA, MR_BLOCK): DMA lines of 32 bytes read as one PSRAM burst (~38 clk, not 2 x ~33)
    parameter integer DMA_PACE = 0,
    // the GX FIFO route's floor in eighths of a clk_sys. The DS's cost is per FIFO entry (run 37, ds-rules
    // row 52): 2.08 system cycles a word with 0-1 entries, 5.00 with 4 packed; 80 (10 clk) is the 4-entry
    // case; 34 (4.25 clk, as the I/O route) the 0-1-entry case, 98% of MKDS's GX DMA words (2% have 2)
    parameter integer DMA_PACE_GX = 80,
    // 1 (with DMA_FAST): a unit's word to the GX FIFO or a command port
    // (0x04000400-0x040005FF) is posted straight to the geometry engine
    // (dx_valid) instead of through nds_io: the unit is done once the engine
    // takes it, and an ARM9 access to 0x04000320-0x04000FFF waits until the
    // engine has the word (docs/phase2-integration.md "DMA GX posting")
    parameter integer DMA_GX = 0,
    // 1 (with MR_BLOCK and nds_psram CWF): an ARM9 line fill asks main RAM for its line from the missed word (the
    // burst wraps at the line's end); a DMA line still starts at its word 0, aligned here (nds_psram no longer aligns)
    parameter integer A9_CWF = 0,
    // 1: a DMA's single-word write to main RAM is posted: acked from S_GO, its word goes to main RAM on the idle port
    // (pw); every main-RAM access, the sound side path and the read-ahead wait while it's pending (VRAM->main units
    // waited ~4.3 clk for mr_ack; docs DMA route overheads)
    parameter integer DMA_PW = 0,
    // 1: a palette or OAM write ends in S_DONE straight from S_GO (pal_we/oam_we are S_GO's); S_RAM is for reads
    parameter integer PO_WD = 0,
    // DMA_IOF bit 0: a DMA unit's I/O write is acked (dm_ack) with io_ack in S_WAIT and goes back to S_IDLE, without
    // S_DONE; bit 1: a DMA unit's posted GX-port write (DMA_GX) the same with dx_ready in S_GO. main->I/O units took
    // 6 clk_sys (3.00 system cycles, the DS's 2.07; GX command port 3.00 vs 2.08). io_ack is nds_io's register
    parameter integer DMA_IOF = 0,
    // GX_REL: an ARM9 access waiting on the geometry engine gives the bus to another master that asks, so only the
    // ARM9 waits (GBATEK: a full GX FIFO pauses the ARM9; melonDS stalls only the CPU; ds-rules R395, GBATEK-derived,
    // unmeasured). Two waits:
    //  - in S_GO: its posted GX-port write while the engine's port is not ready, or a 3D-register access held by
    //    gx_hold behind a posted word (nothing sent yet: back to S_IDLE, the ARM9 granted again later);
    //  - in S_WAIT: its read of the engine's register file (0x620-0x6A3: test results, clip and vector matrices),
    //    which waits until the engine has run every entry the timing model executed (gpu3d_geom; 63-90K clk at the
    //    start of NSMB's new-game intro frames, which kept DMA1's HBlank scroll table ~17 lines late). The read is
    //    parked (pk): the machine goes on, nds_io keeps the answer apart from io_ack (gx_park, gxp_done) and the
    //    ARM9 gets it with a9_ack in whatever state the machine is; until then the ARM9 is not granted and any other
    //    access to the 3D block (0x320-0x7FF) waits in S_GO.
    // 0: the machine holds the bus for the whole wait (as before)
    parameter integer GX_REL = 1,
    // SN_FIRST: the sound unit's memory access is granted before every other master's, DMA included. On the DS the
    // SPU fetches on the ARM7 bus ahead of the CPU (R280: +3.9 % on the ARM7's own accesses) and an ARM9 DMA never
    // holds it; here one fabric serves every master, and a DMA was granted before sound: Golden Sun's title DMA
    // from LCDC VRAM to main RAM (0x0686xxxx -> 0x0218xxxx) kept one sound read waiting > 65K clk, 30+ steps of
    // 2,048, so steps went late and the output buzzed (CAP50). Sound asks one word at a time, a few hundred
    // thousand words a second at most, so the others lose little. 0: DMA first (as before)
    parameter integer SN_FIRST = 1,
    // DMA_PMM (clk_sys, 0 off, <= 63): a DMA's main->main read is granted no sooner than DMA_PMM clocks after the
    // last one (the DS's 18 system cycles a word, unitmem DMAMM: 36; the core took 7.62). Only that read waits;
    // its write and the other masters are not held, and the DMA's own CPU stays out as in DMA_PACE's gap
    parameter integer DMA_PMM = 0,
    // DMA_UALL (with DMA_FAST; plan-next 16.15): every unit sys_dma marks (UALL: 16-bit too, and sources other than
    // main RAM) is read and written in one grant: a read that ends in S_DONE hands over to the unit's write there
    // (16-bit: the half read, both lanes; the destination's half enabled) and dm_ack comes once, with the write.
    // The 32-bit main-RAM units keep their earlier handoffs (a line hit in S_GO, the fill's last beat). 0: as before
    parameter integer DMA_UALL = 0
) (
    input  logic        clk,
    input  logic        rst,
    input  logic [1:0]  wramcnt,
    input  logic        pb_busy,        // the ARM7 data side has the RAMs' port B this cycle
    // DMA (nds_sys)
    input  logic        dm_req,
    input  logic        dm_we,
    input  logic        dm_cpu,
    input  logic        dm_size32,
    input  logic [31:0] dm_addr,
    input  logic [31:0] dm_src,             // sys_dma's source register: dm_addr whenever !dm_we (the hit test's address)
    input  logic        dm_unit,            // DMA_FAST: dm_addr (main RAM) is read and the word written to dm_dst
    input  logic        dm_more,            // DMA_RA: the run goes past this unit's quad
    input  logic [31:0] dm_dst,
    output logic        dx_valid,           // DMA_GX: io_addr/io_wdata to the geometry engine
    input  logic        dx_ready,
    input  logic        dx_idle,            // DMA_GX: no posted word waits in the engine's port
    input  logic [31:0] dm_wdata,
    output logic        dm_ack,
    output logic [31:0] dm_rdata,
    // ARM9 bus (arm9_mem)
    input  logic        a9_req,
    input  logic        a9_we,
    input  logic [31:0] a9_addr,
    input  logic [3:0]  a9_be,
    input  logic [3:0]  a9_tmr,             // the ARM9's request writes its timer n (one-hot, a register: cpu_domain b9_tmr)
    input  logic [31:0] a9_wdata,
    output logic        a9_ack,
    output logic [31:0] a9_rdata,
    // MR_BLOCK: a9_n8 asks for the 32-byte line of a9_addr. A read returns
    // words 0..7 on a9_rvalid (a9_ack with the last), from any target: main
    // RAM as one block, anything else (BIOS, WRAM, VRAM, ...: arm9_mem's
    // fills are n8 wherever the line is cached) as 8 single reads. A write
    // (main RAM only) takes a word per a9_wnext pulse (a9_wdata shows the
    // next one the cycle after) and acks with the eighth
    input  logic        a9_n8,
    output logic        a9_rvalid,
    output logic        a9_wnext,
    // ARM7 slow path (nds_arm7_port)
    input  logic        a7_req,
    input  logic        a7_we,
    input  logic [31:0] a7_addr,
    input  logic [3:0]  a7_be,
    input  logic [31:0] a7_wdata,
    output logic        a7_ack,
    output logic [31:0] a7_rdata,
    // sound sample fetches and capture writes (ARM7 map, words)
    input  logic        sn_req,
    input  logic        sn_we,
    input  logic [31:0] sn_addr,
    input  logic [31:0] sn_wdata,
    output logic        sn_ack,
    output logic [31:0] sn_rdata,
    // main RAM (external): request held until ack; reads return the four
    // words of the aligned 16 bytes on rvalid
    output logic        mr_req,
    output logic        mr_we,
    output logic [21:2] mr_addr,
    output logic [3:0]  mr_be,
    output logic [31:0] mr_wdata,
    input  logic        mr_ack,
    input  logic        mr_rvalid,
    input  logic [31:0] mr_rdata,
    // a 32-byte block (MR_BLOCK): a read returns its 8 words on rvalid; a
    // write takes mr_wdata on each mr_wnext pulse (8), then acks
    output logic        mr_n8,
    input  logic        mr_wnext,
    // shared WRAM, ARM7 WRAM, BIOS7, BIOS9 (0x1C000) in the external SRAM (nds_fr_arb; SRAM
    // byte addresses as nds_arm7_port lists them): request held until done
    output logic        fx_req,
    output logic        fx_we,
    output logic [17:2] fx_addr,
    output logic [3:0]  fx_be,
    output logic [31:0] fx_wdata,
    input  logic        fx_done,
    input  logic [31:0] fx_rdata,
    // RAM port B (address/write this cycle, data next cycle)
    output logic [10:0] boot_addr,
    input  logic [31:0] boot_q,
    output logic [31:0] ram_wdata,
    // I/O hub: one-cycle request, ack (with data) one or more cycles later
    output logic        io_cart_hit,
    output logic [2:0]  io_cart_reg,
    output logic        io_req,
    output logic        io_pre,     // io_req without the GX hold: for what only reads (the timers' visit), off g_busy's path
    output logic        io_tmr,     // io_pre on a timer (0x100-0x10F), from a register: the timers' visit (RC11 #2438: st.S_GO -> the timer RAM -1.68)
    output logic        io_cpu,
    output logic        io_we,
    output logic [3:0]  io_be,
    output logic [23:2] io_addr,
    output logic [31:0] io_wdata,
    input  logic        io_ack,
    input  logic [31:0] io_rdata,
    // GX_REL: the parked ARM9 read of the geometry engine's register file (nds_io)
    output logic        gx_park,    // a read is parked, or parks this clock: nds_io answers it on gxp_done, not io_ack
    input  logic        gxp_done,   // its answer (one clock), with gxp_rdata
    input  logic [31:0] gxp_rdata,
    // VRAM controller CPU port: request held until ack
    output logic        vr_req,
    output logic        vr_cpu,
    output logic        vr_dma,             // the VRAM request is a DMA's (nds_vram VR_PF)
    output logic        vr_we,
    output logic [23:2] vr_addr,
    output logic [3:0]  vr_be,
    output logic [31:0] vr_wdata,
    input  logic        vr_ack,
    input  logic [31:0] vr_rdata,
    // palette and OAM writes to the 2D engine (the OAM's CPU copy is kept
    // here; palette reads come from the 2D engine's copy 0, pal_cq: word
    // po_waddr, the clock after)
    input  logic [31:0] pal_cq,
    output logic        oam_cre,            // OAM_SHARE: the read of word po_waddr, held until oam_cgnt
    input  logic        oam_cgnt,
    input  logic [31:0] oam_cq,
    output logic        pal_we,
    output logic        oam_we,
    output logic [8:0]  po_waddr,
    output logic [31:0] po_wdata,
    output logic [3:0]  po_be,
    // write monitor (simulation traces): one pulse per completed write
    output logic        mon_we,
    output logic [1:0]  mon_master,     // 0 DMA, 1 ARM9, 2 ARM7, 3 sound
    output logic        mon_cpu,
    output logic [31:0] mon_addr,
    output logic [3:0]  mon_be,
    output logic [31:0] mon_wdata,
    // timer register writes, decoded on the grant edge from the request
    // being latched and so a register in the cycle the I/O request goes out
    // (S_GO): bit {cpu, index} for a write to 0x4000100 + 4 * index. The
    // same decode as nds_sys's (timing: #519, the address into the timers)
    output logic [7:0]  io_tmr_oh
);
    // ---------------------------------------------------------------- request
    typedef enum logic [3:0] {
        T_NONE, T_MAIN, T_SWRAM, T_WRAM7, T_BIOS9, T_BIOS7, T_BOOT, T_IO,
        T_PAL, T_OAM, T_VRAM, T_GBA
    } tgt_t;
    typedef enum logic [2:0] { S_IDLE, S_GO, S_RAM, S_MAIN, S_FILL, S_WAIT, S_DONE, S_FR } st_t;

    st_t         st;
    logic [1:0]  mst;           // master
    logic        cpu, we;
    logic [31:0] addr, wdata, rdata;
    logic [3:0]  be;
    tgt_t        tgt;
    logic [12:0] sw_a;          // shared WRAM word index for this map
    logic        sw_ok;

    // decode of the latched request
    always_comb begin
        tgt = T_NONE;
        sw_ok = 1'b1;
        sw_a = addr[14:2];
        // shared WRAM views (melonDS MapSharedWRAM)
        if (!cpu) case (wramcnt)
            2'd0: sw_a = addr[14:2];
            2'd1: sw_a = {1'b1, addr[13:2]};
            2'd2: sw_a = {1'b0, addr[13:2]};
            default: sw_ok = 1'b0;
        endcase else case (wramcnt)
            2'd0: sw_ok = 1'b0;
            2'd1: sw_a = {1'b0, addr[13:2]};
            2'd2: sw_a = {1'b1, addr[13:2]};
            default: sw_a = addr[14:2];
        endcase
        // (the BIOS's and the boot ROM's mirrors: the top bit or an all-zero region picks them, addr[15] which)
        if (!cpu) begin
            if (addr[31]) tgt = addr[15] ? T_BOOT : T_BIOS9;     // 0xFFFF0000, 0xFFFF8000-0xFFFF9FFF
            else case (addr[30:24])
                7'h02: tgt = T_MAIN;
                7'h03: tgt = sw_ok ? T_SWRAM : T_NONE;
                7'h04: tgt = T_IO;
                7'h05: tgt = T_PAL;
                7'h06: tgt = T_VRAM;
                7'h07: tgt = T_OAM;
                7'h08, 7'h09, 7'h0A: tgt = T_GBA;
                default: tgt = T_NONE;
            endcase
        end else begin
            case (addr[31:24])
                8'h00: tgt = addr[15] ? T_BOOT : T_BIOS7;        // 0x00000000-0x00003FFF, 0x00008000-0x00009FFF
                8'h02: tgt = T_MAIN;
                8'h03: tgt = (addr[23] || !sw_ok) ? T_WRAM7 : T_SWRAM;
                8'h04: tgt = T_IO;                         // 0x04800000 wifi: nds_io's D_WIFI
                8'h06: tgt = T_VRAM;
                8'h08, 8'h09, 8'h0A: tgt = T_GBA;
                default: tgt = T_NONE;
            endcase
        end
    end

    // byte writes by the ARM9 to palette, VRAM and OAM are ignored
    wire byte_w   = be == 4'b0001 || be == 4'b0010 || be == 4'b0100 || be == 4'b1000;
    wire drop_w9  = we && !cpu && mst != 2'd0 && byte_w && (tgt == T_PAL || tgt == T_OAM || tgt == T_VRAM);

    // ---------------------------------------------------------------- line buffers
    logic [1:0]   cls;           // 0 ARM9, 1 ARM7 and sound, 2 DMA (3: DMA_RA's second DMA line)
    logic         dsl;           // DMA_RA: the DMA's line is slot 3
    // BIT5 (DMA_RA with 32-byte lines): a DMA line sits in slot 2 + its address bit 5, so a unit's line and the
    // read-ahead's (the next one) are always in different slots and the slot needs no choosing: d3 is the source's bit 5,
    // the read-ahead's slot its own line's. Tags keep bits 21:6. Differs from the free choice only when DMA channels
    // that preempt each other use two lines with the same bit 5 (one more line fill; core-vs-ds R130 row)
    localparam bit BIT5 = DMA_RA != 0 && DMA_B8 != 0;
    assign cls = mst == 2'd0 ? {1'b1, dsl} : mst == 2'd1 ? 2'd0 : 2'd1;
    logic [3:0]   lb_v;
    logic [21:4]  lb_tag [4];
    // each line's tag against the latched address: the hit and the write
    // invalidations share these compares
    typedef enum logic [1:0] { SD_IDLE, SD_MAIN, SD_FILL, SD_ACK } sd_t;
    sd_t         sd_st;
    // SD owns the memory port and excludes foreground MAIN lookups
    // until its response has retired.
`ifdef FAB_CAPTURE_TAG_OWNER_MUT
    wire [21:4] tag_compare_addr = addr[21:4];
`else
    wire [21:4] tag_compare_addr = sd_st == SD_MAIN ? sn_addr[21:4] : addr[21:4];
`endif
    logic [3:0]   t_eq5, t_eq;
    always_comb for (int c = 0; c < 4; c++) begin
        t_eq5[c] = BIT5 && c >= 2 ? lb_tag[c][21:6] == tag_compare_addr[21:6] && tag_compare_addr[5] == (c == 3)
                                  : lb_tag[c][21:5] == tag_compare_addr[21:5];
        t_eq[c]  = t_eq5[c] && ((DMA_B8 != 0 && c >= 2) || lb_tag[c][4] == tag_compare_addr[4]);
    end
    wire          lb_hit = lb_v[cls] && t_eq[cls];
    logic [2:0]   fw;            // fill word (blocks: 0..7)
    logic         blk;           // the access is an ARM9 32-byte block
    logic [2:0]   bk;            // block write: words taken
    logic         rv9;           // block read: a word to the ARM9 this cycle
    // the lines' words in an MLAB at {class, word}: read with the address
    // being granted (S_IDLE), so a hit's word is there in S_GO
    logic [DMA_B8 != 0 ? 4 : 3:0] lb_ra;
    logic [31:0]  lb_q;
    logic [1:0]   g_cls;
    logic [1:0]   g_w;
    logic         ra_fill;       // DMA_RA: a read-ahead's words arriving
    // its slot (2 + ra_sl): the DMA line the unit isn't using. dsl keeps naming the other one while it runs: during a
    // read-ahead only DMA reads that hit go, and only the other line can hit (the read-ahead's is invalid until it
    // ends, and no fill can make it valid: a DMA fill writes slot 2 + dsl), so their d3 is dsl again
`ifdef FAB_RASL_MUT
    wire          ra_sl = dsl;                                  // (mutant: the unit's own line)
`else
    wire          ra_sl = BIT5 ? ra_q[5] : !dsl;
`endif
    // DMA_B8: the two DMA lines hold 32 bytes each, words {1, slot, word}; the others keep 16 at {0, 0, class, word}
    generate if (DMA_B8 != 0) begin : g_lb8
        gpu2d_mlab #(.W(32), .AW(5), .STYLE("M10K")) u_lb (.clk, .we((st == S_FILL && mr_rvalid && !blk) || (ra_fill && mr_rvalid)),
            .waddr({ra_fill || cls[1], ra_fill ? ra_sl : cls[1] && cls[0], ra_fill || cls[1] ? fw[2] : cls[0], fw[1:0]}), .wdata(mr_rdata),
            .raddr(lb_ra), .rdata(lb_q));
    end else begin : g_lb4
        gpu2d_mlab #(.W(32), .AW(4), .STYLE("MLAB")) u_lb (.clk, .we((st == S_FILL && mr_rvalid && !blk) || (ra_fill && mr_rvalid)),
            .waddr(ra_fill ? {1'b1, ra_sl, fw[1:0]} : {cls, fw[1:0]}), .wdata(mr_rdata),
            .raddr(lb_ra), .rdata(lb_q));
    end endgenerate

    // ---------------------------------------------------------------- CPU palette/OAM copies
    logic [31:0] pal_q, oam_q;
    wire po_w = (st == S_GO) && we && !drop_w9;
    assign pal_q = pal_cq;
    assign oam_cre = OAM_SHARE != 0 && st == S_GO && tgt == T_OAM && !we;
    generate if (OAM_SHARE == 0) begin : g_oamc
        nds_sdp_ram #(.AW(9)) u_oamc (.clk, .we((po_w && tgt == T_OAM) ? be : 4'd0), .waddr(addr[10:2]),
            .wdata(wdata), .raddr(addr[10:2]), .rdata(oam_q));
    end else begin : g_oams
        assign oam_q = oam_cq;
    end endgenerate
    assign pal_we   = po_w && tgt == T_PAL;
    assign oam_we   = po_w && tgt == T_OAM;
    assign po_waddr = addr[10:2];
    assign po_wdata = wdata;
    assign po_be    = be;

    // ---------------------------------------------------------------- RAM ports
    assign boot_addr  = addr[12:2];
    assign ram_wdata  = wdata;
    // SRAM: the target and address as S_GO found them (BIOS7 is read-only)
    assign fx_req   = st == S_FR;
    assign fx_we    = we && tgt_q != T_BIOS7 && tgt_q != T_BIOS9 && tgt_q != T_BOOT;
    assign fx_addr  = tgt_q == T_WRAM7 ? {2'b00, addr[15:2]} : tgt_q == T_SWRAM ? {3'b010, sw_a} :
                      tgt_q == T_BIOS9 ? {6'b011100, addr[11:2]} :
                      BOOT_SRAM != 0 && tgt_q == T_BOOT ? {5'b01111, addr[12:2]} : {4'b0110, addr[13:2]};
    assign fx_be    = be;
    assign fx_wdata = wdata;

    // ---------------------------------------------------------------- state machine
    // DMA first; the CPUs and sound take turns (the last one served goes
    // behind the others), so a CPU running from slow memory can't starve
    // the other
    logic [3:0] grant;
    // DMA_RA: the DMA's request is in slot 3 (else slot 2: a hit there, or a fill)
    // the read hit from the source register (dm_src), not dm_addr: a hit needs !dm_we, where sys_dma's dm_addr is its
    // source register, so this is the same function without sys_dma's state -> address mux in front of the tag compare
    // (rel15 #2718 1asR: est -> m_addr -> d3 -> grant -> the request registers' load enable -0.559 ns, 37 endpoints)
`ifdef FAB_DSRC_MUT
    wire [21:4] dm_qs = {dm_dst[21:5], DMA_B8 == 0 && dm_dst[4]};       // (mutant: the destination's tag)
`else
    wire [21:4] dm_qs = {dm_src[21:5], DMA_B8 == 0 && dm_src[4]};
`endif
    // (DMA_B8: the DMA lines' tag bit 4 is always 0, as dm_qs's and uq's: every write to slots 2/3 gives it 0, the
    // S_FILL tag's !d_line (cls 2/3 is mst 0) and the read-ahead's ra_q (uq_n's bit 4); so the compares leave it out
    // and the two flops go)
`ifdef FAB_TAG4_MUT
    wire d3s = DMA_RA != 0 && lb_v[3] && lb_tag[3][21:5] == dm_qs[21:5] && (DMA_B8 == 0 || lb_tag[3][4] == dm_src[4]);   // (mutant: bit 4 against the source's)
`else
    wire d3s = DMA_RA != 0 && lb_v[3] && lb_tag[3][21:5] == dm_qs[21:5] && (DMA_B8 != 0 || lb_tag[3][4] == dm_qs[4]);
`endif
    // A DMA write invalidates every matching line and never reads the
    // selected slot. Only a read needs the source comparison for slot 3.
`ifdef FAB_DMA_SLOT_MUT
    wire d3 = 1'b0;  // mutant: ignore a valid slot-3 source hit
`elsif FAB_BIT5_MUT
    wire d3 = BIT5 ? dm_src[4] : !dm_we && d3s;   // (mutant: the slot from bit 4)
`else
    wire d3 = BIT5 ? dm_src[5] : !dm_we && d3s;
`endif
    // (BIT5: each slot's compare against bits 21:6, the source's bit 5 picks the slot)
    wire dh2 = BIT5 ? lb_v[2] && lb_tag[2][21:6] == dm_qs[21:6] && !dm_src[5] : lb_v[2] && lb_tag[2][21:5] == dm_qs[21:5] && (DMA_B8 != 0 || lb_tag[2][4] == dm_qs[4]);
    wire dh3 = BIT5 ? lb_v[3] && lb_tag[3][21:6] == dm_qs[21:6] && dm_src[5] : d3s;
    wire dm_hit = !dm_we && dm_src[31:24] == 8'h02 && (dh2 || dh3);
    // synthesis translate_off
    always_ff @(posedge clk)
        if (!rst && dm_req && !dm_we && dm_src !== dm_addr)
            $display("nds_fabric: ERROR: a DMA read's dm_src %h is not dm_addr %h at %0t", dm_src, dm_addr, $time);
    // synthesis translate_on
    logic [1:0] last;
    localparam bit A9_TURN = SN_FIRST != 0 && A7_IO != 0 && DMA_PACE == 0 && DMA_PMM == 0;
    logic sd_busy;              // the side path below is serving the sound engine
    logic ra_busy;              // DMA_RA: a read-ahead has main RAM
    // DMA_PACE: clocks since the last unit started (saturating), and the
    // whole clocks the next one waits for: DMA_PACE/8, plus one when the
    // eighths carried over (52: 6, 7, 6, 7 ...)
    logic [3:0] pg, plim;
    logic [2:0] pfr;
    wire  pc_hold0 = DMA_PACE != 0 && pg < plim;
    logic [5:0] mg;                 // DMA_PMM: clocks since the last main->main read was granted (saturating)
    wire  mm_rd = !dm_cpu && !dm_we && dm_addr[31:24] == 8'h02 && dm_dst[31:24] == 8'h02;   // (ARM9 DMA: run 35)
    wire  pc_hold = pc_hold0 || (DMA_PMM != 0 && mm_rd && mg < 6'(DMA_PMM));
    logic [31:0] sd_rdata;
    // DMA_PACE gap (dm_req held off by the pace): the DMA's own CPU stays out
    wire pc_gap = dm_req && pc_hold;
    wire a9_g = a9_req && !(pc_gap && !dm_cpu) && !pk;
    wire a7_g = a7_req && !(pc_gap && dm_cpu);
    wire a7_first = A7_FIRST != 0 && a7_req && a9_req && a7_addr[31:24] == 8'h02 && a9_addr[31:24] == 8'h02;
    always_comb begin
        grant = 4'd0;
        if (sd_busy) ;
        // DMA_RA: during a read-ahead only a DMA read that hits a line goes
        // (it needs the line buffer, not the main-RAM port)
        else if (ra_busy) begin if (dm_req && dm_hit) grant[0] = !pc_hold; end
        // SN_FIRST (above): sound before DMA and both CPUs
`ifdef SN_FIRST_MUT
        else if (1'b0) ;                // mutant: sound waits behind DMA again
`else
        else if (SN_FIRST != 0 && sn_req) grant[3] = 1'b1;
`endif
        else if (A7_IO != 0 && a7_req && !(dm_req && dm_cpu)) grant[2] = 1'b1;
        // DMA_PACE: the gap between units delays only the DMA and its own CPU
        // (which waits for the whole DMA on the DS, ds-rules); sound and the
        // other CPU are granted in it (#867's freezes: sound waits of 7K clk)
        else if (dm_req && !pc_hold) grant[0] = 1'b1;
        // on the DS the ARM7 has main RAM first: its back-to-back loads keep the
        // ARM9's line fills out for as long as they last (run 30: 2,887 against
        // 44.9 cycles a fill), and the ARM7 hardly slows (1 %)
        // (SN_FIRST and A7_IO take sound and the ARM7 above, and without a pace the DMA goes there too: only the ARM9
        // reaches the turns, so the turn register isn't needed)
`ifdef FAB_TURN_MUT
        else if (A9_TURN) grant[1] = a9_req;                // (mutant: the parked ARM9 granted)
`else
        else if (A9_TURN) grant[1] = a9_g;
`endif
        else if (a7_first && a7_g) grant[2] = 1'b1;
        else case (last)
            2'd1:    if (a7_g) grant[2] = 1'b1; else if (sn_req) grant[3] = 1'b1; else if (a9_g) grant[1] = 1'b1;
            2'd2:    if (sn_req) grant[3] = 1'b1; else if (a9_g) grant[1] = 1'b1; else if (a7_g) grant[2] = 1'b1;
            default: if (a9_g) grant[1] = 1'b1; else if (a7_g) grant[2] = 1'b1; else if (sn_req) grant[3] = 1'b1;
        endcase
    end
    always_comb begin
        g_cls = grant[0] ? {1'b1, d3} : grant[1] ? 2'd0 : 2'd1;
        g_w   = grant[0] ? dm_addr[3:2] : grant[1] ? a9_addr[3:2] : grant[2] ? a7_addr[3:2] : sn_addr[3:2];
        if (DMA_B8 != 0) lb_ra = st == S_IDLE ? (grant[0] ? {1'b1, d3, dm_addr[4:2]} : {2'b00, g_cls[0], g_w})
                                              : (cls[1] ? {1'b1, cls[0], addr[4:2]} : {2'b00, cls[0], addr[3:2]});
        else lb_ra = st == S_IDLE ? {g_cls, g_w} : {cls, addr[3:2]};
    end

    logic done;                 // pulse in S_DONE
    wire [31:0] hw  = addr[1] ? {16'd0, rdata[31:16]} : {16'd0, rdata[15:0]};
    wire [15:0] lb_h = addr[1] ? lb_q[31:16] : lb_q[15:0];   // DMA_UALL: a 16-bit unit's half of the line word
    // DMA_FAST: the DMA unit in flight (its read first, then its write to
    // dm_dst: sys_dma holds it until the unit's ack, so it isn't copied)
    logic        u;
    logic        ura;           // DMA_RA: the unit's run continues past its quad
    wire         ugx = DMA_GX != 0 && dm_dst[27:24] == 4'h4 && dm_dst[12:9] == 4'd2;   // DMA_GX: the unit's destination is the GX FIFO or a command port
    logic        ugw;           // DMA_GX: S_GO is that unit's write (or, DMA_GX bit 1, the ARM9's)
    // DMA_GX bit 1: an ARM9 write to the GX FIFO or a command port (0x04000400-5FF) is posted the same way: S_GO hands
    // it to the engine's port (dx_valid) and the ARM9 is answered in S_DONE, without the I/O request and its io_ack
    // (#1591's kh-heavy: about 10 clocks a write before). Later ARM9 accesses to the 3D registers wait for it (gx_hold)
    wire         a9gx = (DMA_GX & 2) != 0 && a9_we && a9_addr[27:24] == 4'h4 && a9_addr[23:12] == 12'h000 && a9_addr[11:9] == 3'b010;
    wire         d_line = DMA_B8 != 0 && mst == 2'd0;                    // the access fills a 32-byte DMA line
    wire         f_this = d_line ? fw == addr[4:2] : fw[1:0] == addr[3:2];   // the fill's word is the access's
    wire [21:4]  uq_n = DMA_B8 != 0 ? {addr[21:5] + 17'd1, 1'b0} : addr[21:4] + 18'd1;   // the quad/line after this one
    logic        io_go2;        // the clock before was S_GO too, with this addr, be and wdata
    // (!u: a DMA_FAST unit's S_GO is its main RAM read, and a line-buffer hit reloads S_GO with the write's addr and
    // wdata; without it io_pre fired a clock after them, inside the SDC's 2-clock fabric multicycle)
    // (DMA_UALL: a unit's read of another target is an ordinary S_GO: only a main-RAM read's S_GO reloads)
    wire         u_rl = DMA_UALL != 0 ? u && tgt == T_MAIN : u;
    always_ff @(posedge clk) io_go2 <= st == S_GO && !u_rl;
    // DMA_GX: an ARM9 access to the 3D registers waits while a posted word does
    wire gx_hold = DMA_GX != 0 && !dx_idle && !cpu && !addr[12] && (addr[11:10] != 2'd0 || addr[9:5] >= 5'h19);
    logic [21:4] uq;            // DMA_RA: the quad after the unit's source
    // DMA_RA: the read-ahead's quad is uq. It took uq at its start and uq doesn't move while it runs: only a DMA read
    // that hits is granted then, and only the unit's own line (slot 2 + dsl, the line uq follows) can hit, so a unit's
    // handoff there sets uq to the same quad again (sys_dma: a unit reads main RAM at its source register)
`ifdef FAB_RAQ_MUT
    wire  [21:4] ra_q = uq_n;   // (mutant: the quad after the access in flight)
`else
    wire  [21:4] ra_q = uq;
`endif
    // DMA_RA: the read-ahead's state (its machine is below the sound side path)
    typedef enum logic [1:0] { RA_IDLE, RA_MAIN, RA_FILL } ra_t;
    ra_t ra_st;
    // (both DMA lines, slots 2 and 3, whichever the unit uses: the test is symmetric in dsl, so no slot muxes)
`ifdef FAB_RAHAS_MUT
    wire ra_has = (lb_v[2] && lb_tag[2] == uq) || (lb_v[3] && lb_tag[2] == uq);      // (mutant: slot 3 by slot 2's tag)
`else
    wire ra_has = BIT5 ? (uq[5] ? lb_v[3] && lb_tag[3][21:6] == uq[21:6] : lb_v[2] && lb_tag[2][21:6] == uq[21:6])
               : (lb_v[2] && lb_tag[2][21:5] == uq[21:5] && (DMA_B8 != 0 || lb_tag[2][4] == uq[4]))
               || (lb_v[3] && lb_tag[3][21:5] == uq[21:5] && (DMA_B8 != 0 || lb_tag[3][4] == uq[4]));
`endif
    wire ra_start = DMA_RA != 0 && ra_st == RA_IDLE && sd_st == SD_IDLE && !(DMA_PW != 0 && pw_v) && !(sn_req && sn_addr[31:24] == 8'h02)
                  && (st == S_WAIT || (st == S_GO && ugw && !dx_ready) || (st == S_IDLE && pc_gap && grant == 4'd0)) && mst == 2'd0 && ura && !ra_has;
    assign ra_busy = ra_st != RA_IDLE;
    assign ra_fill = ra_st == RA_FILL;
    logic io_sent;
    logic mr_sent;
    tgt_t tgt_q;
    // DMA_IOF: a DMA unit's I/O write answered in S_WAIT (with io_ack), its GX-port write in S_GO (with dx_ready)
    wire  iof_io = (DMA_IOF & 1) != 0 && st == S_WAIT && tgt_q == T_IO && io_ack && mst == 2'd0 && we;
    wire  iof_gx = (DMA_IOF & 2) != 0 && st == S_GO && tgt == T_IO && ugw && mst == 2'd0;
    // GX_REL (above): another master that would be granted, the ARM9's waits, the parked read
    logic pk;
    wire  g3_blk = addr[27:24] == 4'h4 && addr[23:12] == 12'h000 && addr[11:0] >= 12'h320;   // nds_io D_GX
    wire  g3_rf  = g3_blk && addr[11:0] >= 12'h620 && addr[11:0] < 12'h6A4;                  // the register-file reads
    wire  rel_other = (dm_req && !pc_hold) || a7_req || sn_req;
    wire  gx_wait = st == S_GO && mst == 2'd1 && tgt == T_IO && (ugw ? !dx_ready : gx_hold);
`ifdef GX_REL_MUT
    wire  pk_go = 1'b0;                         // mutant: the register-file read keeps the bus (the S_GO release stays)
`else
    wire  pk_go = GX_REL != 0 && st == S_WAIT && tgt_q == T_IO && mst == 2'd1 && !we && g3_rf && !io_ack && rel_other;
`endif
    wire  gx_rel = GX_REL != 0 && gx_wait && rel_other;
    wire  pk_hold = pk && !cpu && g3_blk;       // another access to the 3D block waits while a read is parked
    assign gx_park = pk || pk_go;
    always_ff @(posedge clk) pk <= !rst && (pk ? !gxp_done : pk_go);   // GX_REL: the parked read
    // a block read outside main RAM: its words one by one, through S_DONE
    wire  bl_word = blk && !we && tgt_q != T_MAIN;
    wire  bl_more = bl_word && addr[4:2] != 3'd7;

    // the timer write the grant latches (as S_IDLE below): the ARM9 brings its
    // own one-hot (a9_tmr, decoded where its write buffer is pushed: only the
    // write buffer's drain writes I/O), so its address mux never reaches
    // io_tmr_oh (#618/#649/#681: arm9_mem st -> io_tmr_oh, -1.689 ns); the
    // other masters are decoded here from their request
    logic [31:0] g_addr;
    logic        g_we, g_cpu;
    always_comb begin
        if (grant[0]) begin
            g_we = dm_we; g_cpu = dm_cpu; g_addr = dm_size32 ? {dm_addr[31:2], 2'b00} : {dm_addr[31:1], 1'b0};
        end else if (grant[2]) begin
            g_we = a7_we; g_cpu = 1'b1; g_addr = a7_addr;
        end else begin
            g_we = sn_we; g_cpu = 1'b1; g_addr = {sn_addr[31:2], 2'b00};
        end
    end
    wire [7:0] g_tmr = grant[1] ? {4'd0, a9_tmr}
                     : (g_we && g_addr[31:12] == 20'h04000 && g_addr[11:4] == 8'h10) ? 8'd1 << {g_cpu, g_addr[3:2]} : 8'd0;

    logic [7:0] tmr_p;                 // (the grant's decode, a clock before the I/O request's clock)
    always_ff @(posedge clk) begin
        io_tmr_oh <= tmr_p;
        tmr_p <= 8'd0;
        if (rst) begin
            st <= S_IDLE;
            last <= 2'd0;
            lb_v <= 4'd0;
            io_sent <= 1'b0;
            u <= 1'b0;
            ugw <= 1'b0;
            dsl <= 1'b0;
            ura <= 1'b0;
        end else case (st)
            S_IDLE: if (|grant) begin
                st <= S_GO;
                tmr_p <= g_tmr;
                if (!grant[0]) last <= grant[1] ? 2'd1 : grant[2] ? 2'd2 : 2'd3;
                if (!grant[1]) blk <= 1'b0;
                u <= DMA_FAST != 0 && grant[0] && dm_unit; 
                if (grant[0]) begin dsl <= d3; ura <= DMA_RA != 0 && dm_unit && dm_more; end
                ugw <= 1'b0;
                if (grant[0]) begin
                    mst <= 2'd0; cpu <= dm_cpu; we <= dm_we;
                    addr <= dm_size32 ? {dm_addr[31:2], 2'b00} : {dm_addr[31:1], 1'b0};
                    be <= dm_size32 ? 4'hF : dm_addr[1] ? 4'b1100 : 4'b0011;
                    wdata <= dm_size32 ? dm_wdata : {dm_wdata[15:0], dm_wdata[15:0]};
                end else if (grant[1]) begin
                    mst <= 2'd1; cpu <= 1'b0; we <= a9_we; addr <= a9_addr; be <= a9_be; wdata <= a9_wdata;
                    ugw <= a9gx;
                    blk <= MR_BLOCK != 0 && a9_n8;
                    if (MR_BLOCK != 0 && a9_n8) begin addr[4:0] <= {A9_CWF != 0 && !a9_we ? a9_addr[4:2] : 3'd0, 2'b00}; be <= 4'hF; end
                end else if (grant[2]) begin
                    mst <= 2'd2; cpu <= 1'b1; we <= a7_we; addr <= a7_addr; be <= a7_be; wdata <= a7_wdata;
                end else begin
                    mst <= 2'd3; cpu <= 1'b1; we <= sn_we; addr <= {sn_addr[31:2], 2'b00}; be <= 4'hF; wdata <= sn_wdata;
                end
            end
            S_GO: begin
                tgt_q <= tgt;   // (held while waiting for port B)
                if (gx_rel) st <= S_IDLE;  // GX_REL: the bus to the master asking; the ARM9 is granted again later
                else unique case (tgt)
                    T_MAIN: if (DMA_PW != 0 && pw_v) ;            // after the posted word
                    else if (pw_take) begin
                        for (int c = 0; c < 4; c++) if (t_eq[c]) lb_v[c] <= 1'b0;
                        st <= S_DONE;
                    end else begin
                        if (blk) begin
                            // both 16-byte halves leave the line buffers
                            if (we) for (int c = 0; c < 4; c++) if (t_eq5[c]) lb_v[c] <= 1'b0;
                            bk <= 3'd0;
                            st <= S_MAIN;
                        end else if (we) begin
                            for (int c = 0; c < 4; c++) if (t_eq[c]) lb_v[c] <= 1'b0;
                            st <= S_MAIN;
                        end else if (lb_hit) begin
                            rdata <= lb_q;
                            st <= S_DONE;
                            if (u) begin   // DMA_FAST: the unit's write, with the word just read (DMA_UALL: or its half)
                                uq <= uq_n; addr <= dm_dst; we <= 1'b1; ugw <= ugx; u <= 1'b0; st <= S_GO;
                                be <= DMA_UALL == 0 || dm_size32 ? 4'hF : dm_dst[1] ? 4'b1100 : 4'b0011;
`ifdef FAB_UALL_HALF_MUT
                                wdata <= DMA_UALL == 0 || dm_size32 ? lb_q : {lb_q[15:0], lb_q[15:0]};   // (mutant: the low half)
`else
                                wdata <= DMA_UALL == 0 || dm_size32 ? lb_q : {lb_h, lb_h};
`endif
                            end
                        end else begin
                            lb_v[cls] <= 1'b0;
                            st <= S_MAIN;
                        end
                    end
                    T_SWRAM, T_WRAM7: st <= drop_w9 ? S_DONE : S_FR;
                    T_BIOS7, T_BIOS9: st <= we ? S_DONE : S_FR;
                    T_BOOT: if (BOOT_SRAM != 0) st <= we ? S_DONE : S_FR;
                            else if (!pb_busy) st <= S_RAM;
                    T_PAL: st <= PO_WD != 0 && we ? S_DONE : S_RAM;
                    T_OAM: if (OAM_SHARE == 0 || we || oam_cgnt) st <= PO_WD != 0 && we ? S_DONE : S_RAM;
                    T_IO: if (ugw) begin if (dx_ready) st <= iof_gx ? S_IDLE : S_DONE; end     // DMA_GX: posted
                          else if (!gx_hold && !pk_hold && io_go2) st <= S_WAIT;
                    T_VRAM: st <= drop_w9 ? S_DONE : S_WAIT;
                    // the empty slot reads all ones, whichever CPU EXMEMCNT gives it (docs/ds-rules.md)
                    T_GBA: begin rdata <= 32'hFFFF_FFFF; st <= S_DONE; end
                    default: begin rdata <= 32'd0; st <= S_DONE; end
                endcase
            end
            S_RAM: begin
                unique case (tgt_q)
                    T_BOOT:  rdata <= boot_q;
                    T_PAL:   rdata <= pal_q;
                    default: rdata <= oam_q;
                endcase
                st <= S_DONE;
            end
            S_MAIN: begin
                if (blk && we && mr_wnext) bk <= bk + 3'd1;
                if (mr_ack) begin
                    if (we) st <= S_DONE;
                    else st <= S_FILL;                 // (fw cleared below)
                end
            end
            S_FILL: if (mr_rvalid && blk) begin
                rdata <= mr_rdata;
                if (fw == 3'd7) st <= S_DONE;
            end else if (mr_rvalid) begin
                if (f_this) rdata <= mr_rdata;
                if (d_line ? fw == 3'd7 : fw[1:0] == 2'd3) begin
                    lb_v[cls] <= 1'b1; lb_tag[cls] <= {addr[21:5], !d_line && addr[4]};
                    st <= S_DONE;
                    if (u && (DMA_UALL == 0 || dm_size32)) begin   // DMA_FAST: the unit's write (its word may be this beat)
                        uq <= uq_n; addr <= dm_dst; we <= 1'b1; be <= 4'hF; ugw <= ugx; u <= 1'b0; st <= S_GO;
                        wdata <= f_this ? mr_rdata : rdata;
                    end
                end
            end
            S_WAIT: begin
                if (tgt_q == T_IO) begin
                    if (pk_go) st <= S_IDLE;       // GX_REL: parked; nds_io answers it on gxp_done
                    else if (io_ack) begin rdata <= io_rdata; st <= iof_io ? S_IDLE : S_DONE; end
                end else if (vr_ack) begin rdata <= vr_rdata; st <= S_DONE; end
            end
            S_FR: if (fx_done) begin rdata <= fx_rdata; st <= S_DONE; end
            default:                         // S_DONE
                if (DMA_UALL != 0 && u) begin
                    // DMA_UALL: the unit's write, with the word or half just read (no ack for the read)
                    uq <= uq_n; we <= 1'b1; ugw <= ugx; u <= 1'b0; st <= S_GO;
                    addr <= dm_dst;
                    be <= dm_size32 ? 4'hF : dm_dst[1] ? 4'b1100 : 4'b0011;
`ifdef FAB_UALL_HALF_MUT
                    wdata <= dm_size32 ? rdata : {rdata[15:0], rdata[15:0]};   // (mutant: the low half)
`else
                    wdata <= dm_size32 ? rdata : {hw[15:0], hw[15:0]};
`endif
                end
                else if (bl_more) begin addr[4:2] <= addr[4:2] + 3'd1; st <= S_GO; end
                else st <= S_IDLE;
        endcase
        // DMA_RA: the read-ahead's line is invalid while it fills, then valid
        if (ra_start) lb_v[{1'b1, BIT5 ? ra_q[5] : !dsl}] <= 1'b0;
        if (ra_fill && mr_rvalid && fw == (DMA_B8 != 0 ? 3'd7 : 3'd3)) begin lb_v[{1'b1, ra_sl}] <= 1'b1; lb_tag[{1'b1, ra_sl}] <= ra_q; end
        // the sound side path's writes leave no stale line behind: they drop
        // every line (sound writes main RAM only for capture; a dropped line
        // is refilled, so data is unchanged, and four tag compares go)
        if (sd_st == SD_MAIN && mr_ack && sn_we)
            for (int c = 0; c < 4; c++) if (t_eq[c]) lb_v[c] <= 1'b0;
        // a write elsewhere to a line being filled leaves it invalid
        if (st == S_FILL && mr_rvalid && fw[1:0] == 2'd3) begin
            // (main RAM writes are serialised through this machine, so none
            // can land during a fill)
        end
    end

    // ---------------------------------------------------------------- sound side path
    // While the machine waits for an I/O or VRAM answer, the sound engine's
    // request to main RAM is served on the idle main-RAM port. (A CPU write
    // to VRAM can wait behind the 2D engine for hundreds of microseconds:
    // #107's log showed 457 late sound steps and a 300 us memory wait in
    // KH's movie, heard as an occasional buzz.) A CPU access to a
    // sound register waits for the engine, and the engine answers registers
    // only between channels, which can need its memory access: without this
    // the two waited for each other (NSMB in the SOUND build, frame 85).
    // Requests elsewhere (WRAM) still wait for the machine.
    // (also while a posted GX word waits for the geometry engine: DMA_GX's
    // backpressure held sound out for up to 6.9K clk in mkds-race)
    wire sd_start = sd_st == SD_IDLE && !ra_busy && !(DMA_PW != 0 && pw_v) && (st == S_WAIT || (st == S_GO && ugw && !dx_ready))
                  && sn_req && sn_addr[31:24] == 8'h02;
    assign sd_busy = sd_st != SD_IDLE;
    always_ff @(posedge clk) begin
        if (rst) sd_st <= SD_IDLE;
        else case (sd_st)
            SD_IDLE: if (sd_start) sd_st <= SD_MAIN;
            SD_MAIN: if (mr_ack) begin
                if (sn_we) sd_st <= SD_ACK;
                else sd_st <= SD_FILL;              // (fw cleared below)
            end
            SD_FILL: if (mr_rvalid) begin
                if (fw[1:0] == sn_addr[3:2]) sd_rdata <= mr_rdata;
                if (fw[1:0] == 2'd3) sd_st <= SD_ACK;
            end
            default: sd_st <= SD_IDLE;      // SD_ACK
        endcase
    end
    wire sd_on = sd_st == SD_MAIN || sd_st == SD_FILL;
    // fw counts the beats of the machine's fill (S_FILL), of the sound side path's (SD_FILL) and of the DMA
    // read-ahead's (RA_FILL): never two at once. The side path and the read-ahead start only while the machine waits
    // in S_WAIT (or S_GO on a posted GX word) and exclude each other; from there the machine reaches S_MAIN only
    // through a grant: none while the side path is busy, and during a read-ahead only a DMA read that hits a line,
    // which its S_GO answers from the line (sys_dma's read address is its source register, the hit test's). Each
    // fill clears it when its read is acked (S_MAIN / SD_MAIN / RA_MAIN); outside a fill nothing reads it (one
    // counter: sd_fw, ra_fw and their adders go)
    always_ff @(posedge clk)
`ifdef FAB_FWSD_MUT
        if (st == S_MAIN && mr_ack && !we || ra_st == RA_MAIN && mr_ack) fw <= 3'd0;   // (mutant: the side path's fill not cleared)
`elsif FAB_FWRA_MUT
        if (st == S_MAIN && mr_ack && !we || sd_st == SD_MAIN && mr_ack && !sn_we) fw <= 3'd0;   // (mutant: the read-ahead's fill not cleared)
`else
        if (mr_ack && (st == S_MAIN && !we || sd_st == SD_MAIN && !sn_we || ra_st == RA_MAIN)) fw <= 3'd0;
`endif
        else if (mr_rvalid && (st == S_FILL || sd_st == SD_FILL || ra_st == RA_FILL)) fw <= fw + 3'd1;

    // ---------------------------------------------------------------- DMA read-ahead (DMA_RA)
    // While a DMA unit's write waits for its target (I/O, the GX FIFO, VRAM),
    // the next source quad is read into the DMA line the unit isn't using, on
    // the idle main-RAM port; the next unit then hits it. Grants wait while it
    // runs (as for the sound side path), so no main-RAM write can pass it; the
    // sound side path goes first and doesn't start during it.
    always_ff @(posedge clk) begin
        if (rst) ra_st <= RA_IDLE;
        else case (ra_st)
            RA_IDLE: if (ra_start) begin
                ra_st <= RA_MAIN;
            end
            RA_MAIN: if (mr_ack) ra_st <= RA_FILL;  // (fw cleared above)
            default: if (mr_rvalid) begin           // RA_FILL
                if (fw == (DMA_B8 != 0 ? 3'd7 : 3'd3)) ra_st <= RA_IDLE;
            end
        endcase
    end
    wire ra_on = ra_st == RA_MAIN || ra_st == RA_FILL;

    // ---------------------------------------------------------------- DMA posted main-RAM write (DMA_PW)
    logic        pw_v;          // a posted word waits for (or is on) the main-RAM port
    logic [21:2] pw_a;
    logic [3:0]  pw_be;
    logic [31:0] pw_d;
    wire pw_take = DMA_PW != 0 && st == S_GO && tgt == T_MAIN && mst == 2'd0 && we && !blk && !pw_v
                 && sd_st == SD_IDLE && ra_st == RA_IDLE;
    wire pw_on = pw_v && sd_st == SD_IDLE && ra_st == RA_IDLE;
    always_ff @(posedge clk) begin
        if (rst) pw_v <= 1'b0;
        else if (pw_take) begin pw_v <= 1'b1; pw_a <= addr[21:2]; pw_be <= be; pw_d <= wdata; end
        else if (pw_on && mr_ack) pw_v <= 1'b0;
    end
`ifndef ALTERA_RESERVED_QIS
    always @(posedge clk) if (!rst && pw_v && mr_req && mr_ack && !(pw_on && mr_we && mr_addr == pw_a))
        $error("nds_fabric: main RAM served another request while a posted DMA word was pending (%m) at %0t", $time);
`endif

    // DMA_PACE: the floor between unit starts
    wire [6:0] pace = dm_dst[31:24] == 8'h04 ? (dm_dst[23:6] == 18'h00010 ? 7'(DMA_PACE_GX) : 7'd34)   // 0x04000400-43F: the GX FIFO
                    : dm_dst[31:24] == 8'h06 ? 7'd51 : 7'd52;
    always_ff @(posedge clk)
        if (rst || DMA_PMM == 0) mg <= 6'd63;     // (DMA_PMM)
        else if (st == S_IDLE && grant[0] && mm_rd) mg <= 6'd1;
        else if (mg != 6'd63) mg <= mg + 6'd1;
    always_ff @(posedge clk)
        if (rst || DMA_PACE == 0) begin pg <= 4'd15; plim <= 4'd0; pfr <= 3'd0; end
        else if (st == S_IDLE && grant[0] && dm_unit) begin
            pg <= 4'd1;
            pfr  <= pfr + 3'(pace & 7);
            plim <= 4'(pace >> 3) + 4'(({1'b0, pfr} + 4'(pace & 7)) >> 3);
        end else if (pg != 4'd15) pg <= pg + 4'd1;

    // I/O: one-cycle request on entry to S_WAIT
    // (pocket-now: the second clock of S_GO, so addr, be, wdata -> the I/O registers are 2-clock paths in the SDC;
    // #1322/#1323 addr -> sys_timers, rtc, powcnt1 -0.43 ns; known difference: an I/O access +1 clock)
    assign io_pre   = st == S_GO && tgt == T_IO && !ugw && io_go2;
    // io_tmr: io_pre && the timers' address (nds_sys d_tmr), registered a clock early. io_pre holds from S_GO's second clock
    // until it leaves to S_WAIT (!gx_hold && io_go2); u, ugw and the request don't change in S_GO. The register is here,
    // not in nds_sys, so the fabric's 2-clock request multicycle (build_ds.sh) doesn't cover its one-clock path.
    always_ff @(posedge clk)
        io_tmr <= !rst && st == S_GO && !u_rl && tgt == T_IO && !ugw && !(io_go2 && !gx_hold)
                  && addr[20:12] == 9'd0 && addr[11:4] == 8'h10;
    // synthesis translate_off
    always @(posedge clk)
        if (!rst && io_tmr != (io_pre && addr[20:12] == 9'd0 && addr[11:4] == 8'h10))
            $display("nds_fabric: ERROR: io_tmr %b differs from io_pre and the timer address at %0t", io_tmr, $time);
    // synthesis translate_on
`ifndef SYNTHESIS
    // the SDC's fabric multicycle (scripts/build_ds.sh): an I/O request a clock after addr, be, wdata, we or cpu changed
    logic [31:0] mc_addr, mc_wd;
    logic [3:0]  mc_be;
    logic        mc_we, mc_cpu;
    always_ff @(posedge clk) begin
        mc_addr <= addr; mc_wd <= wdata; mc_be <= be; mc_we <= we; mc_cpu <= cpu;
        if (!rst && io_pre && {mc_addr, mc_wd, mc_be, mc_we, mc_cpu} != {addr, wdata, be, we, cpu})
            $error("nds_fabric: io_pre a clock after its request changed (addr %08x was %08x, wdata %08x was %08x): the 2-clock fabric multicycle",
                   addr, mc_addr, wdata, mc_wd);
    end
`endif
    // Sample the stable request one edge before io_req, including a DMA
    // unit whose source phase replaced addr with its destination.
    wire [21:0] cart_word = addr[23:2];
`ifdef FAB_CART_ALIAS_MUT
    wire cart_data_word = cart_word == 22'h04_0003;
`else
    wire cart_data_word = cart_word == 22'h04_0004;
`endif
    wire cart_low_word = cart_word[21:3] == 19'h0000D && cart_word[2:0] != 3'd7;
    always_ff @(posedge clk) begin
        io_cart_hit <= !rst && (cart_data_word || cart_low_word);
        io_cart_reg <= cart_data_word ? 3'd4 : cart_word[2] ? 3'd5 : {1'b0, cart_word[1:0]};
    end
    assign io_req   = io_pre && !gx_hold && !pk_hold;
    assign dx_valid = st == S_GO && ugw && dx_ready;
    assign io_cpu   = cpu;
    assign io_we    = we;
    assign io_be    = be;
    assign io_addr  = addr[23:2];
    assign io_wdata = wdata;

    assign vr_req   = st == S_WAIT && tgt_q == T_VRAM;
    assign vr_cpu   = cpu;
    assign vr_dma   = mst == 2'd0;
    assign vr_we    = we;
    assign vr_addr  = addr[23:2];
    assign vr_be    = be;
    assign vr_wdata = wdata;

    // (DMA_PW: st never reaches S_MAIN while pw_v, so pw_on has the port to itself)
    wire pw_m = DMA_PW != 0 && pw_on;
    assign mr_req   = st == S_MAIN || sd_st == SD_MAIN || ra_st == RA_MAIN || pw_m;
    assign mr_we    = sd_on ? sn_we : pw_m || !ra_on && we;
    assign mr_addr  = sd_on ? sn_addr[21:2] : ra_on ? {ra_q, 2'b00} : pw_m ? pw_a : (A9_CWF != 0 && d_line && !we) ? {addr[21:5], 3'd0} : addr[21:2];
    assign mr_be    = sd_on || ra_on ? 4'hF : pw_m ? pw_be : be;
    assign mr_wdata = sd_on ? sn_wdata : pw_m ? pw_d : blk ? a9_wdata : wdata;
    assign mr_n8    = !sd_on && !pw_m && (DMA_B8 != 0 && ra_on || !ra_on && (blk || DMA_B8 != 0 && d_line && !we));
    assign a9_wnext = st == S_MAIN && blk && we && mr_wnext;
    always_ff @(posedge clk) rv9 <= st == S_FILL && blk && mr_rvalid;
    assign a9_rvalid = rv9 || (done && bl_word);

    // answers
    assign done     = st == S_DONE || iof_io || (iof_gx && dx_ready);
`ifdef FAB_UALL_ACK_MUT
    assign dm_ack   = done && mst == 2'd0;                                  // (mutant: the unit's read acks too)
`else
    assign dm_ack   = done && mst == 2'd0 && !(DMA_UALL != 0 && u);        // (DMA_UALL: a unit acks with its write)
`endif
    assign dm_rdata = be == 4'hF ? rdata : hw;
    assign a9_ack   = (done && mst == 2'd1 && !bl_more) || (pk && gxp_done);
    assign a9_rdata = pk && gxp_done ? gxp_rdata : rdata;
    assign a7_ack   = done && mst == 2'd2;
    assign a7_rdata = rdata;
    assign sn_ack   = (done && mst == 2'd3) || sd_st == SD_ACK;
    assign sn_rdata = sd_st == SD_ACK ? sd_rdata : rdata;

    wire   sd_mon     = sd_st == SD_ACK && sn_we;
    wire   bk_mon     = a9_wnext;                 // a block write's words, one by one
    assign mon_we     = (done && we && !blk) || sd_mon || bk_mon;
    assign mon_master = sd_mon ? 2'd3 : mst;
    assign mon_cpu    = sd_mon ? 1'b1 : cpu;
    assign mon_addr   = sd_mon ? {sn_addr[31:2], 2'b00} : bk_mon ? {addr[31:5], bk, 2'b00} : addr;
    assign mon_be     = sd_mon ? 4'hF : bk_mon ? 4'hF : be;
    assign mon_wdata  = sd_mon ? sn_wdata : bk_mon ? a9_wdata : wdata;
endmodule
