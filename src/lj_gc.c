/*
** Garbage collector.
** Copyright (C) 2005-2026 Mike Pall. See Copyright Notice in luajit.h
**
** Major portions taken verbatim or adapted from the Lua interpreter.
** Copyright (C) 1994-2008 Lua.org, PUC-Rio. See Copyright Notice in lua.h
*/

#define lj_gc_c
#define LUA_CORE

#include "lj_obj.h"
#include "lj_gc.h"
#include "lj_err.h"
#include "lj_buf.h"
#include "lj_str.h"
#include "lj_tab.h"
#include "lj_func.h"
#include "lj_udata.h"
#include "lj_meta.h"
#include "lj_state.h"
#include "lj_frame.h"
#if LJ_HASFFI
#include "lj_ctype.h"
#include "lj_cdata.h"
#include "lj_ccallback.h"
#endif
#include "lj_trace.h"
#include "lj_dispatch.h"
#include "lj_vm.h"
#include "lj_vmevent.h"

#define GCSTEPSIZE	1024u
#define GCSWEEPMAX	40
#define GCSWEEPCOST	10
#define GCFINALIZECOST	100

/* Macros to set GCobj colors and flags. */
#define white2gray(x)		((x)->gch.marked &= (uint8_t)~LJ_GC_WHITES)
#define gray2black(x)		((x)->gch.marked |= LJ_GC_BLACK)
#define isfinalized(u)		((u)->marked & LJ_GC_FINALIZED)

/* -- Mark phase ---------------------------------------------------------- */

/* Mark a TValue (if needed). */
#define gc_marktv(g, tv) \
  { lj_assertG(!tvisgcv(tv) || (~itype(tv) == gcval(tv)->gch.gct), \
	       "TValue and GC type mismatch"); \
    if (tviswhite(tv)) gc_mark(g, gcV(tv)); }

/* Mark a GCobj (if needed). */
#define gc_markobj(g, o) \
  { if (iswhite(obj2gco(o))) gc_mark(g, obj2gco(o)); }

/* Mark a string object. */
#define gc_mark_str(s)		((s)->marked &= (uint8_t)~LJ_GC_WHITES)

/* Mark a white GCobj. */
static void gc_mark(global_State *g, GCobj *o)
{
  int gct = o->gch.gct;
  lj_assertG(iswhite(o), "mark of non-white object");
  lj_assertG(!isdead(g, o), "mark of dead object");
  white2gray(o);
  if (LJ_UNLIKELY(gct == ~LJ_TUDATA)) {
    GCtab *mt = tabref(gco2ud(o)->metatable);
    gray2black(o);  /* Userdata are never gray. */
    if (mt) gc_markobj(g, mt);
    gc_markobj(g, tabref(gco2ud(o)->env));
    if (LJ_HASBUFFER && gco2ud(o)->udtype == UDTYPE_BUFFER) {
      SBufExt *sbx = (SBufExt *)uddata(gco2ud(o));
      if (sbufiscow(sbx) && gcref(sbx->cowref))
	gc_markobj(g, gcref(sbx->cowref));
      if (gcref(sbx->dict_str))
	gc_markobj(g, gcref(sbx->dict_str));
      if (gcref(sbx->dict_mt))
	gc_markobj(g, gcref(sbx->dict_mt));
    }
  } else if (LJ_UNLIKELY(gct == ~LJ_TUPVAL)) {
    GCupval *uv = gco2uv(o);
    gc_marktv(g, uvval(uv));
    if (uv->closed)
      gray2black(o);  /* Closed upvalues are never gray. */
  } else if (gct != ~LJ_TSTR && gct != ~LJ_TCDATA) {
    lj_assertG(gct == ~LJ_TFUNC || gct == ~LJ_TTAB ||
	       gct == ~LJ_TTHREAD || gct == ~LJ_TPROTO || gct == ~LJ_TTRACE,
	       "bad GC type %d", gct);
    setgcrefr(o->gch.gclist, g->gc.gray);
    setgcref(g->gc.gray, o);
  }
}

/* Mark GC roots. */
static void gc_mark_gcroot(global_State *g)
{
  ptrdiff_t i;
  for (i = 0; i < GCROOT_MAX; i++)
    if (gcref(g->gcroot[i]) != NULL)
      gc_markobj(g, gcref(g->gcroot[i]));
}

/* Mark recently allocated GC objects (protected across an emergency GC). */
static void gc_mark_recent(global_State *g)
{
  if (g->gc.recent != NULL) {
    MSize i, n = g->gc.recent_top;
    for (i = 0; i < n; i++) {
      GCobj *o = gcref(g->gc.recent[i]);
      if (o != NULL && iswhite(o))
	gc_mark(g, o);
    }
  }
}

/* Start a GC cycle and mark the root set. */
static void gc_mark_start(global_State *g)
{
  setgcrefnull(g->gc.gray);
  setgcrefnull(g->gc.grayagain);
  setgcrefnull(g->gc.weak);
  gc_markobj(g, mainthread(g));
  gc_markobj(g, tabref(mainthread(g)->env));
  gc_markobj(g, vmthread(g));
  gc_marktv(g, &g->registrytv);
  gc_mark_gcroot(g);
  gc_mark_recent(g);
  g->gc.state = GCSpropagate;
}

/* Mark open upvalues. */
static void gc_mark_uv(global_State *g)
{
  GCupval *uv;
  for (uv = uvnext(&g->uvhead); uv != &g->uvhead; uv = uvnext(uv)) {
    lj_assertG(uvprev(uvnext(uv)) == uv && uvnext(uvprev(uv)) == uv,
	       "broken upvalue chain");
    if (isgray(obj2gco(uv)))
      gc_marktv(g, uvval(uv));
  }
}

/* Mark userdata in mmudata list. */
static void gc_mark_mmudata(global_State *g)
{
  GCobj *root = gcref(g->gc.mmudata);
  GCobj *u = root;
  if (u) {
    do {
      u = gcnext(u);
      makewhite(g, u);  /* Could be from previous GC. */
      gc_mark(g, u);
    } while (u != root);
  }
}

/* Separate userdata objects to be finalized to mmudata list. */
size_t lj_gc_separateudata(global_State *g, int all)
{
  size_t m = 0;
  GCRef *p = &mainthread(g)->nextgc;
  GCobj *o;
  while ((o = gcref(*p)) != NULL) {
    if (!(iswhite(o) || all) || isfinalized(gco2ud(o))) {
      p = &o->gch.nextgc;  /* Nothing to do. */
    } else if (!lj_meta_fastg(g, tabref(gco2ud(o)->metatable), MM_gc)) {
      markfinalized(o);  /* Done, as there's no __gc metamethod. */
      p = &o->gch.nextgc;
    } else {  /* Otherwise move userdata to be finalized to mmudata list. */
      m += sizeudata(gco2ud(o));
      markfinalized(o);
      *p = o->gch.nextgc;
      if (gcref(g->gc.mmudata)) {  /* Link to end of mmudata list. */
	GCobj *root = gcref(g->gc.mmudata);
	setgcrefr(o->gch.nextgc, root->gch.nextgc);
	setgcref(root->gch.nextgc, o);
	setgcref(g->gc.mmudata, o);
      } else {  /* Create circular list. */
	setgcref(o->gch.nextgc, o);
	setgcref(g->gc.mmudata, o);
      }
    }
  }
  return m;
}

/* -- Propagation phase --------------------------------------------------- */

/* Traverse a table. */
static int gc_traverse_tab(global_State *g, GCtab *t)
{
  int weak = 0;
  cTValue *mode;
  GCtab *mt = tabref(t->metatable);
  if (mt)
    gc_markobj(g, mt);
  mode = lj_meta_fastg(g, mt, MM_mode);
  if (mode && tvisstr(mode)) {  /* Valid __mode field? */
    const char *modestr = strVdata(mode);
    int c;
    while ((c = *modestr++)) {
      if (c == 'k') weak |= LJ_GC_WEAKKEY;
      else if (c == 'v') weak |= LJ_GC_WEAKVAL;
    }
    if (weak) {  /* Weak tables are cleared in the atomic phase. */
#if LJ_HASFFI
      if (gcref(g->gcroot[GCROOT_FFI_FIN]) == obj2gco(t)) {
	weak = (int)(~0u & ~LJ_GC_WEAKVAL);
      } else
#endif
      {
	t->marked = (uint8_t)((t->marked & ~LJ_GC_WEAK) | weak);
	setgcrefr(t->gclist, g->gc.weak);
	setgcref(g->gc.weak, obj2gco(t));
      }
    }
  }
  if (weak == LJ_GC_WEAK)  /* Nothing to mark if both keys/values are weak. */
    return 1;
  if (!(weak & LJ_GC_WEAKVAL)) {  /* Mark array part. */
    MSize i, asize = t->asize;
    for (i = 0; i < asize; i++)
      gc_marktv(g, arrayslot(t, i));
  }
  if (t->hmask > 0) {  /* Mark hash part. */
    Node *node = noderef(t->node);
    MSize i, hmask = t->hmask;
    for (i = 0; i <= hmask; i++) {
      Node *n = &node[i];
      if (!tvisnil(&n->val)) {  /* Mark non-empty slot. */
	lj_assertG(!tvisnil(&n->key), "mark of nil key in non-empty slot");
	if (!(weak & LJ_GC_WEAKKEY)) gc_marktv(g, &n->key);
	if (!(weak & LJ_GC_WEAKVAL)) gc_marktv(g, &n->val);
      }
    }
  }
  return weak;
}

