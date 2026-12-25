#!/usr/bin/env bash
# nds_cart_scpu equivalence: the working tree's cache and firmware against REF's, seeds 1..N.
#   scpu_eq.sh [REF] [seeds] [reads] [SLOTS]
# MUTATE_FILE=<rtl or firmware .c in the tree> MUTATE_EXPR='<sed expr>' mutates a copy for the new side.
# PACE=N (streams check): slow clients (sim/pocket/scpu_eq/scpu_eq.cpp --pace) with long files (--files 400),
# race mode only. Every seed's words must be right, and over the seeds with interleaved 512-byte streams and a
# read-ahead table (ndt 1, 2-3 streams x512) the new side's misses must total at most 90% of REF's.
# DSROM=1 (with PACE): no .ndt but a DS header and FAT in the ROM (scpu_eq.cpp --dsrom): the new side's
# read-ahead fields must equal the plugin's rule, and the misses criterion counts every x512 2-3 stream seed.
# PART=1: the partly landed blocks (nds_cart_scpu PART; run it with --part 1).
# QA=1: nds_cart_scpu QA on the new side (the client's address used directly).
# OPTS=N: what the firmware may use (nds_cart_scpu OPTS; 3 with LINK_FIX 8 and SS_FHOLD).
# BUILD_ONLY=1 stops after the build; the binary's own options (--link, --replay, --noref) are in scpu_eq.cpp.
# CTL=N: a controls frame every N clocks on the new side (tb_scpu_eq.sv; nds_controls FW = 1, docs/space-ctl.md).
set -euo pipefail
cd "$(dirname "$0")/../../.."
export TOOLS=${TOOLS:-build/tools/oss-cad-suite/bin}
ref=${1:-HEAD}; seeds=${2:-8}; reads=${3:-2000}; slots=${4:-24}
out=${OUT:-build/scpu_eq}; rm -rf "$out"; mkdir -p "$out"
git show "$ref:rtl/pocket/nds_cart_scpu.sv" | sed 's/^module nds_cart_scpu\b/module nds_cart_scpu_ref/' > "$out/ref.sv"
git show "$ref:sw/scpu/cache.bin" > "$out/ref.bin"
cp rtl/pocket/nds_cart_scpu.sv "$out/new.sv"; cp sw/scpu/cache.bin "$out/new.bin"
if [ -n "${MUTATE_FILE:-}" ]; then
    case "$MUTATE_FILE" in
    *.sv) sed -i -e "$MUTATE_EXPR" "$out/new.sv"; cmp -s rtl/pocket/nds_cart_scpu.sv "$out/new.sv" && { echo "mutation did not change it"; exit 2; } ;;
    *.c)  cp sw/scpu/cache.c "$out/cache.c"; sed -i -e "$MUTATE_EXPR" "$out/cache.c"; cmp -s sw/scpu/cache.c "$out/cache.c" && { echo "mutation did not change it"; exit 2; }
          clang --target=riscv32 -march=rv32i -mabi=ilp32 -O2 -ffreestanding -nostdlib -fno-builtin -Isw/scpu -fuse-ld=lld -Wl,--relax-gp -Wl,-T,sw/scpu/link.ld sw/scpu/start.s "$out/cache.c" -o "$out/cache.elf"
          llvm-objcopy -O binary "$out/cache.elf" "$out/new.bin" ;;
    esac
fi
tools/verilator-locked --cc --exe --build -j "${JOBS:-6}" -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-PINMISSING -GSLOTS="$slots" -GCTL="${CTL:-0}" -GPART="${PART:-0}" -GQA="${QA:-0}" -GOPTS="${OPTS:-0}" ${VDEFS:-} -CFLAGS "-O3 -march=native" \
    --top-module tb_scpu_eq --Mdir "$out/obj" "$out/new.sv" "$out/ref.sv" rtl/serv/*.v sim/pocket/scpu_eq/tb_scpu_eq.sv \
    "$PWD/sim/pocket/scpu_eq/scpu_eq.cpp" > "$out/build.log" 2>&1 || { grep -E "%Error" "$out/build.log" | head; exit 1; }
grep -qF ".dr_v(d_valid && c_ready[2] && d_addr[23:22] != 2'd0), .dr_a(d_addr[9:0])" rtl/pocket/core_top_ds.sv || { echo "core_top_ds's dr_v is not the bench's"; exit 1; }
[ -z "${BUILD_ONLY:-}" ] || exit 0
pass=0
if [ -n "${PACE:-}" ]; then
    mn=0; mr=0
    for s in $(seq 1 "$seeds"); do
        l=$("$out/obj/Vtb_scpu_eq" --seed "$s" --ref "$out/ref.bin" --new "$out/new.bin" --reads "$reads" --strict 0 --pace "$PACE" --files 400 ${DSROM:+--dsrom 1} | grep -vE '^  (new|ref) ready' | tail -1 || true)
        echo "$l" | tee -a "$out/runs.log" | cut -c1-200
        ok=1; echo "$l" | grep -q '^PASS' || ok=0
        if echo "$l" | grep -qE "ndt $([ -n "${DSROM:-}" ] && echo 0 || echo 1), streams [23] x512"; then
            m=$(echo "$l" | sed -E 's/.*misses ([0-9]+)\/([0-9]+).*/\1 \2/')
            mn=$((mn + ${m% *})); mr=$((mr + ${m#* }))
        fi
        pass=$((pass + ok))
    done
    echo "scpu_eq streams: $pass/$seeds seeds right; misses on interleaved streams $mn against REF's $mr"
    [ "$pass" = "$seeds" ] && [ "$mr" -gt 0 ] && [ $((mn * 10)) -le $((mr * 9)) ]; exit
fi
for s in $(seq 1 "$seeds"); do
    ok=1
    for strict in 1 0; do
        "$out/obj/Vtb_scpu_eq" --seed "$s" --ref "$out/ref.bin" --new "$out/new.bin" --reads "$reads" --strict $strict | tail -2 | tee -a "$out/runs.log" | cut -c1-170
        tail -1 "$out/runs.log" | grep -q '^PASS' || ok=0
    done
    pass=$((pass + ok))
done
echo "scpu_eq: $pass/$seeds seeds pass"
[ "$pass" = "$seeds" ]
