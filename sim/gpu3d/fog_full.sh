#!/bin/bash
# sim/gpu3d/fog_full.sh BUILD: gpu3d_pkg::fog_full is the density's compare with 127 in all 2^32 cases (fog_full.sv), and the planted
# bug (G3D_FFULL_MUT: a fraction of 0 forgotten) is caught
set -e
cd "$(dirname "$0")/../.."; B=${1:-build/fog_full}; V=${VERILATOR:-build/tools/oss-cad-suite/bin/verilator}
for d in "" G3D_FFULL_MUT; do
  mkdir -p "$B/ok$d"; $V --binary -j 4 -O3 -Wno-fatal ${d:++define+$d} --Mdir "$B/ok$d" --top-module fog_full_tb rtl/gpu3d/gpu3d_pkg.sv sim/gpu3d/fog_full.sv > "$B/ok$d/log" 2>&1 || { tail "$B/ok$d/log"; exit 2; }
  r=$("$B/ok$d/Vfog_full_tb" | grep -v '^- '); echo "${d:-as built}: $r"
  if [ -z "$d" ]; then grep -q 'PASS$' <<< "$r" || exit 1; else grep -q 'FAIL$' <<< "$r" || { echo "the planted bug is not caught"; exit 1; }; fi
done
