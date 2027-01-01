#!/usr/bin/env bash
# nds_sys IPC_DS (docs/ds-rules.md R422): ipc_ds.sh REF ROWS.csv. REF: the source before it; ROWS: the DS's ipcsnd_ipc.csv.
# 1. off = REF, with the FIFOs in their own RAM and in the register RAM (RG1, the card's); on must differ
# 2. on, against the reference model with the rule: random accesses, and the DS's 40 rows. Off must fail those rows
# 3. planted bugs, each must be caught by the rows
set -uo pipefail
cd "$(dirname "$0")/../.."; ref=$1 rows=$(realpath "$2"); w=$PWD/build/ipc_ds; rm -rf "$w"; mkdir -p "$w"; bad=0
export VERILATOR=$PWD/tools/verilator-locked EQUIV_HOLD=1 EQUIV_DSYS=1      # (requests as nds_fabric makes them: sys_math and sys_dma check it)
say() { echo "$1"; case $1 in *BAD*) bad=1 ;; esac; }
for rg in 0 1; do
    WORK=$w/eq$rg RG1=$rg sim/sys/equiv.sh "$ref" 2000000 $((rg + 1)) > "$w/eq$rg.txt" 2>&1 && grep -q "^EQUIVALENT" "$w/eq$rg.txt" && say "RG1 $rg, off = $ref: $(tail -1 "$w/eq$rg.txt")" || say "RG1 $rg, off: BAD: $(tail -2 "$w/eq$rg.txt")"
done
WORK=$w/eqon RG1=1 IPC_DS=1 sim/sys/equiv.sh "$ref" 200000 1 > "$w/eqon.txt" 2>&1; grep -q "^DIFFER" "$w/eqon.txt" && say "on differs from $ref: $(tail -1 "$w/eqon.txt")" || say "on: BAD, no difference seen: $(tail -1 "$w/eqon.txt")"
tb() { # NAME EXPECT PARAMETERS -- ARGUMENTS
    local n=$1 want=$2 x=$3; shift 3
    make -s test-sys SYS_BUILD="build/ipc_ds/$n" VERILATOR="$VERILATOR" SYS_VX="$x" SYS_ARGS="$*" > "$w/$n.txt" 2>&1; local rc=$?
    grep -qE '^(PASS|FAIL): ' "$w/$n.txt" || { say "$n: BAD, no result: $(tail -2 "$w/$n.txt")"; return; }
    [ $((rc != 0)) = "$want" ] && say "$n: $(grep -E '^(PASS|FAIL): ' "$w/$n.txt") $(grep -m1 'FAIL \[' "$w/$n.txt" | cut -c1-150)" || say "$n: BAD: $(tail -3 "$w/$n.txt")"
}
for rg in 0 1; do
    tb on_random_rg$rg 0 "-GRG1=$rg -GIPC_DS=1" --ipc-ds --only ipc --scale 10
    tb on_rows_rg$rg 0 "-GRG1=$rg -GIPC_DS=1" --ipc-ds --ipc-rows "$rows"
    tb off_random_rg$rg 0 "-GRG1=$rg" --only ipc --scale 10
    tb off_rows_rg$rg 1 "-GRG1=$rg" --ipc-rows "$rows"
    tb mut_level_rg$rg 1 "-GRG1=$rg -GIPC_DS=1 +define+SYS_IPC_EMPTY_MUT" --ipc-ds --ipc-rows "$rows"
done
rm -rf "$w"/*/obj "$w"/eq*/{old,new}
[ $bad = 0 ] && echo "IPC_DS PASS" || { echo "IPC_DS FAIL"; exit 1; }
