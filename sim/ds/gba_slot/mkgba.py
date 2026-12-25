#!/usr/bin/env python3
"""A synthetic .gba for sw/tests/gbaslot (tb_ds_pocket --gba): 64 KiB, a header with the title "GBASLOTTEST", the
code "TEST", 0x96 at 0xB2 and a valid complement at 0xBD; from byte 0x100 each word is its offset ^ 0xA5000000.
    mkgba.py OUT"""
import sys
d = bytearray(0x10000)
d[0xA0:0xAC] = b'GBASLOTTEST\0'
d[0xAC:0xB0] = b'TEST'
d[0xB0:0xB2] = b'01'
d[0xB2] = 0x96
d[0xBD] = (-(sum(d[0xA0:0xBD]) + 0x19)) & 0xFF
for o in range(0x100, len(d), 4):
    d[o:o + 4] = (o ^ 0xA5000000).to_bytes(4, 'little')
open(sys.argv[1], 'wb').write(d)
