--[[
    nexus_client.lua - lets an addon be managed by Nexus (protocol 1). Copy this file, unchanged, into
    any nui addon's folder. Nexus ships the master copy; every managed addon carries its own.

    What it does, all by itself once set up:
      * Every couple of seconds it asks the addon's own nui DLL who's on nui's shared draw bus. When
        "nexus" is there (Nexus is loaded and drawing), it registers the addon with Nexus. Until then it
        sends nothing, so an addon with no Nexus around never sends a command anywhere.
      * Registered, it tells Nexus where the addon's windows are (window pixels, including the frame's
        title, which sits a little above the frame) whenever they move, change size, show or hide, plus
        every 10 seconds. Nexus uses that to decide which window nui draws on top where two overlap.

    Using it (see any of Valdimar's nui addons for a real example):

        local nexus = require('nexus_client')
        nexus.setup{
            nui   = function() return nui end,              -- the addon's nui module (nil in text mode)
            rects = function() return {nexus.box(x, y, w, h, f)} end,   -- or {} / nil when nothing is drawn
            state = function() return {shown = true, locked = false} end,   -- optional
            verbs = {show = 'show', hide = 'hide', toggle = 'toggle', lock = 'lock', unlock = 'unlock'},
            on_active = function(on) end,                   -- optional: Nexus started / stopped ordering
        }
        -- every frame (prerender):        nexus.tick()
        -- first thing in 'addon command': if nexus.command(cmd, ...) then return end
        -- in 'unload':                    nexus.unload()
        -- anywhere:                       nexus.active()  -> true while Nexus decides the draw order

    verbs are the addon's OWN commands for those actions (what you'd type after //<command>), so Nexus's
    panel and //nx show|hide|lock|unlock can drive any addon without knowing it. Leave out what the addon
    doesn't have. A verb with spaces is fine ('lock on').

    The protocol (commands, the same as typing them):
      addon -> Nexus   nexus reg <cmd> <proto> <name> <version> <nui name> <folder> <verbs|->
                       nexus rect <cmd> <flags|-> [<x> <y> <w> <h>]...     (flags: shown,locked)
                       nexus bye <cmd>
      Nexus -> addon   <cmd> nexus ack | hello | bye
    verbs are "show=show,lock=lock+on" ('+' for a space). Unknown words are ignored by both sides, so
    later versions can add to it.
]]

local N = {}

local PROTO = 1
local CHECK_FRAMES = 90       -- look for Nexus on the bus every ~1.5 s
local SEND_FRAMES = 3         -- window changes go out at most every 3 frames
local HEARTBEAT = 10          -- seconds: rects again even when nothing changed
local REG_RETRY = 10          -- seconds: register again if Nexus hasn't answered

local cfg = nil
local cmd = nil
local present = false         -- Nexus is on nui's bus
local registered = false      -- Nexus answered our reg
local reg_at = -1e9
local frames = 0
local last_msg, last_at = nil, 0

local function word(s) return (tostring(s or '?'):gsub('%s', '_')) end

local function folder()
    local p = tostring(windower.addon_path or '')
    return p:match('([^/\\]+)[/\\]?$') or word(_addon and _addon.name)
end

local function nui_name()
    if cfg.nui_name then return cfg.nui_name end
    return (tostring(_addon and _addon.name or ''):lower():gsub('[^%w_]', ''))
end

-- Is Nexus on nui's shared draw bus? The addon's own nui DLL can tell ("...: gearlens r1, nexus r2").
local function nexus_on_bus()
    local nui = cfg.nui and cfg.nui()
    if not nui or type(nui.status) ~= 'function' then return false end
    local ok, st = pcall(nui.status)
    if not ok or type(st) ~= 'table' then return false end
    return tostring(st.describe or ''):find('[:,] nexus r%d') ~= nil
end

local function set_active(on)
    if cfg.on_active then pcall(cfg.on_active, on) end
end

local function send(s) windower.send_command('nexus ' .. s) end

