#!/bin/bash
# sim/ds/swap_sweep/run.sh OUT PSW [MUTANT[+MUTANT]]: build tb.sv (GX_PSW = PSW) into OUT/sweep.PSW[.MUTANT]; then run it by hand (tb.sv: plusargs)
set -euo pipefail
cd "$(dirname "$0")/../../.."; O=$1; P=$2; M=${3:-}; X=$O/sweep.$P${M:+.$M}; rm -rf "$X.d"; mkdir -p "$X.d"
python3 sim/ds/swap_sweep/gen.py "$X.d/inst.svh"
F=$(python3 - <<'P'
import sys; sys.path.insert(0,'sim/pocket_ds'); import run
print(' '.join('rtl/'+f for f in run.RTL if not f.startswith('pocket/core_top')), ' '.join(f for f in run.SIM if 'prims' in f or 'mf_data' in f))
P
)
nice -n 10 tools/verilator-locked --binary --timing --assert -j 8 -O3 --x-assign fast --x-initial fast -CFLAGS -O2 -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-MULTIDRIVEN -Wno-PINMISSING -Irtl/pocket -Isim/pocket_ds \
  -I"$X.d" ${M:+$(printf -- "-D%s " ${M//+/ })} -GPSW=$P --timescale 1ns/1ps --top-module tb_swap_sweep -Mdir "$X.d" $F sim/ds/swap_sweep/tb.sv > "$X.log" 2>&1 || { grep -E "%Error|error:" "$X.log" | head -20; exit 2; }
mv "$X.d/Vtb_swap_sweep" "$X"; rm -rf "$X.d"
