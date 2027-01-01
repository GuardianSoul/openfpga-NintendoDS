#!/bin/bash
# arith.sh BUILD [CASES]: gpu3d_gxfin's arithmetic (arith.cpp, the RTL's steps in C++) against the DS's formulas: random cases, every small one, and five
# planted bugs, each of which must show
set -u; D=$(cd "$(dirname "$0")" && pwd); mkdir -p "$1"; N=${2:-60000000}; r=0
g++ -O3 -o "$1/arith" "$D/arith.cpp" || exit 1
nice -n 10 "$1/arith" "$N" 7 || r=1
nice -n 10 "$1/arith" all || r=1
for b in 1 2 3 4 5; do if o=$(nice -n 10 "$1/arith" 2000000 3 $b); then echo "bug $b: NOT CAUGHT"; r=1; else echo "bug $b: caught, $(tail -1 <<<"$o")"; fi; done
export VTXZ=1                                                                # the DS's depth (gpu3d_gxfin VTXZ)
nice -n 10 "$1/arith" "$N" 7 || r=1
nice -n 10 "$1/arith" all || r=1
for b in 3 5 6; do if o=$(nice -n 10 "$1/arith" 2000000 3 $b); then echo "VTXZ bug $b: NOT CAUGHT"; r=1; else echo "VTXZ bug $b: caught, $(tail -1 <<<"$o")"; fi; done
[ $r = 0 ] && echo "PASS gxfin arithmetic"; exit $r
