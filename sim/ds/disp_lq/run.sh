#!/bin/bash
# The 2D line queue (nds_disp LQ) against nds_disp without it: tb.cpp. OUT_DIR (default build/disp-lq); VERILATOR; NOBUILD=1: the programs there; P=N: N runs at a time
set -uo pipefail; SELF=$(realpath "$0"); cd "$(dirname "$0")/../../.."; B=${1:-build/disp-lq}; mkdir -p "$B/mut"; bad=0; V=${VERILATOR:-tools/verilator-locked}
python3 sim/ds/disp_lq/mutate.py rtl "$B/mut" || exit 1
build() { # NAME "LQ LQO LQL [LQH]" [mutated]
  local d=rtl/ds/nds_disp.sv g=rtl/gpu2d/gpu2d.sv; [ -n "${3:-}" ] && { d=$B/mut/ds/nds_disp.sv; g=$B/mut/gpu2d/gpu2d.sv; }
  "$V" --cc --exe --build -j "${J:-8}" -O3 --assert --x-assign fast --x-initial fast -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN --top-module tb_lq --prefix Vlq -Mdir "$B/$1" $(set -- $2; echo "-GLQ=$1 -GLQO=$2 -GLQL=$3 -GLQH=${4:-0}") \
    rtl/gpu2d/gpu2d_pkg.sv rtl/ds/nds_ram.sv rtl/gpu2d/gpu2d_ram.sv rtl/gpu2d/gpu2d_cache.sv rtl/gpu2d/gpu2d_bg.sv rtl/gpu2d/gpu2d_obj.sv "$g" rtl/ds/nds_disp_refs.sv "$d" rtl/ds/nds_l3d_xscroll.sv \
    sim/ds/disp_lq/tb.sv "$PWD/sim/ds/disp_lq/tb.cpp" -o tb_lq > "$B/$1.log" 2>&1 || { grep -E "rror" "$B/$1.log" | head; echo "BUILD FAILED: $1"; exit 1; }; }
[ -n "${NOBUILD:-}" ] || { build off "0 0 0"; build on "1 0 0"; build mut "1 0 0" m; build ol "1 1 1 1"; build ol0 "1 1 1"; build o "1 1 0"; build l "1 0 1"; build mol "1 1 1 1" m; }
# (P: this script once more to list the runs, PASS=list; then the runs; then once more to judge them, PASS=read)
sim() { # NAME PROGRAM ARGUMENTS; their exit code
  local n=$1 e=$2; shift 2; case ${PASS:-} in list) echo "$n $e $*" >> "$B/runs"; return 0;; read) return "$(cat "$B/$n.rc")";; esac; "$B/$e/tb_lq" out="$B/$n.txt" "$@" > "$B/$n.log" 2>&1; }
if [ -n "${P:-}" ] && [ -z "${PASS:-}" ]; then
  : > "$B/runs"; NOBUILD=1 PASS=list bash "$SELF" "$B" > /dev/null 2>&1; echo "$(wc -l < "$B/runs") runs, $P at a time"
  one() { local n=$1 e=$2; shift 2; : > "$B/$n.rc"; "$B/$e/tb_lq" out="$B/$n.txt" "$@" > "$B/$n.log" 2>&1; echo $? > "$B/$n.rc"; }; export -f one; export B
  xargs -P "$P" -L 1 bash -c 'one "$@"' one < "$B/runs"; NOBUILD=1 PASS=read exec bash "$SELF" "$B"; fi
