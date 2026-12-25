#!/usr/bin/env bash
# places.sh take FIT_DIR ROOT: places.qsf = the cell places of the finished fit named in the file kept, for the cells that this netlist still has.
# places.sh again FIT_DIR ROOT: the fitter refused some: places.qsf without the cells that its log (fit.log) names.
# places.sh check FIT_DIR ROOT: after the fit, how many of them are where they were?
# build_ds.sh calls them inside the queued fit (seed letter o, README.md); never start them by hand. The kept folder is only read.
set -u
what=$1; out=$(cd "$2" && pwd); root=$3; here=$root/tools/fit/places; top=apf_top
cd "$out" || exit 1
opt() { sed -n "s/^$1=//p" "$here/kept" | tail -1; }
say() { echo "PLACES: $*"; }
no() { say "stopped: $*"; rm -rf "$out.places" "$out.fetched"; exit 1; }
# places FOLDER FILE: the places of the finished fit in FOLDER, from a copy: the command writes into the project's settings
places() {
  rm -rf "$out.places"; mkdir "$out.places" || no "no folder for the copy"
  (cd "$1" && tar cf - --exclude=./netopt --exclude=./free --exclude=./package --exclude='./*.log' --exclude='./*.vqm' .) | tar xf - -C "$out.places" || no "no copy of $1 could be made"
  ( cd "$out.places" || exit 1
    sed -i '/^set_location_assignment/{/ PIN_/!d}' $top.qsf       # the few that the project sets itself come back with the rest
    timeout -k 30 900 quartus_cdb $top --back_annotate=lc > "$out/places_$what.log" 2>&1
    grep '^set_location_assignment' $top.qsf | grep -v ' PIN_' > "$2"; )
  rm -rf "$out.places"
  [ -s "$2" ] || no "no places: $(grep -a "^Error" "$out/places_$what.log" | head -2 | cut -c1-200 | tr '\n' '|')"
}
# the settings from the kept fit's places, its netlist, this netlist and the cells to free
settings() {
  python3 "$here/places.py" places_old.txt places_old.vqm $top.vqm $top.qsf places.qsf places_free.txt > places_taken.log 2>&1; r=$?
  say "$1$(head -1 places_taken.log | cut -c1-240)"; sed 's/^/  /' places_taken.log | cut -c1-300
  [ $r = 0 ] || no "too few of the cells"
}

case $what in
  take)
    f=$(opt folder)
    if [ ! -d "$f" ] && [ -n "${SRC_HOST:-}" ]; then      # it is on the machine that the job has its source from
      rm -rf "$out.fetched"; rsync -a "$SRC_HOST:$f/" "$out.fetched/" || no "$f could not be fetched from $SRC_HOST"; f=$out.fetched
    fi
    [ -s "$f/db/$top.cmp.cdb" ] || no "no finished fit in $f"
    while read -r sum name; do
      echo "$sum  $f/$name" | sha256sum -c --status 2>/dev/null || no "$name is not the file that was looked at"
    done < <(sed -n 's/^sha256=//p' "$here/kept")
    places "$f" "$out/places_old.txt"
    cp "$f/$top.vqm" places_old.vqm || no "the netlist of $f could not be copied"
    rm -rf "$out.fetched"; : > places_free.txt
    settings "from $(opt from): " ;;
  again)
    # the cells that the refusal lists, by any of their names; of a refused ALM first the registers: freeing one adder cell frees its whole chain.
    # Too many LABs in all: the LABs that hold the least are freed, more of them each time ("sparse N", places.py)
    python3 - "$here" $top.vqm <<'P' > places_free.new || no "the refusal could not be read"
import re, sys
sys.path.insert(0, sys.argv[1]); sys.dont_write_bytecode = True
from places import netlist
cells, names = netlist(sys.argv[2]); free = {l.strip() for l in open('places_free.txt')} - {''}; more = set()
log = open('fit.log', errors='replace').read()
m = re.search(r'^Error \(170012\): Fitter requires (\d+) LABs? to implement the design, but the device contains only (\d+)', log, re.M)
if m: more.add('sparse %d' % (max([int(l.split()[1]) for l in free if l.startswith('sparse ')] or [0]) + 3 * (int(m[1]) - int(m[2])) + 5))
for e in re.split(r'\n(?=Error \()', log):
    if not e.startswith('Error ('): continue
    named = {names[x] for x in re.findall(r'^\s*Info \(170000\): Node "([^"]*)"', e, re.M) if x in names} - free
    regs = {i for i in named if cells[i][0] == 'dffeas'} if 'single ALM' in e.split('\n')[0] else set()
    more |= regs or named
for l in sorted(free | more): print(l)
P
    cmp -s places_free.new places_free.txt && no "the refusal names no cell that has a place: $(grep -a "^Error" fit.log | head -2 | cut -c1-200 | tr '\n' '|')"
    mv places_free.new places_free.txt
    settings "again: " ;;
  check)
    places "$out" "$out/places_new.txt"
    python3 - places.qsf places_new.txt <<'P'
import re, sys
def read(f): return {m[2]: m[1] for m in (re.match(r'\s*set_location_assignment\s+(\S+)\s+-to\s+"?(.*?)"?\s*$', l) for l in open(f, errors='replace')) if m}
a, b = read(sys.argv[1]), read(sys.argv[2])
for k in list(b): b.setdefault(re.sub(r'(~|_I)[A-Z][A-Z_]*\d*$', '', k), b[k])     # a line for each output of a block or an ALM: name~PORTBDATAOUT3
a = {k: v for k, v in a.items() if k in b}
same = sum(b[k] == v for k, v in a.items()); lab = lambda p: re.sub(r'^[A-Z0-9]+_(X\d+_Y\d+).*', r'\1', p)
print('PLACES: after the fit %d of %d cells are exactly where they were, %d more in the same LAB or block' % (same, len(a), sum(b[k] != v and lab(b[k]) == lab(v) for k, v in a.items())))
P
    rm -f places_new.txt ;;
esac
exit 0
