#!/bin/bash
# sim/ds/g3d_cr/run.sh [MUTANT]   nds_gpu3d's CR_RAM against the registers (tb.sv). Mutants, each to be caught: G3D_CRRAM_WORD_MUT, G3D_CRRAM_STEP_MUT
# LINT=1: check only. IOCR=0: the writes by io_req, as without nds_fabric's io_cr. SEEDS="1 2 3"
set -euo pipefail
cd "$(dirname "$0")/../../.."
V=/home/user/Git/NDS_Pocket/tools/verilator-locked      # (one Verilator build on a machine at a time: the build only)
mut=${1:-}; O=build/g3d-cr${IOCR:+-iocr$IOCR}${mut:+-$mut}; rm -rf "$O"; mkdir -p "$O"
F=$(python3 - <<'P'
import sys; sys.path.insert(0,'sim/pocket_ds'); import run
print(' '.join('rtl/'+f for f in run.RTL if not f.startswith('pocket/core_top')), ' '.join(f for f in run.SIM if 'prims' in f or 'mf_data' in f))
P
)
mode=(--binary --timing -j 4 -O2); [ -n "${LINT:-}" ] && mode=(--lint-only --timing)
nice -n 10 $V "${mode[@]}" --assert -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-MULTIDRIVEN -Wno-PINMISSING --timescale 1ns/1ps -Irtl/pocket -Isim/pocket_ds \
  ${mut:+-D$mut} -GIOCR=${IOCR:-1} --top-module tb_g3d_cr -Mdir "$O" $F sim/ds/g3d_cr/tb.sv > "$O/build.log" 2>&1 || { grep -E "%Error" "$O/build.log" | head -20; exit 1; }
[ -n "${LINT:-}" ] && { echo "lint ok"; exit 0; }
echo "== ${mut:-no mutant}"
for s in ${SEEDS:-1 2 3}; do for w in 0 1; do
  nice -n 10 "$O/Vtb_g3d_cr" +verilator+error+limit+1000000 +SEED=$s +WINDOW=$w > "$O/run$s.$w.log" 2>&1 || true
  echo "seed $s, writes in the copy $w: $(grep -E 'G3D_CR (PASS|FAIL)' "$O/run$s.$w.log" || tail -n 1 "$O/run$s.$w.log"); the unit's own check: $(grep -c 'nds_gpu3d CR_RAM: the frame' "$O/run$s.$w.log" || true) errors, $(grep -c 'copy counts for this frame' "$O/run$s.$w.log" || true) late writes"
done; done
rm -rf "$O"/*.cpp "$O"/*.o "$O"/*.a "$O"/*.h "$O"/*.d "$O"/*.gch
