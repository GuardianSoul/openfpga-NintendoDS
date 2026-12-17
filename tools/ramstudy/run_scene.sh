#!/bin/bash
# tools/ramstudy/run_scene.sh SCENE ROM STATE: census traces (frames 2-9), the three cache models, traces deleted
set -u
M=/home/user/Git/NDS_Pocket; H=$(cd "$(dirname "$0")" && pwd)
W=${RAMSTUDY_DIR:-/path/to/sd-card/nds-geo-study}; C=${CENSUS:-$M/build/census-melonds/build/census}
s=$1; rom=$2; st=$3; D=$W/run/$s; rm -rf "$D"; mkdir -p "$D"
nice -n 10 $C --bios9 $M/roms/bios9.bin --bios7 $M/roms/bios7.bin --firmware $M/roms/firmware.bin --rom $M/roms/$rom \
  --script /dev/null --out "$D/out" --load-state $M/build/census/states/$st --frames 10 \
  --trace-dir "$D" --trace-op 1 --trace-from-frame 2 --trace-insns 80000000 --tex-trace "$D/tex.bin" --tex-trace-first 2 > "$D/census.log" 2>&1 \
  || { echo "== $s census failed"; tail -3 "$D/census.log"; rm -rf "$D"; exit 1; }
{
  echo "== $s ($rom, $st) $(du -sh "$D" | cut -f1)"
  nice -n 10 python3 "$H/texmodel.py" "$D/tex.bin"
  nice -n 10 python3 "$H/icache9.py" "$D" 8
  nice -n 10 python3 "$H/a7cache_model.py" "$D" --frames 8 --configs 512/1:256/1,2048/1:1024/1,4096/4:2048/4,8192/4:4096/4
} 2>&1
rm -rf "$D"
