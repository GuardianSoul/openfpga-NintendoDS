#!/bin/bash
# tools/netopt/run.sh ROOT [TOP]: the netlist route. Run in a Quartus project directory right after quartus_map has
# synthesized the RTL (the normal flow). It
#   1. writes the post-map netlist (quartus_cdb --vqm),
#   2. merges nets proven to be the same function and simplifies cells on proven don't-cares, each step proven
#      (seqeq.py, replay.py): the result has the same registers, RAM, DSP, pins and PLLs and the same next-state
#      function for every register in every state,
#      then checks every path the timing analysis does not hold to one clock (xrob.py) and gives a pin that is less
#      defined there than after the RTL synthesis that synthesis's logic back (restore.py, proven by seqeq.py),
#   3. makes the project read that netlist in place of the RTL (PLLs still from RTL) and runs quartus_map again,
#   4. writes the netlist back once more and checks that it is the proven one, atom for atom (rtcheck.py),
#   5. compares every pin's buffer, as Quartus's simulation-netlist writer shows it, with the RTL synthesis's,
#   6. compares what the timing constraints see (every register and port of the timing netlist by name, and the
#      messages of reading the SDC files) with the RTL synthesis's.
# Any failed proof or check ends the build (exit 1); there is no fallback to an unproven netlist.
# NETOPT_ITER (2) passes. NETOPT_WORKERS processes; if it is not set, a third of the machine's threads, four to ten, and no more than there are GB of
# memory free beyond 8 (xrob.py and firstedge.py: two at least, one for 4 GB). The number changes the time alone. NETOPT_KEEP=1 keeps the
# intermediate netlists in netopt/. NETOPT_SEQ=1 (seed letter Y) first removes the registers proven 0 from power-up
# on: that step is equivalent from power-up on, the rest in every state.
# NETOPT_ROUNDS=2 (seed letter A): after the restructuring step one more pass and the restructuring step again.
# NETOPT_NEVER=1 (seed letter B): the passes also use pairs of registers proven never 1 together from power-up on.
# NETOPT_STORE=0: don't take the results of steps an earlier build of the same input has proven (~/.cache/nds-netopt-steps).
# NETOPT_CONTROLS=1 (seed letter C): after the passes, part of the registers' data logic goes to their own clear, load
# and enable inputs, and the restructuring step runs again.
# NETOPT_SPLIT=1 (seed letter D): after that, two or three cells that form one function are split again at other places.
# NETOPT_FOGSAT=1 (seed letter f): after that, the fog density's clear comes from registers instead of from behind a multiplier.
set -uo pipefail
export PYTHONHASHSEED=0          # the same netlist in gives the same netlist out
root=$1; top=${2:-apf_top}; T=$root/tools/netopt; K=${NETOPT_ITER:-2}; O=netopt; here=$PWD
mkdir -p $O mif
procs() {         # procs GB LEAST: how many processes that may take GB of memory each, LEAST to ten
  local w=$(($(nproc) / 3)) m=$((($(awk '/^MemAvailable:/ {print $2}' /proc/meminfo) / 1048576 - 8) / $1))
  [ $m -ge $w ] || w=$m; [ $w -le 10 ] || w=10; [ $w -ge $2 ] || w=$2; echo $w
}
few=${NETOPT_WORKERS:-$(procs 4 2)}; export NETOPT_WORKERS=${NETOPT_WORKERS:-$(procs 1 4)}   # (few: for the two checks whose processes have taken 3.5 GB each)
say() { echo "netopt $(date +%H:%M:%S) $*" | tee -a $O/summary.txt; }
die() { say "FAILED: $*"; pack; exit 1; }
# a stop leaves what its step read and wrote in netopt-stop.tar.zst.log beside netopt.log, which the fit job archives with
# the logs: the logs and lists, the exported netlist, the read-back one, those the last step and its last part began with, and the newest two
# (text, about 4 MB each compressed). With them the step can be repeated without the two hours before it.
pack() {
  local f l=(); for f in $O/*.log $O/*.txt $O/zero.pkl $O/settle.pkl $O/settle0.pkl $O/pairs.pkl $O/rb/back.vqm $(ls $O/in.vqm ${base:-} ${cur:-} $(ls -t $O/*.vqm 2>/dev/null | head -2) 2>/dev/null | sort -u); do [ -s $f ] && l+=($f); done
  tar -chf - "${l[@]}" 2>/dev/null | zstd -q -3 -f -o netopt-stop.tar.zst.log && echo "kept for a repeat: netopt-stop.tar.zst.log, $(stat -c %s netopt-stop.tar.zst.log) bytes, ${#l[@]} files"
}
# seqeq.py ends undecided (exit 2) where it sees no difference and cannot prove a pair either: its cuts can make two equal
# cones look different (#4423, #4433). The same claim is then proven over whole cones (wholeeq.py, its lines after
# seqeq.py's in the same log), in whatever step it happens. The steps call seqeq.py as before, so what is stored of them stays valid.
python3() {
  case " $*" in *"/firstedge.py "*|*"/xrob.py "*) local -x NETOPT_WORKERS=$few ;; esac
  command python3 "$@" && return 0
  local r=$?; case "$r $*" in "2 "*/seqeq.py\ *) ;; *) return $r ;; esac
  while [ "${1##*/}" != seqeq.py ]; do shift; done
  command python3 "${1%seqeq.py}wholeeq.py" "$2" "$3"
}
: > $O/summary.txt
# The store of proven steps: the second seed of a fit, a rerun, or a change to the last steps need not compute the
# first ones again (two hours). A step's key is the hash of the exported netlist and, for this step and every step
# before it, of its tools, of the settings (NETOPT_*) they read, of the text of its function here and of the other
# files it reads. A result is used only under the very same key, and the build does the same with it: the second
# synthesis and every check after it run each time. Two builds of one netlist at the same time share the work: a step
# locks its key. NETOPT_STORE_DIR names the directory (~/.cache/nds-netopt-steps); NETOPT_STORE=0 computes and proves
# everything anew.
S=${NETOPT_STORE_DIR:-$HOME/.cache/nds-netopt-steps}; [ "${NETOPT_STORE:-1}" = 1 ] || S=; key=; said=0
key() {           # key STEP TOOL...: the key of the next step, from the one before it
  local s=$1 v; shift
  case " $* " in *" seqeq.py "*) set -- "$@" aigcec.py ;; esac                           # seqeq.py's second engine
  key=$( (echo "$key $s"; declare -f ${s%% *}; cd $T && cat nl.py vqm.py "$@"
    for v in $(cat nl.py vqm.py "$@" | grep -oh 'NETOPT_[A-Z0-9_]*' | sort -u); do
      case $v in NETOPT_WORKERS|NETOPT_WORKER|NETOPT_PAIRS) ;; *) echo "$v=${!v-}" ;; esac    # the pairs are a step's result, so in the key already
    done) | sha256sum | cut -c1-32)
  if [ -n "$S" ] && mkdir -p "$S" && exec 9> "$S/$key.lock"; then
    flock -n 9 || { say "another build runs the same step ($s, $key): waiting for its result"; flock -w 14400 9; }
  fi
  said=$(wc -l < $O/summary.txt)
}
kept() {          # kept FILE...: the step's results from the directory, if it has them; says again what the step said
  local f l; [ -n "$S" ] && [ -f "$S/$key/said" ] || return 1
  for f in "$@"; do zstd -q -d -f "$S/$key/$f.zst" -o $O/$f || return 1; done      # zstd checks its own checksum
  touch "$S/$key/said"; exec 9>&-
  while read -r l; do say "$l (kept, $key)"; done < "$S/$key/said"
}
keep() {          # keep FILE...: puts the step's results there; the newest 200 steps stay
  [ -n "$S" ] || return 0
  local f t="$S/.$key.$$"; mkdir -p "$t" || return 0
  for f in "$@"; do zstd -q -3 -f $O/$f -o "$t/$f.zst" || { rm -rf "${t:?}"; exec 9>&-; return 0; }; done
  tail -n +$((said + 1)) $O/summary.txt | sed 's/^netopt [0-9:]* //' > "$t/said"
  rm -rf "${S:?}/${key:?}"; mv "$t" "$S/$key" 2>/dev/null || rm -rf "${t:?}"
  exec 9>&-
  ls -t "$S"/*/said 2>/dev/null | grep -E '/[0-9a-f]{32}/said$' | tail -n +201 | while read -r f; do rm -rf "${f%/said}" "${f%/said}.lock"; done
}
cp map.log $O/map_rtl.log && cp output_files/$top.map.rpt $O/map_rtl.rpt && cp output_files/$top.map.summary $O/map_rtl.summary || die "no synthesis result here"
# the PLL atoms are only in the written netlist once a post-map timing netlist has been made
printf 'project_open %s\ncreate_timing_netlist -post_map\nproject_close\n' $top > $O/atomize.tcl
quartus_sta -t $O/atomize.tcl > $O/atomize_in.log 2>&1 || die "post-map timing netlist ($O/atomize_in.log)"
quartus_cdb $top --vqm=$O/in.vqm > $O/cdb_in.log 2>&1 || die "quartus_cdb --vqm (see $O/cdb_in.log)"
cp db/*.hdl.mif mif/ 2>/dev/null
python3 $T/cdbnames.py $O/in.vqm $O/i0.pkl > $O/cdbnames_in.log 2>&1 || die "the exported netlist is not read whole ($O/cdbnames_in.log)"
# the ARM9's store pacing as Quartus built it (NDSPlay098 booted no game: built wrong, and no simulation reads the netlist)
if grep -q 'u_mem9|vz ' $O/in.vqm; then
  python3 -W ignore $T/vpchk.py $O/in.vqm $O/map_rtl.rpt > $O/vpchk.log 2>&1 || { cat $O/vpchk.log; die "vpchk.py: arm9_mem's pacing counter is not the RTL's (see $O/vpchk.log)"; }
  say "the ARM9's store pacing counter equals the RTL's; $(tail -1 $O/vpchk.log)"
fi
cells() { python3 -c "import pickle,sys;c=pickle.load(open(sys.argv[1],'rb'))[0];print(sum(1 for x in c.values() if x['type']=='cyclonev_lcell_comb'))" $1; }
say "normal flow: $(grep -m1 'Estimate of Logic utilization' $O/map_rtl.rpt | grep -o '[0-9][0-9,]*' | head -1) ALMs needed, $(cells $O/i0.pkl) logic cells"
# every pin's buffer as the RTL synthesis built it (ioatoms.py), in a copy: the simulation-netlist writer touches the
# project files. Compared below with the same view of the netlist's synthesis.
ioview() {      # ioview DIR OUT LOG: quartus_eda in DIR (a copy with db, qpf, qsf), the I/O atoms into OUT
  (cd $1 && quartus_eda $top --simulation=on --functional=on --tool=modelsim --format=verilog --output_directory=eda > $3 2>&1) || return 1
  python3 $T/ioatoms.py $1/eda/$top.vo $2 >> $3 2>&1
}
rm -rf $O/ea; mkdir -p $O/ea && cp -r db $top.qpf $top.qsf $O/ea/ || die "copy for the pin view"
ioview $O/ea $O/io_rtl.txt $PWD/$O/eda_rtl.log || die "pin view of the RTL synthesis ($O/eda_rtl.log)"
rm -rf $O/ea
# what the timing constraints see after the RTL synthesis (sdcview.py): every register and port of the post-map
# timing netlist by name, and the messages of reading the SDC files. Compared below with the netlist's synthesis.
# Every collection whose size a constraint file asks for (the counts in its messages) is written out by name too,
# and so is every constraint that relaxes or cuts paths (set_multicycle_path, set_false_path, set_max_delay,
# set_min_delay, set_clock_groups) with the objects it names, and every clock with its source (sdc_exc.txt: what
# xrob.py reads, and compared between the two syntheses as well).
cat > $O/sdcview.tcl <<'TCL'
project_open @TOP@
create_timing_netlist -post_map
set cfh [open sdc_colls.txt w]
rename get_collection_size sdcview_size
proc get_collection_size {c} {
  global cfh
  set names {}
  foreach_in_collection k $c { if {[catch {get_object_info -name $k} nm]} { set nm "?" }; lappend names $nm }
  puts $cfh [join [lsort $names] "\t"]
  return [sdcview_size $c]
}
set xfh [open sdc_exc.txt w]
set xid 0
proc xv_expand {v} {
  set out {}
  if {[catch {
    foreach_in_collection o $v {
      set t "?"; catch {set t [get_object_info -type $o]}
      set n "?"; catch {set n [get_object_info -name $o]}
      lappend out "$t:$n"
    }
  }]} { return [list "text:$v"] }
  return $out
}
proc xv_log {cmd argv} {
  global xfh xid
  incr xid
  set plain {}
  set i 0; set n [llength $argv]
  while {$i < $n} {
    set a [lindex $argv $i]
    if {[lsearch -exact {-from -to -through -rise_from -fall_from -rise_to -fall_to -group} $a] >= 0} {
      incr i
      puts $xfh "ARG\t$xid\t$a\t[join [xv_expand [lindex $argv $i]] "\t"]"
    } else { lappend plain $a }
    incr i
  }
  puts $xfh "CMD\t$xid\t$cmd\t[join $plain " "]"
}
foreach c {set_multicycle_path set_false_path set_max_delay set_min_delay set_clock_groups} {
  rename $c xv_orig_$c
  proc $c {args} "xv_log $c \$args; uplevel 1 \[linsert \$args 0 xv_orig_$c\]"
}
read_sdc
close $cfh
foreach_in_collection c [all_clocks] {
  set nm [get_clock_info -name $c]
  set tg {}
  catch { foreach_in_collection t [get_clock_info -targets $c] { lappend tg [get_object_info -name $t] } }
  set per "?"; catch {set per [get_clock_info -period $c]}
  puts $xfh "CLOCK\t$nm\t$per\t[join $tg "\t"]"
}
close $xfh
set fh [open sdc_names.txt w]
foreach_in_collection k [get_keepers *] { puts $fh [get_node_info -name $k] }
close $fh
project_close
TCL
sed -i "s/@TOP@/$top/" $O/sdcview.tcl
sdcview() {     # sdcview DIR LOG: in DIR (db, qpf, qsf, the SDC files); leaves DIR/sdc_names.txt
  (cd $1 && rm -f sdc_names.txt sdc_colls.txt sdc_exc.txt && quartus_sta -t $here/$O/sdcview.tcl > $2 2>&1 && [ -s sdc_names.txt ] && [ -s sdc_exc.txt ])
}
sdcview . $here/$O/sdc_rtl.log || die "constraints view of the RTL synthesis ($O/sdc_rtl.log)"
mv sdc_names.txt $O/sdc_names_rtl.txt; mv sdc_colls.txt $O/sdc_colls_rtl.txt; mv sdc_exc.txt $O/sdc_exc_rtl.txt
# the paths inside one clock that build_ds.sh gives two periods: proven on the RTL synthesis's netlist
python3 $T/twoclock.py $O/i0.pkl $O/sdc_exc_rtl.txt > $O/twoclock.log 2>&1 || die "a path is given two clocks and not proven to have them ($O/twoclock.log)"
say "$(tail -1 $O/twoclock.log)"
cur=$O/in.vqm
# the netlist's own key: its lines and its cells and names, each sorted (the export writes the wires in another order
# every time)
key=$( (grep -v '^//' $O/in.vqm | LC_ALL=C sort && python3 -c "
import sys, pickle, json
for d in pickle.load(open(sys.argv[1], 'rb')):
    for k in sorted(d): print(k, json.dumps(d[k], sort_keys=True))" $O/i0.pkl) | sha256sum) || die "the netlist's key"
zeros() {         # registers that are 0 from power-up on, whatever the inputs do, removed first. This step alone is
  # equivalent from power-up on, not in every state; seqcheck.py proves it (structure, power-up level, induction)
  python3 $T/srcasg.py $O/map_rtl.rpt $O/i0.pkl 2> /dev/null | grep -o '"[^"]*"' | tr -d '"' > $O/protected.txt
  key zeros seqconst.py zeros.txt tiezero.py seqcheck.py $here/$O/protected.txt
  if kept zero.pkl z0.vqm; then python3 $T/vqm.py $O/z0.vqm $O/z0.pkl > /dev/null || die "parse"; return; fi
  python3 -u $T/seqconst.py $O/i0.pkl $O/zero.pkl $O/protected.txt $T/zeros.txt > $O/seqconst.log 2>&1 || die "seqconst.py"
  python3 $T/tiezero.py $O/i0.pkl $O/in.vqm $O/z0.vqm $O/zero.pkl > $O/tiezero.log 2>&1 || die "tiezero.py"
  python3 $T/vqm.py $O/z0.vqm $O/z0.pkl > /dev/null || die "parse"
  python3 $T/seqcheck.py $O/i0.pkl $O/z0.pkl > $O/seqcheck.log 2>&1 || die "the registers taken as 0 are not proven 0 ($O/seqcheck.log)"
  say "registers that are 0 from power-up on: $(grep -o 'structure: [0-9]* registers removed' $O/seqcheck.log | grep -o '[0-9]*') removed; $(tail -1 $O/seqcheck.log)"
  keep zero.pkl z0.vqm
}
# NETOPT_SAME=1 (seed letter j, with Y): nets that hold the same value from power-up on, whatever the inputs do, become one before anything else (seqsame.py),
# and samecheck.py proves it. Like the step above the same from power-up on, not in every state. What follows starts from this netlist and is compared
# with it; the one the RTL synthesis left stays for the constraints view at the end (rtlall.pkl)
same() {
  python3 $T/srcasg.py $O/map_rtl.rpt $O/i0.pkl 2> /dev/null | grep -o '"[^"]*"' | tr -d '"' > $O/protected.txt
  key same seqsame.py same.txt samecheck.py xrob.py aigcec.py $here/$O/protected.txt $here/$O/sdc_exc_rtl.txt
  if kept j0.vqm same.pairs same.gone; then python3 $T/vqm.py $O/j0.vqm $O/j0.pkl > /dev/null || die "parse"; return; fi
  python3 -u $T/seqsame.py $O/i0.pkl $O/in.vqm $O/j0.vqm $O/protected.txt $O/sdc_exc_rtl.txt $T/same.txt $O/same.pairs > $O/seqsame.log 2>&1 || die "seqsame.py ($O/seqsame.log)"
  python3 $T/vqm.py $O/j0.vqm $O/j0.pkl > /dev/null || die "parse"
  python3 -u $T/samecheck.py $O/i0.pkl $O/j0.pkl $O/same.pairs $O/same.gone > $O/samecheck.log 2>&1 || die "the nets merged as always equal are not proven to be ($O/samecheck.log)"
  say "$(tail -1 $O/seqsame.log); $(tail -1 $O/samecheck.log)"
  keep j0.vqm same.pairs same.gone
}
gone=-; rm -f $O/same.gone        # the registers letter j leaves without a reader and takes out
if [ "${NETOPT_SEQ:-0}" = 1 ]; then
  if [ "${NETOPT_SAME:-0}" = 1 ]; then same; gone=$O/same.gone; mv $O/i0.pkl $O/rtlall.pkl; cp $O/j0.pkl $O/i0.pkl; mv $O/in.vqm $O/in_rtl.vqm; cp $O/j0.vqm $O/in.vqm; fi
  zeros; mv $O/i0.pkl $O/rtl0.pkl; cp $O/z0.pkl $O/i0.pkl; cur=$O/z0.vqm
fi
# Is every two-clock constraint true? No capture pin behind one may take a value at the first edge that is still changing (firstedge.py; NDSPlay082
# gave the fabric's request into the VRAM unit two clocks where it has one). Four minutes on the RTL synthesis's netlist, before the passes.
# The states it takes as settled are proven by facts.py.
# Its key hangs on the chain but is no link of it: other constraints ask this again and leave the passes' results valid.
first() {
  local chain=$key z=- rtl=$O/i0.pkl; [ -f $O/rtl0.pkl ] && rtl=$O/rtl0.pkl; [ "${NETOPT_SEQ:-0}" = 1 ] && z=$O/zero.pkl
  key first settle.py xrob.py firstedge.py facts.py $here/$O/sdc_exc_rtl.txt
  if ! kept settle0.pkl settle0.log firstedge.log facts.log; then
    python3 -u $T/settle.py $rtl $O/sdc_exc_rtl.txt - $O/settle0.pkl $z $gone > $O/settle0.log 2>&1 || die "settle.py ($O/settle0.log)"
    python3 -u $T/firstedge.py $rtl $O/sdc_exc_rtl.txt $z $O/settle0.pkl > $O/firstedge.log 2>&1 \
      || { tail -1 $O/firstedge.log | grep -q 'RESULT FAIL' || die "firstedge.py did not finish ($O/firstedge.log)"
           die "a constraint gives two clocks to a path that has one: $(grep -m1 'CAN CHANGE' $O/firstedge.log | cut -c1-200) ($O/firstedge.log)"; }
    say "$(tail -1 $O/firstedge.log)"
    python3 -u $T/facts.py $rtl > $O/facts.log 2>&1; [ $? -le 1 ] || die "facts.py ($O/facts.log)"
    say "$(tail -1 $O/facts.log)"
    keep settle0.pkl settle0.log firstedge.log facts.log
  fi
  # a state that is not proven settled: the gate stops for it, a fit goes on (a proof can run out of time on a busy machine)
  if ! tail -1 $O/facts.log | grep -q 'RESULT PASS'; then
    [ "${NETOPT_STOP:-}" != first ] || die "firstedge.py rests on a state that is not proven: $(grep -m1 'NOT PROVEN' $O/facts.log | cut -c1-200) ($O/facts.log)"
    say "TAKEN AS GIVEN, not proven: $(grep -m1 'NOT PROVEN' $O/facts.log | cut -c1-200)"
  fi
  key=$chain
}
first
# NETOPT_STOP=first: only the checks of the constraints, for tools/ds/prequeue.py --constraints
[ "${NETOPT_STOP:-}" = first ] && { say "stopped behind the checks of the constraints (NETOPT_STOP)"; exit 0; }
# NETOPT_SHORT=1 (seed letter b): the short route, for a small change of the RTL. The finished netlist of an earlier build (base.txt names it) gets
# the new RTL's logic wherever an input's function differs between the two RTL syntheses (graft.py), and graftchk.py proves the result. That takes
# the place of the passes and every step up to the path check; all checks behind them run as always. graft.py stops when the change is too large or
# has too little time on a fast clock: such a change needs the steps.
short() {
  local sha l a b d f
  read -r sha l a b < <(grep -v '^#' $T/base.txt); d=${NETOPT_BASE_DIR:-$HOME/.cache/nds-netopt-base}/${sha:0:9}-$l; shortbase=${sha:0:9}
  [ "${NETOPT_SEQ:-0}" = 1 ] && [ "${NETOPT_NEVER:-0}" = 0 ] || die "the short route needs the seed letter Y and does not go with B"
  for f in "z0 $a" "xr $b"; do
    zstd -q -d -f "$d/${f% *}.vqm.zst" -o $O/b_${f% *}.vqm || die "the short route's base is not on this machine ($d)"
    [ "$(sha256sum < $O/b_${f% *}.vqm | cut -c1-64)" = "${f#* }" ] || die "$d/${f% *}.vqm.zst is not the netlist base.txt names"
  done
  key short graft.py graftchk.py restore.py wholeeq.py aigcec.py settle.py xrob.py sooner.py resplit.py late.py deep.py seqeq.py hot.txt base.txt
  if ! kept g1.vqm graft.txt graft.log graftchk.log; then
    for f in z0 xr; do python3 $T/vqm.py $O/b_$f.vqm $O/b_$f.pkl > /dev/null || die "parse"; done
    python3 -u $T/graft.py $O/b_z0.pkl $O/i0.pkl $O/b_xr.pkl $O/b_xr.vqm $O/g1.vqm $O/graft.txt $T/hot.txt > $O/graft.log 2>&1 || die "$(tail -1 $O/graft.log) ($O/graft.log)"
    python3 $T/vqm.py $O/g1.vqm $O/g1.pkl > /dev/null || die "parse"
    python3 -u $T/graftchk.py $O/b_z0.pkl $O/i0.pkl $O/b_xr.pkl $O/g1.pkl $O/graft.names > $O/graftchk.log 2>&1 || die "the changed netlist is not proven to be the new RTL's ($O/graftchk.log)"
    say "SHORT ROUTE, not a full run: the finished netlist of $sha (seed letters $l) with this RTL's changes"
    grep ' have another name in this synthesis' $O/graft.log | while read -r f; do say "  $f"; done
    grep '^  ' $O/graft.log | grep -v '^   ' | while read -r f; do say "  $f"; done
    say "$(tail -1 $O/graft.log); $(tail -1 $O/graftchk.log)"
    keep g1.vqm graft.txt graft.log graftchk.log
  else python3 $T/vqm.py $O/g1.vqm $O/g1.pkl > /dev/null || die "parse"; fi
  rm -f $O/b_*; fin=$O/g1.pkl; cur=$O/g1.vqm
}
shortbase=; [ "${NETOPT_SHORT:-0}" = 1 ] && K=0
# NETOPT_NEVER=1 (seed letter B): pairs of registers of one clock that are never 1 together from power-up on
# (pairs.py), proven for the netlist the passes start from (pairscheck.py). The simplification passes leave out the
# states with such a pair at 1 together, and replay.py proves each step under the same pairs. Like NETOPT_SEQ this
# makes the result the same from power-up on, not in every state.
never() {
  key never pairs.py pairscheck.py
  if kept pairs.pkl; then return; fi
  python3 -u $T/pairs.py $O/i0.pkl $O/pairs.pkl ${NETOPT_WORKERS:-4} > $O/pairs.log 2>&1 || die "pairs.py ($O/pairs.log)"
  python3 -u $T/pairscheck.py $O/i0.pkl $O/pairs.pkl ${NETOPT_WORKERS:-4} > $O/pairscheck.log 2>&1 || die "the register pairs are not proven ($O/pairscheck.log)"
  say "registers never 1 together from power-up on: $(grep -o '^pairs [0-9]*' $O/pairscheck.log) proven; $(tail -1 $O/pairscheck.log)"
  keep pairs.pkl
}
if [ "${NETOPT_NEVER:-0}" = 1 ] && [ $K -ge 1 ]; then never; export NETOPT_PAIRS=$here/$O/pairs.pkl; fi
pass() {          # pass K: merges and simplification of $cur, each proven; its result becomes $cur
  local k=$1; local a=$O/i$((k-1)).pkl
  key "pass $k" feq.py feq4.py merge.py seqeq.py mfs.py replay.py
  if kept m$k.vqm; then python3 $T/vqm.py $O/m$k.vqm $O/m$k.pkl > /dev/null || die "parse"; cur=$O/m$k.vqm; return; fi
  if [ $k -gt 1 ]; then python3 $T/vqm.py $cur $a > /dev/null || die "parse"; fi
  python3 $T/feq.py $a > $O/feq$k.log 2>&1 || die "feq.py"
  python3 $T/feq4.py $a > $O/feq4_$k.log 2>&1 || die "feq4.py"
  python3 $T/merge.py $a $cur $O/d$k.vqm dup > $O/merge$k.log 2>&1 || die "merge.py"
  python3 $T/vqm.py $O/d$k.vqm $O/d$k.pkl > /dev/null || die "parse"
  python3 $T/seqeq.py $a $O/d$k.pkl $a.proven > $O/seqeq$k.log 2>&1 || die "pass $k: the merged netlist is not proven equivalent ($O/seqeq$k.log)"
  say "pass $k merges: $(cells $O/d$k.pkl) logic cells; $(tail -1 $O/seqeq$k.log)"
  python3 -u $T/mfs.py $O/d$k.pkl $O/d$k.vqm $O/m$k.vqm 2 ${NETOPT_WORKERS:-4} ${S:+"$S/mfs-known"} > $O/mfs$k.log 2>&1 || die "mfs.py"
  python3 $T/vqm.py $O/m$k.vqm $O/m$k.pkl > /dev/null || die "parse"
  python3 -u $T/replay.py $O/d$k.pkl $O/m$k.pkl $O/m$k.vqm.steps > $O/replay$k.log 2>&1 || die "pass $k: the simplified netlist is not proven equivalent ($O/replay$k.log)"
  say "pass $k simplification: $(cells $O/m$k.pkl) logic cells, $(grep -o 'steps: [0-9]*' $O/replay$k.log) each proven; $(tail -1 $O/replay$k.log)"
  keep m$k.vqm; cur=$O/m$k.vqm
}
restructure() {   # restructure TAG: single-reader cells absorbed, small functions shared and reused (restruct.py) in
  # $fin / $cur: no net that stays changes its function, and seqeq.py proves that against $fin; the result
  # becomes $fin / $cur
  local t=$1
  key "restructure $t" restruct.py seqeq.py
  if kept r$t.vqm; then python3 $T/vqm.py $O/r$t.vqm $O/r$t.pkl > /dev/null || die "parse"; fin=$O/r$t.pkl; cur=$O/r$t.vqm; return; fi
  python3 $T/restruct.py $fin $cur $O/r$t.vqm > $O/restruct$t.log 2>&1 || die "restruct.py ($O/restruct$t.log)"
  python3 $T/vqm.py $O/r$t.vqm $O/r$t.pkl > /dev/null || die "parse"
  python3 $T/seqeq.py $fin $O/r$t.pkl > $O/seqeqr$t.log 2>&1 || die "the restructured netlist is not proven equivalent ($O/seqeqr$t.log)"
  say "$(tail -1 $O/restruct$t.log); $(tail -1 $O/seqeqr$t.log)"
  keep r$t.vqm; fin=$O/r$t.pkl; cur=$O/r$t.vqm
}
for k in $(seq 1 $K); do pass $k; done
fin=$O/i0.pkl; [ $K -ge 1 ] && fin=$O/m$K.pkl                    # NETOPT_ITER=0: the netlist as exported, a test of the route itself
if [ $K -ge 1 ] && [ "${NETOPT_RESTRUCT:-1}" = 1 ]; then
  restructure ""
  # NETOPT_ROUNDS (1): each further round is one more pass and the restructuring step again, on the restructured
  # netlist (cells that now read fewer nets simplify further, and the narrowed cells give the step new matches)
  for j in $(seq 2 ${NETOPT_ROUNDS:-1}); do
    k=$((K + j - 1)); pass $k; fin=$O/m$k.pkl; restructure $j
  done
fi
# NETOPT_CONTROLS=1 (seed letter C): registers take part of their data logic into their own clear, load and enable
# inputs (ctl.py), each register's next-state function proven the same (seqeq.py); the narrower cells then give the
# restructuring step new matches, so it runs again, twice
controls() {
  key controls ctl.py late.py seqeq.py
  if kept ctl.vqm; then python3 $T/vqm.py $O/ctl.vqm $O/ctl.pkl > /dev/null || die "parse"; fin=$O/ctl.pkl; cur=$O/ctl.vqm; return; fi
  python3 $T/ctl.py $fin $cur $O/ctl.vqm > $O/ctl.log 2>&1 || die "ctl.py ($O/ctl.log)"
  python3 $T/vqm.py $O/ctl.vqm $O/ctl.pkl > /dev/null || die "parse"
  python3 $T/seqeq.py $fin $O/ctl.pkl > $O/seqeqctl.log 2>&1 || die "the netlist with the register controls is not proven equivalent ($O/seqeqctl.log)"
  say "$(tail -1 $O/ctl.log); $(tail -1 $O/seqeqctl.log)"
  keep ctl.vqm; fin=$O/ctl.pkl; cur=$O/ctl.vqm
}
if [ $K -ge 1 ] && [ "${NETOPT_CONTROLS:-0}" = 1 ]; then
  controls
  [ "${NETOPT_RESTRUCT:-1}" = 1 ] && for j in c1 c2; do restructure $j; done
fi
# NETOPT_SPLIT=1 (seed letter D): two or three cells that form one function of up to twelve nets are split again where
# that takes fewer halves of ALMs and fewer inputs (resplit.py), proven the same (seqeq.py): three rounds, each on the
# result of the one before; then once more the restructuring step
split() {         # split ROUND
  local j=$1 z=-
  key "split $j" resplit.py late.py seqeq.py xrob.py $here/$O/sdc_exc_rtl.txt
  if kept s$j.vqm s$j.vqm.kinds; then python3 $T/vqm.py $O/s$j.vqm $O/s$j.pkl > /dev/null || die "parse"; fin=$O/s$j.pkl; cur=$O/s$j.vqm; return; fi
  [ "${NETOPT_SEQ:-0}" = 1 ] && z=$O/zero.pkl
  python3 -u $T/resplit.py $fin $cur $O/s$j.vqm $O/sdc_exc_rtl.txt $z $([ $j -gt 1 ] && echo $O/s$((j - 1)).vqm.kinds) > $O/split$j.log 2>&1 || die "resplit.py ($O/split$j.log)"
  python3 $T/vqm.py $O/s$j.vqm $O/s$j.pkl > /dev/null || die "parse"
  python3 $T/seqeq.py $fin $O/s$j.pkl - $O/s$j.vqm.cuts > $O/seqeqs$j.log 2>&1 || die "the netlist with the cones split again is not proven equivalent ($O/seqeqs$j.log)"
  say "$(tail -1 $O/split$j.log); $(tail -1 $O/seqeqs$j.log)"
  basename $fin > $O/s$j.base                                     # for mutants.py
  keep s$j.vqm s$j.vqm.kinds; fin=$O/s$j.pkl; cur=$O/s$j.vqm
}
if [ $K -ge 1 ] && [ "${NETOPT_SPLIT:-0}" = 1 ]; then
  for j in 1 2 3; do split $j; done
  [ "${NETOPT_RESTRUCT:-1}" = 1 ] && restructure d1
fi
# NETOPT_FOGSAT=1 (seed letter f): gpu3d_fpass's fog density is cleared from registers instead of from behind the
# multiplier and the adder (fogsat.py). Its proof runs through every case of the registers the clear depends on, with the
# multiplier as the product it is, and seqeq.py proves the rest of the netlist with that net cut.
fogsat() {
  key fogsat fogsat.py seqeq.py
  if kept f1.vqm f1.vqm.kinds; then python3 $T/vqm.py $O/f1.vqm $O/f1.pkl > /dev/null || die "parse"; fin=$O/f1.pkl; cur=$O/f1.vqm; return; fi
  python3 $T/fogsat.py $fin $cur $O/f1.vqm > $O/fogsat.log 2>&1 || die "fogsat.py ($O/fogsat.log)"
  python3 $T/vqm.py $O/f1.vqm $O/f1.pkl > /dev/null || die "parse"
  python3 $T/fogsat.py prove $fin $O/f1.pkl $O/f1a.pkl $O/f1b.pkl > $O/fogproof.log 2>&1 || die "the fog density's clear is not proven the same ($O/fogproof.log)"
  python3 $T/seqeq.py $O/f1a.pkl $O/f1b.pkl > $O/seqeqf1.log 2>&1 || die "the netlist around the fog density's clear is not proven equivalent ($O/seqeqf1.log)"
  say "$(tail -1 $O/fogsat.log); $(tail -1 $O/fogproof.log); the rest $(tail -1 $O/seqeqf1.log)"
  basename $fin > $O/f1.base                                      # for mutants.py
  keep f1.vqm f1.vqm.kinds; fin=$O/f1.pkl; cur=$O/f1.vqm
}
[ $K -ge 1 ] && [ "${NETOPT_FOGSAT:-0}" = 1 ] && fogsat
# NETOPT_REMAP=1 (seed letter K): windows of 12 to 60 cells mapped again by ABC (remap.py), half an hour with four processes. Its cells are built differently, so
# the proof is wholeeq.py's over whole cones. Undecided: the step is left out. A difference stops the build.
remap() {
  local z=- r=0
  key remap remap.py resplit.py sooner.py late.py deep.py hot.txt aigcec.py wholeeq.py xrob.py $here/$O/sdc_exc_rtl.txt
  if kept k1.vqm k1.vqm.kinds; then python3 $T/vqm.py $O/k1.vqm $O/k1.pkl > /dev/null || die "parse"; fin=$O/k1.pkl; cur=$O/k1.vqm; return; fi
  [ "${NETOPT_SEQ:-0}" = 1 ] && z=$O/zero.pkl
  python3 -u $T/remap.py $fin $cur $O/k1.vqm $O/sdc_exc_rtl.txt $z $T/hot.txt $([ -f $O/rtl0.pkl ] && echo $O/rtl0.pkl || echo $O/i0.pkl) > $O/remap.log 2>&1 || die "remap.py ($O/remap.log)"
  python3 $T/vqm.py $O/k1.vqm $O/k1.pkl > /dev/null || die "parse"
  python3 $T/wholeeq.py $fin $O/k1.pkl > $O/wholeeqk1.log 2>&1 || r=$?
  case "$r $(tail -1 $O/wholeeqk1.log)" in
    "0 "*PASS) ;;
    *INCOMPLETE) say "windows mapped again: not decided whether it is the same netlist ($O/wholeeqk1.log), left out"; return ;;
    *) die "the netlist with windows mapped again is not proven equivalent ($O/wholeeqk1.log)" ;;
  esac
  say "$(tail -1 $O/remap.log); $(tail -1 $O/wholeeqk1.log)"
  basename $fin > $O/k1.base                                      # for mutants.py
  keep k1.vqm k1.vqm.kinds; fin=$O/k1.pkl; cur=$O/k1.vqm
}
[ $K -ge 1 ] && [ "${NETOPT_REMAP:-0}" -ge 1 ] && remap
# NETOPT_ADDIN=1 (seed letter y): plain cells in front of an adder go into the adder's own cells, and adders of up to ten bits become plain logic
# together with the cells round them (addin.py), three minutes. Proven like the windows mapped again. Undecided: the step is left out.
addin() {
  local z=- r=0
  key addin addin.py remap.py resplit.py sooner.py late.py deep.py hot.txt aigcec.py wholeeq.py xrob.py $here/$O/sdc_exc_rtl.txt
  if kept a1.vqm a1.vqm.kinds; then python3 $T/vqm.py $O/a1.vqm $O/a1.pkl > /dev/null || die "parse"; fin=$O/a1.pkl; cur=$O/a1.vqm; return; fi
  [ "${NETOPT_SEQ:-0}" = 1 ] && z=$O/zero.pkl
  python3 -u $T/addin.py $fin $cur $O/a1.vqm $O/sdc_exc_rtl.txt $z $T/hot.txt $([ -f $O/rtl0.pkl ] && echo $O/rtl0.pkl || echo $O/i0.pkl) > $O/addin.log 2>&1 || die "addin.py ($O/addin.log)"
  python3 $T/vqm.py $O/a1.vqm $O/a1.pkl > /dev/null || die "parse"
  python3 $T/wholeeq.py $fin $O/a1.pkl > $O/wholeeqa1.log 2>&1 || r=$?
  case "$r $(tail -1 $O/wholeeqa1.log)" in
    "0 "*PASS) ;;
    *INCOMPLETE) say "adders: not decided whether it is the same netlist ($O/wholeeqa1.log), left out"; return ;;
    *) die "the netlist with the changed adders is not proven equivalent ($O/wholeeqa1.log)" ;;
  esac
  say "$(tail -1 $O/addin.log); $(tail -1 $O/wholeeqa1.log)"
  basename $fin > $O/a1.base                                      # for mutants.py
  keep a1.vqm a1.vqm.kinds; fin=$O/a1.pkl; cur=$O/a1.vqm
}
[ $K -ge 1 ] && [ "${NETOPT_ADDIN:-0}" = 1 ] && addin
# NETOPT_REMAP=2 (seed letters KK): the same step once more behind `y`, which has changed the cells round the adders: sixteen rounds on other windows
# (remap2.py). Its function is remap's with other file names, so that what is stored of the first pass stays valid
eval "$(declare -f remap | sed -E '1s/remap/remap2/; s/key remap remap\.py/key remap2 remap2.py remap.py/; s#[$]T/remap\.py#$T/remap2.py#; s/remap\.log/remap2.log/g; s/remap\.py \(/remap2.py (/; s/k1\b/k2/g')"
[ $K -ge 1 ] && [ "${NETOPT_REMAP:-0}" -ge 2 ] && remap2
# NETOPT_REMAP=3 (seed letters KKK): the merges and one round of the simplifications of the first passes once more, on what the splits and
# the mapping left; and behind the step S the mapping a third time (below)
eval "$(declare -f pass | sed -E '1s/pass/again/; s/key "pass/key "again/; s/ 2 ([$][{]NETOPT_WORKERS)/ 1 \1/')"
if [ $K -ge 1 ] && [ "${NETOPT_REMAP:-0}" -ge 3 ]; then again 9; fin=$O/m9.pkl; fi
# NETOPT_SOON=1 (seed letter S): on the paths that were short of time in placed fits (hotsoon.txt, which hotlist.py writes
# from their timing reports) the late net goes round the logic, and a late cell with many readers gets a copy for the
# reader on the path (sooner.py), proven the same (seqeq.py). It costs up to NETOPT_SOON_ALMS ALMs.
soon() {
  local z=-
  key soon sooner.py hotsoon.txt resplit.py late.py seqeq.py xrob.py $here/$O/sdc_exc_rtl.txt
  if kept e1.vqm e1.vqm.kinds; then python3 $T/vqm.py $O/e1.vqm $O/e1.pkl > /dev/null || die "parse"; fin=$O/e1.pkl; cur=$O/e1.vqm; return; fi
  [ "${NETOPT_SEQ:-0}" = 1 ] && z=$O/zero.pkl
  python3 -u $T/sooner.py $fin $cur $O/e1.vqm $O/sdc_exc_rtl.txt $z $T/hotsoon.txt > $O/soon.log 2>&1 || die "sooner.py ($O/soon.log)"
  python3 $T/vqm.py $O/e1.vqm $O/e1.pkl > /dev/null || die "parse"
  python3 $T/seqeq.py $fin $O/e1.pkl - $O/e1.vqm.cuts > $O/seqeqe1.log 2>&1 || die "the netlist with the late nets round the logic is not proven equivalent ($O/seqeqe1.log)"
  say "$(tail -1 $O/soon.log); $(tail -1 $O/seqeqe1.log)"
  basename $fin > $O/e1.base                                      # for mutants.py
  keep e1.vqm e1.vqm.kinds; fin=$O/e1.pkl; cur=$O/e1.vqm
}
[ $K -ge 1 ] && [ "${NETOPT_SOON:-0}" = 1 ] && soon
# NETOPT_CODE=1 (seed letter x): cells of six and seven inputs with the same selects read a code of them instead, so that two go in an ALM (encode.py), proven
# the same (obseq.py). Behind S, before the third mapping
code() {
  local z=-
  key code encode.py remap.py resplit.py sooner.py late.py deep.py hotsoon.txt obseq.py aigcec.py wholeeq.py xrob.py $here/$O/sdc_exc_rtl.txt
  if kept c1.vqm c1.vqm.kinds; then python3 $T/vqm.py $O/c1.vqm $O/c1.pkl > /dev/null || die "parse"; fin=$O/c1.pkl; cur=$O/c1.vqm; return; fi
  [ "${NETOPT_SEQ:-0}" = 1 ] && z=$O/zero.pkl
  python3 -u $T/encode.py $fin $cur $O/c1.vqm $O/sdc_exc_rtl.txt $z $T/hotsoon.txt $([ -f $O/rtl0.pkl ] && echo $O/rtl0.pkl || echo $O/i0.pkl) > $O/code.log 2>&1 || { say "THE SELECTS STAY AS THEY ARE: $(tail -1 $O/code.log) ($O/code.log)"; return; }
  python3 $T/vqm.py $O/c1.vqm $O/c1.pkl > /dev/null || die "parse"
  python3 $T/obseq.py $fin $O/c1.pkl > $O/obseqc1.log 2>&1 || die "the netlist with the selects as a code is not proven equivalent ($O/obseqc1.log)"
  say "$(tail -1 $O/code.log); $(tail -1 $O/obseqc1.log)"
  basename $fin > $O/c1.base                                      # for mutants.py
  keep c1.vqm c1.vqm.kinds; fin=$O/c1.pkl; cur=$O/c1.vqm
}
[ $K -ge 1 ] && [ "${NETOPT_CODE:-0}" = 1 ] && code
# The mapping a third time (remap3.py), on other windows again, held to the late paths S works on (hotsoon.txt), with a higher price for time.
# Behind S and not before it: there it finds almost half as much again, because it also maps anew what S has added
eval "$(declare -f remap | sed -E '1s/remap/remap3/; s/key remap remap\.py/key remap3 remap3.py remap.py/; s#[$]T/remap\.py#$T/remap3.py#; s/remap\.log/remap3.log/g; s/remap\.py \(/remap3.py (/; s/k1\b/k3/g; s/hot\.txt/hotsoon.txt/g')"
[ $K -ge 1 ] && [ "${NETOPT_REMAP:-0}" -ge 3 ] && remap3
# NETOPT_OBS=1 (seed letter n): cell inputs that make no difference at any register, memory, multiplier or pin, looked for over all the logic between
# them (obs.py, obs.cpp), proven the same (obseq.py). Behind the third mapping: in front of it the mapping turns a third of the cells back, and the late paths end up worse
nodiff() {
  local z=-
  key nodiff obs.py obs.cpp obseq.py remap.py resplit.py sooner.py late.py deep.py hotsoon.txt aigcec.py wholeeq.py xrob.py $here/$O/sdc_exc_rtl.txt
  if kept n1.vqm n1.vqm.kinds; then python3 $T/vqm.py $O/n1.vqm $O/n1.pkl > /dev/null || die "parse"; fin=$O/n1.pkl; cur=$O/n1.vqm; return; fi
  [ "${NETOPT_SEQ:-0}" = 1 ] && z=$O/zero.pkl
  g++ -O3 -march=native -ffp-contract=off -std=c++20 -Wno-misleading-indentation -o $O/obs $T/obs.cpp > $O/obscc.log 2>&1 || { say "THE INPUTS THAT MAKE NO DIFFERENCE ARE LEFT IN: obs.cpp ($O/obscc.log)"; return; }
  python3 -u $T/obs.py $fin $cur $O/n1.vqm $O/sdc_exc_rtl.txt $z $T/hotsoon.txt $here/$O/obs $([ -f $O/rtl0.pkl ] && echo $O/rtl0.pkl || echo $O/i0.pkl) > $O/obs.log 2>&1 || { say "THE INPUTS THAT MAKE NO DIFFERENCE ARE LEFT IN: $(tail -1 $O/obs.log) ($O/obs.log)"; return; }
  rm -f $O/obs; python3 $T/vqm.py $O/n1.vqm $O/n1.pkl > /dev/null || die "parse"
  python3 $T/obseq.py $fin $O/n1.pkl > $O/obseqn1.log 2>&1 || die "the netlist without the inputs that make no difference is not proven equivalent ($O/obseqn1.log)"
  say "$(tail -1 $O/obs.log); $(tail -1 $O/obseqn1.log)"
  basename $fin > $O/n1.base                                      # for mutants.py
  keep n1.vqm n1.vqm.kinds; fin=$O/n1.pkl; cur=$O/n1.vqm
}
[ $K -ge 1 ] && [ "${NETOPT_OBS:-0}" = 1 ] && nodiff
if [ "${NETOPT_SHORT:-0}" = 1 ]; then short; K=1; fi
# paths the timing analysis does not hold to one clock (constraints that relax or cut paths, clock crossings,
# inputs) and asynchronous inputs: there the way the logic is built matters, which no equivalence proof sees.
# xrob.py evaluates every such capture pin with three values in the RTL synthesis's netlist and in this one; a pin
# that is less defined here, or not decided, gets a gate by the net that held it after the RTL synthesis, or, when
# that is not enough, the RTL synthesis's logic back (restore.py), that step is proven, and the check runs again (a
# restored carry chain changes what other pins read): up to four times, and it must then pass. NETOPT_XROB=0 leaves the step out (to measure it, never for a card).
# A repair of several cells that is not proven in one piece is made in two halves, each with its own proof, down to one cell;
# one cell that is not proven with a gate gets its whole cone back. What is not proven then stops the build.
look() {          # the first check, ten minutes: a step of its own, so that a change to the repair does not repeat it
  key look settle.py xrob.py $here/$O/sdc_exc_rtl.txt
  if kept settle.pkl xrob_fail.txt xrob0.log; then return; fi
  if [ $p = - ]; then cp $O/settle0.pkl $O/settle.pkl; cp $O/settle0.log $O/settle.log       # the same question as before the passes (first)
  else python3 -u $T/settle.py $rtl $O/sdc_exc_rtl.txt $p $O/settle.pkl $z $gone > $O/settle.log 2>&1 || die "settle.py ($O/settle.log)"; fi
  say "$(tail -1 $O/settle.log)"
  python3 -u $T/xrob.py $rtl $fin $O/sdc_exc_rtl.txt $O/xrob_fail.txt $z $p $O/settle.pkl > $O/xrob0.log 2>&1 || grep -q 'RESULT FAIL' $O/xrob0.log || die "xrob.py ($O/xrob0.log)"
  say "$(tail -1 $O/xrob0.log)"
  keep settle.pkl xrob_fail.txt xrob0.log
}
robust() {
  local rtl=$O/i0.pkl z=- p=- t=0
  mend() {        # mend TAG LIST: the pins of LIST restored in $cur and proven against $fin
    local g=$1 l=$2 n e=$O/sdc_exc_rtl.txt; n=$(cut -f1 $l | sort -u | wc -l); touch $O/gated.txt; cp $O/gated.txt $O/gated$g.txt
    case $g in *x) e=- ;; esac                     # the last try: cones copied down to what is still built cell for cell as the RTL synthesis built it
    if python3 $T/restore.py $rtl $fin $cur $l $O/x$g.vqm $z $O/gated.txt $e > $O/restore$g.log 2>&1 \
       && python3 $T/vqm.py $O/x$g.vqm $O/x$g.pkl > /dev/null && python3 $T/seqeq.py $fin $O/x$g.pkl > $O/seqeqx$g.log 2>&1; then
      say "$(grep 'behind a gate (' $O/restore$g.log); $(tail -1 $O/restore$g.log); $(grep -o '[0-9]*s RESULT.*' $O/seqeqx$g.log | paste -sd ' ')"
      fin=$O/x$g.pkl; cur=$O/x$g.vqm; return
    fi
    say "a repair of $n cells is not proven ($(tail -1 $O/restore$g.log | cut -c1-200); $(tail -1 $O/seqeqx$g.log 2>/dev/null); $O/restore$g.log, $O/seqeqx$g.log)"
    cp $O/gated$g.txt $O/gated.txt
    if [ $n -gt 1 ]; then
      cut -f1 $l | sort -u | head -$((n / 2)) > $O/half$g.txt
      awk -F'\t' 'NR == FNR { h[$1]; next } $1 in h' $O/half$g.txt $l > $O/list${g}a.txt; awk -F'\t' 'NR == FNR { h[$1]; next } !($1 in h)' $O/half$g.txt $l > $O/list${g}b.txt
      mend ${g}a $O/list${g}a.txt; mend ${g}b $O/list${g}b.txt
    elif [ ${g%[wx]} = $g ]; then                 # one cell: its cone, no gate (gated.txt: the pins that had their gate)
      awk -F'\t' -v OFS='\t' '{ print $1, $2, $3; for (i = split("ena sclr sload asdata d", p, " "); i; i--) print $1, p[i], 0 }' $l | sort -u >> $O/gated.txt
      mend ${g}w $l
    elif [ ${g%x} = $g ]; then mend ${g}x $l
    else die "the logic of $(cut -f1 $l | head -1) is not proven equivalent when it is restored ($O/restore$g.log, $O/seqeqx$g.log)"; fi
  }
  [ -f $O/rtl0.pkl ] && rtl=$O/rtl0.pkl
  [ "${NETOPT_SEQ:-0}" = 1 ] && z=$O/zero.pkl
  [ "${NETOPT_NEVER:-0}" = 1 ] && p=$O/pairs.pkl
  base=$cur; look
  key robust settle.py xrob.py restore.py seqeq.py wholeeq.py $here/$O/sdc_exc_rtl.txt
  if kept xr.vqm; then python3 $T/vqm.py $O/xr.vqm $O/xr.pkl > /dev/null || die "parse"; fin=$O/xr.pkl; cur=$O/xr.vqm; return; fi
  rm -f $O/gated.txt
  while ! grep -q 'RESULT PASS' $O/xrob$t.log; do
    [ $t -ge 4 ] && die "paths the timing analysis does not hold to one clock are still less defined than after the RTL synthesis ($O/xrob$t.log)"
    cp $O/xrob_fail.txt $O/list$((t + 1)).txt; mend $((t + 1)) $O/list$((t + 1)).txt; t=$((t + 1))
    python3 -u $T/xrob.py $rtl $fin $O/sdc_exc_rtl.txt $O/xrob_fail.txt $z $p $O/settle.pkl > $O/xrob$t.log 2>&1 || grep -q 'RESULT FAIL' $O/xrob$t.log || die "xrob.py ($O/xrob$t.log)"
    say "$(tail -1 $O/xrob$t.log)"
  done
  cp $cur $O/xr.vqm; keep xr.vqm
}
[ $K -ge 1 ] && [ "${NETOPT_XROB:-1}" = 1 ] && robust
# two DSP atoms of one instance that hold a single 18x18 multiplier each become one, as long as the netlist has more atoms than the
# chip has blocks (macpair.py; #4427). No net, logic cell or register changes; macpairchk.py compares the products. Ten seconds, so
# it is not stored. NETOPT_DSP is the number of blocks; 0 leaves the step out.
dsp() {
  rm -f $O/mp.vqm
  python3 $T/macpair.py $fin $cur $O/mp.vqm ${NETOPT_DSP:-66} > $O/macpair.log 2>&1 || die "macpair.py ($O/macpair.log)"
  say "$(tail -1 $O/macpair.log)"
  [ -f $O/mp.vqm ] || return 0
  python3 $T/vqm.py $O/mp.vqm $O/mp.pkl > /dev/null || die "parse"
  python3 $T/macpairchk.py $fin $O/mp.pkl > $O/macpairchk.log 2>&1 || die "the netlist with joined multipliers is not the one before ($O/macpairchk.log)"
  say "$(tail -1 $O/macpairchk.log)"
  fin=$O/mp.pkl; cur=$O/mp.vqm
}
[ "${NETOPT_DSP:-66}" = 0 ] || dsp
# no path may go through far more logic than any after the RTL synthesis (deep.py; #4505: 67 tables in a row, every step proven). Half a minute
python3 $T/deep.py $([ -f $O/rtl0.pkl ] && echo $O/rtl0.pkl || echo $O/i0.pkl) $fin > $O/deep.log 2>&1 || die "a path goes through far more logic than after the RTL synthesis: $(tail -1 $O/deep.log) ($O/deep.log)"
say "$(tail -1 $O/deep.log)"
# small memories whose word is read and used in the clock after its write (rwtimed.txt): have Quartus time that way (rwtimed.py). One
# setting of these cells, no logic; the read-back below compares it with the rest
if [ -f $T/rwtimed.txt ]; then
  python3 $T/rwtimed.py $cur $O/rw.vqm $T/rwtimed.txt > $O/rwtimed.log 2>&1 || die "rwtimed.py: $(tail -1 $O/rwtimed.log) ($O/rwtimed.log)"
  say "$(tail -1 $O/rwtimed.log)"
  python3 $T/vqm.py $O/rw.vqm $O/rw.pkl > /dev/null || die "parse"
  fin=$O/rw.pkl; cur=$O/rw.vqm
fi
cp $fin $O/proven.pkl
python3 $T/pllrtl.py $cur $O/hyb.vqm > $O/pllrtl.log 2>&1 || die "pllrtl.py"
say "$(python3 $T/dupwire.py $O/hyb.vqm || echo dupwire.py failed)"
RTL_MAP_LOG=$O/map_rtl.log RENAMES=$O/renames.txt python3 $T/vqmfix.py $O/hyb.vqm $top.vqm > $O/vqmfix.log 2>&1 || die "vqmfix.py ($O/vqmfix.log)"
say "$(tail -1 $O/vqmfix.log)"
python3 $T/project.py $top $O/map_rtl.rpt $O/proven.pkl $O/renames.txt > $O/project.log 2>&1 || die "project.py ($O/project.log)"
say "$(tail -1 $O/project.log)"
rm -rf db incremental_db
if [ "${NETOPT_NO_MAP:-0}" = 1 ]; then say "stopped before the second synthesis (NETOPT_NO_MAP)"; exit 0; fi
quartus_map $top > map.log 2>&1 || die "quartus_map on the netlist (map.log)"
say "netlist route: $(grep -m1 'Estimate of Logic utilization' output_files/$top.map.rpt | grep -o '[0-9][0-9,]*' | head -1) ALMs needed"
for w in 13410; do          # constant pins: the same pins at the same values as in the normal flow
  a=$(grep "($w)" $O/map_rtl.log | sed 's/ File.*//; s/^ *//' | sort | md5sum); b=$(grep "($w)" map.log | sed 's/ File.*//; s/^ *//' | sort | md5sum)
  [ "$a" = "$b" ] || die "pins tied to a constant differ from the normal flow (warning $w in map.log against $O/map_rtl.log)"
done
# read back what quartus_map now holds, in a copy: the project's own database stays as quartus_map left it for the fit
rm -rf $O/rb; mkdir -p $O/rb && cp -r db $top.qpf $top.qsf $O/rb/ || die "copy for the read-back"
(cd $O/rb && quartus_sta -t ../atomize.tcl > ../atomize_back.log 2>&1 && quartus_cdb $top --vqm=back.vqm > ../cdb_back.log 2>&1) || die "read-back of the netlist project ($O/atomize_back.log, $O/cdb_back.log)"
# (cdbnames.py, not vqm.py: #4648 was stopped here for three cells whose plain names vqm.py does not read as quartus_cdb writes them)
python3 $T/cdbnames.py $O/rb/back.vqm $O/back.pkl > $O/cdbnames_back.log 2>&1 || die "the read-back netlist is not read whole ($O/cdbnames_back.log)"
python3 $T/rtcheck.py $O/proven.pkl $O/back.pkl > $O/rtcheck.log 2>&1 || die "the netlist quartus_map holds is not the proven one ($O/rtcheck.log)"
say "$(tail -1 $O/rtcheck.log)"
ioview $O/rb $O/io_net.txt $PWD/$O/eda_net.log || die "pin view of the netlist's synthesis ($O/eda_net.log)"
cmp -s $O/io_rtl.txt $O/io_net.txt || die "a pin's buffer differs from the RTL synthesis (diff $O/io_rtl.txt $O/io_net.txt)"
say "pins: $(tail -1 $O/eda_net.log), the same as after the RTL synthesis"
# the constraints view of the netlist's synthesis, with the SDC files as project.py left them
cp ./*.sdc $O/rb/ 2>/dev/null
sdcview $O/rb $here/$O/sdc_net.log || die "constraints view of the netlist's synthesis ($O/sdc_net.log)"
rtlpkl=$O/i0.pkl; [ -f $O/rtl0.pkl ] && rtlpkl=$O/rtl0.pkl; [ -f $O/rtlall.pkl ] && rtlpkl=$O/rtlall.pkl
python3 $T/sdcview.py view $O/sdc_rtl.log $O/sdc_names_rtl.txt $O/renames.txt $O/sdc_rtl.view $O/sdc_colls_rtl.txt $O/sdc_exc_rtl.txt > $O/sdcview.log 2>&1 \
  && python3 $T/sdcview.py view $O/sdc_net.log $O/rb/sdc_names.txt $O/renames.txt $O/sdc_net.view $O/rb/sdc_colls.txt $O/rb/sdc_exc.txt >> $O/sdcview.log 2>&1 \
  && python3 $T/sdcview.py cmp $O/sdc_rtl.view $O/sdc_net.view $rtlpkl $O/back.pkl >> $O/sdcview.log 2>&1 \
  || die "the timing constraints do not see the same registers as after the RTL synthesis ($O/sdcview.log)"
say "$(tail -1 $O/sdcview.log)"
if [ -f $T/rwtimed.txt ]; then          # what Quartus says about them, before a fit (it stops nothing: the fit's timing check has these paths)
  { echo "set top $top"; echo "set tables {"; sed 's/#.*//' $T/rwtimed.txt | grep . | sed 's/.*/  {&}/'; echo "}"; cat $T/rwtimed.tcl; } > $O/rwtimed_sta.tcl
  (cd $O/rb && timeout 900 quartus_sta -t $here/$O/rwtimed_sta.tcl > $here/$O/rwtimed_sta.log 2>&1) || true
  while read -r l; do say "$l"; done < <(grep '^RWT ' $O/rwtimed_sta.log || echo "RWT: no report ($O/rwtimed_sta.log)")
fi
rm -rf $O/rb
[ "${NETOPT_KEEP:-0}" = 1 ] || rm -f $O/sdc_names_rtl.txt $O/sdc_colls_rtl.txt $O/sdc_exc_rtl.txt $O/x[0-9]*.vqm $O/x[0-9]*.pkl $O/xrob_fail.txt $O/settle.pkl $O/settle0.pkl $O/xr.vqm $O/xr.pkl $O/sdc_rtl.view $O/sdc_net.view $O/in.vqm $O/in_rtl.vqm $O/j0.vqm $O/j0.pkl $O/rtlall.pkl $O/z0.vqm $O/z0.pkl $O/rtl0.pkl $O/d*.vqm $O/m*.vqm $O/r.vqm $O/r.vqm.kinds $O/r.pkl $O/r[0-9].vqm $O/r[0-9].vqm.kinds $O/r[0-9].pkl $O/ctl.vqm $O/ctl.pkl $O/rc[0-9].vqm $O/rc[0-9].vqm.kinds $O/rc[0-9].pkl $O/s[0-9].vqm $O/s[0-9].vqm.kinds $O/s[0-9].vqm.cuts $O/s[0-9].pkl $O/rd[0-9].vqm $O/rd[0-9].vqm.kinds $O/rd[0-9].pkl $O/f1.vqm $O/f1.vqm.kinds $O/f1.pkl $O/f1[ab].pkl $O/c1.vqm $O/c1.vqm.kinds $O/c1.pkl $O/e1.vqm $O/e1.vqm.kinds $O/e1.vqm.cuts $O/e1.pkl $O/hyb.vqm $O/back.vqm $O/i*.pkl $O/d*.pkl $O/m*.pkl $O/back.pkl $O/*.feq $O/*.proven $O/*.strash 2>/dev/null
say "done${shortbase:+ (short route on $shortbase)}"
