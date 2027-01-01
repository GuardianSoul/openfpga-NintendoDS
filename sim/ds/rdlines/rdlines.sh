#!/usr/bin/env bash
# g3d_rdlines (rtl/ds/nds_gpu3d.sv) against its spec: rdlines.sh [seeds]; RDL_MUT=1 builds the G3D_RDL_MUT mutant, RDL_MUT=LDFAR the G3D_LDFAR_MUT one
set -euo pipefail
cd "$(dirname "$0")/../../.."
PATH=${TOOLS:-build/tools/oss-cad-suite/bin}:$PATH
MUT=${RDL_MUT:-}; [ "$MUT" = 1 ] && MUT=RDL
out=build/rdlines${RDL_MUT:+_mut$MUT}; rm -rf "$out"; mkdir -p "$out"
sed -n '/^module g3d_rdlines/,/^endmodule/p' rtl/ds/nds_gpu3d.sv > "$out/g3d_rdlines.sv"
verilator --binary --timing -O2 -j 4 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC ${MUT:+-DG3D_${MUT}_MUT} \
    --top-module tb_rdlines --Mdir "$out/obj" "$out/g3d_rdlines.sv" sim/ds/rdlines/tb_rdlines.sv > "$out/build.log" 2>&1 \
    || { grep -E "%Error" "$out/build.log" | head >&2; exit 2; }
pass=0; n=${1:-4}
for s in $(seq 1 "$n"); do "$out/obj/Vtb_rdlines" +seed=$s +frames=2000 | grep -E "^(PASS|FAIL):" | tail -1 | tee -a "$out/runs.log" | grep -q '^PASS' && pass=$((pass + 1)) || true; done
echo "rdlines${MUT:+ (G3D_${MUT}_MUT)}: $pass/$n PASS"; [ "$pass" = "$n" ]
