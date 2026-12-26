/*
** LuaJIT v3 selfhost seed M0a/M0b -- minimal standalone kernel ABI.
**
** This header is deliberately independent of LuaJIT's src/ headers and
** runtime.  A KState owns all kernel objects, allocation accounting and the
** explicit GC root chain (root frames plus temporary root scopes).
*/
#ifndef LJ3_KABI_H
#define LJ3_KABI_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct KState KState;
typedef struct KStr KStr;
typedef struct KTab KTab;
typedef struct KFunc KFunc;
typedef struct KCell KCell;
typedef struct KTuple KTuple;
typedef struct KFrame KFrame;

/* Value tags.  K_TAG_NIL == 0 so zero-initialised storage is always safe. */
typedef enum KTag {
  K_TAG_NIL = 0,
  K_TAG_FALSE = 1,
  K_TAG_TRUE = 2,
  K_TAG_NUM = 3,
  K_TAG_STR = 4,
  K_TAG_TAB = 5,
  K_TAG_FUNC = 6,  /* M0b guest closure (proto id + upvalue cells) */
  K_TAG_CELL = 7,  /* M0b mutable cell box for captured locals */
  K_TAG_TUPLE = 8  /* M0b multi-return value tuple */
} KTag;

typedef struct KVal {
  KTag tag;
  union {
    double num;
    KStr *str;
    KTab *tab;
    KFunc *func;
    KCell *cell;
    KTuple *tuple;
  } u;
} KVal;

/*
** Explicit root frame.  The caller owns the slot array (typically on the C
** stack); k_frame_enter fills it with nil values and links the frame into
** KState's root chain.  Every GC scans all slots of every active frame.
*/
struct KFrame {
  KVal *slots;
  size_t count;
  struct KFrame *prev;
  KState *state;
};

typedef struct KStats {
  uint64_t alloc_objects;
  uint64_t free_objects;
  uint64_t live_objects;
  uint64_t gc_collections;
  uint64_t gc_freed_objects;
  uint64_t heap_alloc_calls;
  uint64_t heap_realloc_calls;
  uint64_t heap_free_calls;
  uint64_t root_frames;
  uint64_t temp_roots;
  uint64_t live_bytes;
  uint64_t peak_live_bytes;
  uint64_t gc_threshold;
  int gc_stress;
} KStats;

/* --- Value constructors and basic predicates --------------------------- */

static inline KVal k_nil(void)
{
  KVal v;
  v.tag = K_TAG_NIL;
  v.u.num = 0.0;
  return v;
}

static inline KVal k_bool(int b)
{
  KVal v;
  v.tag = b ? K_TAG_TRUE : K_TAG_FALSE;
  v.u.num = 0.0;
  return v;
}

static inline KVal k_num(double n)
{
  KVal v;
  v.tag = K_TAG_NUM;
  v.u.num = n;
  return v;
}

static inline int k_is_nil(KVal v) { return v.tag == K_TAG_NIL; }
static inline int k_is_bool(KVal v)
{
  return v.tag == K_TAG_FALSE || v.tag == K_TAG_TRUE;
}
static inline int k_is_num(KVal v) { return v.tag == K_TAG_NUM; }
static inline int k_is_str(KVal v) { return v.tag == K_TAG_STR; }
static inline int k_is_tab(KVal v) { return v.tag == K_TAG_TAB; }
static inline int k_is_func(KVal v) { return v.tag == K_TAG_FUNC; }
static inline int k_is_cell(KVal v) { return v.tag == K_TAG_CELL; }
static inline int k_is_tuple(KVal v) { return v.tag == K_TAG_TUPLE; }
static inline int k_truthy(KVal v)
{
  return v.tag != K_TAG_NIL && v.tag != K_TAG_FALSE;
}
static inline double k_num_value(KVal v) { return v.u.num; }

/* --- State, allocation, GC and roots ------------------------------------ */

KState *k_state_new(void);
void k_state_free(KState *ks);

void k_state_set_gc_threshold(KState *ks, uint64_t threshold);
void k_state_set_gc_stress(KState *ks, int enabled);
void k_gc_collect(KState *ks);
void k_state_stats(const KState *ks, KStats *out);

void k_frame_enter(KState *ks, KFrame *frame, KVal *slots, size_t count);
void k_frame_leave(KState *ks, KFrame *frame);

size_t k_roots_mark(KState *ks);
void k_roots_push(KState *ks, KVal value);
void k_roots_set(KState *ks, size_t index, KVal value);
void k_roots_pop(KState *ks, size_t mark);

/* --- Kernel operations (raw, no metatables, no host runtime) ------------ */

KVal k_num_bits(uint64_t bits);

KVal k_str_new(KState *ks, const char *bytes, size_t len);
const char *k_str_data(KVal v, size_t *len_out);

KVal k_table_new(KState *ks);
KVal k_table_get(KState *ks, KVal tab, KVal key);
void k_table_set(KState *ks, KVal tab, KVal key, KVal val);

/* --- Generic VM value helpers (closures, cells, tuples) ---------------- */

KVal k_cell_new(KState *ks, KVal init);
KVal k_cell_get(KState *ks, KVal cell);
void k_cell_set(KState *ks, KVal cell, KVal value);

/* cells[0..nupvals-1] must be K_TAG_CELL values. */
KVal k_func_new(KState *ks, uint32_t proto, uint32_t nupvals,
                const KVal *cells);
uint32_t k_func_proto(KState *ks, KVal fn);
uint32_t k_func_nupvals(KState *ks, KVal fn);
KVal k_func_upval_cell(KState *ks, KVal fn, uint32_t index);

KVal k_tuple_new(KState *ks, uint32_t count, const KVal *vals);
uint32_t k_tuple_count(KState *ks, KVal tup);
KVal k_tuple_get(KState *ks, KVal tup, uint32_t index);

KVal k_add(KState *ks, KVal a, KVal b);
KVal k_sub(KState *ks, KVal a, KVal b);
KVal k_mul(KState *ks, KVal a, KVal b);
KVal k_div(KState *ks, KVal a, KVal b);
KVal k_mod(KState *ks, KVal a, KVal b);
KVal k_unm(KState *ks, KVal a);
KVal k_not(KState *ks, KVal a);
KVal k_len(KState *ks, KVal a);
KVal k_concat(KState *ks, KVal a, KVal b);
KVal k_eq(KState *ks, KVal a, KVal b);
KVal k_ne(KState *ks, KVal a, KVal b);
KVal k_lt(KState *ks, KVal a, KVal b);
KVal k_le(KState *ks, KVal a, KVal b);
KVal k_gt(KState *ks, KVal a, KVal b);
KVal k_ge(KState *ks, KVal a, KVal b);

void k_panic(KState *ks, const char *msg);

#ifdef __cplusplus
}
#endif

#endif /* LJ3_KABI_H */
