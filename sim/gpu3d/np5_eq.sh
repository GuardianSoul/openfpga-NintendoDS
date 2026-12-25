#!/bin/bash
# sim/gpu3d/np5_eq.sh BUILD: gpu3d_raster NP5 1 against 0 on g3d_lba.sh's eight sets at candidate 4's raster parameters: every report
# line with its clocks and the hash of every pixel out and every texture and palette request with its clock (HASH) must be the
# same, no assertion; the planted bug (G3D_NP5_MUT) must be caught. Two simulations at once (JOBS)
set -u; B=$(realpath -m "$1"); cd "$(dirname "$0")/../.."; mkdir -p "$B"
Q="-GTXD=0 -GPXD=0 -GEQT=32 -GEQP=16 -GEQW=5 -GEQWP=5"; export LB1=1 REAR=1 HASH=1 JOBS=${JOBS:-2}
one() { echo "== $1"; EXTRA="$Q -GNP5=$2" bash sim/gpu3d/g3d_lba.sh "$B/$1" "$3" | tee "$B/$1.txt" | tail -"${4:-9}"; for k in 0 1 2 3 4 5 6 7; do grep -aE '^(ok|FAIL) ' "$B/$1/raw$k.txt"; done > "$B/$1.lines"; }
one off 0 ""; one on 1 ""; one bug 1 "+define+G3D_NP5_MUT" 4; r=0
grep -q "LBA PASS" "$B/off.txt" && grep -q "LBA PASS" "$B/on.txt" || { echo "a side fails"; r=1; }
[ "$(wc -l < "$B/off.lines")" -gt 1000 ] && cmp "$B/off.lines" "$B/on.lines" && echo "$(wc -l < "$B/on.lines") frames: the same pixels and requests on the same clocks" || { echo "NP5 1 differs"; r=1; }
grep -q "LBA FAIL" "$B/bug.txt" && echo "planted bug: caught, $(diff "$B/off.lines" "$B/bug.lines" | grep -c '^>') frames differ, $(grep -ac 'two-palette test' "$B"/bug/raw*.txt | awk -F: '{s+=$2} END {print s}') assertions" || { echo "planted bug MISSED"; r=1; }
[ $r = 0 ] && echo "NP5 PASS" || echo "NP5 FAIL"; exit $r
