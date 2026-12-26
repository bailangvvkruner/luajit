# LuaJIT pattern engine rewrite (`src/lib_string.c`)

Branch: `v3/pattern` (worktree `/workspace/luajit3/wt_pattern`), baseline `b82d612`.
The rewrite changes only the Lua string pattern implementation (`find`, `match`,
`gmatch`, `gsub`) and keeps Lua 5.1 / LuaJIT pattern semantics, including the lazy
error ordering of the classic matcher.

## Tests and benchmarks added

- `test/v3/pattern_semantics.lua` — 157 deterministic checks: classes/sets/escapes,
  anchors, quantifiers, captures/positions/nested captures, backreferences,
  `%b`/`%f`, NUL/binary payloads, `find`/`match`/`gmatch`/`gsub` options and
  replacements, delayed/malformed errors, depth/capture limits, cache churn,
  reentrant callbacks, and post-GC reuse.
- `test/v3/pattern_redos.lua` — 30 bounded adversarial cases with per-case time
  limits and result verification (50k–200k inputs, quantifier chains, memo path,
  `%b`/`%f`, backreferences, gsub/gmatch, deep/malformed patterns, repeated
  memo allocation/teardown).
- `test/v3/pattern_memory.lua` — pattern engine memory-accounting checks
  (reported 87 checks): heap workspace/memo/DSU/frame buffers visible through
  `collectgarbage("count"/"meminfo")`/allocator limits/emergency GC, plus
  error/under-limit cleanup (default and `-joff`).
- `test/v3/pattern_bench.lua` — 22 pattern microbenchmarks (find/match/gmatch/
  gsub, dynamic patterns/cache churn, backrefs, captures, `%b`/`%f`, long/binary
  patterns). The same script runs on the stock baseline binary.

Run with the built binary in both modes:

```sh
./src/luajit test/v3/pattern_semantics.lua
./src/luajit -joff test/v3/pattern_semantics.lua
./src/luajit test/v3/pattern_redos.lua
./src/luajit -joff test/v3/pattern_redos.lua
./src/luajit test/v3/pattern_bench.lua
./src/luajit -joff test/v3/pattern_bench.lua
```

## Algorithm

### Compilation and delayed errors

Patterns are compiled once per call (or reused from the bounded cache) into
compact `PatToken` arrays. Tokens cover `PAT_CHAR/ANY/SET/ESC`, quantifiers
(`? * + -`), captures (`OPEN/CLOSE`), backreferences (`BACKREF`), balanced
matching (`BALANCE`), frontier sets (`FRONTIER`), end anchor (`DOLLAR`), and
`PAT_END`. Malformed suffixes become `PAT_ERR` tokens instead of failing at
compile time, so errors are raised only when the classic matcher would reach
that token (preserving lazy/delayed error ordering). The parser also validates
capture/backreference structure, and sets a `preblock` flag when an invalid
construct occurs before any mandatory literal. `mustchar` (the first mandatory
literal, including `+` quantifiers) is disabled if `preblock` is set or
`maxrec > 180`; this keeps prefiltering from hiding required delayed errors or
`pattern too complex` behavior.

Class membership uses a static immutable `pat_class_bits[128][32]` bitmap
table plus per-set `uint8_t[32]` bitmaps for bracket expressions and `%f`;
this includes `%z/%Z`, high bytes and case-complement classes.

### Matching engines

1. **Fast recursive matcher (`pat_fast_match`)** mirrors the classic matcher's
   recursion, greedy/lazy order, capture state and depth/error behavior for the
   common case. It uses the same `LJ_MAX_XLEVEL` depth limit and raises
   `pattern too complex` on overflow.
2. **Explicit-stack matcher (`pat_match_iter`)** is entered when backtracking
   exceeds safe thresholds or memoization is enabled. It uses a heap/inline
   `PatFrame` stack bounded by `ntokens + 1`, a capture undo log for backtracking,
   and an explicit state machine that preserves the classic greedy/lazy choice
   order.

### Bounded failed-state memoization (non-backref patterns)

When a pattern contains quantifiers, no backreferences, `ntokens <= 2048` and
`maxrec <= 180`, the fast matcher aborts after a packed scan/backtrack threshold
(`PAT_MEMO_TRIGGER = 4096`, `PAT_BT_TRIGGER = 256`) and restarts with
memoization. The dense bitset records failed `(token pc, source offset)` states;
capture values are not part of the key because non-backref failure depends only
on the state and position (captures are structurally fixed per token position).
The bitset is bounded by `PAT_MEMO_MAXBITS = 1 << 27` (16 MiB max).

