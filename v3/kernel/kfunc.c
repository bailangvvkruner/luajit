/*
** LuaJIT v3 selfhost seed M0a/M0b -- generic closure/cell/tuple objects.
**
** These objects are owned by the kernel heap so the mark-sweep GC traces
** captured cells, closure upvalue arrays and multi-return tuples exactly like
** strings/tables.  No guest-specific data or host LuaJIT runtime is involved.
*/
#include "kinternal.h"

#include <string.h>

static KCell *cell_arg(KState *ks, KVal v)
{
  if (v.tag != K_TAG_CELL)
    k_panic(ks, "cell operand required");
  return v.u.cell;
}

static KFunc *func_arg(KState *ks, KVal v)
{
  if (v.tag != K_TAG_FUNC)
    k_panic(ks, "function operand required");
  return v.u.func;
}

static KTuple *tuple_arg(KState *ks, KVal v)
{
  if (v.tag != K_TAG_TUPLE)
    k_panic(ks, "tuple operand required");
  return v.u.tuple;
}

KVal k_cell_new(KState *ks, KVal init)
{
  KObj *obj = k_obj_alloc(ks, K_OBJ_CELL, sizeof(KCell));
  KCell *cell = (KCell *)obj;
  KVal v;
  cell->value = init;
  v.tag = K_TAG_CELL;
  v.u.cell = cell;
  return v;
}

KVal k_cell_get(KState *ks, KVal cellv)
{
  return cell_arg(ks, cellv)->value;
}

void k_cell_set(KState *ks, KVal cellv, KVal value)
{
  cell_arg(ks, cellv)->value = value;
}

KVal k_func_new(KState *ks, uint32_t proto, uint32_t nupvals,
                const KVal *cells)
{
  size_t total;
  KObj *obj;
  KFunc *fn;
  KVal v;
  uint32_t i;

  if (nupvals > 0 && cells == NULL)
    k_panic(ks, "closure upvalues missing");
#if SIZE_MAX <= 0xffffffffu
  if ((uint64_t)nupvals >
      ((uint64_t)SIZE_MAX - (uint64_t)sizeof(KFunc)) / (uint64_t)sizeof(KVal))
    k_panic(ks, "closure too large");
#endif
  for (i = 0; i < nupvals; i++) {
    if (cells[i].tag != K_TAG_CELL)
      k_panic(ks, "closure upvalue must be a cell");
  }
  total = sizeof(KFunc) + (size_t)nupvals * sizeof(KVal);
  obj = k_obj_alloc(ks, K_OBJ_FUNC, total);
  fn = (KFunc *)obj;
  fn->proto = proto;
  fn->nupvals = nupvals;
  for (i = 0; i < nupvals; i++)
    fn->upvals[i] = cells[i];
  v.tag = K_TAG_FUNC;
  v.u.func = fn;
  return v;
}

uint32_t k_func_proto(KState *ks, KVal fnv)
{
  return func_arg(ks, fnv)->proto;
}

uint32_t k_func_nupvals(KState *ks, KVal fnv)
{
  return func_arg(ks, fnv)->nupvals;
}

KVal k_func_upval_cell(KState *ks, KVal fnv, uint32_t index)
{
  KFunc *fn = func_arg(ks, fnv);
  if (index >= fn->nupvals)
    k_panic(ks, "closure upvalue index out of range");
  return fn->upvals[index];
}

KVal k_tuple_new(KState *ks, uint32_t count, const KVal *vals)
{
  size_t total;
  KObj *obj;
  KTuple *tup;
  KVal v;
  uint32_t i;

  if (count > 0 && vals == NULL)
    k_panic(ks, "tuple values missing");
#if SIZE_MAX <= 0xffffffffu
  if ((uint64_t)count >
      ((uint64_t)SIZE_MAX - (uint64_t)sizeof(KTuple)) / (uint64_t)sizeof(KVal))
    k_panic(ks, "tuple too large");
#endif
  total = sizeof(KTuple) + (size_t)count * sizeof(KVal);
  obj = k_obj_alloc(ks, K_OBJ_TUPLE, total);
  tup = (KTuple *)obj;
  tup->count = count;
  for (i = 0; i < count; i++)
    tup->vals[i] = vals[i];
  v.tag = K_TAG_TUPLE;
  v.u.tuple = tup;
  return v;
}

uint32_t k_tuple_count(KState *ks, KVal tupv)
{
  return tuple_arg(ks, tupv)->count;
}

KVal k_tuple_get(KState *ks, KVal tupv, uint32_t index)
{
  KTuple *tup = tuple_arg(ks, tupv);
  if (index >= tup->count)
    return k_nil();
  return tup->vals[index];
}
