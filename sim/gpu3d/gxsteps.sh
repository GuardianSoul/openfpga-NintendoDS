#!/bin/bash
# gxsteps.sh: the geometry engine's steps after 0.6.0, one name a step (docs/results/geo-speed-20261222/next-steps.md on claude/geo-speed3)
#   gxsteps.sh args STEP          the parameters (gpu3d_geom names) for GEOM_G
#   gxsteps.sh lint STEP...       elaboration alone (verilator --lint-only, no build): the engine with that step's switches
#   gxsteps.sh build STEP         tb_geom -> build/gxsteps/tb_STEP under the machine's build lock (geom.mk takes it)
#   gxsteps.sh mut STEP           the same from a copy of HEAD with all of gxsteps.STEP.muts as run-time bugs (+mut=N): build/gxsteps/tb_mSTEP
#                                 (MUTS=FILE: that list instead, e.g. gxsteps.swapbusy.muts, which tb_geom --swapbusy catches)
#                                 (EXTRA=...: more verilator arguments, as tc_eq/run.sh gives)
#   DRY=1 before build or mut: everything but the compile (make -n)
# STEP: rel (0.6.0's switches), tiny (rel with TXW and MXH alone), small (rel and the four switches of step 2 and 3 that need no unit and no new image), light (step 1), lsmall (both, with LVO), full (step 2: the complete engine with the two small units), full0 (the same with the old two),
#   next (step 3: full, LIGHT_VECTORs overlapped, TEXIMAGE_PARAM in three words, the matrix command with the polygon behind it),
#   nalu (next with the microcode's ALU of 17 bits, image up3my; tools/gxasm/nycheck.py first)
#   STEPh: STEP with the front waiting for the finish unit's records from the second job behind them on (LHLD)
#   STEPs1: STEP with one search for a packed command word's next command (gpu3d_gxfront SRCH1, core_top_ds GX_SRCH1)
#   STEPt8: STEP with CWR (gpu3d_gxclip1), PWS and APA, the same clocks
#   STEPt7: STEP with gpu3d_gxclip1 CWN, the same clocks
#   STEPt6: STEP with three more (gpu3d_gxeng HC0R, VPE and gpu3d_gxlight3 LTM), the same clocks
#   STEPt5: STEP with 075's two timing cuts (gpu3d_gxeng LFP and C0R), the same clocks
#   STEPtc: STEP with the two timing cuts of 2026-12-23 (gpu3d_gxeng FWT and RFA2), the same clocks
#   dsa (nalu with the lanes' sums down a chain of DSP blocks, image up3mz; nycheck.py -dsa first; the simulation runs the lanes beside it and compares)
cd "$(dirname "$0")/../.." || exit 1; W=$PWD
export PATH=build/tools/oss-cad-suite/bin:$PATH
REL="-GEPV=1 -GBEGF=1 -GFBS=1 -GMXF=1 -GBEGS=1 -GDSCOST=1 -GLFU=1 -GFDIV=1 -GPFM=1 -GTSP=1 -GTSP2=1 -GTSP3=1"
LIGHT="$REL -GLPIPE=1 -GLSTATE=1"
SMALL="-GTXW=1 -GTGN=1 -GMXH=1 -GMPC=1"
FULL0="$LIGHT -GVMM=1 -GCLU=1 -GDSCNT=1 -GCULU=1 -GTGN=1 -GTG3=1 -GMXH=1 -GMPC=1 -GBSYE=1 -GM32=1"
args() { case $1 in *h) echo "$(args "${1%h}") -GLHLD=1";; *t8) echo "$(args "${1%t8}") -GCWR=1 -GPWS=1 -GAPA=1";; *t7) echo "$(args "${1%t7}") -GCWN=1";; *t6) echo "$(args "${1%t6}") -GHC0R=1 -GVPE=1 -GLTM=1";; *t5) echo "$(args "${1%t5}") -GLFP=1 -GC0R=1";; *s1) echo "$(args "${1%s1}") -GSRCH1=1";; *tc) echo "$(args "${1%tc}") -GFWT=1 -GRFA2=1";; rel) echo "$REL";; light) echo "$LIGHT";; small) echo "$REL $SMALL";; tiny) echo "$REL -GTXW=1 -GMXH=1";; lsmall) echo "$LIGHT $SMALL -GLVO=1";; full0) echo "$FULL0";; full) echo "$FULL0 -GCUL1=1 -GCLU1=1";; next) echo "$FULL0 -GCUL1=1 -GCLU1=1 -GLVO=1 -GTXW=1 -GMTF=1";; nalu) echo "$FULL0 -GCUL1=1 -GCLU1=1 -GLVO=1 -GTXW=1 -GMTF=1 -GNALU=1";; dsa) echo "$FULL0 -GCUL1=1 -GCLU1=1 -GLVO=1 -GTXW=1 -GMTF=1 -GNALU=1 -GDSA=1";; *) echo "no step $1" >&2; return 1;; esac; }
mk() { # SRC NAME ARGS...
  make -C "$1" "${@:4}" GEOM_BUILD=$W/build/gxsteps/$2 GEOM_DSCLIP=1 GEOM_MELON=${GEOM_MELON:-/home/user/Git/NDS_Pocket/build/census-melonds} GEOM_FF=1 GEOM_LUNIT=1 GEOM_VFIN=2 GEOM_USORT=1 GEOM_PAR=3 GEOM_SPILL=0 \
    GEOM_G="-GEAW=10 -GDIV_P2X=0 -GFF_VTX=1 -GFF_TC1=1 -GFU_ZSH=1 -GFU_BG=1 -GMS=1 -GSPLIT=1 -GRF_PUMP=1 -GRF_W2=1 -CFLAGS -DGEOM_RF_PUMP $3 -CFLAGS -DGEOM_LFU" $W/build/gxsteps/$2/obj-lu-vf2-ff-par3/Vgpu3d_geom; }