/* Traverse a function. */
static void gc_traverse_func(global_State *g, GCfunc *fn)
{
  gc_markobj(g, tabref(fn->c.env));
  if (isluafunc(fn)) {
    uint32_t i;
    lj_assertG(fn->l.nupvalues <= funcproto(fn)->sizeuv,
	       "function upvalues out of range");
    gc_markobj(g, funcproto(fn));
    for (i = 0; i < fn->l.nupvalues; i++)  /* Mark Lua function upvalues. */
      gc_markobj(g, &gcref(fn->l.uvptr[i])->uv);
  } else {
    uint32_t i;
    for (i = 0; i < fn->c.nupvalues; i++)  /* Mark C function upvalues. */
      gc_marktv(g, &fn->c.upvalue[i]);
  }
}

#if LJ_HASJIT
/* Mark a trace. */
static void gc_marktrace(global_State *g, TraceNo traceno)
{
  GCobj *o = obj2gco(traceref(G2J(g), traceno));
  lj_assertG(traceno != G2J(g)->cur.traceno, "active trace escaped");
  if (iswhite(o)) {
    white2gray(o);
    setgcrefr(o->gch.gclist, g->gc.gray);
    setgcref(g->gc.gray, o);
  }
}

/* Traverse a trace. */
static void gc_traverse_trace(global_State *g, GCtrace *T)
{
  IRRef ref;
  if (T->traceno == 0) return;
  for (ref = T->nk; ref < REF_TRUE; ref++) {
    IRIns *ir = &T->ir[ref];
    if (ir->o == IR_KGC)
      gc_markobj(g, ir_kgc(ir));
    if (irt_is64(ir->t) && ir->o != IR_KNULL)
      ref++;
  }
  if (T->link) gc_marktrace(g, T->link);
  if (T->nextroot) gc_marktrace(g, T->nextroot);
  if (T->nextside) gc_marktrace(g, T->nextside);
  gc_markobj(g, gcref(T->startpt));
}

/* The current trace is a GC root while not anchored in the prototype (yet). */
#define gc_traverse_curtrace(g)	gc_traverse_trace(g, &G2J(g)->cur)
#else
#define gc_traverse_curtrace(g)	UNUSED(g)
#endif

/* Traverse a prototype. */
static void gc_traverse_proto(global_State *g, GCproto *pt)
{
  ptrdiff_t i;
  gc_mark_str(proto_chunkname(pt));
  for (i = -(ptrdiff_t)pt->sizekgc; i < 0; i++)  /* Mark collectable consts. */
    gc_markobj(g, proto_kgc(pt, i));
#if LJ_HASJIT
  if (pt->trace) gc_marktrace(g, pt->trace);
#endif
}

/* Traverse the frame structure of a stack. */
static MSize gc_traverse_frames(global_State *g, lua_State *th)
{
  TValue *frame, *top = th->top-1, *bot = tvref(th->stack);
  /* Note: extra vararg frame not skipped, marks function twice (harmless). */
  for (frame = th->base-1; frame > bot+LJ_FR2; frame = frame_prev(frame)) {
    GCfunc *fn = frame_func(frame);
    TValue *ftop = frame;
    if (isluafunc(fn)) ftop += funcproto(fn)->framesize;
    if (ftop > top) top = ftop;
    if (!LJ_FR2) gc_markobj(g, fn);  /* Need to mark hidden function (or L). */
  }
  top++;  /* Correct bias of -1 (frame == base-1). */
  if (top > tvref(th->maxstack)) top = tvref(th->maxstack);
  return (MSize)(top - bot);  /* Return minimum needed stack size. */
}

/* Traverse a thread object. */
static void gc_traverse_thread(global_State *g, lua_State *th)
{
  TValue *o, *top = th->top;
  if (tvref(th->stack) != NULL && th->base != NULL) {
    for (o = tvref(th->stack)+1+LJ_FR2; o < top; o++)
      gc_marktv(g, o);
    if (g->gc.state == GCSatomic) {
      top = tvref(th->stack) + th->stacksize;
      for (; o < top; o++)  /* Clear unmarked slots. */
	setnilV(o);
    }
    {
      MSize used = gc_traverse_frames(g, th);
      if (!g->gc.no_shrink)
	lj_state_shrinkstack(th, used);
    }
  }
  gc_markobj(g, tabref(th->env));
}

/* Propagate one gray object. Traverse it and turn it black. */
static size_t propagatemark(global_State *g)
{
  GCobj *o = gcref(g->gc.gray);
  int gct = o->gch.gct;
  lj_assertG(isgray(o), "propagation of non-gray object");
  gray2black(o);
  setgcrefr(g->gc.gray, o->gch.gclist);  /* Remove from gray list. */
  if (LJ_LIKELY(gct == ~LJ_TTAB)) {
    GCtab *t = gco2tab(o);
    if (gc_traverse_tab(g, t) > 0)
      black2gray(o);  /* Keep weak tables gray. */
    return sizeof(GCtab) + sizeof(TValue) * t->asize +
			   (t->hmask ? sizeof(Node) * (t->hmask + 1) : 0);
  } else if (LJ_LIKELY(gct == ~LJ_TFUNC)) {
    GCfunc *fn = gco2func(o);
    gc_traverse_func(g, fn);
    return isluafunc(fn) ? sizeLfunc((MSize)fn->l.nupvalues) :
			   sizeCfunc((MSize)fn->c.nupvalues);
  } else if (LJ_LIKELY(gct == ~LJ_TPROTO)) {
    GCproto *pt = gco2pt(o);
    gc_traverse_proto(g, pt);
    return pt->sizept;
  } else if (LJ_LIKELY(gct == ~LJ_TTHREAD)) {
    lua_State *th = gco2th(o);
    setgcrefr(th->gclist, g->gc.grayagain);
    setgcref(g->gc.grayagain, o);
    black2gray(o);  /* Threads are never black. */
    gc_traverse_thread(g, th);
    return sizeof(lua_State) + sizeof(TValue) * th->stacksize;
  } else {
#if LJ_HASJIT
    GCtrace *T = gco2trace(o);
    gc_traverse_trace(g, T);
    return ((sizeof(GCtrace)+7)&~7) + (T->nins-T->nk)*sizeof(IRIns) +
	   T->nsnap*sizeof(SnapShot) + T->nsnapmap*sizeof(SnapEntry);
#else
    lj_assertG(0, "bad GC type %d", gct);
    return 0;
#endif
  }
}

/* Propagate all gray objects. */
static size_t gc_propagate_gray(global_State *g)
{
  size_t m = 0;
  while (gcref(g->gc.gray) != NULL)
    m += propagatemark(g);
  return m;
}

/* -- Sweep phase --------------------------------------------------------- */

/* Type of GC free functions. */
typedef void (LJ_FASTCALL *GCFreeFunc)(global_State *g, GCobj *o);

/* GC free functions for LJ_TSTR .. LJ_TUDATA. ORDER LJ_T */
static const GCFreeFunc gc_freefunc[] = {
  (GCFreeFunc)lj_str_free,
  (GCFreeFunc)lj_func_freeuv,
  (GCFreeFunc)lj_state_free,
  (GCFreeFunc)lj_func_freeproto,
  (GCFreeFunc)lj_func_free,
#if LJ_HASJIT
  (GCFreeFunc)lj_trace_free,
#else
  (GCFreeFunc)0,
#endif
#if LJ_HASFFI
  (GCFreeFunc)lj_cdata_free,
#else
  (GCFreeFunc)0,
#endif
  (GCFreeFunc)lj_tab_free,
  (GCFreeFunc)lj_udata_free
};

/* Full sweep of a GC list. */
#define gc_fullsweep(g, p)	gc_sweep(g, (p), ~(uint32_t)0)

/* Partial sweep of a GC list. */
static GCRef *gc_sweep(global_State *g, GCRef *p, uint32_t lim)
{
  /* Mask with other white and LJ_GC_FIXED. Or LJ_GC_SFIXED on shutdown. */
  int ow = otherwhite(g);
  GCobj *o;
  while ((o = gcref(*p)) != NULL && lim-- > 0) {
    if (o->gch.gct == ~LJ_TTHREAD)  /* Need to sweep open upvalues, too. */
      gc_fullsweep(g, &gco2th(o)->openupval);
    if (((o->gch.marked ^ LJ_GC_WHITES) & ow)) {  /* Black or current white? */
      lj_assertG(!isdead(g, o) || (o->gch.marked & LJ_GC_FIXED),
		 "sweep of undead object");
      makewhite(g, o);  /* Value is alive, change to the current white. */
      p = &o->gch.nextgc;
    } else {  /* Otherwise value is dead, free it. */
      lj_assertG(isdead(g, o) || ow == LJ_GC_SFIXED,
		 "sweep of unlive object");
      setgcrefr(*p, o->gch.nextgc);
      if (o == gcref(g->gc.root))
	setgcrefr(g->gc.root, o->gch.nextgc);  /* Adjust list anchor. */
      gc_freefunc[o->gch.gct - ~LJ_TSTR](g, o);
    }
  }
  return p;
}

