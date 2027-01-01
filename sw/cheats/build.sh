#!/bin/bash
# build.sh [DIR] [OUT]: sw/cheats -> nds_cheat.bin, 16 KiB (cheat.h)
set -e; cd "$(dirname "$0")"; o=${1:-/tmp/cheat_build}; out=${2:-nds_cheat.bin}; mkdir -p $o
python3 ../../tools/ds-tests/mkfont.py $o/font.h; F="${CDEF:-} -I$o -Os -ffreestanding -nostdlib -fno-builtin -marm -mno-unaligned-access -fomit-frame-pointer -fno-jump-tables -Wall -Wno-int-to-pointer-cast"
clang --target=armv4t-none-eabi -mcpu=arm7tdmi -c run7.s -o $o/run7.o
clang --target=armv4t-none-eabi -mcpu=arm7tdmi -c entry7.s -o $o/entry7.o
clang --target=armv5te-none-eabi -mcpu=arm946e-s $F -c read9.c -o $o/read9.o
clang --target=armv5te-none-eabi -mcpu=arm946e-s -c entry9.s -o $o/entry9.o
ld.lld -e head -T cheat.ld $o/entry7.o $o/run7.o $o/read9.o $o/entry9.o -o $o/cheat.elf -Map=$o/cheat.map
for s in seven nine head; do llvm-objcopy -O binary -j .$s $o/cheat.elf $o/$s.bin; done
python3 - $o $out <<'P'
import sys; o,out=sys.argv[1:]; r=lambda n: open(f'{o}/{n}.bin','rb').read()
a,b,c=r('seven'),r('nine'),r('head'); print(f'ARM7 {len(a)} of 2048, reader {len(b)}, header {len(c)} of 56')
open(out,'wb').write((a.ljust(0x800,b'\0')+b).ljust(0x3FC0,b'\0')+c.ljust(64,b'\0'))
P
