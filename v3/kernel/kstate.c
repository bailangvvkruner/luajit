/*
** LuaJIT v3 selfhost seed M0a/M0b -- kernel state, allocator, GC and roots.
**
** The kernel owns a small mark-sweep heap over KStr/KTab objects.  Collection
** is stop-the-world at explicit allocation safepoints.  Roots are exactly:
**   1. every active KFrame slot array (linked through KFrame.prev), and
**   2. the temporary root scope stack (k_roots_mark/push/set/pop).
** No host LuaJIT objects, headers or GC hooks are involved.
*/
#include "kinternal.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void k_oom(KState *ks)
{
  k_panic(ks, "out of memory");
}

void k_panic(KState *ks, const char *msg)
{
  (void)ks;
  fprintf(stderr, "lj3_seed: kernel error: %s\n", msg ? msg : "?");
  exit(2);
}

void *k_raw_alloc(KState *ks, size_t size)
{
  void *p;
  if (size == 0) size = 1;
  p = malloc(size);
  if (p == NULL) k_oom(ks);
  ks->heap_alloc_calls++;
  return p;
}

void *k_raw_realloc(KState *ks, void *ptr, size_t size)
{
  void *p;
  if (size == 0) size = 1;
  p = realloc(ptr, size);
  if (p == NULL) k_oom(ks);
  ks->heap_realloc_calls++;
  return p;
}

void k_raw_free(KState *ks, void *ptr)
{
  if (ptr != NULL) {
    free(ptr);
    ks->heap_free_calls++;
  }
}

static void k_gc_push(KState *ks, KObj *obj)
{
  if (obj == NULL || obj->marked) return;
  obj->marked = 1;
  if (ks->gray_len == ks->gray_cap) {
    size_t newcap = ks->gray_cap ? ks->gray_cap * 2 : 64;
    KObj **ng;
    if (newcap < ks->gray_cap || newcap > SIZE_MAX / sizeof(KObj *))
      k_panic(ks, "GC mark stack overflow");
    if (ks->gray == NULL)
      ng = (KObj **)k_raw_alloc(ks, newcap * sizeof(KObj *));
    else
      ng = (KObj **)k_raw_realloc(ks, ks->gray,
                                  newcap * sizeof(KObj *));
    ks->gray = ng;
    ks->gray_cap = newcap;
  }
  ks->gray[ks->gray_len++] = obj;
}

void k_gc_mark_val(KState *ks, KVal value)
{
  switch (value.tag) {
  case K_TAG_STR:
    k_gc_push(ks, &value.u.str->obj);
    break;
  case K_TAG_TAB:
    k_gc_push(ks, &value.u.tab->obj);
    break;
  case K_TAG_FUNC:
    k_gc_push(ks, &value.u.func->obj);
    break;
  case K_TAG_CELL:
    k_gc_push(ks, &value.u.cell->obj);
    break;
  case K_TAG_TUPLE:
    k_gc_push(ks, &value.u.tuple->obj);
    break;
  default:
    break;
  }
}

void k_gc_mark_obj(KState *ks, KObj *obj)
{
  k_gc_push(ks, obj);
}

static void k_gc_drain(KState *ks)
{
  while (ks->gray_len > 0) {
    KObj *obj = ks->gray[--ks->gray_len];
    if (obj->kind == K_OBJ_TAB) {
      KTab *tab = (KTab *)obj;
      uint32_t i;
      for (i = 0; i < tab->acap; i++)
        k_gc_mark_val(ks, tab->array[i]);
      for (i = 0; i < tab->hcap; i++) {
        if (tab->hash[i].used) {
          k_gc_mark_val(ks, tab->hash[i].key);
          k_gc_mark_val(ks, tab->hash[i].val);
        }
      }
    } else if (obj->kind == K_OBJ_CELL) {
      k_gc_mark_val(ks, ((KCell *)obj)->value);
    } else if (obj->kind == K_OBJ_FUNC) {
      KFunc *fn = (KFunc *)obj;
      uint32_t i;
      for (i = 0; i < fn->nupvals; i++)
        k_gc_mark_val(ks, fn->upvals[i]);
    } else if (obj->kind == K_OBJ_TUPLE) {
      KTuple *tup = (KTuple *)obj;
      uint32_t i;
      for (i = 0; i < tup->count; i++)
        k_gc_mark_val(ks, tup->vals[i]);
    }
  }
}

void k_gc_collect(KState *ks)
{
  KFrame *frame;
  KObj **link;
  size_t i;

  ks->gc_collections++;
  ks->gray_len = 0;

  for (frame = ks->frame; frame != NULL; frame = frame->prev) {
    for (i = 0; i < frame->count; i++)
      k_gc_mark_val(ks, frame->slots[i]);
  }
  for (i = 0; i < ks->temp_root_count; i++)
    k_gc_mark_val(ks, ks->temp_roots[i]);
  k_gc_drain(ks);

  link = &ks->objects;
  while (*link != NULL) {
    KObj *obj = *link;
    if (!obj->marked) {
      uint64_t mem = (uint64_t)obj->mem;
      *link = obj->next;
      if (obj->kind == K_OBJ_TAB)
        k_tab_free_payload(ks, (KTab *)obj);
      k_raw_free(ks, obj);
      ks->live_bytes -= mem;
      ks->live_objects--;
      ks->free_objects++;
      ks->gc_freed_objects++;
    } else {
      obj->marked = 0;
      link = &obj->next;
    }
  }

  if (ks->gc_adaptive && !ks->gc_stress) {
    uint64_t next = ks->live_bytes + ks->live_bytes / 2 + 4096;
    if (next < 32768)
      next = 32768;
    ks->gc_threshold = next;
  }
}

