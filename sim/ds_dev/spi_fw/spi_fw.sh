#!/usr/bin/env bash
# the firmware settings' flash writes (nds_spi FWR) with nds_sr_port against a model, and planted bugs: spi_fw.sh [seeds]
set -uo pipefail
cd "$(dirname "$0")/../../.."
PATH=${TOOLS:-build/tools/oss-cad-suite/bin}:$PATH
out=build/spi_fw; mkdir -p "$out"; bad=0
run() { # name seed half define
    tools/verilator-locked --binary --timing -j 4 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-lint -GSEED="$2" -GHALF="$3" ${4:+"+define+$4"} \
        --top-module tb_spi_fw --Mdir "$out/obj" rtl/ds/nds_spi.sv rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv rtl/pocket/nds_x2b.sv \
        sim/ds_dev/spi_fw/tb_spi_fw.sv > "$out/build.log" 2>&1 || { tail -20 "$out/build.log"; exit 1; }
    timeout 100 "$out/obj/Vtb_spi_fw" | grep -E '^(PASS|FAIL)' > "$out/$1.log"; rm -rf "$out/obj"
}
for h in 0 1; do for s in $(seq 1 "${1:-3}"); do run "ref$h$s" "$s" "$h" ""; tail -1 "$out/ref$h$s.log" | sed "s/^/HALF $h seed $s /"; grep -q '^PASS' "$out/ref$h$s.log" || bad=1; done; done
for m in SPI_WREN_MUT:0 SPI_FWALL_MUT:0 SPI_NOBOOT_MUT:0 SPI_FWHALF_MUT:1 SPI_PAGE_MUT:0 SPI_WEL_MUT:0 SR_WACK_MUT:0; do
    run "${m%:*}" 1 "${m#*:}" "${m%:*}"
    if grep -q '^FAIL' "$out/${m%:*}.log"; then echo "caught ${m%:*} ($(head -1 "$out/${m%:*}.log"))"; else echo "MISSED ${m%:*}"; bad=1; fi
done
exit $bad
