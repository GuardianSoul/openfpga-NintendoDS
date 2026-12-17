#!/usr/bin/env python3
"""Touch calibration model (ds-rules R119): boot7's tscal inverts the loaded firmware's calibration
points into nds_spi's k (unsigned 8.8) and o (signed), raw = clamp(((t * k) >> 8) + o, 0, 4095).
For each calibration, each cursor pixel t is converted back the way games do, and the pixel must
come back as t:
  sdk    floor((raw - x0) / kpx), x0 the origin from the two points' midpoint (TP_CalcCalibrateParam
         style), in 8.8 fixed point with a 2-bit origin;
  libnds (raw * xscale - xoffset + xscale / 2) >> 19, xscale = (dscr << 19) / dadc,
         xoffset = ((adc1 + adc2) * xscale - ((scr1 + scr2) << 19)) / 2;
  exact  floor((raw - x0) / kpx) in rationals.
Each also reports its margin: how far raw sits from the nearest bin edge, in pixels (0.5 = centre).
tscal's bias (added to o) is the parameter: 0 puts raw at adc1's own pixel position, k >> 9 half a
pixel above. Usage: touch_cal_model.py [--bias 0|half] (default: both, and exit 1 unless 'half'
maps every pixel of every calibration back to itself)."""
import sys
from fractions import Fraction as F

def c_div(a, b):            # C integer division (toward zero)
    q = abs(a) // abs(b)
    return q if (a >= 0) == (b >= 0) else -q

def tscal(adc1, adc2, scr1, scr2, bias):
    """boot7 tscal, integer for integer (ARM asr for the >> 8)."""
    ds = scr2 - scr1
    if ds == 0:
        return 0x100, 0
    da = adc2 - adc1
    k = (abs(da) << 8) // abs(ds)
    if (ds < 0) != (da < 0):
        k = -k
    o = adc1 - ((scr1 * k) >> 8)
    if bias == 'half':
        o += k >> 9
    return k & 0xFFFF, o

def rtl_raw(t, k, o):
    o16 = o & 0xFFFF
    os = o16 - 0x10000 if o16 & 0x8000 else o16
    s = ((t * k) >> 8) + os
    return 0 if s < 0 else 4095 if s > 4095 else s

def sdk(raw, a1, a2, s1, s2, lim):
    kd = ((a2 - a1) << 8) // (s2 - s1)                          # raw per pixel, 8.8
    x0 = (((a1 + a2) << 2) - ((kd * (s1 + s2)) >> 6)) >> 1      # origin, 2 fraction bits
    inv = (1 << 24) // kd                                       # pixels per raw, 16.16 after the >> 8
    p = (((raw << 2) - x0) * inv) >> (2 + 16)
    return max(0, min(lim, p))

def libnds(raw, a1, a2, s1, s2, lim):
    xs = c_div((s2 - s1) << 19, a2 - a1)
    xo = c_div((a1 + a2) * xs - ((s1 + s2) << 19), 2)
    p = (raw * xs - xo + c_div(xs, 2)) >> 19
    return max(0, min(lim, p))

def exact(raw, a1, a2, s1, s2, lim):
    kpx = F(a2 - a1, s2 - s1)
    x0 = F(a1 + a2, 2) - kpx * F(s1 + s2, 2)
    v = (raw - x0) / kpx
    return max(0, min(lim, v.numerator // v.denominator)), v

# (name, (adc x1, adc y1, scr x1, scr y1, adc x2, adc y2, scr x2, scr y2))
CALS = [
    ('core today (16t+8)', (520, 392, 32, 24, 3592, 2696, 224, 168)),
    ('ideal 0..4080',      (0, 0, 0, 0, 4080, 3056, 255, 191)),
    ('real-like',          (0x2C9, 0x36A, 32, 24, 0xE47, 0xC5F, 224, 168)),
    ('real-like 2',        (0x1EE, 0x2F2, 32, 24, 0xD82, 0xB98, 224, 168)),
    ('skewed narrow x',    (900, 300, 32, 24, 3100, 3700, 224, 168)),
    ('skewed wide',        (40, 150, 32, 24, 4000, 3950, 224, 168)),
    ('skewed odd points',  (777, 1234, 17, 41, 3333, 2999, 201, 133)),
]

def run(bias, verbose=True):
    worst = 0
    for name, (ax1, ay1, sx1, sy1, ax2, ay2, sx2, sy2) in CALS:
        for axis, a1, a2, s1, s2, lim in (('x', ax1, ax2, sx1, sx2, 255), ('y', ay1, ay2, sy1, sy2, 191)):
            k, o = tscal(a1, a2, s1, s2, bias)
            bad = {'sdk': 0, 'libnds': 0, 'exact': 0}
            margin = F(1, 2)
            for t in range(lim + 1):
                raw = rtl_raw(t, k, o)
                if raw in (0, 4095):
                    continue                    # clamped: the pen is past the panel's range
                bad['sdk'] += sdk(raw, a1, a2, s1, s2, lim) != t
                bad['libnds'] += libnds(raw, a1, a2, s1, s2, lim) != t
                p, v = exact(raw, a1, a2, s1, s2, lim)
                bad['exact'] += p != t
                frac = v - (v.numerator // v.denominator)
                margin = min(margin, frac, 1 - frac)
            n = sum(bad.values())
            worst += n
            if verbose:
                print(f'{bias:4} {name:20} {axis} k {k:#06x} o {o:5}  wrong sdk {bad["sdk"]:3} libnds {bad["libnds"]:3} '
                      f'exact {bad["exact"]:3}  margin {float(margin):.2f} px')
    return worst

if __name__ == '__main__':
    biases = [sys.argv[2]] if len(sys.argv) > 2 and sys.argv[1] == '--bias' else ['0', 'half']
    res = {b: run(b) for b in biases}
    print('wrong pixels:', res)
    sys.exit(0 if res.get('half', 0) == 0 else 1)
