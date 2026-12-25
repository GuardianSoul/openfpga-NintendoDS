#!/bin/bash
# sim/pocket_ds/ring_wait/sweep.sh: the builds (RA, HOTR, CAPF), then each load (L=text: only those whose options hold it) on each of them, one at a time
cd "$(dirname "$0")/../../.."; B=sim/pocket_ds/ring_wait/build.sh
$B a; $B b -GRA=1; $B c -GCAPF=1; $B d -GRA=1 -GCAPF=1; $B e -GRA=1 -GCAPF=2; $B m -GRA=1 +define+RING_RA_MUT; $B n -GRA=1 -GCAPF=1 +define+CAP_FIRST_MUT
while IFS='|' read -r n a; do case "$a" in *"$L"*) ;; *) continue ;; esac; echo "== $n: $a"; for t in ${T:-a b c d}; do nice -n 10 build/ring-wait/$t/Vtb_ring_wait $a | grep -v "^- "; done; done <<'L'
bus free but for the ring, raster far ahead|+rast=1538
raster at the display's pace|+rast=4200
+ blocks back to back|+rast=4200 +blk=1
+ blocks, bottom screen|+rast=4200 +blk=1 +vw=1
+ blocks, bottom screen, capture (Burnout's race)|+rast=4200 +blk=1 +vw=1 +cap=1 +capn=8
the same, raster faster|+rast=2600 +blk=1 +vw=1 +cap=1 +capn=8
the same, raster at full speed|+rast=1538 +blk=1 +vw=1 +cap=1 +capn=8
the same + card words at the Pocket's fastest|+rast=2600 +blk=1 +vw=1 +cap=1 +capn=8 +card=40
the same + posts in one row|+rast=2600 +blk=1 +vw=1 +cap=1 +capn=8 +card=40 +post=12
the same + scattered posts|+rast=2600 +blk=1 +vw=1 +cap=1 +capn=8 +card=40 +post=12 +scat=1
rotated: two bottom lines, video reads|+rast=2600 +blk=1 +vw=2 +cap=1 +capn=8 +card=40 +p0=64
all of it|+rast=2600 +blk=1 +vw=2 +cap=1 +capn=8 +card=40 +p0=64 +post=12 +scat=1
L
echo "== planted bugs: the wrong block asked for (wrong), two words in one clock (lost)"; for t in m n; do nice -n 10 build/ring-wait/$t/Vtb_ring_wait +rast=2600 +blk=1 +vw=1 +cap=1 +capn=8; done | grep -v "^- "
