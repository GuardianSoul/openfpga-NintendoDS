#!/usr/bin/env bash
# nds_cart_scpu PART 1 (core_top_ds CART_PART): random reads, the scan's fields, save states while a block lands
# (scpu_eq.cpp --ss; on the measured link only: the fast host leaves no block half landed), and planted bugs. Two runs at a time. part_test.sh [REF]   (docs/results/cart-load-20261222)
set -uo pipefail
cd "$(dirname "$0")/../../.."
ref=${1:-b85869602}; o=build/part_test; mkdir -p "$o"; [ -n "${NO_BUILD:-}" ] || rm -rf "$o"/*
b() { [ -n "${NO_BUILD:-}" ] || OUT=$o/$1 BUILD_ONLY=1 JOBS=4 PART=1 VDEFS="${3:-}" MUTATE_FILE="${4:-}" MUTATE_EXPR="${5:-}" sim/pocket/scpu_eq/scpu_eq.sh "$ref" 1 1 "$2" || { echo "build $1 failed"; exit 1; }; }
b s24 24; b s12k 12288
run() { # name build args...
    local n=$1 d=$2; shift 2
    timeout 3000 "$o/$d/obj/Vtb_scpu_eq" --ref "$o/$d/ref.bin" --new "$o/$d/new.bin" --part 1 "$@" > "$o/$n.log" 2>&1
    echo "$n: $(grep -E '^(PASS|FAIL)' "$o/$n.log" || echo 'FAIL: no end') $(grep -E 'save states|fields|was there' "$o/$n.log" | tr '\n' ' ')" > "$o/$n.res"
}
export -f run; export o
{
for s in $(seq 1 8); do echo "run ss_link_$s s24 --seed $s --reads 1000 --link 1 --noref 1 --ss 3"; done
for s in $(seq 1 4); do echo "run ss_12k_$s s12k --seed $s --reads 1000 --link 1 --noref 1 --ss 3"; done
for s in $(seq 1 4); do echo "run rnd_fast_$s s24 --seed $s --reads 3000"; echo "run rnd_link_$s s24 --seed $s --reads 600 --link 1"; done
for s in 1 2 3 4; do echo "run scan_$s s12k --seed $s --reads 900 --link 1 --dsrom 1"; done
} | xargs -P ${PJ:-2} -d '\n' -I{} bash -c '{}'
cat "$o"/ss_*.res "$o"/rnd_*.res "$o"/scan_*.res | cut -c1-420
good=$(cat "$o"/ss_*.res "$o"/rnd_*.res "$o"/scan_*.res | grep -c ': PASS'); all=$(ls "$o"/ss_*.res "$o"/rnd_*.res "$o"/scan_*.res | wc -l)
[ "$good" = "$all" ] || { echo "part_test: $good/$all runs pass, planted bugs not run"; exit 1; }
b m_last 24 -DSCPU_PART_MUT; b m_err 24 -DSCPU_PART_ERR_MUT; b m_drv 24 -DSCPU_DRV_MUT; b m_end 24 -DSCPU_PART_END_MUT
b m_serv 24 "" rtl/pocket/nds_cart_scpu.sv 's/(st != H_READ || landing) \&\&/(st != H_READ || part) \&\&/'
for m in last err drv serv end; do for s in 1 2 3; do echo "run mut_${m}_$s m_$m --seed $s --reads 1000 --link 1 --noref 1 --ss 3"; done; done | xargs -P ${PJ:-2} -d '\n' -I{} bash -c '{}'
echo "== planted bugs"; cat "$o"/mut_*.res | cut -c1-420
c=0; for m in last err drv serv end; do grep -q ': FAIL' "$o"/mut_${m}_*.res && c=$((c + 1)); done
echo "part_test: $good/$all runs pass, $c/5 planted bugs caught"
[ "$good" = "$all" ] && [ "$c" = 5 ]
