#!/bin/bash
# run.sh [N [SEED]] [-D MUTANT..]: gpu3d_gxcull against the microcode's cull (gen.py), with Icarus; -DCUL1: gpu3d_gxcull1 (-DCUF too: its FAST program, prog2.py; with its program checked first,
# and in the RTL as prog.py writes it); then BIG=1: big.py's polygons
set -e
R=$(cd "$(dirname "$0")/../../.." && pwd); T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
n=20000 s=1; [[ $1 =~ ^[0-9]+$ ]] && { n=$1; shift; }; [[ $1 =~ ^[0-9]+$ ]] && { s=$1; shift; }
one=; [[ " $* " == *" -DCUL1 "* ]] && one=one
[ -z "$one" ] || python3 "$R/sim/gpu3d/gxcull/prog.py" same
[[ " $* " != *" -DCUF "* ]] || python3 "$R/sim/gpu3d/gxcull/prog2.py" same
if [ -n "$BIG" ]; then python3 "$R/sim/gpu3d/gxcull/big.py" "$n" "$s" "$T/polys.txt"; else python3 "$R/sim/gpu3d/gxcull/gen.py" "$n" "$s" "$T/polys.txt" $one; fi
iverilog -g2012 "$@" -o "$T/tb" "$R/sim/gpu3d/gxcull/tb_gxcull.sv" "$R/rtl/gpu3d/gpu3d_gxcull.sv" "$R/rtl/gpu3d/gpu3d_ram.sv" 2>&1 | { grep -v "sorry:\|warning:" || true; }
cd "$T" && vvp tb | grep -v '^$\|finish called' | head -${T_:-8}