case $1 in
args) args "$2";;
lint) shift; r=0; for s in "$@"; do a=${ARGS:-$(args "$s")} || exit 1
    c=$(mk $W lint "$a" -n 2>/dev/null | sed ':a;/\\$/{N;s/\\\n//;ba}' | grep -m1 -- '--top-module')
    sv=$(grep -oE '[^ ]+\.(sv|v|vlt)\b' <<<"$c" | grep -v '^+' | awk '!s[$0]++'); f=$(grep -oE -- '(-G[A-Z0-9_]+=[^ ]+|-I[^ ]+|\+incdir[^ ]+|-Wno-[^ ]+|--top-module [^ ]+)' <<<"$c")
    [ -n "$sv" ] || { echo "$s: no command"; exit 1; }
    o=$(nice -n 10 verilator --lint-only --assert --timing $f $DEF $sv 2>&1 | grep '^%Error'); [ -z "$o" ] && echo "$s: elaborates" || { echo "$s:"; head -5 <<<"$o" | cut -c1-250; r=1; }; done; exit $r;;
build|mut) s=$2; a="$(args "$s")${EXTRA:+ $EXTRA}" || exit 1; src=$W; n=$s; [ $1 = mut ] && { n=m$s; src=$W/build/gxsteps/src_$s; }
    mkdir -p build/gxsteps/$n build/gxsteps/tmp
    if [ $1 = mut ]; then
        rm -rf "$W/build/gxsteps/src_${s:?}"; mkdir -p $src/build/geom; git archive HEAD rtl sim tools sw Makefile | tar x -C $src || exit 1; fi
    mkdir -p $src/build/geom; (cd $src && python3 tools/gxasm/ucode.py > /dev/null) || exit 1; cp $src/build/geom/ucode.h build/gxsteps/$n/
    if [ $1 = mut ]; then                                                       # (after the images are written: one of the bugs is in an image)
        python3 sim/gpu3d/mutsel.py $src ${MUTS:-sim/gpu3d/gxsteps.$s.muts} > build/gxsteps/$n.muts || { tail -3 build/gxsteps/$n.muts; exit 1; }; fi
    touch -d '2 days ago' $src/tools/gxasm/*.py; touch $src/rtl/gpu3d/*.sv; sleep 1; touch build/gxsteps/$n/ucode.h                # (make does not write the images again)
    if [ -n "$DRY" ]; then mk $src $n "$a" -n | grep -c "ucode.py" | sed "s/^/$n: images written again by make: /"; mk $src $n "$a" -n | grep -c -- --top-module | sed "s/^/$n: verilator commands: /"; exit; fi
    until [ $(free -g | awk 'NR==2{print $7}') -ge 12 ] && [ $(cut -d. -f1 /proc/loadavg) -lt ${MAX_LOAD:-28} ]; do sleep 5; done
    TMPDIR=$W/build/gxsteps/tmp nice -n 10 bash -c "$(declare -f mk); W=$W; mk $src $n '$a'" > build/gxsteps/$n.log 2>&1 || { echo "$n: build failed"; grep -m5 rror build/gxsteps/$n.log | cut -c1-250; exit 1; }
    cp --remove-destination build/gxsteps/$n/obj-lu-vf2-ff-par3/Vgpu3d_geom build/gxsteps/tb_$n && rm -rf "$W/build/gxsteps/${n:?}" "$W/build/gxsteps/src_${s:?}" && echo "tb_$n built $(date +%H:%M)";;
*) sed -n 2,10p "$0";;
esac
