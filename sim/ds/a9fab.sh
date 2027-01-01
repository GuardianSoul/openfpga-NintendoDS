#!/bin/bash
# sim/ds/a9fab.sh build NAME RDP A9_WG SET [MUTANT] | run REF NAME [SEEDS] [plusargs] : arm9_mem's stores into the real nds_fabric.
# The ARM9 (arm_cpu, the card's settings, ARM9_RDP = RDP) runs random programs (GEN=wbb: gen_wbb.py, runs of stores; or ldwb,
# with UNC=...) out of main RAM through nds_fabric and nds_vram, with DMA, ARM7 and (SN=40) sound traffic beside them
# (dma_engine/tb.sv CPU9). Checked: the exit code (a hash of every register and of all that was written) against REF's, every ARM7
# read, every DMA unit, and main RAM at the end against the writes in the order the fabric took them. SET: card (0.6.0) | ship
# (the DMA set, claude/next-mem; there also PACE, PMM: DMA_PACE, DMA_PMM, CXD, CXI, CDW: A9_XD, A9_XI, the D cache's ways). MRS=n: main RAM n clocks slower (behind the 3D store); MRD: its first word (12; PSRAM_STREAM 3: 10). +nodma, +quiet (no ARM7), +dbg9=N
set -uo pipefail
cd "$(dirname "$0")/../.."; O=$PWD/build/a9fab; V=$PWD/tools/verilator-locked; mkdir -p "$O"
if [ "$1" = build ]; then
  t=$2; rdp=$3; wg=$4; m=${6:-}; rm -rf "${O:?}/$t"; mkdir -p "$O/$t"
  C=(-GGLC=207 -GSQT=1 -GTMQ=${TMQ:-2} -GCPUTM=${CPUTM:-8257535} -GRAW=1 -GB16=1 -GSSQ=1 -GPDR=1 -GGXP=2)
  [ "$5" = ship ] && C+=(-GUALL=1 -GWG=1 -GPACE=${PACE:-1} -GPMM=${PMM:-0} -GCXD=${CXD:-1} -GCXI=${CXI:-1} -GCDW=${CDW:-2} -GPAIR=1 -GIOF=5 -GPFR=1 -GPCR=24 -GBLK=${BLKS:-3} -GVRP=${VRP:-1} -GA7CL=${A7CL:-0} -GRUP=${RUP:-0} -GMATH=${MATH:-0} -GDA7=${DA7:-0})
  C+=(${LOAD:+-GLOAD=$LOAD})        # LOAD: the display's traffic beside it (dma_engine/tb.sv)
  a=(); for f in arm_pkg arm_regfile arm_mul arm_thumb arm_core arm7_ds arm9_ram arm9_mem arm9_core arm_cpu; do a+=(rtl/arm/$f.sv); done
  nice -n 10 "$V" --binary --timing --assert -j ${J:-6} -O3 -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-MULTIDRIVEN --top-module tb_dma_engine -GCPU9=$rdp -GA9WG=$wg \
    -GRFIX=3 -GSN=${SN:-0} -GMRS=${MRS:-0} -GMRD=${MRD:-12} "${C[@]}" ${m:+"+define+$m"} -Mdir "$O/$t" rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv rtl/sys/sys_ram.sv \
    rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv "${a[@]}" rtl/sys/sys_dma.sv rtl/sys/sys_math.sv rtl/ds/nds_fabric.sv rtl/ds/nds_vram.sv rtl/ds/nds_vslot.sv sim/ds/dma_engine/tb.sv > "$O/$t/build.log" 2>&1 || { grep -m5 -A3 "%Error" "$O/$t/build.log"; exit 2; }
  rm -f "$O/$t"/*.cpp "$O/$t"/*.o "$O/$t"/*.a "$O/$t"/*.h "$O/$t"/*.d "$O/$t"/*.gch; echo "built $t"; exit 0
fi
ref=$2; dut=$3; n=${4:-20}; shift $(( $# > 4 ? 4 : $# )); g=${GEN:-wbb}; B=$O/p_$g${UNC:+_$UNC}; mkdir -p "$B"; bad=0; c0=0; c1=0; bb=0; b4=0; b8=0
r() { nice -n 10 timeout 300 "$@" 2>&1; }
for s in $(seq 1 "$n"); do
  h=$B/$s.hex
  if [ ! -s "$h" ] || [ sim/arm/tools/gen_$g.py -nt "$h" ]; then
    python3 sim/arm/tools/gen_$g.py $s > $B/$s.s && clang --target=armv5te-none-eabi -c -Wa,-I,sim/arm/tests $B/$s.s -o $B/$s.o && ld.lld --image-base=0 -Ttext=0x02000000 --entry=_start $B/$s.o -o $B/$s.elf &&
      llvm-objcopy -O binary $B/$s.elf $B/$s.bin && python3 sim/arm/tools/mkhex.py $h $B/$s.bin@0x02000000 || { echo "seed $s: no program"; exit 1; }
  fi
  a=$(r "$O/$ref/Vtb_dma_engine" +img9=$h "$@"); b=$(r "$O/$dut/Vtb_dma_engine" +img9=$h "$@")
  v() { grep -o " $1=[0-9a-f]*" <<< "$2" | cut -d= -f2; }
  x=$(v result "$a"); y=$(v result "$b"); e=$(grep -cE "Error|ERROR|Fatal|MISMATCH|TIMEOUT" <<< "$b"); ea=$(grep -cE "Error|ERROR|Fatal|MISMATCH|TIMEOUT" <<< "$a")
  p=$(v clocks "$a"); q=$(v clocks "$b"); c0=$((c0 + ${p:-0})); c1=$((c1 + ${q:-0})); q=$(v back_to_back "$b"); bb=$((bb + ${q:-0})); q=$(v blocks4 "$b"); b4=$((b4 + ${q:-0})); q=$(v blocks8 "$b"); b8=$((b8 + ${q:-0}))
  if [ -z "$x" ] || [ "$x" != "$y" ] || [ $((e + ea)) != 0 ]; then bad=$((bad + 1)); [ $bad -le 3 ] && { echo "seed $s: $x ($ea errors), $y ($e errors)"; grep -m3 -E "Error|ERROR|Fatal|MISMATCH" <<< "$b$a"; }; fi
done
echo "$g $ref -> $dut $*: $((n - bad)) of $n equal, clocks $c0 -> $c1; $bb stores with no clock before them, $b8 / $b4 blocks of 8 / 4"; [ $bad = 0 ]
