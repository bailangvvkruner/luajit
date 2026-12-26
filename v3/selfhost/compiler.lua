-- v3/selfhost/compiler.lua
-- Self-hosted prototype front-end and SSA IR compiler.
--
-- Pure Lua 5.1. No ffi, no host private APIs, no file I/O.  Accepts Lua 5.1
-- source (a practical subset: literals, locals, functions/closures, vararg,
-- multi-return, tables, arithmetic/comparison/logic, if/while/repeat, numeric
-- and generic for, break, return, calls/method calls, local/global/upvalue
-- assignment).  Produces CFG-based SSA IR with PHIs, parallel-copy PHI
-- semantics, heap cells for captured locals, and explicit tuple values for
-- multiple results / varargs.
--
-- Pipeline:
--   lexer/parser -> AST -> lexical resolver (captures/upvalues) -> SSA builder
--   -> finalize (remap provisional value ids / constants, constant prefix).
--
-- Module API:
--   local C = load_module(...); local proto = C.compile(source, chunkname, O)
-- where O is the numeric opcode map from opcodes.lua (O.ADD, ...).

local M = {}

-- ===========================================================================
-- Lexer
-- ===========================================================================
local VALID_PUNCT = {
  ["("] = true, [")"] = true, ["{"] = true, ["}"] = true, ["["] = true,
  ["]"] = true, [";"] = true, [":"] = true, [","] = true, ["."] = true,
  ["="] = true, ["+"] = true, ["-"] = true, ["*"] = true, ["/"] = true,
  ["%"] = true, ["^"] = true, ["#"] = true, ["<"] = true, [">"] = true,
}

local KEYWORDS = {
  ["and"] = true, ["break"] = true, ["do"] = true, ["else"] = true,
  ["elseif"] = true, ["end"] = true, ["false"] = true, ["for"] = true,
  ["function"] = true, ["if"] = true, ["in"] = true, ["local"] = true,
  ["nil"] = true, ["not"] = true, ["or"] = true, ["repeat"] = true,
  ["return"] = true, ["then"] = true, ["true"] = true, ["until"] = true,
  ["while"] = true,
}

local function is_alpha(c)
  return (c >= 65 and c <= 90) or (c >= 97 and c <= 122) or c == 95
end
local function is_digit(c)
  return c >= 48 and c <= 57
end
local function is_alnum(c)
  return is_alpha(c) or is_digit(c)
end
local function is_hex(c)
  return (c >= 48 and c <= 57) or (c >= 97 and c <= 102) or (c >= 65 and c <= 70)
end

local function long_bracket(src, pos)
  local n = #src
  if string.byte(src, pos) ~= 91 then return nil end
  local i = pos + 1
  local level = 0
  while i <= n and string.byte(src, i) == 61 do
    level = level + 1
    i = i + 1
  end
  if i <= n and string.byte(src, i) == 91 then
    return level, i + 1
  end
  return nil
end

local function lex(src, chunkname)
  local toks = {}
  local ntok = 0
  local pos = 1
  local n = #src
  local line = 1

  local function add(t, v, ln)
    ntok = ntok + 1
    toks[ntok] = { t = t, v = v, line = ln or line }
  end

  local function lex_error(msg, ln)
    error((chunkname or "?") .. ":" .. (ln or line) .. ": " .. msg, 0)
  end

  local function skip_long(level, start)
    local i = start
    local out = {}
    local nout = 0
    local close = "]" .. string.rep("=", level) .. "]"
    local clen = #close
    while i <= n do
      local c = string.byte(src, i)
      if c == 93 then
        local ok = true
        local j = 0
        while j < clen do
          if string.byte(src, i + j) ~= string.byte(close, j + 1) then
            ok = false
            break
          end
          j = j + 1
        end
        if ok then
          return table.concat(out), i + clen
        end
      end
      if c == 10 then
        line = line + 1
        nout = nout + 1
        out[nout] = "\n"
      else
        nout = nout + 1
        out[nout] = string.sub(src, i, i)
      end
      i = i + 1
    end
    lex_error("unfinished long string/comment", line)
  end

  local function skip_space()
    while pos <= n do
      local c = string.byte(src, pos)
      if c == 32 or c == 9 or c == 13 or c == 10 then
        if c == 10 then line = line + 1 end
        pos = pos + 1
      elseif c == 45 and string.byte(src, pos + 1) == 45 then
        pos = pos + 2
        if string.byte(src, pos) == 91 then
          local level, start = long_bracket(src, pos)
          if level then
            local _, after = skip_long(level, start)
            pos = after
          else
            while pos <= n and string.byte(src, pos) ~= 10 do pos = pos + 1 end
          end
        else
          while pos <= n and string.byte(src, pos) ~= 10 do pos = pos + 1 end
        end
      else
        break
      end
    end
  end

  local function read_name()
    local start = pos
    pos = pos + 1
    while pos <= n and is_alnum(string.byte(src, pos)) do pos = pos + 1 end
    return string.sub(src, start, pos - 1)
  end

  local function read_number()
    local start = pos
    local c = string.byte(src, pos)
    if c == 48 and (string.byte(src, pos + 1) == 120 or string.byte(src, pos + 1) == 88) then
      pos = pos + 2
      while pos <= n and is_hex(string.byte(src, pos)) do pos = pos + 1 end
    else
      while pos <= n and is_digit(string.byte(src, pos)) do pos = pos + 1 end
      if string.byte(src, pos) == 46 and string.byte(src, pos + 1) ~= 46 then
        pos = pos + 1
        while pos <= n and is_digit(string.byte(src, pos)) do pos = pos + 1 end
      end
      local e = string.byte(src, pos)
      if e == 101 or e == 69 then
        pos = pos + 1
        local s = string.byte(src, pos)
        if s == 43 or s == 45 then pos = pos + 1 end
        while pos <= n and is_digit(string.byte(src, pos)) do pos = pos + 1 end
      end
    end
    local text = string.sub(src, start, pos - 1)
    local v = tonumber(text)
    if v == nil then lex_error("malformed number: " .. text) end
    return v
  end

  local function read_string_quote(quote)
    pos = pos + 1
    local out = {}
    local nout = 0
    while pos <= n do
      local c = string.byte(src, pos)
      if c == quote then
        pos = pos + 1
        return table.concat(out)
      elseif c == 10 then
        lex_error("unfinished string", line)
      elseif c == 92 then
        pos = pos + 1
        local e = string.byte(src, pos)
        if e == nil then break end
        local ch
        if e == 110 then ch = "\n"; pos = pos + 1
        elseif e == 116 then ch = "\t"; pos = pos + 1
        elseif e == 114 then ch = "\r"; pos = pos + 1
        elseif e == 97 then ch = "\a"; pos = pos + 1
        elseif e == 98 then ch = "\b"; pos = pos + 1
        elseif e == 102 then ch = "\f"; pos = pos + 1
        elseif e == 118 then ch = "\v"; pos = pos + 1
        elseif e == 92 then ch = "\\"; pos = pos + 1
        elseif e == 34 then ch = "\""; pos = pos + 1
        elseif e == 39 then ch = "'"; pos = pos + 1
        elseif e == 10 then ch = "\n"; line = line + 1; pos = pos + 1
        elseif is_digit(e) then
          local v = 0
          local cnt = 0
          while cnt < 3 and pos <= n and is_digit(string.byte(src, pos)) do
            v = v * 10 + (string.byte(src, pos) - 48)
            pos = pos + 1
            cnt = cnt + 1
          end
          if v > 255 then lex_error("escape sequence too large", line) end
          ch = string.char(v)
        else
          lex_error("invalid escape sequence", line)
        end
        nout = nout + 1
        out[nout] = ch
      else
        nout = nout + 1
        out[nout] = string.char(c)
        pos = pos + 1
      end
    end
    lex_error("unfinished string", line)
  end

  local function read_long_string(level, start)
    local first = string.byte(src, start)
    local s = start
    if first == 10 then
      line = line + 1
      s = start + 1
    elseif first == 13 and string.byte(src, start + 1) == 10 then
      line = line + 1
      s = start + 2
    end
    local content, after = skip_long(level, s)
    pos = after
    return content
  end

  while true do
    skip_space()
    if pos > n then
      add("eof", nil, line)
      break
    end
    local c = string.byte(src, pos)
    local ln = line
    if is_alpha(c) then
      local name = read_name()
      if KEYWORDS[name] then add(name, nil, ln) else add("name", name, ln) end
    elseif is_digit(c) or (c == 46 and is_digit(string.byte(src, pos + 1))) then
      add("number", read_number(), ln)
    elseif c == 34 or c == 39 then
      add("string", read_string_quote(c), ln)
    elseif c == 91 then
      local level, start = long_bracket(src, pos)
      if level then
        local s = read_long_string(level, start)
        add("string", s, ln)
      else
        add("[", nil, ln)
        pos = pos + 1
      end
    else
      local c2 = string.byte(src, pos + 1)
      local c3 = string.byte(src, pos + 2)
      local c4 = string.byte(src, pos + 3)
      if c == 46 and c2 == 46 then
        if c3 == 46 then
          add("...", nil, ln); pos = pos + 3
        elseif c3 == 61 then
          add("..=", nil, ln); pos = pos + 3
        else
          add("..", nil, ln); pos = pos + 2
        end
      elseif c == 47 then
        if c2 == 47 then
          if c3 == 61 then add("//=", nil, ln); pos = pos + 3
          else add("//", nil, ln); pos = pos + 2 end
        elseif c2 == 61 then add("/=", nil, ln); pos = pos + 2
        else add("/", nil, ln); pos = pos + 1 end
      elseif c == 43 then
        if c2 == 61 then add("+=", nil, ln); pos = pos + 2
        else add("+", nil, ln); pos = pos + 1 end
      elseif c == 45 then
        if c2 == 62 then add("->", nil, ln); pos = pos + 2
        elseif c2 == 61 then add("-=", nil, ln); pos = pos + 2
        else add("-", nil, ln); pos = pos + 1 end
      elseif c == 42 then
        if c2 == 61 then add("*=", nil, ln); pos = pos + 2
        else add("*", nil, ln); pos = pos + 1 end
      elseif c == 37 then
        if c2 == 61 then add("%=", nil, ln); pos = pos + 2
        else add("%", nil, ln); pos = pos + 1 end
      elseif c == 38 then
        if c2 == 61 then add("&=", nil, ln); pos = pos + 2
        else add("&", nil, ln); pos = pos + 1 end
      elseif c == 124 then
        if c2 == 61 then add("|=", nil, ln); pos = pos + 2
        else add("|", nil, ln); pos = pos + 1 end
      elseif c == 126 then
        if c2 == 62 then
          if c3 == 62 then
            if c4 == 61 then add("~>>=", nil, ln); pos = pos + 4
            else add("~>>", nil, ln); pos = pos + 3 end
          else
            lex_error("invalid syntax near '~'", ln)
          end
        elseif c2 == 61 then add("~=", nil, ln); pos = pos + 2
        else add("~", nil, ln); pos = pos + 1 end
      elseif c == 60 then
        if c2 == 60 then
          if c3 == 61 then add("<<=", nil, ln); pos = pos + 3
          else add("<<", nil, ln); pos = pos + 2 end
        elseif c2 == 61 then add("<=", nil, ln); pos = pos + 2
        else add("<", nil, ln); pos = pos + 1 end
      elseif c == 62 then
        if c2 == 62 then
          if c3 == 61 then add(">>=", nil, ln); pos = pos + 3
          else add(">>", nil, ln); pos = pos + 2 end
        elseif c2 == 61 then add(">=", nil, ln); pos = pos + 2
        else add(">", nil, ln); pos = pos + 1 end
      elseif c == 61 and c2 == 61 then add("==", nil, ln); pos = pos + 2
      else
        local ch = string.char(c)
        if VALID_PUNCT[ch] then
          add(ch, nil, ln); pos = pos + 1
        else
          lex_error("unexpected character: " .. ch, ln)
        end
      end
    end
  end
  return toks
