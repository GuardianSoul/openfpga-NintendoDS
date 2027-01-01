#!/bin/bash
# ldwb_test.sh REF_TB TB [SEEDS] [plusargs]: random loads with base write-back (gen_ldwb.py), the exit code (a hash of every
# register after every block and of memory; GEN=call: gen_call.py's functions, code in ITCM too; GEN=thumb: gen_thumb.py's; UNC=0x06820000: the uncached buffer there) of TB against REF_TB's; a simulation $error counts as a failure
# STRICT=1: the clocks must be equal too      NOC=1: without the MPU, the caches and the TCMs (every fetch from the bus)
cd "$(dirname "$0")/../../.."; ref=$1; dut=$2; n=${3:-20}; shift 3; g=${GEN:-ldwb}; B=build/$g${UNC:+_$UNC}${NOC:+_noc}; mkdir -p $B; bad=0; c0=0; c1=0; set -o pipefail   # (a generator that fails: no program, not an empty one)
# GEN=lmul with the split multiply on: arm_core is the reference (LMUL_REF), as the card's ARM9 without it adds an old high word
# when the hi uop waits behind the lo one (docs/results/room-cuts-20261223)
if [ $g = lmul ] && grep -qiE 'mulh|rc_all' <<< "$dut"; then ref=${LMUL_REF:-build/cyc_lockstep/rc_core/obj/Vtb_arm}; [ -x $ref ] || python3 sim/arm/tools/cyc_lockstep.py build rc_core work def || exit 1; fi
r() { nice -n 10 timeout 60 "$@" 2>&1; }
for s in $(seq 1 $n); do
  h=$B/$s.hex
  if [ ! -s $h ] || [ sim/arm/tools/gen_$g.py -nt $h ]; then
    python3 sim/arm/tools/gen_$g.py $s | sed "${NOC:+s/ CP15_ENABLE//}" > $B/$s.s && clang --target=armv5te-none-eabi -c -Wa,-I,sim/arm/tests $B/$s.s -o $B/$s.o && ld.lld $([ $g = call -o $g = thumb ] && echo -T sim/arm/tools/call.ld || echo --image-base=0 -Ttext=0x02000000 --entry=_start) $B/$s.o -o $B/$s.elf &&
      llvm-objcopy -O binary $B/$s.elf $B/$s.bin && python3 sim/arm/tools/mkhex.py $h $B/$s.bin@0x02000000 || { echo "seed $s: no program"; exit 1; }
  fi
  a=$(r $ref +img0=$h +pc0=02000000 +run=1 "$@"); b=$(r $dut +img0=$h +pc0=02000000 +run=1 "$@")
  x=$(grep -o "result=[0-9a-f]*" <<< "$a"); y=$(grep -o "result=[0-9a-f]*" <<< "$b"); e=$(grep -c "Error\|ERROR\|TIMEOUT" <<< "$b")
  u=$(grep -o "cycles=[0-9]*" <<< "$a" | cut -d= -f2); v=$(grep -o "cycles=[0-9]*" <<< "$b" | cut -d= -f2); c0=$((c0 + ${u:-0})); c1=$((c1 + ${v:-0}))
  if [ -z "$x" ] || [ "$x" != "$y" ] || [ $e != 0 ]; then bad=$((bad + 1)); [ $bad -le 3 ] && { echo "seed $s: $x, $y, $e errors"; grep -m2 "Error\|ERROR" <<< "$b"; }; fi
done
echo "$g: $((n - bad)) of $n equal, clocks $c0 -> $c1"; [ $bad = 0 ] && { [ -z "${STRICT:-}" ] || [ $c0 = $c1 ]; }
