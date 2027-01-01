"""The Pocket's About page for the core (info.txt): one text for test cards (package.py) and releases
(package_release.py). One line per paragraph, ASCII: the Pocket wraps it itself. Keep it short: a long page lags when
scrolled to its end (2026-12-21, at about 1,550 characters); the details are in the README."""

ABOUT = """Nintendo DS core by {author}.

Put your own .nds games in Assets/nds/common, and bios9.bin, bios7.bin and firmware.bin there or in its bios folder. Saves are in Saves/nds/common.

SELECT + L or R: change the screens
SELECT + L + R: both screens, or back to one
SELECT + A: touch mode (D-Pad moves, A touches)
SELECT + Y: Fast Forward, if on in Core Settings

Picture in Picture
SELECT + L or R: swap the screens
SELECT + D-Pad: move the small screen
SELECT + START: its transparency
SELECT + L + R: hide or show it

Focused Screen
SELECT + L or R: swap the large screen

In Core Settings: Aspect Ratio (Stretch or Fill Single Screen), Touch gestures, Blow Microphone, cheats

Guide, source and GPL-3.0 license:
{repo}
"""
assert ABOUT.isascii() and len(ABOUT) <= 800
