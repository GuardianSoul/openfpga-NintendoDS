#!/usr/bin/env bash
# sys_irq's put (tb_if_put.sv): the bench, then the mutant IF_PUT_MUT (put ignored: a load's write would clear), which it must catch.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
verilator=${VERILATOR:-$root/tools/verilator-locked}
work=$root/build/sys/if_put; rm -rf "$work"; mkdir -p "$work"
run() { "$verilator" --binary --timing -j 4 -Wno-fatal --top-module tb_if_put --Mdir "$work/obj$1" $2 \
            "$root/rtl/sys/sys_irq.sv" "$root/sim/sys/tb_if_put.sv" > "$work/build$1.log" 2>&1 || { tail -20 "$work/build$1.log"; exit 2; }
        "$work/obj$1/Vtb_if_put" > "$work/run$1.log"; grep "IF_PUT" "$work/run$1.log"; }
run "" ""
grep -q "IF_PUT PASS" "$work/run.log" || exit 1
run _mut "+define+IF_PUT_MUT"
grep -q "IF_PUT FAIL" "$work/run_mut.log" && echo "mutant IF_PUT_MUT caught" || { echo "mutant IF_PUT_MUT NOT caught"; exit 1; }
