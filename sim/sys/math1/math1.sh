#!/usr/bin/env bash
# sys_math1 against sys_math, side by side: math1.sh [clocks=3000000] [seeds=4]; ALL=1: the planted bugs of sys_math1 too, each must differ (KEEP needs a kept remainder, -2^31 / -1,
# read after one that was not 0: about one division in 2,000)
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd); n=${1:-3000000} seeds=${2:-4}
verilator=${VERILATOR:-build/tools/oss-cad-suite/bin/verilator}; w=$root/build/math1; rm -rf "$w"; mkdir -p "$w"
bld() { "$verilator" --cc --exe --build -j 4 -O3 --x-assign fast --x-initial fast -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL ${2:+-D$2} \
    --top-module math1_pair --Mdir "$w/$1" "$root/rtl/sys/sys_ram.sv" "$root/rtl/sys/sys_math.sv" "$root/sim/sys/math1/math1_pair.sv" "$root/sim/sys/math1/tb_math1.cpp" > "$w/$1.log" 2>&1 || { tail -20 "$w/$1.log"; exit 2; }; }
bld o; rc=0; for s in $(seq "$seeds"); do "$w/o/Vmath1_pair" --clocks "$n" --seed "$s" || rc=1; done
[ -n "${ALL:-}" ] && for m in $(grep -o 'SYS_MATH1_[A-Z0-9]*_MUT' "$root/rtl/sys/sys_math.sv" | sort -u); do
    bld "$m" "$m"; if r=$("$w/$m/Vmath1_pair" --clocks 4000000 --seed 1); then echo "$m: NOT CAUGHT"; rc=1; else echo "$m: $(tail -1 <<< "$r" | cut -c1-60)"; fi; rm -rf "${w:?}/$m"
done
exit $rc
