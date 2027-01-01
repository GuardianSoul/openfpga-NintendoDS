#!/usr/bin/env python3
"""Package the DS core for the Pocket (docs/phase2-integration.md).

    package.py apf_top.rbf OUTDIR [--diag] [--desc=TEXT]

Writes OUTDIR/NDS.zip: Cores/GuardianSoul.NintendoDS/ (bit-reversed RBF, the APF JSON and
icon.bin from support/pocket-art/core-icon.png)
and Platforms/nds.json with its image Platforms/_images/nds.bin
(support/pocket-art/ds-banner.png) for cards without a DS platform (install
it only if the card has none). BIOS, firmware and ROMs come from the card's
Assets/nds/common/; none is included.

--diag: the NDSDiag core (docs/diag.md; a core_top_ds DIAG = 1 build): Cores/GuardianSoul.NintendoDSDiag/ in
NDSDiag.zip, with the diagnostics log slot (ID 11, after the save: DIAG_POS 7), which the Pocket writes on
quit to Saves/nds/common/<game>.ndg. --desc: core.json's description (name the build: "NDSDiag #613 ...").
"""
import hashlib
import json
from pathlib import Path
import shutil
import sys
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from about import ABOUT  # noqa: E402
try:
    import pocket_image  # noqa: E402
except ImportError:     # no PIL (the Laptop's fit node): the images encoded beside the PNGs
    pocket_image = None


def art(png, size):
    """support/pocket-art PNG in the Pocket's image format; without PIL, its committed .bin"""
    if pocket_image:
        return pocket_image.encode(ROOT / 'support/pocket-art' / png, size)
    return (ROOT / 'support/pocket-art' / png).with_suffix('.bin').read_bytes()

ROOT = Path(__file__).resolve().parents[2]
CORE = 'GuardianSoul.NintendoDS'
PLATFORM = 'nds'  # the maintainer 2026-11-06: as the other cores (gba, n64); the release's platform
POINTS_FILE = 'touch-points.bin'  # Touch: Mark Points (sw/scpu/cache.c pt_load; core_top_ds PTS)
POINTS_BYTES = 16
VERSION = '0.5.1'   # the 0.5.1 release candidate (the maintainer 2026-11-06); the public zip: package_release.py --version 0.5.1

NOTICE = """The Nintendo DS core for Analogue Pocket is distributed under the GNU General
Public License, version 3 or (at your option) any later version. It contains
third-party parts under their own terms (the APF template files via MIRLO64,
whose NOTICE and LICENSE are in this folder; sound_i2s and the PocketQuake
PSRAM controller by Adam Gastineau, MIT; SERV by Olof Kindgren, ISC; parts of
the PlayStation core for Analogue Pocket, MIT). Files whose header says MIT are
under the MIT License. The full list is THIRD_PARTY_NOTICES.md in the source:
https://github.com/GuardianSoul/openfpga-NintendoDS

The core was designed to match the behaviour of melonDS, copyright the melonDS
team, GNU General Public License version 3 or later.

MIT License text: Permission is hereby granted, free of charge, to any person
obtaining a copy of this software and associated documentation files (the
"Software"), to deal in the Software without restriction, including without
limitation the rights to use, copy, modify, merge, publish, distribute,
sublicense, and/or sell copies of the Software, and to permit persons to whom
the Software is furnished to do so, subject to the following conditions: The
above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software. THE SOFTWARE IS PROVIDED "AS
IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED.
"""


# parameters 0xA4 as the save's: the Pocket names the file after the launched game
DIAG_SLOT = {'name': 'Diag log', 'id': 11, 'required': False, 'parameters': '0xA4', 'nonvolatile': True,
             'extensions': ['ndg'], 'size_maximum': '0x80000', 'address': '0x70000000'}


# the cheats (sw/cheats/cheat.h): loaded at the start into free SDRAM, read once by the boot program. The second: not required,
# bits 25:24 = 2, platform_ids' third
CHEAT_SLOTS = [{'name': 'Cheat Program', 'id': 15, 'required': True, 'parameters': '0x0A', 'filename': 'nds_cheat.bin',
                'size_exact': 16384, 'address': '0x60240000'},
               {'name': 'Cheats', 'id': 16, 'required': False, 'parameters': '0x2000008', 'filename': 'nds.bin',
                'size_maximum': '0x6000', 'address': '0x60244000'}]


