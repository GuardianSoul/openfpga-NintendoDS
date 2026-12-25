#!/bin/bash
# sim/ds/gx_port/run.sh OLD_ROOT [MUTANT]   the posted GX port (tb.sv). OLD_ROOT: git archive REV rtl | tar x. LINT=1: check only.
# (GX_NOGAP_MUT sits in the path GX_SKID2 switches off, so it cannot show here.) Mutants, each to be caught: GX_SKID2_MUT (entries differ), GX_EFLOOR_MUT, GX_EFLOOR2_MUT (faster than the DS)
# OLD_ON=1: GX_GLD 1 against OLD_ROOT with the three switches on (mutant GX_GLD_MUT); with TSP2=1 also G3D_TSP's second bit (mutant GX_GLS_MUT). SEED=n
set -euo pipefail
cd "$(dirname "$0")/../../.."
V=/home/user/Git/NDS_Pocket/tools/verilator-locked      # (one Verilator build on a machine at a time: the build only)
old=$1; mut=${2:-}; O=build/gx-port${OLD_ON:+-gld}${TSP2:+-tsp2}${mut:+-$mut}; rm -rf "$O"; mkdir -p "$O"
# the old unit only (its helper modules in the same file are this version's), renamed
awk '/^module nds_gpu3d$/{p=1} p{print} /^endmodule/{if(p) exit}' "$old/rtl/ds/nds_gpu3d.sv" | sed '1s/nds_gpu3d/nds_gpu3d_old/' > "$O/old.sv"
grep -q nds_gpu3d_old "$O/old.sv"
F=$(python3 - <<'P'
import sys; sys.path.insert(0,'sim/pocket_ds'); import run
print(' '.join('rtl/'+f for f in run.RTL if not f.startswith('pocket/core_top')), ' '.join(f for f in run.SIM if 'prims' in f or 'mf_data' in f))
P
)
mode=(--binary --timing -j 4 -O2); [ -n "${LINT:-}" ] && mode=(--lint-only --timing)
nice -n 10 $V "${mode[@]}" -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-MULTIDRIVEN -Wno-PINMISSING --timescale 1ns/1ps -Irtl/pocket -Isim/pocket_ds \
  ${mut:+-D$mut} -GOLD_ON=${OLD_ON:-0} -GTSP2=${TSP2:-0} -GSEED=${SEED:-1} --top-module tb_gx_port -Mdir "$O" $F "$O/old.sv" sim/ds/gx_port/tb.sv > "$O/build.log" 2>&1 || { grep -E "%Error" "$O/build.log" | head -20; exit 2; }
[ -n "${LINT:-}" ] && { echo "lint ok"; exit 0; }
nice -n 10 "$O/Vtb_gx_port" > "$O/run.log" 2>&1 || true
echo "== ${mut:-no mutant}"; grep -E "GX_PORT|rror" "$O/run.log" | head -20
rm -rf "$O"/*.cpp "$O"/*.o "$O"/*.a "$O"/*.h "$O"/*.d "$O"/*.gch "$O"/Vtb_gx_port
