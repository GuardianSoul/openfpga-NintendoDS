#!/usr/bin/env bash
# sys_math1 against sys_math, side by side: math1.sh [clocks=3000000] [seeds=4]; ALL=1: the planted bugs of sys_math1 too, each must differ (KEEP needs a kept remainder, -2^31 / -1,
# read after one that was not 0: about one division in 2,000)
# OLD=ref: ref's sys_math1, then its sys_math, against this tree's sys_math1 with DVD 0; DVD=1: the DS's start (R413)
# RM1=1 (with DVD=1): the remainder's words into the root's RAM one after the other; NP1=1 (with DVD=1): NUM and SQRT_PARAM in one RAM; DN1=1 (with RM1=1): DEN's halves in one.
# Their planted bugs (SYS_MATH1_RM*_MUT, NP*_MUT, DN*_MUT) run only then. KEEP, SFREE and TOP are no bugs with DVD and left out there: it has no kept remainder, a root commits
# in the bus cycle's second clock and D_FIX is a first one, and D_SETUP's sum has the sign of 0 - |D| already
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd); n=${1:-3000000} seeds=${2:-4}
verilator=${VERILATOR:-build/tools/oss-cad-suite/bin/verilator}; w=$root/build/math1; rm -rf "$w"; mkdir -p "$w"
bld() { "$verilator" --cc --exe --build -j 4 -O3 --x-assign fast --x-initial fast -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL ${2:+-D$2} \
    ${SQD:+-GSQD=1} ${DVD:+-GDVD=1} ${RM1:+-GRM1=1} ${NP1:+-GNP1=1} ${DN1:+-GDN1=1} --top-module math1_pair --Mdir "$w/$1" "$root/rtl/sys/sys_ram.sv" "$root/rtl/sys/sys_math.sv" ${OLD:+"$w/old.sv"} "$root/sim/sys/math1/math1_pair.sv" "$root/sim/sys/math1/tb_math1.cpp" > "$w/$1.log" 2>&1 || { tail -20 "$w/$1.log"; exit 2; }; }
if [ -n "${OLD:-}" ]; then
    git -C "$root" show "$OLD:rtl/sys/sys_math.sv" | sed 's/^module sys_math1/module old_math1/; s/^module sys_math /module old_math /' > "$w/old.sv"; rc=0
    for m in OLD1 OLD0; do bld "$m" "$m"; for s in $(seq "$seeds"); do echo -n "$m "; "$w/$m/Vmath1_pair" --clocks "$n" --seed "$s" || rc=1; done; done; exit $rc
fi
bld o; rc=0; for s in $(seq "$seeds"); do "$w/o/Vmath1_pair" --clocks "$n" --seed "$s" || rc=1; done
[ -n "${ALL:-}" ] && for m in $(grep -o 'SYS_MATH1_[A-Z0-9]*_MUT' "$root/rtl/sys/sys_math.sv" | sort -u); do
    case $m in *_RM?_MUT) [ -n "${RM1:-}" ] || continue;; *_NP?_MUT) [ -n "${NP1:-}" ] || continue;; *_DN?_MUT) [ -n "${DN1:-}" ] || continue;; *_KEEP_MUT|*_SFREE_MUT|*_TOP_MUT) [ -z "${DVD:-}" ] || continue;; esac
    bld "$m" "$m"; if r=$("$w/$m/Vmath1_pair" --clocks 4000000 --seed 1); then echo "$m: NOT CAUGHT"; rc=1; else echo "$m: $(tail -1 <<< "$r" | cut -c1-60)"; fi; rm -rf "${w:?}/$m"
done
exit $rc
