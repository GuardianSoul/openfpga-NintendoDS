#!/usr/bin/env bash
# mulhi_wait.sh TB: every long multiply right behind 23 kinds of instruction (gen_mulhi.py), against Python's result: does the high word
# take the right accumulator when the hi uop waits behind the lo one (rule R419; the ARM9 without A9_CUT 4 does not)? TB: a tb_arm build.
# Prints the wrong pairs. Code 0: none, 1: some, 2: no result
set -uo pipefail
cd "$(dirname "$0")/../../.."; tb=$1; B=build/mulhi_wait; G=sim/arm/tools/gen_mulhi.py; mkdir -p $B; rc=0; n=0
{ read -r firsts; read -ra sec; } < <(python3 $G)
for f in $firsts; do
    x=$B/$f; python3 $G $f > $x.s && clang --target=armv5te-none-eabi -c -Wa,-I,sim/arm/tests $x.s -o $x.o && ld.lld --image-base=0 -Ttext=0x02000000 --entry=_start $x.o -o $x.elf &&
        llvm-objcopy -O binary $x.elf $x.bin && python3 sim/arm/tools/mkhex.py $x.hex $x.bin@0x02000000 || { echo "$f: no program"; exit 2; }
    o=$(nice -n 10 timeout 120 "$tb" +img0=$x.hex +pc0=02000000 +run=1 2>&1); r=$(grep -o "result=[0-9a-f]*" <<< "$o" | head -1 | cut -d= -f2)
    [ -n "$r" ] || { echo "$f: no result: $(grep -m1 'rror\|TIMEOUT' <<< "$o" | cut -c1-160)"; rc=2; continue; }
    n=$((n + 1)); w=""; for j in ${!sec[@]}; do [ $((0x$r >> j & 1)) = 0 ] || w="$w ${sec[j]}"; done
    [ -z "$w" ] || { echo "wrong behind $f:$w"; [ $rc = 2 ] || rc=1; }
done
echo "$n kinds of instruction run"; exit $rc
