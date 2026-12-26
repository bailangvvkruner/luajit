# M0a specialized seed snapshot (archived)

These files are the M0a **guest-specialized generated-CFG** implementation
from base commit `e6e9477` (before M0b).  They are archived here for
compatibility/reference only; the default build route (`v3/seed/Makefile`,
`v3/scripts/seed_build.sh`, `v3/scripts/seed_check.sh`, `v3/seed/lj3_seed`)
is now the M0b generic VM engine + guest data (see
`v3/docs/SELFHOST_SEED_M0B.md`).

The verifier-owned M0a files under `v3/seed/verify/` and the M0a proof doc
`v3/docs/SELFHOST_SEED_M0_PROOF.md` were not modified.  M0a's independent
verification record applies to the M0a snapshot commit `e6e9477`; its
`ssa2c.lua` historically emitted per-guest `goto B` CFG code, which M0b
intentionally replaces with data-only guest tables.

Historical invocation from the repository root (new kernel ABI remains
source-compatible with the old generated specialized C):

```sh
./src/luajit v3/seed/m0a_legacy/ssa2c.lua \
  v3/seed/m0a_legacy/guest.lua /tmp/generated_seed_m0a.c
cc -O2 -std=c99 -Wall -Wextra -Werror -pedantic -fno-ident \
  -I v3/kernel -I v3/seed/m0a_legacy \
  /tmp/generated_seed_m0a.c v3/seed/m0a_legacy/seed_main.c \
  v3/kernel/kstate.c v3/kernel/kstr.c v3/kernel/ktab.c \
  v3/kernel/kops.c v3/kernel/kfunc.c -o /tmp/lj3_seed_m0a
/tmp/lj3_seed_m0a 17
```
