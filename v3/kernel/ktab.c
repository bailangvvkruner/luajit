/*
** LuaJIT v3 selfhost seed M0a -- minimal raw tables.
**
** Supported key subset: positive integer-valued numbers (dense array part)
** and strings (open-addressed hash part).  No metatables, no __index, no
** deletion/compaction (nil stores clear values; keys stay until table GC).
*/
#include "kinternal.h"

#include <string.h>

#define K_TAB_MAX_ARRAY_INDEX 16777216u

static KTab *tab_arg(KState *ks, KVal v)
{
  if (v.tag != K_TAG_TAB)
    k_panic(ks, "table operand required");
  return v.u.tab;
}

static uint32_t array_index(KState *ks, KVal key)
{
  double d;
  double id;
  if (key.tag != K_TAG_NUM)
    k_panic(ks, "table key must be a string or positive integer");
  d = key.u.num;
  if (!(d >= 1.0 && d <= (double)K_TAB_MAX_ARRAY_INDEX))
    k_panic(ks, "table integer key out of supported range");
  id = (double)(long long)d;
  if (id != d)
    k_panic(ks, "table key must be an integer");
  return (uint32_t)(long long)d;
}

static void tab_grow_array(KState *ks, KTab *tab, uint32_t need)
{
  uint32_t oldcap, newcap, i;
  size_t delta;
  KVal *na;

  if (need <= tab->acap) return;
  oldcap = tab->acap;
  newcap = oldcap ? oldcap : 4;
  while (newcap < need) {
    if (newcap > (K_TAB_MAX_ARRAY_INDEX / 2))
      k_panic(ks, "table array too large");
    newcap *= 2;
  }
  if (newcap > K_TAB_MAX_ARRAY_INDEX)
    newcap = K_TAB_MAX_ARRAY_INDEX;
  if (newcap < need)
    k_panic(ks, "table array too large");

  na = (KVal *)k_raw_realloc(ks, tab->array,
                             (size_t)newcap * sizeof(KVal));
  for (i = oldcap; i < newcap; i++)
    na[i] = k_nil();
  tab->array = na;
  delta = (size_t)(newcap - oldcap) * sizeof(KVal);
  tab->obj.mem += delta;
  ks->live_bytes += (uint64_t)delta;
  if (ks->live_bytes > ks->peak_live_bytes)
    ks->peak_live_bytes = ks->live_bytes;
  tab->acap = newcap;
}

static KEntry *hash_find_slot(KTab *tab, const KStr *key, int *found)
{
  uint32_t mask, idx;
  *found = 0;
  if (tab->hcap == 0) return NULL;
  mask = tab->hcap - 1;
  idx = key->hash & mask;
  for (;;) {
    KEntry *e = &tab->hash[idx];
    if (!e->used) return e;
    if (e->key.tag == K_TAG_STR && k_str_equal(e->key.u.str, key)) {
      *found = 1;
      return e;
    }
    idx = (idx + 1) & mask;
  }
}

static void tab_rehash(KState *ks, KTab *tab, uint32_t newcap)
{
  KEntry *nh, *old;
  uint32_t oldcap, i, used;
  uint64_t newbytes, oldbytes;

  if (newcap < 8) newcap = 8;
  if ((newcap & (newcap - 1)) != 0)
    k_panic(ks, "hash capacity must be a power of two");
  if ((uint64_t)newcap > (uint64_t)(SIZE_MAX / sizeof(KEntry)))
    k_panic(ks, "hash table too large");

  old = tab->hash;
  oldcap = tab->hcap;
  nh = (KEntry *)k_raw_alloc(ks, (size_t)newcap * sizeof(KEntry));
  memset(nh, 0, (size_t)newcap * sizeof(KEntry));

  used = 0;
  for (i = 0; i < oldcap; i++) {
    if (old[i].used) {
      KEntry *src = &old[i];
      uint32_t mask = newcap - 1;
      uint32_t idx = src->key.u.str->hash & mask;
      while (nh[idx].used)
        idx = (idx + 1) & mask;
      nh[idx] = *src;
      used++;
    }
  }

  newbytes = (uint64_t)newcap * (uint64_t)sizeof(KEntry);
  oldbytes = (uint64_t)oldcap * (uint64_t)sizeof(KEntry);
  if (old != NULL)
    k_raw_free(ks, old);
  tab->hash = nh;
  tab->hcap = newcap;
  tab->hused = used;
  if (newbytes > oldbytes) {
    uint64_t delta64 = newbytes - oldbytes;
    size_t delta = (size_t)delta64;
    tab->obj.mem += delta;
    ks->live_bytes += delta64;
    if (ks->live_bytes > ks->peak_live_bytes)
      ks->peak_live_bytes = ks->live_bytes;
  }
}

KVal k_table_new(KState *ks)
{
  KObj *obj = k_obj_alloc(ks, K_OBJ_TAB, sizeof(KTab));
  KVal v;
  v.tag = K_TAG_TAB;
  v.u.tab = (KTab *)obj;
  return v;
}

KVal k_table_get(KState *ks, KVal tabv, KVal key)
{
  KTab *tab = tab_arg(ks, tabv);
  if (key.tag == K_TAG_STR) {
    int found = 0;
    KEntry *slot;
    if (tab->hcap == 0) return k_nil();
    slot = hash_find_slot(tab, key.u.str, &found);
    if (slot != NULL && found) return slot->val;
    return k_nil();
  }
  if (key.tag == K_TAG_NUM) {
    uint32_t idx = array_index(ks, key);
    if (idx <= tab->acap) return tab->array[idx - 1];
    return k_nil();
  }
  k_panic(ks, "table key must be a string or positive integer");
  return k_nil();
}

void k_table_set(KState *ks, KVal tabv, KVal key, KVal val)
{
  KTab *tab = tab_arg(ks, tabv);
  if (key.tag == K_TAG_STR) {
    int found = 0;
    KEntry *slot = hash_find_slot(tab, key.u.str, &found);
    if (slot == NULL) {
      tab_rehash(ks, tab, 8);
      slot = hash_find_slot(tab, key.u.str, &found);
    } else if (!found &&
               (uint64_t)(tab->hused + 1) * 10 >= (uint64_t)tab->hcap * 7) {
      if (tab->hcap > (UINT32_MAX / 2))
        k_panic(ks, "hash table too large");
      tab_rehash(ks, tab, tab->hcap * 2);
      slot = hash_find_slot(tab, key.u.str, &found);
    }
    if (slot == NULL)
      k_panic(ks, "table hash slot missing");
    if (!found) {
      slot->used = 1;
      slot->key = key;
      tab->hused++;
    }
    slot->val = val;
    return;
  }
  if (key.tag == K_TAG_NUM) {
    uint32_t idx = array_index(ks, key);
    tab_grow_array(ks, tab, idx);
    tab->array[idx - 1] = val;
    return;
  }
  k_panic(ks, "table key must be a string or positive integer");
}

void k_tab_free_payload(KState *ks, KTab *tab)
{
  if (tab->array != NULL) {
    k_raw_free(ks, tab->array);
    tab->array = NULL;
  }
  if (tab->hash != NULL) {
    k_raw_free(ks, tab->hash);
    tab->hash = NULL;
  }
  tab->acap = 0;
  tab->hcap = 0;
  tab->hused = 0;
}