void k_gc_maybe(KState *ks)
{
  if (!ks->gc_enabled) return;
  if (ks->gc_stress || ks->live_bytes > ks->gc_threshold)
    k_gc_collect(ks);
}

KObj *k_obj_alloc(KState *ks, uint32_t kind, size_t total_size)
{
  void *p;
  KObj *obj;

  if (total_size < sizeof(KObj))
    k_panic(ks, "invalid kernel object size");
  k_gc_maybe(ks);

  p = k_raw_alloc(ks, total_size);
  memset(p, 0, total_size);
  obj = (KObj *)p;
  obj->next = ks->objects;
  obj->mem = total_size;
  obj->kind = kind;
  obj->marked = 0;
  ks->objects = obj;
  ks->live_bytes += (uint64_t)total_size;
  if (ks->live_bytes > ks->peak_live_bytes)
    ks->peak_live_bytes = ks->live_bytes;
  ks->live_objects++;
  ks->alloc_objects++;
  return obj;
}

KState *k_state_new(void)
{
  KState *ks = (KState *)calloc(1, sizeof(KState));
  size_t i;
  if (ks == NULL) return NULL;
  for (i = 0; i < K_MAX_TEMP_ROOTS; i++)
    ks->temp_roots[i] = k_nil();
  ks->gc_threshold = 32768;
  ks->gc_adaptive = 1;
  ks->gc_enabled = 1;
  return ks;
}

void k_state_free(KState *ks)
{
  KObj *obj;
  if (ks == NULL) return;
  obj = ks->objects;
  while (obj != NULL) {
    KObj *next = obj->next;
    if (obj->kind == K_OBJ_TAB)
      k_tab_free_payload(ks, (KTab *)obj);
    k_raw_free(ks, obj);
    obj = next;
  }
  ks->objects = NULL;
  if (ks->gray != NULL)
    k_raw_free(ks, ks->gray);
  ks->gray = NULL;
  ks->live_objects = 0;
  ks->live_bytes = 0;
  free(ks);
}

void k_state_set_gc_threshold(KState *ks, uint64_t threshold)
{
  if (ks == NULL) return;
  ks->gc_threshold = threshold;
  ks->gc_adaptive = 0;
}

void k_state_set_gc_stress(KState *ks, int enabled)
{
  if (ks == NULL) return;
  ks->gc_stress = enabled ? 1 : 0;
  if (ks->gc_stress) {
    ks->gc_threshold = 0;
    ks->gc_adaptive = 0;
  }
}

void k_state_stats(const KState *ks, KStats *out)
{
  const KFrame *frame;
  uint64_t nf = 0;
  if (out == NULL) return;
  memset(out, 0, sizeof(*out));
  if (ks == NULL) return;
  for (frame = ks->frame; frame != NULL; frame = frame->prev)
    nf++;
  out->alloc_objects = ks->alloc_objects;
  out->free_objects = ks->free_objects;
  out->live_objects = ks->live_objects;
  out->gc_collections = ks->gc_collections;
  out->gc_freed_objects = ks->gc_freed_objects;
  out->heap_alloc_calls = ks->heap_alloc_calls;
  out->heap_realloc_calls = ks->heap_realloc_calls;
  out->heap_free_calls = ks->heap_free_calls;
  out->root_frames = nf;
  out->temp_roots = (uint64_t)ks->temp_root_count;
  out->live_bytes = ks->live_bytes;
  out->peak_live_bytes = ks->peak_live_bytes;
  out->gc_threshold = ks->gc_threshold;
  out->gc_stress = ks->gc_stress;
}

void k_frame_enter(KState *ks, KFrame *frame, KVal *slots, size_t count)
{
  size_t i;
  if (ks == NULL || frame == NULL)
    k_panic(ks, "invalid root frame");
  if (count > 0 && slots == NULL)
    k_panic(ks, "root frame without slots");
  for (i = 0; i < count; i++)
    slots[i] = k_nil();
  frame->slots = slots;
  frame->count = count;
  frame->prev = ks->frame;
  frame->state = ks;
  ks->frame = frame;
}

void k_frame_leave(KState *ks, KFrame *frame)
{
  if (ks == NULL || frame == NULL || ks->frame != frame)
    k_panic(ks, "root frame imbalance");
  ks->frame = frame->prev;
  frame->slots = NULL;
  frame->count = 0;
  frame->prev = NULL;
  frame->state = NULL;
}

size_t k_roots_mark(KState *ks)
{
  if (ks == NULL) return 0;
  return ks->temp_root_count;
}

void k_roots_push(KState *ks, KVal value)
{
  if (ks == NULL || ks->temp_root_count >= K_MAX_TEMP_ROOTS)
    k_panic(ks, "temporary root stack overflow");
  ks->temp_roots[ks->temp_root_count++] = value;
}

void k_roots_set(KState *ks, size_t index, KVal value)
{
  if (ks == NULL || index >= ks->temp_root_count)
    k_panic(ks, "invalid temporary root index");
  ks->temp_roots[index] = value;
}

void k_roots_pop(KState *ks, size_t mark)
{
  if (ks == NULL || mark > ks->temp_root_count)
    k_panic(ks, "temporary root stack imbalance");
  while (ks->temp_root_count > mark) {
    ks->temp_root_count--;
    ks->temp_roots[ks->temp_root_count] = k_nil();
  }
}
