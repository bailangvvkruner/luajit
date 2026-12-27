/*
** LuaJIT v3 selfhost seed M0b/M0c -- standalone CLI.
**
** Runs the linked generic VmProgram data (default M0b compiled-in route) or,
** with opt-in --program/--load-program FILE, a validated immutable VmProgram
** decoded from the canonical external LJ3VM file by vm_loader.c.  No host
** LuaJIT executable, library, object, child process or network input is used
** at runtime; --program only opens the explicitly requested program file.
*/
#include <errno.h>
#include <float.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "kabi.h"
#include "vm_engine.h"
#include "vm_guest.h"
#include "vm_loader.h"

extern const VmProgram lj3_seed_program;

static void usage(FILE *out)
{
  fprintf(out,
          "usage: lj3_seed [--stress] [--repeat N] [--gc-stats] "
          "[--program FILE] <n>\n"
          "       lj3_seed --dump-ir [--program FILE]\n"
          "       --load-program is accepted as an alias for --program\n");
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

static void stats_add(VmStats *dst, const VmStats *src)
{
  dst->frames_pushed += src->frames_pushed;
  dst->calls += src->calls;
  dst->returns += src->returns;
  dst->instrs += src->instrs;
  dst->blocks += src->blocks;
  dst->phi_exec += src->phi_exec;
  dst->return_values += src->return_values;
  dst->zero_returns += src->zero_returns;
  dst->multi_returns += src->multi_returns;
  if (src->max_return_values > dst->max_return_values)
    dst->max_return_values = src->max_return_values;
  if (src->max_depth > dst->max_depth)
    dst->max_depth = src->max_depth;
}

typedef struct LineBuf {
  char *data;
  size_t len;
  size_t cap;
} LineBuf;

static int line_reserve(LineBuf *lb, size_t extra)
{
  size_t need;
  size_t newcap;
  char *nb;
  if (extra > (size_t)-1 - lb->len) return 0;
  need = lb->len + extra;
  if (need <= lb->cap) return 1;
  newcap = lb->cap ? lb->cap : 64u;
  while (newcap < need) {
    if (newcap > (size_t)-1 / 2u) {
      newcap = need;
      break;
    }
    newcap *= 2u;
  }
  nb = (char *)realloc(lb->data, newcap);
  if (nb == NULL) return 0;
  lb->data = nb;
  lb->cap = newcap;
  return 1;
}

static int line_append(LineBuf *lb, const char *bytes, size_t len)
{
  if (len == 0u) return 1;
  if (!line_reserve(lb, len)) return 0;
  memcpy(lb->data + lb->len, bytes, len);
  lb->len += len;
  return 1;
}

static int line_append_cstr(LineBuf *lb, const char *s)
{
  return line_append(lb, s, strlen(s));
}

static int line_append_value(LineBuf *lb, KVal v)
{
  char tmp[64];
  int n;
  if (v.tag == K_TAG_NIL) return line_append_cstr(lb, "nil");
  if (v.tag == K_TAG_FALSE) return line_append_cstr(lb, "false");
  if (v.tag == K_TAG_TRUE) return line_append_cstr(lb, "true");
  if (v.tag == K_TAG_NUM) {
    n = snprintf(tmp, sizeof(tmp), "%.14g", k_num_value(v));
    if (n < 0) return 0;
    if ((size_t)n >= sizeof(tmp)) n = (int)(sizeof(tmp) - 1u);
    return line_append(lb, tmp, (size_t)n);
  }
  if (v.tag == K_TAG_STR) {
    size_t len = 0;
    const char *bytes = k_str_data(v, &len);
    return line_append(lb, bytes, len);
  }
  return 0;
}

static int printable_result(KVal v)
{
  return v.tag == K_TAG_NIL || v.tag == K_TAG_FALSE ||
         v.tag == K_TAG_TRUE || v.tag == K_TAG_NUM || v.tag == K_TAG_STR;
}

int main(int argc, char **argv)
{
  int stress = 0;
  int gc_stats = 0;
  int dump_ir = 0;
  int have_n = 0;
  int have_repeat = 0;
  uint64_t repeats = 1;
  double n = 0.0;
  const char *program_path = NULL;
  const VmProgram *prog = &lj3_seed_program;
  VmLoadedProgram loaded;
  KState *ks;
  KVal in[1];
  KVal out[64];
  LineBuf first_line;
  int have_result = 0;
  int rc = 0;
  uint64_t r;
  int i;
  VmStats total_vm;

  memset(&loaded, 0, sizeof(loaded));
  for (i = 1; i < argc; i++) {
    const char *a = argv[i];
    if (strcmp(a, "--help") == 0 || strcmp(a, "-h") == 0) {
      usage(stdout);
      return 0;
    } else if (strcmp(a, "--stress") == 0) {
      stress = 1;
    } else if (strcmp(a, "--gc-stats") == 0) {
      gc_stats = 1;
    } else if (strcmp(a, "--dump-ir") == 0) {
      dump_ir = 1;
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
    } else if (strcmp(a, "--program") == 0 ||
               strcmp(a, "--load-program") == 0) {
      if (i + 1 >= argc) {
        fprintf(stderr, "lj3_seed: %s requires a file path\n", a);
        return 2;
      }
      i++;
      if (argv[i][0] == '\0') {
        fprintf(stderr, "lj3_seed: %s requires a non-empty file path\n", a);
        return 2;
      }
      program_path = argv[i];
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

  if (dump_ir) {
    if (have_n || stress || gc_stats || have_repeat) {
      fprintf(stderr,
              "lj3_seed: --dump-ir cannot be combined with run options\n");
      return 2;
    }
    if (program_path != NULL) {
      char lerr[256];
      if (lj3_seed_vm_program_load(program_path, &loaded, lerr,
                                   sizeof(lerr)) != 0) {
        fprintf(stderr, "lj3_seed: program error: %s\n",
                lerr[0] != '\0' ? lerr : "invalid program");
        return 2;
      }
      lj3_seed_vm_dump(stdout, &loaded.program);
      lj3_seed_vm_program_free(&loaded);
      return 0;
    }
    lj3_seed_vm_dump(stdout, &lj3_seed_program);
    return 0;
  }

  if (!have_n) {
    usage(stderr);
    return 2;
  }
  if (program_path != NULL) {
    char lerr[256];
    if (lj3_seed_vm_program_load(program_path, &loaded, lerr,
                                 sizeof(lerr)) != 0) {
      fprintf(stderr, "lj3_seed: program error: %s\n",
              lerr[0] != '\0' ? lerr : "invalid program");
      return 2;
    }
    prog = &loaded.program;
  }
  if (stress && !have_repeat)
    repeats = 16;

  memset(&total_vm, 0, sizeof(total_vm));
  memset(&first_line, 0, sizeof(first_line));
  ks = k_state_new();
  if (ks == NULL) {
    fprintf(stderr, "lj3_seed: cannot allocate kernel state\n");
    lj3_seed_vm_program_free(&loaded);
    return 2;
  }
  if (stress)
    k_state_set_gc_stress(ks, 1);

  in[0] = k_num(n);
  for (r = 0; r < repeats; r++) {
    VmStats one_vm;
    VmError verr;
    uint32_t out_count = 0;
    uint32_t k;
    LineBuf line;
    int ok;
    memset(&one_vm, 0, sizeof(one_vm));
    memset(&verr, 0, sizeof(verr));
    memset(&line, 0, sizeof(line));
    out_count = 0;
    if (lj3_seed_vm_run(ks, prog, in, 1u,
                        out, 64u, &out_count, &one_vm, &verr) != 0) {
      fprintf(stderr, "lj3_seed: runtime error: %s\n",
              verr.msg[0] != '\0' ? verr.msg : "unknown VM error");
      stats_add(&total_vm, &one_vm);
      rc = 2;
      break;
    }
    stats_add(&total_vm, &one_vm);
    ok = 1;
    for (k = 0; k < out_count; k++) {
      if (!printable_result(out[k])) {
        fprintf(stderr,
                "lj3_seed: guest result %u is not a printable scalar "
                "(nil/boolean/number/string)\n", (unsigned)k);
        ok = 0;
        break;
      }
      if (k > 0u && !line_append_cstr(&line, "\t")) {
        fprintf(stderr, "lj3_seed: out of memory formatting result\n");
        rc = 2;
        ok = 0;
        break;
      }
      if (!line_append_value(&line, out[k])) {
        fprintf(stderr, "lj3_seed: out of memory formatting result\n");
        rc = 2;
        ok = 0;
        break;
      }
    }
    if (!ok) {
      free(line.data);
      if (rc == 0) rc = 3;
      break;
    }
    if (!have_result) {
      first_line = line;
      memset(&line, 0, sizeof(line));
      have_result = 1;
    } else {
      if (line.len != first_line.len ||
          (line.len > 0 && memcmp(line.data, first_line.data, line.len) != 0)) {
        fprintf(stderr, "lj3_seed: repeat result mismatch\n");
        free(line.data);
        rc = 3;
        break;
      }
      free(line.data);
    }
    if (stress || repeats > 1 || gc_stats) {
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
              "heap_free_calls=%llu gc_stress=%d root_frames=%llu "
              "temp_roots=%llu vm_frames_pushed=%llu vm_calls=%llu "
              "vm_returns=%llu vm_instrs=%llu vm_blocks=%llu "
              "vm_phi_exec=%llu vm_return_values=%llu "
              "vm_zero_returns=%llu vm_multi_returns=%llu "
              "vm_max_return_values=%llu vm_max_depth=%llu\n",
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
              st.gc_stress,
              (unsigned long long)st.root_frames,
              (unsigned long long)st.temp_roots,
              (unsigned long long)total_vm.frames_pushed,
              (unsigned long long)total_vm.calls,
              (unsigned long long)total_vm.returns,
              (unsigned long long)total_vm.instrs,
              (unsigned long long)total_vm.blocks,
              (unsigned long long)total_vm.phi_exec,
              (unsigned long long)total_vm.return_values,
              (unsigned long long)total_vm.zero_returns,
              (unsigned long long)total_vm.multi_returns,
              (unsigned long long)total_vm.max_return_values,
              (unsigned long long)total_vm.max_depth);
    }
    if (first_line.len > 0u)
      fwrite(first_line.data, 1u, first_line.len, stdout);
    fputc('\n', stdout);
  }

  free(first_line.data);
  k_state_free(ks);
  lj3_seed_vm_program_free(&loaded);
  return rc;
}
