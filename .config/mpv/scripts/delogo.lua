-- delogo.lua: blur out a burned-in station bug on files that match a rule.
-- Rules live in ~~/script-opts/delogo-rules.conf, one per line:
--   <substring matched against media-title and path, case-insensitive> | x,y,w,h
-- A line that is just  !<substring>  excludes any file matching it (e.g. an already cleaned copy).
-- Coordinates are in source-video pixels. Blank lines and lines starting with # are ignored.
-- The filter is added as @delogo and removed again on files that match nothing,
-- so a long-lived player (the Jellyfin shim keeps one mpv across items) never leaks it.
local mp = require 'mp'
local msg = require 'mp.msg'

local LABEL = 'delogo'

local function load_rules()
    local path = mp.command_native({'expand-path', '~~/script-opts/delogo-rules.conf'})
    local f = io.open(path, 'r')
    if not f then return {} end
    local rules = {}
    for raw in f:lines() do
        local line = raw:gsub('^%s+', ''):gsub('%s+$', '')
        if line ~= '' and line:sub(1, 1) == '!' then
            rules[#rules + 1] = {pat = line:sub(2):gsub('^%s+', ''):lower(), exclude = true}
        elseif line ~= '' and line:sub(1, 1) ~= '#' then
            local pat, box = line:match('^(.-)%s*|%s*(.-)$')
            if pat and box then
                local x, y, w, h = box:match('^(%d+)%s*,%s*(%d+)%s*,%s*(%d+)%s*,%s*(%d+)$')
                if x then
                    rules[#rules + 1] = {pat = pat:lower(), x = x, y = y, w = w, h = h}
                else
                    msg.warn('bad box in rule: ' .. line)
                end
            end
        end
    end
    f:close()
    return rules
end

local function has_filter()
    for _, f in ipairs(mp.get_property_native('vf') or {}) do
        if f.label == LABEL then return true end
    end
    return false
end

local function apply()
    local title = (mp.get_property('media-title') or ''):lower()
    local path = (mp.get_property('path') or ''):lower()
    local hit
    for _, r in ipairs(load_rules()) do
        if title:find(r.pat, 1, true) or path:find(r.pat, 1, true) then
            if r.exclude then hit = nil break end
            if not hit then hit = r end
        end
    end
    if has_filter() then mp.commandv('vf', 'remove', '@' .. LABEL) end
    if hit then
        local spec = string.format('@%s:delogo=x=%s:y=%s:w=%s:h=%s', LABEL, hit.x, hit.y, hit.w, hit.h)
        mp.commandv('vf', 'add', spec)
        msg.info('delogo on: ' .. spec)
    end
end

mp.register_event('file-loaded', apply)
mp.register_script_message('delogo-reload', apply)
if mp.get_property('path') then apply() end
