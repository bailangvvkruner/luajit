# LuaJIT v3 selfhost seed M0a -- standalone kernel/seed Makefile.
#
# This Makefile never touches src/ and never links host LuaJIT/liblua.  It
# compiles the owned kernel C files, the generated guest execution C and the
# standalone CLI with the system C compiler.
#
# Run from v3/seed (or use: make -C v3/seed):
#   make                 # regenerate generated_seed.c via host LuaJIT, then C build
#   make REGEN=0         # C-only build from an existing generated_seed.c
#   make clean
#
# Host LuaJIT is a build-time generator prerequisite only.  Override LUAJIT=
# if the host binary is not at ../../src/luajit.  Examples of sanitizer/C-only
# builds live in v3/scripts/seed_build.sh.

.DEFAULT_GOAL := all

CC ?= cc
LUAJIT ?= ../../src/luajit
BIN ?= lj3_seed
REGEN ?= 1

CFLAGS ?= -O2 -std=c99 -Wall -Wextra -Werror -pedantic -fno-ident
CPPFLAGS ?= -I../kernel -I.
LDFLAGS ?=
LDLIBS ?=

GEN := generated_seed.c
SRC := $(GEN) seed_main.c \
       ../kernel/kstate.c ../kernel/kstr.c ../kernel/ktab.c ../kernel/kops.c
HDR := ../kernel/kabi.h ../kernel/kinternal.h
GEN_DEPS := guest.lua ssa2c.lua \
            ../selfhost/opcodes.lua ../selfhost/compiler.lua ../selfhost/ir.lua

ifeq ($(REGEN),1)
$(GEN): $(GEN_DEPS)
	rm -f $@ $@.tmp $(BIN) lj3_seed lj3_seed_asan
	$(LUAJIT) ssa2c.lua guest.lua $@
endif

.PHONY: all clean
all: $(BIN)

$(BIN): $(SRC) $(HDR)
	$(CC) $(CPPFLAGS) $(CFLAGS) $(SRC) $(LDFLAGS) $(LDLIBS) -o $@

clean:
	rm -f $(BIN) lj3_seed lj3_seed_asan generated_seed.c generated_seed.c.tmp \
	      *.o ../kernel/*.o
