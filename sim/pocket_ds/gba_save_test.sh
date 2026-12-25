#!/usr/bin/env bash
# The GBA slot's save (sw/scpu/cache.c gba_save, nds_apf_host GBA_ID) on the whole core, cold boot to the ROM cache's ready:
#   full   a 128 KiB save: the .gba's path asked for, the .sav opened, all of it in the flash's SDRAM; the DS writes, it is written back
#   short  a 32 KiB save (another save type): the flash erased, the file never written; none: no file; nogba: no .gba
# Every case: the DS card's header block intact in the ROM cache. LATE=FILE: a fifth, `late`, with the firmware built
# -DGSV_LATE_MUT (NDSPlay063dt's first boot image: the header wiped), which must show it wrong
#   gba_save_test.sh OUT_DIR [ROM.nds]; MUT=NAME builds a mutant (HOST_WOK_MUT: `short` must fail)
set -uo pipefail
cd "$(dirname "$0")/../.."
o=${1:?}; rom=${2:-/home/user/Git/NDS_Pocket/roms/mkds.nds}; mkdir -p "$o"; g=build/gsv
one() { local n=$1; shift
    python3 sim/pocket_ds/run.py --rom "$rom" --nodebug --frames 90 --out "$o/$n" --obj-root "$o/obj" ${MUT:+--define $MUT} \
        --plus gsvtest --plus gbapoke=4 "$@" > "$o/$n.out" 2>&1; }
F="--plus gbasav=$PWD/$g"
one full --gba $g/rom.gba --slot2 1 $F/full.hex --plus gbasavsize=131072 &
sleep 2
one short --gba $g/rom.gba --slot2 1 $F/short.hex --plus gbasavsize=32768 &
one none --gba $g/rom.gba --slot2 1 & one nogba &
[ -z "${LATE:-}" ] || one late --scpu "$LATE" &
wait
for n in full short none nogba ${LATE:+late}; do echo "== $n"; grep -hE "APF 0?19|GSV|GBA save|fatal|Error" "$o/$n.out" | cut -c1-170; done