run() { local n=$1 e=$2; shift 2; sim "$n" "$e" "$@" || { echo "BAD  $n: $(grep -m1 -E 'rror|STUCK' "$B/$n.log" | cut -c1-200)"; bad=$((bad + 1)); }; }
diffs() { python3 -I -c "import sys; a, b = [open(x).read().split('\n') for x in sys.argv[1:]]; print(sum(x != y for x, y in zip(a, b)) + abs(len(a) - len(b)) if min(len(a), len(b)) > 9 else 'nothing to compare')" "$B/$1.txt" "$B/$2.txt"; }
want() { local t=$1 a=${2:-none} op=$3 b=$4; if [[ "$a" =~ ^[0-9]+$ ]] && [ "$a" "$op" "$b" ]; then echo "ok   $t ($a)"; else echo "BAD  $t: $a, not $op $b"; bad=$((bad + 1)); fi; }
n() { [ "${PASS:-}" != list ] || { echo 0; return; }; sed -n "s/.*[^0-9]\([0-9][0-9]*\) $2.*/\1/p" "$B/$1.log" | head -1; }
F="frames=${FRAMES:-12}"; D="dw=16 dc=4"
run ref off lq=0 lat=1 $F $D
want "the reference: late lines" "$(n ref 'late marks')" -eq 0; want "  lines not whole when shown" "$(n ref 'lines not whole')" -eq 0; want "  DMA starts lost" "$(n ref 'starts lost')" -eq 0
want "  pictures without 192 pulses" "$(n ref 'pictures without')" -eq 0; want "  words beside a job" "$(n ref 'words beside')" -eq 0
run fast on lat=1 $F $D; want "the queue, fast VRAM: lines unlike the reference" "$(diffs fast ref)" -eq 0
SL="lat=2 stall=4300"                                                                          # (one line in eight takes up to 1.8 lines)
run off_slow off lq=0 $SL $F $D; want "without it, one line in eight slow: DMA starts lost" "$(n off_slow 'starts lost')" -gt 0
run slow on $SL $F $D; want "the queue, the same: lines not whole when shown" "$(n slow 'lines not whole')" -eq 0; want "  lines unlike the reference" "$(diffs slow ref)" -eq 0
want "  DMA starts lost" "$(n slow 'starts lost')" -eq 0; want "  words beside a job" "$(n slow 'words beside')" -eq 0; want "  hb_wait in the picture" "$(n slow 'clocks hb_wait')" -eq 0
want "  pixels out of order" "$(n slow 'out of order')" -eq 0; want "  extra lines too late" "$(n slow 'extra lines')" -eq 0
run copy on $SL $F $D wr=3000; want "one screen's lines copied to SDRAM: overruns" "$(n copy 'stage overruns')" -eq 0; want "  lines unlike the reference" "$(diffs copy ref)" -eq 0
run copyx on lat=2 $F $D wr=600 wx=7000; want "one line in eight copied late: overruns" "$(n copyx 'stage overruns')" -eq 0; want "  lines unlike the reference" "$(diffs copyx ref)" -eq 0
run copyz on lat=2 $F $D wr=600 wx=9000; want "  still later (a line is given up now and then): overruns" "$(n copyz 'stage overruns')" -eq 0
run copy2 on lat=2 stall=3400 $F $D wr=1500 pair=1; want "both screens': overruns" "$(n copy2 'stage overruns')" -eq 0; want "  lines unlike the reference" "$(diffs copy2 ref)" -eq 0
run d3 on lat=2 $F $D d3=3500; want "late 3D lines: read before they were there" "$(n d3 '3D lines read')" -eq 0; want "  lines unlike the reference" "$(diffs d3 ref)" -eq 0
run ref0 off lq=0 lat=1 $F; BU="lat=2 stall=9000 every=1 at=0 from=60 to=75"; run burst on $BU $F
want "lines 60 to 75 much too slow: not whole when shown" "$(n burst 'lines not whole')" -gt 0; want "  the last of them" "$(sed -n 's/.*last \([0-9]*\)).*/\1/p' "$B/burst.log")" -lt 84
want "  lines unlike the reference after line 84" "$(python3 -I -c "
import sys
a, b = [open(x).read().split('\n') for x in sys.argv[1:]]
print(sum(x != y for x, y in zip(a, b) if x.split() and x.split()[1] != 'capture' and not 60 <= int(x.split()[1]) <= 84) + abs(len(a) - len(b)))" "$B/burst.txt" "$B/ref0.txt")" -eq 0
# (every line too slow for good, by a wait in each, or by a slower VRAM: some lines are given up, not more than without the queue)
OV="lat=2 stall=2900 every=1 at=0"; run over_off off lq=0 $OV $F; run over on $OV $F
want "every line much too slow: lines unlike the reference, against $(diffs over_off ref0) without the queue" "$(diffs over ref0)" -le "$(diffs over_off ref0)"
OW="lat=${LAT:-24}"; run slow_off off lq=0 $OW $F; run slow_on on $OW $F
want "a VRAM too slow: lines unlike the reference, against $(diffs slow_off ref0) without the queue" "$(diffs slow_on ref0)" -le "$(diffs slow_off ref0)"
echo "== planted bugs"
run m0 mut mut=0 $SL $F $D; want "the build with them, all off: lines unlike the reference" "$(diffs m0 ref)" -eq 0
what() { python3 sim/ds/disp_lq/mutate.py list | sed -n "s/^$1 //p"; }
caught() { # NUMBER WHAT(diff: lines unlike FILE; else a count of the last line, above MIN) FILE|MIN ARGUMENTS
  local k=$1 w=$2 f=$3 e; shift 3; sim "m$k" "${M:-mut}" mut="$k" $F "$@"; e=$?
  if [ $e != 0 ]; then
    if grep -qE "Assertion failed|STUCK" "$B/m$k.log"; then echo "ok     caught by a check: $(what "$k"): $(grep -m1 -E "Assertion failed|STUCK" "$B/m$k.log" | sed 's/.*Assertion failed in [^ ]*: //' | cut -c1-110)"; else echo "BAD  m$k: rc $e"; bad=$((bad + 1)); fi
  elif [ "$w" = diff ]; then want "  caught: $(what "$k"): lines unlike the right build's" "$(diffs "m$k" "$f")" -gt 0; else want "  caught: $(what "$k"): $w" "$(n "m$k" "$w")" -gt "$f"; fi; }
