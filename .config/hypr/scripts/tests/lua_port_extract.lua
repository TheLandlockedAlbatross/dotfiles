-- Run a Hyprland 0.57 Lua config under a mock `hl` and dump everything it registers as JSON.
-- usage: HYPR_PORT_DIR=<tree> lua lua_port_extract.lua <entry.lua> > facts.json
-- The mock follows the 0.57.2 semantics that matter for a static comparison:
--   * require() of an absolute path loads that file (".lua" appended), a path with * is a sorted glob;
--   * hl.unbind(keys) removes binds whose display key matches after dropping whitespace and case;
--   * hl.monitor() merges into an earlier rule for the same output;
--   * hl.on("hyprland.start", fn) is recorded; fn is run afterwards with exec_cmd recorded as autostart.

local entry = arg[1]
local facts = {
  binds = {}, unbinds = {}, config = {}, monitors = {}, monitor_order = {}, workspace_rules = {},
  window_rules = {}, layer_rules = {}, devices = {}, env = {}, curves = {}, animations = {},
  autostart = {}, gestures = {}, events = {}, errors = {}, loaded = {}, theme_env = {},
}

local function shallow(t)
  local r = {}
  for k, v in pairs(t or {}) do r[k] = v end
  return r
end

-- dispatcher descriptors -------------------------------------------------------------------
local function dsp(name)
  return function(...)
    local n = select("#", ...)
    local a = { ... }
    if n > 1 then
      table.insert(facts.errors, "dispatcher " .. name .. " given " .. n .. " arguments")
    end
    return { __dsp = name, arg = a[1] }
  end
end

hl = {
  dsp = {
    exec_cmd = dsp("exec_cmd"), exec_raw = dsp("exec_raw"), focus = dsp("focus"), layout = dsp("layout"),
    send_shortcut = dsp("send_shortcut"), send_key_state = dsp("send_key_state"), submap = dsp("submap"),
    global = dsp("global"), dpms = dsp("dpms"), exit = dsp("exit"), pass = dsp("pass"),
    window = {}, workspace = {}, group = {}, cursor = {},
  },
}
for _, n in ipairs({ "close", "kill", "signal", "float", "fullscreen", "fullscreen_state", "pseudo", "move", "swap", "center",
  "cycle_next", "tag", "clear_tags", "toggle_swallow", "pin", "bring_to_top", "alter_zorder", "set_prop", "deny_from_group",
  "drag", "resize" }) do
  hl.dsp.window[n] = dsp("window." .. n)
end
for _, n in ipairs({ "rename", "change_id", "move", "swap_monitors", "toggle_special" }) do
  hl.dsp.workspace[n] = dsp("workspace." .. n)
end
for _, n in ipairs({ "toggle", "next", "prev", "active", "move_window", "lock", "lock_active" }) do
  hl.dsp.group[n] = dsp("group." .. n)
end
for _, n in ipairs({ "move", "move_to_corner" }) do
  hl.dsp.cursor[n] = dsp("cursor." .. n)
end

local function norm_key(s)
  return (s:gsub("%s", ""):lower())
end

local function where()
  local info = debug.getinfo(3, "Sl")
  return (info.short_src or "?") .. ":" .. tostring(info.currentline or 0)
end

function hl.bind(keys, d, opts)
  if type(d) == "function" then
    -- a function bind the port describes in o.bind_expressions (as Omarchy does for its menu)
    local expr = o and o.bind_expressions and o.bind_expressions[d]
    d = expr and { __dsp = "lua_expr", arg = expr } or { __dsp = "lua_function" }
  end
  table.insert(facts.binds, { keys = keys, dsp = d.__dsp, arg = d.arg, opts = shallow(opts), at = where() })
end

function hl.unbind(keys)
  local n = norm_key(keys)
  local kept, removed = {}, 0
  for _, b in ipairs(facts.binds) do
    if norm_key(b.keys) == n then
      removed = removed + 1
    else
      table.insert(kept, b)
    end
  end
  facts.binds = kept
  table.insert(facts.unbinds, { keys = keys, removed = removed, at = where() })
end

local function flatten(prefix, t)
  for k, v in pairs(t) do
    local key = prefix == "" and k or (prefix .. "." .. k)
    if type(v) == "table" and v.colors == nil and v[1] == nil then
      flatten(key, v)
    else
      facts.config[key] = { value = v, at = where() }
    end
  end
end
function hl.config(t) flatten("", t) end

function hl.monitor(spec)
  local out = spec.output
  local cur = facts.monitors[out]
  if not cur then
    cur = {}
    facts.monitors[out] = cur
    table.insert(facts.monitor_order, out)
  end
  for k, v in pairs(spec) do cur[k] = v end
end