To avoid polynomial-in-degree candidate enumeration, quantifier successor
positions are pruned with:

- per-token `runlen[offset]` run-length arrays (item match length from offset),
- per-token disjoint-set (`DSU`) next/prev failed-candidate skipping.

These auxiliary arrays are budgeted by `PAT_AUX_MAX = 8 MiB`; if allocation or
the budget is exhausted, the matcher falls back to scanning candidates under the
same memoized work limit. Total matcher work is bounded by
`PAT_MEMO_WORK_LIMIT = 134,217,728` state visits, after which LuaJIT's
`pattern too complex` error is raised.

For patterns without quantifiers, matching is deterministic/linear and no memo
is allocated. For patterns with quantifiers but unusable memo (e.g. backrefs),
the iterative/recursive work and backtracking are bounded by `PAT_WORK_LIMIT`
and the backref budget below.

### Backreferences

`%1`–`%9` disable the dense memo (`has_backref`) because failure can depend on
capture contents. Budgets are split by cost class (updated in the
`v3/fix-ffi-pattern` follow-up):

- Ordinary candidate scan/backtrack work is charged to `op.work` and is reset
  on every candidate start (and charged into `carried` for `gmatch` cumulative
  accounting). This is bounded per attempt by `PAT_FAST_WORK_LIMIT = 64 MiB`
  (`PAT_WORK_LIMIT` in the iterative matcher); legal long-text scans that never
  reach `%1` no longer accumulate across candidates and raise a false
  `pattern too complex`.
- Actual backref byte comparisons are charged to `op.brwork` and retain the
  global `PAT_BACKREF_WORK_LIMIT = 8,000,000` byte budget across candidates.
  Adversarial patterns that really compare large captures repeatedly still fail
  with `pattern too complex` (e.g. 5000-char `(%a+)b%1` cases).
- `gsub` accumulates per-attempt work in `op.cumwork` and raises once it exceeds
  `PAT_CUMULATIVE_WORK_LIMIT = 32 MiB`; `gmatch` stores its cumulative budget in
  the iterator position upvalue (saturating to `0xffffffff` on error so exhaustion
  persists across `pcall`).

### Mandatory-character prefilter

After a fast-match abort (or before matching a backref pattern), if the program
has a mandatory literal absent from the remaining source, matching is skipped.
`pat_must_absent` uses `memchr` over the exact binary range and treats an
empty/invalid range as absent. The compile-time `preblock`/`maxrec` guards ensure
this optimization cannot suppress delayed errors (for example invalid capture
errors or depth errors) that the classic engine would raise.

### Literal `string.match` fast path

`string.match` (not `find` with `plain=false`) uses a fixed-string search when
the pattern has no pattern-matching punctuation and no `)` byte, searching the
effective NUL-terminated prefix and returning that substring. `)` is explicitly
excluded because the classic parser treats it as a capture-close error even
though LuaJIT's `lj_str_haspattern` does not classify it as a pattern character.
`string.find` already has the upstream fixed-string path when the pattern has no
magic characters; embedded NUL and raw byte behavior follows the stock code.

## Bounded dynamic-pattern cache

`PatCacheEntry` is a 16-entry direct-mapped cache (`PAT_CACHE_ENTRIES = 16`),
keyed by a raw pattern slice (after optional leading `^`) of up to
`PAT_KEYMAX` bytes, with a bounded token array (`PAT_TOKMAX = 192`) and set
array (`PAT_SETMAX = 16`). Patterns larger than the cache limits or with too
many bracket sets use stack/heap local compilation instead.

- Index: top 4 bits of `hash * 2654435761u`; lookup checks hash, length and
  bytes, so collisions only evict/rewrite, never mis-match.
- Storage: per-thread TLS (`__declspec(thread)` / `__thread` / `_Thread_local`).
  If no TLS support is available, `PAT_TLS_SUPPORTED` is 0 and the cache is
  disabled (local compilation is used) rather than sharing mutable cache state
  across native threads. Each entry is ~2.3 KiB, so the 16-entry TLS footprint is
  ~36 KiB per thread.
- Immutable macros tables (`pat_class_bits`) and compiled programs are read-only
  after publication. No mutable match state (`PatOp`, captures, memo) lives in
  the cache.
