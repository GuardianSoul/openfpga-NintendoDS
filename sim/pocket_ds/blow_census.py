#!/usr/bin/env python3
"""Puts the core's Blow (rtl/ds/nds_spi.sv, g_blow: the same LFSR, side and alternation) into the census melonDS's microphone, to see a game
react to it: BLOW_FROM / BLOW_TO (frames) say when it blows, else silence. docs/results/mic-blow-20261228

    MELONDS_SRC=<checkout> tools/melonds-census/build.sh; sim/pocket_ds/blow_census.py; cmake --build build/census-melonds/build -j8"""
from pathlib import Path
p = Path(__file__).resolve().parents[2] / 'build/census-melonds/melonDS/src/SPI.cpp'; s = p.read_text()
a = 'u16 sample = (u16)NDS.Mic.ReadSample();'; assert s.count(a) == 1
s = s.replace(a, '''u16 sample = (u16)BlowSample(NDS);''')
i = s.index('namespace melonDS'); i = s.index('{', i) + 1
s = s[:i] + '''
static s16 BlowSample(melonDS::NDS& NDS)
{
    static u64 at = 0; static u32 n = 0, side = 0, alt = 0, reads = 0;
    static const int from = getenv("BLOW_FROM") ? atoi(getenv("BLOW_FROM")) : 1 << 30, to = getenv("BLOW_TO") ? atoi(getenv("BLOW_TO")) : 1 << 30;
    static const bool sil = getenv("BLOW_COUNT");
    if (sil && !(++reads % 2000)) fprintf(stderr, "mic: %u reads by frame %u\\n", reads, NDS.NumFrames);
    u64 now = NDS.ARM7Timestamp * 2;                                    // the core's clocks
    if (now - at > 1000000 || now < at) at = now - 1000000;
    for (; at < now; at++)
    {
        if (at % 4260 == 0 && !(n & 15)) side ^= 1;
        n = (n << 1 | !((n >> 16 ^ n >> 13) & 1)) & 0x1FFFF;
    }
    alt ^= 1;
    int f = NDS.NumFrames;
    if (f < from || f > to) return 0;
    return (s16)(((side ? 0xF00 : 0) | (n & 0xE0) | alt << 4 | (n & 15)) << 4 ^ 0x8000);
}
''' + s[i:]
p.write_text(s)
