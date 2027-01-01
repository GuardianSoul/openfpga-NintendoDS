#!/usr/bin/env bash
# The exact area cuts of docs/results/room-cuts-20261223: every cut switched on against the source before it, and with a fault
# planted that must be caught. One build and one run at a time, nice 10. The ARM7's three: sim/arm/tools/a7cuts_test.sh.
#   [ONLY="names"] [QUICK=1] [LIST=1] sim/room_cuts/run.sh [REF]      QUICK: fewer seeds and clocks. LIST: the names, no run
# Verdict: ALL AS EXPECTED or WRONG. Logs in build/room_cuts/NAME.log
set -uo pipefail
cd "$(dirname "$0")/../.."; root=$PWD; ref=${1:-3dbc90cd9}; O=build/room_cuts; mkdir -p $O; bad=0; q=${QUICK:-}
export VERILATOR=${VERILATOR:-$root/tools/verilator-locked}
ran=0; sel=${ONLY:-}; unset ONLY                  # (cyc_lockstep.py reads ONLY too: it would leave its own programs out)
t() { # NAME pass|fail COMMAND...: pass = exit code 0
    local n=$1 want=$2 rc got v; shift 2
    [ -z "$sel" ] || [[ " $sel " == *" $n "* ]] || return 0
    [ -z "${LIST:-}" ] || { echo "$n ($want)"; return 0; }
    ran=$((ran + 1)); nice -n 10 "$@" > $O/$n.log 2>&1 < /dev/null; rc=$?
    grep -qE 'Exiting due to|did not change' $O/$n.log && rc=2
    case $rc in 0) got=pass;; 1) got=fail;; *) got="no result (rc $rc)";; esac      # (2: a build or set-up that failed is no catch)
    [ "$got" = "$want" ] && v=ok || { v=WRONG; bad=1; }
    echo "$v $n: $got (wanted $want)  $(grep -E 'EQUIVALENT|DIFFER|differ|equal|PASS|FAIL|Error:|identical|TEST' $O/$n.log | tail -1 | cut -c1-150)"
}

# ---- the ARM9 (A9_CUT; sim/arm, the card's ARM9: config lsq): every test program clock by clock, and random programs
CL=sim/arm/tools/cyc_lockstep.py; TBS=build/cyc_lockstep
a9build() { # NAME SOURCE [ARGS]: kept while the script runs, built once
    [ -f $O/$1.built ] && return 0
    python3 $CL build "$1" "$2" lsq "${@:3}" && touch $O/$1.built
}
a9ref() { a9build rc_ref "$ref" || return 2; [ -f $O/rc_ref.ran ] || { python3 $CL run rc_ref && touch $O/rc_ref.ran; } || return 2
    [ "$(ls $TBS/rc_ref/t | wc -l)" -ge 150 ] || { echo "too few traces"; return 2; }; }      # (some 38 programs, five files each)
