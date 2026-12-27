/*
** Independent M0c loader API harness (verifier-owned).
**
** Exercises lj3_seed_vm_program_parse/load/free directly with no kernel,
** engine or generated guest data linked.  Intended to run under ASan/UBSan/
** LSan to catch error-path leaks, double frees, out-of-bounds reads and
** uninitialized descriptor cleanup across valid, truncated and malformed
** program files.
*/
#define _POSIX_C_SOURCE 200809L
#include <dirent.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "vm_loader.h"

static int fails = 0;

static void fail_msg(const char *label, const char *detail)
{
  fprintf(stderr, "HARNESS_FAIL: %s: %s\n", label,
          detail != NULL ? detail : "(null)");
  fails++;
}

static unsigned char *read_all(const char *path, size_t *out_size)
{
  FILE *f = fopen(path, "rb");
  long sz;
  unsigned char *buf;
  if (f == NULL) return NULL;
  if (fseek(f, 0, SEEK_END) != 0) { fclose(f); return NULL; }
  sz = ftell(f);
  if (sz < 0) { fclose(f); return NULL; }
  if (fseek(f, 0, SEEK_SET) != 0) { fclose(f); return NULL; }
  buf = (unsigned char *)malloc((size_t)sz + 1u);
  if (buf == NULL) { fclose(f); return NULL; }
  if (sz > 0 && fread(buf, 1u, (size_t)sz, f) != (size_t)sz) {
    free(buf);
    fclose(f);
    return NULL;
  }
  fclose(f);
  *out_size = (size_t)sz;
  return buf;
}

static int descriptor_zero(const VmLoadedProgram *lp)
{
  uint32_t i;
  for (i = 0; i < LJ3_VM_PROG_SECTION_COUNT; i++) {
    if (lp->owned[i] != NULL) return 0;
  }
  if (lp->program.protos != NULL || lp->program.consts != NULL ||
      lp->program.blocks != NULL || lp->program.instrs != NULL ||
      lp->program.phis != NULL || lp->program.phiargs != NULL ||
      lp->program.terms != NULL || lp->program.params != NULL ||
      lp->program.callargs != NULL || lp->program.retvals != NULL ||
      lp->program.closuresrcs != NULL || lp->program.strdata != NULL ||
      lp->program.childids != NULL) {
    return 0;
  }
  return 1;
}

static void expect_parse_fail(const unsigned char *bytes, size_t size,
                              const char *label)
{
  VmLoadedProgram lp;
  char err[256];
  int rc;
  memset(&lp, 0xaa, sizeof(lp));
  memset(err, 0xaa, sizeof(err));
  rc = lj3_seed_vm_program_parse(bytes, size, &lp, err, sizeof(err));
  if (rc != -1) {
    fail_msg(label, "parse unexpectedly succeeded");
  } else {
    if (err[0] == '\0') fail_msg(label, "parse failure left empty diagnostic");
    if (!descriptor_zero(&lp)) {
      fail_msg(label, "parse failure left nonzero output descriptor");
    }
  }
  lj3_seed_vm_program_free(&lp);
  lj3_seed_vm_program_free(&lp); /* double free of zeroed descriptor */
}

static void expect_load_fail(const char *path, const char *label)
{
  VmLoadedProgram lp;
  char err[256];
  int rc;
  memset(&lp, 0xaa, sizeof(lp));
  memset(err, 0xaa, sizeof(err));
  rc = lj3_seed_vm_program_load(path, &lp, err, sizeof(err));
  if (rc != -1) {
    fail_msg(label, "load unexpectedly succeeded");
  } else {
    if (err[0] == '\0') fail_msg(label, "load failure left empty diagnostic");
    if (!descriptor_zero(&lp)) {
      fail_msg(label, "load failure left nonzero output descriptor");
    }
  }
  lj3_seed_vm_program_free(&lp);
  lj3_seed_vm_program_free(&lp);
}

static int ends_with(const char *s, const char *suffix)
{
  size_t ls = strlen(s), lf = strlen(suffix);
  if (ls < lf) return 0;
  return strcmp(s + ls - lf, suffix) == 0;
}

