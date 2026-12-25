#!/usr/bin/env bash
# The I/O registers' read path without a choice in the fabric (GL_CUT 1024, docs/results/room-io-rdz-20261224) against the text at REF:
#   fab   nds_fabric RDZ, the card's parameters: every output and the copy queue every clock (bench from fab_tm's, mktb.py)
#   io    nds_io + nds_sys + nds_spi + nds_top's sound word and WiFi block, RDZ (bench from sim/sys/ioram's, mkio.py)
#   disp  nds_disp's read word, RDZ (mkdisp.py)
#   all   fab and io together, each side's fabric with its own I/O units: no assumption about when an I/O word may be on (mkall.py)
#   sim/ds/rdz_eq/run.sh BUILD_DIR [REF=d502a46d0] [CYCLES=2000000]
# DSET=1: the DMA set on both sides (claude/next-mem, mkset.py), with DMA_IOF 5: a DMA's I/O write ends in its request clock, so the
# device answers while the next access loads. REF is then a text that has the set, without RDZ
# then the planted bugs, each of which must be noticed. ONLY="fab io disp all mut": the parts to run
set -euo pipefail
cd "$(dirname "$0")/../../.."
B=${1:?build folder}; REF=${2:-d502a46d0}; CYC=${3:-2000000}; ONLY=${ONLY:-fab io disp all mut}
V=${VERILATOR:-build/tools/oss-cad-suite/bin/verilator}; LOCK=$HOME/.cache/nds-sim-build.lock; mkdir -p "$HOME/.cache" "$B/old"
FL="--binary --timing -j 4 -O2 -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-MULTIDRIVEN -Wno-PINMISSING -Wno-TIMESCALEMOD"
files="sys/sys_ram sys/sys_irq sys/sys_timers sys/sys_ipc sys/sys_math sys/sys_dma sys/nds_sys ds/nds_io ds/nds_spi"
git show "$REF:rtl/ds/nds_fabric.sv" | sed 's/^module nds_fabric /module nds_fabric_ref /' > "$B/nds_fabric_ref.sv"; grep -q "module nds_fabric_ref" "$B/nds_fabric_ref.sv"
python3 sim/ds/fab_rdor_eq/mktb.py sim/ds/fab_dsrc_eq/tb.sv > "$B/tb0.sv"; python3 sim/ds/fab_tm/mktb.py "$B/tb0.sv" > "$B/tb1.sv"
if [ "${DSET:-0}" != 0 ]; then python3 sim/ds/rdz_eq/mkset.py "$B/tb1.sv" > "$B/tb2.sv"; mv "$B/tb2.sv" "$B/tb1.sv"; fi
python3 sim/ds/rdz_eq/mktb.py "$B/tb1.sv" > "$B/tb_fab.sv"
names=$(for f in $files; do git show "$REF:rtl/$f.sv"; done | sed -nE 's/^module +([a-z0-9_]+).*/\1/p' | sort -u | paste -sd'|')
for f in $files; do git show "$REF:rtl/$f.sv" | sed -E "s/_MUT\b/_MUT_OLD/; s/\b($names)\b/old_\1/g" > "$B/old/${f##*/}.sv"; done
git show "$REF:rtl/ds/nds_top.sv" > "$B/old_top.sv"
build() {  # KIND DIR [DEFINE]
    local d=$B/$2 x=${3:+-D$3}; [ -x "$d/Vtb_rdz_$1" ] && return 0; mkdir -p "$d"
    local card="-GIOF=1 -GRAW=1 -GUALL=0 -GSQT=1 -GACKQ=1 -GTM=511 -GFRO=1 -GSSM=${SSM:-2} -GRA=1 -GB8=1 -GBW=0 -GBS=1 -GCWF=1 -GPOWD=1 -GPACE=0 -GPMM=0 -GA7F=0 -GGBA=1"
    if [ "${DSET:-0}" != 0 ]; then card=${card/-GIOF=1/-GIOF=5}; card=${card/-GUALL=0/-GUALL=1}; card=${card/-GPACE=0/-GPACE=1}; fi
    if [ "$1" = disp ]; then
        git show "$REF:rtl/ds/nds_disp.sv" > "$B/old_disp.sv"; python3 sim/ds/rdz_eq/mkdisp.py rtl/ds/nds_disp.sv "$B/old_disp.sv" > "$d/tb.sv"
        flock "$LOCK" nice -n 10 "$V" $FL $x --top-module tb_rdz_disp -Mdir "$d" "$d/tb.sv" > "$d/v.log" 2>&1
    elif [ "$1" = all ]; then
        python3 sim/ds/rdz_eq/mkall.py "$B/tb1.sv" rtl/ds/nds_top.sv "$B/old_top.sv" > "$d/tb.sv"
        flock "$LOCK" nice -n 10 "$V" $FL $x --top-module tb_rdz_all $card -Mdir "$d" rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv \
            rtl/ds/nds_fabric.sv "$B/nds_fabric_ref.sv" $(for f in $files; do echo "$B/old/${f##*/}.sv rtl/$f.sv"; done) "$d/tb.sv" > "$d/v.log" 2>&1
    elif [ "$1" = fab ]; then
        flock "$LOCK" nice -n 10 "$V" $FL $x --top-module tb_rdz_fab $card \
            -Mdir "$d" rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv rtl/ds/nds_io.sv rtl/ds/nds_fabric.sv "$B/nds_fabric_ref.sv" "$B/tb_fab.sv" > "$d/v.log" 2>&1
    else
        python3 sim/ds/rdz_eq/mkio.py sim/sys/ioram/tb_ioram.sv rtl/ds/nds_top.sv "$B/old_top.sv" > "$d/tb.sv"
        flock "$LOCK" nice -n 10 "$V" $FL $x --top-module tb_rdz_io -Mdir "$d" rtl/ds/nds_ram.sv rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv \
            $(for f in $files; do echo "$B/old/${f##*/}.sv rtl/$f.sv"; done) "$d/tb.sv" > "$d/v.log" 2>&1
    fi || { grep -E '%Error|error:' "$d/v.log" | head -20; return 2; }
}
one() { nice -n 10 "$B/$2/Vtb_rdz_$1" +cycles=$3 +seed=$4 2>&1 | grep -vE '^- |^SLEEP|^$' | cut -c1-420 || true; }        # KIND DIR CYCLES SEED
fail=0
for k in fab io disp all; do
    [[ " $ONLY " == *" $k "* ]] || continue
    build $k $k
    for s in 1 2 3; do
        out=$(one $k $k "$CYC" $s); echo "== $k seed $s"; echo "$out" | tail -9
        case "$out" in *rror:*|*DIFF*|*FAIL*) echo "FAIL $k seed $s"; fail=1 ;; *PASS*|*EQUIVALENT*) echo "same" ;; *) echo "FAIL $k seed $s: no verdict"; fail=1 ;; esac
    done
