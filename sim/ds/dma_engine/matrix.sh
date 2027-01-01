#!/bin/bash
# sim/ds/dma_engine/matrix.sh   the DMA bench over the bundle's steps, one build at a time (matrix.sh [NAME ...]).
# base: the 0.6.0 card; then DMA_UALL, + DMA_RAW, + DMA_VRP, + DMA_PACE; then the bundle's mutants (each must fail or miss its row)
set -uo pipefail
cd "$(dirname "$0")/../../.."
want=" $* "      # (names: only those)
r() { local t=$1; shift; [ "$want" = "  " ] || [[ "$want" == *" $t "* ]] || return 0; echo "== $t $(date +%T)"; env "${@:1:$#-1}" bash -c "sim/ds/dma_engine/run.sh $t ${!#}"; }
r base  X=0 "0 3"
r lbase LOAD=1 "0 3"                      # under the display's load: the 0.6.0 card, the bundle, + VR_PDRAIN
r lall  LOAD=1 RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 "1 3"
r lpdr  LOAD=1 PDR=1 RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 "1 3"
r uall  X=0 "1 3"
r uraw  RAW=1 "1 3"
r uvrp  RAW=1 VRP=1 "1 3"
r pace  RAW=1 VRP=1 PACE=1 "1 3"
r pair  RAW=1 VRP=1 PACE=1 PAIR=1 "1 3"
r all   RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 "1 3"
r ssq   RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 "1 3"
r pfr   RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 "1 3"
r full  RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 "1 3"
r lfull LOAD=1 RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 "1 3"
r lep   LOAD=1 RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 EP=4 "1 3"
r lep2  LOAD=2 RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 EP=4 "1 3"   # the same with only the 2D reads, only the writes
r lep3  LOAD=3 RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 EP=4 "1 3"
r allnp RAW=1 VRP=1 PAIR=1 IOF=5 "1 3"
r pairnp RAW=1 VRP=1 PAIR=1 "1 3"
[ "${MUT:-1}" = 1 ] || exit 0
r m_raw RAW=1 VRP=1 PACE=1 "1 3 FAB_RAW_MUT"
r m_vrp RAW=1 VRP=1 PACE=1 "1 3 FAB_VRP_MUT"
r m_p16 RAW=1 VRP=1 PACE=1 "1 3 FAB_PACE16_MUT"
r m_vm  RAW=1 VRP=1 PACE=1 "1 3 FAB_VMPACE_MUT"
r m_half RAW=1 VRP=1 PACE=1 "1 3 FAB_UALL_HALF_MUT"
r m_pdst RAW=1 VRP=1 PACE=1 PAIR=1 "1 3 DMA_PAIR_MUT"
r m_podd RAW=1 VRP=1 PACE=1 PAIR=1 "1 3 DMA_PAIR1_MUT"
r m_ppc RAW=1 VRP=1 PACE=1 PAIR=1 "1 3 FAB_PAIR_MUT"
r m_iof4 RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 "1 3 FAB_IOF4_MUT"
r m_pdone LOAD=1 RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 "1 3 VRAM_PDONE_MUT"
r m_ssq RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 "1 3 FAB_SSQ_FULL_MUT"
r m_pfr LOAD=1 RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 "1 3 VRAM_PFR_MUT"
r m_pcr RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 "1 3 FAB_PCR_MUT"
r m_epd LOAD=1 RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 EP=4 "1 3 VRAM_EPDONE_MUT"
r m_epr LOAD=1 RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 EP=4 "1 3 VRAM_EPR_MUT"
r b16   RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 EP=4 B16=1 "1 3"
r lb16  LOAD=1 RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 EP=4 B16=1 "1 3"
r m_b16h RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 EP=4 B16=1 "1 3 FAB_B16_HALF_MUT"
r ref056 SSQ=1 "0 3"                       # 0.6.0 without the save states' register copy: against TIMING.md's Pocket column (0.5.6)
r fep   RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 EP=4 "1 3"
r feps  RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 EP=4 MRS=24 "1 3"                   # main RAM behind the 3D store's reads, 32- and 64-byte read-ahead
r b16s  RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 EP=4 MRS=24 B16=1 "1 3"
# main RAM -> GX FIFO alone, step by step (Burnout's display lists): 0.6.0; the new port; + the fabric's read-ahead and hand-off
r gx0   GXONLY=1 GXP=1 "0 3"
r gx1   GXONLY=1 GXP=2 "0 3"                                      # GX_SKID2 + GX_NOGAP + GX_EFLOOR
r gx2   GXONLY=1 GXP=2 RAW=1 "0 3"                                # + DMA_RAW
r gx3   GXONLY=1 GXP=2 IOF=3 "0 3"                                # or DMA_IOF bit 1 (no S_DONE after a posted word)
r gx4   GXONLY=1 GXP=2 RAW=1 IOF=3 "0 3"
r gx5   GXONLY=1 GXP=2 RAW=1 IOF=3 B16=1 "0 3"
r gx6   GXONLY=1 GXP=2 RAW=1 IOF=3 B16=1 PACE=1 PCR=24 "0 3"
r gx7   GXONLY=1 GXP=2 RAW=1 IOF=5 PACE=1 PCR=24 "1 3"            # the DMA bundle's settings
r gx8   GXONLY=1 GXP=2 RAW=1 IOF=5 PACE=1 PCR=24 B16=1 "1 3"
r gx9   GXONLY=1 GXP=2 RAW=1 B16=1 "0 3"                          # the Burnout set without DMA_IOF bit 1
r m_gxh GXONLY=1 GXP=2 RAW=1 B16=1 "0 3 FAB_B16_HALF_MUT"
# the save path: both CPUs' register writes, then at once the save program's reads of the copies
r ss0   SSTEST=1 "0 3"
r ss1   SSTEST=1 SSQ=1 "0 3"
r m_sscpu  SSTEST=1 SSQ=1 "0 3 FAB_SSQ_MUT"
r m_ssord  SSTEST=1 SSQ=1 "0 3 FAB_SSQ_ORD_MUT"
r m_ssfull SSTEST=1 SSQ=1 "0 3 FAB_SSQ_FULL_MUT"
r m_sspush SSTEST=1 SSQ=1 "0 3 FAB_SSQ_PUSH_MUT"
# the 0.6.0 build's set: the six switches; with VR_PDRAIN and VR_EP 4 (captured lines) eight; idle rows and under the display's load
r c6    LOAD=1 RAW=1 B16=1 SSQ=1 GXP=2 "0 3"
r c8    LOAD=1 RAW=1 B16=1 SSQ=1 GXP=2 PDR=1 EP=4 "0 3"
r c8gx  GXONLY=1 GXP=2 RAW=1 B16=1 SSQ=1 PDR=1 EP=4 "0 3"
r c8ss  SSTEST=1 RAW=1 B16=1 SSQ=1 GXP=2 PDR=1 EP=4 "0 3"
r m_c8pd LOAD=1 RAW=1 B16=1 SSQ=1 GXP=2 PDR=1 EP=4 "0 3 VRAM_EPDONE_MUT"
r m_c8er LOAD=1 RAW=1 B16=1 SSQ=1 GXP=2 PDR=1 EP=4 "0 3 VRAM_EPR_MUT"
r c7    LOAD=1 RAW=1 B16=1 SSQ=1 GXP=2 PDR=1 "0 3"                # the six with VR_PDRAIN alone
r m_c7pd LOAD=1 RAW=1 B16=1 SSQ=1 GXP=2 PDR=1 "0 3 VRAM_PDEARLY_MUT"
r hbr   GXONLY=1 GXP=2 RAW=1 B16=1 SSQ=1 "0 3"                   # hb_run: two channels, HBlank mode ahead of a GX list
r m_hbr GXONLY=1 GXP=2 RAW=1 B16=1 SSQ=1 "0 3 DMA_HBR_MUT"
# main RAM writes gathered (DMA_WG) on the six: the routes; then random runs into main RAM with both CPUs around them
r wg    WG=1 RAW=1 B16=1 SSQ=1 GXP=2 "0 3"
r wgx   WGTEST=1 WG=1 RAW=1 B16=1 SSQ=1 GXP=2 "0 3"
r wgx0  WGTEST=1 RAW=1 B16=1 SSQ=1 GXP=2 "0 3"                   # (the test itself without it)
r wgf   WG=1 RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 "1 3"
r wgfx  WGTEST=1 WG=1 RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 "1 3"
r wgfx0 WGTEST=1 RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 "1 3"        # (the full set without DMA_WG)
r m_wgt WGTEST=1 WG=1 RAW=1 B16=1 SSQ=1 GXP=2 "0 3 FAB_WG_TAG_MUT"
r m_wgr WGTEST=1 WG=1 RAW=1 B16=1 SSQ=1 GXP=2 "0 3 FAB_WG_RA_MUT"
r m_wgh WGTEST=1 WG=1 RAW=1 B16=1 SSQ=1 GXP=2 "0 3 FAB_WG_HALF_MUT"
r m_wgs WGTEST=1 WG=1 RAW=1 B16=1 SSQ=1 GXP=2 "0 3 FAB_WG_SN_MUT"
r m_wgr2 WGTEST=1 WG=1 RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 "1 3 FAB_WG_RA_MUT"
r m_uasd WGTEST=1 RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 "1 3 FAB_UALL_SD_MUT"
r blk0  BLKTEST=1 RAW=1 B16=1 SSQ=1 GXP=2 "0 3"                    # (ARM9 block reads as they are)
r blk1  BLKTEST=1 BLK=1 RAW=1 B16=1 SSQ=1 GXP=2 "0 3"
r blk3  BLKTEST=1 BLK=3 RAW=1 B16=1 SSQ=1 GXP=2 "0 3"
r m_bso BLKTEST=1 BLK=3 RAW=1 B16=1 SSQ=1 GXP=2 "0 3 FAB_BSOAM_MUT"
r m_bsn BLKTEST=1 BLK=3 RAW=1 B16=1 SSQ=1 GXP=2 "0 3 VRAM_CBLKN_MUT"
r m_bsg BLKTEST=1 BLK=3 RAW=1 B16=1 SSQ=1 GXP=2 "0 3 VRAM_CBLKG_MUT"
r m_bsl BLKTEST=1 BLK=3 RAW=1 B16=1 SSQ=1 GXP=2 "0 3 VRAM_CBLKL_MUT"
r m_flp WG=1 RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 "1 3 FAB_FLPACE_MUT"     # (its rows: 1.51, not 3.0x)
r m_c6vis RAW=1 B16=1 SSQ=1 GXP=2 "0 3 VRAM_VIS_MUT"      # (vis_v at the ack)
# the ARM9's stores gathered (A9_WG, docs/results/dma-ds-rate-20261222 "The rows left"): random store runs, both CPUs, sound and DMA in
# the same lines, on the card's settings; then each planted bug (every one must fail)
K="WGTEST=1 GLC=207 SQT=1 RAW=1 B16=1 SSQ=1 PDR=1 GXP=2"
r a9w0  $K "0 3"                          # (the test itself without it)
r a9w1  $K A9WG=1 "0 3"
r a9w3  $K A9WG=3 "0 3"
r a9wd  $K A9WG=3 WG=1 "0 3"
r a9w7  $K A9WG=7 WG=1 "0 3"              # (a line of the ARM9 held to the DS's 23.0 cycles)
r a9wf  WGTEST=1 GLC=207 SQT=1 A9WG=3 WG=1 RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 BLK=3 "1 3"
for m in FAB_WG_TAG_MUT FAB_WG_SN_MUT FAB_WG_PRE_MUT FAB_A9WG_BE_MUT FAB_W4_HALF_MUT FAB_A9H_MUT; do r m_a9_$m $K A9WG=7 WG=1 "0 3 $m"; done
# (the read-ahead guard needs the full set: only the paced DMA leaves the ARM9 room to write just ahead of it)
r m_a9_FAB_WG_RA_MUT WGTEST=1 GLC=207 SQT=1 A9WG=3 WG=1 RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 BLK=3 "1 3 FAB_WG_RA_MUT"
r m_a9_FAB_WG_RA_MUTb WGTEST=1 GLC=207 SQT=1 A9WG=3 WG=1 RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 B16=1 GXP=2 BLK=3 "1 3 FAB_WG_RA_MUT"
r a9wfb WGTEST=1 GLC=207 SQT=1 A9WG=7 WG=1 RAW=1 VRP=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 B16=1 GXP=2 BLK=3 "1 3"
# the ARM9's VRAM stores ended in S_GO (DMA_VRP bit 1): the card, the switch, with everything, then its planted bugs (each must fail)
V="VSTEST=1 GLC=207 SQT=1 RAW=1 B16=1 SSQ=1 PDR=1 GXP=2"
r vst0  $V "0 3"
r vst2  $V VRP=2 "0 3"
r vst3  VSTEST=1 GLC=207 SQT=1 WG=1 RAW=1 VRP=3 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 BLK=3 "1 3"
r m_vst $V VRP=2 "0 3 FAB_VRP_MUT"
r m_vsp $V VRP=2 "0 3 FAB_VPOST_MUT"
# the ship set (claude/dma-ship) at the card's settings: every route, under the display's load, the GX port, the block reads
S="GLC=207 SQT=1 WG=1 RAW=1 VRP=3 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 B16=1 GXP=2 BLK=3"
r ship  $S "1 3"
r shipl $S LOAD=1 "1 3"
r shipb $S BLKTEST=1 "1 3"
r ships $S SSTEST=1 "1 3"
r m_shipsq $S SSTEST=1 "1 3 FAB_SQT_MUT"
# claude/next-mem: 0.6.0's timing cuts on (TMQ), the set with DMA_VRP 1 and 5 (bit 2: the ARM9's VRAM reads a clock earlier); TMQ 2: 080's too
N="GLC=207 SQT=1 TMQ=2 WG=1 RAW=1 PACE=1 PAIR=1 IOF=5 SSQ=1 PFR=1 PDR=1 PCR=24 B16=1 GXP=2 BLK=3"
C="GLC=207 SQT=1 TMQ=2 RAW=1 B16=1 SSQ=1 PDR=1 GXP=2"
r nxc   $C LOAD=1 "0 3"                   # (0.6.0's own settings)
r nx    $N VRP=1 "1 3"
r nxl   $N VRP=5 LOAD=1 "1 3"
r nxb   $N VRP=5 BLKTEST=1 "1 3"
r nxs   $N VRP=5 SSTEST=1 "1 3"
r nxw   $N VRP=5 A9WG=7 WGTEST=1 "1 3"
r nxv0  $C VSTEST=1 "0 3"
r nxv4  $C VRP=4 VSTEST=1 "0 3"
r nxv5  $N VRP=5 VSTEST=1 "1 3"
r nxfix $N VRP=5 PMM=36 PACE=15 "1 3"            # the DS's time from a fixed main RAM address (PACE bit 3); m_nxfix must miss the six fix_to rows
r m_nxfix $N VRP=5 PMM=36 PACE=15 "1 3 FAB_FIXPACE_MUT"
r m_nxv $C VRP=4 VSTEST=1 "0 3 FAB_VRR_MUT"
r m_nxv2 $C VRP=4 VSTEST=1 "0 3 FAB_VRR2_MUT"
r m_nxu $N VRP=5 A9WG=7 WGTEST=1 "1 3 FAB_UGO_MUT"
r m_nxg $N VRP=5 "1 3 FAB_GSEL_MUT"
r m_nxa $N VRP=5 BLKTEST=1 "1 3 FAB_ACKQ_MUT"
r m_nxk $N VRP=5 BLKTEST=1 "1 3 FAB_CWF_MUT"