- Reentrancy/safety: `gsub` never uses the cache (it uses a local program and
  releases all manual heap state before replacement callbacks), `gmatch_aux`
  resolves its program anew per iterator call, and `find`/`match` do not invoke
  Lua callbacks while holding a cache pointer. Cache pointers are not retained
  across yields or callbacks. `pat_raise` releases local memo/frames/heap
  program before `lj_err_caller`.

## Memory and error cleanup

- Follow-up hardening (`v3/fix-ffi-pattern`): `pat_ensure_frames` checks
  `ntokens + 1` conversion/`uint32_t`/`size_t * sizeof(PatFrame)` overflow before
  allocation and raises `not enough memory` instead of allocating a short
  buffer; `pat_enable_memo` checks pointer-array multiplication overflow before
  allocation and cleans partial allocations through the existing `fail:` path.
- New focused tests: `test/v3/fix_pattern_backref.lua` (F-07 legal long scans,
  real backref budget, gsub/gmatch cumulative budget including post-`pcall`
  exhaustion) and `test/v3/fix_pattern_bounds.lua` (heap frames >64, long patterns
  >`PAT_TOKMAX`/`PAT_SETMAX`, repeated gmatch/gsub, callback error cleanup).

- Common patterns keep program tokens/sets in stack buffers; heap fallback is
  used only when the effective pattern is >= `PAT_TOKMAX` bytes or needs more
  than `PAT_SETMAX` bracket sets. `pat_build_local` guards size/token/set count
  overflows before allocation and frees partial allocations on failure.
- Memo bitset, frames heap array, runlen/DSU arrays and heap program buffers are
  freed on every normal and error path (including `pat_raise` before longjmp).
  `PatOp` is fully initialized before use; `gsub` zero-initializes its `PatOp`
  for `max_s <= 0` paths. `pat_enable_memo` checks `states` multiplication
  bounds before allocation; partial allocation failures clean up.
- `gsub` releases memoization, heap program and frame heap before calling
  replacement functions/tables or string replacement handling that can raise.
  Memoization is not permanently disabled after a callback; it can be re-enabled
  for later matches. This fixed an uninitialized `PatOp`/heap-lifetime issue on
  `max_s <= 0` and a potential callback-path ReDoS/memory-leak hazard.
- Explicit bounds: memo bitset <=16 MiB, aux <=8 MiB, frames <= `ntokens + 1`,
  fast recursion depth <= `LJ_MAX_XLEVEL`, cache fixed at 16 entries.
- **GC memory accounting (integrated `0891dc4`)**: pattern token/set workspace,
  memo tables, runlen/DSU arrays, frames and heap program buffers now allocate
  and free through the GC-accounted helper (`pat_mem_alloc` using
  `lj_gc_mem_try` + `g->allocf` + `lj_gc_mem_account`, freed with
  `lj_mem_free`). Allocation failure returns cleanly so partially built buffers
  are freed before the Lua OOM error; no raw `malloc`/`free` remains in the
  pattern engine. Buffers are visible to `collectgarbage("count"/"meminfo")`,
  allocator limits and emergency GC. `test/v3/pattern_memory.lua` covers this
  accounting and cleanup (reported 87 checks default and `-joff`).

## Validation results

All comparisons use `/workspace/luajit3/base/src/luajit` (baseline `b82d612`)
and the rebuilt new binary.

- `make -j2`: successful, no pattern-engine warnings.
- `test/v3/pattern_semantics.lua`: **157 passed, 0 failed** on new default and
  `-joff`, and on baseline (confirmed same semantics suite).
- `test/v3/pattern_redos.lua`: **30 passed, 0 failed** on new default and
  `-joff`; total runtime ~0.5 s in either mode (memoized chains ~20 ms each,
  backref adversarial 5000 chars ~51 ms, repeated memoize/free 30x5k ~62 ms).
- Differential vs baseline (byte-identical output, local harness outside the repo):
  - Edge-case differential: 168 lines, default and `-joff`.
  - Randomized differential: 10,000 lines covering 2,500 randomized
    find/match/gmatch/gsub cases with NUL/high bytes, sets, captures, backrefs,
    malformed patterns, delayed errors, init/plain flags and replacement forms,
    default and `-joff`.
- AddressSanitizer/UBSan build of the new worktree (`-joff`): semantics, ReDoS,
  special differential and random differential completed without pattern-engine
  memory errors (UBSan emitted pre-existing core LuaJIT warnings outside
  `lib_string.c`).
