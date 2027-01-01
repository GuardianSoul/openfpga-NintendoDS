#!/bin/bash
# sim/ds/dma_engine/eq.sh OLD_ROOT [MUTANT]   sys_dma, nds_fabric and nds_vram at the card's parameters with the DMA bundle's
# at their defaults (off) are the version in OLD_ROOT (git archive REV rtl | tar x), by induction (Yosys, one thread each,
# in parallel; MODS names them, nds_psram only there). New outputs and inputs (m_pair, dm_pair, c_wack, vr_wack, vr_wpost) are left out: nds_top ties or ignores
# them; SAMEPORTS=1: OLD_ROOT has every port. A mutant define (e.g. DMA_REM1_MUT for sys_dma) must leave unproven cells.
set -uo pipefail
cd "$(dirname "$0")/../../.."
Y=build/tools/oss-cad-suite/bin/yosys
old=$1; mut=${2:-}; O=build/dma-eq${mut:+-$mut}; mkdir -p "$O"
# SET=b15: every parameter as elaborated for the card at 84dede718 (0.6.0's b15), the ARM9's core and memory unit too.
# SET=080: as elaborated for the card at 8b0f6612c (NDSPlay080).
# SET=060: the parameters of 0.6.0's final source (claude/rel060-src) and only the ports added after it
par() { case ${SET:-}$1 in    # (nds_top's values on the card)
  b15nds_fabric) echo "OAM_SHARE=1 BOOT_SRAM=1 MR_BLOCK=1 A9_BW=0 A7_FIRST=0 A7_IO=1 DMA_FAST=1 DMA_RA=1 DMA_B8=1 DMA_B16=1 DMA_PACE=0 DMA_PCR=0 DMA_PACE_GX=34 DMA_GX=3 A9_CWF=1 DMA_PW=1 PO_WD=1 GSEL=1 UGO=1 IOHQ=1 ACKQ=1 DMA_IOF=1 SS_Q=1 SQ_T=1 GX_REL=1 SN_FIRST=1 DMA_PMM=0 DMA_PMM16=0 DMA_RAW=1 DMA_VRP=0 DMA_UALL=0 CHEATS=1 GBA_SLOT=1 RA_ADD1=1 SQ_M10K=0 PWSD=1";;
  b15nds_vram) echo "CAP_CHAIN=1 CAP_DB=0 G2D_CWF=0 VR_POST=1 VR_RDB=1 VR_PASS=1 VR_WB=1 VR_CWF=1 VR_HIT=0 VR_YIELD=1 VR_PDRAIN=1 PDW=9 VR_PF=1 VR_PFS=1 VR_EP=0 VR_PFR=0 VR_PH=1 RB_M10K=1 VR_WBQ=16 VR_HITB=1 VR_HPAIR=1 WQ_FE=1 VRQ=1 VR_RFIX=3 VR_BF=4 VR_HB=1 VR_GSPL=1";;
  b15sys_dma) echo "FAST=1 FILL1=1 UALL=0 PAIR=0 HBA=0";;
  b15arm9_core) echo "BLK1=3 BB=1 MULH=1 REQ1=1 TMX=1 BLT=1 OHB=1";;
  b15arm9_mem) echo "RESET_CTRL=120 WAYS=2 IWAYS=4 BURST=1 SLOW=1 A9C_RETURN=1 EVB=1 EVBW=0 EARLYD=1 XD=1 XI=1 I_HINT=1 OPT=1711268835 RDP=7 PACE=0 CMOK=1 REQ1=1 RBS=1 TMX=1 RMK=1 SBF=1 FTG=1 ITAG_ECLK=1";;
  080nds_fabric) echo "OAM_SHARE=1 BOOT_SRAM=1 MR_BLOCK=1 A9_BW=0 A7_FIRST=0 A7_IO=1 DMA_FAST=1 DMA_RA=1 DMA_B8=1 DMA_B16=1 DMA_PACE=0 DMA_PCR=0 DMA_PACE_GX=34 DMA_GX=3 A9_CWF=1 DMA_PW=1 PO_WD=1 GSEL=1 UGO=1 IOHQ=1 ACKQ=1 DMA_IOF=1 SS_Q=1 SQ_T=1 GX_REL=1 SN_FIRST=1 DMA_PMM=0 DMA_PMM16=0 DMA_RAW=1 DMA_VRP=0 DMA_UALL=0 CHEATS=1 GBA_SLOT=1 RA_ADD1=1 SQ_M10K=0 PWSD=1 SS_FRO=1 UGA=1 FQ3=1";;
  080nds_vram) echo "CAP_CHAIN=1 CAP_DB=0 G2D_CWF=0 VR_POST=1 VR_RDB=1 VR_PASS=1 VR_WB=1 VR_CWF=1 VR_HIT=0 VR_YIELD=1 VR_PDRAIN=1 PDW=9 VR_PF=1 VR_PFS=1 VR_EP=0 VR_PFR=0 VR_PH=1 RB_M10K=1 VR_WBQ=16 VR_HITB=1 VR_HPAIR=1 WQ_FE=1 VRQ=1 VR_RFIX=3 VR_BF=4 VR_HB=1 VR_GSPL=1";;
  080sys_dma) echo "FAST=1 FILL1=1 UALL=0 PAIR=0 HBA=0 RDL=1";;
  080arm9_core) echo "BLK1=3 BB=1 MULH=1 REQ1=1 TMX=1 BLT=1 OHB=1 VIS=1 ROT=1 FLR=1 BAE=1 SPS=1 RSC=1 TLX=0 BRL=1 BTG=1 SLC=1";;
  080arm9_mem) echo "RESET_CTRL=120 WAYS=2 IWAYS=4 BURST=1 SLOW=1 A9C_RETURN=1 EVB=1 EVBW=0 EARLYD=1 XD=1 XI=1 I_HINT=1 OPT=1711268835 RDP=7 PACE=0 CMOK=1 REQ1=1 RBS=1 TMX=1 RMK=1 SBF=1 FTG=1 ITAG_ECLK=1 WCB=1 STF=1 DOK=1 N8R=1 RG2=1 DE3=1";;
  060sys_dma) echo "FAST=1 FILL1=1";;
  060nds_fabric) echo "CHEATS=1 RA_ADD1=1 PWSD=1 DMA_B16=1 SS_Q=1 SQ_T=1 A9_CWF=1 MR_BLOCK=1 BOOT_SRAM=1 OAM_SHARE=1 A7_IO=1 DMA_FAST=1 DMA_RA=1 DMA_B8=1 DMA_RAW=1 DMA_PACE_GX=34 DMA_GX=3 DMA_PW=1 PO_WD=1 DMA_IOF=1 GX_REL=1 DMA_PMM=0 A7_FIRST=0 GBA_SLOT=1";;
  060nds_vram) echo "VR_GSPL=1 VR_PDRAIN=1 PDW=9 CAP_CHAIN=1 VR_POST=1 VR_RDB=1 VR_PASS=1 VR_WB=1 VR_WBQ=16 VR_HITB=1 VR_HPAIR=1 VR_CWF=1 VR_YIELD=1 VR_PF=1 VR_PFS=1 VR_PH=1 RB_M10K=1 VR_RFIX=3 VR_BF=4 WQ_FE=1 VR_HB=1";;
  sys_dma) echo "FAST=1 FILL1=1";;
  nds_fabric) echo "A9_CWF=1 MR_BLOCK=1 BOOT_SRAM=1 OAM_SHARE=1 A7_IO=1 DMA_FAST=1 DMA_RA=1 DMA_B8=1 DMA_GX=3 DMA_PW=1 PO_WD=1 DMA_IOF=1 GX_REL=1 DMA_PMM=0 SN_FIRST=1";;
  nds_vram) echo "CAP_CHAIN=1 VR_POST=1 VR_RDB=1 VR_PASS=1 VR_WB=1 VR_WBQ=16 VR_HITB=1 VR_HPAIR=1 VR_CWF=1 VR_YIELD=1 VR_PF=1 VR_PFS=1 VR_PH=1 RB_M10K=1 VR_RFIX=3 WQ_FE=1${VPAR:+ $VPAR}";;     # VPAR: more, both sides (e.g. "VR_PDRAIN=1 VR_EP=4 PDW=9")
  nds_psram) echo "B8=1 BW=1 BW_EARLY=1 STREAM=1 CWF=1 SBW=1";;
  esac | tr ' ' '\n' | sed 's/^/-G /' | tr '\n' ' '; }
