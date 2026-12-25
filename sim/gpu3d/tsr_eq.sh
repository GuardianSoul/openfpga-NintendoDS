#!/bin/bash
# sim/gpu3d/tsr_eq.sh BUILD [PART]: gpu3d_raster TSR 3 against 0 on g3d_lba.sh's eight sets at 0.6.0's raster parameters: every report
# line with its clocks and the hash of every pixel out and every texture and palette request with its clock (HASH) must be the same,
# no assertion (sd_late2's load with and without the stall is compared on every clock). Planted bugs: G3D_TSR_D_MUT (the load does not
# look at P21) and G3D_TSR_W_MUT (texel alpha 31 blends 31/32). PART off, on, bugd, bugw: that side alone; none: all and the verdict
set -u; B=$(realpath -m "$1"); P=${2:-all}; cd "$(dirname "$0")/../.."; mkdir -p "$B"
Q="-GTXD=0 -GPXD=0 -GEQT=32 -GEQP=16 -GEQW=5 -GEQWP=5 -GNP5=1 -GTSP=1"; export LB1=1 REAR=1 HASH=1 JOBS=${JOBS:-2}
one() { echo "== $1 $(date +%T)"; EXTRA="$Q -GTSR=$2" bash sim/gpu3d/g3d_lba.sh "$B/$1" "$3" > "$B/$1.txt" 2>&1; tail -"${4:-3}" "$B/$1.txt" | cut -c1-200; for k in 0 1 2 3 4 5 6 7; do grep -aE '^(ok|FAIL) ' "$B/$1/raw$k.txt"; done > "$B/$1.lines"; }
[ $P = all -o $P = off ] && one off 0 ""; [ $P = all -o $P = on ] && one on 3 ""
[ $P = all -o $P = bugd ] && one bugd 1 "+define+G3D_TSR_D_MUT"; [ $P = all -o $P = bugw ] && one bugw 2 "+define+G3D_TSR_W_MUT"
[ $P = all -o $P = verdict ] || exit 0; r=0
grep -q "LBA PASS" "$B/off.txt" && grep -q "LBA PASS" "$B/on.txt" || { echo "a side fails"; r=1; }
[ "$(wc -l < "$B/off.lines")" -gt 1000 ] && cmp "$B/off.lines" "$B/on.lines" && echo "$(wc -l < "$B/on.lines") frames: the same pixels and requests on the same clocks" || { echo "TSR 3 differs"; r=1; }
n=$(cat "$B"/off/raw*.txt "$B"/on/raw*.txt | grep -ac "raster TSR"); echo "load comparison: $n assertions"; [ "$n" = 0 ] || r=1
for m in bugd bugw; do a=$(cat "$B"/$m/raw*.txt | grep -ac "raster TSR"); d=$(diff "$B/off.lines" "$B/$m.lines" | grep -c '^>')
  [ "$d" -gt 0 ] || [ "$a" -gt 0 ] && echo "planted bug $m: caught, $d frames differ, $a assertions" || { echo "planted bug $m MISSED"; r=1; }; done
[ $r = 0 ] && echo "TSR PASS" || echo "TSR FAIL"; exit $r
