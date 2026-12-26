/*
** LuaJIT v3 selfhost seed M0a -- immutable byte strings.
** Strings are copied into kernel-owned objects and freed by GC sweep.
*/
#include "kinternal.h"

#include <string.h>

uint32_t k_str_hash_bytes(const char *bytes, size_t len)
{
  uint32_t h = 2166136261u;
  size_t i;
  for (i = 0; i < len; i++) {
    h ^= (uint32_t)(unsigned char)bytes[i];
    h *= 16777619u;
  }
  return h;
}

int k_str_equal(const KStr *a, const KStr *b)
{
  if (a == b) return 1;
  if (a->len != b->len) return 0;
  if (a->hash != b->hash) return 0;
  if (a->len == 0) return 1;
  return memcmp(a->data, b->data, a->len) == 0;
}

KVal k_str_new(KState *ks, const char *bytes, size_t len)
{
  size_t total;
  KObj *obj;
  KStr *s;
  KVal v;

  if (len > 0 && bytes == NULL)
    k_panic(ks, "string bytes missing");
  if (len > SIZE_MAX - sizeof(KStr) - 1)
    k_panic(ks, "string too large");
  total = sizeof(KStr) + len + 1;
  obj = k_obj_alloc(ks, K_OBJ_STR, total);
  s = (KStr *)obj;
  s->len = len;
  s->hash = k_str_hash_bytes(bytes ? bytes : "", len);
  if (len > 0)
    memcpy(s->data, bytes, len);
  s->data[len] = '\0';
  v.tag = K_TAG_STR;
  v.u.str = s;
  return v;
}

KVal k_str_concat_parts(KState *ks, KStr *a, KStr *b)
{
  size_t total;
  KObj *obj;
  KStr *s;
  KVal v;

  if (a->len > SIZE_MAX - b->len)
    k_panic(ks, "string too large");
  total = a->len + b->len;
  if (total > SIZE_MAX - sizeof(KStr) - 1)
    k_panic(ks, "string too large");
  obj = k_obj_alloc(ks, K_OBJ_STR, sizeof(KStr) + total + 1);
  s = (KStr *)obj;
  s->len = total;
  if (a->len > 0)
    memcpy(s->data, a->data, a->len);
  if (b->len > 0)
    memcpy(s->data + a->len, b->data, b->len);
  s->data[total] = '\0';
  s->hash = k_str_hash_bytes(s->data, total);
  v.tag = K_TAG_STR;
  v.u.str = s;
  return v;
}

const char *k_str_data(KVal v, size_t *len_out)
{
  if (v.tag != K_TAG_STR) {
    if (len_out != NULL) *len_out = 0;
    return NULL;
  }
  if (len_out != NULL) *len_out = v.u.str->len;
  return v.u.str->data;
}