newp() { case ${SET:-}$1 in
  080*) SET=b15 newp "$1";;
  b15sys_dma) SET=060 newp sys_dma;; b15nds_fabric) SET=060 newp nds_fabric;; b15nds_vram) SET=060 newp nds_vram;;
  b15arm9_core) printf '%s\n' "cd gate" "delete -input i_stl" "connect -set i_stl 1'0" "cd ..";;
  b15arm9_mem) echo "delete -port gate/i_stl";;
  060sys_dma) printf '%s\n' "delete -port gate/hb_run" "cd gate" "delete -input trig9_hbm" "connect -set trig9_hbm 1'0" "cd ..";;
  060nds_fabric) printf '%s\n' "delete -port gate/vr_n8" "delete -port gate/mr_w4" "cd gate" "delete -input vr_rv" "connect -set vr_rv 1'0" "cd ..";;
  060nds_vram) printf '%s\n' "delete -port gate/c_rv" "cd gate" "delete -input c_n8" "connect -set c_n8 1'0" "cd ..";;
    # the new ports: outputs dropped, inputs tied as with the parameters off
  sys_dma) printf '%s\n' "delete -port gate/m_pair" "delete -port gate/m_ln" "delete -port gate/hb_run" "cd gate" "delete -input trig9_hbm" "connect -set trig9_hbm 1'0" "cd ..";;
  nds_fabric) printf '%s\n' "delete -port gate/vr_n8" "cd gate" "delete -input vr_rv" "connect -set vr_rv 1'0" "cd .." "delete -port gate/vr_wpost" "delete -port gate/a9_pre" "delete -port gate/mr_n16" "cd gate" "delete -input dm_ln" "connect -set dm_ln 2'b00" "delete -input dm_pair" "delete -input vr_wack" "connect -set dm_pair 1'0" "connect -set vr_wack 1'0" "cd ..";;
  nds_psram) printf '%s\n' "cd gate" "delete -input s_n16" "connect -set s_n16 1'0" "cd ..";;
  nds_vram) [ -n "${SAMEP:-}" ] || echo "delete -port gate/c_wack"; printf '%s\n' "delete -port gate/c_rv" "cd gate" "delete -input c_n8" "connect -set c_n8 1'0" "cd .." "delete -port gate/vis_v" "delete -port gate/vis_cpu" "delete -port gate/vis_addr";; esac; }   # SAMEP=1: the old version has the new ports