a9rand() { # NAME: 0 equal, 1 not
    local n=$1 k=${2:-40} g r=0; [ -z "$q" ] || k=$((k / 4))
    for g in ldwb lmul req1; do GEN=$g bash sim/arm/tools/ldwb_test.sh $TBS/rc_ref/obj/Vtb_arm $TBS/$n/obj/Vtb_arm $k || r=1; done; return $r
}
a9() { # NAME CUT [ARGS]: on, every test program and the random ones
    a9ref && a9build rc_$1 work -GA9_CUT=$2 "${@:3}" && a9rand rc_$1 || return; python3 $CL run rc_$1 && python3 $CL diff rc_ref rc_$1
    local r=$?; rm -rf $TBS/rc_$1 $O/rc_$1.built; return $r
}
a9m() { # CUT MUTANT [TESTS]: the random programs first, then the named test programs
    a9build rc_ref "$ref" && a9build rc_$2 work -GA9_CUT=$1 +define+$2 || return 2
    local r=0; a9rand rc_$2 20 || r=1
    if [ $r = 0 ]; then a9ref || return 2; ONLY="${3:-cache9 cache9_slowbus swflush9 hum9 ldmunc9 mrcuse9 dtcmcp9 irqsh9 stress_dual_c}" python3 $CL run rc_$2
        python3 - $TBS/rc_ref/t $TBS/rc_$2/t <<'P'
import os,sys
a,b=sys.argv[1:]; fs=os.listdir(b)
if not fs or any(not os.path.exists(f"{a}/{f}") for f in fs): print("no traces to compare"); sys.exit(2)
rd=lambda p:[l for l in open(p) if not l.startswith("- ")]
sys.exit(any(rd(f"{a}/{f}")!=rd(f"{b}/{f}") for f in fs))
P
        r=$?
    fi
    rm -rf $TBS/rc_$2 $O/rc_$2.built; return $r
}
export -f a9build a9ref a9rand a9 a9m; export CL TBS O ref q
[ -n "${KEEP:-}" ] || rm -f $O/rc_*.built $O/rc_*.ran      # (KEEP=1: the reference's build and traces of an earlier run)
# (the test programs: local-assets/arm-tests as `make fetch-tests` or another worktree's, then `make arm-images`)
[ -n "${LIST:-}" ] || [ -s build/arm/armwrestler.hooks ] || make -s arm-images > $O/images.log 2>&1 || { echo "WRONG: no ARM test programs ($O/images.log)"; exit 2; }
B=(bash -c '"$@"' _)                              # (a function under nice)
t a9_off     pass "${B[@]}" a9 off 0
t a9_cmok    pass "${B[@]}" a9 cmok 1
t a9_req1    pass "${B[@]}" a9 req1 3
t a9_mulh    pass "${B[@]}" a9 mulh 4
t a9_rbs     pass "${B[@]}" a9 rbs 8
t a9_11      pass "${B[@]}" a9 11 11                      # (without the split multiply: rc_ref's traces, its fault included)
t a9_all     pass "${B[@]}" a9 all 15
t a9_mix     pass "${B[@]}" a9 mix_mulh 15 -GA7_MULH=1       # (the release's set: with the ARM7's split multiply)
t a9_cmok_m  fail "${B[@]}" a9m 1 ARM9_CMOK_MUT
t a9_req1_m  fail "${B[@]}" a9m 3 ARM9_REQ1_MUT
t a9_req1w_m fail "${B[@]}" a9m 3 ARM9_REQ1W_MUT
t a9_mulhc_m fail "${B[@]}" a9m 4 A9_MULHC_MUT
t a9_mulhs_m fail "${B[@]}" a9m 4 A9_MULHS_MUT
t a9_mulhw_m fail "${B[@]}" a9m 4 A9_MULHW_MUT
t a9_rbs_m   fail "${B[@]}" a9m 8 ARM9_RBS_MUT

mulhi() { a9build rc_mulhi work -GA9_CUT=4 || return 2; bash sim/arm/tools/mulhi_wait.sh $TBS/rc_mulhi/obj/Vtb_arm; local r=$?; rm -rf $TBS/rc_mulhi $O/rc_mulhi.built; return $r; }
export -f mulhi; t a9_mulhi pass "${B[@]}" mulhi         # (every long multiply behind 23 kinds of instruction, against Python)

