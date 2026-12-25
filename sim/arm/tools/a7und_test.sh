#!/usr/bin/env bash
# arm7_ds: a Thumb undefined instruction (0xDE00, 0xB100) takes the undefined vector with Z clear and with Z set
# (ARMv4T: these forms have no condition), LR_und = its address + 2 (sim/arm/tb_a7und.sv, sim/arm/tests/a7und.S).
#   a7und_test.sh [EXTRA_VERILATOR_ARGS]      (e.g. +define+THUMB_UND_MUT: must FAIL)
set -euo pipefail
extra=${1:-}
root=$(cd "$(dirname "$0")/../../.." && pwd)
verilator=${VERILATOR:-build/tools/oss-cad-suite/bin/verilator}
d=$root/build/a7und; rm -rf "$d"; mkdir -p "$d"
for c in "DE00 1" "DE00 0" "B100 1" "B100 0"; do
  set -- $c
  clang --target=armv4t-none-eabi -c -DZVAL=$2 -DUND=0x$1 "$root/sim/arm/tests/a7und.S" -o "$d/u_$1_$2.o"
  llvm-objcopy -O binary "$d/u_$1_$2.o" "$d/u_$1_$2.bin"
  python3 -c "import struct,sys; b=open(sys.argv[1],'rb').read(); b+=b'\0'*(-len(b)%4); open(sys.argv[2],'w').write(''.join('%08x\n'%struct.unpack('<I',b[i:i+4])[0] for i in range(0,len(b),4)))" "$d/u_$1_$2.bin" "$d/u_$1_$2.hex"
done
"$verilator" --binary --timing -j 4 -Wno-fatal -DSYNTHESIS --x-initial 0 --x-assign 0 --top-module tb_a7und --Mdir "$d/obj" $extra \
  "$root/rtl/arm/arm_pkg.sv" "$root/rtl/arm/arm_thumb.sv" "$root/rtl/arm/arm7_ds.sv" "$root/sim/arm/tb_a7und.sv" > "$d/build.log" 2>&1 || { grep %Error "$d/build.log" | head; exit 3; }
rc=0
for f in u_DE00_1 u_DE00_0 u_B100_1 u_B100_0; do
  out=$("$d/obj/Vtb_a7und" +img="$d/$f.hex" | grep -E "trap|UND")
  echo "$out" | sed "s|$d/||"
  echo "$out" | grep -q "UND PASS" || rc=1
done
[ $rc = 0 ] && echo "a7und: PASS" || echo "a7und: FAIL"
exit $rc
