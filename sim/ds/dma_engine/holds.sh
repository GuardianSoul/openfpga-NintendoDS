#!/bin/bash
# The other holds of nds_fabric's grant end by themselves (h7.sh: A7_BH's), by induction from any state (Yosys), the card's parameters:
#   h9 (A9_WG bit 2, a line of the ARM9's), at most 44 clocks; lk7, lk9 (SWPL, a SWP), at most 128;
#   turn (DMA_A7 bit 0): a unit of the ARM7's DMA waits for one access of the ARM9's at most, and never behind a turn nobody takes;
#   pc_gap (DMA_PACE, DMA_PMM, DMA_A7), at most GAP clocks beside those of the sound engine's fetches, which end 512 clocks after the last fetch began.
#   pk (GX_REL): a parked read always has its request at nds_io, unanswered: it ends with the geometry engine's answer (whose time is not proven here).
#   em (BLK_ST bit 5): the request made in S_GO is always a main RAM miss that nothing holds back; em_a9low: with the test of a9_addr[27:24] alone
#   (up to 33d3c57fb) the ARM9's bits 31:28 were the only way to break it. em_a7: the ARM7's line likewise (its port sends 0x10000000 up since NO_MIR). The line tags are registers here (memory_map), not free reads.
#   With it: a store answered in S_GO (e9) is one to OAM, a word posted to the geometry engine one to its port, by all the top address bits.
# Each has a planted bug that must be refuted.
# ONLY=dma: turn and pc_gap, one at a time; ONLY=turn; ONLY=em
set -uo pipefail; cd "$(dirname "$0")/../../.."
Y=${YOSYS:-build/tools/oss-cad-suite/bin/yosys}; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; rc=0
P=$(sed -n 's/^  080nds_fabric) echo "\(.*\)";;$/\1/p' sim/ds/dma_engine/eq.sh)
for x in DMA_VRP=7 DMA_IOF=5 DMA_WG=1 A9_WG=15 BLK_ST=63 DMA_UALL=1 DMA_PACE=95 DMA_PCR=24 RDZ=1 PWL=1 A7_CL=1 A7_BH=1 DMA_PMM=36 DMA_PMM16=32 DMA_PACE_GX=33 SN_FIRST=3 SWPL=1 GX_REL=1 DMA_A7=${A7:-3}; do P="$(tr ' ' '\n' <<< "$P" | grep -v "^${x%%=*}=" | tr '\n' ' ')$x"; done
sed 's/\$error(/$display(/' rtl/ds/nds_fabric.sv > "$T/f.sv"
one() { # name, 1: must hold, 0: must be refuted, define
    "$Y" -m slang -p "read_slang $3 --top nds_fabric $(printf -- '-G %s ' $P) --allow-use-before-declare rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv $T/f.sv
hierarchy -top nds_fabric; proc; delete */t:\$print; flatten; opt -full; async2sync; chformal -lower; delete t:\$print t:\$check; memory -nomap; ${TAGS:+memory_map */lb_tag;} select -module nds_fabric; expose -evert t:\$mem_v2; select -clear; opt -full
setattr -set keep 1 t:\$assert; delete -output o:*; opt_clean -purge; stat; sat -tempinduct -prove-asserts -set-assumes -set rst 0 -set-init-zero -maxsteps 9 -verify" > "$T/$1.log" 2>&1
    if grep -q "Induction step proven: SUCCESS" "$T/$1.log"; then r=1; elif grep -qE "model found for (base case|induction)|SAT temporal induction proof finished - model found|Reached maximum number of time steps -> proof failed" "$T/$1.log"; then r=0; else r=x; tail -15 "$T/$1.log"; fi
    [ $r = "$2" ] && echo "$1: $([ $r = 1 ] && echo proven || echo 'refuted (caught)')" || { echo "$1: WRONG ($r)"; tail -4 "$T/$1.log"; exit 1; [ -n "${KEEP:-}" ] && cp "$T/$1.log" "$KEEP/"; }
}
G=${GAP:-62}
[ "${ONLY:-em}" != em ] || { (A="-DFAB_EM_PROOF"; TAGS=1; one em 1 "$A"; one em_a9low 1 "$A -DFAB_EMA_MUT -DFAB_EM_A9LOW"; one em_addr 0 "$A -DFAB_EMA_MUT"; one em_a7 0 "$A -DFAB_EM7_MUT"; one em_hit 0 "$A -DFAB_EM_MUT"; one e9_addr 0 "$A -DFAB_E9A_MUT"; one gx_addr 0 "$A -DFAB_GXA_MUT") & f=$!; }
[ "${ONLY:-}" != em ] || { wait $f && echo "HOLDS PASS (em)"; exit; }
[ -n "${ONLY:-}" ] || { (one h9 1 "-DFAB_H9_PROOF"; one h9_c3bc 0 "-DFAB_H9_PROOF -DFAB_H9C_MUT") & a=$!
(one swp 1 "-DFAB_LK_PROOF"; one swp_mut 0 "-DFAB_LK_PROOF -DFAB_LKN_MUT") & b=$!
(one pk 1 "-DFAB_PK_PROOF"; one pk_mut 0 "-DFAB_PK_PROOF -DFAB_PKS_MUT") & e=$!; }
(one turn 1 "-DFAB_D7_PROOF"; one turn_kept 0 "-DFAB_D7_PROOF -DFAB_D7_MUT"; one turn_held 0 "-DFAB_D7_PROOF -DFAB_Y9_MUT") & d=$!
[ -z "${ONLY:-}" ] || wait $d
[ "${ONLY:-}" = turn ] || (one gap 1 "-DFAB_GAP_PROOF=$G"; one gap_mut 0 "-DFAB_GAP_PROOF=$G -DFAB_PGS_MUT") & c=$!
for x in ${f:-} ${a:-} ${b:-} ${e:-} ${c:-} $d; do wait $x || rc=1; done
[ $rc = 0 ] && echo "HOLDS PASS" || echo "HOLDS FAIL"; exit $rc
