#!/bin/bash
# run.sh OUT [-DCLU1] [-DROWS] [-DGXCLIP_x_MUT | -DGXCLIP1_x_MUT]: build and run tb_gxclip on build/gxclip/cases.txt (gen.py N SEED build/gxclip/cases.txt)
cd "$(dirname "$0")/../../.." && mkdir -p build/gxclip && cd build/gxclip
o=$1; shift
iverilog -g2012 "$@" -o $o ../../sim/gpu3d/gxclip/tb_gxclip.sv ../../rtl/gpu3d/gpu3d_{gxclip,gxdiv,ram}.sv 2>&1 | grep -i "error:\|Unable"; timeout 600 nice vvp $o | tail -${T:-20}
