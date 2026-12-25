#!/usr/bin/env bash
# The ARM9 part of laptop.sh again, in its copies, with the reference's build and traces kept (KEEP): the card's combination and
# the one without the split multiply side by side, then the planted bugs.   tools/laptop-run.sh TREE -- bash sim/room_cuts/laptop_a9.sh
set -uo pipefail
cd "$(dirname "$0")/../.."; root=$PWD; L=$root/build/room_cuts/lap; mkdir -p "$L"; rm -f "$L"/a9*.log
g() { # GROUP TESTS
    local d=$root-g$1; for f in rtl/arm/arm9_core.sv sim/arm/tb_arm.sv sim/arm/tools/gen_mulhi.py sim/arm/tools/mulhi_wait.sh sim/room_cuts/run.sh sim/arm/tools/gen_lmul.py sim/arm/tools/ldwb_test.sh; do cp "$root/$f" "$d/$f"; done
    cd "$d" && KEEP=1 ONLY=$2 bash sim/room_cuts/run.sh > "$L/$1.log" 2>&1; echo "== group $1 ended, $(date +%T)" >> "$L/$1.log"
}
if [ -n "${1:-}" ]; then g a9b "$1"; else           # (names as argument: only those)
g a9a "a9_all a9_mulhc_m a9_mulhs_m a9_mulhw_m a9_rbs_m" &
g a9b "a9_mix a9_mulhi a9_11 a9_cmok_m a9_req1w_m a9_req1_m" &
wait; fi; tail -n 9 "$L"/a9?.log
