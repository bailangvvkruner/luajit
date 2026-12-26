/*
** LuaJIT v3 selfhost seed M0a/M0b -- kernel-internal definitions.
** Not part of the public kernel ABI; only the v3/kernel C files include it.
*/
#ifndef LJ3_KINTERNAL_H
#define LJ3_KINTERNAL_H

#include "kabi.h"

#define K_MAX_TEMP_ROOTS 256u

typedef enum KObjKind {
  K_OBJ_STR = 0,
  K_OBJ_TAB = 1,
  K_OBJ_FUNC = 2,
  K_OBJ_CELL = 3,
  K_OBJ_TUPLE = 4
} KObjKind;

typedef struct KObj KObj;

/* Common GC object header.  All objects are linked in KState.objects. */
struct KObj {
  KObj *next;
  size_t mem;          /* total heap bytes accounted for this object/payload */
  uint32_t kind;
  uint8_t marked;
};

struct KStr {
  KObj obj;
  size_t len;
  uint32_t hash;
  char data[];         /* len bytes followed by a NUL byte */
};

typedef struct KEntry {
  KVal key;
  KVal val;
  uint8_t used;
} KEntry;

struct KTab {
  KObj obj;
  KVal *array;         /* array[i-1] is the value for positive integer key i */
  uint32_t acap;
  KEntry *hash;        /* open-addressed string-key table, power-of-two cap */
  uint32_t hcap;
  uint32_t hused;
};

struct KCell {
  KObj obj;
  KVal value;
};

struct KFunc {
  KObj obj;
  uint32_t proto;      /* guest program proto id */
  uint32_t nupvals;
  KVal upvals[];       /* K_TAG_CELL values captured by this closure */
};

struct KTuple {
  KObj obj;
  uint32_t count;
  KVal vals[];         /* multi-return values, index 0..count-1 */
};

struct KState {
  KObj *objects;
  KFrame *frame;
  uint64_t live_bytes;
  uint64_t peak_live_bytes;
  uint64_t live_objects;
  uint64_t alloc_objects;
  uint64_t free_objects;
  uint64_t gc_collections;
  uint64_t gc_freed_objects;
  uint64_t heap_alloc_calls;
  uint64_t heap_realloc_calls;
  uint64_t heap_free_calls;
  uint64_t gc_threshold;
  int gc_adaptive;
  int gc_stress;
  int gc_enabled;
  KVal temp_roots[K_MAX_TEMP_ROOTS];
  size_t temp_root_count;
  KObj **gray;
  size_t gray_len;
  size_t gray_cap;
};

/* Raw heap wrappers with accounting and deterministic failure handling. */
void *k_raw_alloc(KState *ks, size_t size);
void *k_raw_realloc(KState *ks, void *ptr, size_t size);
void k_raw_free(KState *ks, void *ptr);

/* GC internals. */
void k_gc_maybe(KState *ks);
void k_gc_mark_val(KState *ks, KVal value);
void k_gc_mark_obj(KState *ks, KObj *obj);
KObj *k_obj_alloc(KState *ks, uint32_t kind, size_t total_size);

/* String helpers. */
uint32_t k_str_hash_bytes(const char *bytes, size_t len);
int k_str_equal(const KStr *a, const KStr *b);
KVal k_str_concat_parts(KState *ks, KStr *a, KStr *b);

/* Table destruction helper used by GC sweep / state teardown. */
void k_tab_free_payload(KState *ks, KTab *tab);

#endif /* LJ3_KINTERNAL_H */