/* Sweep one string interning table chain. Preserves hashalg bit. */
static void gc_sweepstr(global_State *g, GCRef *chain)
{
  /* Mask with other white and LJ_GC_FIXED. Or LJ_GC_SFIXED on shutdown. */
  int ow = otherwhite(g);
  uintptr_t u = gcrefu(*chain);
  GCRef q;
  GCRef *p = &q;
  GCobj *o;
  setgcrefp(q, (u & ~(uintptr_t)1));
  while ((o = gcref(*p)) != NULL) {
    if (((o->gch.marked ^ LJ_GC_WHITES) & ow)) {  /* Black or current white? */
      lj_assertG(!isdead(g, o) || (o->gch.marked & LJ_GC_FIXED),
		 "sweep of undead string");
      makewhite(g, o);  /* String is alive, change to the current white. */
      p = &o->gch.nextgc;
    } else {  /* Otherwise string is dead, free it. */
      lj_assertG(isdead(g, o) || ow == LJ_GC_SFIXED,
		 "sweep of unlive string");
      setgcrefr(*p, o->gch.nextgc);
      lj_str_free(g, gco2str(o));
    }
  }
  setgcrefp(*chain, (gcrefu(q) | (u & 1)));
}

/* Check whether we can clear a key or a value slot from a table. */
static int gc_mayclear(cTValue *o, int val)
{
  if (tvisgcv(o)) {  /* Only collectable objects can be weak references. */
    if (tvisstr(o)) {  /* But strings cannot be used as weak references. */
      gc_mark_str(strV(o));  /* And need to be marked. */
      return 0;
    }
    if (iswhite(gcV(o)))
      return 1;  /* Object is about to be collected. */
    if (tvisudata(o) && val && isfinalized(udataV(o)))
      return 1;  /* Finalized userdata is dropped only from values. */
  }
  return 0;  /* Cannot clear. */
}

/* Clear collected entries from weak tables. */
static void gc_clearweak(global_State *g, GCobj *o)
{
  UNUSED(g);
  while (o) {
    GCtab *t = gco2tab(o);
    lj_assertG((t->marked & LJ_GC_WEAK), "clear of non-weak table");
    if ((t->marked & LJ_GC_WEAKVAL)) {
      MSize i, asize = t->asize;
      for (i = 0; i < asize; i++) {
	/* Clear array slot when value is about to be collected. */
	TValue *tv = arrayslot(t, i);
	if (gc_mayclear(tv, 1))
	  setnilV(tv);
      }
    }
    if (t->hmask > 0) {
      Node *node = noderef(t->node);
      MSize i, hmask = t->hmask;
      for (i = 0; i <= hmask; i++) {
	Node *n = &node[i];
	/* Clear hash slot when key or value is about to be collected. */
	if (!tvisnil(&n->val) && (gc_mayclear(&n->key, 0) ||
				  gc_mayclear(&n->val, 1)))
	  setnilV(&n->val);
      }
    }
    o = gcref(t->gclist);
  }
}

/* Call a userdata or cdata finalizer. */
static void gc_call_finalizer(global_State *g, lua_State *L,
			      cTValue *mo, GCobj *o)
{
  /* Save and restore lots of state around the __gc callback. */
  uint8_t oldh = hook_save(g);
  GCSize oldt = g->gc.threshold;
  uint8_t old_busy = g->gc.gc_busy;
  uint8_t old_limbusy = g->gc.limit_busy;
  uint8_t old_nosh = g->gc.no_shrink;
  uint8_t old_nofin = g->gc.no_finalize;
  uint8_t old_bypass = g->gc.limit_bypass;
  int errcode;
  lua_State *VL = vmthread(g);
  TValue *top;
  lj_trace_abort(g);
  hook_entergc(g);  /* Disable hooks and new traces during __gc. */
  if (LJ_HASPROFILE && (oldh & HOOK_PROFILE)) lj_dispatch_update(g, 0);
  g->gc.threshold = LJ_MAX_MEM;  /* Prevent GC steps. */
  top = VL->top;
  copyTV(VL, top++, mo);
  if (LJ_FR2) setnilV(top++);
  setgcV(VL, top, o, ~o->gch.gct);
  VL->top = top+1;
  errcode = lj_vm_pcall(VL, top, 1+0, -1);  /* Stack: |mo|o| -> | */
  /* OOM errors clear GC busy/emergency flags in lj_err_mem(), even if the
  ** error is caught by this pcall or by the finalizer itself. Restore them.
  */
  g->gc.gc_busy = old_busy;
  g->gc.limit_busy = old_limbusy;
  g->gc.no_shrink = old_nosh;
  g->gc.no_finalize = old_nofin;
  g->gc.limit_bypass = old_bypass;
  setgcref(g->cur_L, obj2gco(L));
  hook_restore(g, oldh);
  if (LJ_HASPROFILE && (oldh & HOOK_PROFILE)) lj_dispatch_update(g, 0);
  g->gc.threshold = oldt;  /* Restore GC threshold. */
  if (errcode) {
    TValue tmp;
    copyTV(VL, &tmp, VL->top-1);
    VL->top--;
    lj_vmevent_send(g, ERRFIN,
      copyTV(V, V->top++, &tmp);
    );
  }
}

/* Finalize one userdata or cdata object from the mmudata list. */
static void gc_finalize(lua_State *L)
{
  global_State *g = G(L);
  GCobj *o = gcnext(gcref(g->gc.mmudata));
  cTValue *mo;
  lj_assertG(tvref(g->jit_base) == NULL, "finalizer called on trace");
  /* Unchain from list of userdata to be finalized. */
  if (o == gcref(g->gc.mmudata))
    setgcrefnull(g->gc.mmudata);
  else
    setgcrefr(gcref(g->gc.mmudata)->gch.nextgc, o->gch.nextgc);
#if LJ_HASFFI
  if (o->gch.gct == ~LJ_TCDATA) {
    TValue tmp, *tv;
    /* Add cdata back to the GC list and make it white. */
    setgcrefr(o->gch.nextgc, g->gc.root);
    setgcref(g->gc.root, o);
    makewhite(g, o);
    o->gch.marked &= (uint8_t)~LJ_GC_CDATA_FIN;
    /* Resolve finalizer. */
    setcdataV(L, &tmp, gco2cd(o));
    tv = lj_tab_set(L, tabref(g->gcroot[GCROOT_FFI_FIN]), &tmp);
    if (!tvisnil(tv)) {
      copyTV(L, &tmp, tv);
      setnilV(tv);  /* Clear entry in finalizer table. */
      gc_call_finalizer(g, L, &tmp, o);
    }
    return;
  }
#endif
  /* Add userdata back to the main userdata list and make it white. */
  setgcrefr(o->gch.nextgc, mainthread(g)->nextgc);
  setgcref(mainthread(g)->nextgc, o);
  makewhite(g, o);
  /* Resolve the __gc metamethod. */
  mo = lj_meta_fastg(g, tabref(gco2ud(o)->metatable), MM_gc);
  if (mo)
    gc_call_finalizer(g, L, mo, o);
}

/* Finalize all userdata objects from mmudata list. */
void lj_gc_finalize_udata(lua_State *L)
{
  while (gcref(G(L)->gc.mmudata) != NULL)
    gc_finalize(L);
}

#if LJ_HASFFI
/* Finalize all cdata objects from finalizer table. */
void lj_gc_finalize_cdata(lua_State *L)
{
  global_State *g = G(L);
  GCtab *t = tabref(g->gcroot[GCROOT_FFI_FIN]);
  Node *node = noderef(t->node);
  ptrdiff_t i;
  setgcrefnull(t->metatable);  /* Mark finalizer table as disabled. */
  for (i = (ptrdiff_t)t->hmask; i >= 0; i--)
    if (!tvisnil(&node[i].val) && tviscdata(&node[i].key)) {
      GCobj *o = gcV(&node[i].key);
      TValue tmp;
      makewhite(g, o);
      o->gch.marked &= (uint8_t)~LJ_GC_CDATA_FIN;
      copyTV(L, &tmp, &node[i].val);
      setnilV(&node[i].val);
      gc_call_finalizer(g, L, &tmp, o);
    }
}
#endif

/* Free all remaining GC objects. */
void lj_gc_freeall(global_State *g)
{
  MSize i;
  /* Free everything, except super-fixed objects (the main thread). */
  g->gc.currentwhite = LJ_GC_WHITES | LJ_GC_SFIXED;
  gc_fullsweep(g, &g->gc.root);
  for (i = g->str.mask; i != ~(MSize)0; i--)  /* Free all string hash chains. */
    gc_sweepstr(g, &g->str.tab[i]);
}

/* -- Collector ----------------------------------------------------------- */