for k in 1 4 5 7 8 9 11 12 14 15 18; do caught $k diff ref $SL $D; done
caught 13 'words beside' 0 $SL $D; caught 2 'stage overruns' 0 lat=2 $D wr=600 wx=9000; caught 3 '3D lines read' 0 lat=2 $D d3=3500
caught 10 'pictures without' 0 $SL $D; caught 17 'pictures without' 0 $SL $D
caught 6 diff burst $BU; caught 20 diff burst $BU
caught 19 'lines not whole' "$(n slow_on 'lines not whole')" $OW; for k in 16 21; do caught $k 'lines not whole' "$(n over 'lines not whole')" $OV; done
echo "== LQO and LQL: the OBJ jobs from the line's start, the latch at the line's end"
W1="lt=1 oc=1 oe=1"; W2="lt=2 oc=2 oe=1"                                                       # (the same writes, as each build has to be given them for one picture: tb.cpp)
run r2 off lq=0 lat=1 $F $D $W1 ow=1; run r3 off lq=0 lat=1 $F $D $W1
ck() { want "$1: lines unlike the reference" "$(diffs $2 $3)" -eq 0; want "  lines not whole when shown" "$(n $2 'lines not whole')" -eq 0; want "  DMA starts lost" "$(n $2 'starts lost')" -eq 0
  want "  words beside a job" "$(n $2 'words beside')" -eq 0; want "  hb_wait in the picture" "$(n $2 'clocks hb_wait')" -eq 0; want "  extra lines too late" "$(n $2 'extra lines')" -eq 0; }
