#!/usr/bin/env bash
# vcm.sh ROWS.csv [OLD_ROWS.csv]: nds_disp VCM (docs/ds-rules.md R426) against the DS's own rows (dsunits_new.csv of the run of 2026-12-30),
# for both CPUs. Off must give OLD_ROWS, the Pocket's from the core before it; the planted bug must fail. tb_dstat with it on as well.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1; rows=$(realpath "$1") old=${2:+$(realpath "$2")}; w=$PWD/build/vcm; rm -rf "${w:?}"; mkdir -p "$w"; bad=0
G="rtl/gpu2d/gpu2d_pkg.sv rtl/ds/nds_ram.sv rtl/gpu2d/gpu2d_ram.sv rtl/gpu2d/gpu2d_cache.sv rtl/gpu2d/gpu2d_bg.sv rtl/gpu2d/gpu2d_obj.sv rtl/gpu2d/gpu2d.sv rtl/ds/nds_disp_refs.sv rtl/ds/nds_disp.sv"
b() { local n=$1; shift; tools/verilator-locked --binary --timing -O3 -j 4 -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN --Mdir "$w/$n" "$@" $G > "$w/$n.log" 2>&1 || { echo "$n: build failed"; grep -m5 '%Error' "$w/$n.log"; exit 1; }; }
b on --top-module tb_vcm -GVCM=1 sim/ds/tb_vcm.sv; b off --top-module tb_vcm -GVCM=0 sim/ds/tb_vcm.sv; b mut --top-module tb_vcm -GVCM=1 +define+DISP_VCM_MUT sim/ds/tb_vcm.sv
b dstat --top-module tb_dstat +define+TB_VCM=1 sim/ds/tb_dstat.sv
sim() { local n=$1 c=$2; timeout 900 nice "$w/$n/Vtb_vcm" +cpu=$c > "$w/$n.$c" 2>&1; }      # (two at a time; ONE=1: one)
for n in on off mut; do if [ -n "${ONE:-}" ]; then sim $n 0; sim $n 1; else sim $n 0 & sim $n 1 & wait; fi; done; timeout 900 nice "$w/dstat/Vtb_dstat" > "$w/dstat.txt" 2>&1
cmpr() { diff <(grep '^vcm_' "$1") <(tr -d '\r' < "$2" | grep '^vcm_') | grep -c '^[<>]'; }
for c in 0 1; do
    n=$(grep -c '^vcm_' "$w/on.$c"); d=$(cmpr "$w/on.$c" "$rows"); k=$(grep '^#' "$w/on.$c")
    if [ "$d" = 0 ] && [ "$n" -gt 200 ] && [[ $k == *" 0 bad"* ]]; then echo "on, ARM$((c ? 7 : 9)): all $n rows as the DS's; $k"; else echo "on, ARM$((c ? 7 : 9)): BAD, $d lines differ from the DS's; $k"; bad=1; fi
    d=$(cmpr "$w/off.$c" "$rows"); [ "$d" -gt 0 ] && echo "off: $d lines differ from the DS's" || { echo "off: BAD, no difference"; bad=1; }
    if [ -n "$old" ]; then d=$(cmpr "$w/off.$c" "$old"); [ "$d" = 0 ] && echo "off: all rows as the Pocket's, NDSPlay080" || { echo "off: BAD, $d lines differ from the Pocket's"; bad=1; }; fi
    d=$(cmpr "$w/mut.$c" "$rows"); [ "$d" -gt 0 ] && echo "planted bug: caught, $d lines" || { echo "planted bug: BAD, not caught"; bad=1; }
done
grep -q '^PASS' "$w/dstat.txt" && echo "tb_dstat with it on: $(grep '^PASS' "$w/dstat.txt")" || { echo "tb_dstat: BAD: $(tail -2 "$w/dstat.txt")"; bad=1; }
rm -rf "${w:?}/on" "${w:?}/off" "${w:?}/mut" "${w:?}/dstat"
[ $bad = 0 ] && echo "VCM PASS" || { echo "VCM FAIL"; exit 1; }