done
if [[ " $ONLY " == *" mut "* ]]; then
    # (SND_RDZ_MUT is in nds_top's text, which mkio.py cuts out)
    for m in fab:FAB_RDZ_MUT fab:TB_RDZ_BAD io:IO_RDZ_GX_MUT io:SYS_RDZ_MUT io:SND_RDZ_MUT io:SPI_RDZ_MUT disp:DISP_RDZ_MUT all:FAB_RDZ_MUT all:IO_RDZ_GX_MUT all:SYS_RDZ_MUT all:SND_RDZ_MUT all:SND_RST_MUT all:SPI_RDZ_MUT; do
        k=${m%%:*}; build $k "$k-${m#*:}" "${m#*:}"; out=$(one $k "$k-${m#*:}" 1000000 1)
        case "$out" in *rror:*|*DIFF*|*FAIL*) echo "planted ${m#*:} ($k): noticed: $(echo "$out" | grep -m1 -E 'rror:|DIFF|FAIL' | cut -c1-200)" ;; *) echo "planted ${m#*:} ($k): NOT noticed"; case "$m" in *:SPI_RDZ_MUT) echo "   (as expected: harmless)" ;; *) fail=1 ;; esac ;; esac
    done
fi
[ $fail = 0 ] && echo "ALL AS EXPECTED" || { echo "FAILED"; exit 1; }