run o2 ol lat=1 $F $D $W2 ow=2; ck "both, fast VRAM, OAM written in the HBlanks" o2 r2
run oo o lat=1 $F $D lt=1 oc=2 oe=1 ow=2; ck "LQO alone" oo r2; run ll l lat=1 $F $D lt=2 oc=1 oe=1 ow=1; ck "LQL alone" ll r2
run o3 ol $SL $F $D $W2; ck "both, one line in eight slow" o3 r3
run o4 ol lat=2 $F $D $W2 wr=600 wx=7000; ck "both, one line in eight copied late" o4 r3; want "  overruns" "$(n o4 'stage overruns')" -eq 0
run o5 ol lat=2 $F $D $W2 d3=3500; ck "both, late 3D lines" o5 r3; want "  read before they were there" "$(n o5 '3D lines read')" -eq 0
# (Fast Forward jumps over the last clocks of a line, so its pictures have no writes there, and neither has what they are compared with: eb=0)
run reff off lq=0 lat=1 $F $D eb=0; run r3f off lq=0 lat=1 $F $D $W1 eb=0
run ff off lq=0 lat=1 $F $D ff=1; want "Fast Forward without the queue: lines unlike the reference" "$(diffs ff reff)" -eq 0; T=$(n ff 'clocks in all')
run ff1 on lat=1 $F $D ff=1; want "  with it: lines unlike the reference" "$(diffs ff1 reff)" -eq 0; want "  clocks, against $T without" "$(n ff1 'clocks in all')" -le $((T * 101 / 100))
run ff2 ol lat=1 $F $D $W2 ff=1; want "  LQO and LQL: lines unlike the reference" "$(diffs ff2 r3f)" -eq 0; want "  clocks" "$(n ff2 'clocks in all')" -le $((T * 101 / 100))
# Fast Forward again, with lines that take longer than the DS gives them. If the raster waits at the line's end however long it takes (fw=2), none may be lost. nds_ff WAIT2D waits
# for no more than its jumps have saved (fw=1): not more lines are lost than without Fast Forward
fwt() { # NAME WHAT REFERENCE BUILD ARGUMENTS: without the wait something is lost, with it nothing
  local n=$1 t=$2 r=$3 b=$4; shift 4; run ${n}0 $b "$@" ff=1; run ${n}1 $b "$@" ff=1 fw=2; run ${n}2 $b "$@" ff=1 fw=1; run ${n}3 $b "$@" eb=0
  if [ $n = ff3 ]; then want "Fast Forward, $t: 3D lines read before they were there without the wait" "$(n ${n}0 '3D lines read')" -gt 0; else want "Fast Forward, $t: lines unlike the reference without the wait" "$(diffs ${n}0 $r)" -gt 0; fi
  want "  with it: lines unlike the reference" "$(diffs ${n}1 $r)" -eq 0; want "  3D lines read before they were there" "$(n ${n}1 '3D lines read')" -eq 0
  want "  DMA starts lost" "$(n ${n}1 'starts lost')" -eq 0; want "  words beside a job" "$(n ${n}1 'words beside')" -eq 0; echo "     clocks held $(n ${n}1 'clocks held') of $(n ${n}1 'clocks in all')"
  want "  with the wait as nds_ff has it: lines not whole, against $(n ${n}3 'lines not whole') without Fast Forward" "$(n ${n}2 'lines not whole')" -le "$(n ${n}3 'lines not whole')"; }
