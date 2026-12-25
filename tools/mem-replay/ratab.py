#!/usr/bin/env python3
"""ratab.py ROM OUT.hex: the ROM cache's table as the plugin gives it (a word a block, [31:29] the read-ahead), for tb_ds_pocket +ratab."""
import sys
from cart_policy import load
n, (ra, _), _ = load(sys.argv[1], '/dev/null')
open(sys.argv[2], 'w').write(''.join('%08x\n' % (r << 29) for r in ra))
print(n, 'blocks,', sum(r > 0 for r in ra), 'with read-ahead')
