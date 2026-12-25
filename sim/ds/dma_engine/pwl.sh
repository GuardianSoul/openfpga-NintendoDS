#!/bin/bash
# nds_fabric PWL: wherever pw_a, pw_g, pw_be and pw_own are read (pw_v) they hold what they hold without PWL. By induction from any state (Yosys), the card's
# parameters with the DMA set; the first state is the reset one (nothing waits), and no reset after it; the planted bug (FAB_PWA_MUT: one halfword gathered goes to the address on the bus) must be refuted.
set -uo pipefail; cd "$(dirname "$0")/../../.."
Y=${YOSYS:-build/tools/oss-cad-suite/bin/yosys}; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; rc=0
P=$(sed -n 's/^  080nds_fabric) echo "\(.*\)";;$/\1/p' sim/ds/dma_engine/eq.sh)
for x in DMA_VRP=5 DMA_IOF=5 DMA_WG=1 A9_WG=7 BLK_ST=3 DMA_UALL=1 DMA_PACE=1 DMA_PCR=24 RDZ=1 PWL=1; do P="$(tr ' ' '\n' <<< "$P" | grep -v "^${x%%=*}=" | tr '\n' ' ')$x"; done
sed 's/\$error(/$display(/' rtl/ds/nds_fabric.sv > "$T/f.sv"
one() { # name, 1: must hold, 0: must be refuted, define
    "$Y" -m slang -p "read_slang -DFAB_PWL_PROOF $3 --top nds_fabric $(printf -- '-G %s ' $P) --allow-use-before-declare rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv $T/f.sv
hierarchy -top nds_fabric; proc; delete */t:\$print; flatten; opt -full; async2sync; chformal -lower; delete t:\$print t:\$check; memory -nomap; select -module nds_fabric; expose -evert t:\$mem_v2; select -clear; opt -full
setattr -set keep 1 t:\$assert; delete o:*; opt_clean -purge; stat; sat -tempinduct -prove-asserts -set rst 0 -set-init-zero -maxsteps 3 -verify" > "$T/$1.log" 2>&1
    if grep -q "Induction step proven: SUCCESS" "$T/$1.log"; then r=1; elif grep -qE "model found for (base case|induction)|SAT temporal induction proof finished - model found|Reached maximum number of time steps -> proof failed" "$T/$1.log"; then r=0; else r=x; tail -15 "$T/$1.log"; fi
    [ $r = "$2" ] && echo "$1: $([ $r = 1 ] && echo proven || echo 'refuted (caught)')" || { echo "$1: WRONG ($r)"; rc=1; [ -n "${KEEP:-}" ] && cp "$T/$1.log" "$KEEP/"; }
}
one pwl 1 ""; one pwl-mut 0 "-DFAB_PWA_MUT"
[ $rc = 0 ] && echo "PWL PASS" || echo "PWL FAIL"; exit $rc