local function verbs_text()
    local t = {}
    for k, v in pairs(cfg.verbs or {}) do
        if type(v) == 'string' and v ~= '' then t[#t + 1] = word(k) .. '=' .. (v:gsub('%s+', '+')) end
    end
    table.sort(t)
    return #t > 0 and table.concat(t, ',') or '-'
end

local function register()
    reg_at = os.time()
    send(('reg %s %d %s %s %s %s %s'):format(cmd, PROTO, word(_addon and _addon.name), word(_addon and _addon.version),
        nui_name(), word(folder()), verbs_text()))
end

local function rect_msg()
    local ok, rects = pcall(cfg.rects)
    if not ok or type(rects) ~= 'table' then rects = {} end
    local st = {}
    if cfg.state then
        local ok2, s = pcall(cfg.state)
        if ok2 and type(s) == 'table' then st = s end
    end
    local shown = st.shown
    if shown == nil then shown = #rects > 0 end
    local flags = {}
    if shown then flags[#flags + 1] = 'shown' end
    if st.locked then flags[#flags + 1] = 'locked' end
    local parts = {cmd, #flags > 0 and table.concat(flags, ',') or '-'}
    for _, r in ipairs(rects) do
        if type(r) == 'table' and tonumber(r[1]) and tonumber(r[2]) and (tonumber(r[3]) or 0) > 0 and (tonumber(r[4]) or 0) > 0 then
            for i = 1, 4 do parts[#parts + 1] = ('%d'):format(math.floor(r[i] + 0.5)) end
        end
    end
    return table.concat(parts, ' ')
end

--- A window's box for rects(): x, y, w, h in the addon's own units and f its window pixels per unit
-- (nui.screen's f). Room is added above for the frame's title and around for the frame's edge.
function N.box(x, y, w, h, f, no_title)
    f = tonumber(f) or 1
    local top = no_title and 4 or 16
    return {(x - 4) * f, (y - top) * f, (w + 8) * f, (h + top + 4) * f}
end

function N.setup(t)
    cfg = t or {}
    cfg.rects = cfg.rects or function() return {} end
    cmd = cfg.command or (_addon and _addon.commands and _addon.commands[1]) or nui_name()
    cmd = tostring(cmd):lower()
end

function N.tick()
    if not cfg then return end
    frames = frames + 1
    if frames % CHECK_FRAMES == 0 then
        local now_present = nexus_on_bus()
        if now_present ~= present then
            present = now_present
            if not present then
                local was = registered
                registered, last_msg, reg_at = false, nil, -1e9
                if was then set_active(false) end
            end
        end
    end
    if not present then return end
    local now = os.time()
    if not registered then
        if now - reg_at >= REG_RETRY then register() end
        return
    end
    if frames % SEND_FRAMES == 0 then
        local msg = rect_msg()
        if msg ~= last_msg or now - last_at >= HEARTBEAT then
            last_msg, last_at = msg, now
            send('rect ' .. msg)
        end
    end
end

--- //<cmd> nexus ...: Nexus talking to us. True when it was ours (the addon should return).
function N.command(c, sub)
    if not c or tostring(c):lower() ~= 'nexus' then return false end
    if not cfg then return true end
    sub = tostring(sub or ''):lower()
    if sub == 'ack' then
        local was = registered
        present, registered, last_msg = true, true, nil
        if not was then set_active(true) end
    elseif sub == 'hello' then              -- Nexus doesn't know us (it reloaded): register again
        local was = registered
        present, registered, reg_at, last_msg = true, false, -1e9, nil
        if was then set_active(false) end
    elseif sub == 'bye' then                -- Nexus is unloading
        local was = registered
        present, registered, reg_at, last_msg = false, false, -1e9, nil
        if was then set_active(false) end
    end
    return true
end

function N.unload()
    if cfg and registered then send('bye ' .. cmd) end
    registered = false
end

--- True while Nexus decides which window nui draws on top.
function N.active() return registered end

return N
