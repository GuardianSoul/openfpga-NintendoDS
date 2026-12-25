#!/bin/bash
# sim/ds/a9fab_pace.sh NAME...: system cycles an STM of 8 takes to VRAM, OAM, palette and uncached main RAM in builds of sim/ds/a9fab.sh, nothing beside it
cd "$(dirname "$0")/../.."; O=build/a9fab/pace; mkdir -p $O
for t in vram:0x06800000 oam:0x07000000 pal:0x05000000 main:0x02430000; do for k in 256 512; do f=$O/${t%%:*}$k
  printf '.syntax unified\n.arm\n.include "cp15.inc"\n.global _start\n_start:\n msr cpsr_c, #0xD3\n CP15_REGIONS\n CP15_ENABLE\n ldr r12, =%s\n ldr lr, =%s\n1: stmia r12, {r0-r7}\n subs lr, lr, #1\n bne 1b\n ldr r1, =0x0F000000\n str r11, [r1]\n1: b 1b\n .ltorg\n' ${t##*:} $k > $f.s
  clang --target=armv5te-none-eabi -c -Wa,-I,sim/arm/tests $f.s -o $f.o && ld.lld --image-base=0 -Ttext=0x02000000 --entry=_start $f.o -o $f.elf && llvm-objcopy -O binary $f.elf $f.bin && python3 sim/arm/tools/mkhex.py $f.hex $f.bin@0x02000000 || exit 1; done; done
for d in "$@"; do l="$d:"; for n in vram oam pal main; do for k in 256 512; do c[$k]=$(build/a9fab/$d/Vtb_dma_engine +img9=$PWD/$O/$n$k.hex +nodma +quiet | grep -o "clocks=[0-9]*" | cut -d= -f2); done
  l="$l $n $(python3 -c "print(round((${c[512]} - ${c[256]}) / 512, 2))")"; done; echo "$l"; done