one() {
  local m=$1 f; case $m in sys_dma) f=rtl/sys/sys_dma.sv;; nds_psram) f=rtl/pocket/nds_psram.sv;; arm9_*) f=rtl/arm/$m.sv;; *) f=rtl/ds/$m.sv;; esac
  local dep="rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv rtl/sys/sys_ram.sv rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv"
  [ $m = nds_psram ] && dep="rtl/mem/psx_pq_psram.sv sim/phase1/sim_prims.sv"
  [ "${m#arm9_}" != "$m" ] && dep="rtl/arm/arm_pkg.sv rtl/arm/arm_mul.sv rtl/arm/arm_thumb.sv rtl/arm/arm9_ram.sv"
  local sl="read_slang -DSYNTHESIS --top $m $(par $m) --allow-use-before-declare"
  # (the ARM9's RAMs stay outside: same cells, same inputs on both sides)
  [ "${m#arm9_}" != "$m" ] && sl="$sl --blackboxed-module arm9_ram --blackboxed-module arm9_itag3"
  local tri=; [ $m = nds_psram ] && tri="tribuf -formal; chformal -remove; "      # (the chips' data pins)
  local pre="hierarchy -top $m; proc; delete */t:\$print */t:\$check; flatten; ${tri}opt -full; memory -nomap; memory_map; opt -full; async2sync; opt_clean -purge"
  [ "$m" = arm9_mem ] && pre="${pre/memory -nomap/memory -nomap -nordff}"      # (wb_rd stays a register, not folded into the write buffer's RAM)
  # (their pins as ports: what goes in is compared, what comes out is any value, the same on both sides)
  [ "$m" = arm9_mem ] && pre="$pre; expose -evert t:*arm9_ram* t:*arm9_itag3*; opt_clean -purge"
  # (the simulation checks' $error / $fatal, which the front end refuses, as $display)
  sed 's/\$error(/$display(/; s/\$fatal(1, /$display(/' "$old/$f" > "$O/$m.gold.sv"; sed 's/\$error(/$display(/; s/\$fatal(1, /$display(/' "$f" > "$O/$m.gate.sv"
  # (b_ev, declared for simulation only and read by fwd: Quartus, which defines no SYNTHESIS, has it)
  [ "$m" = arm9_core ] && perl -0pi -e "s/\`ifndef SYNTHESIS\n(  \/\/ simulation: b_v as E's.*?\n)\`endif\n/\$1/s or die" "$O/$m.gold.sv" "$O/$m.gate.sv"
  # (the write buffer's entries by name, so that they pair)
  [ "$m" = arm9_mem ] && EQM='generate for (genvar q = 0; q < 8; q++) begin : eqm (* keep *) wire [71:0] m = wb_m[q]; end endgenerate' perl -0pi -e 's/\nendmodule/\n$ENV{EQM}\nendmodule/' "$O/$m.gold.sv" "$O/$m.gate.sv"
  # (its read pointer keeps its name: with WBB off wb_ra is the same net, and the tool may keep that name alone)
  [ "$m" = arm9_mem ] && sed -i 's/^  logic \[2:0\]  wb_rp, wb_wp;/  (* keep *) logic [2:0]  wb_rp, wb_wp;/' "$O/$m.gold.sv" "$O/$m.gate.sv"
  # GOLD_ADD, GATE_ADD: text put before each side's endmodule (names for registers the two versions hold in other shapes)
  [ -n "${GOLD_ADD:-}" ] && GA="$GOLD_ADD" perl -0pi -e 's/\nendmodule/\n$ENV{GA}\nendmodule/' "$O/$m.gold.sv"; [ -n "${GATE_ADD:-}" ] && GA="$GATE_ADD" perl -0pi -e 's/\nendmodule/\n$ENV{GA}\nendmodule/' "$O/$m.gate.sv"
  cat > "$O/$m.ys" <<Y
plugin -i slang
$sl $(for d in $dep; do echo -n "$old/$d "; done) $O/$m.gold.sv
$pre
rename $m gold
design -stash gold
$sl ${mut:+-D$mut} $dep $O/$m.gate.sv
$pre
rename $m gate
$([ -n "${SAMEPORTS:-}" ] || newp $m)
opt -full
opt_clean -purge
design -stash gate
design -copy-from gold -as gold gold
design -copy-from gate -as gate gate
equiv_make gold gate eq
hierarchy -top eq
opt_clean
equiv_struct
equiv_simple -undef
equiv_struct
equiv_induct -undef
equiv_status
Y
  timeout 600 nice -n 10 $Y -q -l "$O/$m.log" "$O/$m.ys" > "$O/$m.out" 2>&1
  echo "$m: rc $? $(grep -hE "Found .*equiv|Of those|unproven|ERROR" "$O/$m.log" "$O/$m.out" | sort -u | head -4 | tr '\n' ' ')"
}
for m in ${MODS:-sys_dma nds_fabric nds_vram}; do one $m & done; wait
