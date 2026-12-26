/*
** LuaJIT v3 selfhost seed M0a -- standalone CLI.
**
** Runs the generated guest function over the owned kernel runtime.  No host
** LuaJIT executable/library/object is used at runtime; stdout is a single
** deterministic number for the documented guest result range.
*/
#include <errno.h>
#include <float.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "kabi.h"

extern KVal lj3_seed_guest(KState *ks, KVal arg0);

static void usage(FILE *out)
{
  fprintf(out, "usage: lj3_seed [--stress] [--repeat N] [--gc-stats] <n>\n");
}

static int valid_decimal(const char *s)
{
  const char *p = s;
  int digits = 0;
  int exp_digits = 0;

  if (p == NULL || *p == '\0') return 0;
  if (*p == '+' || *p == '-') p++;
  while (*p >= '0' && *p <= '9') {
    digits++;
    p++;
  }
  if (*p == '.') {
    p++;
    while (*p >= '0' && *p <= '9') {
      digits++;
      p++;
    }
  }
  if (digits == 0) return 0;
  if (*p == 'e' || *p == 'E') {
    p++;
    if (*p == '+' || *p == '-') p++;
    while (*p >= '0' && *p <= '9') {
      exp_digits++;
      p++;
    }
    if (exp_digits == 0) return 0;
  }
  return *p == '\0';
}

static int parse_number(const char *s, double *out)
{
  char *end = NULL;
  double v;
  if (!valid_decimal(s)) return 0;
  errno = 0;
  v = strtod(s, &end);
  if (errno == ERANGE || end == s || end == NULL || *end != '\0')
    return 0;
  if (!(v >= -DBL_MAX && v <= DBL_MAX))
    return 0;
  *out = v;
  return 1;
}

static int parse_repeat(const char *s, uint64_t *out)
{
  char *end = NULL;
  unsigned long long v;
  if (s == NULL || *s == '\0' || *s == '-' || *s == '+')
    return 0;
  errno = 0;
  v = strtoull(s, &end, 10);
  if (errno == ERANGE || end == s || end == NULL || *end != '\0')
    return 0;
  if (v == 0 || v > 1000000ull)
    return 0;
  *out = (uint64_t)v;
  return 1;
}

int main(int argc, char **argv)
{
  int stress = 0;
  int gc_stats = 0;
  int have_n = 0;
  int have_repeat = 0;
  uint64_t repeats = 1;
  double n = 0.0;
  KState *ks;
  KVal arg;
  double result = 0.0;
  int have_result = 0;
  int rc = 0;
  uint64_t r;
  int i;

  for (i = 1; i < argc; i++) {
    const char *a = argv[i];
    if (strcmp(a, "--help") == 0 || strcmp(a, "-h") == 0) {
      usage(stdout);
      return 0;
    } else if (strcmp(a, "--stress") == 0) {
      stress = 1;
    } else if (strcmp(a, "--gc-stats") == 0) {
      gc_stats = 1;
    } else if (strcmp(a, "--repeat") == 0) {
      if (i + 1 >= argc) {
        fprintf(stderr, "lj3_seed: --repeat requires a positive integer\n");
        return 2;
      }
      i++;
      if (!parse_repeat(argv[i], &repeats)) {
        fprintf(stderr, "lj3_seed: invalid repeat count: %s\n", argv[i]);
        return 2;
      }
      have_repeat = 1;
    } else if (a[0] == '-' && a[1] == '-') {
      fprintf(stderr, "lj3_seed: unknown option: %s\n", a);
      usage(stderr);
      return 2;
    } else {
      if (have_n) {
        fprintf(stderr, "lj3_seed: extra argument: %s\n", a);
        return 2;
      }
      if (!parse_number(a, &n)) {
        fprintf(stderr, "lj3_seed: invalid number: %s\n", a);
        return 2;
      }
      have_n = 1;
    }
  }

  if (!have_n) {
    usage(stderr);
    return 2;
  }
  if (stress && !have_repeat)
    repeats = 16;

  ks = k_state_new();
  if (ks == NULL) {
    fprintf(stderr, "lj3_seed: cannot allocate kernel state\n");
    return 2;
  }
  if (stress)
    k_state_set_gc_stress(ks, 1);

  arg = k_num(n);
  for (r = 0; r < repeats; r++) {
    KVal res = lj3_seed_guest(ks, arg);
    if (!k_is_num(res)) {
      fprintf(stderr, "lj3_seed: guest returned a non-number\n");
      rc = 3;
      break;
    }
    if (!have_result) {
      result = k_num_value(res);
      have_result = 1;
    } else if (k_num_value(res) != result) {
      fprintf(stderr, "lj3_seed: repeat result mismatch\n");
      rc = 3;
      break;
    }
    if (stress || repeats > 1) {
      KStats st;
      k_gc_collect(ks);
      k_state_stats(ks, &st);
      if (st.live_objects != 0 || st.live_bytes != 0) {
        fprintf(stderr,
                "lj3_seed: root leak after guest return: "
                "live_objects=%llu live_bytes=%llu\n",
                (unsigned long long)st.live_objects,
                (unsigned long long)st.live_bytes);
        rc = 3;
        break;
      }
    }
  }

  if (rc == 0) {
    if (gc_stats) {
      KStats st;
      k_state_stats(ks, &st);
      fprintf(stderr,
              "lj3_seed: stats alloc_objects=%llu free_objects=%llu "
              "live_objects=%llu live_bytes=%llu peak_live_bytes=%llu "
              "gc_collections=%llu gc_freed_objects=%llu "
              "heap_alloc_calls=%llu heap_realloc_calls=%llu "
              "heap_free_calls=%llu gc_stress=%d\n",
              (unsigned long long)st.alloc_objects,
              (unsigned long long)st.free_objects,
              (unsigned long long)st.live_objects,
              (unsigned long long)st.live_bytes,
              (unsigned long long)st.peak_live_bytes,
              (unsigned long long)st.gc_collections,
              (unsigned long long)st.gc_freed_objects,
              (unsigned long long)st.heap_alloc_calls,
              (unsigned long long)st.heap_realloc_calls,
              (unsigned long long)st.heap_free_calls,
              st.gc_stress);
    }
    printf("%.14g\n", result);
  }

  k_state_free(ks);
  return rc;
}
