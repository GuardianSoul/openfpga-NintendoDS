# Sound engine (docs/sound.md): Verilator model diffed against melonDS's SPU on
# synthetic tests, random register traffic and census traces.
#   make test-sound                                  synthetic + 20 fuzz seeds
#   make test-sound SND_ARGS='--trace build/census/spu/mkds.spu'
TOOLS      ?= build/tools/oss-cad-suite/bin
VERILATOR  ?= $(TOOLS)/verilator
MELONDS    ?= references/melonDS
# SND_NM=1: sound.sv NM, a channel below main RAM is silent (R125): the bus gives a mirror there, the test's reference zeros
# SND_RUN1=1: sound.sv RUN1, the run state in one M10K
# SND_MUT=NAME: one of sound.sv's ifdef mutants, in its own build
SND_BUILD  := build/sound$(if $(SND_DS_CAPTURE),-ds)$(if $(SND_HOLD),-hold$(SND_HOLD))$(if $(SND_SHORT),-short)$(if $(SND_LAST),-last)$(if $(SND_BUSYRAM),-br)$(if $(SND_TM),-tm$(SND_TM))$(if $(SND_NM),-nm)$(if $(SND_RUN1),-run1)$(if $(SND_MUT),-$(SND_MUT))
SND_RTL    := rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv rtl/sound/sound_ram.sv rtl/sound/sound.sv
SND_SIM    := sim/sound/tb_sound.cpp sim/sound/golden_snd.cpp
SND_GOLD   := $(addprefix $(SND_BUILD)/golden/,SPU.cpp SPU.h types.h blip-buf/blip_buf.c blip-buf/blip_buf.h)
SND_TB     := $(SND_BUILD)/obj/Vsound
SND_ARGS   ?=
SND_VFLAGS := --cc --exe --build -j 8 -O3 --x-assign fast --x-initial fast \
              -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL --top-module sound $(if $(SND_DS_CAPTURE),-GCAP_DS=1) $(if $(SND_HOLD),-GHOLD_DS=$(SND_HOLD)) $(if $(SND_SHORT),-GSHORT_DS=1) $(if $(SND_LAST),-GLAST_DS=1) $(if $(SND_BUSYRAM),-GBUSY_RAM=1) $(if $(SND_PANW0),-GPAN_W0=1) $(if $(SND_TM),-GTM=$(SND_TM)) $(if $(SND_NM),-GNM=1) $(if $(SND_RUN1),-GRUN1=1) $(if $(SND_MUT),+define+$(SND_MUT))

.PHONY: test-sound

# melonDS's SPU is compiled unmodified, copied next to nothing but itself so
# that its quoted includes resolve to sim/sound/melonds_shim.
$(SND_BUILD)/golden/%: $(MELONDS)/src/%
	@mkdir -p $(dir $@)
	cp $< $@

# the golden is melonDS with the DS-verified sound rules (AGENTS.md: the DS
# is ground truth; tools/melonds-census/ds-rules-spu.patch, the census
# build's too). SND_STOCK=1 compiles them out.
$(SND_BUILD)/golden/SPU.cpp: $(MELONDS)/src/SPU.cpp tools/melonds-census/ds-rules-spu.patch tools/melonds-census/ds-rules-spu-hold.patch tools/melonds-census/ds-rules-spu-dstrip.patch
	@mkdir -p $(dir $@)
	cp $< $@
	patch -s -p2 -d $(dir $@) < tools/melonds-census/ds-rules-spu.patch
	patch -s -l -p2 -d $(dir $@) < tools/melonds-census/ds-rules-spu-capsrc.patch
	patch -s -p2 -d $(dir $@) < tools/melonds-census/ds-rules-spu-hold.patch
	patch -s -p2 -d $(dir $@) < tools/melonds-census/ds-rules-spu-dstrip.patch
# The capture's rounding follows melonDS since R258/R260 were relaxed
# (plan-next 18) with CAP_DS 0, so neither capture rule is defined: SND_DS_CAPTURE=1
# compiles the DS's in, the source tap (R196, R297) with them, and sets the RTL's CAP_DS.
# SND_HOLD=1: SOUNDxCNT bit 15 as the DS's (R416), 2: any stop, with its volume (the DS's whole rule), with or without SND_DS_CAPTURE.
# SND_SHORT=1: a PCM loop of 1 to 3 words plays (R423); SND_LAST=1: a one-shot's last sample after busy went off (R424). SND_BUSYRAM=1: the RTL's BUSY_RAM.
SND_RULES  := $(if $(SND_STOCK),-DMELONDS_STOCK,$(if $(SND_DS_CAPTURE),-DDS_RULE_SPU_CAPTURE -DDS_RULE_SPU_CAP8 -DDS_RULE_SPU_CAPSRC,)$(if $(SND_HOLD), -DDS_RULE_SPU_HOLD=$(SND_HOLD))$(if $(SND_SHORT), -DDS_RULE_SPU_SHORT)$(if $(SND_LAST), -DDS_RULE_SPU_LAST))

$(SND_TB): $(SND_RTL) $(SND_SIM) $(SND_GOLD) sim/sound/spu_trace.h sim/sound/golden_snd.h \
           $(wildcard sim/sound/melonds_shim/*.h) sim/sound/sound.mk
	@mkdir -p $(SND_BUILD)/obj
	$(VERILATOR) $(SND_VFLAGS) --Mdir $(SND_BUILD)/obj \
	  -CFLAGS "-std=c++20 -O2 $(if $(SND_BUSYRAM),-DSND_LANE9) $(if $(SND_NM),-DSND_NM) $(if $(SND_RUN1),-DSND_RUN1) $(SND_RULES) -I$(abspath sim/sound) -I$(abspath sim/sound/melonds_shim) -I$(abspath $(SND_BUILD)/golden)" \
	  $(SND_RTL) $(abspath $(SND_SIM)) $(abspath $(SND_BUILD)/golden/SPU.cpp) $(abspath $(SND_BUILD)/golden/blip-buf/blip_buf.c) \
	  >$(SND_BUILD)/verilator.log 2>&1 || { tail -40 $(SND_BUILD)/verilator.log; exit 1; }

test-sound: $(SND_TB)
	$(SND_TB) $(SND_ARGS)