/* Atomic part of the GC cycle, transitioning from mark to sweep phase. */
static void atomic(global_State *g, lua_State *L)
{
  size_t udsize;

  gc_mark_uv(g);  /* Need to remark open upvalues (the thread may be dead). */
  gc_propagate_gray(g);  /* Propagate any left-overs. */

  setgcrefr(g->gc.gray, g->gc.weak);  /* Empty the list of weak tables. */
  setgcrefnull(g->gc.weak);
  lj_assertG(!iswhite(obj2gco(mainthread(g))), "main thread turned white");
  gc_markobj(g, L);  /* Mark running thread. */
#if LJ_HASFFI
  if (ctype_ctsG(g) && ctype_ctsG(g)->L)  /* Mark cts->L thread. */
    gc_markobj(g, ctype_ctsG(g)->L);
#endif
  gc_traverse_curtrace(g);  /* Traverse current trace. */
  gc_mark_gcroot(g);  /* Mark GC roots (again). */
  gc_propagate_gray(g);  /* Propagate all of the above. */

  setgcrefr(g->gc.gray, g->gc.grayagain);  /* Empty the 2nd chance list. */
  setgcrefnull(g->gc.grayagain);
  gc_propagate_gray(g);  /* Propagate it. */

  udsize = lj_gc_separateudata(g, 0);  /* Separate userdata to be finalized. */
  gc_mark_mmudata(g);  /* Mark them. */
  udsize += gc_propagate_gray(g);  /* And propagate the marks. */

  /* All marking done, clear weak tables. */
  gc_clearweak(g, gcref(g->gc.weak));

  if (!g->gc.no_shrink)
    lj_buf_shrink(L, &g->tmpbuf);  /* Shrink temp buffer. */

  /* Prepare for sweep phase. */
  g->gc.currentwhite = (uint8_t)otherwhite(g);  /* Flip current white. */
  g->strempty.marked = g->gc.currentwhite;
  setmref(g->gc.sweep, &g->gc.root);
  g->gc.estimate = g->gc.total - (GCSize)udsize;  /* Initial estimate. */
}

/* GC state machine. Returns a cost estimate for each step performed. */
static size_t gc_onestep(lua_State *L)
{
  global_State *g = G(L);
  switch (g->gc.state) {
  case GCSpause:
    gc_mark_start(g);  /* Start a new GC cycle by marking all GC roots. */
    return 0;
  case GCSpropagate:
    if (gcref(g->gc.gray) != NULL)
      return propagatemark(g);  /* Propagate one gray object. */
    g->gc.state = GCSatomic;  /* End of mark phase. */
    return 0;
  case GCSatomic:
    if (tvref(g->jit_base))  /* Don't run atomic phase on trace. */
      return LJ_MAX_MEM;
    atomic(g, L);
    g->gc.state = GCSsweepstring;  /* Start of sweep phase. */
    g->gc.sweepstr = 0;
    return 0;
  case GCSsweepstring: {
    GCSize old = g->gc.total;
    gc_sweepstr(g, &g->str.tab[g->gc.sweepstr++]);  /* Sweep one chain. */
    if (g->gc.sweepstr > g->str.mask)
      g->gc.state = GCSsweep;  /* All string hash chains sweeped. */
    lj_assertG(old >= g->gc.total, "sweep increased memory");
    g->gc.estimate -= old - g->gc.total;
    return GCSWEEPCOST;
    }
  case GCSsweep: {
    GCSize old = g->gc.total;
    setmref(g->gc.sweep, gc_sweep(g, mref(g->gc.sweep, GCRef), GCSWEEPMAX));
    lj_assertG(old >= g->gc.total, "sweep increased memory");
    g->gc.estimate -= old - g->gc.total;
    if (gcref(*mref(g->gc.sweep, GCRef)) == NULL) {
      if (!g->gc.no_shrink &&
	  g->str.num <= (g->str.mask >> 2) && g->str.mask > LJ_MIN_STRTAB*2-1)
	lj_str_resize(L, g->str.mask >> 1);  /* Shrink string table. */
      if (gcref(g->gc.mmudata)) {  /* Need any finalizations? */
	g->gc.state = GCSfinalize;
      } else {  /* Otherwise skip this phase to help the JIT. */
	g->gc.state = GCSpause;  /* End of GC cycle. */
	g->gc.debt = 0;
	g->gc.cycles++;
      }
    }
    return GCSWEEPMAX*GCSWEEPCOST;
    }
  case GCSfinalize:
    if (gcref(g->gc.mmudata) != NULL && !g->gc.no_finalize) {
      GCSize old = g->gc.total;
      if (tvref(g->jit_base))  /* Don't call finalizers on trace. */
	return LJ_MAX_MEM;
      gc_finalize(L);  /* Finalize one userdata object. */
      if (old >= g->gc.total && g->gc.estimate > old - g->gc.total)
	g->gc.estimate -= old - g->gc.total;
      if (g->gc.estimate > GCFINALIZECOST)
	g->gc.estimate -= GCFINALIZECOST;
      return GCFINALIZECOST;
    }
    g->gc.state = GCSpause;  /* End of GC cycle. */
    g->gc.debt = 0;
    g->gc.cycles++;
    return 0;
  default:
    lj_assertG(0, "bad GC state");
    return 0;
  }
}

/* Cap the GC threshold when an allocator limit is active. This keeps
** GC safe points frequent enough so the recent allocation list is cleared
** and does not pin ordinary garbage until an emergency GC.
*/
static LJ_AINLINE void gc_limit_threshold(global_State *g)
{
  if (g->gc.alloclimit != 0 && g->gc.threshold != LJ_MAX_MEM &&
      g->gc.threshold > g->gc.alloclimit)
    g->gc.threshold = g->gc.alloclimit;
}

/* Set the GC threshold, remembering any uncapped threshold while a limit is
** active so raising/clearing the limit restores the original pacing.
*/
void lj_gc_setthreshold(global_State *g, GCSize threshold)
{
  if (threshold == LJ_MAX_MEM) {
    g->gc.threshold = LJ_MAX_MEM;
    return;
  }
  if (g->gc.alloclimit != 0) {
    g->gc.saved_threshold = threshold;
    g->gc.threshold_saved = 1;
  } else {
    g->gc.threshold_saved = 0;
  }
  g->gc.threshold = threshold;
  gc_limit_threshold(g);
}

/* Internal full GC cycle. Does not clear the recent list. */
static void gc_fullgc_(lua_State *L)
{
  global_State *g = G(L);
  int32_t ostate = g->vmstate;
  g->gc.gc_busy++;
  setvmstate(g, GC);
  if (g->gc.state <= GCSatomic) {  /* Caught somewhere in the middle. */
    setmref(g->gc.sweep, &g->gc.root);  /* Sweep everything (preserving it). */
    setgcrefnull(g->gc.gray);  /* Reset lists from partial propagation. */
    setgcrefnull(g->gc.grayagain);
    setgcrefnull(g->gc.weak);
    g->gc.state = GCSsweepstring;  /* Fast forward to the sweep phase. */
    g->gc.sweepstr = 0;
  }
  while (g->gc.state == GCSsweepstring || g->gc.state == GCSsweep)
    gc_onestep(L);  /* Finish sweep. */
  lj_assertG(g->gc.state == GCSfinalize || g->gc.state == GCSpause,
	     "bad GC state");
  /* Now perform a full GC. */
  g->gc.state = GCSpause;
  do { gc_onestep(L); } while (g->gc.state != GCSpause);
  lj_gc_setthreshold(g, (g->gc.estimate/100) * g->gc.pause);
  g->vmstate = ostate;
  g->gc.gc_busy--;
}

/* Run an emergency GC, preserving GC flags and threshold. */
static void gc_emergency_run(lua_State *L)
{
  global_State *g = G(L);
  GCSize oldt = g->gc.threshold;
  GCSize oldsaved = g->gc.saved_threshold;
  uint8_t oldsave = g->gc.threshold_saved;
  uint8_t old_nofin = g->gc.no_finalize;
  uint8_t old_noshrink = g->gc.no_shrink;
  if (curr_funcisL(L))
    L->top = curr_topL(L);
  g->gc.limit_busy = 1;
  g->gc.no_finalize = 1;
  g->gc.no_shrink = 1;
  gc_fullgc_(L);
  g->gc.limit_gc++;
  g->gc.limit_pending = 0;
  lj_gc_recent_clear(g);
  g->gc.no_finalize = old_nofin;
  g->gc.no_shrink = old_noshrink;
  g->gc.limit_busy = 0;
  g->gc.saved_threshold = oldsaved;
  g->gc.threshold_saved = oldsave;
  g->gc.threshold = oldt;
  gc_limit_threshold(g);
}

/* Perform emergency GC for the allocator limit. Returns 1 if GC ran. */
static int gc_emergency(lua_State *L)
{
  global_State *g = G(L);
  if (g->gc.gc_busy || g->gc.limit_busy || g->gc.limit_suspend ||
      g->gc.limit_bypass || g->gc.recent == NULL ||
      tvref(g->jit_base) ||
      g->vmstate == ~LJ_VMST_RECORD ||
      g->vmstate == ~LJ_VMST_OPT ||
      g->vmstate == ~LJ_VMST_ASM) {
    g->gc.limit_pending = 1;
    if (g->gc.threshold != LJ_MAX_MEM && g->gc.threshold > g->gc.total)
      g->gc.threshold = 0;
    return 0;
  }
  gc_emergency_run(L);
  return 1;
}

