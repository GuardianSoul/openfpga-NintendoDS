#!/usr/bin/env python3
"""Core Settings of the DS core: the single source for the menu and the RTL.

    settings.py --svh rtl/pocket/nds_settings.svh     write the RTL header
    settings.py --check rtl/pocket/nds_settings.svh   exit 1 if it is stale

tools/ds/package.py builds interact.json from SETTINGS; core_top_ds.sv
decodes the bridge writes with the generated header, so the menu and the
core cannot drift (openfpga-PlayStation's pattern: docs/pocket-stick-settings.md).

Each row: (name, APF variable id, bridge address, packet bit, width,
default value, [(value, option label), ...]). APF's defaultval is the
default option's VALUE, not its position: with Off listed first (position
0, value 1) and defaultval 1, the Pocket defaulted to Off (the maintainer,
2026-11-27), so interact_variables emits the default value for every list.
A row whose id is in CHECKS is an APF checkbox ('check': value 1 on, 0 off)
instead of a list. Labels are Title Case
and at most MAX_LABEL characters: the Pocket's menu cut "L: Layout | R:
Touch Mode" after 19 (#217), in a proportional font.
"""
import argparse
import sys

# Touch Button (id 2) and Screen Layout (id 4) were removed (#217): A
# is the pen and SELECT+R the layout. Ids and addresses are not reused.
# SELECT Combos (id 7 at 0x50000000, 2026-10-28; id 1 was "SELECT + L/R"
# with L/R swap options) became two switches the same day (after
# #746): SELECT + L/R (previous/next layout) and SELECT + A/B/X/Y (touch
# mode), each On or Off; Off, those buttons reach the game with SELECT.
# Rotation (id 8) is "Screen Rotation"; menu order : the two SELECT
# switches, Screen Rotation, Cursor Speed. the maintainer, 2026-11-06: the touch settings
# together after SELECT + A/B/X/Y (touch mode): Touch: Cursor Speed, Touch:
# A/B/X/Y Button, then Screen Rotation. The RTL names stay (TAGS). 0.5.1 :
# Screen Rotation first, and the gesture option Button is "None" (the button
# reaches the game).
GESTURES = [(0, 'None'), (1, 'Touch'), (2, 'Circle'), (3, 'Big Circle'), (4, 'Swipe Up'),
            (5, 'Swipe Left'), (6, 'Swipe Down'), (7, 'Swipe Right')]
SETTINGS = [
    # Rotation (2026-10-28, docs/screen-orientation.md): the stacked layout through the APF scaler's
    # rotated modes 2 (Left) and 3 (Right) for book-style games
    ('Screen Rotation', 8, 0x5000_0010, 4, 2, 0, [
        (0, 'Off'), (1, 'Left'), (2, 'Right')]),
    # Fill Single Screen (2026-11-14 as "Aspect Ratio: Original / Fill Screen"; a checkbox since 2026-12-01, as
    # openfpga-PlayStation's "Fill Screen" of 2026-11-29; same id, address and bit, so saved choices carry over): single-screen
    # layouts only (top only, bottom only) go through video.json mode 6 at the Pocket's 10:9, 16:9 docked. Stacked
    # keeps its shape (two screens can't fill the Pocket); rotated single screens too (APF has 8 scaler modes: their
    # two Fill twins don't fit)
    ('Fill Single Screen', 15, 0x5000_002C, 0, 1, 0, [
        (0, 'Off'), (1, 'On')]),
    # the maintainer 2026-11-27: "Screen Toggle" and "Cursor Toggle", named for what they toggle, options Off or the combo (ids, values and
    # defaults unchanged, so saved choices carry over; 0 = the combo on). Screen Toggle 2 bits since 2026-11-27
    # (nds_controls toggle): L3, a docked controller's left stick button, cycles the layouts forward (R3 stays the
    # pen); Off and SELECT + L/R keep their values
    # Off is listed first (2026-12-01) and the combo stays the default: defaultval is the default's value (0),
    # which the Pocket reads as a value (Off first with defaultval 1, its position then, defaulted to Off: the maintainer
    # 2026-11-27; main 94c836cb6 had moved the combo first as a workaround)
    ('Screen Toggle', 16, 0x5000_0014, 18, 2, 0, [
        (1, 'Off'), (0, 'SELECT + L/R')]),
    ('Cursor Toggle', 17, 0x5000_0018, 1, 1, 0, [
        (1, 'Off'), (0, 'SELECT + A/B/X/Y')]),
    # Cursor Speed: Slow 1, Normal 3, Fast 6 px/frame (the maintainer wants it faster;
    # ids 3 and 5 were earlier speed sets, so a new id resets saved positions)
    ('Touch: Cursor Speed', 6, 0x5000_0008, 2, 2, 1, [
        (0, 'Slow'), (1, 'Normal'), (2, 'Fast')]),
    # A/B/X/Y in touch mode (2026-11-06, nds_controls.sv): a game button, the pen, or a gesture drawn
    # from the cursor; A is the pen and B/X/Y reach the game by default, as before. Named "Touch: A
    # Button" etc. (2026-11-06); the RTL keeps the SET_A_IN_TOUCH_MODE_* names (TAGS)
] + [(f'Touch: {b} Button', vid, addr, bit, 3, dv, GESTURES)
     for b, vid, addr, bit, dv in [('A', 11, 0x5000_001C, 6, 1), ('B', 12, 0x5000_0020, 9, 0),
                                   ('X', 13, 0x5000_0024, 12, 0), ('Y', 14, 0x5000_0028, 15, 0)]]
