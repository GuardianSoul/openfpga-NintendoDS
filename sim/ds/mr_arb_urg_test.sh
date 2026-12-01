#!/bin/sh
# plan-next §24 B: nds_mr_arb b_urg (tb_mr_arb_urg). Intact, in-order accesses for both clients at every setting;
# with urgency neither side waits through more than one grant to the other; with the fabric back to back and no
# urgency the store's writes starve (the base's rule, expected); the mutant (urgency ignored) must fail.
set -e
cd "$(dirname "$0")/../.."
V=${VERILATOR:-build/tools/oss-cad-suite/bin/verilator}
B=build/mr-arb-urg
mkdir -p $B
F="-Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC --top-module tb_mr_arb_urg"
nice -n 10 $V --binary --timing -j 4 $F --Mdir $B/ok rtl/ds/nds_mr_arb.sv sim/ds/tb_mr_arb_urg.sv > $B/ok.log 2>&1
sed 's/(!b_we || b_urg)/(!b_we)/' rtl/ds/nds_mr_arb.sv > $B/mut.sv
cmp -s rtl/ds/nds_mr_arb.sv $B/mut.sv && { echo "mutant not applied"; exit 1; }
nice -n 10 $V --binary --timing -j 4 $F --Mdir $B/mut $B/mut.sv sim/ds/tb_mr_arb_urg.sv > $B/mut.log 2>&1
fail=0
for sd in 1 2 3; do
    for c in "0 0" "0 1" "0 2" "1 1" "1 2"; do
        set -- $c; r=$($B/ok/Vtb_mr_arb_urg +heavy=$1 +urg=$2 +seed=$sd | grep -E '^(PASS|FAIL)'); echo "heavy $1 $r"
        case "$r" in PASS*) ;; *) fail=1;; esac
    done
    r=$($B/ok/Vtb_mr_arb_urg +heavy=1 +urg=0 +seed=$sd | grep -E '^(PASS|FAIL)'); echo "heavy 1 (base rule, store starves: expected) $r"
    case "$r" in *" b 0 accesses"*|*" b 1 accesses"*) ;; *) fail=1;; esac
    r=$($B/mut/Vtb_mr_arb_urg +heavy=1 +urg=2 +seed=$sd | grep -E '^(PASS|FAIL)'); echo "mutant (expected FAIL) $r"
    case "$r" in FAIL*) ;; *) fail=1;; esac
done
[ $fail = 0 ] && echo "MR ARB URG PASS" || { echo "MR ARB URG FAIL"; exit 1; }