static unsigned count_and_test_dir(const char *dir, int expect_valid,
                                   const unsigned char *base,
                                   size_t base_size)
{
  DIR *d = opendir(dir);
  struct dirent *de;
  unsigned count = 0;
  if (d == NULL) {
    fail_msg(dir, "cannot open mutation directory");
    return 0;
  }
  while ((de = readdir(d)) != NULL) {
    char path[4096];
    unsigned char *buf;
    size_t sz = 0;
    if (!ends_with(de->d_name, ".vmprog")) continue;
    if (snprintf(path, sizeof(path), "%s/%s", dir, de->d_name) >=
        (int)sizeof(path)) {
      fail_msg(de->d_name, "path too long");
      continue;
    }
    buf = read_all(path, &sz);
    if (buf == NULL) {
      fail_msg(path, "cannot read mutation file");
      continue;
    }
    if (expect_valid) {
      VmLoadedProgram lp;
      char err[256];
      int rc;
      memset(&lp, 0, sizeof(lp));
      memset(err, 0, sizeof(err));
      rc = lj3_seed_vm_program_parse(buf, sz, &lp, err, sizeof(err));
      if (rc != 0) {
        char detail[320];
        snprintf(detail, sizeof(detail), "parse rejected valid mutation: %s",
                 err[0] ? err : "(no error)");
        fail_msg(path, detail);
      } else {
        if (lp.program.nprotos == 0 || lp.program.protos == NULL) {
          fail_msg(path, "valid parse produced empty program");
        }
        lj3_seed_vm_program_free(&lp);
      }
      rc = lj3_seed_vm_program_load(path, &lp, err, sizeof(err));
      if (rc != 0) {
        fail_msg(path, "load rejected valid mutation");
      } else {
        lj3_seed_vm_program_free(&lp);
      }
    } else {
      expect_parse_fail(buf, sz, path);
      expect_load_fail(path, path);
      if (base != NULL && base_size > 0 && sz == base_size &&
          memcmp(buf, base, base_size) != 0) {
        /* Different content expected; nothing to check. */
      }
    }
    free(buf);
    count++;
  }
  closedir(d);
  return count;
}