end

-- ===========================================================================
-- Parser -> AST
-- ===========================================================================
local function parse_tokens(toks, chunkname)
  local p = { toks = toks, i = 1, chunkname = chunkname or "?",
              vararg_stack = { true }, loop_depth = 0, breaks = {} }

  local function tok() return p.toks[p.i] end
  local function tok2() return p.toks[p.i + 1] end
  local function advance()
    local t = p.toks[p.i]
    p.i = p.i + 1
    return t
  end
  local function check(t) return p.toks[p.i].t == t end
  local function perror(msg)
    local t = p.toks[p.i]
    error((p.chunkname) .. ":" .. t.line .. ": " .. msg, 0)
  end
  local function expect(t, what)
    local tk = p.toks[p.i]
    if tk.t ~= t then
      local want = what or t
      if want == "eof" then want = "<eof>" end
      perror("'" .. want .. "' expected near '" ..
        (tk.v ~= nil and tostring(tk.v) or tk.t) .. "'")
    end
    p.i = p.i + 1
    return tk
  end

  local parse_block, parse_expr, parse_prefixexp, parse_funcbody
  local parse_exprlist

  local function parse_name()
    local tk = p.toks[p.i]
    if tk.t ~= "name" then perror("name expected") end
    p.i = p.i + 1
    return tk.v
  end

  parse_exprlist = function()
    local list = {}
    local n = 1
    list[1] = parse_expr()
    while check(",") do
      advance()
      n = n + 1
      list[n] = parse_expr()
    end
    return list
  end

  local function parse_table()
    expect("{")
    local fields = {}
    local nf = 0
    while not check("}") do
      local f
      if check("[") then
        advance()
        local key = parse_expr()
        expect("]")
        expect("=")
        local val = parse_expr()
        f = { k = "key", key = key, val = val }
      elseif check("name") and tok2().t == "=" then
        local nm = advance().v
        advance()
        local val = parse_expr()
        f = { k = "key", key = { k = "str", v = nm }, val = val }
      else
        local val = parse_expr()
        f = { k = "pos", e = val }
      end
      nf = nf + 1
      fields[nf] = f
      if check(",") or check(";") then
        advance()
      elseif not check("}") then
        perror("'}' expected")
      end
    end
    expect("}")
    return { k = "table", fields = fields }
  end

  local function parse_param_list(close_tok, implicit_names)
    local params = {}
    local np = 0
    if implicit_names ~= nil then
      for i = 1, #implicit_names do
        np = np + 1
        params[np] = implicit_names[i]
      end
    end
    local vararg = false
    local namedvararg = nil
    if not check(close_tok) then
      while true do
        if check("...") then
          advance()
          vararg = true
          if tok().t == "name" then
            namedvararg = advance().v
          end
          break
        end
        local nm = parse_name()
        np = np + 1
        params[np] = nm
        if check(",") then
          advance()
        else
          break
        end
      end
    end
    return params, vararg, namedvararg
  end

  parse_funcbody = function(implicit_self)
    local fline = tok().line
    expect("(")
    local implicit = implicit_self and { "self" } or nil
    local params, vararg, namedvararg = parse_param_list(")", implicit)
    expect(")")
    local old_loop = p.loop_depth
    p.loop_depth = 0
    p.vararg_stack[#p.vararg_stack + 1] = vararg
    local body = parse_block()
    expect("end")
    p.vararg_stack[#p.vararg_stack] = nil
    p.loop_depth = old_loop
    return { k = "func", params = params, vararg = vararg,
             namedvararg = namedvararg, body = body, line = fline }
  end

  local function parse_shortfunc()
    local fline = tok().line
    local params, vararg, namedvararg
    if check("|") then
      advance()
      if check("|") then
        advance()
        params, vararg, namedvararg = {}, false, nil
      else
        params, vararg, namedvararg = parse_param_list("|", nil)
        expect("|")
      end
    else
      perror("unexpected symbol")
    end
    expect("->")
    local old_loop = p.loop_depth
    p.loop_depth = 0
    p.vararg_stack[#p.vararg_stack + 1] = vararg
    local body
    if check("do") then
      advance()
      body = parse_block()
      expect("end")
    else
      local e = parse_expr()
      body = { stmts = { { k = "return", exprs = { e } } } }
    end
    p.vararg_stack[#p.vararg_stack] = nil
    p.loop_depth = old_loop
    return { k = "func", params = params, vararg = vararg,
             namedvararg = namedvararg, body = body, line = fline }
  end

  local function parse_suffixes(e)
    while true do
      if check(".") then
        advance()
        local nm = parse_name()
        e = { k = "index", t = e, key = { k = "str", v = nm } }
      elseif check("[") then
        advance()
        local key = parse_expr()
        expect("]")
        e = { k = "index", t = e, key = key }
      elseif check(":") then
        advance()
        local nm = parse_name()
        local args = {}
        if check("(") then
          advance()
          if not check(")") then args = parse_exprlist() end
          expect(")")
        elseif check("{") then
          args = { parse_table() }
        elseif check("string") then
          args = { { k = "str", v = advance().v } }
        else
          perror("function arguments expected")
        end
        e = { k = "call", f = e, args = args, method = nm }
      elseif check("(") then
        advance()
        local args = {}
        if not check(")") then args = parse_exprlist() end
        expect(")")
        e = { k = "call", f = e, args = args }
      elseif check("{") then
        local a = parse_table()
        e = { k = "call", f = e, args = { a } }
      elseif check("string") then
        local s = { k = "str", v = advance().v }
        e = { k = "call", f = e, args = { s } }
      else
        break
      end
    end
    return e
  end

  local function parse_primary()
    local tk = tok()
    local t = tk.t
    if t == "number" then advance(); return { k = "num", v = tk.v }
    elseif t == "string" then advance(); return { k = "str", v = tk.v }
    elseif t == "nil" then advance(); return { k = "nil" }
    elseif t == "true" then advance(); return { k = "true" }
    elseif t == "false" then advance(); return { k = "false" }
    elseif t == "..." then
      if not p.vararg_stack[#p.vararg_stack] then
        perror("cannot use '...' outside a vararg function near '...'")
      end
      advance(); return { k = "vararg" }
    elseif t == "function" then
      advance()
      return parse_funcbody(false)
    elseif t == "|" then
      return parse_shortfunc()
    elseif t == "{" then
      return parse_table()
    elseif t == "name" or t == "(" then
      return parse_prefixexp()
    else
      perror("unexpected symbol near '" ..
        (tk.v ~= nil and tostring(tk.v) or t) .. "'")
    end
  end

  local function parse_unary()
    local t = tok().t
    if t == "not" or t == "-" or t == "#" or t == "~" then
      advance()
      local e = parse_expr(11)
      return { k = "un", op = t, e = e }
    end
    return parse_primary()
  end

  local BINPREC = {
    ["or"] = 1, ["and"] = 2,
    ["<"] = 3, [">"] = 3, ["<="] = 3, [">="] = 3, ["~="] = 3, ["=="] = 3,
    ["|"] = 4, ["~"] = 5, ["&"] = 6,
    ["<<"] = 7, [">>"] = 7, ["~>>"] = 7,
    [".."] = 8,
    ["+"] = 9, ["-"] = 9,
    ["*"] = 10, ["/"] = 10, ["%"] = 10, ["//"] = 10,
    ["^"] = 12,
  }
  local RIGHT = { [".."] = true, ["^"] = true }

  parse_expr = function(minprec)
    local e = parse_unary()
    while true do
      local op = tok().t
      local prec = BINPREC[op]
      if not prec or prec < (minprec or 0) then break end
      advance()
      local nextmin = prec + 1
      if RIGHT[op] then nextmin = prec end
      local r = parse_expr(nextmin)
      e = { k = "bin", op = op, l = e, r = r }
    end
    return e
  end

  parse_prefixexp = function()
    local e
    if check("name") then
      e = { k = "name", v = advance().v }
    elseif check("(") then
      advance()
      local inner = parse_expr()
      expect(")")
      e = { k = "paren", e = inner }
    else
      perror("unexpected symbol")
    end
    return parse_suffixes(e)
  end

  local function is_block_end(t)
    return t == "end" or t == "else" or t == "elseif" or t == "until" or t == "eof"
  end

  local COMPOUND_OPS = {
    ["+="] = "+", ["-="] = "-", ["*="] = "*", ["/="] = "/",
    ["%="] = "%", ["..="] = "..", ["//="] = "//",
    ["&="] = "&", ["|="] = "|", ["~="] = "~",
    ["<<="] = "<<", [">>="] = ">>", ["~>>="] = "~>>",
  }
  local COMPOUND_BASES = {
    ["+"] = true, ["-"] = true, ["*"] = true, ["/"] = true,
    ["%"] = true, [".."] = true, ["//"] = true, ["&"] = true,
    ["|"] = true, ["~"] = true, ["<<"] = true, [">>"] = true,
    ["~>>"] = true, ["^"] = true,
  }

  local function parse_statement_inner()
    local t = tok().t
    if t == "local" then
      advance()
      if check("function") then
        advance()
        local nm = parse_name()
        local fn = parse_funcbody(false)
        return { k = "localfunc", name = nm, func = fn }
      end
      local names = {}
      local nn = 0
      while true do
        nn = nn + 1
        names[nn] = parse_name()
        if check(",") then advance() else break end
      end
      local exprs = {}
      if check("=") then
        advance()
        exprs = parse_exprlist()
      end
      return { k = "local", names = names, exprs = exprs }
    elseif t == "function" then
      advance()
      local target = { k = "name", v = parse_name() }
      while check(".") do
        advance()
        local nm = parse_name()
        target = { k = "index", t = target, key = { k = "str", v = nm } }
      end
      local is_method = false
      if check(":") then
        advance()
        is_method = true
        local nm = parse_name()
        target = { k = "index", t = target, key = { k = "str", v = nm } }
      end
      local fn = parse_funcbody(is_method)
      return { k = "assign", targets = { target }, exprs = { fn } }
    elseif t == "if" then
      advance()
      local clauses = {}
      local nc = 0
      local cond = parse_expr()
      expect("then")
      local blk = parse_block()
      nc = nc + 1
      clauses[nc] = { cond = cond, block = blk }
      local els = nil
      while true do
        if check("elseif") then
          advance()
          local c2 = parse_expr()
          expect("then")
          local b2 = parse_block()
          nc = nc + 1
          clauses[nc] = { cond = c2, block = b2 }
        elseif check("else") then
          advance()
          els = parse_block()
          break
        else
          break
        end
      end
      expect("end")
      return { k = "if", clauses = clauses, elseblock = els }
    elseif t == "while" then
      advance()
      local cond = parse_expr()
      expect("do")
      p.loop_depth = p.loop_depth + 1
      local blk = parse_block()
      p.loop_depth = p.loop_depth - 1
      expect("end")
      return { k = "while", cond = cond, block = blk }
    elseif t == "repeat" then
      advance()
      p.loop_depth = p.loop_depth + 1
      local blk = parse_block()
      p.loop_depth = p.loop_depth - 1
      expect("until")
      local cond = parse_expr()
      return { k = "repeat", block = blk, cond = cond }
    elseif t == "do" then
      advance()
      local blk = parse_block()
      expect("end")
      return { k = "do", block = blk }
    elseif t == "for" then
      advance()
      local first = parse_name()
      if check("=") then
        advance()
        local start = parse_expr()
        expect(",")
        local limit = parse_expr()
        local step = nil
        if check(",") then
          advance()
          step = parse_expr()
        end
        expect("do")
        p.loop_depth = p.loop_depth + 1
        local blk = parse_block()
        p.loop_depth = p.loop_depth - 1
        expect("end")
        return { k = "fornum", var = first, start = start, limit = limit,
                 step = step, block = blk }
      else
        local names = { first }
        local nn = 1
        while check(",") do
          advance()
          nn = nn + 1
          names[nn] = parse_name()
        end
        expect("in")
        local exprs = parse_exprlist()
        expect("do")
        p.loop_depth = p.loop_depth + 1
        local blk = parse_block()
        p.loop_depth = p.loop_depth - 1
        expect("end")
        return { k = "forin", names = names, exprs = exprs, block = blk }
      end
    elseif t == "return" then
      advance()
      local exprs = {}
      local nt = tok().t
      if not (is_block_end(nt) or nt == ";") then
        exprs = parse_exprlist()
      end
      if check(";") then advance() end
      return { k = "return", exprs = exprs }
    elseif t == "break" then
      local tk = advance()
      local st = { k = "break", line = tk.line, in_loop = p.loop_depth > 0 }
      p.breaks[#p.breaks + 1] = st
      return st
    else
      local e = parse_prefixexp()
      local ct = tok().t
      if COMPOUND_OPS[ct] ~= nil then
        advance()
        if e.k ~= "name" and e.k ~= "index" then
          perror("syntax error: invalid assignment target")
        end
        local rhs = parse_expr()
        return { k = "compound", target = e, op = COMPOUND_OPS[ct],
                 rhs = rhs }
      elseif check("=") or check(",") then
        local targets = { e }
        local nt = 1
        while check(",") do
          advance()
          local e2 = parse_prefixexp()
          nt = nt + 1
          targets[nt] = e2
        end
        expect("=")
        local exprs = parse_exprlist()
        for i = 1, nt do
          local tg = targets[i]
          if tg.k ~= "name" and tg.k ~= "index" then
            perror("syntax error: invalid assignment target")
          end
        end
        return { k = "assign", targets = targets, exprs = exprs }
      else
        if e.k == "call" or (e.k == "paren" and e.e and e.e.k == "call") then
          return { k = "callstmt", expr = e }
        end
        if e.k == "name" or e.k == "index" then
          if COMPOUND_BASES[ct] then
            perror("'=' expected near '" .. ct .. "'")
          end
        end
        perror("syntax error: unexpected expression statement")
      end
    end
  end

  local function parse_statement()
    local line = tok().line
    local st = parse_statement_inner()
    st.line = line
    return st
  end

  parse_block = function()
    local stmts = {}
    local ns = 0
    while not is_block_end(tok().t) do
      if check(";") then
        advance()
      else
        ns = ns + 1
        local st = parse_statement()
        stmts[ns] = st
        if check(";") then advance() end
        if st.k == "return" or st.k == "break" then
          while check(";") do advance() end
          break
        end
      end
    end
    return { stmts = stmts }
  end

  local root = parse_block()
  expect("eof")
  for i = 1, #p.breaks do
    local st = p.breaks[i]
    if not st.in_loop then
      error(p.chunkname .. ":" .. tostring(st.line or 0) .. ": no loop to break", 0)
    end
  end
  return root
end

local function parse_source(source, chunkname)
  local toks = lex(source, chunkname)
  return parse_tokens(toks, chunkname)
end

-- ===========================================================================
-- Lexical resolver: bind names, build captured-local and upvalue chains.
-- ===========================================================================
local resolver_decl_id = 0

local function new_fn_ctx(parent)
  return {
    parent = parent,
    upvals = {},
    uvmap = {},
    scopes = {},
    chunkname = parent and parent.chunkname or nil,
  }
end

local function push_scope(ctx)
  ctx.scopes[#ctx.scopes + 1] = {}
end
local function pop_scope(ctx)
  local n = #ctx.scopes
  ctx.scopes[n] = nil
end
local function find_visible_const(ctx, name)
  local c = ctx
  while c ~= nil do
    for i = #c.scopes, 1, -1 do
      local d = c.scopes[i][name]
      if d ~= nil then
        if d.const then return d end
        break
      end
    end
    c = c.parent
  end
  return nil
end

local function declare_local(ctx, name, line)
  local prev = find_visible_const(ctx, name)
  if prev ~= nil then
    error((ctx.chunkname or "?") .. ":" .. tostring(line or 0) ..
      ": attempt to re-declare const variable '" .. tostring(name) .. "'", 0)
  end
  resolver_decl_id = resolver_decl_id + 1
  local decl = { id = resolver_decl_id, name = name, fn = ctx, captured = false }
  local sc = ctx.scopes[#ctx.scopes]
  sc[name] = decl
  return decl
end
local function find_local_in(ctx, name)
  for i = #ctx.scopes, 1, -1 do
    local d = ctx.scopes[i][name]
    if d ~= nil then return d end
  end
  return nil
end

local function ensure_upval(fn_ctx, decl)
  local cached = fn_ctx.uvmap[decl.id]
  if cached ~= nil then return cached end
  local parent = fn_ctx.parent
  if parent == nil then return nil end
  local entry
  if decl.fn == parent then
    entry = { source = "local", decl = decl }
    decl.captured = true
  else
    local pidx = ensure_upval(parent, decl)
    if pidx == nil then return nil end
    entry = { source = "upval", idx = pidx }
  end
  local idx = #fn_ctx.upvals + 1
  fn_ctx.upvals[idx] = entry
  fn_ctx.uvmap[decl.id] = idx
  return idx
end

local function resolve_name(fn_ctx, name)
  local d = find_local_in(fn_ctx, name)
  if d ~= nil then
    return { kind = "local", decl = d }
  end
  local anc = fn_ctx.parent
  while anc ~= nil do
    d = find_local_in(anc, name)
    if d ~= nil then
      local idx = ensure_upval(fn_ctx, d)
      return { kind = "upval", idx = idx, decl = d }
    end
    anc = anc.parent
  end
  return { kind = "global", name = name }
end

local resolve_expr, resolve_block, resolve_stmt, resolve_func

local function check_assign_const(ctx, stmt, target)
  if target.k == "name" and target.binding ~= nil then
    local b = target.binding
    local d = b.decl
    if d ~= nil and d.const then
      error((ctx.chunkname or "?") .. ":" .. tostring(stmt.line or 0) ..
        ": attempt to assign to const variable '" .. tostring(d.name) .. "'", 0)
    end
  end
end

resolve_func = function(parent_ctx, fnode)
  local ctx = new_fn_ctx(parent_ctx)
  fnode._fn = ctx
  push_scope(ctx)
  local pdecls = {}
  for i = 1, #fnode.params do
    pdecls[i] = declare_local(ctx, fnode.params[i], fnode.line)
  end
  fnode.pdecls = pdecls
  if fnode.namedvararg ~= nil then
    local d = declare_local(ctx, fnode.namedvararg, fnode.line)
    d.const = true
    fnode.named_decl = d
  end
  resolve_block(ctx, fnode.body)
  pop_scope(ctx)
end

resolve_block = function(ctx, block)
  push_scope(ctx)
  local stmts = block.stmts
  for i = 1, #stmts do
    resolve_stmt(ctx, stmts[i])
  end
  pop_scope(ctx)
end

resolve_stmt = function(ctx, stmt)
  local k = stmt.k
  if k == "local" then
    local exprs = stmt.exprs
    for i = 1, #exprs do resolve_expr(ctx, exprs[i]) end
    local decls = {}
    local names = stmt.names
    for i = 1, #names do
      decls[i] = declare_local(ctx, names[i], stmt.line)
    end
    stmt.decls = decls
  elseif k == "localfunc" then
    local d = declare_local(ctx, stmt.name, stmt.line)
    stmt.decl = d
    resolve_expr(ctx, stmt.func)
  elseif k == "assign" then
    local targets = stmt.targets
    for i = 1, #targets do resolve_expr(ctx, targets[i]) end
    for i = 1, #targets do check_assign_const(ctx, stmt, targets[i]) end
    local exprs = stmt.exprs
    for i = 1, #exprs do resolve_expr(ctx, exprs[i]) end
  elseif k == "compound" then
    resolve_expr(ctx, stmt.target)
    check_assign_const(ctx, stmt, stmt.target)
    resolve_expr(ctx, stmt.rhs)
  elseif k == "callstmt" then
    resolve_expr(ctx, stmt.expr)
  elseif k == "if" then
    local clauses = stmt.clauses
    for i = 1, #clauses do
      resolve_expr(ctx, clauses[i].cond)
      resolve_block(ctx, clauses[i].block)
    end
    if stmt.elseblock ~= nil then
      resolve_block(ctx, stmt.elseblock)
    end
  elseif k == "while" then
    resolve_expr(ctx, stmt.cond)
    resolve_block(ctx, stmt.block)
  elseif k == "repeat" then
    push_scope(ctx)
    local stmts = stmt.block.stmts
    for i = 1, #stmts do resolve_stmt(ctx, stmts[i]) end
    resolve_expr(ctx, stmt.cond)
    pop_scope(ctx)
  elseif k == "do" then
    resolve_block(ctx, stmt.block)
  elseif k == "fornum" then
    resolve_expr(ctx, stmt.start)
    resolve_expr(ctx, stmt.limit)
    if stmt.step ~= nil then resolve_expr(ctx, stmt.step) end
    push_scope(ctx)
    local d = declare_local(ctx, stmt.var, stmt.line)
    stmt.vdecl = d
    resolve_block(ctx, stmt.block)
    pop_scope(ctx)
  elseif k == "forin" then
    local exprs = stmt.exprs
    for i = 1, #exprs do resolve_expr(ctx, exprs[i]) end
    push_scope(ctx)
    local decls = {}
    local names = stmt.names
    for i = 1, #names do
      decls[i] = declare_local(ctx, names[i], stmt.line)
    end
    stmt.ndecls = decls
    resolve_block(ctx, stmt.block)
    pop_scope(ctx)
  elseif k == "return" then
    local exprs = stmt.exprs
    for i = 1, #exprs do resolve_expr(ctx, exprs[i]) end
  end
  -- break: nothing
end

resolve_expr = function(ctx, e)
  local k = e.k
  if k == "name" then
    e.binding = resolve_name(ctx, e.v)
  elseif k == "paren" then
    resolve_expr(ctx, e.e)
  elseif k == "un" then
    resolve_expr(ctx, e.e)
  elseif k == "bin" then
    resolve_expr(ctx, e.l)
    resolve_expr(ctx, e.r)
  elseif k == "index" then
    resolve_expr(ctx, e.t)
    resolve_expr(ctx, e.key)
  elseif k == "call" then
    resolve_expr(ctx, e.f)
    local args = e.args
    for i = 1, #args do resolve_expr(ctx, args[i]) end
  elseif k == "table" then
    local fields = e.fields
    for i = 1, #fields do
      local f = fields[i]
      if f.k == "pos" then
        resolve_expr(ctx, f.e)
      else
        resolve_expr(ctx, f.key)
        resolve_expr(ctx, f.val)
      end
    end
  elseif k == "func" then
    resolve_func(ctx, e)
  end
end

-- ===========================================================================
-- SSA IR compiler
-- ===========================================================================
local function compile_program(ast, chunkname, O)
  local fnctx = new_fn_ctx(nil)
  fnctx.chunkname = chunkname
  ast._fn = fnctx
  -- Chunks are vararg functions with an outermost local scope.
  resolve_block(fnctx, ast)
  local chunk_node = {
    params = {}, pdecls = {}, vararg = true, body = ast, _fn = fnctx,
  }

  local function new_proto(name, nparams, is_vararg)
    return {
      name = name,
      chunkname = chunkname or "?",
      nparams = nparams or 0,
      is_vararg = is_vararg and true or false,
      consts = {},
      nconst = 0,
      nvalues = 0,
      params = {},
      blocks = {},
      protos = {},
      nupvals = 0,
    }
  end

  local function new_fs(proto, fn)
    return {
      proto = proto,
      fn = fn,
      env = {},
      active = {},
      nextval = 1,
      nilconst = nil,
      constmap = {},
      breaks = {},
      cur = nil,
    }
  end

  local function new_block(fs)
    local p = fs.proto
    local b = { id = #p.blocks + 1, phis = {}, instrs = {}, term = nil }
    p.blocks[b.id] = b
    return b
  end

  local function newval(fs)
    local v = fs.nextval
    fs.nextval = v + 1
    return v
  end

  local function intern_const(fs, v)
    if v == nil then
      if fs.nilconst ~= nil then return fs.nilconst end
      local p = fs.proto
      local idx = p.nconst + 1
      p.nconst = idx
      p.consts[idx] = nil
      fs.nilconst = -idx
      return fs.nilconst
    end
    local m = fs.constmap
    local op = m[v]
    if op ~= nil then return op end
    local p = fs.proto
    local idx = p.nconst + 1
    p.nconst = idx
    p.consts[idx] = v
    op = -idx
    m[v] = op
    return op
  end

  local function emit(fs, ins)
    local b = fs.cur
    local n = #b.instrs + 1
    if fs.line ~= nil then ins.line = fs.line end
    b.instrs[n] = ins
    return ins
  end

  local function terminate(fs, term)
    if fs.line ~= nil then term.line = fs.line end
    fs.cur.term = term
    return term
  end

  local function copy_list(a)
    local o = {}
    for i = 1, #a do o[i] = a[i] end
    return o
  end

  local function copy_env(env, active)
    local o = {}
    for i = 1, #active do
      local d = active[i]
      o[d.id] = env[d.id]
    end
    return o
  end

  local function push_active(fs, decl)
    local n = #fs.active + 1
    fs.active[n] = decl
  end

  local function mark_scope(fs)
    return #fs.active
  end

  local function close_scope(fs, mark)
    for i = #fs.active, mark + 1, -1 do
      local d = fs.active[i]
      fs.env[d.id] = nil
      fs.active[i] = nil
    end
  end

  local function add_phi(fs, block, args)
    local dst = newval(fs)
    local phi = { dst = dst, args = args }
    local n = #block.phis + 1
    block.phis[n] = phi
    return dst, phi
  end

  local function phi_add_arg(phi, pred, val)
    local n = #phi.args + 1
    phi.args[n] = { pred = pred, val = val }
  end

  local function merge_env(fs, block, active, incoming)
    local env = {}
    for i = 1, #active do
      local d = active[i]
      local id = d.id
      local n = #incoming
      local first
      if n > 0 then first = incoming[1].env[id] else first = intern_const(fs, nil) end
      local same = true
      for j = 2, n do
        if incoming[j].env[id] ~= first then same = false; break end
      end
      if n <= 1 or same then
        env[id] = first
      else
        local dst = newval(fs)
        local args = {}
        for j = 1, n do
          args[j] = { pred = incoming[j].block, val = incoming[j].env[id] }
        end
        local nphi = #block.phis + 1
        block.phis[nphi] = { dst = dst, args = args }
        env[id] = dst
      end
    end
    return env
  end

  local is_multret
  local compile_expr_single, compile_expr_multi, compile_expr_discard
  local compile_call, compile_table
  local compile_function, compile_closure_value
  local compile_stmt, compile_block_stmts, compile_block_scoped
  local eval_explist_adjust
  local compile_if_clauses

  is_multret = function(e)
    return e.k == "call" or e.k == "vararg"
  end

  local function assign_name(fs, binding, val)
    if binding.kind == "local" then
      local d = binding.decl
      if d.captured then
        local cell = fs.env[d.id]
        emit(fs, { O.CELLSET, cell, val })
      else
        fs.env[d.id] = val
      end
    elseif binding.kind == "upval" then
      emit(fs, { O.SETUPVAL, binding.idx, val })
    else
      local key = intern_const(fs, binding.name)
      emit(fs, { O.SETGLOBAL, key, val })
    end
  end

  local function emit_binop(fs, op, l, r, compound)
    local opn
    if op == "+" then opn = O.ADD
    elseif op == "-" then opn = O.SUB
    elseif op == "*" then opn = O.MUL
    elseif op == "/" then opn = O.DIV
    elseif op == "%" then opn = O.MOD
    elseif op == "^" then opn = O.POW
    elseif op == ".." then opn = O.CONCAT
    elseif op == "//" then opn = O.IDIV
    elseif op == "&" then opn = O.BAND
    elseif op == "|" then opn = O.BOR
    elseif op == "~" then opn = O.BXOR
    elseif op == "<<" then opn = O.SHL
    elseif op == ">>" then opn = O.SHR
    elseif op == "~>>" then opn = O.SAR
    elseif op == "==" then opn = O.EQ
    elseif op == "~=" then opn = O.NE
    elseif op == "<" then opn = O.LT
    elseif op == "<=" then opn = O.LE
    elseif op == ">" then opn = O.LT; l, r = r, l
    elseif op == ">=" then opn = O.LE; l, r = r, l
    else error("unknown binary operator: " .. tostring(op)) end
    local d = newval(fs)
    if compound then
      emit(fs, { opn, d, l, r, true })
    else
      emit(fs, { opn, d, l, r })
    end
    return d
  end

  compile_expr_single = function(fs, e)
    local k = e.k
    if k == "nil" then return intern_const(fs, nil)
    elseif k == "true" then return intern_const(fs, true)
    elseif k == "false" then return intern_const(fs, false)
    elseif k == "num" or k == "str" then return intern_const(fs, e.v)
    elseif k == "vararg" then
      if not fs.proto.is_vararg then
        error("cannot use '...' outside a vararg function", 0)
      end
      local d = newval(fs)
      emit(fs, { O.VARARG1, d })
      return d
    elseif k == "paren" then
      return compile_expr_single(fs, e.e)
    elseif k == "name" then
      local b = e.binding
      if b.kind == "local" then
        local d = b.decl
        if d.captured then
          local d2 = newval(fs)
          emit(fs, { O.CELLGET, d2, fs.env[d.id] })
          return d2
        end
        return fs.env[d.id]
      elseif b.kind == "upval" then
        local d = newval(fs)
        emit(fs, { O.GETUPVAL, d, b.idx })
        return d
      else
        local d = newval(fs)
        emit(fs, { O.GETGLOBAL, d, intern_const(fs, b.name) })
        return d
      end
    elseif k == "un" then
      local a = compile_expr_single(fs, e.e)
      local d = newval(fs)
      local op = e.op
      if op == "-" then emit(fs, { O.UNM, d, a })
      elseif op == "not" then emit(fs, { O.NOT, d, a })
      elseif op == "~" then emit(fs, { O.BNOT, d, a })
      else emit(fs, { O.LEN, d, a }) end
      return d
    elseif k == "bin" then
      local op = e.op
      if op == "and" or op == "or" then
        local l = compile_expr_single(fs, e.l)
        local cond_block = fs.cur
        local rhs = new_block(fs)
        local merge = new_block(fs)
        if op == "and" then
          terminate(fs, { O.BR, cond = l, t = rhs.id, f = merge.id })
        else
          terminate(fs, { O.BR, cond = l, t = merge.id, f = rhs.id })
        end
        local saved_env = copy_env(fs.env, fs.active)
        local saved_active = copy_list(fs.active)
        fs.cur = rhs
        local r = compile_expr_single(fs, e.r)
        local rhs_end = fs.cur
        terminate(fs, { O.JMP, target = merge.id })
        fs.cur = merge
        fs.env = saved_env
        fs.active = saved_active
        local d = newval(fs)
        local phi = {
          dst = d,
          args = {
            { pred = cond_block.id, val = l },
            { pred = rhs_end.id, val = r },
          },
        }
        merge.phis[1] = phi
        return d
      end
      local l = compile_expr_single(fs, e.l)
      local r = compile_expr_single(fs, e.r)
      return emit_binop(fs, op, l, r, nil)
    elseif k == "index" then
      local t = compile_expr_single(fs, e.t)
      local key = compile_expr_single(fs, e.key)
      local d = newval(fs)
      emit(fs, { O.GETTABLE, d, t, key })
      return d
    elseif k == "call" then
      return compile_call(fs, e, 1)
    elseif k == "table" then
      return compile_table(fs, e)
    elseif k == "func" then
      return compile_closure_value(fs, e)
    else
      error("cannot compile expression: " .. tostring(k))
    end
  end

  compile_expr_multi = function(fs, e)
    if e.k == "call" then
      return compile_call(fs, e, 2)
    elseif e.k == "vararg" then
      if not fs.proto.is_vararg then
        error("cannot use '...' outside a vararg function", 0)
      end
      local d = newval(fs)
      emit(fs, { O.VARARGM, d })
      return d
    else
      error("expression is not multi-valued: " .. tostring(e.k))
    end
  end

  compile_expr_discard = function(fs, e)
    if e.k == "call" then
      compile_call(fs, e, 0)
    elseif e.k == "vararg" then
      if not fs.proto.is_vararg then
        error("cannot use '...' outside a vararg function", 0)
      end
      -- evaluating ... has no side effect
    elseif e.k == "paren" and e.e.k == "call" then
      compile_expr_single(fs, e)
    else
      compile_expr_single(fs, e)
    end
  end

  compile_call = function(fs, e, mode)
    local args = {}
    local na = 0
    local callee
    if e.method ~= nil then
      local obj = compile_expr_single(fs, e.f)
      local key = intern_const(fs, e.method)
      callee = newval(fs)
      emit(fs, { O.GETTABLE, callee, obj, key })
      na = na + 1
      args[na] = obj
    else
      callee = compile_expr_single(fs, e.f)
    end
    local explicit = e.args
    local multi = nil
    for i = 1, #explicit do
      local a = explicit[i]
      if i == #explicit and is_multret(a) then
        multi = compile_expr_multi(fs, a)
      else
        local v = compile_expr_single(fs, a)
        na = na + 1
        args[na] = v
      end
    end
    if mode == 0 then
      emit(fs, { O.CALL0, callee, args, multi })
      return nil
    elseif mode == 3 then
      terminate(fs, { O.TAILCALL, callee = callee, args = args, multi = multi })
      return nil
    else
      local d = newval(fs)
      local op = (mode == 2) and O.CALLM or O.CALL1
      emit(fs, { op, d, callee, args, multi })
      return d
    end
  end

  compile_table = function(fs, e)
    local d = newval(fs)
    emit(fs, { O.NEWTABLE, d })
    local fields = e.fields
    local nf = #fields
    local idx = 1
    for i = 1, nf do
      local f = fields[i]
      if f.k == "pos" then
        if i == nf and is_multret(f.e) then
          local t = compile_expr_multi(fs, f.e)
          emit(fs, { O.SETLISTM, d, idx, t })
        else
          local v = compile_expr_single(fs, f.e)
          local key = intern_const(fs, idx)
          emit(fs, { O.SETTABLE, d, key, v })
          idx = idx + 1
        end
      else
        local key = compile_expr_single(fs, f.key)
        local val = compile_expr_single(fs, f.val)
        emit(fs, { O.SETTABLE, d, key, val })
      end
    end
    return d
  end

  compile_closure_value = function(fs, e)
    local pidx = compile_function(fs, e)
    local child_ctx = e._fn
    local srcs = {}
    local ups = child_ctx.upvals
    for i = 1, #ups do
      local u = ups[i]
      if u.source == "local" then
        local cell = fs.env[u.decl.id]
        srcs[i] = { kind = 0, val = cell }
      else
        srcs[i] = { kind = 1, idx = u.idx }
      end
    end
    local d = newval(fs)
    emit(fs, { O.CLOSURE, d, pidx, srcs })
    return d
  end

  eval_explist_adjust = function(fs, exprs, n)
    local res = {}
    local m = #exprs
    local nilk = intern_const(fs, nil)
    if m == 0 then
      for i = 1, n do res[i] = nilk end
      return res
    end
    if m <= n then
      for i = 1, m - 1 do
        res[i] = compile_expr_single(fs, exprs[i])
      end
      local last = exprs[m]
      local need = n - (m - 1)
      if is_multret(last) then
        if need == 1 then
          res[m] = compile_expr_single(fs, last)
        else
          local t = compile_expr_multi(fs, last)
          for j = 0, need - 1 do
            local d = newval(fs)
            emit(fs, { O.TUPLEGET, d, t, j })
            res[m + j] = d
          end
        end
      else
        res[m] = compile_expr_single(fs, last)
        for i = m + 1, n do res[i] = nilk end
      end
      return res
    else
      for i = 1, n do
        res[i] = compile_expr_single(fs, exprs[i])
      end
      for i = n + 1, m do
        compile_expr_discard(fs, exprs[i])
      end
      return res
    end
  end

  compile_if_clauses = function(fs, clauses, idx, elseblock, merge, base_env, base_active, incoming)
    local cl = clauses[idx]
    local cond = compile_expr_single(fs, cl.cond)
    local cond_pred = fs.cur
    local then_block = new_block(fs)
    local else_block = new_block(fs)
    terminate(fs, { O.BR, cond = cond, t = then_block.id, f = else_block.id })

    fs.cur = then_block
    fs.env = copy_env(base_env, base_active)
    fs.active = copy_list(base_active)
    compile_block_scoped(fs, cl.block.stmts)
    if fs.cur.term == nil then
      local env = copy_env(fs.env, base_active)
      local bid = fs.cur.id
      terminate(fs, { O.JMP, target = merge.id })
      incoming[#incoming + 1] = { block = bid, env = env }
    end

    fs.cur = else_block
    fs.env = copy_env(base_env, base_active)
    fs.active = copy_list(base_active)
    if idx < #clauses then
      compile_if_clauses(fs, clauses, idx + 1, elseblock, merge, base_env, base_active, incoming)
    else
      if elseblock ~= nil then
        compile_block_scoped(fs, elseblock.stmts)
      end
      if fs.cur.term == nil then
        local env = copy_env(fs.env, base_active)
        local bid = fs.cur.id
        terminate(fs, { O.JMP, target = merge.id })
        incoming[#incoming + 1] = { block = bid, env = env }
      end
    end
  end

  local function header_phi_add_backedge(fs, phi_list, end_block_id, env_end, base_active)
    for i = 1, #phi_list do
      local rec = phi_list[i]
      phi_add_arg(rec.phi, end_block_id, env_end[rec.decl.id])
    end
  end

  local function make_header_phis(fs, header, base_active, pre_id, base_env)
    local header_env = {}
    local list = {}
    for i = 1, #base_active do
      local d = base_active[i]
      local dst, phi = add_phi(fs, header, { { pred = pre_id, val = base_env[d.id] } })
      header_env[d.id] = dst
      list[i] = { decl = d, phi = phi }
    end
    return header_env, list
  end

  compile_stmt = function(fs, stmt)
    fs.line = stmt.line or 0
    local k = stmt.k
    if k == "local" then
      local decls = stmt.decls
      local vals = eval_explist_adjust(fs, stmt.exprs, #decls)
      for i = 1, #decls do
        local d = decls[i]
        if d.captured then
          local cell = newval(fs)
          emit(fs, { O.CELLNEW, cell, vals[i] })
          fs.env[d.id] = cell
        else
          fs.env[d.id] = vals[i]
        end
        push_active(fs, d)
      end
    elseif k == "localfunc" then
      local d = stmt.decl
      push_active(fs, d)
      if d.captured then
        local cell = newval(fs)
        local nilk = intern_const(fs, nil)
        emit(fs, { O.CELLNEW, cell, nilk })
        fs.env[d.id] = cell
        local cl = compile_closure_value(fs, stmt.func)
        emit(fs, { O.CELLSET, cell, cl })
      else
        local cl = compile_closure_value(fs, stmt.func)
        fs.env[d.id] = cl
      end
    elseif k == "compound" then
      local tg = stmt.target
      local op = stmt.op
      if tg.k == "name" then
        local binding = tg.binding
        local old = compile_expr_single(fs, tg)
        local rhs = compile_expr_single(fs, stmt.rhs)
        local res = emit_binop(fs, op, old, rhs, true)
        assign_name(fs, binding, res)
      else
        local t = compile_expr_single(fs, tg.t)
        local key = compile_expr_single(fs, tg.key)
        local old = newval(fs)
        emit(fs, { O.GETTABLE, old, t, key })
        local rhs = compile_expr_single(fs, stmt.rhs)
        local res = emit_binop(fs, op, old, rhs, true)
        emit(fs, { O.SETTABLE, t, key, res })
      end
    elseif k == "assign" then
      local targets = stmt.targets
      -- Lua fixes LHS table/index targets left-to-right before evaluating
      -- the RHS expression list, then performs stores right-to-left.
      local prepared = {}
      for i = 1, #targets do
        local tg = targets[i]
        if tg.k == "name" then
          prepared[i] = { kind = "name", binding = tg.binding }
        else
          local t = compile_expr_single(fs, tg.t)
          local key = compile_expr_single(fs, tg.key)
          prepared[i] = { kind = "index", t = t, key = key }
        end
      end
      local vals = eval_explist_adjust(fs, stmt.exprs, #targets)
      for i = #targets, 1, -1 do
        local tg = prepared[i]
        local val = vals[i]
        if tg.kind == "name" then
          assign_name(fs, tg.binding, val)
        else
          emit(fs, { O.SETTABLE, tg.t, tg.key, val })
        end
      end
    elseif k == "callstmt" then
      compile_expr_discard(fs, stmt.expr)
    elseif k == "if" then
      local base_env = copy_env(fs.env, fs.active)
      local base_active = copy_list(fs.active)
      local merge = new_block(fs)
      local incoming = {}
      compile_if_clauses(fs, stmt.clauses, 1, stmt.elseblock, merge,
                         base_env, base_active, incoming)
      local merged = merge_env(fs, merge, base_active, incoming)
      if #incoming == 0 then
        merge.term = { O.RETURN, vals = {}, multi = nil }
      end
      fs.cur = merge
      fs.env = merged
      fs.active = copy_list(base_active)
    elseif k == "while" then
      local base_env = copy_env(fs.env, fs.active)
      local base_active = copy_list(fs.active)
      local pre = fs.cur
      local header = new_block(fs)
      local exit = new_block(fs)
      local header_env, phis = make_header_phis(fs, header, base_active, pre.id, base_env)
      terminate(fs, { O.JMP, target = header.id })
      fs.cur = header
      fs.env = header_env
      fs.active = copy_list(base_active)
      local cond = compile_expr_single(fs, stmt.cond)
      local cond_block = fs.cur
      local body = new_block(fs)
      terminate(fs, { O.BR, cond = cond, t = body.id, f = exit.id })
      local exit_incoming = {}
      exit_incoming[#exit_incoming + 1] = {
        block = cond_block.id,
        env = copy_env(fs.env, base_active),
      }
      local ctx = { exit = exit, outer_active = base_active, incoming = {} }
      fs.breaks[#fs.breaks + 1] = ctx
      fs.cur = body
      fs.env = copy_env(header_env, base_active)
      fs.active = copy_list(base_active)
      compile_block_scoped(fs, stmt.block.stmts)
      if fs.cur.term == nil then
        local end_block = fs.cur
        local env_end = copy_env(fs.env, base_active)
        terminate(fs, { O.JMP, target = header.id })
        header_phi_add_backedge(fs, phis, end_block.id, env_end, base_active)
      end
      fs.breaks[#fs.breaks] = nil
      for i = 1, #ctx.incoming do
        exit_incoming[#exit_incoming + 1] = ctx.incoming[i]
      end
      local merged = merge_env(fs, exit, base_active, exit_incoming)
      fs.cur = exit
      fs.env = merged
      fs.active = copy_list(base_active)
    elseif k == "repeat" then
      local base_env = copy_env(fs.env, fs.active)
      local base_active = copy_list(fs.active)
      local pre = fs.cur
      local header = new_block(fs)
      local exit = new_block(fs)
      local header_env, phis = make_header_phis(fs, header, base_active, pre.id, base_env)
      terminate(fs, { O.JMP, target = header.id })
      fs.cur = header
      fs.env = header_env
      fs.active = copy_list(base_active)
      local ctx = { exit = exit, outer_active = base_active, incoming = {} }
      fs.breaks[#fs.breaks + 1] = ctx
      local mark = mark_scope(fs)
      compile_block_stmts(fs, stmt.block.stmts)
      local exit_incoming = {}
      if fs.cur.term == nil then
        local cond = compile_expr_single(fs, stmt.cond)
        local cond_block = fs.cur
        local env_outer = copy_env(fs.env, base_active)
        terminate(fs, { O.BR, cond = cond, t = exit.id, f = header.id })
        header_phi_add_backedge(fs, phis, cond_block.id, env_outer, base_active)
        exit_incoming[#exit_incoming + 1] = { block = cond_block.id, env = env_outer }
      end
      close_scope(fs, mark)
      fs.breaks[#fs.breaks] = nil
      for i = 1, #ctx.incoming do
        exit_incoming[#exit_incoming + 1] = ctx.incoming[i]
      end
      local merged = merge_env(fs, exit, base_active, exit_incoming)
      if #exit_incoming == 0 then
        exit.term = { O.RETURN, vals = {}, multi = nil }
      end
      fs.cur = exit
      fs.env = merged
      fs.active = copy_list(base_active)
    elseif k == "do" then
      compile_block_scoped(fs, stmt.block.stmts)
    elseif k == "fornum" then
      local base_env = copy_env(fs.env, fs.active)
      local base_active = copy_list(fs.active)
      local pre = fs.cur
      local startv = compile_expr_single(fs, stmt.start)
      local limitv = compile_expr_single(fs, stmt.limit)
      local stepv
      if stmt.step ~= nil then
        stepv = compile_expr_single(fs, stmt.step)
      else
        stepv = intern_const(fs, 1)
      end
      local init = newval(fs)
      emit(fs, { O.TONUM, init, startv, 1 })
      local lim = newval(fs)
      emit(fs, { O.TONUM, lim, limitv, 2 })
      local stp = newval(fs)
      emit(fs, { O.TONUM, stp, stepv, 3 })
      local header = new_block(fs)
      local exit = new_block(fs)
      local cond0 = newval(fs)
      emit(fs, { O.FORCMP, cond0, init, lim, stp })
      terminate(fs, { O.BR, cond = cond0, t = header.id, f = exit.id })
      local header_env, phis = make_header_phis(fs, header, base_active, pre.id, base_env)
      local ctl, ctl_phi = add_phi(fs, header, { { pred = pre.id, val = init } })
      local exit_incoming = {}
      exit_incoming[#exit_incoming + 1] = { block = pre.id, env = copy_env(base_env, base_active) }
      fs.cur = header
      fs.env = copy_env(header_env, base_active)
      fs.active = copy_list(base_active)
      local vdecl = stmt.vdecl
      local vmark = mark_scope(fs)
      push_active(fs, vdecl)
      if vdecl.captured then
        local cell = newval(fs)
        emit(fs, { O.CELLNEW, cell, ctl })
        fs.env[vdecl.id] = cell
      else
        fs.env[vdecl.id] = ctl
      end
      local ctx = { exit = exit, outer_active = base_active, incoming = {} }
      fs.breaks[#fs.breaks + 1] = ctx
      compile_block_scoped(fs, stmt.block.stmts)
      if fs.cur.term == nil then
        local end_block = fs.cur
        local env_end = copy_env(fs.env, base_active)
        local nxt = newval(fs)
        emit(fs, { O.ADD, nxt, ctl, stp })
        local cond = newval(fs)
        emit(fs, { O.FORCMP, cond, nxt, lim, stp })
        terminate(fs, { O.BR, cond = cond, t = header.id, f = exit.id })
        header_phi_add_backedge(fs, phis, end_block.id, env_end, base_active)
        phi_add_arg(ctl_phi, end_block.id, nxt)
        exit_incoming[#exit_incoming + 1] = { block = end_block.id, env = env_end }
      end
      close_scope(fs, vmark)
      fs.breaks[#fs.breaks] = nil
      for i = 1, #ctx.incoming do
        exit_incoming[#exit_incoming + 1] = ctx.incoming[i]
      end
      local merged = merge_env(fs, exit, base_active, exit_incoming)
      fs.cur = exit
      fs.env = merged
      fs.active = copy_list(base_active)
    elseif k == "forin" then
      local base_env = copy_env(fs.env, fs.active)
      local base_active = copy_list(fs.active)
      local pre = fs.cur
      local vals = eval_explist_adjust(fs, stmt.exprs, 3)
      local fval, sval, ctl0 = vals[1], vals[2], vals[3]
      local header = new_block(fs)
      local exit = new_block(fs)
      local header_env, phis = make_header_phis(fs, header, base_active, pre.id, base_env)
      local ctl, ctl_phi = add_phi(fs, header, { { pred = pre.id, val = ctl0 } })
      terminate(fs, { O.JMP, target = header.id })
      fs.cur = header
      fs.env = copy_env(header_env, base_active)
      fs.active = copy_list(base_active)
      local t = newval(fs)
      emit(fs, { O.CALLM, t, fval, { sval, ctl }, nil })
      local v1 = newval(fs)
      emit(fs, { O.TUPLEGET, v1, t, 0 })
      local nilk = intern_const(fs, nil)
      local isnil = newval(fs)
      emit(fs, { O.EQ, isnil, v1, nilk })
      local body = new_block(fs)
      terminate(fs, { O.BR, cond = isnil, t = exit.id, f = body.id })
      local exit_incoming = {}
      exit_incoming[#exit_incoming + 1] = {
        block = header.id,
        env = copy_env(fs.env, base_active),
      }
      fs.cur = body
      fs.env = copy_env(header_env, base_active)
      fs.active = copy_list(base_active)
      local vmark = mark_scope(fs)
      local decls = stmt.ndecls
      for i = 1, #decls do
        local d = decls[i]
        local val
        if i == 1 then
          val = v1
        else
          val = newval(fs)
          emit(fs, { O.TUPLEGET, val, t, i - 1 })
        end
        push_active(fs, d)
        if d.captured then
          local cell = newval(fs)
          emit(fs, { O.CELLNEW, cell, val })
          fs.env[d.id] = cell
        else
          fs.env[d.id] = val
        end
      end
      local ctx = { exit = exit, outer_active = base_active, incoming = {} }
      fs.breaks[#fs.breaks + 1] = ctx
      compile_block_scoped(fs, stmt.block.stmts)
      if fs.cur.term == nil then
        local end_block = fs.cur
        local env_end = copy_env(fs.env, base_active)
        terminate(fs, { O.JMP, target = header.id })
        header_phi_add_backedge(fs, phis, end_block.id, env_end, base_active)
        phi_add_arg(ctl_phi, end_block.id, v1)
      end
      close_scope(fs, vmark)
      fs.breaks[#fs.breaks] = nil
      for i = 1, #ctx.incoming do
        exit_incoming[#exit_incoming + 1] = ctx.incoming[i]
      end
      local merged = merge_env(fs, exit, base_active, exit_incoming)
      fs.cur = exit
      fs.env = merged
      fs.active = copy_list(base_active)
    elseif k == "return" then
      local exprs = stmt.exprs
      local n = #exprs
      if n == 1 and exprs[1].k == "call" then
        -- Proper tail call: only a single unparenthesized call expression
        -- is eligible; `return (f())` truncates and is compiled normally.
        compile_call(fs, exprs[1], 3)
      else
        local vals = {}
        local multi = nil
        if n > 0 then
          for i = 1, n - 1 do
            vals[i] = compile_expr_single(fs, exprs[i])
          end
          local last = exprs[n]
          if is_multret(last) then
            multi = compile_expr_multi(fs, last)
          else
            vals[n] = compile_expr_single(fs, last)
          end
        end
        terminate(fs, { O.RETURN, vals = vals, multi = multi })
      end
    elseif k == "break" then
      local ctx = fs.breaks[#fs.breaks]
      if ctx == nil then error("break outside loop at " .. tostring(chunkname)) end
      local bid = fs.cur.id
      local env = copy_env(fs.env, ctx.outer_active)
      terminate(fs, { O.JMP, target = ctx.exit.id })
      ctx.incoming[#ctx.incoming + 1] = { block = bid, env = env }
    else
      error("unknown statement: " .. tostring(k))
    end
  end

  compile_block_stmts = function(fs, stmts)
    for i = 1, #stmts do
      compile_stmt(fs, stmts[i])
      if fs.cur.term ~= nil then break end
    end
  end

  compile_block_scoped = function(fs, stmts)
    local mark = mark_scope(fs)
    compile_block_stmts(fs, stmts)
    close_scope(fs, mark)
  end

  -- Walk every value operand slot in a finalized proto and replace it via
  -- mapval. Constants (id <= proto.nconst) are included; mapval handles them.
  local function map_proto_operands(proto, mapval)
    local params = proto.params
    for i = 1, #params do params[i] = mapval(params[i]) end
    local blocks = proto.blocks
    for bi = 1, #blocks do
      local b = blocks[bi]
      local phis = b.phis
      for pi = 1, #phis do
        local phi = phis[pi]
        phi.dst = mapval(phi.dst)
        local args = phi.args
        for ai = 1, #args do args[ai].val = mapval(args[ai].val) end
      end
      local instrs = b.instrs
      for ii = 1, #instrs do
        local ins = instrs[ii]
        local op = ins[1]
        if op == O.ADD or op == O.SUB or op == O.MUL or op == O.DIV or
           op == O.MOD or op == O.POW or op == O.CONCAT or
           op == O.IDIV or op == O.BAND or op == O.BOR or op == O.BXOR or
           op == O.SHL or op == O.SHR or op == O.SAR or
           op == O.EQ or op == O.NE or op == O.LT or op == O.LE or
           op == O.GT or op == O.GE then
          ins[2] = mapval(ins[2]); ins[3] = mapval(ins[3]); ins[4] = mapval(ins[4])
        elseif op == O.UNM or op == O.NOT or op == O.LEN or op == O.BNOT then
          ins[2] = mapval(ins[2]); ins[3] = mapval(ins[3])
        elseif op == O.TONUM then
          ins[2] = mapval(ins[2]); ins[3] = mapval(ins[3])
        elseif op == O.FORCMP then
          ins[2] = mapval(ins[2]); ins[3] = mapval(ins[3])
          ins[4] = mapval(ins[4]); ins[5] = mapval(ins[5])
        elseif op == O.TUPLEGET then
          ins[2] = mapval(ins[2]); ins[3] = mapval(ins[3])
        elseif op == O.VARARG1 or op == O.VARARGM or op == O.VARGT then
          ins[2] = mapval(ins[2])
        elseif op == O.CELLNEW or op == O.CELLGET then
          ins[2] = mapval(ins[2]); ins[3] = mapval(ins[3])
        elseif op == O.CELLSET then
          ins[2] = mapval(ins[2]); ins[3] = mapval(ins[3])
        elseif op == O.GETGLOBAL or op == O.SETGLOBAL then
          ins[2] = mapval(ins[2]); ins[3] = mapval(ins[3])
        elseif op == O.GETUPVAL then
          ins[2] = mapval(ins[2])
        elseif op == O.SETUPVAL then
          ins[3] = mapval(ins[3])
        elseif op == O.GETTABLE or op == O.SETTABLE then
          ins[2] = mapval(ins[2]); ins[3] = mapval(ins[3])
          ins[4] = mapval(ins[4])
        elseif op == O.NEWTABLE then
          ins[2] = mapval(ins[2])
        elseif op == O.SETLISTM then
          ins[2] = mapval(ins[2]); ins[4] = mapval(ins[4])
        elseif op == O.CALL0 then
          ins[2] = mapval(ins[2])
          local args = ins[3]
          for ai = 1, #args do args[ai] = mapval(args[ai]) end
          ins[4] = mapval(ins[4])
        elseif op == O.CALL1 or op == O.CALLM then
          ins[2] = mapval(ins[2]); ins[3] = mapval(ins[3])
          local args = ins[4]
          for ai = 1, #args do args[ai] = mapval(args[ai]) end
          ins[5] = mapval(ins[5])
        elseif op == O.CLOSURE then
          ins[2] = mapval(ins[2])
          local srcs = ins[4]
          for si = 1, #srcs do
            local src = srcs[si]
            if src.kind == 0 then src.val = mapval(src.val) end
          end
        else
          error("finalize: unknown opcode " .. tostring(op))
        end
      end
      local term = b.term
      if term ~= nil then
        if term[1] == O.BR then
          term.cond = mapval(term.cond)
        elseif term[1] == O.RETURN then
          local vals = term.vals
          for vi = 1, #vals do vals[vi] = mapval(vals[vi]) end
          term.multi = mapval(term.multi)
        elseif term[1] == O.TAILCALL then
          term.callee = mapval(term.callee)
          local args = term.args
          for ai = 1, #args do args[ai] = mapval(args[ai]) end
          term.multi = mapval(term.multi)
        end
      end
    end
  end

  -- Post-construction PHI cleanup: forward trivial PHIs (all non-self incoming
  -- values equal), drop PHIs with no remaining users, and compact the value id
  -- space so defined values stay dense in ascending id order. Constants remain
  -- 1..nconst and the IR schema/layout is unchanged.
  local function cleanup_proto(proto)
    if proto.nvalues <= proto.nconst then return end
    local blocks = proto.blocks
    local phis = {}
    local nphis = 0
    for bi = 1, #blocks do
      local bp = blocks[bi].phis
      for pi = 1, #bp do
        nphis = nphis + 1
        phis[nphis] = bp[pi]
      end
    end
    if nphis == 0 then return end
    local nc = proto.nconst
    local subst = {}
    local function resolve(v)
      if v <= nc then return v end
      local cur = v
      local guard = 0
      while true do
        local nx = subst[cur]
        if nx == nil then return cur end
        cur = nx
        if cur <= nc then return cur end
        guard = guard + 1
        if guard > nphis then return cur end
      end
    end
    local changed = true
    while changed do
      changed = false
      for i = 1, nphis do
        local phi = phis[i]
        local dst = phi.dst
        if subst[dst] == nil then
          local args = phi.args
          local base = nil
          local trivial = true
          for ai = 1, #args do
            local v = resolve(args[ai].val)
            if v ~= dst then
              if base == nil then
                base = v
              elseif base ~= v then
                trivial = false
                break
              end
            end
          end
          if trivial and base ~= nil and base ~= dst then
            subst[dst] = base
            changed = true
          end
        end
      end
    end
    local removed = {}
    for i = 1, nphis do
      local dst = phis[i].dst
      if subst[dst] ~= nil then removed[dst] = true end
    end
    -- Collect uses outside PHI args by temporarily hiding block PHI lists.
    local saved = {}
    for bi = 1, #blocks do
      saved[bi] = blocks[bi].phis
      blocks[bi].phis = {}
    end
    local base_used = {}
    map_proto_operands(proto, function(v)
      if v ~= nil and v > nc then
        local rv = resolve(v)
        if not removed[rv] then base_used[rv] = true end
      end
      return v
    end)
    for bi = 1, #blocks do blocks[bi].phis = saved[bi] end
    local dead_changed = true
    while dead_changed do
      dead_changed = false
      local used = {}
      for v = nc + 1, proto.nvalues do
        if base_used[v] then used[v] = true end
      end
      for i = 1, nphis do
        local phi = phis[i]
        local dst = phi.dst
        if not removed[dst] then
          local args = phi.args
          for ai = 1, #args do
            local rv = resolve(args[ai].val)
            if rv > nc and rv ~= dst and not removed[rv] then
              used[rv] = true
            end
          end
        end
      end
      for i = 1, nphis do
        local dst = phis[i].dst
        if not removed[dst] and not used[dst] then
          removed[dst] = true
          dead_changed = true
        end
      end
    end
    for bi = 1, #blocks do
      local old = blocks[bi].phis
      local new = {}
      local n = 0
      for pi = 1, #old do
        local phi = old[pi]
        if not removed[phi.dst] then
          n = n + 1
          new[n] = phi
        end
      end
      blocks[bi].phis = new
    end
    local map = {}
    local nextid = nc
    for v = nc + 1, proto.nvalues do
      if not removed[v] then
        nextid = nextid + 1
        map[v] = nextid
      end
    end
    map_proto_operands(proto, function(v)
      if v == nil then return nil end
      if v <= nc then return v end
      local rv = resolve(v)
      if rv <= nc then return rv end
      if removed[rv] then
        error("compiler cleanup: operand references removed value v" .. tostring(v))
      end
      return map[rv]
    end)
    proto.nvalues = nextid
  end

  -- Finalize: remap provisional value ids (>0 -> nconst+v) and constant
  -- operands (<0 -> -x) to a dense value id space with constants 1..nconst,
  -- then run the safe trivial/dead PHI cleanup pass.
  local function finalize_proto(proto, fs)
    local nc = proto.nconst
    local nv = fs.nextval - 1
    proto.nvalues = nc + nv
    local function rv(x)
      if x == nil then return nil end
      if x < 0 then return -x end
      return nc + x
    end
    map_proto_operands(proto, rv)
    cleanup_proto(proto)
  end

  compile_function = function(parent_fs, fnode)
    local fctx = fnode._fn
    local proto = new_proto("function", #fnode.params, fnode.vararg)
    proto.chunkname = parent_fs.proto.chunkname
    proto.nupvals = #fctx.upvals
    local fs = new_fs(proto, fctx)
    local entry = new_block(fs)
    fs.cur = entry
    local pdecls = fnode.pdecls
    for i = 1, #pdecls do
      local d = pdecls[i]
      local pv = newval(fs)
      proto.params[i] = pv
      if d.captured then
        local cell = newval(fs)
        emit(fs, { O.CELLNEW, cell, pv })
        fs.env[d.id] = cell
      else
        fs.env[d.id] = pv
      end
      push_active(fs, d)
    end
    if fnode.named_decl ~= nil then
      local d = fnode.named_decl
      local v = newval(fs)
      emit(fs, { O.VARGT, v })
      if d.captured then
        local cell = newval(fs)
        emit(fs, { O.CELLNEW, cell, v })
        fs.env[d.id] = cell
      else
        fs.env[d.id] = v
      end
      push_active(fs, d)
    end
    local mark = mark_scope(fs)
    compile_block_stmts(fs, fnode.body.stmts)
    close_scope(fs, mark)
    if fs.cur.term == nil then
      terminate(fs, { O.RETURN, vals = {}, multi = nil })
    end
    finalize_proto(proto, fs)
    local pidx = #parent_fs.proto.protos + 1
    parent_fs.proto.protos[pidx] = proto
    return pidx, proto
  end

  -- Compile the top-level chunk as a vararg function.
  local proto = new_proto("main", 0, true)
  proto.chunkname = chunkname or "?"
  proto.nupvals = 0
  local fs = new_fs(proto, chunk_node._fn)
  local entry = new_block(fs)
  fs.cur = entry
  local mark = mark_scope(fs)
  compile_block_stmts(fs, chunk_node.body.stmts)
  close_scope(fs, mark)
  if fs.cur.term == nil then
    terminate(fs, { O.RETURN, vals = {}, multi = nil })
  end
  finalize_proto(proto, fs)
  return proto
end

-- ===========================================================================
-- Public API
-- ===========================================================================
function M.parse(source, chunkname)
  return parse_source(source, chunkname or "?")
end

function M.compile(source, chunkname, O)
  local ast = parse_source(source, chunkname or "?")
  return compile_program(ast, chunkname or "?", O)
end

return M
