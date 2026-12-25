#!/bin/bash
# The WiFi RAM's data ports of nds_top WIFI 3 (WIFI_PORT): sw/tests/wifiram in tb_ds, then the ROM without the ports
# and with planted bugs, which must each fail. One Verilator build at a time.
#   sim/ds_dev/wifi_ports/wifi_ports.sh        (make bootrom build/ds-tests/wifiram.nds first where clang is)
cd "$(dirname "$0")/../../.."; root=$PWD; o=$root/build/wifi_ports; mkdir -p "$o"; bad=0
R=${BOOT_ROMDIR:-$HOME/Git/NDS_Pocket/roms}
one() {  # NAME want(pass|fail) nds_top-parameter [from to]
    local t=$o/t; rm -rf "$t"; mkdir -p "$t"; cp -r Makefile rtl sim sw tools "$t"; mkdir -p "$t/build"; cp -r build/ds-tests build/boot "$t/build/"
    if [ -n "$4" ]; then python3 - "$t/rtl/ds/nds_top.sv" "$4" "$5" <<'P' || { echo "$1: the planted bug does not apply"; bad=1; return; }
import sys
p, a, b = sys.argv[1:]; s = open(p).read()
if s.count(a) != 1: sys.exit(1)
open(p, 'w').write(s.replace(a, b))
P
    fi
    make -C "$t" build/ds/obj/Vnds_top "DS_G=-GWIFI=3 $3" > "$o/build.log" 2>&1 || { echo "$1: build failed"; tail -3 "$o/build.log"; bad=1; return; }
    (cd "$t" && build/ds/obj/Vnds_top --rom build/ds-tests/wifiram.nds --bios9 $R/bios9.bin --bios7 $R/bios7.bin --firmware $R/firmware.bin \
        --wifi-dirty --frames 60 --result --quiet) > "$o/${1// /_}.log" 2>&1
    local rc=$? r=fail; [ $rc = 0 ] && r=pass
    grep -q 'done 1' "$o/${1// /_}.log" || r="no verdict"       # (the program must have run to its end)
    echo "$1: $r (wanted $2)$(grep -iE 'mask|result' "$o/${1// /_}.log" | head -1 | cut -c1-120 | sed 's/^/  /')"; [ "$r" = "$2" ] || bad=1
}
one "ports" pass
one "without the ports" fail "-GWIFI_PORT=0"
one "bug the address stands still" fail "" "wl_pa <= wl_pa + 12'd1;" "wl_pa <= wl_pa;"
one "bug writes always in the low half" fail "" "wl_prt ? {{2{wl_hi}}, {2{!wl_hi}}}" "wl_prt ? 4'b0011"
one "bug reads always from the low half" fail "" "wl_hi ? vs_rdata[31:16] : vs_rdata[15:0]" "vs_rdata[15:0]"
one "bug the read address is not taken" fail "" "(io_addr[11:2] == 10'h016 || io_addr[11:2] == 10'h01A)" "(io_addr[11:2] == 10'h01A)"
one "bug the port writes the registers" fail "" "!wl_ram && !wl_prt, wl_prt" "!wl_ram, wl_prt"
rm -rf "$o/t"; [ $bad = 0 ] && echo "wifi_ports: all as wanted" || echo "wifi_ports: NOT as wanted"; exit $bad