/* Perform a limited amount of incremental GC steps. */
int LJ_FASTCALL lj_gc_step(lua_State *L)
{
  global_State *g = G(L);
  GCSize lim, oldt = g->gc.threshold;
  int32_t ostate = g->vmstate;
  if (g->gc.limit_pending && !g->gc.gc_busy && !tvref(g->jit_base) &&
      !g->gc.limit_suspend) {
    gc_emergency_run(L);
    if (oldt != LJ_MAX_MEM)
      lj_gc_setthreshold(g, (g->gc.estimate/100) * g->gc.pause);
    return 1;
  }
  if (g->gc.alloclimit != 0 && !g->gc.gc_busy)
    lj_gc_recent_clear(g);
  g->gc.gc_busy++;
  setvmstate(g, GC);
  lim = (GCSTEPSIZE/100) * g->gc.stepmul;
  if (lim == 0)
    lim = LJ_MAX_MEM;
  if (g->gc.total > g->gc.threshold)
    g->gc.debt += g->gc.total - g->gc.threshold;
  do {
    lim -= (GCSize)gc_onestep(L);
    if (g->gc.state == GCSpause) {
      lj_gc_setthreshold(g, (g->gc.estimate/100) * g->gc.pause);
      g->vmstate = ostate;
      g->gc.gc_busy--;
      if (!tvref(g->jit_base) && g->gc.alloclimit != 0)
	lj_gc_recent_clear(g);
      return 1;  /* Finished a GC cycle. */
    }
  } while (sizeof(lim) == 8 ? ((int64_t)lim > 0) : ((int32_t)lim > 0));
  g->vmstate = ostate;
  g->gc.gc_busy--;
  if (g->gc.debt < GCSTEPSIZE) {
    lj_gc_setthreshold(g, g->gc.total + GCSTEPSIZE);
    return -1;
  } else {
    g->gc.debt -= GCSTEPSIZE;
    lj_gc_setthreshold(g, g->gc.total);
    return 0;
  }
}

/* Ditto, but fix the stack top first. */
void LJ_FASTCALL lj_gc_step_fixtop(lua_State *L)
{
  if (curr_funcisL(L)) L->top = curr_topL(L);
  lj_gc_step(L);
}

#if LJ_HASJIT
/* Perform multiple GC steps. Called from JIT-compiled code. */
int LJ_FASTCALL lj_gc_step_jit(global_State *g, MSize steps)
{
  lua_State *L = gco2th(gcref(g->cur_L));
  L->base = tvref(G(L)->jit_base);
  L->top = curr_topL(L);
  while (steps-- > 0 && lj_gc_step(L) == 0)
    ;
  /* Return 1 to force a trace exit. */
  return (G(L)->gc.state == GCSatomic || G(L)->gc.state == GCSfinalize);
}
#endif

/* Perform a full GC cycle. */
void lj_gc_fullgc(lua_State *L)
{
  global_State *g = G(L);
  g->gc.limit_pending = 0;
  if (g->gc.alloclimit != 0)
    lj_gc_recent_clear(g);
  gc_fullgc_(L);
}

/* -- Write barriers ------------------------------------------------------ */

/* Move the GC propagation frontier forward. */
void lj_gc_barrierf(global_State *g, GCobj *o, GCobj *v)
{
  lj_assertG(isblack(o) && iswhite(v) && !isdead(g, v) && !isdead(g, o),
	     "bad object states for forward barrier");
  lj_assertG(g->gc.state != GCSfinalize && g->gc.state != GCSpause,
	     "bad GC state");
  lj_assertG(o->gch.gct != ~LJ_TTAB, "barrier object is not a table");
  /* Preserve invariant during propagation. Otherwise it doesn't matter. */
  if (g->gc.state == GCSpropagate || g->gc.state == GCSatomic)
    gc_mark(g, v);  /* Move frontier forward. */
  else
    makewhite(g, o);  /* Make it white to avoid the following barrier. */
}

/* Specialized barrier for closed upvalue. Pass &uv->tv. */
void LJ_FASTCALL lj_gc_barrieruv(global_State *g, TValue *tv)
{
#define TV2MARKED(x) \
  (*((uint8_t *)(x) - offsetof(GCupval, tv) + offsetof(GCupval, marked)))
  if (g->gc.state == GCSpropagate || g->gc.state == GCSatomic)
    gc_mark(g, gcV(tv));
  else
    TV2MARKED(tv) = (TV2MARKED(tv) & (uint8_t)~LJ_GC_COLORS) | curwhite(g);
#undef TV2MARKED
}

/* Close upvalue. Also needs a write barrier. */
void lj_gc_closeuv(global_State *g, GCupval *uv)
{
  GCobj *o = obj2gco(uv);
  /* Copy stack slot to upvalue itself and point to the copy. */
  copyTV(mainthread(g), &uv->tv, uvval(uv));
  setmref(uv->v, &uv->tv);
  uv->closed = 1;
  setgcrefr(o->gch.nextgc, g->gc.root);
  setgcref(g->gc.root, o);
  if (isgray(o)) {  /* A closed upvalue is never gray, so fix this. */
    if (g->gc.state == GCSpropagate || g->gc.state == GCSatomic) {
      gray2black(o);  /* Make it black and preserve invariant. */
      if (tviswhite(&uv->tv))
	lj_gc_barrierf(g, o, gcV(&uv->tv));
    } else {
      makewhite(g, o);  /* Make it white, i.e. sweep the upvalue. */
      lj_assertG(g->gc.state != GCSfinalize && g->gc.state != GCSpause,
		 "bad GC state");
    }
  }
}

#if LJ_HASJIT
/* Mark a trace if it's saved during the propagation phase. */
void lj_gc_barriertrace(global_State *g, uint32_t traceno)
{
  if (g->gc.state == GCSpropagate || g->gc.state == GCSatomic)
    gc_marktrace(g, traceno);
}
#endif

/* -- Recent allocation tracking ------------------------------------------ */

static LJ_AINLINE int gc_recent_iscdata(GCobj *o)
{
  return o->gch.gct == ~LJ_TCDATA;
}

static int gc_recent_contains(global_State *g, GCobj *o)
{
  MSize i, top = g->gc.recent_top;
  for (i = 0; i < top; i++)
    if (gcref(g->gc.recent[i]) == o)
      return 1;
  return 0;
}

static int gc_recent_grow(global_State *g)
{
  MSize oldcap = g->gc.recent_cap;
  uint64_t maxcap = oldcap ? (uint64_t)oldcap * 2 : 1024;
  MSize newcap;
  size_t bytes, oldbytes = 0;
  GCSize base, lim, maxbytes;
  GCRef *nr;
  int limited = 0;
  if (maxcap > (1u << 20))
    maxcap = (1u << 20);
  if (maxcap <= oldcap)
    return 0;
  newcap = (MSize)maxcap;
  if (g->gc.recent != NULL && g->gc.recent != G2GG(g)->recent_fixed)
    oldbytes = (size_t)oldcap * sizeof(GCRef);
  if (LJ_UNLIKELY(oldbytes > g->gc.total))
    return 0;
  base = g->gc.total - (GCSize)oldbytes;
  if (LJ_UNLIKELY(g->gc.alloclimit != 0 && !g->gc.limit_bypass)) {
    GCSize unit = sizeof(GCRef);
    GCSize need = ((GCSize)g->gc.recent_top + 1) * unit;
    lim = g->gc.alloclimit;
    if (base >= lim || lim - base < need) {
      g->gc.limit_hits++;
      return 0;
    }
    maxbytes = lim - base;
    if ((GCSize)newcap * unit > maxbytes) {
      newcap = (MSize)(maxbytes / unit);
      limited = 1;
    }
    if (newcap <= oldcap) {
      if (limited) g->gc.limit_hits++;
      return 0;
    }
  }
  if ((GCSize)newcap > LJ_MAX_MEM / sizeof(GCRef))
    return 0;
  bytes = (size_t)newcap * sizeof(GCRef);
  if (LJ_UNLIKELY(base > LJ_MAX_MEM - (GCSize)bytes)) {
    if (g->gc.alloclimit != 0) {
      g->gc.limit_hits++;
      g->gc.limit_errors++;
    }
    return 0;
  }
  nr = (GCRef *)g->allocf(g->allocd, NULL, 0, bytes);
  if (nr == NULL) {
    if (limited) g->gc.limit_hits++;
    return 0;
  }
  if (g->gc.recent != NULL) {
    memcpy(nr, g->gc.recent, (size_t)g->gc.recent_top * sizeof(GCRef));
    if (oldbytes) {
      g->allocf(g->allocd, g->gc.recent, oldbytes, 0);
      lj_gc_mem_unaccount(g, (GCSize)oldbytes);
    }
  }
  lj_gc_mem_account(g, (GCSize)bytes);
  g->gc.recent = nr;
  g->gc.recent_cap = newcap;
  return 1;
}

void lj_gc_recent_add_(global_State *g, GCobj *o)
{
  int iscdata = gc_recent_iscdata(o);
  if (!iscdata ? (o->gch.marked & LJ_GC_RECENT) :
		 gc_recent_contains(g, o))
    return;
  if (g->gc.recent_top >= g->gc.recent_cap) {
    if (!gc_recent_grow(g)) {
      g->gc.recent_overflow = 1;
      return;
    }
  }
  setgcref(g->gc.recent[g->gc.recent_top++], o);
  if (!iscdata)
    o->gch.marked |= LJ_GC_RECENT;
}

void lj_gc_recent_clear(global_State *g)
{
  MSize i, top = g->gc.recent_top;
  GCRef *recent = g->gc.recent;
  if (recent != NULL) {
    for (i = 0; i < top; i++) {
      GCobj *o = gcref(recent[i]);
      if (o != NULL && !gc_recent_iscdata(o))
	o->gch.marked &= (uint8_t)~LJ_GC_RECENT;
    }
  }
  g->gc.recent_top = 0;
  g->gc.recent_overflow = 0;
}

