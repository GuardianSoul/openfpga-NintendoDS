#!/bin/bash
# DMA_PMM 36 -> 0 (plan-next 18, the playability-first relax): the dma_engine bench (card parameters) against the new
# spec. New spec: a main->main DMA read is granted on the first clock the fabric and its main-RAM port are free (no
# 18-sys floor): mmwait 0 on both main_to_main rows. Every other route and correctness run is clock for clock what it
# was with DMA_PMM 36 (the same bench cycles and the same traffic hash), with 0 data errors.
# Mutants (sed on a copy of nds_fabric.sv, run with DMA_PMM 0), each must fail the check:
#   floor18: a floor of 18 clocks left on main->main      -> mmwait != 0
#   route:   a 36-clock floor on main->VRAM instead        -> main_to_vram differs from the old build
#   sim/ds/dma_engine/pmm_relax.sh [OUTDIR]     (default ${TMPDIR:-/tmp}/relax-a/pmm)
set -uo pipefail
cd "$(dirname "$0")/../../.."
O=${1:-${TMPDIR:-/tmp}/relax-a/pmm}; mkdir -p "$O"
R=sim/ds/dma_engine/run.sh
fields() { sed -E 's/  Pocket.*errors/ errors/; s/  DS +[0-9]+//'; }   # name, size, n, bench cycles, errors, trace, mmwait

OUT=$O PMM=36 $R old 0 3 > "$O/old.txt"
check() {   # check LOG: 0 = the new spec holds
    local log=$1 bad=0
    grep -q "DMA_ENGINE .* errors 0" "$log" || { echo "  data errors or no result"; bad=1; }
    diff <(grep -v main_to_main "$O/old.txt" | grep -E "^(ROUTE|CHECK)" | fields) \
         <(grep -v main_to_main "$log" | grep -E "^(ROUTE|CHECK)" | fields) > "$log.diff" \
        || { echo "  other routes differ from DMA_PMM 36:"; sed 's/^/    /' "$log.diff"; bad=1; }
    [ "$(grep -c '^ROUTE main_to_main .* mmwait 0$' "$log")" = 2 ] || { echo "  main->main waited with the port free:"; grep main_to_main "$log" | sed 's/^/    /'; bad=1; }
    return $bad
}
OUT=$O PMM=0 $R new 0 3 > "$O/new.txt"
echo "== new (DMA_PMM 0)"; grep main_to_main "$O/new.txt"
if check "$O/new.txt"; then echo "PASS: new spec (main->main unpaced, all other routes clock-identical to DMA_PMM 36)"; else echo "FAIL: new spec"; fail=1; fi

mut() {   # mut NAME OLD NEW [OLD NEW]
    local n=$1; shift; cp rtl/ds/nds_fabric.sv "$O/fab_$n.sv"
    while [ $# -ge 2 ]; do
        python3 -c "import sys; p,a,b=sys.argv[1:]; s=open(p).read(); assert s.count(a)==1, 'mutant not applied: '+a; open(p,'w').write(s.replace(a,b))" "$O/fab_$n.sv" "$1" "$2" || exit 2
        shift 2
    done
    OUT=$O PMM=0 FAB=$O/fab_$n.sv $R m_$n 0 3 > "$O/m_$n.txt"
    if check "$O/m_$n.txt" > "$O/m_$n.why"; then echo "mutant $n MISSED"; fail=1; else echo "mutant $n caught:"; cat "$O/m_$n.why"; fi
}
HOLD="wire  pc_hold = pc_hold0 || (DMA_PMM != 0 && mm_rd && mg < 6'(DMA_PMM));"
RST="if (rst || DMA_PMM == 0) mg <= 6'd63;"
mut floor18 "$HOLD" "wire  pc_hold = pc_hold0 || (mm_rd && mg < 6'd18);" "$RST" "if (rst) mg <= 6'd63;"
mut route "$HOLD" "wire  pc_hold = pc_hold0 || (mm_rd && mg < 6'd36);" "$RST" "if (rst) mg <= 6'd63;" \
    "dm_dst[31:24] == 8'h02;   // (ARM9 DMA: run 35)" "dm_dst[31:24] == 8'h06;   // (ARM9 DMA: run 35)"
exit ${fail:-0}