# ---- the fabric (GL_CUT 2, 32, 64): the DMA bench at the card's settings with the sound side path's traffic, and its save path; the
# whole log (each run's clocks and a hash of every request) must be the reference source's
fab() { # TAG MODE PARAMETERS MUTANT: PARAMETERS "NAME ...": set to 1 in a copy of nds_fabric
    local d=$O/fab_$1 p m=$2; rm -rf $d; mkdir -p $d; cp rtl/ds/nds_fabric.sv $d/new.sv
    for p in $3; do grep -q "parameter integer $p = 0" $d/new.sv || return 2; sed -i "s/parameter integer $p = 0/parameter integer $p = 1/" $d/new.sv; done
    local e="LOAD=1 RAW=1 B16=1 SSQ=1 GXP=2 PDR=1 SN=60"; [ $m = ss ] && e="SSTEST=1 RAW=1 B16=1 SSQ=1 GXP=2 PDR=1"
    if [ ! -s $O/fabref_$m.log ]; then
        git show "$ref:rtl/ds/nds_fabric.sv" > $d/ref.sv
        env $e FAB=$d/ref.sv OUT=$O/fabsim bash sim/ds/dma_engine/run.sh ref_$m 0 3; grep -v "^- " $O/fabsim/ref_$m/run.log > $O/fabref_$m.log || return 2
        grep -qE "errors 0$" $O/fabref_$m.log || { rm $O/fabref_$m.log; return 2; }
    fi
    env $e FAB=$d/new.sv OUT=$O/fabsim bash sim/ds/dma_engine/run.sh $1 0 3 $4        # (its exit code says little: the log does)
    grep -v "^- " $O/fabsim/$1/run.log > $d/run.log || return 2; rm -rf $O/fabsim/$1
    [ $m = ss ] || grep "sound side path" $d/run.log
    diff $O/fabref_$m.log $d/run.log > $d/diff && echo "identical, $(wc -l < $d/run.log) lines" || { echo "DIFFER"; head -5 $d/diff; return 1; }
}
export -f fab; rm -f $O/fabref_*.log
t fab_off    pass "${B[@]}" fab off   main ""
t fab_ra1    pass "${B[@]}" fab ra1   main RA_ADD1
t fab_sqm    pass "${B[@]}" fab sqm   ss   SQ_M10K
t fab_pwsd   pass "${B[@]}" fab pwsd  main PWSD
t fab_snj    pass "${B[@]}" fab snj   main "" SN_JUNK              # (the sound's address without its copy, nds_top GL_CUT 16384: anything between two requests; docs/results/room-copies-20261230)
t fab_207    pass "${B[@]}" fab c207  main "RA_ADD1 PWSD"          # (the card: GL_CUT 207 has no 32)
t fab_all    pass "${B[@]}" fab all   main "RA_ADD1 SQ_M10K PWSD"
t fab_all_ss pass "${B[@]}" fab allss ss   "RA_ADD1 SQ_M10K PWSD"
t fab_ra1_m  fail "${B[@]}" fab ra1m  main RA_ADD1 FAB_RA1_MUT
t fab_sqm_m  fail "${B[@]}" fab sqmm  ss   SQ_M10K FAB_SQM_MUT
t fab_pwsd_m fail "${B[@]}" fab pwsdm main PWSD    FAB_PWSD_MUT
t fab_snj_m  fail "${B[@]}" fab snjm  main "" SN_JUNK_MUT

# ---- the timers without adders (GL_CUT 4): clock by clock, every pin
n=1000000; [ -z "$q" ] || n=200000
X='s/RT_LFSR = 0/RT_LFSR = 1/'
t sdram      pass env MUTATE_EXPR="$X" bash sim/pocket/mc_eq/mc_eq.sh $ref 3 $n
t sdram_m    fail env MUTATE_EXPR="$X;s/rl_at(1023 - REFRESH_CYCLES)/rl_at(1022 - REFRESH_CYCLES)/" bash sim/pocket/mc_eq/mc_eq.sh $ref 1 $n
X='s/INIT_LFSR = 0/INIT_LFSR = 1/'
t psram      pass env MUTATE_EXPR="$X" bash sim/pocket/psram_eq/b8_eq.sh $ref 4 2000
t psram_m    fail env MUTATE_EXPR="$X;s/li_at(T_INIT);/li_at(T_INIT - 1);/" bash sim/pocket/psram_eq/b8_eq.sh $ref 1 500

# ---- the two dropped I/O words (GL_CUT 1): every other register, random reads and writes
io() { local o; o=$(NOID=1 MUTATE_EXPR="$1" bash sim/ds/io_eq/io_eq.sh $ref ${2:-2000000} 2>&1); echo "$o"; grep -q DIFFER <<< "$o" && return 1; grep -q EQUIVALENT <<< "$o" || return 2; }
export -f io
t io_noid    pass "${B[@]}" io 's/NO_ID = 0/NO_ID = 1/'
t io_noid_m  fail "${B[@]}" io 's/NO_ID = 0/NO_ID = 1/;s/`ifdef IO_NOID_MUT/`ifndef IO_NOID_MUT/'