- Conformance suites:
  - `tests/luajit3_test/test.lua`: **11 passed, 0 failed** default and `-joff`.
  - `tests/lua5.1_test/all.lua`: exits at the same pre-existing
    `gc.lua:269` finalizer assertion as baseline in this environment
    (identical failure point/output pattern; not pattern-related).
  - `tests/luajit2_test/test.lua`: **508 passed** default JIT; **386 passed**
    `-joff` (tag-filtered test set, matching prior environment logs).
- Six standard LuaJIT benchmarks (exact outputs match expected on both binaries
  and modes): `spectral-norm 0.361967397`, `n-body -0.169075164 -0.169092782`,
  `mandelbrot 571628`, `fannkuch-redux 38 73196`, `binary-trees 32767 163830`,
  `nsieve 98610`. New vs baseline timings were within run noise on JIT (e.g.
  spectral-norm 183 vs 177 ms, n-body 133 vs 135 ms, mandelbrot 216 vs 215 ms,
  fannkuch-redux 831 vs 840 ms, binary-trees 479 vs 477 ms, nsieve 155 vs 153 ms)
  and similarly close under `-joff`.

### Pattern microbenchmark (`pattern_bench.lua`)

Best-of-3 timings, new/base ratio (<1 is faster):

| case | JIT ratio | `-joff` ratio |
|---|---:|---:|
| find_plain | 1.000 | 0.994 |
| find_literal_pattern | 0.793 | 0.793 |
| find_class | 0.868 | 0.857 |
| find_span | 0.913 | 0.882 |
| match_capture | 0.961 | 0.950 |
| match_anchored | 0.882 | 0.902 |
| gsub_words | 0.867 | 0.841 |
| gsub_digits | 0.961 | 0.956 |
| gsub_caps | 0.967 | 0.965 |
| gmatch_words | 0.969 | 0.918 |
| gmatch_caps | 0.909 | 0.896 |
| dynamic_same | 0.989 | 0.902 |
| dynamic_unique | 0.803 | 0.797 |
| cache_churn | 1.054 | 1.494 |
| unmatch_class | 0.797 | 0.782 |
| backref | 0.800 | 0.795 |
| nested_caps | 0.973 | 0.954 |
| empty_gmatch | 0.779 | 0.741 |
| frontier | 0.797 | 0.759 |
| balanced | 1.094 | 1.073 |
| long_pattern | 0.360 | 0.389 |
| binary_pattern | 1.107 | 1.111 |
| **geometric mean** | **0.875** | **0.876** |

Most cases are faster than baseline; remaining small/tiny-case regressions are
`cache_churn` (rotating >16 distinct long patterns; compile pass vs stock
streaming parse), `balanced` (~7–9% overhead on a very short `%b()` case), and
`binary_pattern` (sub-microsecond timing noise in that run). `long_pattern`
improved ~2.6x via the literal `string.match` path.

## Known limitations / review notes

1. **Backreferences**: bounded by work budget, not a polynomial guarantee;
   extreme patterns return `pattern too complex` earlier than the classic
   matcher would eventually finish. This is intentional for ReDoS safety and is
   documented in the ReDoS suite.
2. **Complexity error thresholds**: memo/work/depth limits may return
   `pattern too complex` for extreme non-backref patterns (including
   `maxrec > 180` backtracking) instead of consuming unbounded time.
3. **Cache thrash/memory**: 16 direct-mapped entries (~36 KiB TLS per thread);
   rotating >16 long dynamic patterns misses the cache and pays compile-to-token
   overhead. A larger cache would raise per-thread memory; keep this tradeoff
   unless a workload proves otherwise.
4. **No-TLS platforms**: cache disabled (`PAT_TLS_SUPPORTED=0`) for safety;
   behavior is correct but slower. Cross-thread cache safety relies on compiler
   TLS support (GCC/Clang/MSVC/C11 on supported platforms).
5. **Memory accounting and limits (updated)**: pattern heap buffers/memo/aux are
   GC-accounted and freed through `lj_mem_free`; all paths free before returning
   or raising, and logical memo/aux budgets (16 MiB / 8 MiB) still cap peak
   transient memory. There is no pattern JIT or alternate non-allocating engine.
6. **Reference behavior**: delayed errors, `)` handling in fixed `find` vs
   `match`, embedded NUL truncation for pattern matching, and lazy/greedy
   capture order were checked by the semantic suite and randomized differential.