function hl.workspace_rule(spec) table.insert(facts.workspace_rules, shallow(spec)) end

function hl.window_rule(spec)
  local r = shallow(spec)
  r.match = shallow(spec.match)
  r.at = where()
  table.insert(facts.window_rules, r)
  return { set_enabled = function() end, is_enabled = function() return true end }
end

function hl.layer_rule(spec)
  local r = shallow(spec)
  r.match = shallow(spec.match)
  table.insert(facts.layer_rules, r)
  return { set_enabled = function() end }
end

function hl.device(spec) table.insert(facts.devices, shallow(spec)) end
function hl.env(k, v)
  local at = where()
  -- the current theme's gum_env.lua (Omarchy 4.6.1 state file, loaded by HyprPort.load_theme_env) is kept
  -- apart: the hyprlang config never had it, so it is an intended addition, not part of the env comparison
  if at:find("gum_env.lua", 1, true) then
    table.insert(facts.theme_env, { k, v })
  else
    table.insert(facts.env, { k, v })
  end
end
function hl.curve(name, spec) table.insert(facts.curves, { name = name, spec = spec }) end
function hl.animation(spec) table.insert(facts.animations, shallow(spec)) end
function hl.gesture(spec) table.insert(facts.gestures, shallow(spec)) end
function hl.get_config() return nil end

local start_hooks = {}
function hl.on(ev, fn)
  table.insert(facts.events, ev)
  if ev == "hyprland.start" then table.insert(start_hooks, fn) end
  return {}
end
function hl.exec_cmd(cmd)
  table.insert(facts.errors, "hl.exec_cmd at parse time: " .. tostring(cmd))
end

-- Hyprland-style require ----------------------------------------------------------------------
local loaded = {}
local function load_file(path)
  table.insert(facts.loaded, path)
  local chunk, err = loadfile(path)
  if not chunk then error(err, 0) end
  local ok, res = pcall(chunk)
  if not ok then
    table.insert(facts.errors, "require(\"" .. path .. "\"): " .. tostring(res))
    return {}
  end
  return res == nil and true or res
end

local real_require = require
function require(name)
  if name:sub(1, 1) ~= "/" then return real_require(name) end
  if loaded[name] ~= nil then return loaded[name] end
  if name:find("[*?%[]") then
    local p = io.popen("for f in " .. name:gsub(" ", "\\ ") .. "; do [ -f \"$f\" ] && printf '%s\\n' \"$f\"; done 2>/dev/null")
    local files = {}
    for f in p:lines() do table.insert(files, f) end
    p:close()
    table.sort(files)
    if #files == 0 then error("module '" .. name .. "' not found: wildcard found no match", 0) end
    local res = {}
    for _, f in ipairs(files) do table.insert(res, load_file(f)) end
    loaded[name] = res
    return res
  end
  local path = name:match("%.lua$") and name or (name .. ".lua")
  local f = io.open(path, "r")
  if not f then error("module '" .. name .. "' not found", 0) end
  f:close()
  local r = load_file(path)
  loaded[name] = r
  return r
end

-- run ---------------------------------------------------------------------------------------
local ok, err = pcall(load_file, entry)
if not ok then table.insert(facts.errors, "entry: " .. tostring(err)) end

hl.exec_cmd = function(cmd) table.insert(facts.autostart, cmd) end
for _, fn in ipairs(start_hooks) do fn() end

-- json ----------------------------------------------------------------------------------------
local function enc(v)
  local t = type(v)
  if t == "nil" then return "null" end
  if t == "boolean" then return tostring(v) end
  if t == "number" then
    if math.type and math.type(v) == "integer" then return tostring(v) end
    return string.format("%.17g", v)
  end
  if t == "string" then
    return '"' .. v:gsub('[%c"\\]', function(c)
      if c == '"' then return '\\"' elseif c == "\\" then return "\\\\" elseif c == "\n" then return "\\n" end
      return string.format("\\u%04x", c:byte())
    end) .. '"'
  end
  if t == "table" then
    if #v > 0 or next(v) == nil then
      local parts = {}
      for i = 1, #v do parts[i] = enc(v[i]) end
      if next(v) == nil then return "[]" end
      return "[" .. table.concat(parts, ",") .. "]"
    end
    local keys = {}
    for k in pairs(v) do table.insert(keys, tostring(k)) end
    table.sort(keys)
    local parts = {}
    for _, k in ipairs(keys) do
      local val = v[k]
      if val == nil then val = v[tonumber(k)] end
      table.insert(parts, enc(k) .. ":" .. enc(val))
    end
    return "{" .. table.concat(parts, ",") .. "}"
  end
  return '"<' .. t .. '>"'
end
io.write(enc(facts), "\n")
