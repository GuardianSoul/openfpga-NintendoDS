# Nintendo DS core for Analogue Pocket

<p align="center">
  <img src="support/pocket-art/ds-banner.png" alt="Nintendo DS">
</p>

An FPGA core that runs Nintendo DS games on the Analogue Pocket. The DS
itself (both CPUs, the memory system, the 2D and 3D engines, sound and the
other hardware) was written from scratch for this core, against
[measurements of a real DS](TIMING.md).

**Developers:** the test ROMs behind those measurements and the results from a
real DS are in [nds-hardware-tests](https://github.com/GuardianSoul/nds-hardware-tests),
for use with any DS core or emulator.

[![Support me on Ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/guardiansoul7)

> **Status (0.6.0):** Many games boot and play, with sound, saves and all of the
> DS's 2D and 3D effects. Many games now play close to a real DS in speed:
> 3D geometry, memory copies and most of the main processor take about as long as
> on a DS. Some games can still show missing lines in busy 3D scenes.
> See [Pocket limitations](#pocket-limitations) and
> [Known issues](#known-issues) before you try it.
>
> See the [game list](https://guardiansoul.github.io/openfpga-NintendoDS/compatibility.html)
> for how games run, and vote how yours do. If a game doesn't run right,
> please describe what goes wrong and where in the game, so it can be fixed.

## Features

- **`.nds` games** straight from the SD card, with your own DS BIOS and firmware
- **All of the DS's 2D and 3D effects:** 3D with fog, outlines, toon shading, real-time shadows, anti-aliasing and background pictures; 2D with mosaic, blending, windows and display capture
- **Screen layouts:** both screens stacked, one screen filling the Pocket, [Focused Screen](#screen-modes) (one large, one small), [Picture in Picture](#picture-in-picture) with a small screen you can move and make transparent, the DS's screen gap, and rotation for games held like a book. Choose one in Core Settings; SELECT + L/R changes what it shows while you play
- **Cursor-based touch:** a cursor on the D-pad with A as the stylus, gestures (circles, swipes, rub) on A, B, X and Y, and [Mark Points](#controls) to give each button its own fixed spot; the right stick moves the cursor in the Dock
- **Save states and Sleep:** save states with Memories, the Pocket's own save-state feature, and sleep with its power button
- **Saves written while you play:** every EEPROM and FLASH save type is detected automatically, and the `.sav` works with melonDS and flashcarts
- **The DS menu:** start through the DS's own start-up screens and menu, or straight into the game; your name, language and touch calibration come from your firmware
- **Cheats:** Action Replay DS codes, chosen in the separate [Cheat Manager](#cheats) core
- **GBA slot:** a `.gba` file or a GBA cartridge in the second slot, for DS games that read it
- **Measured against a real DS's timing:** CPUs, caches, memory, DMA, the 2D and 3D engines and sound; [TIMING.md](TIMING.md) shows how close each part is
- **Dock support:** play on your TV, with analog sticks for the touch cursor and the D-pad

## What you need

- An Analogue Pocket with current firmware. The Dock works too.
- Your own DS **BIOS and firmware** files, dumped from your own console.
- Your own DS games as `.nds` files.

No BIOS, firmware or game data is included, and none can be shared.

## Setup

1. **Core:** unzip the core package and copy all of its folders (`Assets`,
   `Cores` and `Platforms`) to the root of the SD card, merging with the folders
   there. `Assets/nds/GuardianSoul.NintendoDS/` holds the core's own boot file:
   the core doesn't start without it, or with the one from an older version. If your card
   already has `Platforms/nds.json` from another DS core, you can keep it.
2. **BIOS and firmware:** copy these to `Assets/nds/common/`, with exactly
   these names:

   | File | What it is | Size |
   | --- | --- | --- |
   | `bios9.bin` | ARM9 BIOS | 4 KiB (4,096 bytes) |
   | `bios7.bin` | ARM7 BIOS | 16 KiB (16,384 bytes) |
   | `firmware.bin` | DS firmware | 256 KiB (262,144 bytes) from a DS or DS Lite; 128 KiB (131,072 bytes) from a DSi or 3DS |

   The core reads the user settings (name, language, birthday, touch
   calibration) from the firmware, as a DS does. No DS or DS Lite? The
   DS-mode BIOS and the 128 KiB firmware dumped from a DSi or 3DS (for
   example with dsibiosdumper) work too. The DSi's own DSi-mode BIOS files
   are not used.
3. **Games:** copy your `.nds` files to `Assets/nds/common/`.
4. **Play:** open **openFPGA → Nintendo DS** and pick a game. The core starts
   through the DS's own start-up screens and menu, as a DS does. Press A
   on the first screen, then start the game from the menu. Turn on *Skip Firmware*
   in Core Settings to start games directly from the next start on. With a 128 KiB
   firmware they always start directly.

**Updating:** copy all the folders again, as in step 1, and replace the old
files. Your BIOS, firmware, games and saves stay where they are.

### Saves

Each game's save is kept in `Saves/nds/common/<game>.sav`, a raw save that
works with melonDS and flashcarts. To use an existing save, copy it there
with the game's name. The core supports EEPROM (512 bytes, 8, 64 and
128 KiB) and FLASH (256 KiB, 512 KiB, 1 MiB) saves. The save type is detected
automatically, from the core's built-in list of each game's save chip,
also when a flashcart has padded the file to a larger size. For a game that
isn't in the list, the size of its `.sav` decides.
The rare 8 MiB NAND saves (WarioWare D.I.Y., Jam with the Band)
are not supported.

The save is written to the SD card about a second after the game finishes
saving, and again when you quit through the Pocket menu. Wait a moment after
saving, and quit through the menu before you turn the Pocket off.

### Save states and sleep

- **Save states:** save and load with the Pocket's Memories. A state belongs
  to the game it was made in; another game refuses it. Many homebrew
  programs can't be saved this way; the Pocket then shows an error and the
  program goes on.
- **The game's own save isn't part of a state.** Loading an older state leaves
  the `.sav` as it is. Saving in the game after that replaces your newer progress. Save twice
  then: some games keep two saves, and after only one they can go back to the
  newer one at the next start.
- **Sleep:** press the Pocket's power button during a game to put it to
  sleep, and again to wake it where you left off.
- **The game acts as if you closed and opened the DS:** to save or load a state,
  or to sleep, the core closes the DS's lid for a moment. The screens go black,
  and when the core opens the lid again the game goes on. A game may pause or
  open its menu, as it would after closing a real DS.
- **The game can stand still for a few seconds:** while a state is saved or
  loaded, the Pocket doesn't read the game file. A game that needs data from its
  cartridge at that moment waits until the state is done, then goes on by itself.

When you save in a game, let it finish saving before you make a save state or
press the power button. Right after the core starts, wait until the DS menu or
the game shows before you load a state.

### DS menu

DS settings you change in the menu (name, birthday, language and so on) last until
you quit the core. The core never changes your `firmware.bin`.

When you leave the menu's settings, the DS says it will shut down, as a real
one does. The core then starts the DS again by itself.

### GBA slot

Some DS games read a GBA game in the DS's second slot, for example to
transfer Pokémon or unlock extras. *Insert Slot 2* puts one there:

- **GBA ROM File:** copy the `.gba` file to `Assets/gba/common/`, the folder
  the Pocket's GBA cores use (create it if you don't have it). Pick it with
  *Load GBA ROM* in Core Settings and set *Insert Slot 2* to GBA ROM File, then
  quit the core and start it again, because the GBA save is read when the core
  starts.
- **Its save** is the one the GBA cores use, with the ROM's name:
  `Saves/gba/common/<ROM name>.sav`. The file has to exist already, and only
  128 KiB saves work (as Pokémon Ruby, Sapphire, Emerald, FireRed and
  LeafGreen use). Without one the DS game sees a GBA game with an empty save.
  If the DS game changes the save, the file on the SD card changes too.
  After the DS game saves, wait about two seconds before you quit, or the
  GBA save can be left without the change or only half written.
- **Cartridge:** put a GBA cartridge in the Pocket's cartridge slot; no
  adapter is needed. *Insert Slot 2* is set to Cartridge by default. Its save
  stays on the cartridge.

GBA games don't run on this core; the slot only lets DS games read them. Slot
accessories such as the Rumble Pak or the Guitar Grip aren't supported.

### Cheats

The core runs Action Replay DS codes. You choose them in
**[Cheat Manager](https://github.com/GuardianSoul/openfpga-CheatManager)**, a
separate core for the Pocket. It can download cheats for the games on your SD card,
with its plugin for Pocket Sync or pupdate on your computer, and you turn each
cheat on or off on the Pocket itself. This core has no cheat menu of its own; it
reads your choice when a game starts.

1. Download [Cheat Manager](https://github.com/GuardianSoul/openfpga-CheatManager) and
   copy it to the SD card. It isn't part of this download; this core's package adds
   Nintendo DS to it.
2. Get cheats for your games. The easy way is Cheat Manager's plugin, *Update Cheat
   Files*, in Pocket Sync or pupdate: it looks at the games on your SD card and
   downloads their cheats. You can also put your own cheat lists (`.cht` files) in
   `Assets/cheats/common/nds`.
3. In Cheat Manager, choose Nintendo DS and the game, and turn on the cheats you
   want. If it asks which game it is, enter the four characters in the middle of
   the code on the game card, such as `ADME` for NTR-ADME-USA. For revision 1 of
   a game add `.1`.
4. Start the game in this core. It reads your choice when it starts.

A cheat for all copies counts for every file with the same game code, so also for
a ROM hack or another version of the game that kept the code. If you have several
copies of a game, Cheat Manager can also turn cheats on for just one of them; that
copy then uses only its own list.

**Cheats with buttons:** many cheats only do something when you press their
buttons in the game, such as R + B. SELECT also starts this core's own
[button combos](#controls), so for a cheat with SELECT, hold its buttons for a bit
over a second. In Picture in Picture, SELECT + D-pad moves the small screen: hold
only SELECT for that second first, then press the other button.

To switch all cheats off for a while, turn off *Enable Cheats* in Core Settings;
your choices in Cheat Manager stay. To stop using one, turn it off in Cheat Manager
and start the game again. What a cheat has already changed stays in your save states, and in the game's
save if you saved with it. Turn on only cheats made for your version of the
game: a wrong one can freeze it or damage its save.

Code types 0 to F work, except C1, C2 and CF. If a cheat with a C1 or C2 line is
on, that game gets no cheats at all.

## Controls

The Pocket's buttons are the DS buttons: D-pad, A, B, X, Y, L, R, START and
SELECT. SELECT still reaches the game on its own; held with another button
it gives the combos below.

| Combo | Does |
| --- | --- |
| SELECT + L or R, SELECT + L + R | Change what the screens show; see [Screen modes](#screen-modes) |
| SELECT + D-pad, SELECT + START | Move the small screen and set its transparency, in [Picture in Picture](#picture-in-picture) only |
| SELECT + A, B, X or Y | Touch mode on or off |

**Soft reset:** a game's own L + R + START + SELECT reset reaches the game.

**Touch:** the Pocket has no touchscreen. In touch mode the D-pad moves a
cursor over the bottom screen and A is the stylus (touching while held).
Each of A, B, X and Y can instead run a gesture from the cursor: a circle,
a big circle, a swipe up, down, left or right, or a rub (see
[Settings](#settings)); the cursor shows each gesture as it runs. While touch
mode is on, the D-pad and the buttons set to a touch or gesture don't reach
the game; anything set to None does. With an analog controller
in the Dock, the right stick moves the cursor whenever the bottom screen shows,
also outside touch mode, R3 (pressing the stick) touches, and the left stick also
works as the D-pad. See also [Touch in the screen modes](#touch-in-the-screen-modes).

**Mark Points** gives each touch button its own fixed spot, for example one
for each on-screen button.

> **Assign the buttons first.** Mark Points only asks for buttons whose
> *Touch: A/B/X/Y Button* setting is **not None**. By default only A is
> assigned (to Touch), and B, X and Y are None, so only A is asked for. If
> all four are None, nothing happens.

1. Under Core Settings, set *Touch: A Button*, *Touch: B Button*, *Touch: X
   Button* and *Touch: Y Button* to Touch or a gesture for every button you want
   to use. Leave the others on None.
2. Turn on *Touch: Mark Points* and close the menu. The bottom screen shows
   alone, with the cursor in the color of the button it asks for: red for A,
   yellow for B, blue for X, green for Y.
3. Move the cursor with the D-pad and press that button to mark its spot, or
   press START to leave that button without one. Each marked spot stays on
   screen as the button's letter while you mark the next.
4. After the last button the game continues. In touch mode each button now
   touches, or runs its gesture, at its own spot. A button without a spot
   works from the cursor.

The spots are the same for every game and are kept after a restart. Turning
the setting off removes them. To mark them again, or to add a button you
assigned later, turn the setting off, close the menu, then turn it on again.

## Screen modes

Choose one with *Screen Mode* in Core Settings. It can be changed while a game
runs. Setting *Screen Toggle* to Off turns off every SELECT combo in this
section and sends the buttons to the game.

| Screen Mode | What you see | SELECT + L or R | SELECT + L + R |
| --- | --- | --- | --- |
| **Default** | Both screens stacked, the top screen alone or the bottom screen alone | Next (R) or previous (L) of the three | Both screens |
| **Show Screen Gap** | As Default, with the space between a real DS's screens added when both show. For games that draw across both screens | As Default | Both screens |
| **Focused Screen** | Both screens, one at twice its size and the other at its own size, with the top screen always above the bottom one | Swap which screen is large | Hide the small screen or bring it back |
| **Picture in Picture** | One screen at twice its size, with the other small over its edge | Swap the two screens | Hide the small screen, or bring it back |
| **Rotate CW**, **Rotate CCW** | As Default, turned a quarter clockwise or counterclockwise. For games played with the DS held like a book | As Default | Both screens |

*Fill Single Screen* makes the top or bottom screen alone fill the Pocket's
whole screen. It works in Default and Show Screen Gap; the other modes keep
their shape.

### Picture in Picture

The picture has the shape of the Pocket's own screen. The small screen starts
at the bottom center, and the large one moves up or down to make room for it.

| Combo | Does |
| --- | --- |
| SELECT + L or R | Swap the two screens |
| SELECT + D-pad | Move the small screen the way you press. It has eight places: the corners and the middle of each side |
| SELECT + START | Change the small screen's transparency, a step at a time: solid, 25%, 50%, 75%, 100%, then solid again. At 100% it can't be seen, but the large screen stays where it is |
| SELECT + L + R | Hide the small screen and center the large one, or bring it back in the same place |

While the small screen is hidden, SELECT + D-pad and SELECT + START go to the
game. L + R + START + SELECT, the soft reset of many games, always does.

### Touch in the screen modes

Touch always works on the DS's bottom screen, large or small. If that screen
isn't showing when you turn touch mode on, it comes back: both screens from the
top screen alone, or the small screen in Picture in Picture. Turning touch mode
off puts the view back, unless you changed it in the meantime. In the Rotate
modes the cursor still moves the way you press.

## Settings

Under **Core Settings** in the Pocket menu. Defaults are in bold.

| Setting | Choices | What it does |
| --- | --- | --- |
| Load GBA ROM | a `.gba` file | The GBA game for *Insert Slot 2*'s GBA ROM File; see [GBA slot](#gba-slot) |
| Insert Slot 2 | Empty, GBA ROM File, **Cartridge** | What is in the DS's GBA slot. Changing it while a game runs is like pulling the cartridge out or putting it in |
| Skip Firmware | On, **Off** | Off starts through the DS's start-up screens and menu; On starts the game directly. Takes effect at the next start. With a 128 KiB firmware dumped from a DSi or 3DS the game always starts directly: those dumps hold your user settings but not the DS menu |
| Enable Cheats | **On**, Off | Off runs no cheats; your choices in Cheat Manager stay. See [Cheats](#cheats) |
| Screen Mode | **Default**, Show Screen Gap, Focused Screen, Picture in Picture, Rotate CW, Rotate CCW | How the two screens are shown; see [Screen modes](#screen-modes) for each one and its buttons |
| Fill Single Screen | On, **Off** | The top or bottom screen alone fills the Pocket's whole screen (Default and Show Screen Gap) |
| Screen Toggle | Off, **SELECT + L/R** | The screen combos, Picture in Picture's D-pad and START combos included; Off sends those buttons to the game with SELECT |
| Touch Toggle | Off, **SELECT + A/B/X/Y** | The touch mode combo; Off sends the buttons to the game with SELECT |
| Touch: D-Pad Cursor | None, Slow, **Normal**, Fast | How fast the D-pad moves the touch cursor (1, 3 or 6 pixels a frame). None leaves the D-pad to the game in touch mode |
| Touch: A Button | None, **Touch**, Circle, Big Circle, Swipe Up, Swipe Left, Swipe Down, Swipe Right, Rub | What A does in touch mode: None sends the button to the game; Touch touches while held; the others run a gesture from the cursor, or from the button's marked spot |
| Touch: B Button, Touch: X Button, Touch: Y Button | **None**, Touch, Circle, Big Circle, Swipe Up, Swipe Left, Swipe Down, Swipe Right, Rub | The same for B, X and Y |
| Touch: Mark Points | On, **Off** | Gives each button a fixed spot. Only buttons set to something other than None above are asked for; see [Controls](#controls). Off removes the spots |

## Pocket limitations

The Pocket lacks some of the DS's hardware, so these can't work:

- **No touchscreen:** touch is mapped to the buttons; see [Controls](#controls).
  Games that need fast or precise stylus input (drawing, quick taps) are hard or
  impossible to play this way.
- **No microphone:** games that ask you to blow or speak hear silence.
- **No wireless:** the Pocket has no WiFi radio. There is no local wireless
  play, download play or Nintendo WFC. The core keeps enough of the DS's
  WiFi hardware (registers, no radio) for games to start and run without a
  "communication error". PictoChat and DS Download Play open from the DS menu but
  find nobody. To leave them, let the DS shut down; the core then starts it again.

## Known issues

As of 0.6.0:

- **Line glitches:** some games can still show thin gray or black lines in busy
  3D scenes, such as several scenes in Golden Sun: Dark Dawn, though less often
  than in 0.5.6.
- **Slowdowns:** The Legend of Zelda: Phantom Hourglass can slow down a little in
  some places, for example when you walk along the beach.
- **Black blinks:** Transformers: Decepticons can still blink to black for a moment,
  though less than before.
- **DSi:** DSi-only games and DSi enhancements are not supported.
- **DS settings aren't saved** when you quit the core; see [DS menu](#ds-menu).
- **DS menu:** pop-up messages in its system settings can show lines through
  their text. GBA games can't be started from the menu; the core has no
  GBA mode.

### Known differences from a real DS

The core's rules come from measurements on a real DS. Where the Pocket's
memory or chip budget forces a difference, it is recorded. The core's
timing against a real DS, measured on the Pocket with 0.6.0's last test build, is listed row by
row in [TIMING.md](TIMING.md). The main differences as of 0.6.0:

- The ARM9's caches are larger than the DS's: 16 KiB instruction (4-way,
  as on the DS) and 8 KiB data (2-way), instead of 8 KiB and 4 KiB, both
  4-way. This makes up for the Pocket's slower external memory. Cache
  replacement is per set instead of the DS's global counter. Games can't
  see the difference, only its timing.
- After a reset in the middle of a run, the ARM7's saved status registers (SPSR)
  still hold their old values until a program writes them.
- Some memory access costs differ from the DS's: some ARM9
  accesses to main RAM and VRAM, ARM7 loads and stores to VRAM and its stores to
  WRAM, and ARM7 code that runs from main RAM.
- The ARM9's write buffer holds 8 entries instead of the DS's 10.
- 2D registers changed in the middle of a line (scroll, palette, map base,
  mosaic, blending and windows) take effect from a snapshot taken at the
  start of the line. Effects that rewrite these mid-line differ.
- The 3D engine reads its textures from memory that is slower than the DS's. To
  make up for that it can render up to a whole frame ahead, where a DS stays
  about 43 lines ahead. A late 3D line can show as a missing line.
- A `BOX_TEST` command inside an open vertex list locks up a real DS. The
  core doesn't reproduce the lock-up.
- The geometry engine runs behind the DS's timing model, so the polygon
  counter (`RAM_COUNT`) read right after the engine reports idle can show a
  partial count; it reaches the full count shortly after. No polygons are
  lost.
- DMA between two VRAM banks mapped to the ARM9 (LCDC) and DMA started by a timer
  are slower than on the DS; other DMA takes about the DS's time or less.
- The ARM9's memory protection unit doesn't raise data aborts.
- A few WiFi register details (start-up counter, baseband reads) differ.
- The display mode that shows a picture straight from main memory is missing. No
  game is known to use it.

## Hardware tests for developers

[nds-hardware-tests](https://github.com/GuardianSoul/nds-hardware-tests) has the
programs that measured the DS for this core, ready to run on a flashcart, in an
emulator or on another core:

- 34 test ROMs with their source: CPU and memory timing, caches, DMA, 2D, 3D
  and sound
- what a real DS gave for them, and a script that compares your run with it
- the rules those results show

## Building from source

See [BUILDING.md](BUILDING.md).

## How this was made

**Development:** started on 2026-10-22. Most of the work so far went into
measurements, accuracy and fitting the design into the Pocket's FPGA.

**AI-assisted:** this core was written with heavy use of AI coding
assistants. OpenAI Codex and Anthropic Claude wrote nearly all of the HDL,
firmware, test programs, tools, tests and documentation, working as several
parallel sessions with a coordinating session. A human maintainer set the
goals, made the design and scope decisions, ran the test programs on a real
DS and tested builds on a Pocket. Review the code with that origin in mind.

**Real hardware first.** The target is the DS hardware, including its
timing, not an emulator's shortcuts:

- The test programs in
  [nds-hardware-tests](https://github.com/GuardianSoul/nds-hardware-tests)
  time and check the DS's behavior:
  instruction and memory costs, caches, DMA, the geometry and 3D engines,
  the 2D engine, sound and more.
- They ran on a DS and a DS Lite from a SuperCard DSTWO and saved their
  results to its SD card, over 44 hardware runs.
- The same programs also run on the Pocket, where they write their results
  into the game save. [TIMING.md](TIMING.md) compares the two, row by row.
- Each measured rule went into a ledger of about 190 rules, with the core's
  status for each one: follows, parked with a reason, or a known
  difference.

**melonDS as the regression reference.** Every game check runs against a
patched melonDS (`tools/melonds-census`): pinned melonDS, plus observer
hooks, plus the rules measured on the real DS. The census build records
what each game does. Simulations of the core then compare frames and CPU
traces against it, from savestates of chosen game scenes. Plain melonDS is
used only where no DS measurement exists.

**Designed for the Pocket's FPGA.** The Pocket has an Intel Cyclone V
5CEBA4: 18,480 logic blocks (ALMs), 308 RAM blocks (M10K) and 66 DSP blocks,
and the core must run at 67 MHz.

- **A full-featured reference first.** A complete reference design with
  every feature on measured about 113,000 ALMs, six times the chip. It
  serves as the accuracy reference.
- **Then a compact core.** The core that ships is a separate, much smaller
  design.
- **How the room was found:**
  - A tiny RISC-V processor (SERV) runs firmware that manages the game ROM
    cache.
  - The DS's slow peripherals (firmware and save chips over SPI, WiFi
    registers) run as microcode on one small engine.
  - The geometry engine is microcoded.
  - The boot program lives in the Pocket's external SRAM.
  - RAM blocks are double-pumped, and logic was moved between RAM blocks,
    LUT RAM and DSP blocks wherever a measured fit showed it saved room.
- **Savings are measured.** Changes were measured in Quartus fits, small ones
  together, and checked against the version before them with equivalence tests
  that must also catch a deliberate bug.
- **A proven netlist pass.** After synthesis, a tool of this project
  simplifies the core's netlist further (equal signals merged, unused inputs
  dropped, logic repacked), proving every step equal to what it replaces.

## Contributors

- [Jello](https://github.com/Jello): the exact square-root fix, held
  cartridge memory requests, the clock's 12-hour mode and date checks, an
  affine-DMA test fix, and the math and clock test programs that were run
  on a real DS (pull requests 7 and 8).
- [florianalber](https://github.com/florianalber), author of the
  [NDS Plus](https://github.com/florianalber/nds-plus) fork: the Screen Gap
  setting, saves written to the SD card during play, and an SRAM timing
  fix.

## Credits

- [melonDS](https://github.com/melonDS-emu/melonDS) by Arisotura and the
  melonDS team: the behavior reference the core was checked against, and
  the base of the census tool.
- [GBATEK](https://problemkaputt.de/gbatek.htm) by Martin Korth: the DS
  hardware documentation.
- [SERV](https://github.com/olofk/serv) by Olof Kindgren: the shell CPU.
- Adam Gastineau (agg23), [MIRLO64](https://github.com/tortugaveloz/MIRLO64)
  by tortuga, [PocketQuake](https://github.com/thinkelastic/PocketQuake) and
  OpenGateware: Pocket platform glue, audio output and PSRAM access.
- [pret](https://github.com/pret)'s Pokémon Platinum and HeartGold
  decompilations: which hardware features those games use.
- Other FPGA cores, studied to size the design. None of their code is in
  this core:
  - [GBA_MiSTer](https://github.com/MiSTer-devel/GBA_MiSTer) by Robert Peip
    (FPGAzumSpass) and contributors. Its ARM7 CPU, 2D engine, DMA, timers
    and sound were synthesized for the Pocket's chip at the start, only to
    estimate what the DS's blocks of the same kind would cost. That gave the
    first area budget.
  - [Nitro_DarkSide](https://github.com/MiSTfits-devel/Nitro_DarkSide), a
    MiSTer DS core without 3D. Its published fits (about 41,500 ALMs, over
    twice the Pocket's chip) showed how much denser a Pocket DS had to be.
    They shaped this core's sound engine (one channel at a time, state in
    RAM) and memory layout.
  - [NDS4MiSTer](https://github.com/SplashDev88/NDS4MiSTer), which runs
    Nitro_DarkSide with 2D and 3D in software on the MiSTer's ARM processor.
    The Pocket has no such processor, so it served as a reference only.

Full credits and licenses: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## License

The core is licensed under the [GNU GPL version 3 or later](LICENSE). Files
whose header says MIT are also under the [MIT license](licenses/MIT.txt).
Third-party parts keep their own terms; see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Not affiliated with or endorsed by Nintendo or Analogue. "Nintendo DS" is a
trademark of Nintendo.
