/*
** 32-bit/soft-float SPLIT pass.
** Removed in experimental v3 platform baseline Stage B: the only supported
** targets (x64 GC64 and arm64) use native 64-bit integer/floating-point
** operations and never need split IR. Kept as an empty translation unit so
** existing build lists remain valid; lj_iropt.h maps lj_opt_split() to a no-op.
*/
#include "lj_obj.h"
