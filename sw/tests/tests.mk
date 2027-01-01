# ---- DS test ROMs (tools/ds-tests/README.md): `make ds-tests`
# Each ROM is built twice: <rom>.nds with the ARM7 binary in shared WRAM at
# 0x037F8000 (as commercial games), <rom>_m7.nds with it in main RAM at
# 0x02380000. The ARM9 binary always loads and starts at 0x02000000.

DT        := build/ds-tests
DT_SRC    := sw/tests
DT_ROMS   := hello a7wsnd irq sys cart g3d plane cputime latch win dmacpu g3dtex affdma dmau unitmem unitio unitph unitvr unitgx unita7 unitcpu mathprobe rtcprobe gbaslot gbasave ssdma ssgx ssfilm sssnd capstale pwroff wifiram dmaphase blacksweep swplock cleardef dmarules dmads2
DT_A7_w   := 0x037F8000
DT_A7_m   := 0x02380000
DT_CODE_hello := TSHE
DT_CODE_a7wsnd := TSAW
DT_CODE_irq   := TSIR
DT_CODE_sys   := TSSY
DT_CODE_cart  := TSCA
DT_CODE_g3d   := TS3D
DT_CODE_g3dtex := TS3T
DT_CODE_plane := TSRP
DT_CODE_cputime := TSCT
DT_CODE_dmacpu := TSDC
DT_CODE_latch := TSLT
DT_CODE_win   := TSWN
DT_CODE_affdma := TSAD
DT_CODE_dmau  := TSDU
DT_CODE_unitmem := TSUM
DT_CODE_unitio := TSUI
DT_CODE_unitph := TSUP
DT_CODE_unitvr := TSUV
DT_CODE_unitgx := TSUG
DT_CODE_unita7 := TSU7
DT_CODE_unitcpu := TSUC
DT_CODE_mathprobe := TSMP
DT_CODE_rtcprobe := TSRT
DT_CODE_gbaslot := TSGB
DT_CODE_gbasave := TSGS
DT_CODE_ssdma := TSSD
DT_CODE_ssgx := TSSG
DT_CODE_ssfilm := TSSF
DT_PAT_ssfilm := --pattern 0x20000:0x100000
DT_CODE_capstale := TSCS
DT_CODE_cheat := TSCH
DT_CODE_cheatoff := TSCH
DT_CODE_wifiram := TSWR
DT_CODE_mainfill := TSMF
DT_CODE_sndload := TSSL
DT_CODE_sssnd := TSSN
DT_CODE_dmaphase := TSDP
DT_CODE_blacksweep := TSBS
DT_CODE_swplock := TSSL
DT_CODE_cleardef := TSCD
DT_CODE_dmarules := TSDR
DT_CODE_dmads2 := TSD2
DT_PAT_cart   := --pattern 0x20000:0x10000
DT_CODE_pwroff := TSPO
DT_PAT_pwroff := --pattern 0x20000:0x10000

# DT_BIOS9=<your bios9.bin>: ROMs that start from the DS menu too (mknds.py --bios9: they hold the BIOS's logo). In a
# folder of its own (DT=build/ds-tests-menu), as make doesn't rebuild for it
DT_BIOS9  ?=

DT_CF     := -O2 -marm -ffreestanding -fno-builtin -nostdlib -fno-pic -mfloat-abi=soft \
             -fno-unwind-tables -fno-asynchronous-unwind-tables -Wall -Wextra -Wno-unused-parameter