# The BIOS and firmware are looked for in common/ (slots 2-4) and in common/bios/ (18-20, the same addresses; the sizes: nds_apf_host's
# dt_id); all optional, as the Pocket skips a missing optional file but stops at a required one. alternate_filenames doesn't work:
# "file id [2] too large" (NDSPlay091b, c, e, f on the Pocket, 2026-12-27); a folder in "filename" does (091d, 091g)
BIOS_SLOTS = [{'name': n + ' (bios)', 'id': i, 'required': False, 'parameters': '0x08', 'filename': 'bios/' + f, 'size_maximum': z, 'address': a}
              for n, i, f, z, a in (('ARM9 BIOS', 18, 'bios9.bin', 4096, '0x10000000'), ('ARM7 BIOS', 19, 'bios7.bin', 16384, '0x10100000'),
                                    ('Firmware', 20, 'firmware.bin', '0x80000', '0x10200000'))]


def main():
    global CORE
    diag = '--diag' in sys.argv[3:]
    # --gba-cart: power the Pocket's cartridge slot for Core Setting "Insert Slot 2: Cartridge" (core_top_ds GBA_CART;
    # openFPGA core.json hardware.cartridge_adapter 0: slot powered, no adapter check; -1 leaves it off). The slot's
    # voltage follows the cartridge's shape (3.3 V for a GBA cartridge); nds_gba_cart drives nothing a cartridge may
    # drive until it has found a GBA header (docs/results/gba-slot-20261219)
    gba_cart = '--gba-cart' in sys.argv[3:]
    # --gba-restart (a test package): "Load GBA ROM" with data.json parameters bits 7 and 8 (the core unloaded, the
    # bitstream reloaded, the core started again with the new file) instead of none (the file only noted)
    gba_restart = '--gba-restart' in sys.argv[3:]
    # --cheats: for a core built with CHEATS = 1 (docs/results/cheats-20261222): the cheats' program, the Cheat Manager's file
    # Assets/cheats/common/nds.bin (platform_ids' third, 'cheats') and nds.system, by which the manager knows the DS
    # --without-cheats: a core built with CHEATS = 1 packaged without them (no program, slot 15 or 16, no 'cheats' platform): the
    # boot program finds no cheat program in SDRAM and starts the game as with CHEATS = 0. It wins over --cheats
    cheats = '--cheats' in sys.argv[3:] and '--without-cheats' not in sys.argv[3:]
    desc = next((a.split('=', 1)[1] for a in sys.argv[3:] if a.startswith('--desc=')),
                'Nintendo DS (NDS_Pocket Phase 2: CPUs, system, 2D; no 3D or sound yet)')
    if diag:
        CORE = 'GuardianSoul.NintendoDSDiag'
    rbf, out = Path(sys.argv[1]), Path(sys.argv[2])
    original = rbf.read_bytes()
    if len(original) < 10000:
        sys.exit('RBF missing or truncated')
    table = bytes(int(f'{b:08b}'[::-1], 2) for b in range(256))
    reversed_rbf = original.translate(table)
    if reversed_rbf.translate(table) != original:
        sys.exit('bit reversal round trip failed')
    shutil.rmtree(out, ignore_errors=True)
    sd = out / 'SD'
    core = sd / 'Cores' / CORE
    core.mkdir(parents=True)
    (core / 'bitstream.rbf_r').write_bytes(reversed_rbf)
    (core / 'icon.bin').write_bytes(art('core-icon.png', (36, 36)))

    def write(name, value):
        (core / name).write_text(json.dumps(value, indent=2) + '\n')
    write('core.json', {'core': {
        'magic': 'APF_VER_1',
        'metadata': {'platform_ids': [PLATFORM, 'gba'] + ['cheats'] * cheats, 'shortname': 'NintendoDSDiag' if diag else 'NintendoDS',
                     'description': desc,
                     'author': 'GuardianSoul', 'url': 'https://github.com/GuardianSoul/openfpga-NintendoDS', 'version': VERSION, 'date_release': '2026-10-23'},
        'framework': {'target_product': 'Analogue Pocket', 'version_required': '1.1',
                      'sleep_supported': True, 'dock': {'supported': True, 'analog_output': False},
                      'hardware': {'link_port': False, 'cartridge_adapter': 0 if gba_cart else -1}},
        'cores': [{'name': 'default', 'id': 0, 'filename': 'bitstream.rbf_r'}]}})
    # Slot order matters: the core writes the log's size into data-table word
    # 9 (slot 4) and finds the others by ID.
    write('data.json', {'data': {'magic': 'APF_VER_1', 'data_slots': [
        {'name': 'NDS ROM', 'id': 1, 'required': True, 'parameters': '0x08', 'deferload': True,
         'extensions': ['nds'], 'size_maximum': '0x20000000', 'address': '0x20000000'},
        {'name': 'ARM9 BIOS', 'id': 2, 'required': False, 'parameters': '0x08', 'filename': 'bios9.bin',
         'size_maximum': 4096, 'address': '0x10000000'},
        {'name': 'ARM7 BIOS', 'id': 3, 'required': False, 'parameters': '0x08', 'filename': 'bios7.bin',
         'size_maximum': 16384, 'address': '0x10100000'},
        {'name': 'Firmware', 'id': 4, 'required': False, 'parameters': '0x08', 'filename': 'firmware.bin',
         'size_maximum': '0x80000', 'address': '0x10200000'},
        {'name': 'Touch Points', 'id': 9, 'required': False, 'parameters': '0x00', 'nonvolatile': True,
         'filename': POINTS_FILE, 'extensions': ['bin'], 'size_maximum': POINTS_BYTES, 'address': '0x60200000'},
        # after slot 9: core_top_ds's LOG_POS = 4 is its data-table position
        {'name': 'ROM Tables', 'id': 5, 'required': False, 'parameters': '0x08', 'extensions': ['ndt'],
         'size_maximum': '0x90000', 'address': '0x30000000'},
        # the game's save (docs/saves.md): nonvolatile, named after the launched
        # .nds, Saves/nds/common/<game>.sav; the core writes the chip size into
        # its data-table word (position 6: core_top_ds's SAVE_POS)
        {'name': 'Save', 'id': 10, 'required': False, 'parameters': '0xA4', 'nonvolatile': True,
         'extensions': ['sav'], 'size_maximum': '0x100000', 'address': '0x60000000'}]
        + ([DIAG_SLOT] if diag else [])
        # last, so no data-table position above moves: the boot ROM image (core_top_ds BOOT_SRAM), shipped in
        # Assets/nds/GuardianSoul.NintendoDS/ (the core's own folder, so Assets/nds/common stays the user's; parameters bit 1 asks for that folder)
        + [{'name': 'Boot ROM', 'id': 12, 'required': True, 'parameters': '0x0A', 'filename': 'nds_boot.bin',
            'size_exact': 49152, 'address': '0x10300000'},
           # the DS's GBA slot (core_top_ds GBA_SLOT, docs/results/gba-slot-20261219): a .gba file, read through the ROM
           # cache as the .nds is (deferload, target commands); chosen from the Core Settings menu (bit 0: the menu
           # entry is this slot's name, above every interact variable), read-only (bit 3), kept for the next launch
           # (bit 9). Not bit 7: the Pocket then restarts the core without reloading the bitstream, which this core
           # cannot do (NDSPlay062 #4239: dark until power-off; openfpga-PlayStation's "Load disc" 0x89 froze the same way, 0x09
           # worked). The DS looks at its GBA slot when it starts, so a .gba picked during a game is in the slot from
           # the next launch; Core Setting "Insert Slot 2: GBA ROM File" puts it in the slot
           # Its folder is Assets/gba/common, the GBA cores' (bits 25:24 = 1: platform_ids' second, 'gba')
           {'name': 'GBA ROM', 'id': 13, 'required': False, 'parameters': '0x1000389' if gba_restart else '0x1000209', 'deferload': True,
            'extensions': ['gba'], 'size_maximum': '0x2000000', 'address': '0x40000000'},
           # its save: the firmware opens /Saves/gba/common/<the .gba's name>.sav here, the GBA cores' own file (sw/scpu/cache.c
           # gba_save), so no file name; not nonvolatile: the core writes it back itself, and only a 128 KiB save the DS changed
           {'name': 'GBA Save', 'id': 14, 'required': False, 'parameters': '0x1000000', 'deferload': True,
            'extensions': ['sav'], 'address': '0x60100000'}] + CHEAT_SLOTS * cheats + BIOS_SLOTS}})
    # slot 0: stacked (256 x 384, two 4:3 screens); slot 1: one screen
    write('video.json', {'video': {'magic': 'APF_VER_1', 'scaler_modes': [
        {'width': 256, 'height': 384, 'aspect_w': 2, 'aspect_h': 3, 'rotation': 0, 'mirror': 0},
        {'width': 256, 'height': 192, 'aspect_w': 4, 'aspect_h': 3, 'rotation': 0, 'mirror': 0},
        # rotated for book-style games (Core Setting "Rotation", docs/screen-orientation.md; the maintainer confirmed
        # 270 = Left, anticlockwise, and 90 = Right on the Pocket): stacked 2 Left (Right: 2 turned over in nds_video);
        # one screen (top only or bottom only) 4 Left (Right: 4 turned over)
        {'width': 256, 'height': 384, 'aspect_w': 2, 'aspect_h': 3, 'rotation': 270, 'mirror': 0},
        # (slot 3, the maintainer 2026-12-18: stacked rotated right is slot 2 turned over in nds_video, STK_FLIP) Screen Mode
        # Focused Screen: 512 x 576, one screen pixel-doubled over or under the other at 256 x 192
        # (nds_video S21; square pixels, 8:9, docked too)
        {'width': 512, 'height': 576, 'aspect_w': 8, 'aspect_h': 9, 'rotation': 0, 'mirror': 0},
        {'width': 256, 'height': 192, 'aspect_w': 4, 'aspect_h': 3, 'rotation': 270, 'mirror': 0},
        # (slot 5, the maintainer 2026-12-14: one screen rotated right is slot 4 turned over in nds_video) Picture in Picture: 512 x 460 (10:9),
        # the large screen pixel-doubled and the other at 256 x 192 in one of eight places (nds_video cv)
        {'width': 512, 'height': 460, 'aspect_w': 10, 'aspect_h': 9, 'rotation': 0, 'mirror': 0},
        # Core Setting "Aspect Ratio: Fill Screen" (nds_video): top only or bottom only, unrotated, at the Pocket's
        # own 10:9 and 16:9 docked, as openfpga-PlayStation's Fill modes; stacked and rotated layouts keep their shape
        # (APF takes 8 modes: 7 is free)
        {'width': 256, 'height': 192, 'aspect_w': 10, 'aspect_h': 9, 'dock_aspect_w': 16, 'dock_aspect_h': 9,
         'rotation': 0, 'mirror': 0},
        # Core Setting "Screen Gap" (nds_video): stacked, unrotated, with 90 black lines between the screens
        {'width': 256, 'height': 474, 'aspect_w': 128, 'aspect_h': 237, 'rotation': 0, 'mirror': 0}],
        # the Pocket's own display modes (main edc35b6c8; this line's base predated it, so its cards showed only CRT):
        # applied by the scaler, no FPGA logic; generic LCD modes first, Backlit colour LCD the DS's own screen type
        'display_modes': [{'id': i} for i in ('0x40', '0x30', '0x20', '0x41', '0x42', '0x10')]}})
    # the boot ROM slot's file (ID 12, as NDS Plus does): the boot ROM in 8 KiB, SERV's firmware in 24 KiB, the save states' program in 16 KiB (48 KiB,
    # size_exact above; sim/pocket_ds/run.py loads the same), so a card never ships a stale one
    boot, scpu, ssp = (ROOT / 'sw/boot/bootrom.bin').read_bytes(), (ROOT / 'sw/scpu/cache.bin').read_bytes(), (ROOT / 'sw/savestate/ss.bin').read_bytes()
    if len(boot) > 8192 or len(scpu) > 12288 or len(ssp) != 16384:   # (SERV: its 16 KiB window keeps 4 KiB for .bss and the stack)
        sys.exit('boot ROM or SERV firmware too large for nds_boot.bin')
    assets = sd / 'Assets' / PLATFORM / CORE
    assets.mkdir(parents=True, exist_ok=True)
    (assets / 'nds_boot.bin').write_bytes(boot.ljust(8192, b'\0') + scpu.ljust(24576, b'\0') + ssp)
    if cheats:
        shutil.copyfile(ROOT / 'sw/cheats/nds_cheat.bin', assets / 'nds_cheat.bin')
        (sd / 'Assets/cheats/common/nds').mkdir(parents=True)
        shutil.copyfile(ROOT / 'support/cheats/nds.system', sd / 'Assets/cheats/common/nds.system')
    write('input.json', {'input': {'magic': 'APF_VER_1', 'controllers': [
        {'type': 'default', 'mappings': [
            {'id': 0, 'name': 'A', 'key': 'pad_btn_a'},
            {'id': 1, 'name': 'B', 'key': 'pad_btn_b'},
            {'id': 2, 'name': 'X', 'key': 'pad_btn_x'},
            {'id': 3, 'name': 'Y', 'key': 'pad_btn_y'},
            {'id': 4, 'name': 'L', 'key': 'pad_trig_l'},
            {'id': 5, 'name': 'R', 'key': 'pad_trig_r'},
            {'id': 6, 'name': 'Select', 'key': 'pad_btn_select'},
            {'id': 7, 'name': 'Start', 'key': 'pad_btn_start'}]}]}})
    # Core Settings: tools/ds/settings.py, the same table the RTL header comes from
    sys.path.insert(0, str(ROOT / 'tools/ds'))
    from settings import interact_variables
    write('interact.json', {'interact': {'magic': 'APF_VER_1', 'variables': interact_variables(),
                                         'messages': []}})
    write('variants.json', {'variants': {'magic': 'APF_VER_1', 'variant_list': []}})
    write('audio.json', {'audio': {'magic': 'APF_VER_1'}})
    (core / 'info.txt').write_text(ABOUT.format(author='GuardianSoul', repo='https://github.com/GuardianSoul/openfpga-NintendoDS')
        + ('\nNDSDiag: on quit, the diagnostics log goes to Saves/nds/common/<game>.ndg.\n' if diag else ''))
    notices = core / 'licenses'
    notices.mkdir()
    for name in ('MIRLO64-LICENSE.txt', 'MIRLO64-NOTICE.txt'):
        shutil.copyfile(ROOT / 'rtl/apf' / name, notices / name)
    shutil.copyfile(ROOT / 'rtl/serv/LICENSE', notices / 'SERV-LICENSE.txt')
    shutil.copyfile(ROOT / 'LICENSE', notices / 'LICENSE.txt')
    (notices / 'NOTICE.txt').write_text(NOTICE)
    platforms = sd / 'Platforms'
    platforms.mkdir()
    (platforms / f'{PLATFORM}.json').write_text(json.dumps({'platform': {
        'category': 'Handheld', 'name': 'Nintendo DS', 'year': 2004, 'manufacturer': 'Nintendo'}}, indent=2) + '\n')
    (platforms / '_images').mkdir()
    (platforms / '_images' / f'{PLATFORM}.bin').write_bytes(
        art('ds-banner.png', (521, 165)))
    zpath = out / ('NDSDiag.zip' if diag else 'NDS.zip')
    with zipfile.ZipFile(zpath, 'w', zipfile.ZIP_DEFLATED) as z:
        for p in sorted(sd.rglob('*')):
            if p.is_file() or not any(p.iterdir()):      # (an empty folder too: Assets/cheats/common/nds)
                z.write(p, p.relative_to(sd))
        z.write(ROOT / 'README.md', 'README.md')
    digest = lambda b: hashlib.sha256(b).hexdigest()
    (out / 'package.txt').write_text(f'rbf sha256 {digest(original)}\nrbf_r sha256 {digest(reversed_rbf)}\n'
                                     f'zip sha256 {digest(zpath.read_bytes())}\n')
    print(zpath)


if __name__ == '__main__':
    main()