size_t lj_gc_setallocatorlimit(lua_State *L, size_t limit)
{
  global_State *g = G(L);
  size_t old = (size_t)g->gc.alloclimit;
#if !LJ_GC64
  if (limit > (size_t)LJ_MAX_MEM)
    limit = (size_t)LJ_MAX_MEM;
#endif
  if (limit != 0 && g->gc.recent == NULL) {
    g->gc.recent = G2GG(g)->recent_fixed;
    g->gc.recent_cap = (MSize)(sizeof(G2GG(g)->recent_fixed)/sizeof(GCRef));
    g->gc.recent_top = 0;
    g->gc.recent_overflow = 0;
  } else if (limit == 0 && g->gc.recent != NULL) {
    lj_gc_recent_clear(g);
    g->gc.limit_pending = 0;
    if (g->gc.recent != G2GG(g)->recent_fixed) {
      size_t bytes = (size_t)g->gc.recent_cap * sizeof(GCRef);
      g->allocf(g->allocd, g->gc.recent, bytes, 0);
      lj_gc_mem_unaccount(g, (GCSize)bytes);
    }
    g->gc.recent = NULL;
    g->gc.recent_cap = 0;
  }
  if (limit != 0 && old == 0) {
    if (g->gc.threshold != LJ_MAX_MEM) {
      g->gc.saved_threshold = g->gc.threshold;
      g->gc.threshold_saved = 1;
    } else {
      g->gc.threshold_saved = 0;
    }
  }
  g->gc.alloclimit = (GCSize)limit;
  if (limit != 0) {
    if (g->gc.threshold != LJ_MAX_MEM && g->gc.threshold_saved)
      g->gc.threshold = g->gc.saved_threshold;
    gc_limit_threshold(g);
  } else {
    if (g->gc.threshold != LJ_MAX_MEM && g->gc.threshold_saved)
      g->gc.threshold = g->gc.saved_threshold;
    g->gc.threshold_saved = 0;
  }
#if LJ_HASJIT
  if ((limit == 0 || (old != 0 && limit > old)) &&
      (G2J(g)->flags & (JIT_F_ON|JIT_F_LIMIT_OFF)) == JIT_F_LIMIT_OFF) {
    G2J(g)->flags = (G2J(g)->flags & ~(uint32_t)JIT_F_LIMIT_OFF) |
		    (uint32_t)JIT_F_ON;
    lj_dispatch_update(g, 0);
  }
#endif
  return old;
}

/* Account allocations outside the regular lj_mem_* path (JIT/FFI mcode). */
int lj_gc_mem_over_limit(global_State *g, GCSize add)
{
  if (LJ_UNLIKELY(add > LJ_MAX_MEM || g->gc.total > LJ_MAX_MEM - add))
    return 1;
  if (g->gc.alloclimit != 0 &&
      g->gc.total + add > g->gc.alloclimit)
    return 1;
  return 0;
}

/* Check an external allocation, running emergency GC if needed.
** Returns 1 if the allocation may proceed, 0 on allocator-limit failure.
** The caller must account the allocation with lj_gc_mem_account().
*/
int lj_gc_mem_try(lua_State *L, GCSize add)
{
  global_State *g = G(L);
  if (LJ_UNLIKELY(add > LJ_MAX_MEM || g->gc.total > LJ_MAX_MEM - add)) {
    if (g->gc.alloclimit != 0) {
      g->gc.limit_hits++;
      g->gc.limit_errors++;
    }
    return 0;
  }
  if (LJ_UNLIKELY(g->gc.alloclimit != 0 && !g->gc.limit_bypass &&
		   g->gc.total + add > g->gc.alloclimit)) {
    g->gc.limit_hits++;
    if (!gc_emergency(L)) {
      g->gc.limit_errors++;
      return 0;
    }
    if (LJ_UNLIKELY(g->gc.total > LJ_MAX_MEM - add ||
		     g->gc.total + add > g->gc.alloclimit)) {
      g->gc.limit_errors++;
      return 0;
    }
  }
  return 1;
}

void lj_gc_mem_ensure(lua_State *L, GCSize add)
{
  if (!lj_gc_mem_try(L, add))
    lj_err_mem(L);
}

void lj_gc_mem_account(global_State *g, GCSize add)
{
  lj_assertG(add <= LJ_MAX_MEM && g->gc.total <= LJ_MAX_MEM - add,
	     "accounting overflow");
  g->gc.total += add;
  if (g->gc.total > g->gc.peak)
    g->gc.peak = g->gc.total;
}

void lj_gc_mem_unaccount(global_State *g, GCSize sub)
{
  lj_assertG(g->gc.total >= sub, "accounting underflow");
  if (LJ_LIKELY(g->gc.total >= sub))
    g->gc.total -= sub;
}

/* -- Allocator ----------------------------------------------------------- */

/* Call pluggable memory allocator to allocate or resize a fragment. */
void *lj_mem_realloc(lua_State *L, void *p, GCSize osz, GCSize nsz)
{
  global_State *g = G(L);
  GCSize base;
  lj_assertG((osz == 0) == (p == NULL), "realloc API violation");
  if (LJ_UNLIKELY(osz > g->gc.total)) {
    lj_assertG(0, "realloc osz > total");
    osz = g->gc.total;
  }
  base = g->gc.total - osz;
  if (LJ_UNLIKELY(nsz > LJ_MAX_ALLOC || base > LJ_MAX_MEM - nsz)) {
    if (g->gc.alloclimit != 0) {
      g->gc.limit_hits++;
      g->gc.limit_errors++;
    }
    lj_err_mem(L);
  }
  if (LJ_UNLIKELY(nsz > osz && g->gc.alloclimit != 0 &&
		 !g->gc.limit_bypass && base + nsz > g->gc.alloclimit)) {
    g->gc.limit_hits++;
    if (!gc_emergency(L)) {
      g->gc.limit_errors++;
      lj_err_mem(L);
    }
    if (LJ_UNLIKELY(osz > g->gc.total)) {
      lj_assertG(0, "emergency GC changed realloc block accounting");
      osz = g->gc.total;
    }
    base = g->gc.total - osz;
    if (LJ_UNLIKELY(base > LJ_MAX_MEM - nsz ||
		     base + nsz > g->gc.alloclimit)) {
      g->gc.limit_errors++;
      lj_err_mem(L);
    }
  }
  p = g->allocf(g->allocd, p, osz, nsz);
  if (p == NULL && nsz > 0)
    lj_err_mem(L);
  lj_assertG((nsz == 0) == (p == NULL), "allocf API violation");
  lj_assertG(checkptrGC(p),
	     "allocated memory address %p outside required range", p);
  g->gc.total = base + nsz;
  if (g->gc.total > g->gc.peak)
    g->gc.peak = g->gc.total;
  return p;
}

/* Allocate new GC object and link it to the root set. */
void * LJ_FASTCALL lj_mem_newgco(lua_State *L, GCSize size)
{
  global_State *g = G(L);
  GCSize base = g->gc.total;
  GCobj *o;
  if (LJ_UNLIKELY(size > LJ_MAX_ALLOC || base > LJ_MAX_MEM - size)) {
    if (g->gc.alloclimit != 0) {
      g->gc.limit_hits++;
      g->gc.limit_errors++;
    }
    lj_err_mem(L);
  }
  if (LJ_UNLIKELY(g->gc.alloclimit != 0 && !g->gc.limit_bypass &&
		  base + size > g->gc.alloclimit)) {
    g->gc.limit_hits++;
    if (!gc_emergency(L)) {
      g->gc.limit_errors++;
      lj_err_mem(L);
    }
    base = g->gc.total;
    if (LJ_UNLIKELY(base > LJ_MAX_MEM - size ||
		     base + size > g->gc.alloclimit)) {
      g->gc.limit_errors++;
      lj_err_mem(L);
    }
  }
  o = (GCobj *)g->allocf(g->allocd, NULL, 0, size);
  if (o == NULL)
    lj_err_mem(L);
  lj_assertG(checkptrGC(o),
	     "allocated memory address %p outside required range", o);
  g->gc.total = base + size;
  if (g->gc.total > g->gc.peak)
    g->gc.peak = g->gc.total;
  setgcrefr(o->gch.nextgc, g->gc.root);
  setgcref(g->gc.root, o);
  newwhite(g, o);
  lj_gc_recent_add(g, o);
  return o;
}

/* Resize growable vector. */
void *lj_mem_grow(lua_State *L, void *p, MSize *szp, MSize lim, MSize esz)
{
  uint64_t sz64 = (uint64_t)(*szp) * 2;
  MSize sz;
  GCSize osz, nsz;
  if (sz64 < LJ_MIN_VECSZ)
    sz64 = LJ_MIN_VECSZ;
  if (sz64 > lim)
    sz64 = lim;
  if (sz64 > 0xffffffffu)
    lj_err_mem(L);
  sz = (MSize)sz64;
  osz = lj_mem_checksize(L, (GCSize)(*szp), (GCSize)esz);
  nsz = lj_mem_checksize(L, (GCSize)sz, (GCSize)esz);
  p = lj_mem_realloc(L, p, osz, nsz);
  *szp = sz;
  return p;
}

