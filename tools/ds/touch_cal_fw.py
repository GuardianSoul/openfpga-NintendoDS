#!/usr/bin/env python3
"""Synthetic firmware for the touch calibration test (ds-rules R119).
  touch_cal_fw.py make IN.bin OUT.bin [CAL]   both user settings copies get calibration CAL (a name
                                               from touch_cal_model.CALS, default 'skewed odd points'),
                                               their CRC16 recomputed
  touch_cal_fw.py check FW.bin LOG            the sim's TSCAL line (tb_ds_pocket +tscal=F) must hold
                                               boot7 tscal's k/o for FW's chosen copy, and the RAM copy
                                               FW's own points (no synthetic overwrite)
The firmware stays local (it holds the owner's user settings); only this script is committed."""
import re, struct, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
import touch_cal_model as m

def crc16(data, crc=0xFFFF):        # the BIOS's CRC16 (reflected 0xA001), as boot7 ucrc
    for b in data:
        crc ^= b
        for _ in range(8):
            crc = (crc >> 1) ^ 0xA001 if crc & 1 else crc >> 1
    return crc

def copies(fw):
    base = struct.unpack_from('<H', fw, 0x20)[0] * 8
    return [base, base + 0x100]

def chosen(fw):
    """boot7's choice: valid = CRC over 0x70 bytes; both valid: the higher counter (0x70), copy 0 on a tie."""
    c0, c1 = copies(fw)
    ok = [crc16(fw[c:c + 0x70]) == struct.unpack_from('<H', fw, c + 0x72)[0] for c in (c0, c1)]
    if ok[0] and ok[1]:
        return c1 if struct.unpack_from('<H', fw, c0 + 0x70)[0] < struct.unpack_from('<H', fw, c1 + 0x70)[0] else c0
    return c1 if ok[1] and not ok[0] else c0

def points(fw, c):
    ax1, ay1, sx1, sy1, ax2, ay2, sx2, sy2 = struct.unpack_from('<HHBBHHBB', fw, c + 0x58)
    return ax1, ay1, sx1, sy1, ax2, ay2, sx2, sy2

def make(src, dst, name):
    fw = bytearray(Path(src).read_bytes())
    cal = dict(m.CALS)[name]
    for c in copies(fw):
        assert crc16(fw[c:c + 0x70]) == struct.unpack_from('<H', fw, c + 0x72)[0], 'input copy CRC bad'
        struct.pack_into('<HHBBHHBB', fw, c + 0x58, *cal)
        struct.pack_into('<H', fw, c + 0x72, crc16(fw[c:c + 0x70]))
    Path(dst).write_bytes(fw)
    print(f'{dst}: calibration {name} {cal}')

def check(fwp, logp):
    fw = Path(fwp).read_bytes()
    ax1, ay1, sx1, sy1, ax2, ay2, sx2, sy2 = cal = points(fw, chosen(fw))
    kx, ox = m.tscal(ax1, ax2, sx1, sx2, 'half')
    ky, oy = m.tscal(ay1, ay2, sy1, sy2, 'half')
    want = (kx, ky, ox & 0xFFFF, oy & 0xFFFF)
    line = [l for l in Path(logp).read_text(errors='replace').splitlines() if l.startswith('TSCAL ')]
    if not line:
        print('FAIL: no TSCAL line'); return 1
    v = re.match(r'TSCAL k (\w+) (\w+) o (\w+) (\w+) ram (\w+) (\w+) (\w+)', line[-1]).groups()
    got = tuple(int(x, 16) for x in v[:4])
    ram = struct.pack('<III', *(int(x, 16) for x in v[4:]))
    ram_cal = struct.unpack('<HHBBHHBB', ram)
    ok = got == want and ram_cal == cal
    print(f'firmware points {cal}\n want k {want[0]:#06x} {want[1]:#06x} o {want[2]:#06x} {want[3]:#06x}'
          f'\n got  k {got[0]:#06x} {got[1]:#06x} o {got[2]:#06x} {got[3]:#06x}\n RAM copy {ram_cal}'
          f'\nTSCAL {"PASS" if ok else "FAIL"}')
    return 0 if ok else 1

if __name__ == '__main__':
    if sys.argv[1] == 'make':
        make(sys.argv[2], sys.argv[3], sys.argv[4] if len(sys.argv) > 4 else 'skewed odd points')
    else:
        sys.exit(check(sys.argv[2], sys.argv[3]))
