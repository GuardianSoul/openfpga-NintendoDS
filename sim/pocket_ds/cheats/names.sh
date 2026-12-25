#!/bin/bash
# The cheats of one copy of a game (CheatManager_Pocket docs/cheat-file.md, "The name check") on the whole core: SERV's firmware asks the Pocket for
# the started file's name, sw/cheats/read9.c takes that copy's list, else the one for all copies. sw/tests/cheat checks what its codes did.
#   names.sh build | run NAME..      own: this copy's list is the right one, the others wrong; none: the Pocket has no name, the list for all
# copies is right; other: another copy's name; restart: own, and the DS off and on again; mut: own, the firmware puts the name elsewhere (must FAIL)
cd "$(dirname "$0")/../../.."; O=build/cheats/names; mkdir -p $O; export SIM_CFLAGS=${SIM_CFLAGS:--O2 -march=native}
R="nice -n 10 python3 sim/pocket_ds/run.py --plus skipfw --plus noclear --plus stop_done --core-param CHEATS=1 --obj-root $O/obj"
N="Pokémon v1.1 (France)"; P="/Assets/nds/common/Vol. 2/$N.nds"
if [ "$1" = build ]; then make -s build/ds-tests/cheat.nds build/ds-tests/cheatoff.nds; exec $R --rom build/ds-tests/cheat.nds --out $O/b --build-only; fi
python3 - $O "$N" <<'P'
import sys, pathlib; sys.path.insert(0, 'tools/ds'); from cheatfile import cheat_file
o, n = sys.argv[1:]; t = pathlib.Path('sw/tests/cheat/list.txt').read_text(); i = t.index('[TSCH]\n') + 7; good = t[i:]; bad = '02300000 BAD00003\n'
w = lambda f, s: pathlib.Path(o, f).write_bytes(cheat_file(s))
w('own.bin', f'[TSCH Another copy]\n{bad}[TSCH {n}]\n{good}[TSCH.0]\n{bad}[TSCH]\n{bad}'); w('all.bin', f'[TSCH Another copy]\n{bad}[TSCH {n}]\n{bad}[TSCH]\n{good}')
P
shift; for r; do
  f=own; c=cheat; F=36; a=(--plus "romname=$P")
  case $r in none) f=all; a=();; other) f=all; a=(--plus "romname=/Assets/nds/common/$N (Rev 1).nds");; restart) c=cheatoff; F=90; a+=(--plus clear2 --plus timeout_ms=3000);;
    mut) mkdir -p $O/m; sed 's/^#define CHT_NM  0xF2800u/#define CHT_NM  0xF2880u/' sw/scpu/cache.c > $O/m/cache.c; cmp -s $O/m/cache.c sw/scpu/cache.c && exit 1
      clang --target=riscv32 -march=rv32i -mabi=ilp32 -O2 -ffreestanding -nostdlib -fno-builtin -Isw/scpu -fuse-ld=lld -Wl,--relax-gp -Wl,-T,sw/scpu/link.ld sw/scpu/start.s $O/m/cache.c -o $O/m/m.elf || exit 1
      llvm-objcopy -O binary $O/m/m.elf $O/m/m.bin; a+=(--scpu $O/m/m.bin);; esac
  $R --rom build/ds-tests/$c.nds --cheats $O/$f.bin --out $O/$r --no-build --frames $F "${a[@]}" > $O/$r.log 2>&1
  echo "== $r rc $? $(date +%T)"; grep -aE "APF 0190|CHEATS on|RESTART|^PASS|^FAIL|^result|atal|rror|TIMEOUT" $O/$r.log | cut -c1-160
done