PACKET_BITS = 20
MAX_LABEL = 19   # 18 until "Touch: Cursor Speed" (2026-11-06); the menu showed 19 in #217
# RTL names of settings renamed in the menu, so the header's localparams stay put
TAGS = {f'Touch: {b} Button': f'{b}_IN_TOUCH_MODE' for b in 'ABXY'} | {'Touch: Cursor Speed': 'CURSOR_SPEED',
        'Screen Toggle': 'SELECT_LR', 'Cursor Toggle': 'SELECT_ABXY', 'Fill Single Screen': 'ASPECT_RATIO'}
CHECKS = {15}    # APF 'check' variables (ids): Fill Single Screen


def interact_variables():
    out = []
    for name, vid, addr, _, _, default, options in SETTINGS:
        if vid in CHECKS:
            assert sorted(v for v, _ in options) == [0, 1], name
            out.append({'name': name, 'id': vid, 'type': 'check', 'enabled': True, 'persist': True,
                        'writeonly': True, 'address': f'0x{addr:08X}', 'defaultval': default,
                        'value': 1, 'value_off': 0})
            continue
        out.append({'name': name, 'id': vid, 'type': 'list', 'enabled': True, 'persist': True,
                    'writeonly': True, 'address': f'0x{addr:08X}',
                    'defaultval': [v for v, _ in options].index(default),   # position: Off first with value-defaultval 0 defaulted to Off (the maintainer 2026-12-01), so the Pocket reads a position
                    'options': [{'value': v, 'name': t} for v, t in options]})
    return out


def svh():
    lines = ['// Generated by tools/ds/settings.py: do not edit.',
             '// Core Settings: bridge word index (address[7:2] of 0x500000xx), packet bit, width.',
             f'localparam integer SET_BITS = {PACKET_BITS};']
    default = 0
    for name, _, addr, bit, width, dv, _ in SETTINGS:
        tag = TAGS.get(name) or name.upper().replace(' + ', '_').replace('/', '').replace(' ', '_')
        lines.append(f'localparam integer SET_{tag}_IDX = {(addr & 0xFF) >> 2}, SET_{tag}_BIT = {bit}, '
                     f'SET_{tag}_W = {width};   // "{name}"')
        default |= dv << bit
    lines.append(f"localparam [SET_BITS-1:0] SET_DEFAULT = {PACKET_BITS}'h{default:05X};")
    return '\n'.join(lines) + '\n'


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--svh')
    ap.add_argument('--check')
    a = ap.parse_args()
    for name, _, addr, bit, width, dv, options in SETTINGS:
        assert addr >> 8 == 0x500000 and bit + width <= PACKET_BITS and dv in [v for v, _ in options], name
        assert all(v < 1 << width for v, _ in options), name
        for label in [name] + [t for _, t in options]:
            assert len(label) <= MAX_LABEL, f'menu label too long ({len(label)} > {MAX_LABEL}): {label!r}'
    if a.svh:
        open(a.svh, 'w').write(svh())
    if a.check:
        if open(a.check).read() != svh():
            sys.exit(f'{a.check} is stale: run tools/ds/settings.py --svh {a.check}')


if __name__ == '__main__':
    main()
