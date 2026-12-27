# LuaJIT v3 selfhost seed M0b/M0c -- generic VM engine + guest data Makefile.
#
# This Makefile never touches src/ and never links host LuaJIT/liblua.  It
# compiles the owned kernel C files, the generic VM engine, the generated
# guest data tables and the standalone CLI with the system C compiler.
#
# Run from v3/seed (or use: make -C v3/seed):
#   make                         # regenerate generated_guest.c via host LuaJIT
#   make REGEN=0                 # C-only build from existing generated_guest.c
#   make GUEST=guest_alt.lua REGEN=1  # alternate guest data, same engine
#   make REGEN=1 PROG=generated_guest.vmprog  # also emit M0c binary program
#   make clean
#
# Host LuaJIT is a build-time generator prerequisite only.  Override LUAJIT=
# if the host binary is not at ../../src/luajit.  High-level build/check
# wrappers live in v3/scripts/seed_build.sh and v3/scripts/seed_check.sh.

.DEFAULT_GOAL := all

CC ?= cc
LUAJIT ?= ../../src/luajit
BIN ?= lj3_seed
REGEN ?= 1
GUEST ?= guest.lua
GEN ?= generated_guest.c
GEN_SCRIPT ?= ssa2c.lua
PROG ?=

CFLAGS ?= -O2 -std=c99 -Wall -Wextra -Werror -pedantic -fno-ident
CPPFLAGS ?= -I../kernel -I.
LDFLAGS ?=
LDLIBS ?=

SRC := $(GEN) seed_main.c vm_engine.c vm_loader.c \
       ../kernel/kstate.c ../kernel/kstr.c ../kernel/ktab.c \
       ../kernel/kops.c ../kernel/kfunc.c
HDR := ../kernel/kabi.h ../kernel/kinternal.h vm_guest.h vm_engine.h \
       vm_loader.h
GEN_DEPS := $(GUEST) $(GEN_SCRIPT) \
            ../selfhost/opcodes.lua ../selfhost/compiler.lua ../selfhost/ir.lua

ifeq ($(REGEN),1)
$(GEN): $(GEN_DEPS)
	rm -f $@ $@.tmp $(BIN) lj3_seed lj3_seed_asan $(if $(PROG),$(PROG) $(PROG).tmp)
	$(LUAJIT) $(GEN_SCRIPT) $(GUEST) $@ $(if $(PROG),--prog $(PROG))
endif

.PHONY: all clean
all: $(BIN)

$(BIN): $(SRC) $(HDR)
	$(CC) $(CPPFLAGS) $(CFLAGS) $(SRC) $(LDFLAGS) $(LDLIBS) -o $@

clean:
	rm -f $(BIN) lj3_seed lj3_seed_asan generated_guest.c \
	      generated_guest.c.tmp generated_guest.vmprog \
	      generated_guest.vmprog.tmp generated_seed.c generated_seed.c.tmp \
	      *.o ../kernel/*.o