# ---- the sound's busy and key-on bits in the register RAM (GL_CUT 8): two engines side by side; then melonDS's SPU as ever
snd() { # TAG SEEDS [MUTANT]
    local d=$O/snd_$1 s; rm -rf $d; mkdir -p $d
    $VERILATOR --binary --timing -j 4 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL ${3:+"+define+$3"} --top-module tb_sound_busy --Mdir $d/obj \
        rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv rtl/sound/sound_ram.sv rtl/sound/sound.sv sim/room_cuts/tb_sound_busy.sv > $d/v.log 2>&1 || return 2
    for s in $(seq 1 $2); do $d/obj/Vtb_sound_busy +seed=$s +rstclr +cycles=$([ -z "$q" ] && echo 6000000 || echo 1500000) 2>&1; done | tee $d/run.log; rm -rf $d/obj
    # +rstclr: the reference's reset zeroes SOUNDxCNT bits 30:24 too (the known difference); sound.sv's own checks count as caught
    grep -qE 'DIFFER: |%Error: sound\.sv:[0-9]+: Assertion' $d/run.log && return 1; [ "$(grep -c 'EQUIVALENT: ' $d/run.log)" = "$2" ] || return 2     # (2: too little happened, or no verdict)
}
export -f snd
t snd        pass "${B[@]}" snd on 4
t snd_kbon_m fail "${B[@]}" snd m1 1 SND_KBON_MUT
t snd_row_m  fail "${B[@]}" snd m2 1 SND_KBROW_MUT

# ---- the cartridge cache without its copy of the address (GL_CUT 128): the clients' words and every command against the reference
# source; the bench's client changes its address as soon as the cache lets it go. land: blocks read while they land, save states
cart() { # TAG SEEDS [MUTANT]
    local o r; export QA=1 VDEFS="${3:++define+$3}" JOBS=4 OUT=$O/cart_$1
    o=$(bash sim/pocket/scpu_eq/scpu_eq.sh $ref $2 $([ -z "$q" ] && echo 2000 || echo 600) 24 2>&1); r=$?; echo "$o" | tail -20; rm -rf $OUT/obj
    grep -qE "changed in use|new\.sv:[0-9]+: Verilog .stop" <<< "$o" && { echo "DIFFER: the address changed in use"; return 1; }
    grep -q "seeds pass" <<< "$o" || return 2
    return $r
}
land() { # SEEDS
    export QA=1 PART=1 BUILD_ONLY=1 JOBS=4 OUT=$O/cart_land; local s r=0
    bash sim/pocket/scpu_eq/scpu_eq.sh $ref 1 1 24 || return 2
    for s in $(seq 1 $1); do
        timeout 3000 $OUT/obj/Vtb_scpu_eq --ref $OUT/ref.bin --new $OUT/new.bin --part 1 --seed $s --reads 1000 --link 1 --noref 1 --ss 3 > $OUT/$s.log 2>&1
        grep -E '^(PASS|FAIL)' $OUT/$s.log | cut -c1-200; grep -q '^PASS' $OUT/$s.log || r=1
    done
    rm -rf $OUT/obj; return $r
}
export -f cart land
t cart_qa    pass "${B[@]}" cart qa 6
t cart_land  pass "${B[@]}" land 3
t cart_qa_m  fail "${B[@]}" cart m 2 SCPU_QA_MUT

# ---- the settings without a synchronizer (GL_CUT 16): the settings and gestures test on the crossing as the switch makes it
t set_raw    pass env REF_ONLY=1 DEFS="+define+TB_SET_RAW" python3 sim/pocket_ds/settings_test.py
t set_raw_m  fail env REF_ONLY=1 DEFS="+define+TB_SET_RAW +define+SET_RAW_MUT" python3 sim/pocket_ds/settings_test.py
rm -rf $TBS/rc_ref $O/rc_*.built $O/rc_*.ran $O/fabsim
[ -z "${LIST:-}" ] || exit 0
[ $ran != 0 ] || { echo "WRONG: no test has that name"; exit 2; }
[ $bad = 0 ] && echo "ALL AS EXPECTED ($ran)" || echo "WRONG"
exit $bad
