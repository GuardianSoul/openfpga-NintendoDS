#!/usr/bin/env bash
# snd_load.sh: a save state's load and what the sound engine kept of the game before (snd_load.cpp). ss7.c's places() and put_back() as they are must pass; as
# before (SND_LEFT_MUT: the sound off as the channels are cleared) it must leave a held level.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1; w=$PWD/build/snd_load; rm -rf "${w:?}/new" "${w:?}/old"; mkdir -p "$w/new" "$w/old"; ok=1
python3 -I - sw/savestate/ss7.c "$w" <<'P' || exit 1
import sys
s = open(sys.argv[1]).read()
def cut(a, b): assert s.count(a) == 1, a; i = s.index(a); return s[i:s.index(b, i)]
f = cut('#define CH(c)', 'u32 main7(void)'); r = cut('    if (S->go == GO_LOAD) { b16(0x308);', '    for (u32 i = 0; i < 4; i++)'); assert 'put_back();' in r and 'b16(0x508)' in r
r += cut('    b16(0x500);', '\n') + '\n'        # (SOUNDCNT, after the DMAs and IF)
for n, d in (('new', ''), ('old', '#define SND_LEFT_MUT\n')):
    open(f'{sys.argv[2]}/{n}/fns.h', 'w').write(d + f); open(f'{sys.argv[2]}/{n}/block.h', 'w').write(r)
P
P="-GCAPTURE=1 -GCAP_DS=1 -GHOLD_DS=2 -GSHORT_DS=1 -GLAST_DS=1 -GPAN_W0=1 -GBUSY_RAM=1 -GTM=63 -GNM=1 ${SND_RUN1:+-GRUN1=1}"      # (SND_RUN1=1: the run state in one M10K)
for v in new old; do
    tools/verilator-locked --cc --exe --build -j 4 -O3 -Wno-fatal -Wno-lint -Wno-style --x-assign fast --x-initial fast --top-module sound $P --Mdir "$w/$v/o" -CFLAGS "-std=c++17 -O2 -I$w/$v" \
        rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv rtl/sound/sound_ram.sv rtl/sound/sound.sv "$PWD/sim/savestate_snd/snd_load.cpp" > "$w/$v.log" 2>&1 || { echo "$v: build failed"; grep -m5 -i error "$w/$v.log"; exit 1; }
    nice "$w/$v/o/Vsound" > "$w/$v.txt" 2>&1 &
done; wait
echo "== ss7.c"; cat "$w/new.txt"; echo "== before (SND_LEFT_MUT)"; cat "$w/old.txt"
grep -q "^SND_LOAD PASS" "$w/new.txt" || ok=0
grep -q "loads leave a level" "$w/old.txt" && grep -q "^SND_LOAD FAIL" "$w/old.txt" || { echo "the level left before is not seen"; ok=0; }
rm -rf "${w:?}/new/o" "${w:?}/old/o"
[ $ok = 1 ] && echo "SND_SS PASS" || { echo "SND_SS FAIL"; exit 1; }
