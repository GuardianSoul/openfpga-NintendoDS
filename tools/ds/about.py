"""The Pocket's About page for the core (info.txt): one text for test cards (package.py) and releases
(package_release.py). One line per paragraph, ASCII: the Pocket wraps it itself. Keep it short: a long page lags when
scrolled to its end (2026-12-21, at about 1,550 characters); the details are in the README."""

ABOUT = """Nintendo DS core by {author}.

Put your own bios9.bin, bios7.bin, firmware.bin and .nds games in Assets/nds/common. Saves are in Saves/nds/common.

Starts in the DS menu, or in the game with Skip Firmware on.
Supports save states and sleep.
Cheats: use the Cheat Manager core
GBA slot: Insert Slot 2 in Core Settings

SELECT + L or R: change the screens
SELECT + L + R: show both screens
SELECT + A, B, X or Y: touch mode (D-Pad moves, A touches)

Focused Screen and Picture in Picture
SELECT + L or R: swap the screens
SELECT + L + R: hide or show the small screen

Picture in Picture only
SELECT + D-Pad: move the small screen
SELECT + START: change its transparency

Guide, source and GPL-3.0 license:
{repo}
"""
assert ABOUT.isascii() and len(ABOUT) <= 800
