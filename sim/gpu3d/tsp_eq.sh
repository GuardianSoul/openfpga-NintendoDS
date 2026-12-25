#!/bin/bash
# sim/gpu3d/tsp_eq.sh BUILD: gpu3d_raster TSP 1 against 0 (gpu3d_front: a Y-major edge's coverage start registered on its way to the MLAB) on
# g3d_lba.sh's eight sets at the card's raster parameters, as np5_eq.sh: every report line with its clocks and the hash of every pixel out and
# every texture and palette request with its clock must be the same, no assertion; the planted bug (G3D_TSP_MUT) must be caught
set -u; B=$(realpath -m "$1"); cd "$(dirname "$0")/../.."; mkdir -p "$B"
Q="-GTXD=0 -GPXD=0 -GEQT=32 -GEQP=16 -GEQW=5 -GEQWP=5 -GNP5=1"; export LB1=1 REAR=1 HASH=1 JOBS=${JOBS:-2} VERILATOR=$PWD/tools/verilator-locked
one() { echo "== $1 $(date +%H:%M)"; EXTRA="$Q -GTSP=$2" bash sim/gpu3d/g3d_lba.sh "$B/$1" "$3" | tee "$B/$1.txt" | tail -"${4:-9}"; for k in 0 1 2 3 4 5 6 7; do grep -aE '^(ok|FAIL) ' "$B/$1/raw$k.txt"; done > "$B/$1.lines"; rm -rf "${B:?}/$1/obj"; }
one off 0 ""; one on 1 ""; one bug 1 "+define+G3D_TSP_MUT" 4; r=0
grep -q "LBA PASS" "$B/off.txt" && grep -q "LBA PASS" "$B/on.txt" || { echo "a side fails"; r=1; }
[ "$(wc -l < "$B/off.lines")" -gt 1000 ] && cmp "$B/off.lines" "$B/on.lines" && echo "$(wc -l < "$B/on.lines") frames: the same pixels and requests on the same clocks" || { echo "TSP 1 differs"; r=1; }
e=$(grep -ac 'gpu3d_front TSP' "$B"/bug/raw*.txt | awk -F: '{s+=$2} END {print s}')
[ "$e" -gt 0 ] && [ -s "$B/bug/raw0.txt" ] && echo "planted bug: caught, $e of 8 sets stop at the assertion" || { echo "planted bug: NOT CAUGHT"; r=1; }
[ $r = 0 ] && echo "TSP PASS" || echo "TSP FAIL"; exit $r