int main(int argc, char **argv)
{
  const char *base_path;
  const char *mut_dir;
  const char *valid_dir;
  unsigned char *base = NULL;
  size_t base_size = 0;
  unsigned char *copy;
  VmLoadedProgram lp;
  char err[256];
  size_t i;
  unsigned nprefix = 0, nmut, nvalid;
  uint32_t counts[LJ3_VM_PROG_SECTION_COUNT];

  if (argc != 4) {
    fprintf(stderr,
            "usage: loader_api_harness <base.vmprog> <mutation_dir> "
            "<valid_mutation_dir>\n");
    return 2;
  }
  base_path = argv[1];
  mut_dir = argv[2];
  valid_dir = argv[3];

  /* free(NULL) must be safe. */
  lj3_seed_vm_program_free(NULL);

  base = read_all(base_path, &base_size);
  if (base == NULL || base_size < 272) {
    fprintf(stderr, "HARNESS_FAIL: cannot read base program\n");
    return 2;
  }
  copy = (unsigned char *)malloc(base_size);
  if (copy == NULL) return 2;
  memcpy(copy, base, base_size);

  /* Null/size/descriptor edge cases. */
  {
    VmLoadedProgram out;
    memset(&out, 0xaa, sizeof(out));
    if (lj3_seed_vm_program_parse(NULL, 0, &out, err, sizeof(err)) != -1)
      fail_msg("parse(NULL,0)", "unexpected success");
    if (!descriptor_zero(&out)) fail_msg("parse(NULL,0)", "out not zeroed");
    lj3_seed_vm_program_free(&out);
    memset(&out, 0xaa, sizeof(out));
    if (lj3_seed_vm_program_parse(NULL, 100, &out, err, sizeof(err)) != -1)
      fail_msg("parse(NULL,100)", "unexpected success");
    lj3_seed_vm_program_free(&out);
    memset(&out, 0xaa, sizeof(out));
    if (lj3_seed_vm_program_parse(base, 0, &out, err, sizeof(err)) != -1)
      fail_msg("parse(base,0)", "unexpected success");
    lj3_seed_vm_program_free(&out);
    memset(&out, 0xaa, sizeof(out));
    if (lj3_seed_vm_program_parse(base, (size_t)-1, &out, err,
                                  sizeof(err)) != -1)
      fail_msg("parse(base,SIZE_MAX)", "unexpected success");
    lj3_seed_vm_program_free(&out);
    if (lj3_seed_vm_program_parse(base, base_size, NULL, err,
                                  sizeof(err)) != -1)
      fail_msg("parse(out=NULL)", "unexpected success");
    memset(&out, 0, sizeof(out));
    if (lj3_seed_vm_program_parse(base, base_size, &out, NULL, 0) != 0)
      fail_msg("parse(err=NULL)", "unexpected failure");
    lj3_seed_vm_program_free(&out);
    memset(err, 0xaa, sizeof(err));
    memset(&out, 0, sizeof(out));
    if (lj3_seed_vm_program_parse(base, base_size, &out, err, 4) != 0)
      fail_msg("parse(err_cap=4)", "unexpected failure");
    lj3_seed_vm_program_free(&out);
    memset(&out, 0xaa, sizeof(out));
    memset(err, 0xaa, sizeof(err));
    if (lj3_seed_vm_program_parse(base, base_size - 1, &out, err, 4) != -1)
      fail_msg("parse(err_cap=4 bad)", "unexpected success");
    if (err[3] != '\0') fail_msg("parse(err_cap=4 bad)", "not terminated");
    if (!descriptor_zero(&out)) fail_msg("parse(err_cap=4 bad)", "out nonzero");
    lj3_seed_vm_program_free(&out);
  }

  /* Valid parse/load + input immutability + double free safety. */
  memset(&lp, 0xaa, sizeof(lp));
  memset(err, 0, sizeof(err));
  if (lj3_seed_vm_program_parse(base, base_size, &lp, err, sizeof(err)) != 0) {
    fail_msg("parse valid base", err[0] ? err : "failed");
  } else {
    if (memcmp(base, copy, base_size) != 0)
      fail_msg("parse valid base", "input bytes modified");
    for (i = 0; i < LJ3_VM_PROG_SECTION_COUNT; i++) {
      counts[i] = 0;
    }
    counts[0] = lp.program.nprotos;
    counts[1] = lp.program.nconsts;
    counts[2] = lp.program.nblocks;
    counts[3] = lp.program.ninstrs;
    counts[4] = lp.program.nphis;
    counts[5] = lp.program.nphiargs;
    counts[6] = lp.program.nterms;
    counts[7] = lp.program.nparams;
    counts[8] = lp.program.ncallargs;
    counts[9] = lp.program.nretvals;
    counts[10] = lp.program.nsrcs;
    counts[11] = lp.program.nstrdata;
    counts[12] = lp.program.nchildids;
    for (i = 0; i < LJ3_VM_PROG_SECTION_COUNT; i++) {
      if (counts[i] > 0 && lp.owned[i] == NULL)
        fail_msg("parse valid base", "missing owned allocation");
      if (counts[i] == 0 && lp.owned[i] != NULL)
        fail_msg("parse valid base", "unexpected empty owned allocation");
    }
    if (lp.program.version != 1 || lp.program.nprotos == 0 ||
        lp.program.entry_proto >= lp.program.nprotos)
      fail_msg("parse valid base", "bad program descriptor");
    lj3_seed_vm_program_free(&lp);
    if (!descriptor_zero(&lp)) fail_msg("free valid", "descriptor not zeroed");
    lj3_seed_vm_program_free(&lp);
  }

  memset(&lp, 0xaa, sizeof(lp));
  if (lj3_seed_vm_program_load(base_path, &lp, err, sizeof(err)) != 0) {
    fail_msg("load valid base", err[0] ? err : "failed");
  } else {
    lj3_seed_vm_program_free(&lp);
    lj3_seed_vm_program_free(&lp);
  }

  /* Repeated parse/free and load/free (leak/double-free stress). */
  for (i = 0; i < 200; i++) {
    memset(&lp, 0, sizeof(lp));
    if (lj3_seed_vm_program_parse(base, base_size, &lp, err,
                                  sizeof(err)) != 0) {
      fail_msg("repeat parse", err[0] ? err : "failed");
      break;
    }
    lj3_seed_vm_program_free(&lp);
    memset(&lp, 0, sizeof(lp));
    if (lj3_seed_vm_program_load(base_path, &lp, err, sizeof(err)) != 0) {
      fail_msg("repeat load", err[0] ? err : "failed");
      break;
    }
    lj3_seed_vm_program_free(&lp);
  }

  /* Every proper prefix of a valid file must fail cleanly. */
  for (i = 0; i < base_size; i++) {
    char label[64];
    snprintf(label, sizeof(label), "prefix_%lu", (unsigned long)i);
    expect_parse_fail(base, i, label);
    nprefix++;
  }

  /* Extra trailing bytes (with and without header total_size fixup). */
  {
    unsigned char *extra = (unsigned char *)malloc(base_size + 16u);
    if (extra == NULL) return 2;
    memcpy(extra, base, base_size);
    memset(extra + base_size, 0, 16u);
    expect_parse_fail(extra, base_size + 1u, "extra_1");
    expect_parse_fail(extra, base_size + 16u, "extra_16");
    free(extra);
  }

  /* Missing/unreadable/directory/empty path load errors. */
  expect_load_fail("", "load empty path");
  expect_load_fail("/nonexistent/seed_no_such_file_xyz",
                   "load missing path");
  expect_load_fail(mut_dir, "load directory path");
  memset(&lp, 0xaa, sizeof(lp));
  if (lj3_seed_vm_program_load(base_path, NULL, err, sizeof(err)) != -1)
    fail_msg("load out=NULL", "unexpected success");

  nmut = count_and_test_dir(mut_dir, 0, base, base_size);
  nvalid = count_and_test_dir(valid_dir, 1, base, base_size);

  free(copy);
  free(base);

  if (fails != 0) {
    fprintf(stderr, "LOADER_HARNESS_FAILED fails=%d\n", fails);
    return 1;
  }
  printf("LOADER_HARNESS_OK prefixes=%u mutations=%u valid_mutations=%u\n",
         nprefix, nmut, nvalid);
  return 0;
}
