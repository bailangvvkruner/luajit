----------------------------------------------------------------------------
-- Lua script to embed the rolling release version in luajit.h.
----------------------------------------------------------------------------
-- Copyright (C) 2005-2026 Mike Pall. All rights reserved.
-- Released under the MIT license. See Copyright Notice in luajit.h
----------------------------------------------------------------------------

local arg = {...}
local FILE_ROLLING_H = arg[1] or "luajit_rolling.h"
local FILE_RELVER_TXT = arg[2] or "luajit_relver.txt"
local FILE_LUAJIT_H = arg[3] or "luajit.h"

local function file_read(file)
  local fp = assert(io.open(file, "rb"), "run from the wrong directory")
  local data = assert(fp:read("*a"))
  fp:close()
  return data
end

local function file_write_mod(file, data)
  local fp = io.open(file, "rb")
  if fp then
    local odata = assert(fp:read("*a"))
    fp:close()
    if odata == data then return end
  end
  fp = assert(io.open(file, "wb"))
  assert(fp:write(data))
  assert(fp:close())
end

local text = file_read(FILE_ROLLING_H):gsub("#error.-\n", "")
local relraw = file_read(FILE_RELVER_TXT)
local relver = relraw:match("^%s*(%d+)%s*$")

if relver then
  text = text:gsub("ROLLING", relver)
else
  -- A literal $Format:%ct$ means the git-archive substitution was never
  -- expanded (or an isolated source copy kept the template).  Fail loudly
  -- instead of silently producing a ROLLING binary; set
  -- LUAJIT_ALLOW_ROLLING=1 to keep the legacy fallback when that is intended.
  if (relraw:find("$Format", 1, true) or
      relraw:match("^%s*ROLLING%s*$")) and
     os.getenv("LUAJIT_ALLOW_ROLLING") ~= "1" then
    io.stderr:write([[
**** ERROR .relver contains an unexpanded template or ROLLING marker.
**** ERROR Materialize the source revision first, e.g. write the numeric
**** ERROR commit epoch into .relver, or set LUAJIT_ALLOW_ROLLING=1.
]])
    os.exit(1)
  end
  io.stderr:write([[
**** WARNING Cannot determine rolling release version from git log.
**** WARNING The 'git' command must be available during the build.
]])
  file_write_mod(FILE_RELVER_TXT, "ROLLING\n") -- Fallback for install target.
end

file_write_mod(FILE_LUAJIT_H, text)
