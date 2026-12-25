#!/bin/sh
# Builds fwtrace (fwtrace.cpp) against the census build's melonDS core (tools/melonds-census/build.sh first).
set -e
root=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
cb=${CENSUS_BUILD:-/home/user/Git/NDS_Pocket/build/census-melonds}
out=${1:-$root/build/fwtrace}
mkdir -p "$out"
c++ -O2 -std=c++17 -fwrapv -I"$cb/melonDS/src" -I"$cb/build/melonDS/src" \
    "$root/tools/melonds-census/fwtrace.cpp" "$root/tools/melonds-census/platform.cpp" \
    "$cb/build/melonDS/src/libcore.a" "$cb/build/melonDS/src/teakra/src/libteakra.a" -lrt -o "$out/fwtrace"
echo "$out/fwtrace"
