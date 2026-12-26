/*
** VM introspection, assertion diagnostics and breakpoints.
** Copyright (C) 2005-2026 Mike Pall. See Copyright Notice in luajit.h
*/

#ifndef _LJ_INTROSPECT_H
#define _LJ_INTROSPECT_H

#include "lj_obj.h"

/* Push a VM statistics table for target thread L1 (may be NULL for L). */
LJ_FUNC void lj_introspect_pushstats(lua_State *L, lua_State *L1,
				     int with_current, int count_objects);

/* Lua-facing helpers (arguments are at L->base). */
LJ_FUNC int lj_vmstats_lua(lua_State *L);
LJ_FUNC int lj_vmstate_lua(lua_State *L);
LJ_FUNC int lj_assert_setdump_lua(lua_State *L);
LJ_FUNC int lj_assert_getdump_lua(lua_State *L);
LJ_FUNC void lj_assert_dump(lua_State *L, const char *msg, const char *objtype);

/* Breakpoint API. */
LJ_FUNC void lj_bp_check(lua_State *L, GCproto *pt, const BCIns *pc,
			 const BCIns *oldpc);
LJ_FUNC int lj_bp_proto_has(lua_State *L, GCproto *pt);
LJ_FUNC void lj_bp_set_auto(lua_State *L, GCproto *pt, int auto_disable);
LJ_FUNC int lj_bp_set_lua(lua_State *L);
LJ_FUNC int lj_bp_get_lua(lua_State *L);
LJ_FUNC int lj_bp_getall_lua(lua_State *L);
LJ_FUNC int lj_bp_clear_lua(lua_State *L);

#define LJ_BP_DISPATCH_UPDATE(L)	lj_bp_dispatch_update(L)
LJ_FUNC void lj_bp_dispatch_update(lua_State *L);

#endif