run refg off lq=0 lat=1 $F eb=0 $W1
run fw0 ol lat=1 $F $D $W2 ff=1 fw=1; want "Fast Forward with the wait, nothing slow: lines unlike the reference" "$(diffs fw0 r3f)" -eq 0; want "  clocks, against $(n ff2 'clocks in all') without" "$(n fw0 'clocks in all')" -le $(($(n ff2 'clocks in all') * 1001 / 1000))
fwt fa "one line in eight takes two lines, a DMA" r3f ol lat=2 stall=6500 $F $D $W2
fwt fb "every line slow" refg ol lat=2 stall=2900 every=1 at=0 $F $W2
fwt fc "every line slow, a DMA behind each" r3f ol lat=2 stall=2000 every=1 at=0 $F dw=16 dc=150 $W2
fwt fd "a VRAM too slow" refg ol lat=24 $F $W2
fwt fe "a DMA longer than a line" r3f ol lat=2 $F dw=16 dc=330 $W2
fwt ff3 "slow 3D lines" r3f ol lat=2 $F $D $W2 d3=8000
fwt fh "every line a little slow, a DMA behind each" r3f ol lat=2 stall=1500 every=1 at=0 $F $D $W2
for k in fa2 fh2; do want "  as nds_ff has it: lines unlike the reference ($k)" "$(diffs $k r3f)" -eq 0; done
fwt fg "the queue alone, the same" reff on lat=2 stall=6500 $F $D
run o6 ol $OV $F; want "every line much too slow: not whole when shown, against $(n over 'lines not whole') of LQ alone" "$(n o6 'lines not whole')" -le "$(($(n over 'lines not whole') * 11 / 10))"
run o7 ol $OW $F; want "a VRAM too slow: the same, against $(n slow_on 'lines not whole')" "$(n o7 'lines not whole')" -le "$(($(n slow_on 'lines not whole') * 11 / 10))"
wins() { python3 -I -c "
import re, sys
def rd(f):
    p = {}
    for l in open(f):
        if l.split(): p.setdefault(int(l.split()[0]), []).append(l)
    return p
a, b, t = [rd(x) for x in sys.argv[1:]]
c = {}                                                   # (three registers at 40 clocks, each in three pictures: some don't show it)
for k in sorted(t): c.setdefault(k % 120, set()).add('=' if a[k] == b[k] == t[k] else 'n' if t[k] == a[k] else 'a' if t[k] == b[k] else '?')
r = ''.join('?' if '?' in c[k] else 'x' if c[k] >= {'n', 'a'} else 'n' if 'n' in c[k] else 'a' if 'a' in c[k] else '=' for k in sorted(c))
late = sum(not re.fullmatch('n*x?a*', r[i:i + 40].replace('=', '').replace('?', '')) for i in (0, 40, 80))      # (the next line's before the one after's)
print(r, r.count('?') + late, min(r.count('n'), r.count('a')))" "$B/wi1.txt" "$B/wi2.txt" "$B/$1.txt"; }
WF="lat=1 frames=360 x=0 sk=0"; for i in 1 2; do run wi$i off lq=0 $WF wi=$i; done; run wi3 ol $WF wi=3; w=$(wins wi3)
echo "     by clock from 4,240 on, BG2X, BG3Y and WINxH (n: shows on the next line, a: on the one after, x: one or the other): ${w%% *}"
want "one write about the latch's clock: clocks at which it is neither" "$(echo "$w" | cut -d' ' -f2)" -eq 0; want "  seen on both sides of it" "$(echo "$w" | cut -d' ' -f3)" -gt 5
echo "== planted bugs"; M=mol
run m0o mol mut=0 $SL $F $D $W2; want "the build with them, all off: lines unlike the reference" "$(diffs m0o r3)" -eq 0
# the 3D's reads beside the 2D's (10 clocks a block) make the lines too long; they pause while the queue is behind (nds_gpu3d TXH)
G3="lat=2 g3=10 stall=1500"
run g0 ol0 $G3 $F $D $W2; want "the 3D's reads in front of every block: lines unlike the reference" "$(diffs g0 r3)" -gt 0
run g1 ol0 $G3 hold=1 $F $D $W2; want "  with their pause, without LQH" "$(diffs g1 r3)" -gt 0
run g2 ol $G3 hold=1 $F $D $W2; ck "  with both" g2 r3; echo "     of the blocks $(n g2 'blocks in the pause') in the pause"
caught 47 diff r3 $G3 hold=1 $D $W2; caught 49 diff r3 $G3 hold=1 $D $W2; caught 48 'lines not whole' "$(n o6 'lines not whole')" $OV
caught 50 'lines not whole' "$(n o7 'lines not whole')" $OW
# the picture's last lines slow: line 191's sprites are drawn in the vertical blank
EN="lat=2 stall=4000 every=1 at=0 from=190 to=192"; run o8 ol $EN $F $D $W2; want "lines 190 to 192 slow: DMA starts lost" "$(n o8 'starts lost')" -eq 0
caught 51 diff o8 $EN $D $W2; caught 52 diff r2 lat=1 $D $W2 ow=2
for k in 22 23 24 25 27 28 29 30 31 32 33 35 36 37 39 40 41 42; do caught $k diff r2 lat=1 $D $W2 ow=2; done; OS="lat=2 stall=6500 every=4 at=1"; run o9 ol $OS $F $D $W2; caught 26 diff o9 $OS $D $W2; caught 34 diff r3f lat=1 $D $W2 ff=1
caught 46 'clocks in all' $((T * 101 / 100)) lat=1 $D $W2 ff=1
caught 43 '3D lines read' 0 lat=2 $D $W2 d3=8000 ff=1 fw=2; caught 44 diff refg lat=2 stall=2900 every=1 at=0 $W2 ff=1 fw=2; caught 45 diff refg lat=2 stall=2900 every=1 at=0 $W2 ff=1 fw=2
run m38 mol mut=38 $WF wi=3; want "  caught: $(what 38): clocks at which it is neither" "$(wins m38 | cut -d' ' -f2)" -gt 0
echo "== $bad BAD"; [ $bad = 0 ]