DT_CF9    := --target=armv5te-none-eabi -mcpu=arm946e-s $(DT_CF)
DT_CF7    := --target=armv4t-none-eabi -mcpu=arm7tdmi $(DT_CF)
DT_COMMON := $(wildcard $(DT_SRC)/common/*.h) $(DT_SRC)/common/crt0.s $(DT_SRC)/common/ds.ld

.PHONY: ds-tests ds-tests-melonds
ds-tests: $(foreach r,$(DT_ROMS),$(DT)/$(r).nds $(DT)/$(r)_m7.nds)

$(DT)/font.c: tools/ds-tests/mkfont.py
	@mkdir -p $(DT)
	$(PYTHON) $< $@

# $(1) = rom, $(2) = variant suffix (w|m), $(3) = output name
define DT_ROM
$(DT)/$(3)/arm9.elf: $(DT_SRC)/$(1)/arm9.c $(DT_SRC)/common/con.c $(DT_SRC)/common/results.c $(DT)/font.c $(DT_COMMON)
	@mkdir -p $(DT)/$(3)
	$(CLANG) --target=armv5te-none-eabi -mcpu=arm946e-s -Wa,-defsym,ARM9=1 -c $(DT_SRC)/common/crt0.s -o $(DT)/$(3)/crt0_9.o
	$(CLANG) $(DT_CF9) -DA7BASE=$(DT_A7_$(2)) -c $(DT_SRC)/$(1)/arm9.c -o $(DT)/$(3)/arm9.o
	$(CLANG) $(DT_CF9) -c $(DT_SRC)/common/con.c -o $(DT)/$(3)/con.o
	$(CLANG) $(DT_CF9) -c $(DT_SRC)/common/results.c -o $(DT)/$(3)/results.o
	$(CLANG) $(DT_CF9) -c $(DT)/font.c -o $(DT)/$(3)/font.o
	$(LLD) -T $(DT_SRC)/common/ds.ld --defsym=__base=0x02000000 $(DT)/$(3)/crt0_9.o $(DT)/$(3)/arm9.o \
	    $(DT)/$(3)/con.o $(DT)/$(3)/results.o $(DT)/$(3)/font.o -o $$@

$(DT)/$(3)/arm7.elf: $(DT_SRC)/$(1)/arm7.c $(DT_COMMON)
	@mkdir -p $(DT)/$(3)
	$(CLANG) --target=armv4t-none-eabi -mcpu=arm7tdmi -c $(DT_SRC)/common/crt0.s -o $(DT)/$(3)/crt0_7.o
	$(CLANG) $(DT_CF7) -DA7BASE=$(DT_A7_$(2)) -c $(DT_SRC)/$(1)/arm7.c -o $(DT)/$(3)/arm7.o
	$(LLD) -T $(DT_SRC)/common/ds.ld --defsym=__base=$(DT_A7_$(2)) $(DT)/$(3)/crt0_7.o $(DT)/$(3)/arm7.o -o $$@

$(DT)/$(3).nds: $(DT)/$(3)/arm9.elf $(DT)/$(3)/arm7.elf tools/ds-tests/mknds.py
	$(OBJCOPY) -O binary $(DT)/$(3)/arm9.elf $(DT)/$(3)/arm9.bin
	$(OBJCOPY) -O binary $(DT)/$(3)/arm7.elf $(DT)/$(3)/arm7.bin
	$(PYTHON) tools/ds-tests/mknds.py $$@ --title $(1) --code $(DT_CODE_$(1)) \
	    --arm9 $(DT)/$(3)/arm9.bin --arm9-ram 0x02000000 \
	    --arm7 $(DT)/$(3)/arm7.bin --arm7-ram $(DT_A7_$(2)) $(DT_PAT_$(1)) $(if $(DT_BIOS9),--bios9 $(DT_BIOS9))
endef
$(foreach r,$(DT_ROMS),$(eval $(call DT_ROM,$(r),w,$(r))))
$(foreach r,$(DT_ROMS),$(eval $(call DT_ROM,$(r),m,$(r)_m7)))
# cheat: needs its cheat file and the core's CHEATS (docs/results/cheats-20261222), so not among ds-tests' ROMs
$(eval $(call DT_ROM,cheat,w,cheat))
$(eval $(call DT_ROM,cheatoff,w,cheatoff))
# blow: needs a button held (sim/pocket_ds/blow_core_test.py)
DT_CODE_blow  := TSBL
$(eval $(call DT_ROM,blow,w,blow))
# dssleep: needs the lid and a key (sim/ds/sleep.sh)
DT_CODE_dssleep := TSDZ
$(eval $(call DT_ROM,dssleep,w,dssleep))
# slot2: for people with a DS accessory (docs/results/slot2-real-20261229): shows it live, never ends
DT_CODE_slot2 := TSS2
DT_PAT_slot2  := --name "GBA Slot Detector"
$(eval $(call DT_ROM,slot2,w,slot2))

# Golden check in melonDS (census runner, tools/melonds-census/README.md):
# 120 frames per ROM, a screenshot every 30 frames, a savestate at frame 119
# whose main RAM tools/ds-tests/check.py decodes into the result block.
CENSUS   ?= $(HOME)/Git/NDS_Pocket/build/census-melonds/build/census
DS_BIOS  ?= $(HOME)/Git/NDS_Pocket/roms
ds-tests-melonds: ds-tests
	@for r in $(filter-out pwroff,$(DT_ROMS)); do for v in "" _m7; do \
	    $(PYTHON) tools/ds-tests/check.py --census $(CENSUS) --bios $(DS_BIOS) \
	        --rom $(DT)/$$r$$v.nds --out $(DT)/melonds/$$r$$v || exit 1; \
	done; done