/* -- Memory profiler (meminfo) ------------------------------------------- */

enum {
  MI_TSTRING, MI_TTABLE, MI_TFUNC, MI_TTHREAD, MI_TPROTO,
  MI_TUPVAL, MI_TUDATA, MI_TCDATA, MI_TTRACE, MI__MAX
};
enum {
  AUX_STACK, AUX_TABLE, AUX_STRBUF, AUX_STRTAB, AUX_CTYPE,
  AUX_JIT, AUX_MCODE, AUX_GCSTATE, AUX_OTHER, AUX__MAX
};

typedef struct MemInfo {
  GCSize total, peak, limit;
  GCSize threshold, estimate, debt;
  uint64_t cycles, limit_hits, limit_gc, limit_errors;
  uint64_t counts[MI__MAX];
  GCSize bytes[MI__MAX];
  GCSize aux[AUX__MAX];
} MemInfo;

static void mi_addobj(global_State *g, MemInfo *mi, GCobj *o)
{
  int gct = o->gch.gct;
  switch (gct) {
  case ~LJ_TSTR: {
    GCstr *s = gco2str(o);
    mi->counts[MI_TSTRING]++;
    mi->bytes[MI_TSTRING] += (GCSize)lj_str_size(s->len);
    break;
    }
  case ~LJ_TTAB: {
    GCtab *t = gco2tab(o);
    GCSize sz;
    if (LJ_MAX_COLOSIZE != 0 && t->colo != 0)
      sz = sizetabcolo((uint32_t)t->colo & 0x7f);
    else
      sz = sizeof(GCtab);
    if (LJ_MAX_COLOSIZE != 0 && t->colo <= 0 && t->asize > 0)
      mi->aux[AUX_TABLE] += (GCSize)t->asize * sizeof(TValue);
    if (t->hmask > 0)
      mi->aux[AUX_TABLE] += (GCSize)(t->hmask+1) * sizeof(Node);
    mi->counts[MI_TTABLE]++;
    mi->bytes[MI_TTABLE] += sz;
    break;
    }
  case ~LJ_TFUNC: {
    GCfunc *fn = gco2func(o);
    GCSize sz = isluafunc(fn) ? sizeLfunc((MSize)fn->l.nupvalues) :
				sizeCfunc((MSize)fn->c.nupvalues);
    mi->counts[MI_TFUNC]++;
    mi->bytes[MI_TFUNC] += sz;
    break;
    }
  case ~LJ_TTHREAD: {
    lua_State *th = gco2th(o);
    mi->counts[MI_TTHREAD]++;
    mi->bytes[MI_TTHREAD] += sizeof(lua_State);
    if (tvref(th->stack) != NULL && th->stacksize)
      mi->aux[AUX_STACK] += (GCSize)th->stacksize * sizeof(TValue);
    break;
    }
  case ~LJ_TPROTO: {
    GCproto *pt = gco2pt(o);
    mi->counts[MI_TPROTO]++;
    mi->bytes[MI_TPROTO] += pt->sizept;
    break;
    }
  case ~LJ_TUPVAL: {
    mi->counts[MI_TUPVAL]++;
    mi->bytes[MI_TUPVAL] += sizeof(GCupval);
    break;
    }
  case ~LJ_TUDATA: {
    GCudata *ud = gco2ud(o);
    mi->counts[MI_TUDATA]++;
    mi->bytes[MI_TUDATA] += sizeudata(ud);
    if (LJ_HASBUFFER && ud->udtype == UDTYPE_BUFFER) {
      SBufExt *sbx = (SBufExt *)uddata(ud);
      if (!sbufiscoworborrow(sbx) && sbx->b != NULL)
	mi->aux[AUX_STRBUF] += sbufsz(sbx);
    }
    break;
    }
  case ~LJ_TCDATA: {
    GCcdata *cd = gco2cd(o);
    GCSize sz;
    if (cdataisv(cd)) {
      sz = sizecdatav(cd);
    } else {
#if LJ_HASFFI
      CTState *cts = ctype_ctsG(g);
      if (cts != NULL) {
	CType *ct = ctype_raw(cts, cd->ctypeid);
	sz = sizeof(GCcdata) +
	     (ctype_hassize(ct->info) ? (GCSize)ct->size : (GCSize)sizeof(void *));
      } else
#endif
      sz = sizeof(GCcdata) + sizeof(void *);
    }
    mi->counts[MI_TCDATA]++;
    mi->bytes[MI_TCDATA] += sz;
    break;
    }
  case ~LJ_TTRACE: {
#if LJ_HASJIT
    GCtrace *T = gco2trace(o);
    GCSize sz = ((sizeof(GCtrace)+7)&~7) +
		(GCSize)(T->nins-T->nk)*sizeof(IRIns) +
		(GCSize)T->nsnap*sizeof(SnapShot) +
		(GCSize)T->nsnapmap*sizeof(SnapEntry);
    mi->counts[MI_TTRACE]++;
    mi->bytes[MI_TTRACE] += sz;
#else
    UNUSED(g);
#endif
    break;
    }
  default:
    break;
  }
}

static void mi_walk(global_State *g, MemInfo *mi)
{
  GCobj *o;
  MSize i;
  /* All GC objects allocated via lj_mem_newgco, plus userdata on the
  ** main thread's userdata chain (which is spliced into the root list).
  */
  for (o = gcref(g->gc.root); o != NULL; o = gcnext(o))
    mi_addobj(g, mi, o);
  /* Objects separated for finalization are temporarily not in root. */
  if (gcref(g->gc.mmudata) != NULL) {
    GCobj *root = gcref(g->gc.mmudata);
    o = root;
    do {
      GCobj *next = gcnext(o);
      mi_addobj(g, mi, o);
      o = next;
    } while (o != root && o != NULL);
  }
  /* Open upvalues live in the global upvalue chain, not in the root list. */
  {
    GCupval *uv = uvnext(&g->uvhead);
    while (uv != &g->uvhead) {
      mi->counts[MI_TUPVAL]++;
      mi->bytes[MI_TUPVAL] += sizeof(GCupval);
      uv = uvnext(uv);
    }
  }
  /* Interned strings live in the string hash table. */
  if (g->str.tab != NULL) {
    MSize mask = g->str.mask;
    mi->aux[AUX_STRTAB] += (GCSize)((uint64_t)mask + 1) * sizeof(GCRef);
    for (i = 0; i <= mask; i++) {
      GCobj *s = (GCobj *)(gcrefu(g->str.tab[i]) & ~(uintptr_t)1);
      while (s != NULL) {
	GCobj *next = gcnext(s);
	mi_addobj(g, mi, s);
	s = next;
      }
    }
  }
  if (g->tmpbuf.b != NULL)
    mi->aux[AUX_STRBUF] += sbufsz(&g->tmpbuf);
  if (g->gc.recent != NULL && g->gc.recent != G2GG(g)->recent_fixed)
    mi->aux[AUX_OTHER] += (GCSize)g->gc.recent_cap * sizeof(GCRef);
#if LJ_64
  if (mref(g->gc.lightudseg, uint32_t) != NULL) {
    MSize segnum = g->gc.lightudnum ? (2 << lj_fls(g->gc.lightudnum)) : 2;
    mi->aux[AUX_OTHER] += (GCSize)segnum * sizeof(uint32_t);
  }
#endif
#if LJ_HASFFI
  {
    CTState *cts = ctype_ctsG(g);
    if (cts != NULL) {
      mi->aux[AUX_CTYPE] += sizeof(CTState);
      mi->aux[AUX_CTYPE] += (GCSize)cts->sizetab * sizeof(CType);
      if (cts->cb.cbid != NULL)
	mi->aux[AUX_CTYPE] += (GCSize)cts->cb.sizeid * sizeof(CTypeID1);
      if (cts->cb.mcode != NULL)
	mi->aux[AUX_CTYPE] += (GCSize)lj_ccallback_mcode_size();
    }
  }
#endif
#if LJ_HASJIT
  {
    jit_State *J = G2J(g);
    if (J->irbuf != NULL)
      mi->aux[AUX_JIT] += (GCSize)(J->irtoplim - J->irbotlim) * sizeof(IRIns);
    if (J->snapbuf != NULL)
      mi->aux[AUX_JIT] += (GCSize)J->sizesnap * sizeof(SnapShot);
    if (J->snapmapbuf != NULL)
      mi->aux[AUX_JIT] += (GCSize)J->sizesnapmap * sizeof(SnapEntry);
    if (J->trace != NULL)
      mi->aux[AUX_JIT] += (GCSize)J->sizetrace * sizeof(GCRef);
    mi->aux[AUX_MCODE] += (GCSize)J->szallmcarea;
  }
#endif
  mi->aux[AUX_GCSTATE] += (GCSize)(sizeof(GG_State) - sizeof(lua_State));
  {
    GCSize gcsum = 0, auxsum = 0, known;
    for (i = 0; i < MI__MAX; i++)
      gcsum += mi->bytes[i];
    for (i = 0; i < AUX__MAX; i++)
      auxsum += mi->aux[i];
    known = gcsum + auxsum;
    lj_assertG(mi->total >= known, "meminfo categories exceed total");
    if (mi->total >= known)
      mi->aux[AUX_OTHER] += mi->total - known;
    else
      mi->aux[AUX_OTHER] = 0;
  }
}

