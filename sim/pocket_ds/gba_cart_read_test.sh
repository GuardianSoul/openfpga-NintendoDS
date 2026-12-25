#!/usr/bin/env bash
# A GBA cartridge's save read by the ARM9 through the whole core and the Pocket's pins (tb_ds_pocket +cartflash):
# gbasave.nds (built with -DQUICK) must find 28 good sectors; the mutant GBA_RDLOW_MUT (byte loads sent word-aligned) must not.
#   gba_cart_read_test.sh OUT_DIR gbasave_quick.nds flash_bytes.hex
set -uo pipefail
cd "$(dirname "$0")/../.."
o=$(realpath -m "$1"); mkdir -p "$o"
one() { python3 sim/pocket_ds/run.py --rom "$2" --nodebug --frames 45 --out "$o/$1" --obj-root "$o/obj" --slot2 2 \
        --plus cartflash="$(realpath "$3")" --wwatch 23F0000 "${@:4}" > "$o/$1.out" 2>&1; }
one fixed "$2" "$3" & one mutant "$2" "$3" --define GBA_RDLOW_MUT & wait
for n in fixed mutant; do echo "== $n"; grep -hiE "23f00|fatal|Error" "$o/$n.out" | tail -6 | cut -c1-160; ls "$o/$n"/*.png 2>/dev/null | tail -2; done
