#!/bin/bash
# rules.sh BUILD NAME [VDEFS]: tb_gpu3d with the card's raster parameters (sim/gpu3d/card.par) and VDEFS (e.g. "-GRULES=63", "+define+G3D_OWN_MUT")
# as BUILD/NAME/obj/Vgpu3d_raster. Run it with G3D_PACKC=1 and G3D_RULES the same number: the golden's rules (golden_rules.py) have the same bits
# G3D_LINES=230 (environment): the raster with l230, against the same renderer with 230 lines (Fill Screen, docs/results/fill-230-20261231)
set -e; cd "$(dirname "$0")/../.."; B=$1 N=$2 D=${3:-}; mkdir -p "$B/$N"
make -s MELONDS=${MELONDS:-/home/user/Git/NDS_Pocket/references/melonDS} build/gpu3d/golden/GPU3D_Soft.cpp > /dev/null
T=; TL=()   # TCP=1: the texels from the core's cache pair, with frames given up (TCABORT) or cut in Fill Screen's last lines (TCLATE), tb_gpu3d.cpp TCPAIR
if [ "$TCP" = 1 ]; then
  O="$(realpath "$B")/$N/obt"; sed -n '/^module nds_g3d_tc[pqdrh]\b/,/^endmodule/p' rtl/ds/nds_gpu3d.sv > "$B/$N/tcp.sv"
  tools/verilator-locked --cc --build -j ${J:-8} -O3 --x-assign fast --x-initial fast --assert -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -GTQL=5 -GPQL=5 \
    --Mdir "$O" --top-module nds_g3d_tcp rtl/gpu3d/gpu3d_ram.sv "$B/$N/tcp.sv" > "$B/$N/tcp.log" 2>&1 || { grep -m8 -i error "$B/$N/tcp.log"; exit 1; }
  T="-DTCPAIR -I$O"; TL=(-LDFLAGS "$O/Vnds_g3d_tcp__ALL.a")
fi
tools/verilator-locked --cc --exe --build -j ${J:-8} -O3 --assert --x-assign fast --x-initial fast -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL $(cat sim/gpu3d/card.par) $D \
  --Mdir "$(realpath "$B")/$N/obj" --top-module gpu3d_raster \
  -CFLAGS "-std=c++20 -O2 -DG3D_LINES=${G3D_LINES:-192} -DDS_RULE_TOON -DDS_RULE_HILITE -DDS_RULE_LIN17 -DDS_RULE_LINZ -DDS_RULE_YPERSP -DDS_RULE_XPERSP16 -DDS_RULE_AACOV -DDS_RULE_AAYCOV -DDS_RULE_TEXRND -DDS_RULE_ZFACE -DDS_RULE_TEX4X4 -I$PWD/sim/gpu3d -I$PWD/sim/gpu3d/melonds_shim -I$PWD/build/gpu3d/golden $T" "${TL[@]}" \
  rtl/gpu3d/{gpu3d_pkg,gpu3d_div4,gpu3d_ram,gpu3d_edge,gpu3d_front,gpu3d_fpass,gpu3d_raster}.sv \
  $PWD/sim/gpu3d/{tb_gpu3d,golden,scenes}.cpp $PWD/build/gpu3d/golden/GPU3D_Soft.cpp > "$B/$N/build.log" 2>&1 || { grep -m8 -A3 -i error "$B/$N/build.log"; exit 1; }