static GCstr *mi_key(lua_State *L, const char *name)
{
  return lj_str_newz(L, name);
}

static TValue *mi_setnum(lua_State *L, GCtab *t, GCstr *k, lua_Number n)
{
  TValue *o = lj_tab_setstr(L, t, k);
  setnumV(o, n);
  return o;
}

static void mi_setbool(lua_State *L, GCtab *t, GCstr *k, int b)
{
  TValue *o = lj_tab_setstr(L, t, k);
  setboolV(o, b);
}

static void gc_meminfo_body(lua_State *L)
{
  global_State *g = G(L);
  static const char *const typenames[MI__MAX] = {
    "string", "table", "function", "thread", "proto",
    "upvalue", "userdata", "cdata", "trace"
  };
  static const char *const auxnames[AUX__MAX] = {
    "stack", "table", "strbuf", "strtab", "ctype",
    "jit", "mcode", "gcstate", "other"
  };
  static const char *const statenames[] = {
    "pause", "propagate", "atomic", "sweepstring", "sweep", "finalize"
  };
  static const char *const numkeys[] = {
    "total", "peak", "limit", "allocated", "kb", "gc_total", "types_total",
    "aux_total", "cycles", "gc_cycles", "limit_hits", "emergency_gc",
    "limit_errors"
  };
  static const char *const gcnumkeys[] = {
    "cycles", "collections", "threshold", "estimate", "debt", "pause",
    "stepmul", "limit_hits", "emergency_gc", "limit_errors"
  };
  static const char *const gcboolkeys[] = { "running", "paused" };
  GCstr *nk[sizeof(numkeys)/sizeof(numkeys[0])];
  GCstr *gk[sizeof(gcnumkeys)/sizeof(gcnumkeys[0])];
  GCstr *gbk[sizeof(gcboolkeys)/sizeof(gcboolkeys[0])];
  GCstr *tk[MI__MAX], *ak[AUX__MAX], *ckb, *ckc = NULL;
  GCstr *k_types, *k_aux, *k_gc, *k_count, *k_bytes, *k_state;
  GCstr *states[sizeof(statenames)/sizeof(statenames[0])];
  GCtab *m, *types, *aux, *gc, *tt[MI__MAX];
  MemInfo mi;
  size_t i;
  int stateidx;

  m = lj_tab_new_ah(L, 0, (uint32_t)(sizeof(numkeys)/sizeof(numkeys[0])+8));
  settabV(L, L->top, m);
  L->top++;

  types = lj_tab_new_ah(L, 0, 16);
  aux = lj_tab_new_ah(L, 0, 16);
  gc = lj_tab_new_ah(L, 0, 20);

  k_types = mi_key(L, "types");
  k_aux = mi_key(L, "aux");
  k_gc = mi_key(L, "gc");
  k_count = mi_key(L, "count");
  k_bytes = mi_key(L, "bytes");
  k_state = mi_key(L, "state");
  settabV(L, lj_tab_setstr(L, m, k_types), types);
  settabV(L, lj_tab_setstr(L, m, k_aux), aux);
  settabV(L, lj_tab_setstr(L, m, k_gc), gc);

  for (i = 0; i < sizeof(numkeys)/sizeof(numkeys[0]); i++) {
    nk[i] = mi_key(L, numkeys[i]);
    mi_setnum(L, m, nk[i], 0);
  }
  for (i = 0; i < sizeof(gcnumkeys)/sizeof(gcnumkeys[0]); i++) {
    gk[i] = mi_key(L, gcnumkeys[i]);
    mi_setnum(L, gc, gk[i], 0);
  }
  for (i = 0; i < sizeof(gcboolkeys)/sizeof(gcboolkeys[0]); i++) {
    gbk[i] = mi_key(L, gcboolkeys[i]);
    mi_setbool(L, gc, gbk[i], 0);
  }
  for (i = 0; i < sizeof(statenames)/sizeof(statenames[0]); i++)
    states[i] = mi_key(L, statenames[i]);
  ckb = mi_key(L, "running");
  ckc = mi_key(L, "paused");
  /* Top-level aliases/bools. */
  setboolV(lj_tab_setstr(L, m, ckb), 0);
  setboolV(lj_tab_setstr(L, m, ckc), 0);
  for (i = 0; i < MI__MAX; i++) {
    tk[i] = mi_key(L, typenames[i]);
    tt[i] = lj_tab_new_ah(L, 0, 2);
    settabV(L, lj_tab_setstr(L, types, tk[i]), tt[i]);
    mi_setnum(L, tt[i], k_count, 0);
    mi_setnum(L, tt[i], k_bytes, 0);
  }
  for (i = 0; i < AUX__MAX; i++) {
    ak[i] = mi_key(L, auxnames[i]);
    mi_setnum(L, aux, ak[i], 0);
  }
  setstrV(L, lj_tab_setstr(L, gc, k_state), states[0]);

  /* All result tables/keys/strings are allocated now. Snapshot stats. */
  memset(&mi, 0, sizeof(mi));
  mi.total = g->gc.total;
  mi.peak = g->gc.peak;
  mi.limit = g->gc.alloclimit;
  mi.threshold = g->gc.threshold;
  mi.estimate = g->gc.estimate;
  mi.debt = g->gc.debt;
  mi.cycles = g->gc.cycles;
  mi.limit_hits = g->gc.limit_hits;
  mi.limit_gc = g->gc.limit_gc;
  mi.limit_errors = g->gc.limit_errors;
  mi_walk(g, &mi);

  /* Fill numbers without any further allocation. */
  {
    GCSize gcsum = 0, auxsum = 0;
    for (i = 0; i < MI__MAX; i++) {
      gcsum += mi.bytes[i];
      mi_setnum(L, tt[i], k_count, (lua_Number)mi.counts[i]);
      mi_setnum(L, tt[i], k_bytes, (lua_Number)mi.bytes[i]);
    }
    for (i = 0; i < AUX__MAX; i++) {
      auxsum += mi.aux[i];
      mi_setnum(L, aux, ak[i], (lua_Number)mi.aux[i]);
    }
    mi_setnum(L, m, nk[0], (lua_Number)mi.total);
    mi_setnum(L, m, nk[1], (lua_Number)mi.peak);
    mi_setnum(L, m, nk[2], (lua_Number)mi.limit);
    mi_setnum(L, m, nk[3], (lua_Number)mi.total);
    mi_setnum(L, m, nk[4], (lua_Number)mi.total/1024.0);
    mi_setnum(L, m, nk[5], (lua_Number)gcsum);
    mi_setnum(L, m, nk[6], (lua_Number)gcsum);
    mi_setnum(L, m, nk[7], (lua_Number)auxsum);
    mi_setnum(L, m, nk[8], (lua_Number)mi.cycles);
    mi_setnum(L, m, nk[9], (lua_Number)mi.cycles);
    mi_setnum(L, m, nk[10], (lua_Number)mi.limit_hits);
    mi_setnum(L, m, nk[11], (lua_Number)mi.limit_gc);
    mi_setnum(L, m, nk[12], (lua_Number)mi.limit_errors);
    mi_setnum(L, gc, gk[0], (lua_Number)mi.cycles);
    mi_setnum(L, gc, gk[1], (lua_Number)mi.cycles);
    mi_setnum(L, gc, gk[2], (lua_Number)mi.threshold);
    mi_setnum(L, gc, gk[3], (lua_Number)mi.estimate);
    mi_setnum(L, gc, gk[4], (lua_Number)mi.debt);
    mi_setnum(L, gc, gk[5], (lua_Number)g->gc.pause);
    mi_setnum(L, gc, gk[6], (lua_Number)g->gc.stepmul);
    mi_setnum(L, gc, gk[7], (lua_Number)mi.limit_hits);
    mi_setnum(L, gc, gk[8], (lua_Number)mi.limit_gc);
    mi_setnum(L, gc, gk[9], (lua_Number)mi.limit_errors);
    mi_setbool(L, gc, gbk[0], g->gc.threshold != LJ_MAX_MEM);
    mi_setbool(L, gc, gbk[1], g->gc.threshold == LJ_MAX_MEM);
    mi_setbool(L, m, ckb, g->gc.threshold != LJ_MAX_MEM);
    mi_setbool(L, m, ckc, g->gc.threshold == LJ_MAX_MEM);
    stateidx = g->gc.state;
    if (stateidx < 0 || stateidx > (int)(sizeof(statenames)/sizeof(statenames[0]))-1)
      stateidx = 0;
    setstrV(L, lj_tab_setstr(L, gc, k_state), states[stateidx]);
  }
}

static TValue *gc_meminfo_cp(lua_State *L, lua_CFunction dummy, void *ud)
{
  UNUSED(dummy); UNUSED(ud);
  cframe_errfunc(L->cframe) = -1;  /* Inherit error function. */
  gc_meminfo_body(L);
  return NULL;
}

void lj_gc_meminfo(lua_State *L)
{
  global_State *g = G(L);
  uint8_t oldbypass = g->gc.limit_bypass;
  int status;
  if (oldbypass != 0xff)
    g->gc.limit_bypass = (uint8_t)(oldbypass + 1);
  status = lj_vm_cpcall(L, NULL, NULL, gc_meminfo_cp);
  g->gc.limit_bypass = oldbypass;
  if (status)
    lj_err_throw(L, status);
}
