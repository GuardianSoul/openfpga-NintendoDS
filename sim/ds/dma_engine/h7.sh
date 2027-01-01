#!/bin/bash
# nds_fabric A7_BH: the ARM9 is held at most 6 clocks past a word of an ARM7 block store, whatever the ARM7, the DMA, sound and memory do. By induction
# from any state (Yosys), the card's parameters. Both planted bugs must be refuted: FAB_H7N_MUT (8aafd9cdb: held until the ARM7's next block store
# when the line goes out early) and FAB_H7_MUT (held for good).
set -uo pipefail; cd "$(dirname "$0")/../../.."
Y=${YOSYS:-build/tools/oss-cad-suite/bin/yosys}; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; rc=0
P=$(sed -n 's/^  080nds_fabric) echo "\(.*\)";;$/\1/p' sim/ds/dma_engine/eq.sh)
for x in DMA_VRP=7 DMA_IOF=5 DMA_WG=1 A9_WG=15 BLK_ST=63 DMA_UALL=1 DMA_PACE=95 DMA_PCR=24 RDZ=1 PWL=1 A7_CL=1 A7_BH=1; do P="$(tr ' ' '\n' <<< "$P" | grep -v "^${x%%=*}=" | tr '\n' ' ')$x"; done
sed 's/\$error(/$display(/' rtl/ds/nds_fabric.sv > "$T/f.sv"
one() { # name, 1: must hold, 0: must be refuted, define
    "$Y" -m slang -p "read_slang -DFAB_H7_PROOF $3 --top nds_fabric $(printf -- '-G %s ' $P) --allow-use-before-declare rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv $T/f.sv
hierarchy -top nds_fabric; proc; delete */t:\$print; flatten; opt -full; async2sync; chformal -lower; delete t:\$print t:\$check; memory -nomap; select -module nds_fabric; expose -evert t:\$mem_v2; select -clear; opt -full
setattr -set keep 1 t:\$assert; delete -output o:*; opt_clean -purge; stat; sat -tempinduct -prove-asserts -set rst 0 -set-init-zero -maxsteps 9 -verify" > "$T/$1.log" 2>&1
    if grep -q "Induction step proven: SUCCESS" "$T/$1.log"; then r=1; elif grep -qE "model found for (base case|induction)|SAT temporal induction proof finished - model found|Reached maximum number of time steps -> proof failed" "$T/$1.log"; then r=0; else r=x; tail -15 "$T/$1.log"; fi
    [ $r = "$2" ] && echo "$1: $([ $r = 1 ] && echo proven || echo 'refuted (caught)')" || { echo "$1: WRONG ($r)"; tail -4 "$T/$1.log"; exit 1; [ -n "${KEEP:-}" ] && cp "$T/$1.log" "$KEEP/"; }
}
(one hold 1 "") & a=$!; (one early 0 "-DFAB_H7N_MUT") & b=$!; (one forever 0 "-DFAB_H7_MUT") & c=$!; for x in $a $b $c; do wait $x || rc=1; done
[ $rc = 0 ] && echo "H7 PASS" || echo "H7 FAIL"; exit $rc
