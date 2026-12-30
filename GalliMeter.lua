--[[
================================================================================
 GalliMeter - Sortie run tracker for Windower 4 (FFXI)
================================================================================
 Tracks each Sortie run: gallimaufry gained, coffers opened, major bosses and
 roaming NMs killed (with kill times; Aminon too), tracked drops and the party's jobs.
 Each run's gain is checked against the game's own gallimaufry total when you leave.
 Shows a live run window and keeps a run history with a report file for every run.

 The run window is drawn with nui (https://github.com/jintawk/nui), so it uses the
 game's own window frames, fonts, gauges and item icons. nui is compiled into
 libs/_gallimeter.dll (included; rebuild it from the source in plugin/ with
 plugin/build.bat or plugin/build.sh only after changing plugin/). Without that DLL, or
 if nui can't hook the game, the addon falls back to a plain text box with the same info.

 Files this addon keeps (all inside the addon's data folder):
   data/settings.xml           Window and text box position and options
   data/history.lua            Recent run history per character (HUD, averages, ETA)
   data/history.lua.bak        Backup copy of history.lua from before the last save
   data/runs/<character>/      One readable text report per finished run
                               (YYYY-MM-DD_HH-MM-SS_gain-<amount>.txt)
   data/inprogress_<char>.lua  The run in progress, kept across a reload, a logout or a
                               crash (removed once the run is saved)

 Quick start:
   //galli help                List all commands
   //galli runs                List your saved run reports
   //galli view [n]            Show saved run report n in chat (1 = newest)
   //galli ui                  How the window is drawn (nui or text box) and nui's status
   //galli kill <sector|boss>  Mark a boss dead by hand (//galli unkill to undo)
================================================================================
--]]

_addon.name = 'GalliMeter'
_addon.author = 'Valdimar @ Phoenix'
_addon.version = '2.2'
_addon.commands = {'galli', 'gallimeter'}

-- (2.0) Says in chat when a newer version is on GitHub (once per load; see update_check.lua).
-- This is GalliMeter's only web request: one download of GalliMeter.lua from GitHub at login.
require('update_check').start({
    name    = 'GalliMeter',
    version = _addon.version,
    url     = 'https://raw.githubusercontent.com/Valdimar/GalliMeter/main/GalliMeter.lua',
    page    = 'github.com/Valdimar/GalliMeter',
})

--------------------------------------------------------------------------------
-- LIBRARIES
-- Windower libraries.
--------------------------------------------------------------------------------
require('sets')
require('tables')
local chat = require('chat')
config = require('config')
texts = require('texts')
res = require('resources')
packets = require('packets')

--------------------------------------------------------------------------------
-- CONSTANTS
-- Zone ids treated as Sortie, and limits for //galli import.
--------------------------------------------------------------------------------
local sortie_zones = S{133, 189, 275}
local IMPORT_MAX_FILES = 60
local IMPORT_MAX_DAYS = 60

--------------------------------------------------------------------------------
-- DEFAULT SETTINGS
-- Saved to data/settings.xml on first load; edit that file (or use the commands)
-- to change them. Values already in settings.xml win over these defaults.
--------------------------------------------------------------------------------
local defaults = {
    auto_show = true,
    max_history = 50,
    position_save_delay = 2.0,
    total_validate_interval = 5.0,
    -- Days of recent run history used to estimate the timeline ETA (more realistic than all-time average).
    timeline_window_days = 14,
    -- Prime Weapon Gallimaufry thresholds from BG Wiki (stage and cumulative).
    milestones = {10000, 20000, 1000000, 2500000, 5000000},
    -- The nui run window (game-style window; needs libs/_gallimeter.dll).
    window = {
        -- 'nui' draws the game-style window; 'text' always uses the plain text box below.
        mode = 'nui',
        -- Top-left corner, in window units (drag the window to change it).
        pos = {x = 150, y = 150},
        -- Width in window units.
        width = 400,
        -- 'ui' = same size as the game's own windows, 'one' = 1:1 screen pixels, or a number.
        scale = 'ui',
        -- Collapsed to just the gain line (click the - / + in the corner, or //galli min).
        minimized = false,
        -- Window can't be dragged (//galli lock, //galli unlock; Nexus's Lock button).
        locked = false,
        -- Hide the window during cutscenes / NPC events.
        hide_in_cutscene = true,
    },
    -- The plain text box, used when the nui window isn't available (or with //galli ui text).
    hud = {
        pos = {x = 150, y = 150},
        bg = {alpha = 140, red = 0, green = 0, blue = 0, visible = true},
        text = {
            font = 'Consolas',
            size = 12,
            alpha = 255,
            red = 255,
            green = 255,
            blue = 255,
            stroke = {width = 2, alpha = 180, red = 20, green = 20, blue = 20},
        },
        flags = {
            draggable = false,
            right = false,
            bottom = false,
            bold = false,
            italic = false,
        },
        visible = true,
    },
}

--------------------------------------------------------------------------------
-- GAME DATA
-- Tracked drops, sector -> major boss, sector -> roaming NM, and the fixed
-- gallimaufry reward each roaming NM gives (used as a backup kill detector).
--------------------------------------------------------------------------------
local tracked_drop_aliases = {
    ["old case"] = 'old_case',
    ["old case +1"] = 'old_case_plus1',
    ["ra'kaznar sapphire"] = 'rakaznar_sapphire',
    ["ra'kaznar starstone"] = 'rakaznar_starstone',
    ["chunk of eikondrite"] = 'eikondrite',
    ["eikondrite"] = 'eikondrite',
    ["chunk of octahedrite"] = 'octahedrite',
    ["octahedrite"] = 'octahedrite',
    ["chunk of hexahedrite"] = 'hexahedrite',
    ["hexahedrite"] = 'hexahedrite',
    ["chunk of mesosiderite"] = 'mesosiderite',
    ["mesosiderite"] = 'mesosiderite',
}

local tracked_drop_order = {
    'rakaznar_sapphire',
    'old_case',
    'old_case_plus1',
    'rakaznar_starstone',
    'eikondrite',
    'octahedrite',
    'hexahedrite',
    'mesosiderite',
}

local sector_order = {'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H'}
-- (2.2) The eight sector bosses, then Aminon (key 'AM'), whose battlefield is reached from Sector E.
-- Kills, fight times and splits use this; the board's eight cells still use sector_order.
local boss_key_order = {'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'AM'}
local major_boss_by_sector = {
    A = 'Ghatjot',
    B = 'Leshonn',
    C = 'Skomora',
    D = 'Degei',
    E = 'Dhartok',
    F = 'Gartell',
    G = 'Triboulex',
    H = 'Aita',
    AM = 'Aminon',
}

local major_boss_sector_by_name = {
    ghatjot = 'A',
    leshonn = 'B',
    skomora = 'C',
    degei = 'D',
    dhartok = 'E',
    gartell = 'F',
    triboulex = 'G',
    aita = 'H',
    aminon = 'AM',
}

-- Roaming minor NMs (one per sector); BG Wiki "Minor NM Gallimaufry" table.
local roaming_nm_by_sector = {
    A = 'Abject Obdella',
    B = 'Biune Porxie',
    C = 'Cachaemic Bhoot',
    D = 'Demisang Deleterious',
    E = 'Esurient Botulus',
    F = 'Fetid Ixion',
    G = 'Gyvewrapped Naraka',
    H = 'Haughty Tulittia',
}

local roaming_nm_sector_by_name = {
    ['abject obdella'] = 'A',
    ['biune porxie'] = 'B',
    ['cachaemic bhoot'] = 'C',
    ['demisang deleterious'] = 'D',
    ['esurient botulus'] = 'E',
    ['fetid ixion'] = 'F',
    ['gyvewrapped naraka'] = 'G',
    ['haughty tulittia'] = 'H',
}

-- Base (non-rematerialized) gallimaufry reward per roaming NM; used as a fallback detector when
-- the "defeats" chat line is missed (e.g. player was elsewhere in the sector at the time of the kill).
local roaming_nm_sector_by_gallimaufry = {
    [195] = 'A',
    [255] = 'B',
    [315] = 'C',
    [375] = 'D',
    [435] = 'E',
    [450] = 'F',
    [465] = 'G',
    [480] = 'H',
}

-- (1.5) Gallimaufry each major boss gives (BG Wiki): 2,000 for A-D, 10,000 for E-H. Used when a
-- kill is marked by hand, so its reward is added to the run if chat didn't already count it.
local boss_gallimaufry_by_sector = {
    A = 2000, B = 2000, C = 2000, D = 2000,
    E = 10000, F = 10000, G = 10000, H = 10000,
}

--------------------------------------------------------------------------------
-- RUN STATE HELPERS
-- Constructors for empty per-run tables, copy helpers used when saving a run to
-- history, and has_any_* checks used to skip saving runs with nothing in them.
--------------------------------------------------------------------------------
local function new_drop_counts()
    return {
        rakaznar_sapphire = 0,
        old_case = 0,
        old_case_plus1 = 0,
        rakaznar_starstone = 0,
        eikondrite = 0,
        octahedrite = 0,
        hexahedrite = 0,
        mesosiderite = 0,
    }
end

local function new_boss_kills_state()
    return {
        A = false,
        B = false,
        C = false,
        D = false,
        E = false,
        F = false,
        G = false,
        H = false,
        AM = false,
    }
end

-- (1.5) Which boss rewards the run has counted: pending = boss-sized gains not yet matched to a
-- kill, counted = sectors whose reward came in from chat, added = sectors whose reward was added
-- by //galli kill.
local function new_rewards_state()
    return {pending = {}, counted = {}, added = {}}
end

local function copy_rewards(src)
    local out = new_rewards_state()
    if type(src) ~= 'table' then
        return out
    end
    for _, p in ipairs(type(src.pending) == 'table' and src.pending or {}) do
        if type(p) == 'table' and tonumber(p.amount) then
            out.pending[#out.pending + 1] = {amount = tonumber(p.amount), time = tonumber(p.time) or 0}
        end
    end
    for _, key in ipairs({'counted', 'added'}) do
        for sector, v in pairs(type(src[key]) == 'table' and src[key] or {}) do
            out[key][sector] = v and true or nil
        end
    end
    return out
end

local function copy_boss_kills(src)
    local out = new_boss_kills_state()
    if type(src) ~= 'table' then
        return out
    end

    for _, sector in ipairs(boss_key_order) do
        out[sector] = src[sector] and true or false
    end

    return out
end

local function has_any_boss_kills(boss_kills)
    if type(boss_kills) ~= 'table' then
        return false
    end

    for _, sector in ipairs(boss_key_order) do
        if boss_kills[sector] then
            return true
        end
    end

    return false
end

local function new_roaming_nm_kills_state()
    return {}
end

local function copy_roaming_nm_kills(src)
    local out = {}
    if type(src) ~= 'table' then
        return out
    end

    for sector, entry in pairs(src) do
        if type(entry) == 'table' then
            out[sector] = {
                name = entry.name,
                count = tonumber(entry.count) or 0,
            }
        end
    end

    return out
end

local function has_any_roaming_nm_kills(kills)
    return type(kills) == 'table' and next(kills) ~= nil
end

local function copy_timeline(src)
    local out = {}
    if type(src) ~= 'table' then
        return out
    end

    for i, entry in ipairs(src) do
        if type(entry) == 'table' then
            out[i] = {
                kind = entry.kind,
                sector = entry.sector,
                name = entry.name,
                elapsed = tonumber(entry.elapsed) or 0,
                -- (1.3) marked with //galli kill rather than seen in chat
                manual = entry.manual and true or nil,
            }
        end
    end

    return out
end

local function has_any_timeline(timeline)
    return type(timeline) == 'table' and #timeline > 0
end

local function new_party_state()
    return {}
end

local function copy_party_state(src)
    local out = {}
    if type(src) ~= 'table' then
        return out
    end

    for name, job in pairs(src) do
        out[name] = job
    end

    return out
end

local function has_any_party(party)
    return type(party) == 'table' and next(party) ~= nil
end

local function new_boss_encounters_state()
    return {}
end

local function copy_boss_encounters(src)
    local out = {}
    if type(src) ~= 'table' then
        return out
    end

    for sector, enc in pairs(src) do
        if type(enc) == 'table' then
            -- Only the fight's times are kept (0.8 dropped the damage meter; damage tables in
            -- older history are simply not copied forward).
            out[sector] = {
                boss_name = enc.boss_name,
                start_time = enc.start_time,
                end_time = enc.end_time,
            }
        end
    end

    return out
end

local function has_any_boss_encounters(encounters)
    return type(encounters) == 'table' and next(encounters) ~= nil
end

local function copy_drop_counts(src)
    local out = new_drop_counts()
    if type(src) ~= 'table' then
        return out
    end

    for _, key in ipairs(tracked_drop_order) do
        out[key] = tonumber(src[key]) or 0
    end

    return out
end

local function has_any_drops(drops)
    if type(drops) ~= 'table' then
        return false
    end

    for _, key in ipairs(tracked_drop_order) do
        if (tonumber(drops[key]) or 0) > 0 then
            return true
        end
    end

    return false
end

local function has_any_coffer_activity(coffers)
    if type(coffers) ~= 'table' then
        return false
    end

    if type(coffers.sectors) == 'table' then
        for _, v in pairs(coffers.sectors) do
            if type(v) == 'table' and ((tonumber(v.opened) or 0) > 0 or (tonumber(v.total) or 0) > 0) then
                return true
            end
        end
    end

    local mystery = coffers.mystery
    if type(mystery) == 'table' then
        local top = mystery.top
        local basement = mystery.basement
        if type(top) == 'table' and ((tonumber(top.opened) or 0) > 0 or (tonumber(top.total) or 0) > 0) then
            return true
        end
        if type(basement) == 'table' and ((tonumber(basement.opened) or 0) > 0 or (tonumber(basement.total) or 0) > 0) then
            return true
        end
    end

    return false
end

local function new_coffers_state()
    return {
        sectors = {},
        mystery = {
            top = {opened = 0, total = 0},
            basement = {opened = 0, total = 0},
        },
    }
end

--------------------------------------------------------------------------------
-- SETTINGS, DATA FOLDERS AND HISTORY STORAGE
-- Loads settings, makes sure data/ and data/runs/ exist, and keeps per-character
-- run history in data/history.lua (with a .bak copy from before each save).
--------------------------------------------------------------------------------
local settings = config.load(defaults)

-- Folder layout: data/ holds settings + history; data/runs/<character>/ holds one report per run.
local data_dir = windower.addon_path .. 'data/'
local runs_dir = data_dir .. 'runs/'

-- Creates a folder if it doesn't exist yet (Windower's io.open can't create folders itself).
local function ensure_dir(path)
    local bare = tostring(path):gsub('[/\\]+$', '')
    if windower.dir_exists and windower.dir_exists(bare) then
        return true
    end
    if windower.create_dir then
        windower.create_dir(bare)
    end
    return windower.dir_exists == nil or windower.dir_exists(bare)
end

ensure_dir(data_dir)
ensure_dir(runs_dir)

local history_file = data_dir .. 'history.lua'
local history_backup_file = data_dir .. 'history.lua.bak'
local history = {runs = {}, by_char = {}}

local save_history

local function has_runs(t)
    if type(t) ~= 'table' then
        return false
    end

    if type(t.runs) == 'table' and next(t.runs) ~= nil then
        return true
    end

    if type(t.by_char) == 'table' then
        for _, runs in pairs(t.by_char) do
            if type(runs) == 'table' and next(runs) ~= nil then
                return true
            end
        end
    end

    return false
end

local function clone_runs_table(t)
    local out = {runs = {}, by_char = {}}
    if type(t) ~= 'table' then
        return out
    end

    if type(t.runs) == 'table' then
        for i, run in ipairs(t.runs) do
            out.runs[i] = run
        end
    end

    if type(t.by_char) == 'table' then
        for char_key, runs in pairs(t.by_char) do
            if type(runs) == 'table' then
                out.by_char[char_key] = {}
                for i, run in ipairs(runs) do
                    out.by_char[char_key][i] = run
                end
            end
        end
    end

    return out
end

local function normalize_char_key(name)
    if type(name) ~= 'string' then
        return nil
    end
    local cleaned = name:lower():gsub('^%s+', ''):gsub('%s+$', '')
    if cleaned == '' then
        return nil
    end
    return cleaned
end

local function ensure_history_shape()
    history.runs = type(history.runs) == 'table' and history.runs or {}
    history.by_char = type(history.by_char) == 'table' and history.by_char or {}
end

local function get_active_runs()
    ensure_history_shape()
    local player = windower.ffxi.get_player()
    local key = normalize_char_key(player and player.name or nil)
    if key then
        history.by_char[key] = type(history.by_char[key]) == 'table' and history.by_char[key] or {}
        return history.by_char[key], key
    end
    return history.runs, nil
end

-- Returns the run list for a specific character key, falling back to the active character.
-- Used when saving a run so it lands on the character it started on, even if get_player()
-- is no longer available (e.g. during logout).
local function get_runs_for_char(char_key)
    ensure_history_shape()
    if char_key then
        history.by_char[char_key] = type(history.by_char[char_key]) == 'table' and history.by_char[char_key] or {}
        return history.by_char[char_key], char_key
    end
    return get_active_runs()
end

local function cap_runs(runs)
    local max_history = tonumber(settings.max_history) or 50
    while #runs > max_history do
        table.remove(runs)
    end
end

local function migrate_flat_runs_to_active_char()
    ensure_history_shape()
    if #history.runs == 0 then
        return
    end

    local active_runs, char_key = get_active_runs()
    if not char_key then
        return
    end

    if #active_runs == 0 then
        for i, run in ipairs(history.runs) do
            active_runs[i] = run
        end
    else
        for _, run in ipairs(history.runs) do
            active_runs[#active_runs + 1] = run
        end
    end

    cap_runs(active_runs)
    history.runs = {}
    save_history()
    windower.add_to_chat(207, 'Migrated flat history into character-specific history.')
end

--------------------------------------------------------------------------------
-- HISTORY FILE LOAD / SAVE
-- Reads history.lua (falling back to the .bak or a legacy XML file) and writes it
-- back with a small Lua serializer.
--------------------------------------------------------------------------------
local function load_history_from_lua_file(path)
    local ok, data = pcall(dofile, path)
    if ok and type(data) == 'table' and type(data.runs) == 'table' then
        return clone_runs_table(data), 'dofile'
    end

    -- Fallback for UTF-8 BOM or odd encoding issues in Lua files.
    local f = io.open(path, 'rb')
    if not f then
        return nil
    end

    local text = f:read('*a')
    f:close()

    if not text or text == '' then
        return nil
    end

    if text:sub(1, 3) == string.char(0xEF, 0xBB, 0xBF) then
        text = text:sub(4)
    end

    local chunk, err = loadstring(text)
    if not chunk then
        return nil, err
    end

    local ok2, data2 = pcall(chunk)
    if ok2 and type(data2) == 'table' and type(data2.runs) == 'table' then
        return clone_runs_table(data2), 'loadstring'
    end

    return nil
end

local function file_exists(path)
    local f = io.open(path, 'rb')
    if not f then
        return false
    end
    f:close()
    return true
end

local function quote_lua_string(s)
    return string.format('%q', tostring(s))
end

local function is_array(t)
    if type(t) ~= 'table' then
        return false, 0
    end

    local count = 0
    local max_index = 0
    for k in pairs(t) do
        if type(k) ~= 'number' or k < 1 or k % 1 ~= 0 then
            return false, 0
        end
        if k > max_index then
            max_index = k
        end
        count = count + 1
    end

    if max_index ~= count then
        return false, 0
    end

    return true, max_index
end

local function serialize_lua(value, indent)
    indent = indent or 0
    local pad = string.rep('    ', indent)

    if type(value) == 'number' or type(value) == 'boolean' then
        return tostring(value)
    end

    if type(value) == 'string' then
        return quote_lua_string(value)
    end

    if type(value) ~= 'table' then
        return 'nil'
    end

    local arr, max_index = is_array(value)
    local lines = {'{'}

    if arr then
        for i = 1, max_index do
            lines[#lines + 1] = pad .. '    ' .. serialize_lua(value[i], indent + 1) .. ','
        end
    else
        local keys = {}
        for k in pairs(value) do
            keys[#keys + 1] = k
        end
        table.sort(keys, function(a, b)
            return tostring(a) < tostring(b)
        end)

        for _, k in ipairs(keys) do
            local key_repr
            if type(k) == 'string' and k:match('^[_%a][_%w]*$') then
                key_repr = k
            else
                key_repr = '[' .. serialize_lua(k, indent + 1) .. ']'
            end
            lines[#lines + 1] = pad .. '    ' .. key_repr .. ' = ' .. serialize_lua(value[k], indent + 1) .. ','
        end
    end

    lines[#lines + 1] = pad .. '}'
    return table.concat(lines, '\n')
end

local function load_history()
    local history_exists = file_exists(history_file)
    local backup_exists = file_exists(history_backup_file)

    local data = load_history_from_lua_file(history_file)
    if data then
        history = data
        ensure_history_shape()
        return
    end

    -- Try backup file before attempting legacy migration.
    local backup = load_history_from_lua_file(history_backup_file)
    if backup and has_runs(backup) then
        history = backup
        ensure_history_shape()
        windower.add_to_chat(207, 'Recovered run history from backup file.')
        save_history()
        return
    end

    -- Legacy migration path for config XML-style file contents.
    local legacy = config.load('data/history.lua', {runs = {}})
    if type(legacy) == 'table' and type(legacy.runs) == 'table' and next(legacy.runs) ~= nil then
        history = {runs = legacy.runs, by_char = {}}
        ensure_history_shape()
        save_history()
        return
    end

    -- Do not overwrite history file when loading fails or has no runs.
    history = {runs = {}, by_char = {}}

    -- Missing files are a valid "fresh start" case (e.g. user deleted data files).
    if not history_exists and not backup_exists then
        return
    end

    windower.add_to_chat(123, 'History file could not be parsed; starting with empty in-memory history and leaving files unchanged.')
end

save_history = function()
    -- Keep a backup copy before writing new history.
    local src = io.open(history_file, 'rb')
    if src then
        local old = src:read('*a')
        src:close()
        local bak = io.open(history_backup_file, 'wb')
        if bak then
            bak:write(old or '')
            bak:close()
        end
    end

    local f, err = io.open(history_file, 'w')
    if not f then
        windower.add_to_chat(123, 'Failed to save history: ' .. tostring(err))
        return
    end

    f:write('return ')
    f:write(serialize_lua(history, 0))
    f:write('\n')
    f:close()
end

load_history()

--------------------------------------------------------------------------------
-- HUD OBJECT AND LIVE STATE
-- The on-screen HUD and everything tracked for the run in progress.
--------------------------------------------------------------------------------
-- The plain text box (Windower texts). Used when the nui window isn't available.
local text_hud = texts.new('', settings.hud)

-- The nui window's state and functions; filled in by the NUI RUN WINDOW section further down.
local ui = {}

-- (0.7) //galli test: a made-up run shown in the window; filled in by the TEST MODE section.
local test = {active = false}

-- (1.2) A run in progress kept across a reload or crash; filled in by the RUN CARRY-OVER section.
local carry = {}

-- (1.5) //galli recalc: the run's gain checked against the game's own total; filled in by the
-- RECALCULATE section.
local recalc = {}

-- True while the nui window is (or is about to be) the display: the DLL loaded and nui hasn't
-- failed. While nui is still waiting to hook the game, the text box stays hidden too.
function ui.wants_nui()
    return ui.lib ~= nil and not ui.failed
end

-- `hud` is what the rest of the addon talks to. It keeps the text box's API (show, hide, text,
-- pos, draggable, register_event) and sends each call to the nui window or the text box.
local hud = {visible = false}

function hud:show()
    self.visible = true
    if ui.wants_nui() then
        text_hud:hide()
        if ui.refresh then ui.refresh() end
    else
        text_hud:show()
    end
end

function hud:hide()
    self.visible = false
    text_hud:hide()
    if ui.refresh then ui.refresh() end
end

function hud:text(s)
    text_hud:text(s)
    if ui.running and ui.refresh then ui.refresh() end
end

function hud:pos(...) return text_hud:pos(...) end
function hud:draggable(...) return text_hud:draggable(...) end
function hud:register_event(...) return text_hud:register_event(...) end

local state = {
    in_sortie = false,
    player_name = nil,
    hud_preview = false,
    inventory_full = false,
    inventory_full_test = false,
    inventory_check = {
        last_check_time = 0,
    },
    hud_drag = {
        dirty = false,
        last_move_time = 0,
    },
    total_validation = {
        last_check_time = 0,
        last_total = nil,
    },
    pending_import = nil,
    current = {
        -- Character the run belongs to, captured at run start so it's saved to the right
        -- history/report folder even if the player is gone by the time the run ends (logout).
        char_key = nil,
        char_name = nil,
        start_time = nil,
        zone_id = nil,
        start_total = nil,
        end_total = nil,
        gain = 0,
        drops = new_drop_counts(),
        coffers = new_coffers_state(),
        boss_kills = new_boss_kills_state(),
        party = new_party_state(),
        boss_encounters = new_boss_encounters_state(),
        roaming_nm_kills = new_roaming_nm_kills_state(),
        timeline = {},
        rewards = new_rewards_state(),
    },
}

local update_hud
local compute_seven_day_average_gain
local import_history_from_logs
local write_run_archive

--------------------------------------------------------------------------------
-- FORMATTING HELPERS
-- Number/duration formatting shared by chat, HUD and report files.
--------------------------------------------------------------------------------
local function escape_lua_pattern(s)
    if type(s) ~= 'string' then
        return ''
    end
    return (s:gsub('([%(%)%.%%%+%-%*%?%[%]%^%$])', '%%%1'))
end

local function comma_value(amount)
    local formatted = tostring(math.floor(tonumber(amount) or 0))
    while true do
        local k
        formatted, k = string.gsub(formatted, '^(%-?%d+)(%d%d%d)', '%1,%2')
        if k == 0 then break end
    end
    return formatted
end

local function format_duration(seconds)
    seconds = math.max(math.floor(tonumber(seconds) or 0), 0)
    return ('%dm %02ds'):format(math.floor(seconds / 60), seconds % 60)
end

--------------------------------------------------------------------------------
-- CHAT PARSING
-- Turns incoming chat lines into events: gallimaufry gains, coffer status reports,
-- major boss / roaming NM kills and tracked item drops.
--------------------------------------------------------------------------------
local function parse_num(s)
    if not s then return nil end
    return tonumber((s:gsub(',', '')))
end

local function get_zone_name(zone_id)
    if not zone_id then return 'Unknown' end
    local z = res and res.zones and res.zones[zone_id]
    if z and z.en then
        return z.en
    end
    return tostring(zone_id)
end

local function get_live_gallimaufry_total()
    local items = windower.ffxi.get_items and windower.ffxi.get_items() or nil
    return items and tonumber(items.gallimaufry) or nil
end

local function normalize_chat_line(msg)
    if type(msg) ~= 'string' then
        return nil
    end

    local cleaned = msg

    -- Strip Windower chat color/control sequences.
    cleaned = cleaned:gsub('[' .. string.char(0x1E, 0x1F, 0x7F) .. '].', '')

    -- Strip remaining C0/DEL control chars that can appear in logs.
    cleaned = cleaned:gsub('[%z\1-\31\127]', '')

    -- Strip auto-translate tags.
    cleaned = cleaned:gsub(string.char(0xEF) .. '[' .. string.char(0x27, 0x28) .. ']', '')

    -- Handle timestamped chat plugins (e.g. [20:52:56] prefix).
    cleaned = cleaned:gsub('^%s*%[%d%d:%d%d:%d%d%]%s*', '')
    cleaned = cleaned:gsub('^%s+', ''):gsub('%s+$', '')
    return cleaned
end

local function parse_gallimaufry_line_for_name(msg, player_name)
    local cleaned = normalize_chat_line(msg)
    if not cleaned or type(player_name) ~= 'string' or player_name == '' then
        return nil, nil
    end

    local player_pattern = escape_lua_pattern(player_name)

    -- Full system message format.
    local gain, total = cleaned:match(player_pattern .. ' received ([%d,]+) galli%w* for a total of ([%d,]+)%.?')
    if gain then
        return parse_num(gain), parse_num(total)
    end

    -- Battlemod/filtered short format (no running total included).
    gain = cleaned:match(player_pattern .. ' received ([%d,]+) galli%w*%.?')
    if gain then
        return parse_num(gain), nil
    end

    return nil, nil
end

local function parse_gallimaufry_line(msg)
    return parse_gallimaufry_line_for_name(msg, state.player_name)
end

local function parse_gallimaufry_line_for_player(msg, player_name)
    return parse_gallimaufry_line_for_name(msg, player_name)
end

local function parse_coffer_status_line(msg)
    if type(msg) ~= 'string' then
        return nil
    end

    local sector, opened, total, m_opened, m_total = msg:match('#([A-H]) treasure coffer status report:%s*(%d+)/(%d+)%s+#%?:%s*(%d+)/(%d+)')
    if not sector then
        return nil
    end

    return {
        sector = sector,
        opened = tonumber(opened) or 0,
        total = tonumber(total) or 0,
        mystery_opened = tonumber(m_opened) or 0,
        mystery_total = tonumber(m_total) or 1,
    }
end

local function apply_status_to_coffers(coffers, status)
    if type(coffers) ~= 'table' or type(status) ~= 'table' then
        return
    end

    coffers.sectors = type(coffers.sectors) == 'table' and coffers.sectors or {}
    coffers.sectors[status.sector] = {
        opened = status.opened,
        total = status.total,
    }

    coffers.mystery = type(coffers.mystery) == 'table' and coffers.mystery or {
        top = {opened = 0, total = 0},
        basement = {opened = 0, total = 0},
    }

    local floor_key = (status.sector == 'A' or status.sector == 'B' or status.sector == 'C' or status.sector == 'D') and 'top' or 'basement'
    coffers.mystery[floor_key] = coffers.mystery[floor_key] or {opened = 0, total = 0}
    coffers.mystery[floor_key].opened = status.mystery_opened
    coffers.mystery[floor_key].total = status.mystery_total
end

local function merge_coffers_in_place(existing, incoming)
    if type(existing) ~= 'table' or type(incoming) ~= 'table' then
        return false
    end

    local changed = false
    existing.sectors = type(existing.sectors) == 'table' and existing.sectors or {}
    incoming.sectors = type(incoming.sectors) == 'table' and incoming.sectors or {}

    for sector, src in pairs(incoming.sectors) do
        if type(src) == 'table' then
            local dst = existing.sectors[sector]
            if type(dst) ~= 'table' then
                existing.sectors[sector] = {
                    opened = tonumber(src.opened) or 0,
                    total = tonumber(src.total) or 0,
                }
                changed = true
            else
                local old_opened = tonumber(dst.opened) or 0
                local old_total = tonumber(dst.total) or 0
                local new_opened = math.max(old_opened, tonumber(src.opened) or 0)
                local new_total = math.max(old_total, tonumber(src.total) or 0)
                if new_opened ~= old_opened then
                    dst.opened = new_opened
                    changed = true
                end
                if new_total ~= old_total then
                    dst.total = new_total
                    changed = true
                end
            end
        end
    end

    existing.mystery = type(existing.mystery) == 'table' and existing.mystery or {
        top = {opened = 0, total = 0},
        basement = {opened = 0, total = 0},
    }
    incoming.mystery = type(incoming.mystery) == 'table' and incoming.mystery or {}

    for _, floor in ipairs({'top', 'basement'}) do
        local src = incoming.mystery[floor]
        if type(src) == 'table' then
            local dst = existing.mystery[floor]
            if type(dst) ~= 'table' then
                existing.mystery[floor] = {
                    opened = tonumber(src.opened) or 0,
                    total = tonumber(src.total) or 0,
                }
                changed = true
            else
                local old_opened = tonumber(dst.opened) or 0
                local old_total = tonumber(dst.total) or 0
                local new_opened = math.max(old_opened, tonumber(src.opened) or 0)
                local new_total = math.max(old_total, tonumber(src.total) or 0)
                if new_opened ~= old_opened then
                    dst.opened = new_opened
                    changed = true
                end
                if new_total ~= old_total then
                    dst.total = new_total
                    changed = true
                end
            end
        end
    end

    return changed
end

local function normalize_item_name(name)
    if type(name) ~= 'string' then
        return nil
    end

    local lowered = name:lower():gsub('^%s+', ''):gsub('%s+$', '')
    lowered = lowered:gsub('[!%.]+$', '')
    lowered = lowered:gsub(' +', ' ')
    return lowered ~= '' and lowered or nil
end

local function normalize_boss_name(name)
    if type(name) ~= 'string' then
        return nil
    end

    local cleaned = name:lower():gsub('^%s+', ''):gsub('%s+$', '')
    cleaned = cleaned:gsub('^the%s+', '')
    cleaned = cleaned:gsub('[!%.]+$', '')
    cleaned = cleaned:gsub(' +', ' ')
    return cleaned ~= '' and cleaned or nil
end

local function parse_major_boss_kill_line(msg)
    local cleaned = normalize_chat_line(msg)
    if not cleaned then
        return nil
    end

    local defeated = cleaned:match('^.- defeats (.+)[%.!]?$')
    if defeated then
        local sector = major_boss_sector_by_name[normalize_boss_name(defeated) or '']
        if sector then
            return sector
        end
    end

    local fallen = cleaned:match('^(.+) falls to the ground[%.!]?$')
    if fallen then
        local sector = major_boss_sector_by_name[normalize_boss_name(fallen) or '']
        if sector then
            return sector
        end
    end

    return nil
end

local function parse_roaming_nm_kill_line(msg)
    local cleaned = normalize_chat_line(msg)
    if not cleaned then
        return nil
    end

    local defeated = cleaned:match('^.- defeats (.+)[%.!]?$')
    if defeated then
        local sector = roaming_nm_sector_by_name[normalize_boss_name(defeated) or '']
        if sector then
            return sector
        end
    end

    local fallen = cleaned:match('^(.+) falls to the ground[%.!]?$')
    if fallen then
        local sector = roaming_nm_sector_by_name[normalize_boss_name(fallen) or '']
        if sector then
            return sector
        end
    end

    return nil
end

local function parse_drop_line(msg)
    local cleaned = normalize_chat_line(msg)
    if not cleaned then
        return nil
    end

    local item = cleaned:match('^Obtained: (.+)%.$')
    if not item then
        item = cleaned:match('^Obtained temporary item: (.+)%.$')
    end
    if not item then
        item = cleaned:match('^You obtain the temporary item: (.+)!$')
    end
    if not item then
        item = cleaned:match('^You obtained an? (.+)%.$')
    end
    if not item then
        item = cleaned:match('awarded an? (.+)!$')
    end
    if not item then
        return nil
    end

    local normalized = normalize_item_name(item)
    return normalized and tracked_drop_aliases[normalized] or nil
end

--------------------------------------------------------------------------------
-- APPLYING EVENTS TO THE CURRENT RUN
-- Records drops, boss kills (from chat, or //galli kill), roaming NM
-- kills and the kill timeline, plus the one-line summaries used everywhere.
--------------------------------------------------------------------------------
local function drop_summary_string(drops)
    if type(drops) ~= 'table' then
        return nil
    end

    local labels = {
        rakaznar_sapphire = 'Sap',
        old_case = 'Case',
        old_case_plus1 = 'Case+1',
        rakaznar_starstone = 'Star',
        eikondrite = 'Eik',
        octahedrite = 'Oct',
        hexahedrite = 'Hex',
        mesosiderite = 'Meso',
    }

    local parts = {}
    for _, key in ipairs(tracked_drop_order) do
        local n = tonumber(drops[key]) or 0
        if n > 0 then
            parts[#parts + 1] = labels[key] .. ':' .. tostring(n)
        end
    end

    if #parts == 0 then
        return nil
    end

    return table.concat(parts, ' ')
end

local function apply_drop(drop_key)
    if not drop_key then
        return
    end

    state.current.drops = state.current.drops or new_drop_counts()
    if state.current.drops[drop_key] == nil then
        return
    end

    state.current.drops[drop_key] = (tonumber(state.current.drops[drop_key]) or 0) + 1
    update_hud()
    if settings.auto_show then
        hud:show()
    end
end

local function boss_kills_summary_string(boss_kills, include_names)
    if type(boss_kills) ~= 'table' then
        return nil
    end

    local parts = {}
    for _, sector in ipairs(boss_key_order) do
        if boss_kills[sector] then
            if sector == 'AM' then
                parts[#parts + 1] = 'Aminon'
            elseif include_names then
                parts[#parts + 1] = sector .. ':' .. (major_boss_by_sector[sector] or '?')
            else
                parts[#parts + 1] = sector
            end
        end
    end

    if #parts == 0 then
        return nil
    end

    return table.concat(parts, include_names and ' ' or ',')
end

local function roaming_nm_kills_summary_string(kills, include_names)
    if not has_any_roaming_nm_kills(kills) then
        return nil
    end

    include_names = include_names ~= false

    local parts = {}
    for _, sector in ipairs(sector_order) do
        local entry = kills[sector]
        if type(entry) == 'table' and (tonumber(entry.count) or 0) > 0 then
            if include_names then
                parts[#parts + 1] = ('%s:%s x%d'):format(sector, entry.name or roaming_nm_by_sector[sector] or '?', entry.count)
            else
                parts[#parts + 1] = ('%s x%d'):format(sector, entry.count)
            end
        end
    end

    if #parts == 0 then
        return nil
    end

    return table.concat(parts, ' ')
end

-- Chronological "speedrun splits" style list of boss/roaming NM kills, elapsed time from run start.
local function timeline_report_lines(timeline)
    local lines = {}
    if not has_any_timeline(timeline) then
        return lines
    end

    for _, entry in ipairs(timeline) do
        local label = entry.kind == 'boss' and 'Boss' or 'Roaming NM'
        local who = entry.sector == 'AM' and (entry.name or 'Aminon')
            or ((entry.sector or '?') .. ': ' .. (entry.name or '?'))
        lines[#lines + 1] = ('%s - [%s] %s%s'):format(format_duration(entry.elapsed), label, who,
            entry.manual and ' (marked by hand)' or '')
    end

    return lines
end

-- Records a chronological "speedrun splits" style timeline of major boss / roaming NM kills.
local function append_timeline_event(kind, sector, name, manual)
    state.current.timeline = state.current.timeline or {}
    local elapsed = state.current.start_time and math.max(os.time() - state.current.start_time, 0) or 0
    state.current.timeline[#state.current.timeline + 1] = {
        kind = kind,
        sector = sector,
        name = name,
        elapsed = elapsed,
        manual = manual and true or nil,
    }
end

-- (1.5) A boss's reward and its kill line are separate chat lines, a few seconds apart in either
-- order. A gain of exactly a boss's reward is matched to a boss of that size killed in the last
-- 2 minutes; otherwise it's kept as pending until a kill claims it.
local REWARD_MATCH_SECONDS = 120

local function run_rewards()
    state.current.rewards = state.current.rewards or new_rewards_state()
    return state.current.rewards
end

local function is_boss_reward(amount)
    for _, v in pairs(boss_gallimaufry_by_sector) do
        if v == amount then
            return true
        end
    end
    return false
end

local function note_boss_reward_gain(amount)
    local r = run_rewards()
    local now = os.time()
    for _, sector in ipairs(sector_order) do
        local enc = state.current.boss_encounters and state.current.boss_encounters[sector]
        if boss_gallimaufry_by_sector[sector] == amount and state.current.boss_kills[sector]
            and not r.counted[sector] and not r.added[sector]
            and enc and enc.end_time and now - enc.end_time <= REWARD_MATCH_SECONDS then
            r.counted[sector] = true
            return
        end
    end
    r.pending[#r.pending + 1] = {amount = amount, time = now}
end

-- Takes a pending boss-sized gain of this amount (only a recent one when `within` is given).
local function take_pending_reward(amount, within)
    local r = run_rewards()
    local now = os.time()
    for i, p in ipairs(r.pending) do
        if p.amount == amount and (not within or now - (p.time or 0) <= within) then
            table.remove(r.pending, i)
            return true
        end
    end
    return false
end

-- Marks a sector's major boss dead. manual (1.3) = marked with //galli kill, not seen in chat.
-- Returns true if it wasn't already marked, and (1.5) the gallimaufry added to the run for it:
-- a manual kill adds the boss's reward unless a matching gain was already counted from chat.
local function apply_major_boss_kill(sector, manual)
    if type(sector) ~= 'string' or sector == '' then
        return
    end

    state.current.boss_kills = state.current.boss_kills or new_boss_kills_state()
    if state.current.boss_kills[sector] == nil then
        return
    end

    local enc = state.current.boss_encounters and state.current.boss_encounters[sector]
    if enc and not enc.end_time then
        enc.end_time = os.time()
    end

    -- The fight's start was missed (addon loaded mid-fight): keep the kill, with no start time.
    if not enc and not state.current.boss_kills[sector] then
        state.current.boss_encounters = state.current.boss_encounters or new_boss_encounters_state()
        enc = {boss_name = major_boss_by_sector[sector], start_time = nil, end_time = os.time()}
        state.current.boss_encounters[sector] = enc
    end

    if state.current.boss_kills[sector] then
        return false
    end

    state.current.boss_kills[sector] = true
    append_timeline_event('boss', sector, (enc and enc.boss_name) or major_boss_by_sector[sector] or sector, manual)

    local added = 0
    local reward = boss_gallimaufry_by_sector[sector]
    if reward then
        local r = run_rewards()
        if take_pending_reward(reward, not manual and REWARD_MATCH_SECONDS or nil) then
            r.counted[sector] = true
        elseif manual then
            state.current.gain = (state.current.gain or 0) + reward
            r.added[sector] = true
            added = reward
        end
    end

    update_hud()
    if settings.auto_show then
        hud:show()
    end
    return true, added
end

-- (1.3) //galli unkill: undoes a boss marked dead (by hand or from chat). Its split goes, and a
-- kill whose fight was never seen starting is forgotten; a fight that was seen starting goes
-- back to in progress. Returns true if it was marked.
local function unmark_major_boss_kill(sector)
    if not (state.current.boss_kills and state.current.boss_kills[sector]) then
        return false
    end

    state.current.boss_kills[sector] = false

    -- (1.5) Take back a reward //galli kill added. A reward that really came in from chat stays
    -- in the gain (it's real gallimaufry) and goes back to pending for whichever kill it was.
    local removed = 0
    local reward = boss_gallimaufry_by_sector[sector]
    local r = run_rewards()
    if r.added[sector] then
        state.current.gain = math.max((state.current.gain or 0) - reward, 0)
        r.added[sector] = nil
        removed = reward
    elseif r.counted[sector] then
        r.counted[sector] = nil
        r.pending[#r.pending + 1] = {amount = reward, time = os.time()}
    end

    local kept = {}
    for _, entry in ipairs(state.current.timeline or {}) do
        if not (entry.kind == 'boss' and entry.sector == sector) then
            kept[#kept + 1] = entry
        end
    end
    state.current.timeline = kept

    local enc = state.current.boss_encounters and state.current.boss_encounters[sector]
    if enc then
        if enc.start_time then
            enc.end_time = nil
        else
            state.current.boss_encounters[sector] = nil
        end
    end

    update_hud()
    return true, removed
end

-- (1.3) Reads a boss for //galli kill / unkill: a sector letter (A-H) or the boss's name, or the
-- start of it ("trib"). Returns the sector, or nil and why not.
local function resolve_boss_sector(arg)
    local text = normalize_boss_name(arg or '')
    if not text then
        return nil, 'name a sector (A-H), a boss or aminon'
    end
    if #text == 1 and major_boss_by_sector[text:upper()] then
        return text:upper()
    end
    if major_boss_sector_by_name[text] then
        return major_boss_sector_by_name[text]
    end

    local found = {}
    for name, sector in pairs(major_boss_sector_by_name) do
        if name:sub(1, #text) == text then
            found[#found + 1] = sector
        end
    end
    if #found == 1 then
        return found[1]
    end
    if #found > 1 then
        table.sort(found)
        local names = {}
        for _, sector in ipairs(found) do
            names[#names + 1] = sector .. ' ' .. major_boss_by_sector[sector]
        end
        return nil, '"' .. tostring(arg) .. '" could be ' .. table.concat(names, ' or ')
    end
    return nil, 'no boss called "' .. tostring(arg) .. '" (bosses: Ghatjot, Leshonn, Skomora, Degei, Dhartok, Gartell, Triboulex, Aita, Aminon)'
end

-- Roaming NMs can rematerialize and be killed multiple times per run, so this tracks a count rather
-- than a single boolean. Debounces the two independent kill signals (chat "defeats" line and the
-- gallimaufry-value fallback) so a single kill witnessed by both doesn't get counted twice.
local function apply_roaming_nm_kill(sector, source)
    if type(sector) ~= 'string' or sector == '' then
        return
    end

    state.current.roaming_nm_kills = state.current.roaming_nm_kills or new_roaming_nm_kills_state()
    local entry = state.current.roaming_nm_kills[sector]

    local now = os.time()
    if entry and (now - (entry.last_time or 0)) < 5 then
        return
    end

    local name = roaming_nm_by_sector[sector] or sector
    if not entry then
        entry = {name = name, count = 0, last_time = 0}
        state.current.roaming_nm_kills[sector] = entry
    end

    entry.count = entry.count + 1
    entry.last_time = now
    append_timeline_event('roaming_nm', sector, name)

    update_hud()
    if settings.auto_show then
        hud:show()
    end

    windower.add_to_chat(207, ('Roaming NM defeated: %s (sector %s, via %s) - total this run: %d')
        :format(name, sector, source or 'unknown', entry.count))
end

--------------------------------------------------------------------------------
-- PARTY ROSTER AND BOSS FIGHT TIMES
-- Learns party jobs from 0x0DD packets, and notes when each major boss fight starts
-- (the kill itself comes from chat). No damage is tracked.
--------------------------------------------------------------------------------
-- Party job registry, populated from party member update packets (0x0DD); not persisted to history.
local party_job_registry = {}

local function job_abbr_from_id(job_id)
    -- Tolerate either a numeric job id or an already-resolved job abbreviation string,
    -- since packet field parsing behavior for job bytes varies across Windower builds.
    if type(job_id) == 'string' then
        if job_id ~= '' and job_id ~= 'NON' and job_id ~= 'None' then
            return job_id
        end
        return nil
    end

    local j = job_id and res.jobs[job_id]
    if j and j.ens and j.ens ~= 'NON' then
        return j.ens
    end
    return nil
end

local function job_label(main_id, sub_id)
    local main = job_abbr_from_id(main_id)
    if not main then
        return nil
    end

    local sub = job_abbr_from_id(sub_id)
    if sub then
        return main .. '/' .. sub
    end

    return main
end

local function update_party_job_registry(data)
    local ok, packet = pcall(packets.parse, 'incoming', data)
    if not ok or type(packet) ~= 'table' then
        return
    end

    local name = packet['Name']
    if type(name) ~= 'string' or name == '' then
        return
    end

    -- Packet reports NON 0 / NON 0 for party members who are out of zone; ignore those.
    local main_level = tonumber(packet['Main job level']) or 0
    if main_level <= 0 then
        return
    end

    local label = job_label(packet['Main job'], packet['Sub job'])
    if label then
        party_job_registry[name] = label
    end
end

local function get_current_party_names()
    local names = {}
    local ok, party = pcall(windower.ffxi.get_party)
    if not ok or type(party) ~= 'table' then
        return names
    end

    for _, member in pairs(party) do
        if type(member) == 'table' and type(member.name) == 'string' and member.name ~= '' then
            names[#names + 1] = member.name
        end
    end

    return names
end

local function snapshot_party_roster()
    if not state.in_sortie then
        return
    end

    state.current.party = state.current.party or new_party_state()

    local player = windower.ffxi.get_player()
    if player and player.name then
        local self_label = job_label(player.main_job_id, player.sub_job_id)
        if self_label then
            party_job_registry[player.name] = self_label
        end
    end

    for _, name in ipairs(get_current_party_names()) do
        state.current.party[name] = party_job_registry[name] or state.current.party[name] or '?'
    end
end

-- The fight against a sector's boss, created the first time the boss is seen in an action
-- (or at the kill, if its start was missed). Only times are kept: no damage is tracked.
local function ensure_boss_encounter(sector, boss_name)
    state.current.boss_encounters = state.current.boss_encounters or new_boss_encounters_state()

    if not state.current.boss_encounters[sector] then
        state.current.boss_encounters[sector] = {
            boss_name = boss_name,
            start_time = os.time(),
            end_time = nil,
        }
    end

    return state.current.boss_encounters[sector]
end

-- Returns the sector whose major boss this mob id is (AM for Aminon), or nil. (2.2) Each id is
-- looked up once per run: the answer is remembered, so an action costs a table lookup per actor
-- and target instead of a mob lookup. Ids are only remembered once the mob's name has loaded.
local boss_sector_of
do
    local known, known_run, known_start = {}, nil, nil
    boss_sector_of = function(mob_id)
        if not mob_id then
            return nil
        end
        -- A new run (start_run reuses the same table, so its start time is checked too).
        if known_run ~= state.current or known_start ~= state.current.start_time then
            known, known_run, known_start = {}, state.current, state.current.start_time
        end
        local hit = known[mob_id]
        if hit ~= nil then
            return hit or nil
        end
        local mob = windower.ffxi.get_mob_by_id(mob_id)
        if not (mob and type(mob.name) == 'string' and mob.name ~= '') then
            return nil
        end
        local sector = major_boss_sector_by_name[normalize_boss_name(mob.name) or ''] or false
        known[mob_id] = sector
        return sector or nil
    end
end

-- Fight start: the first action in which a major boss acts or is acted on. Sortie is
-- instanced, so any such action is your party's fight. Nothing is read from the action
-- besides who was involved.
local function galli_fight_start_handler(act)
    if not state.in_sortie or type(act) ~= 'table' then
        return
    end

    local sectors = {}
    local actor_sector = boss_sector_of(act.actor_id)
    if actor_sector then
        sectors[actor_sector] = true
    end
    if type(act.targets) == 'table' then
        for _, target in ipairs(act.targets) do
            local s = type(target) == 'table' and boss_sector_of(target.id)
            if s then
                sectors[s] = true
            end
        end
    end

    for sector in pairs(sectors) do
        local already = state.current.boss_encounters and state.current.boss_encounters[sector]
        local killed = state.current.boss_kills and state.current.boss_kills[sector]
        if not already and not killed then
            ensure_boss_encounter(sector, major_boss_by_sector[sector])
            update_hud()
        end
    end
end

windower.register_event('action', galli_fight_start_handler)

--------------------------------------------------------------------------------
-- CHAT REPORT AND HUD RENDERING
-- Chat color helpers, HUD colors, the HUD preview, and the HUD text builder.
--------------------------------------------------------------------------------
local function coffer_progress_string(coffers)
    if type(coffers) ~= 'table' then
        return nil
    end

    local parts = {}
    local order = {'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H'}
    for _, s in ipairs(order) do
        local v = coffers.sectors and coffers.sectors[s]
        if v and (v.total or 0) > 0 then
            parts[#parts + 1] = s .. ':' .. tostring(v.opened or 0) .. '/' .. tostring(v.total or 0)
        end
    end

    if #parts == 0 then
        return nil
    end

    return table.concat(parts, ' ')
end

local function report_chat(msg)
    windower.add_to_chat(207, msg)
end

local report_colors = {
    heading = 201,
    gain = 156,
    total = 258,
    detail = 204,
    muted = 160,
    accent = 264,
}

local function rc(text, color_id)
    local id = tonumber(color_id) or report_colors.detail
    local s = tostring(text)

    if id <= 0 or id == 256 or id == 257 or id > 511 then
        return s
    end

    if id <= 255 then
        return chat.controls.color1 .. string.char(id) .. s .. chat.controls.reset
    end

    return chat.controls.color2 .. string.char(id - 256) .. s .. chat.controls.reset
end

local hud_colors = {
    title = '\\cs(255,230,130)',
    label = '\\cs(170,210,255)',
    value = '\\cs(255,255,255)',
    gain = '\\cs(145,255,145)',
    muted = '\\cs(190,190,190)',
    warning = '\\cs(255,70,70)',
    reset = '\\cr',
}

local function hc(kind, text)
    local prefix = hud_colors[kind] or hud_colors.value
    return prefix .. tostring(text) .. hud_colors.reset
end

local function coffer_group_string(coffers, order)
    if type(coffers) ~= 'table' or type(coffers.sectors) ~= 'table' then
        return nil
    end

    local parts = {}
    for _, s in ipairs(order) do
        local v = coffers.sectors[s]
        if type(v) == 'table' and (tonumber(v.total) or 0) > 0 then
            parts[#parts + 1] = s .. ':' .. tostring(v.opened or 0) .. '/' .. tostring(v.total or 0)
        end
    end

    if #parts == 0 then
        return nil
    end

    return table.concat(parts, ' ')
end

local function get_hud_example_text()
    local lines = {}
    lines[#lines + 1] = hc('title', 'GalliMeter')
    lines[#lines + 1] = hc('label', 'Run Gain: ') .. hc('gain', '+18,949')
    lines[#lines + 1] = hc('label', 'Coffers: ') .. hc('value', 'A:8/8 C:3/8 E:1/4 G:2/4')
    lines[#lines + 1] = hc('label', 'Bosses: ') .. hc('value', 'A,C,G')
    lines[#lines + 1] = hc('label', 'Kill 1: ') .. hc('value', 'A (Ghatjot) 11:58:02-11:59:47 | 1m 45s')
    lines[#lines + 1] = hc('label', 'Kill 2: ') .. hc('value', 'C (Skomora) 12:01:10-12:02:29 | 1m 19s')
    lines[#lines + 1] = hc('label', 'Fighting: ') .. hc('value', 'G (Triboulex) 12:03:45-now | 1m 12s')
    lines[#lines + 1] = hc('label', 'Drops: ') .. hc('value', 'Sap:1 Case:3 Oct:1')
    lines[#lines + 1] = hc('muted', 'Current Total: 815,686 | Last Run: +18,431 | 7 Day Avg: +21,337')
    return table.concat(lines, '\n')
end

local function set_hud_preview(enabled)
    -- The still example and the moving test run can't both be shown.
    if enabled and test.active then
        test.stop('(showing the still example instead)')
    end
    state.hud_preview = enabled and true or false

    if state.hud_preview then
        hud:text(get_hud_example_text())
        hud:show()
        return
    end

    update_hud()
    if not state.in_sortie and not state.inventory_full then
        hud:hide()
    end
end

local function copy_coffers(src)
    local out = new_coffers_state()

    if type(src) ~= 'table' then
        return out
    end

    if type(src.mystery) == 'table' then
        if type(src.mystery.top) == 'table' then
            out.mystery.top.opened = tonumber(src.mystery.top.opened) or 0
            out.mystery.top.total = tonumber(src.mystery.top.total) or 0
        end
        if type(src.mystery.basement) == 'table' then
            out.mystery.basement.opened = tonumber(src.mystery.basement.opened) or 0
            out.mystery.basement.total = tonumber(src.mystery.basement.total) or 0
        end
    else
        -- Legacy migration path from single mystery counter.
        out.mystery.top.opened = tonumber(src.mystery_opened) or 0
        out.mystery.top.total = tonumber(src.mystery_total) or 0
    end

    if type(src.sectors) == 'table' then
        for k, v in pairs(src.sectors) do
            if type(v) == 'table' then
                out.sectors[k] = {
                    opened = tonumber(v.opened) or 0,
                    total = tonumber(v.total) or 0,
                }
            end
        end
    end

    return out
end

local function apply_coffer_status(status)
    if type(status) ~= 'table' then
        return
    end

    apply_status_to_coffers(state.current.coffers, status)

    update_hud()
end

local function refresh_player_name()
    local p = windower.ffxi.get_player()
    state.player_name = p and p.name or nil
    migrate_flat_runs_to_active_char()
end

-- Returns all boss encounters this run, ordered by when the fight started (kill order).
local function get_ordered_boss_encounters(run)
    local encounters = (run or state.current).boss_encounters
    local ordered = {}
    if type(encounters) ~= 'table' then
        return ordered
    end

    -- A kill whose start was missed has only an end time; it sorts by that.
    for sector, enc in pairs(encounters) do
        if type(enc) == 'table' and (enc.start_time or enc.end_time) then
            ordered[#ordered + 1] = {sector = sector, enc = enc}
        end
    end

    table.sort(ordered, function(a, b)
        return (a.enc.start_time or a.enc.end_time) < (b.enc.start_time or b.enc.end_time)
    end)

    return ordered
end

-- One boss fight for the text box: "C (Skomora) 12:01:10-12:02:29 | 1m 19s".
local function boss_encounter_hud_line(sector, enc)
    if type(enc) ~= 'table' or not (enc.start_time or enc.end_time) then
        return nil
    end

    local name = sector == 'AM' and 'Aminon ' or (sector .. ' (' .. (enc.boss_name or major_boss_by_sector[sector] or '?') .. ') ')
    if not enc.start_time then
        return name .. 'killed ' .. os.date('%H:%M:%S', enc.end_time)
    end

    local start_text = os.date('%H:%M:%S', enc.start_time)
    local end_text = enc.end_time and os.date('%H:%M:%S', enc.end_time) or 'now'
    local elapsed = math.max((enc.end_time or os.time()) - enc.start_time, 0)
    return name .. start_text .. '-' .. end_text .. ' | ' .. format_duration(elapsed)
end

update_hud = function()
    if state.hud_preview then
        hud:text(get_hud_example_text())
        return
    end

    -- (0.7) //galli test shows a made-up run instead of the real one (which keeps being tracked).
    local cur = test.active and test.run() or state.current
    local inventory_full = test.active and test.inventory_full or state.inventory_full

    local runs = get_active_runs()
    local current_total = cur.end_total and comma_value(cur.end_total) or '---'
    local last_run = (runs and runs[1]) and ('+' .. comma_value(runs[1].gain or 0)) or '---'
    local seven_day_avg = compute_seven_day_average_gain(runs)
    local seven_day_text = seven_day_avg > 0 and ('+' .. comma_value(math.floor(seven_day_avg + 0.5))) or '---'
    if test.active then
        last_run, seven_day_text = '+18,431', '+21,337'
    end

    local lines = {}
    lines[#lines + 1] = hc('title', test.active and 'GalliMeter (TEST)' or 'GalliMeter')

    if inventory_full then
        -- Plain ASCII only: the in-game HUD font isn't guaranteed to have a glyph for unicode symbols.
        lines[#lines + 1] = hc('warning', '*** INVENTORY FULL ***')
    end

    lines[#lines + 1] = hc('label', 'Run Gain: ') .. hc('gain', '+' .. comma_value(cur.gain))

    local coffer_line = coffer_progress_string(cur.coffers)
    if coffer_line then
        lines[#lines + 1] = hc('label', 'Coffers: ') .. hc('value', coffer_line)
    end

    local boss_line = boss_kills_summary_string(cur.boss_kills, false)
    if boss_line then
        lines[#lines + 1] = hc('label', 'Bosses: ') .. hc('value', boss_line)
    end

    local roaming_line = roaming_nm_kills_summary_string(cur.roaming_nm_kills, false)
    if roaming_line then
        lines[#lines + 1] = hc('label', 'Roaming NMs: ') .. hc('value', roaming_line)
    end

    for i, entry in ipairs(get_ordered_boss_encounters(cur)) do
        local encounter_line = boss_encounter_hud_line(entry.sector, entry.enc)
        if encounter_line then
            local label = entry.enc.end_time and ('Kill ' .. i .. ': ') or 'Fighting: '
            lines[#lines + 1] = hc('label', label) .. hc('value', encounter_line)
        end
    end

    local drop_line = drop_summary_string(cur.drops)
    if drop_line then
        lines[#lines + 1] = hc('label', 'Drops: ') .. hc('value', drop_line)
    end

    lines[#lines + 1] = hc('muted', 'Current Total: ' .. current_total .. ' | Last Run: ' .. last_run .. ' | 7 Day Avg: ' .. seven_day_text)

    hud:text(table.concat(lines, '\n'))
end

--------------------------------------------------------------------------------
-- NUI RUN WINDOW
-- The window you keep up during a run, drawn with nui in the game's own art:
--   * the run's gain in the game's serif, run time and current total
--   * an INVENTORY FULL bar when your bags are full
--   * a sector board: one cell per sector (A-D top floor, E-H basement) with the boss
--     (green = killed, amber = fighting), coffers opened as a gauge, and roaming NM kills
--     (1.0: no separate fight block; the sector board shows fights in amber, kills in green)
--   * tracked drops with their real item icons
--   * at the bottom, last run and 7-day average (kill times: //galli splits, since 1.1)
-- nui only draws; dragging and the minimize button are handled here with Windower's mouse
-- event. Everything lives in the `ui` table, inside a do-block to keep the main chunk's local
-- count low (LuaJIT allows 200).
--------------------------------------------------------------------------------
do
    local fmt = string.format

    -- Colours are RRGGBBAA. Text is drawn additively like the game's own, so keep it bright.
    local C = {
        title = 'FFE682FF', text = 'FFFFFFFF', label = 'AAD2FFFF', muted = 'A0A8B4FF',
        good = '7CD97CFF', warn = 'FFC864FF', bad = 'FF6464FF',
        cell = '00000058', cell_killed = '1F6B2A70', cell_fight = '7A5A1070',
        rule = 'FFFFFF30', warnbar = 'B4141CD0',
    }
    local LINE = 17        -- the game font is 16 tall; 17 leaves a pixel between lines
    local PAD = 12         -- inner margin
    local TOP = 26         -- first line below the frame's title
    local LAYER = 1        -- nui layer id used for the window
    local START_GIVE_UP = 120   -- seconds to keep waiting for nui to find the game's renderer

    -- Short names for the drop icons row (full names come from the item resources).
    local DROP_LABEL = {
        rakaznar_sapphire = 'Sapphire', old_case = 'Old Case', old_case_plus1 = 'Old Case+1',
        rakaznar_starstone = 'Starstone', eikondrite = 'Eikondrite', octahedrite = 'Octahedrite',
        hexahedrite = 'Hexahedrite', mesosiderite = 'Mesosiderite',
    }

    ui.running = false       -- nui.start() succeeded
    ui.failed = nil          -- reason nui can't be used (falls back to the text box)
    ui.sent = nil            -- last layer text sent, so unchanged frames aren't re-sent
    ui.shown = false         -- the window is on screen now
    ui.zoning_until = 0      -- hidden while zoning, until this os.clock() time
    ui.in_cutscene = false
    ui.drag = nil
    ui.x, ui.y, ui.w, ui.h = 0, 0, 0, 0
    ui.f, ui.sw, ui.sh = 1, 1920, 1080

    ----------------------------------------------------------------------------
    -- Layer builder: one nui drawing command per line, fields separated by tabs
    -- (see plugin/nui docs: layer-commands.md). Modelled on nui's example/layer.lua.
    ----------------------------------------------------------------------------
    local function px(n)
        return fmt('%d', math.floor((tonumber(n) or 0) + 0.5))
    end

    -- nui's game font is ASCII only, and a tab or newline would break the command line.
    local function clean(s)
        return (tostring(s or ''):gsub('[\t\r\n]', ' '):gsub('[\128-\255]', '?'))
    end

    local Layer = {}
    Layer.__index = Layer

    function Layer.new() return setmetatable({n = 0}, Layer) end

    function Layer:add(...)
        self.n = self.n + 1
        self[self.n] = table.concat({...}, '\t')
    end

    function Layer:window(x, y, w, h, title) self:add('W', px(x), px(y), px(w), px(h), clean(title), '0') end
    function Layer:rect(x0, y0, x1, y1, c) self:add('R', px(x0), px(y0), px(x1), px(y1), c) end

    function Layer:text(x, y, s, c)
        s = clean(s)
        if s ~= '' then self:add('T', px(x), px(y), c or C.text, s) end
    end

    function Layer:serif(x, y, size, s, c)
        self:add('H', px(x), px(y), fmt('%g', size), c or C.text, clean(s))
    end

    function Layer:gauge(x, y, w, h, frac, c)
        frac = math.max(0, math.min(1, tonumber(frac) or 0))
        self:add('G', px(x), px(y), px(w), px(h), fmt('%.4f', frac), c)
    end

    function Layer:icon(x, y, size, item_id, c)
        self:add('I', px(x), px(y), px(size), fmt('%d', item_id), c or 'FFFFFFFF', '0')
    end

    function Layer:append(other)
        for i = 1, other.n do
            self.n = self.n + 1
            self[self.n] = other[i]
        end
    end

    function Layer:out() return table.concat(self, '\n', 1, self.n) end

    ----------------------------------------------------------------------------
    -- Text measuring, with the game font's own advance widths from nui.metrics().
    ----------------------------------------------------------------------------
    local function text_width(s)
        s = clean(s)
        local adv = ui.metrics and ui.metrics.moji
        local w = 0
        for i = 1, #s do
            w = w + (tonumber(adv and adv[s:byte(i) - 31]) or 7)
        end
        return w
    end

    -- Cuts text to fit a width, ending it with '..' when it had to be cut.
    local function fit(s, max_w)
        s = clean(s)
        if text_width(s) <= max_w then return s end
        while #s > 1 and text_width(s .. '..') > max_w do
            s = s:sub(1, -2)
        end
        return s .. '..'
    end

    local function right_text(b, right_x, y, s, c)
        b:text(right_x - text_width(s), y, s, c)
    end

    ----------------------------------------------------------------------------
    -- Item ids for the drop icons, looked up by name in Windower's item resources once.
    ----------------------------------------------------------------------------
    local drop_item_ids = nil
    local function get_drop_item_ids()
        if drop_item_ids then return drop_item_ids end
        drop_item_ids = {}
        local ok = pcall(function()
            for id, item in pairs(res.items) do
                if type(item) == 'table' then
                    local key = tracked_drop_aliases[normalize_item_name(item.en) or '']
                        or tracked_drop_aliases[normalize_item_name(item.enl) or '']
                    if key and not drop_item_ids[key] then
                        drop_item_ids[key] = id
                    end
                end
            end
        end)
        if not ok then drop_item_ids = {} end
        return drop_item_ids
    end

    ----------------------------------------------------------------------------
    -- What the window shows, as plain data: from the run in progress, or a made-up
    -- example for //galli hudexample.
    ----------------------------------------------------------------------------
    local function build_live_view()
        -- (0.7) //galli test swaps in its made-up run; the real one keeps being tracked underneath.
        local cur = test.active and test.run() or state.current
        local v = {
            test = test.active,
            in_run = test.active or state.in_sortie,
            gain = cur.gain or 0,
            elapsed = cur.start_time and math.max(os.time() - cur.start_time, 0) or 0,
            total = cur.end_total,
            inventory_full = (test.active and test.inventory_full) or (not test.active and state.inventory_full),
            sectors = {},
            drops = {},
        }

        local coffers = type(cur.coffers) == 'table' and cur.coffers or {}
        local encounters = type(cur.boss_encounters) == 'table' and cur.boss_encounters or {}
        for _, s in ipairs(sector_order) do
            local box = coffers.sectors and coffers.sectors[s] or {}
            local enc = encounters[s]
            local nm = cur.roaming_nm_kills and cur.roaming_nm_kills[s]
            v.sectors[#v.sectors + 1] = {
                letter = s,
                boss = major_boss_by_sector[s],
                killed = cur.boss_kills and cur.boss_kills[s] or false,
                fighting = enc ~= nil and enc.end_time == nil,
                opened = tonumber(box.opened) or 0,
                total = tonumber(box.total) or 0,
                nm = nm and tonumber(nm.count) or 0,
            }
        end

        -- (2.2) Aminon: killed (with when, into the run), being fought, or not yet.
        local am = encounters.AM
        v.aminon = {
            killed = cur.boss_kills and cur.boss_kills.AM or false,
            fighting = am ~= nil and am.end_time == nil,
        }
        if v.aminon.killed and am and am.end_time and cur.start_time then
            v.aminon.at = math.max(am.end_time - cur.start_time, 0)
        end

        local m = coffers.mystery or {}
        v.mystery = {
            top = {tonumber(m.top and m.top.opened) or 0, tonumber(m.top and m.top.total) or 0},
            basement = {tonumber(m.basement and m.basement.opened) or 0, tonumber(m.basement and m.basement.total) or 0},
        }

        local ids = get_drop_item_ids()
        for _, key in ipairs(tracked_drop_order) do
            local n = tonumber(cur.drops and cur.drops[key]) or 0
            if n > 0 then
                v.drops[#v.drops + 1] = {label = DROP_LABEL[key] or key, count = n, item_id = ids[key]}
            end
        end

        local runs = get_active_runs()
        v.last_run = runs and runs[1] and runs[1].gain or nil
        v.avg = compute_seven_day_average_gain(runs)
        if test.active then
            v.last_run, v.avg = 18431, 21337
        end
        return v
    end

    local function build_example_view()
        local ids = get_drop_item_ids()
        local function sec(letter, killed, fighting, opened, total, nm)
            return {letter = letter, boss = major_boss_by_sector[letter], killed = killed, fighting = fighting,
                    opened = opened, total = total, nm = nm}
        end
        return {
            example = true, in_run = true, gain = 18949, elapsed = 1385, total = 815686,
            inventory_full = state.inventory_full,
            sectors = {
                sec('A', true, false, 8, 8, 1), sec('B', false, false, 0, 0, 0),
                sec('C', true, false, 3, 8, 0), sec('D', false, false, 0, 0, 0),
                sec('E', false, false, 1, 4, 2), sec('F', false, false, 0, 0, 0),
                sec('G', false, true, 2, 4, 0), sec('H', false, false, 0, 0, 0),
            },
            mystery = {top = {1, 1}, basement = {0, 1}},
            aminon = {killed = false, fighting = false},
            drops = {
                {label = 'Sapphire', count = 1, item_id = ids.rakaznar_sapphire},
                {label = 'Old Case', count = 3, item_id = ids.old_case},
                {label = 'Octahedrite', count = 1, item_id = ids.octahedrite},
            },
            last_run = 18431, avg = 21337,
        }
    end

    ----------------------------------------------------------------------------
    -- Drawing. Everything is placed relative to the window's top-left corner (0, 0);
    -- layer_pos() then moves the whole layer, so dragging never re-sends the commands.
    ----------------------------------------------------------------------------
    local SECTOR_GAP = 4   -- space between sector cells

    -- (1.8) The minimize / restore button in the top-right corner. While the mouse is over it, a
    -- soft light box sits behind it and its symbol turns white, so it's clear it can be clicked.
    local function draw_min_button(b, w, glyph)
        if ui.hover_min then
            b:rect(w - PAD - 13, 4, w - PAD + 4, 23, 'FFFFFF38')
            b:text(w - PAD - 8, 6, glyph, C.text)
        else
            b:text(w - PAD - 8, 6, glyph, C.title)
        end
        ui.min_box = {x0 = w - 30, y0 = 0, x1 = w, y1 = 24}
    end

    -- (1.6; per sector 1.7; vertical 1.9) The minimized window: a small overview for a run.
    --   +12,862
    --   A 6/8 | B 5/8        top floor
    --   C 3/8 | D 2/8
    --   -------------
    --   E 1/4 | F 1/4        basement
    --   G -   | H -
    -- Each sector's letter is green once its boss is killed, grey until then. Next to it, the coffers
    -- opened there out of those its status report counted (green once all are open), or "-" until
    -- a report for that sector has come in. The | and the line between floors are thin rules.
    -- The + in the corner switches back to the full window.
    local function draw_compact(v)
        local sectors = v.sectors or {}
        local gain = '+' .. comma_value(v.gain)

        -- Every cell has room for "8/8" (a sector's coffers are single figures), so nothing moves
        -- or resizes as counts change during a run; it only widens if a longer count turns up.
        local letter_w, count_w = 0, text_width('8/8')
        for _, sec in ipairs(sectors) do
            letter_w = math.max(letter_w, text_width(sec.letter))
            if (tonumber(sec.total) or 0) > 0 then
                count_w = math.max(count_w, text_width(('%d/%d'):format(tonumber(sec.opened) or 0, sec.total)))
            end
        end
        local count_x = letter_w + text_width(' ')
        local cell_w = count_x + count_w
        local gap = 7                       -- space either side of the | rule

        -- The serif has no measured widths here; about 11 units per character at size 20, with
        -- room for at least "+999,999".
        local w = math.max(
            text_width('GalliMeter') + 60,
            cell_w * 2 + gap * 2 + 1 + PAD * 2,
            math.max(#gain, 8) * 11 + PAD * 2)
        local right = w - PAD
        -- Centre the two columns in the window.
        local left = math.floor((w - (cell_w * 2 + gap * 2 + 1)) / 2)
        local rule_x = left + cell_w + gap
        local col2 = rule_x + 1 + gap

        local b = Layer.new()
        draw_min_button(b, w, '+')

        local y = TOP
        b:serif(PAD, y, 20, gain, C.good)
        y = y + 28

        local function cell(sec, x, cy)
            if not sec then return end
            b:text(x, cy, sec.letter, sec.killed and C.good or C.muted)
            local total = tonumber(sec.total) or 0
            local opened = tonumber(sec.opened) or 0
            if total > 0 then
                b:text(x + count_x, cy, ('%d/%d'):format(opened, total), opened >= total and C.good or C.text)
            else
                b:text(x + count_x, cy, '-', C.muted)
            end
        end

        -- Two floors of two rows: A|B, C|D, then a rule, then E|F, G|H.
        for floor = 0, 1 do
            local top_y = y
            for row = 0, 1 do
                local i = floor * 4 + row * 2
                cell(sectors[i + 1], left, y)
                cell(sectors[i + 2], col2, y)
                y = y + LINE
            end
            b:rect(rule_x, top_y + 1, rule_x + 1, y - 1, 'FFFFFF50')
            if floor == 0 then
                b:rect(left, y + 3, left + cell_w * 2 + gap * 2 + 1, y + 4, 'FFFFFF50')
                y = y + 8
            end
        end

        -- (2.2) Aminon, under the basement: green once killed, amber while fought, grey until then.
        local am = v.aminon or {}
        b:text(left, y + 2, 'Aminon', am.killed and C.good or (am.fighting and C.warn or C.muted))
        y = y + LINE + 2
        y = y + 3

        if v.inventory_full then
            local msg = text_width('INVENTORY FULL') <= w - PAD * 2 - 8 and 'INVENTORY FULL' or 'BAGS FULL'
            b:rect(PAD, y, right, y + 20, C.warnbar)
            b:text(PAD + (w - PAD * 2 - text_width(msg)) / 2, y + 2, msg, C.text)
            y = y + 24
        end

        local h = y + 8
        local out = Layer.new()
        out:window(0, 0, w, h, 'GalliMeter')
        out:append(b)
        return out:out(), w, h
    end

    local function draw_window(v)
        if settings.window.minimized then
            return draw_compact(v)
        end
        local w = math.max(math.min(tonumber(settings.window.width) or 400, 800), 280)
        -- (0.9) Widen the window if needed so every sector cell fits its boss's full name in the
        -- game's own font (measured with nui's metrics), whatever width is saved.
        if v.sectors then
            local longest = 0
            for _, sec in ipairs(v.sectors) do
                longest = math.max(longest, text_width(sec.letter .. ' ' .. (sec.boss or '?')))
            end
            w = math.max(w, math.ceil((longest + 8) * 4 + SECTOR_GAP * 3 + PAD * 2))
        end
        local inner = w - PAD * 2
        local right = w - PAD
        local b = Layer.new()
        local y = TOP

        -- Minimize / restore button in the top-right corner.
        local minimized = settings.window.minimized and true or false
        draw_min_button(b, w, minimized and '+' or '-')

        -- Run time and total.
        local status = v.example and 'Example' or (v.in_run
            and ((v.test and 'TEST run ' or 'Run ') .. format_duration(v.elapsed)) or 'Not in Sortie')
        b:text(PAD, y, status, C.muted)
        right_text(b, right, y, 'Total ' .. (v.total and comma_value(v.total) or '---'), C.muted)
        y = y + LINE + 2

        -- This run's gain, big, in the game's serif.
        b:serif(PAD, y, 20, '+' .. comma_value(v.gain), C.good)
        right_text(b, right, y + 6, 'gallimaufry this run', C.muted)
        y = y + 28

        if v.inventory_full then
            b:rect(PAD, y, right, y + 20, C.warnbar)
            local msg = 'INVENTORY FULL'
            b:text(PAD + (inner - text_width(msg)) / 2, y + 2, msg, C.text)
            y = y + 24
        end

        if not minimized then
            if v.in_run then
                -- Sector board.
                b:text(PAD, y, 'SECTORS', C.label)
                right_text(b, right, y, ('#? top %d/%d  basement %d/%d'):format(
                    v.mystery.top[1], v.mystery.top[2], v.mystery.basement[1], v.mystery.basement[2]), C.muted)
                y = y + LINE + 2

                local gap = SECTOR_GAP
                local cw = (inner - gap * 3) / 4
                local ch = 3 + LINE * 2 + 3 + 7 + 5
                for row = 0, 1 do
                    for col = 1, 4 do
                        local s = v.sectors[row * 4 + col]
                        local x = PAD + (col - 1) * (cw + gap)
                        local bg = s.killed and C.cell_killed or (s.fighting and C.cell_fight or C.cell)
                        local name_c = s.killed and C.good or (s.fighting and C.warn or C.text)
                        b:rect(x, y, x + cw, y + ch, bg)

                        -- (0.9) Coffers on the left of line 2, roaming NM kills on the right. Use the
                        -- first layout that fits so the two never overlap: "Box 8/8 ... NM x1",
                        -- then "8/8 ... NM x1", then the NM count moves up to the name line.
                        local room = cw - 8
                        local nm = s.nm > 0 and ('NM x' .. s.nm) or nil
                        local nm_w = nm and (text_width(nm) + 6) or 0
                        local box = s.total > 0 and ('Box %d/%d'):format(s.opened, s.total) or 'Box -'
                        if text_width(box) + nm_w > room then
                            box = s.total > 0 and ('%d/%d'):format(s.opened, s.total) or '-'
                        end
                        local nm_on_name_line = nm ~= nil and text_width(box) + nm_w > room

                        local name = s.letter .. ' ' .. (s.boss or '?')
                        b:text(x + 4, y + 3, fit(name, room - (nm_on_name_line and nm_w or 0)), name_c)
                        if nm_on_name_line then
                            right_text(b, x + cw - 4, y + 3, nm, C.warn)
                        end

                        local box_c = (s.total > 0 and s.opened >= s.total) and C.good or C.muted
                        b:text(x + 4, y + 3 + LINE, box, box_c)
                        if nm and not nm_on_name_line then
                            right_text(b, x + cw - 4, y + 3 + LINE, nm, C.warn)
                        end
                        b:gauge(x + 4, y + 3 + LINE * 2 + 3, cw - 8, 7,
                            s.total > 0 and s.opened / s.total or 0, C.good)
                    end
                    y = y + ch + gap
                end

                -- (2.2) Aminon, in a slim row under the basement: green with its kill time once
                -- killed, amber while fought, plain until then.
                local am = v.aminon or {}
                local am_h = LINE + 6
                b:rect(PAD, y, right, y + am_h, am.killed and C.cell_killed or (am.fighting and C.cell_fight or C.cell))
                b:text(PAD + 4, y + 3, 'Aminon', am.killed and C.good or (am.fighting and C.warn or C.text))
                local am_status = am.killed and (am.at and ('killed at ' .. format_duration(am.at)) or 'killed')
                    or (am.fighting and 'fighting' or 'not fought')
                right_text(b, right - 4, y + 3, am_status, am.killed and C.good or (am.fighting and C.warn or C.muted))
                y = y + am_h + gap
                y = y + 2

                -- Tracked drops, with their icons.
                b:text(PAD, y, 'DROPS', C.label)
                y = y + LINE + 1
                if #v.drops == 0 then
                    b:text(PAD, y, 'none yet', C.muted)
                    y = y + LINE + 2
                else
                    local x = PAD
                    for _, d in ipairs(v.drops) do
                        local count = 'x' .. d.count
                        local adv = d.item_id and (24 + text_width(count) + 12)
                            or (text_width(d.label .. ' ' .. count) + 12)
                        if x > PAD and x + adv > right then
                            x = PAD
                            y = y + 26
                        end
                        if d.item_id then
                            b:icon(x, y, 22, d.item_id)
                            b:text(x + 25, y + 3, count, C.text)
                        else
                            b:text(x, y + 3, d.label .. ' ' .. count, C.text)
                        end
                        x = x + adv
                    end
                    y = y + 26
                end

            else
                b:text(PAD, y, 'The run window fills in when you enter Sortie.', C.muted)
                y = y + LINE + 2
            end

            -- Footer.
            b:rect(PAD, y + 1, right, y + 2, C.rule)
            y = y + 5
            local last = v.last_run and ('+' .. comma_value(v.last_run)) or '---'
            local avg = (v.avg or 0) > 0 and ('+' .. comma_value(math.floor(v.avg + 0.5))) or '---'
            b:text(PAD, y, 'Last run ' .. last, C.muted)
            right_text(b, right, y, '7-day avg ' .. avg, C.muted)
            y = y + LINE
        end

        local h = y + 10
        local out = Layer.new()
        out:window(0, 0, w, h, 'GalliMeter')
        out:append(b)
        return out:out(), w, h
    end

    ----------------------------------------------------------------------------
    -- Showing, hiding and placing the window.
    ----------------------------------------------------------------------------
    local function should_show()
        if not hud.visible then return false end
        if os.clock() < (ui.zoning_until or 0) then return false end
        if ui.in_cutscene and settings.window.hide_in_cutscene then return false end
        return true
    end

    local function clamp_position()
        local maxx = math.max(ui.sw - math.min(ui.w, ui.sw), 0)
        local maxy = math.max(ui.sh - math.min(ui.h, ui.sh), 0)
        ui.x = math.max(0, math.min(tonumber(ui.x) or 0, maxx))
        ui.y = math.max(0, math.min(tonumber(ui.y) or 0, maxy))
    end

    -- Redraws the window if anything in it changed (or removes it when it should be hidden).
    function ui.refresh()
        if not ui.running then return end

        if not should_show() then
            if ui.sent then
                pcall(ui.lib.layer, LAYER)
                ui.sent = nil
            end
            ui.shown = false
            ui.drag = nil
            ui.hover_min = false
            return
        end

        local view = state.hud_preview and build_example_view() or build_live_view()
        local text, w, h = draw_window(view)
        ui.w, ui.h = w, h
        clamp_position()

        if text ~= ui.sent then
            local ok, n, err = pcall(ui.lib.layer, LAYER, 0, text)
            if not ok or not n then
                if not ui.layer_error then
                    ui.layer_error = tostring(ok and err or n)
                    windower.add_to_chat(123, 'GalliMeter: nui rejected the window (' .. ui.layer_error .. '). Please report this.')
                end
                return
            end
            ui.sent = text
        end
        pcall(ui.lib.layer_pos, LAYER, ui.x, ui.y)
        ui.shown = true
    end

    -- Tells nui the coordinate space: window pixels, with one window unit = ui.f pixels.
    -- 'ui' scale makes the window the same size as the game's own (f = screen / UI width).
    function ui.apply_screen()
        local ws = windower.get_windower_settings() or {}
        local xr = tonumber(ws.x_res) or tonumber(ws.ui_x_res) or 1920
        local yr = tonumber(ws.y_res) or tonumber(ws.ui_y_res) or 1080
        local mode = settings.window.scale
        local f
        if mode == 'one' then
            f = 1
        elseif tonumber(mode) then
            f = tonumber(mode)
        else
            local uix = tonumber(ws.ui_x_res)
            f = (uix and uix > 0) and (xr / uix) or 1
        end
        f = math.max(0.5, math.min(f, 4))
        ui.f, ui.sw, ui.sh = f, xr / f, yr / f
        if ui.lib then
            pcall(ui.lib.screen, xr, yr, true, f)
        end
    end

    local function fail(msg)
        ui.failed = tostring(msg or 'unknown reason')
        ui.running = false
        windower.add_to_chat(123, 'GalliMeter: the game-style window can\'t be drawn (' .. ui.failed
            .. '). Using the plain text box; //galli ui shows nui\'s status.')
        if hud.visible then text_hud:show() end
    end

    -- Joins nui's drawing hook. At load the game may not have drawn a frame yet, so nui asks
    -- to be retried; that is normal and only mentioned once.
    function ui.try_start()
        local now = os.clock()
        ui.first_try = ui.first_try or now
        ui.apply_screen()

        local call_ok, ok, msg, retry_ms = pcall(ui.lib.start)
        if not call_ok then
            fail(ok)
            return
        end

        if ok then
            ui.running = true
            local mok, metrics = pcall(ui.lib.metrics)
            ui.metrics = mok and type(metrics) == 'table' and metrics or nil
            local sok, style = pcall(ui.lib.wtread)
            if sok and tonumber(style) then
                ui.style = tonumber(style)
                pcall(ui.lib.wintype, ui.style)
            end
            ui.load_position()
            ui.sent = nil
            text_hud:hide()
            ui.refresh()
            return
        end

        if retry_ms and (now - ui.first_try) < START_GIVE_UP then
            ui.next_try = now + math.max((tonumber(retry_ms) or 5000) / 1000, 1)
            if not ui.said_waiting then
                ui.said_waiting = true
                windower.add_to_chat(207, 'GalliMeter: waiting for the game to finish loading before opening the window...')
            end
            return
        end

        fail(msg)
    end

    -- Called every frame from prerender (cheap: it mostly compares clocks).
    function ui.tick()
        if not ui.lib or ui.failed then return end
        local now = os.clock()

        if not ui.running then
            if now >= (ui.next_try or 0) then ui.try_start() end
            return
        end

        if now < (ui.next_check or 0) then return end
        ui.next_check = now + 0.5

        local player = windower.ffxi.get_player()
        ui.in_cutscene = player ~= nil and player.status == 4

        -- Follow the window style chosen in the game's config menu.
        if now >= (ui.next_style or 0) then
            ui.next_style = now + 5
            local ok, style = pcall(ui.lib.wtread)
            style = ok and tonumber(style) or nil
            if style and style ~= ui.style then
                ui.style = style
                pcall(ui.lib.wintype, style)
                ui.sent = nil
            end
        end

        -- Keeps the run clock and fight timer ticking; unchanged windows aren't re-sent.
        ui.refresh()
    end

    -- Left button: press on the window to drag it, or on - / + to minimize / restore.
    -- Clicks on the window don't reach the game. Windower gives window pixels; divide by f.
    function ui.mouse(kind, x, y)
        if not ui.running or not ui.shown then return false end
        local mx, my = x / ui.f, y / ui.f

        if ui.drag then
            if kind == 0 then
                ui.x = ui.drag.ox + (mx - ui.drag.mx)
                ui.y = ui.drag.oy + (my - ui.drag.my)
                clamp_position()
                pcall(ui.lib.layer_pos, LAYER, ui.x, ui.y)
                return true
            elseif kind == 2 then
                ui.drag = nil
                local key = ui.position_key()
                settings.window[key] = settings.window[key] or {}
                settings.window[key].x = math.floor(ui.x + 0.5)
                settings.window[key].y = math.floor(ui.y + 0.5)
                config.save(settings)
                return true
            end
        end

        local lx, ly = mx - ui.x, my - ui.y
        local inside = lx >= 0 and ly >= 0 and lx <= ui.w and ly <= ui.h

        -- (1.8) Highlight the minimize / restore button while the mouse is over it; redraw only
        -- when that changes.
        local mb = ui.min_box
        local over_button = inside and mb ~= nil and lx >= mb.x0 and lx <= mb.x1 and ly >= mb.y0 and ly <= mb.y1
        if over_button ~= (ui.hover_min or false) then
            ui.hover_min = over_button
            ui.refresh()
        end

        if not inside then return false end

        if kind == 1 then
            if over_button then
                ui.toggle_minimized()
            elseif not settings.window.locked then
                ui.drag = {mx = mx, my = my, ox = ui.x, oy = ui.y}
            end
            return true
        elseif kind == 2 then
            return true
        end
        return false
    end

    -- (1.9) The full window's spot is settings.window.pos, the minimized one's min_pos. Until the
    -- minimized window has been dragged, it opens where the full window is.
    function ui.position_key()
        return settings.window.minimized and 'min_pos' or 'pos'
    end

    function ui.load_position()
        local p = settings.window[ui.position_key()]
        if type(p) ~= 'table' or not tonumber(p.x) then
            p = settings.window.pos
        end
        ui.x = tonumber(type(p) == 'table' and p.x) or 150
        ui.y = tonumber(type(p) == 'table' and p.y) or 150
    end

    function ui.toggle_minimized(value)
        if value == nil then value = not settings.window.minimized end
        settings.window.minimized = value and true or false
        -- (1.9) Each view has its own spot.
        ui.load_position()
        ui.hover_min = false
        config.save(settings)
        ui.refresh()
    end

    -- Load the DLL (unless the player chose the plain text box).
    if settings.window.mode ~= 'text' then
        package.cpath = windower.addon_path:gsub('\\', '/') .. 'libs/?.dll;' .. package.cpath
        local ok, mod = pcall(require, '_gallimeter')
        if ok and type(mod) == 'table' then
            ui.lib = mod
        else
            ui.load_error = tostring(mod)
        end
    end
end

--------------------------------------------------------------------------------
-- RECALCULATE (1.5)
-- //galli recalc asks the game for your real gallimaufry total (outgoing 0x115, the same request
-- the Currencies 2 menu makes; the answer is incoming 0x118, Gallimaufry at 0x90) and shows,
-- side by side:
--   * the real gain: that total minus the total the run started at,
--   * the gain GalliMeter tracked,
--   * what the run's tracked events add up to: boss rewards (2,000 / 10,000), roaming NM rewards
--     (base amounts) and boxes opened (at least 100 each). Only a floor: every enemy also gives
--     gallimaufry, and which kind of box was opened isn't known,
-- then sets the run's gain to the real one. Opening Currencies 2 in the main menu also gives a
-- reading, which is used if it's recent. The game is asked at most once a minute.
--------------------------------------------------------------------------------
do
    local ASK_EVERY = 60        -- seconds between requests to the game
    local ANSWER_WITHIN = 5     -- seconds to wait for its answer
    local RECENT = 60           -- a reading this fresh is used without asking again

    local reading = nil         -- {value = total, at = os.time()}
    local waiting = nil         -- os.clock() when we asked
    local last_ask = -math.huge
    -- (2.2) The run just saved, waiting for the game's total: {run, key, name, path, due, asked, give_up}.
    local saved = nil
    local SAVED_DELAY = 3       -- seconds after the next zone has loaded before asking
    local SAVED_GIVE_UP = 90    -- seconds after the run ended to stop trying
    -- (2.2) The run just started, waiting for the game's total to fix its start: {due, asked, give_up}.
    local starting = nil

    -- Base reward per roaming NM, by sector (inverse of the table used to spot their kills).
    local roaming_reward = {}
    for amount, sector in pairs(roaming_nm_sector_by_gallimaufry) do
        roaming_reward[sector] = amount
    end

    local function estimate(cur)
        local bosses, boss_n = 0, 0
        for _, sector in ipairs(sector_order) do
            if cur.boss_kills and cur.boss_kills[sector] then
                boss_n = boss_n + 1
                bosses = bosses + (boss_gallimaufry_by_sector[sector] or 0)
            end
        end
        local nms, nm_n = 0, 0
        for sector, entry in pairs(cur.roaming_nm_kills or {}) do
            local n = tonumber(entry.count) or 0
            nm_n = nm_n + n
            nms = nms + n * (roaming_reward[sector] or 0)
        end
        local boxes = 0
        for _, v in pairs(cur.coffers and cur.coffers.sectors or {}) do
            boxes = boxes + (tonumber(v.opened) or 0)
        end
        return {bosses = bosses, boss_n = boss_n, nms = nms, nm_n = nm_n, boxes = boxes * 100, box_n = boxes,
                total = bosses + nms + boxes * 100}
    end

    local function line(label, value, color)
        report_chat('    ' .. rc(('%-16s'):format(label), report_colors.detail) .. rc(value, color or report_colors.total))
    end

    local function apply(live, age)
        local cur = state.current
        if not state.in_sortie then
            report_chat(rc('GalliMeter recalc: you left Sortie before the game answered; nothing changed.', report_colors.muted))
            return
        end
        local total = math.max(live, tonumber(cur.end_total) or 0)
        local elapsed = cur.start_time and format_duration(os.time() - cur.start_time) or '?'
        report_chat(rc('GalliMeter recalc', report_colors.heading) .. rc(' (run in progress, ' .. elapsed .. ')', report_colors.detail))
        line('Game total', comma_value(total) .. (age > 2 and (' (read ' .. age .. 's ago)') or ' (read just now)'))

        if not cur.start_total then
            -- No gallimaufry line with a total yet: the start can only be worked out from now.
            cur.start_total = math.max(total - (cur.gain or 0), 0)
            cur.end_total = total
            line('Run started at', comma_value(cur.start_total) .. ' (worked out now: no total was seen earlier this run)')
            report_chat('    ' .. rc('The run\'s gain stays +' .. comma_value(cur.gain or 0) .. '; from here on it follows the game\'s total.', report_colors.muted))
            update_hud()
            return
        end

        local real = math.max(total - cur.start_total, 0)
        local tracked = tonumber(cur.gain) or 0
        local est = estimate(cur)
        line('Run started at', comma_value(cur.start_total))
        line('Real gain', '+' .. comma_value(real), report_colors.gain)
        local diff = real - tracked
        line('Tracked gain', '+' .. comma_value(tracked) .. (diff == 0 and '  (matches)'
            or ('  -> set to +%s (%s %s)'):format(comma_value(real), comma_value(math.abs(diff)), diff > 0 and 'missed' or 'too many')))
        line('From events', ('at least about +%s: bosses %d (+%s), roaming NMs %d (+%s), boxes %d (+%s at 100 each)'):format(
            comma_value(est.total), est.boss_n, comma_value(est.bosses), est.nm_n, comma_value(est.nms), est.box_n, comma_value(est.boxes)),
            report_colors.detail)
        report_chat('    ' .. rc('Every enemy also gives gallimaufry, so the real gain is usually above the events figure.', report_colors.muted))

        -- Rewards //galli kill added are part of the real figure now, so unkill mustn't take them off.
        local r = state.current.rewards
        if r and next(r.added or {}) then
            r.added = {}
        end
        cur.gain = real
        cur.end_total = total
        update_hud()
    end

    -- (2.2) Corrects a saved run from the game's total, read after leaving Sortie. Gallimaufry
    -- only comes in inside Sortie, so the total then is the run's end total.
    local function apply_saved(value)
        local s = saved
        saved = nil
        local run = s.run
        local start = tonumber(run.start_total)
        -- A total below the last one the game showed this run means some was spent since:
        -- can't tell then. (end_total can be a guess, moved by lines with no total.)
        if not start or value < (s.floor or start) or value < start then
            return
        end
        local real = value - start
        local old = tonumber(run.gain) or 0
        -- A reward //galli kill added for a boss killed before the run's first total was seen
        -- isn't in the game's figure for the run, so it isn't taken back off.
        if real < old and (s.added or 0) > 0 then
            real = math.max(real, math.min(old, real + s.added))
        end
        run.end_total = value
        if real == old then
            save_history()
            return
        end
        run.gain = real
        run.checked_gain = old
        save_history()
        -- The report's name carries the gain, so it's written again under the new one.
        local note = ''
        if s.path then
            os.remove(s.path)
            local ok, rel = pcall(write_run_archive, run, s.key, s.name)
            note = ok and rel and ('  Report: ' .. rel) or ''
        end
        windower.add_to_chat(207, ('GalliMeter: checked the run just saved against the game\'s total: +%s, not +%s (%s %s).%s')
            :format(comma_value(real), comma_value(old), comma_value(math.abs(real - old)),
                real > old and 'missed' or 'counted twice', note))
    end

    function recalc.after_run(run, key, name, path, added)
        starting = nil
        if type(run) ~= 'table' or not tonumber(run.start_total) then
            saved = nil   -- no total was seen this run, so there's nothing to check it against
            return
        end
        saved = {run = run, key = key, name = name, path = path, added = added,
                 floor = tonumber(state.current.last_line_total) or tonumber(run.start_total),
                 give_up = os.clock() + SAVED_GIVE_UP}
    end

    -- (2.2) A run just started with no total yet: ask the game once the zone has loaded, so the
    -- run's start is known (and it can be checked at the end) even if no chat line shows totals.
    function recalc.at_start()
        if state.current.start_total then
            starting = nil
            return
        end
        starting = {give_up = os.clock() + SAVED_GIVE_UP}
    end

    local function apply_start(value)
        starting = nil
        local cur = state.current
        if not state.in_sortie or cur.start_total then
            return
        end
        cur.start_total = math.max(value - (cur.gain or 0), 0)
        cur.end_total = math.max(value, tonumber(cur.end_total) or 0)
        -- A real total, as a chat line's would be: lines after it are checked against it.
        cur.last_line_total = value
        cur.untotaled = 0
        update_hud()
    end

    -- Any Currencies 2 answer (ours, or the main menu's) gives a reading.
    function recalc.on_currency(data)
        local value
        local ok, p = pcall(packets.parse, 'incoming', data)
        if ok and type(p) == 'table' then
            value = tonumber(p['Gallimaufry'])
        end
        if not value and type(data) == 'string' and #data >= 0x94 then
            local b1, b2, b3, b4 = data:byte(0x91, 0x94)
            value = b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
        end
        if not value then
            return
        end
        reading = {value = value, at = os.time()}
        if waiting then
            waiting = nil
            apply(value, 0)
        elseif saved and saved.asked and not state.in_sortie then
            apply_saved(value)
        elseif starting and state.in_sortie then
            apply_start(value)
        end
    end

    function recalc.command()
        if not state.in_sortie then
            report_chat(rc('GalliMeter recalc works on the run in progress, so only in Sortie.', report_colors.muted))
            return
        end
        if waiting then
            report_chat(rc('GalliMeter recalc: still waiting for the game\'s answer...', report_colors.muted))
            return
        end
        local now = os.clock()
        local age = reading and (os.time() - reading.at) or math.huge
        if age <= RECENT then
            apply(reading.value, age)
            return
        end
        if now - last_ask < ASK_EVERY then
            report_chat(rc(('GalliMeter recalc: the game was asked %ds ago; try again in %ds (or open Currencies 2 in the main menu).')
                :format(math.floor(now - last_ask), math.ceil(ASK_EVERY - (now - last_ask))), report_colors.muted))
            return
        end
        local ok = pcall(function()
            packets.inject(packets.new('outgoing', 0x115, {}))
        end)
        if not ok then
            report_chat(rc('GalliMeter recalc: couldn\'t ask the game; open Currencies 2 in the main menu, then //galli recalc.', report_colors.muted))
            return
        end
        last_ask = now
        waiting = now
        report_chat(rc('GalliMeter recalc: asking the game for your gallimaufry total...', report_colors.detail))
    end

    -- From prerender: give up on an answer that doesn't come.
    function recalc.tick()
        if waiting and os.clock() - waiting > ANSWER_WITHIN then
            waiting = nil
            report_chat(rc('GalliMeter recalc: the game didn\'t answer. Open Currencies 2 in the main menu, then //galli recalc.', report_colors.muted))
        end

        -- (2.2) The run just saved (outside Sortie) or just started (inside it): ask once the
        -- zone has loaded. No answer in time, or the wrong place by then: leave things as they are.
        local now = os.clock()
        if saved and (now > saved.give_up or state.in_sortie) then
            saved = nil
        end
        if starting and (now > starting.give_up or not state.in_sortie or state.current.start_total) then
            starting = nil
        end
        local job = saved or starting
        if not job then
            return
        end
        if job.asked then
            if now - job.asked > ANSWER_WITHIN then
                if job == saved then saved = nil else starting = nil end
            end
            return
        end
        if now < (ui.zoning_until or 0) then
            job.due = nil
            return
        end
        job.due = job.due or (now + SAVED_DELAY)
        if now < job.due or waiting then
            return
        end
        local info = windower.ffxi.get_info()
        if not (info and info.logged_in) then
            return
        end
        local ok = pcall(function()
            packets.inject(packets.new('outgoing', 0x115, {}))
        end)
        if not ok then
            saved, starting = nil, nil
            return
        end
        job.asked = now
        last_ask = now
    end
end

--------------------------------------------------------------------------------
-- TEST MODE (0.7)
-- //galli test plays a made-up run in the window so it can be placed, sized and checked without
-- doing Sortie: the run clock counts up, gallimaufry comes in, coffers open, boss fights start,
-- their timers run and they end in kills, roaming NMs die, drops show up with their icons, kills
-- fill in, and the INVENTORY FULL bar comes on for a few seconds. The run is worked out from the
-- clock each second (nothing piles up), loops every 5 minutes, and stops by itself after 10.
-- Your real run, if any, keeps being tracked underneath; only the display is swapped.
--------------------------------------------------------------------------------
do
    local LOOP = 300            -- seconds before the made-up run starts over
    local MAX_RUN = 600         -- test mode stops by itself after this many seconds
    local START_TOTAL = 812400  -- made-up gallimaufry total before the run

    -- Each sector's coffers: how many it has and when (seconds into the run) each is opened.
    -- The status report is "seen" just before the first one opens; unseen sectors show "Box -".
    local BOXES = {
        {'A', 8, {8, 14, 22, 30, 66, 72, 78, 84}},
        {'C', 8, {88, 92, 145, 150}},
        {'E', 4, {160, 165, 170}},
        {'G', 4, {172}},
    }
    -- Boss fights: start and kill time (nil = still fighting when the loop ends).
    local FIGHTS = {
        {sector = 'A', start = 20, stop = 58},
        {sector = 'C', start = 96, stop = 140},
        {sector = 'G', start = 178, stop = 258},
        {sector = 'AM', start = 264, stop = 277},   -- (2.2) Aminon
        {sector = 'H', start = 280, stop = nil},
    }
    local ROAMING = {{'A', 62}, {'E', 168}, {'E', 262}}   -- E twice: it rematerialized
    local DROPS = {
        {'old_case', 61}, {'old_case', 141}, {'octahedrite', 142},
        {'rakaznar_sapphire', 259}, {'eikondrite', 260}, {'old_case_plus1', 263},
    }
    -- Party: name (nil = you) and job, for the party list in reports.
    local PARTY = {
        {nil, 'SAM/WAR'},
        {'Kanta', 'DRK/SAM'},
        {'Mireya', 'COR/NIN'},
        {'Tolli', 'GEO/RDM'},
        {'Sarai', 'WHM/SCH'},
    }
    local INVENTORY_FULL_FROM, INVENTORY_FULL_UNTIL = 200, 214
    local GAIN_PER_BOX, GAIN_PER_BOSS, GAIN_PER_MYSTERY = 150, 2500, 1200

    -- Each roaming NM's base reward, from the table GalliMeter uses to spot their kills.
    local roaming_reward = {}
    for amount, sector in pairs(roaming_nm_sector_by_gallimaufry) do
        roaming_reward[sector] = amount
    end

    local cached_at, cached_run = nil, nil

    -- The made-up run as it stands t seconds in, shaped exactly like state.current.
    local function run_at(t, now)
        local me = state.player_name or 'You'
        local run = {
            start_time = now - t,
            start_total = START_TOTAL,
            gain = 0,
            drops = new_drop_counts(),
            coffers = new_coffers_state(),
            boss_kills = new_boss_kills_state(),
            party = {},
            boss_encounters = {},
            roaming_nm_kills = {},
            timeline = {},
        }
        for _, p in ipairs(PARTY) do
            run.party[p[1] or me] = p[2]
        end

        for _, b in ipairs(BOXES) do
            local opened = 0
            for _, at in ipairs(b[3]) do
                if t >= at then opened = opened + 1 end
            end
            if t >= b[3][1] - 3 then
                run.coffers.sectors[b[1]] = {opened = opened, total = b[2]}
            end
            run.gain = run.gain + opened * GAIN_PER_BOX
        end

        local mystery = run.coffers.mystery
        mystery.top = {opened = t >= 90 and 1 or 0, total = t >= 70 and 1 or 0}
        mystery.basement = {opened = t >= 230 and 1 or 0, total = t >= 155 and 1 or 0}
        run.gain = run.gain + (mystery.top.opened + mystery.basement.opened) * GAIN_PER_MYSTERY

        local events = {}
        for _, f in ipairs(FIGHTS) do
            if t >= f.start then
                local killed = f.stop ~= nil and t >= f.stop
                local enc = {
                    boss_name = major_boss_by_sector[f.sector],
                    start_time = run.start_time + f.start,
                    end_time = killed and (run.start_time + f.stop) or nil,
                }
                run.boss_encounters[f.sector] = enc
                if killed then
                    run.boss_kills[f.sector] = true
                    run.gain = run.gain + GAIN_PER_BOSS
                    events[#events + 1] = {kind = 'boss', sector = f.sector, name = enc.boss_name, elapsed = f.stop}
                end
            end
        end

        for _, r in ipairs(ROAMING) do
            local sector, at = r[1], r[2]
            if t >= at then
                local entry = run.roaming_nm_kills[sector]
                if not entry then
                    entry = {name = roaming_nm_by_sector[sector], count = 0}
                    run.roaming_nm_kills[sector] = entry
                end
                entry.count = entry.count + 1
                run.gain = run.gain + (roaming_reward[sector] or 300)
                events[#events + 1] = {kind = 'roaming_nm', sector = sector, name = entry.name, elapsed = at}
            end
        end

        for _, d in ipairs(DROPS) do
            if t >= d[2] then
                run.drops[d[1]] = run.drops[d[1]] + 1
            end
        end

        table.sort(events, function(a, b) return a.elapsed < b.elapsed end)
        run.timeline = events
        run.end_total = START_TOTAL + run.gain
        return run
    end

    -- The made-up run right now (worked out once per second).
    function test.run()
        local now = os.time()
        if cached_at ~= now then
            local t = (now - (test.started or now)) % LOOP
            cached_run = run_at(t, now)
            cached_at = now
            test.inventory_full = t >= INVENTORY_FULL_FROM and t < INVENTORY_FULL_UNTIL
        end
        return cached_run
    end

    function test.start()
        test.active = true
        test.started = os.time()
        test.stop_at = os.clock() + MAX_RUN
        test.last_second = nil
        cached_at = nil
        state.hud_preview = false
        update_hud()
        hud:show()
        windower.add_to_chat(207, 'GalliMeter test: showing a made-up run (it loops every 5 minutes). '
            .. '//galli test again stops it; it stops by itself after 10 minutes.')
        if state.in_sortie then
            windower.add_to_chat(207, 'GalliMeter test: your real run is still being tracked; it comes back when the test stops.')
        end
    end

    function test.stop(reason)
        if not test.active then return end
        test.active = false
        test.inventory_full = false
        cached_at, cached_run = nil, nil
        update_hud()
        if not state.in_sortie and not state.inventory_full then
            hud:hide()
        end
        windower.add_to_chat(207, 'GalliMeter test stopped' .. (reason and (' ' .. reason) or '') .. '.')
    end

    -- From prerender: once a second, redraw (the text box needs it; the nui window refreshes
    -- itself too), and stop after 10 minutes.
    function test.tick()
        if not test.active then return end
        if os.clock() >= (test.stop_at or 0) then
            test.stop('by itself after 10 minutes')
            return
        end
        local now = os.time()
        if test.last_second ~= now then
            test.last_second = now
            update_hud()
        end
    end
end

--------------------------------------------------------------------------------
-- HUD DRAGGING
-- Move mode and saving the HUD position after it stops moving.
--------------------------------------------------------------------------------
local function set_move_mode(enabled, persist)
    settings.hud.flags.draggable = enabled and true or false
    hud:draggable(settings.hud.flags.draggable)

    if persist then
        config.save(settings)
    end
end

local function mark_hud_moved()
    state.hud_drag.dirty = true
    state.hud_drag.last_move_time = os.clock()
end

local function maybe_save_hud_position()
    if not state.hud_drag.dirty then
        return
    end

    local delay = tonumber(settings.position_save_delay) or 2.0
    if (os.clock() - state.hud_drag.last_move_time) < delay then
        return
    end

    local x, y = hud:pos()
    settings.hud.pos.x = math.floor((x or 0) + 0.5)
    settings.hud.pos.y = math.floor((y or 0) + 0.5)
    config.save(settings)
    state.hud_drag.dirty = false
end

--------------------------------------------------------------------------------
-- PERIODIC CHECKS
-- Called every frame from prerender but throttled: live total check, inventory-full
-- warning, party/pet refresh and the delayed log import.
--------------------------------------------------------------------------------
local function reconcile_live_gallimaufry_total()
    if not state.in_sortie then
        return false
    end

    local live_total = get_live_gallimaufry_total()
    if not live_total or live_total <= 0 then
        return false
    end

    state.total_validation.last_total = live_total

    if not state.current.start_total then
        state.current.start_total = math.max(live_total - (state.current.gain or 0), 0)
        state.current.end_total = live_total
        update_hud()
        return true
    end

    if state.current.end_total and live_total <= state.current.end_total then
        return false
    end

    state.current.end_total = live_total
    local calculated_gain = math.max(live_total - state.current.start_total, 0)
    local missing_gain = math.max(calculated_gain - (state.current.gain or 0), 0)

    if calculated_gain > (state.current.gain or 0) then
        state.current.gain = calculated_gain
        update_hud()
        if settings.auto_show then
            hud:show()
        end
        if missing_gain > 0 then
            windower.add_to_chat(207, ('Validated live total and recovered missing gallimaufry: +%s.'):format(comma_value(missing_gain)))
        end
        return true
    end

    update_hud()
    return true
end

local function is_inventory_full()
    if state.inventory_full_test then
        return true
    end

    local ok, bag = pcall(windower.ffxi.get_bag_info, 0)
    if not ok or type(bag) ~= 'table' or not bag.enabled then
        return false
    end

    local max = tonumber(bag.max) or 0
    local count = tonumber(bag.count) or 0
    return max > 0 and count >= max
end

-- Forces the HUD visible with a warning when inventory is full, even outside a sortie.
local function refresh_inventory_full_state()
    local full = is_inventory_full()
    if full == state.inventory_full then
        return
    end

    state.inventory_full = full
    update_hud()

    if full then
        hud:show()
    elseif not state.in_sortie then
        hud:hide()
    end
end

local function maybe_check_inventory_full()
    local interval = 2.0
    local now = os.clock()
    if (now - (state.inventory_check.last_check_time or 0)) < interval then
        return
    end

    state.inventory_check.last_check_time = now
    refresh_inventory_full_state()
end

local function maybe_validate_live_gallimaufry_total()
    if not state.in_sortie then
        return
    end

    local interval = tonumber(settings.total_validate_interval) or 5.0
    if interval <= 0 then
        return
    end

    local now = os.clock()
    if (now - (state.total_validation.last_check_time or 0)) < interval then
        return
    end

    state.total_validation.last_check_time = now
    reconcile_live_gallimaufry_total()
    snapshot_party_roster()
    -- Refreshes the HUD periodically so the in-progress fight's time keeps ticking.
    update_hud()
end

local function maybe_run_pending_import()
    local pending = state.pending_import
    if type(pending) ~= 'table' then
        return
    end

    if os.clock() < (tonumber(pending.execute_at) or 0) then
        return
    end

    state.pending_import = nil

    local t0 = os.clock()
    local ok, summary = import_history_from_logs(pending.target, pending.import_all)
    if not ok then
        windower.add_to_chat(123, summary)
        return
    end

    windower.add_to_chat(207, summary)
    windower.add_to_chat(207, ('Import completed in %.2f seconds.'):format(os.clock() - t0))
end

--------------------------------------------------------------------------------
-- RUN LIFECYCLE
-- Starting a run on entering Sortie, finalizing it (history and report file) on
-- leaving, and watching zone changes.
--------------------------------------------------------------------------------
local function start_run()
    local info = windower.ffxi.get_info()
    local player = windower.ffxi.get_player()
    state.current.char_name = (player and player.name) or state.player_name
    state.current.char_key = normalize_char_key(state.current.char_name)
    state.current.no_join = nil
    state.current.start_time = os.time()
    state.current.zone_id = info and info.zone or nil
    state.current.start_total = nil
    state.current.end_total = nil
    state.current.last_line_total = nil
    state.current.untotaled = nil
    state.current.gain = 0
    state.current.drops = new_drop_counts()
    state.current.coffers = new_coffers_state()
    state.current.boss_kills = new_boss_kills_state()
    state.current.party = new_party_state()
    state.current.boss_encounters = new_boss_encounters_state()
    state.current.roaming_nm_kills = new_roaming_nm_kills_state()
    state.current.timeline = {}
    state.current.rewards = new_rewards_state()
    state.total_validation.last_check_time = 0
    state.total_validation.last_total = nil
    -- (1.2) A fresh run replaces any kept one (carry-over already continued or filed it).
    carry.clear(state.current.char_key)
    update_hud()
    reconcile_live_gallimaufry_total()
    snapshot_party_roster()
end

-- Saves the current run to history and as a report file. ended_at (1.2) is when it ended, for a
-- kept run filed later; otherwise now.
local function finalize_run(reason, ended_at)
    if state.current.gain <= 0 and not has_any_drops(state.current.drops) and not has_any_coffer_activity(state.current.coffers) and not has_any_boss_kills(state.current.boss_kills) and not has_any_boss_encounters(state.current.boss_encounters) and not has_any_roaming_nm_kills(state.current.roaming_nm_kills) then
        return
    end

    if state.current.start_total and state.current.end_total and state.current.end_total > state.current.start_total then
        local true_gain = state.current.end_total - state.current.start_total
        if true_gain > state.current.gain then
            state.current.gain = true_gain
        end
    end

    local ended = tonumber(ended_at) or os.time()
    local run = {
        timestamp = ended,
        start_time = state.current.start_time,
        duration = state.current.start_time and math.max(ended - state.current.start_time, 0) or nil,
        gain = state.current.gain,
        start_total = state.current.start_total,
        end_total = state.current.end_total,
        zone = get_zone_name(state.current.zone_id),
        drops = copy_drop_counts(state.current.drops),
        coffers = copy_coffers(state.current.coffers),
        boss_kills = copy_boss_kills(state.current.boss_kills),
        party = copy_party_state(state.current.party),
        boss_encounters = copy_boss_encounters(state.current.boss_encounters),
        roaming_nm_kills = copy_roaming_nm_kills(state.current.roaming_nm_kills),
        timeline = copy_timeline(state.current.timeline),
        reason = reason or 'zone leave',
        -- (1.4) set when a kept run was filed because you'd left Sortie: never joined to a later run
        no_join = state.current.no_join or nil,
    }

    local runs, char_key = get_runs_for_char(state.current.char_key)
    table.insert(runs, 1, run)
    cap_runs(runs)

    save_history()
    -- (1.2) The run is filed, so it mustn't be continued or filed again later.
    carry.clear(char_key)

    -- Also write a permanent, readable report for this run to data/runs/<character>/.
    -- Unlike history.lua (capped at max_history), these files are never trimmed.
    local archive_ok, archive_path, archive_full = pcall(write_run_archive, run, char_key, state.current.char_name)
    if archive_ok and archive_path then
        windower.add_to_chat(207, ('Run saved: +%s gallimaufry. Report: %s  (//galli view to read it)'):format(
            comma_value(run.gain), archive_path))
    else
        windower.add_to_chat(207, ('Run saved: +%s gallimaufry.'):format(comma_value(run.gain)))
        windower.add_to_chat(123, 'Could not write the run report file: ' .. tostring(archive_path))
    end

    -- (2.2) A run that ended by leaving Sortie is checked against the game's own total once the
    -- next zone has loaded, and corrected (history and report) if the two differ.
    if reason == 'zone leave' then
        local added = 0
        for sector in pairs(state.current.rewards and state.current.rewards.added or {}) do
            added = added + (boss_gallimaufry_by_sector[sector] or 0)
        end
        recalc.after_run(run, char_key, state.current.char_name, archive_ok and archive_full or nil, added)
    end

end

local function show_if_needed()
    if settings.auto_show then
        hud:show()
    end
end

--------------------------------------------------------------------------------
-- RUN CARRY-OVER (1.2)
-- A reload (or a crash) in the middle of a run used to end it: the part before was saved as
-- one run and a new, empty one started. Now the run in progress is kept in
-- data/inprogress_<character>.lua (written at unload and every 30 seconds during a run), and:
--   * entering Sortie with a kept run under 30 minutes old (10 before 1.4) continues it: same start time,
--     coffers, kills, drops and gain. Gallimaufry gained in the gap is recovered from the
--     running total on the next gain line; coffers opened or kills during the gap aren't seen;
--   * anything older, or found while you're not in Sortie, is filed as a finished run, timed to
--     when it was kept. So nothing is ever lost, at worst it's filed as before 1.2.
-- The file is removed whenever a run is filed or a new one starts.
--------------------------------------------------------------------------------
do
    local RESUME_WITHIN = 1800    -- a kept run older than this (seconds) isn't continued (1.4: was 600)
    local JOIN_WITHIN = 1800      -- (1.4) a run unloaded less than this before a new one starts is joined to it
    local MAX_RUN_AGE = 7200      -- nor one that started longer ago than this
    local AUTOSAVE_EVERY = 30     -- seconds between saves during a run

    local function path_for(key)
        return data_dir .. 'inprogress_' .. (key or 'unknown') .. '.lua'
    end

    local function has_content(cur)
        return (tonumber(cur.gain) or 0) > 0 or has_any_drops(cur.drops)
            or has_any_coffer_activity(cur.coffers) or has_any_boss_kills(cur.boss_kills)
            or has_any_boss_encounters(cur.boss_encounters) or has_any_roaming_nm_kills(cur.roaming_nm_kills)
    end

    -- A clean copy of a run, shaped like state.current (used both to write and to read back).
    local function copy_run(run)
        return {
            char_key = run.char_key,
            char_name = run.char_name,
            start_time = tonumber(run.start_time),
            zone_id = tonumber(run.zone_id),
            start_total = tonumber(run.start_total),
            end_total = tonumber(run.end_total),
            last_line_total = tonumber(run.last_line_total),
            untotaled = tonumber(run.untotaled),
            gain = tonumber(run.gain) or 0,
            drops = copy_drop_counts(run.drops),
            coffers = copy_coffers(run.coffers),
            boss_kills = copy_boss_kills(run.boss_kills),
            party = copy_party_state(run.party),
            boss_encounters = copy_boss_encounters(run.boss_encounters),
            roaming_nm_kills = copy_roaming_nm_kills(run.roaming_nm_kills),
            timeline = copy_timeline(run.timeline),
            rewards = copy_rewards(run.rewards),
        }
    end

    local function read(key)
        local path = path_for(key)
        if not file_exists(path) then
            return nil
        end
        local ok, data = pcall(dofile, path)
        if ok and type(data) == 'table' and type(data.run) == 'table' then
            return data
        end
        windower.add_to_chat(123, 'GalliMeter: couldn\'t read the kept run in ' .. path .. '; ignoring it.')
        os.remove(path)
        return nil
    end

    -- Keeps the run in progress. Returns true if there was something to keep. (2.2) why: 'unload'
    -- (the addon unloading or reloading), 'logout' (logged out or disconnected) or 'autosave'
    -- (the 30-second save; found later, it means the game closed without either).
    function carry.save(why)
        if not state.in_sortie or not has_content(state.current) then
            return false
        end
        local data = {version = 1, saved_at = os.time(), kept = why or 'autosave', run = copy_run(state.current)}
        local f = io.open(path_for(state.current.char_key), 'w')
        if not f then
            return false
        end
        f:write('return ', serialize_lua(data, 0), '\n')
        f:close()
        return true
    end

    function carry.clear(key)
        os.remove(path_for(key))
    end

    -- Files a kept run as finished, timed to when it was kept.
    local function file_kept(key, data, left_sortie)
        local live = state.current
        state.current = copy_run(data.run)
        state.current.char_key = state.current.char_key or key
        state.current.no_join = left_sortie or nil
        -- (2.2) How it ended: a reload ('unload', which a later run can be joined to), a logout,
        -- or the game closing (the last 30-second save is all there is).
        local how = (data.kept == 'logout' and 'logout') or (data.kept == 'autosave' and 'game closed') or 'unload'
        local ok, err = pcall(finalize_run, how, tonumber(data.saved_at))
        state.current = live
        carry.clear(key)
        if not ok then
            windower.add_to_chat(123, 'GalliMeter: couldn\'t file the kept run: ' .. tostring(err))
        end
    end

    -- Entering Sortie: continue the kept run if it's recent. Returns true if it did.
    function carry.resume()
        local player = windower.ffxi.get_player()
        local name = (player and player.name) or state.player_name
        local key = normalize_char_key(name)
        local data = key and read(key)
        if not data then
            return false
        end

        local now = os.time()
        if now - (tonumber(data.saved_at) or 0) > RESUME_WITHIN
            or now - (tonumber(data.run.start_time) or 0) > MAX_RUN_AGE then
            file_kept(key, data)
            return false
        end

        state.current = copy_run(data.run)
        state.current.char_key, state.current.char_name = key, name
        state.total_validation.last_check_time = 0
        state.total_validation.last_total = nil
        carry.clear(key)
        carry.waiting = nil
        local before = (data.kept == 'logout' and 'you logged out')
            or (data.kept == 'autosave' and 'the game closed') or 'the reload'
        windower.add_to_chat(207, ('GalliMeter: picked up your run from before %s (%s in, +%s gallimaufry so far).')
            :format(before, format_duration(now - (state.current.start_time or now)), comma_value(state.current.gain)))
        update_hud()
        reconcile_live_gallimaufry_total()
        snapshot_party_roster()
        return true
    end

    -- A run kept by a logout or a closed game that can still be continued: the next zone-in to
    -- Sortie may be the same run (a disconnect can put you back outside).
    local function still_waiting(data)
        local now = os.time()
        return (data.kept == 'logout' or data.kept == 'autosave')
            and now - (tonumber(data.saved_at) or 0) <= RESUME_WITHIN
            and now - (tonumber(data.run.start_time) or 0) <= MAX_RUN_AGE
    end

    -- Loaded or logged in outside Sortie: a kept run can't be continued, so file it. (2.2) Unless
    -- it was kept by a logout or a closed game less than 30 minutes ago: then it waits, and
    -- carries on if you go back into Sortie in time (it's filed once it's too old).
    function carry.check()
        if state.in_sortie then
            return
        end
        local player = windower.ffxi.get_player()
        local key = player and normalize_char_key(player.name)
        local data = key and read(key)
        if not data then
            carry.waiting = nil
            return
        end
        if still_waiting(data) then
            if carry.waiting ~= key then
                local left = RESUME_WITHIN - (os.time() - (tonumber(data.saved_at) or 0))
                windower.add_to_chat(207, ('GalliMeter: your run from before %s (+%s) is kept; it carries on if you go back into Sortie within %s.')
                    :format(data.kept == 'logout' and 'you logged out' or 'the game closed',
                        comma_value(tonumber(data.run.gain) or 0), format_duration(math.max(left, 60))))
            end
            carry.waiting = key
            carry.next_wait_check = os.clock() + 60
            return
        end
        carry.waiting = nil
        file_kept(key, data, true)
    end

    -- From prerender: keep the run every 30 seconds, so a crash loses at most that much.
    -- (2.2) Outside Sortie, a waiting run is filed once a minute's check finds it too old.
    function carry.tick()
        if not state.in_sortie then
            if carry.waiting and os.clock() >= (carry.next_wait_check or 0) then
                carry.next_wait_check = os.clock() + 60
                if state.player_name then
                    carry.check()
                end
            end
            return
        end
        local now = os.clock()
        if now < (carry.next_save or 0) then
            return
        end
        carry.next_save = now + AUTOSAVE_EVERY
        carry.save('autosave')
    end

    ----------------------------------------------------------------------------
    -- (1.4) Joining a run split by a reload. If the run just started (or continued) in Sortie
    -- follows a saved run that ended because GalliMeter was unloaded, less than 30 minutes
    -- before, the two are one Sortie run: the saved part is taken back out of history (with its
    -- report file) and added to the current run. That also covers a split made by a version
    -- before 1.2. A run filed because you'd already left Sortie (no_join) is never joined.
    ----------------------------------------------------------------------------
    local function remove_report_file(key, run)
        local stamp = os.date('%Y-%m-%d_%H-%M-%S', run.start_time or run.timestamp or 0)
        local base = runs_dir .. (key or 'unknown') .. '/' .. ('%s_gain-%d'):format(stamp, math.max(math.floor(tonumber(run.gain) or 0), 0))
        if os.remove(base .. '.txt') then
            return
        end
        for n = 2, 9 do
            if os.remove(('%s_%d.txt'):format(base, n)) then
                return
            end
        end
    end

    function carry.join_previous()
        if not state.in_sortie then
            return
        end
        local cur = state.current
        local runs, key = get_runs_for_char(cur.char_key)
        local older = runs[1]
        if type(older) ~= 'table' or older.reason ~= 'unload' or older.no_join then
            return
        end
        local ended = tonumber(older.timestamp) or 0
        local started = tonumber(cur.start_time) or os.time()
        if started - ended > JOIN_WITHIN or started < ended - 60 then
            return
        end

        local base_start = tonumber(older.start_time) or ended
        local offset = math.max(started - base_start, 0)

        -- Gain: both parts, plus anything gained in the gap once a running total shows it.
        cur.gain = (tonumber(older.gain) or 0) + (tonumber(cur.gain) or 0)
        if older.start_total then
            cur.start_total = tonumber(older.start_total)
            if cur.end_total then
                cur.gain = math.max(cur.gain, cur.end_total - cur.start_total)
            else
                cur.end_total = tonumber(older.end_total)
            end
        end
        cur.start_time = base_start
        cur.zone_id = cur.zone_id or older.zone_id

        local drops = copy_drop_counts(older.drops)
        for _, k in ipairs(tracked_drop_order) do
            cur.drops[k] = (tonumber(cur.drops[k]) or 0) + (tonumber(drops[k]) or 0)
        end

        -- Coffer status reports are running counts for the whole run, so the higher one wins.
        merge_coffers_in_place(cur.coffers, copy_coffers(older.coffers))

        local kills = copy_boss_kills(older.boss_kills)
        for _, sector in ipairs(boss_key_order) do
            cur.boss_kills[sector] = cur.boss_kills[sector] or kills[sector]
        end
        for sector, enc in pairs(copy_boss_encounters(older.boss_encounters)) do
            if not cur.boss_encounters[sector] then
                cur.boss_encounters[sector] = enc
            end
        end
        for name, job in pairs(copy_party_state(older.party)) do
            if not cur.party[name] or cur.party[name] == '?' then
                cur.party[name] = job
            end
        end
        for sector, entry in pairs(copy_roaming_nm_kills(older.roaming_nm_kills)) do
            local mine = cur.roaming_nm_kills[sector]
            if mine then
                mine.count = (tonumber(mine.count) or 0) + (tonumber(entry.count) or 0)
            else
                cur.roaming_nm_kills[sector] = entry
            end
        end

        -- Kill times: the earlier part's, then this part's moved to the joined run's start.
        local timeline = copy_timeline(older.timeline)
        for _, e in ipairs(cur.timeline or {}) do
            local moved = {}
            for k, v in pairs(e) do moved[k] = v end
            moved.elapsed = (tonumber(e.elapsed) or 0) + offset
            timeline[#timeline + 1] = moved
        end
        cur.timeline = timeline

        table.remove(runs, 1)
        remove_report_file(key, older)
        save_history()
        windower.add_to_chat(207, ('GalliMeter: joined this run with the part saved at %s when GalliMeter was reloaded (+%s); they count as one run.')
            :format(os.date('%H:%M', ended), comma_value(older.gain or 0)))
        update_hud()
    end
end

local function enter_sortie()
    state.in_sortie = true
    -- (1.2) Continue a run kept across a reload; otherwise start a new one.
    if not carry.resume() then
        start_run()
    end
    -- (1.4) And if the run before it was cut off by a reload, join the two.
    carry.join_previous()
    -- (2.2) No total seen yet for this run: read it from the game once the zone has loaded.
    recalc.at_start()
    show_if_needed()
end

local function leave_sortie()
    if state.in_sortie then
        finalize_run('zone leave')
    end
    state.in_sortie = false
    -- Keep the HUD up if the inventory-full warning is active; it only refreshes on state change.
    if not state.inventory_full then
        hud:hide()
    end
end

local function refresh_zone_state()
    local info = windower.ffxi.get_info()
    if not info or not info.zone then return end

    local now_in_sortie = sortie_zones:contains(info.zone)

    if now_in_sortie and not state.in_sortie then
        enter_sortie()
    elseif not now_in_sortie and state.in_sortie then
        leave_sortie()
    end
end

--------------------------------------------------------------------------------
-- RUN REPORTS
-- Boss fight times and the //galli report chat output for the current or saved runs.
--------------------------------------------------------------------------------
local function party_summary_string(party)
    if not has_any_party(party) then
        return nil
    end

    local names = {}
    for name in pairs(party) do
        names[#names + 1] = name
    end
    table.sort(names)

    local parts = {}
    for _, name in ipairs(names) do
        local job = party[name]
        parts[#parts + 1] = (job and job ~= '?') and (name .. '(' .. job .. ')') or name
    end

    return table.concat(parts, ', ')
end

-- One line per boss fight, in the order they were fought:
--   "A (Ghatjot) 11:58:02-11:59:47 | 1m 45s", "G (Triboulex) 12:03:45- | not killed",
--   or "C (Skomora) killed 12:02:29" when the fight's start wasn't seen.
-- Damage tables in history from before 0.8 are ignored.
local function boss_encounter_report_lines(encounters)
    local lines = {}
    if not has_any_boss_encounters(encounters) then
        return lines
    end

    local ordered = {}
    for sector, enc in pairs(encounters) do
        if type(enc) == 'table' and (enc.start_time or enc.end_time) then
            ordered[#ordered + 1] = {sector = sector, enc = enc}
        end
    end
    table.sort(ordered, function(a, b)
        return (a.enc.start_time or a.enc.end_time) < (b.enc.start_time or b.enc.end_time)
    end)

    for _, item in ipairs(ordered) do
        local sector, enc = item.sector, item.enc
        local name = sector == 'AM' and 'Aminon' or (sector .. ' (' .. (enc.boss_name or major_boss_by_sector[sector] or '?') .. ')')
        if not enc.start_time then
            lines[#lines + 1] = name .. ' killed ' .. os.date('%H:%M:%S', enc.end_time)
        elseif not enc.end_time then
            lines[#lines + 1] = name .. ' ' .. os.date('%H:%M:%S', enc.start_time) .. '- | not killed'
        else
            lines[#lines + 1] = name .. ' ' .. os.date('%H:%M:%S', enc.start_time) .. '-'
                .. os.date('%H:%M:%S', enc.end_time) .. ' | ' .. format_duration(math.max(enc.end_time - enc.start_time, 0))
        end
    end

    return lines
end

local function print_run_line_detail(index, run)
    local when = run.timestamp and os.date('%Y-%m-%d', run.timestamp) or 'unknown'
    local duration = run.duration and format_duration(run.duration) or 'n/a'
    local msg = '#' .. rc(index, report_colors.heading)
        .. ' ' .. rc(when, report_colors.heading)
        .. ' | +' .. rc(comma_value(run.gain or 0), report_colors.gain)
        .. ' | ' .. rc(duration, report_colors.detail)
    report_chat(msg)

    local party = party_summary_string(run.party)
    if party then
        report_chat('    ' .. rc('Party: ' .. party, report_colors.detail))
    end

    local drops = drop_summary_string(run.drops)
    if drops then
        report_chat('    ' .. rc(drops, report_colors.total))
    end

    local bosses = boss_kills_summary_string(run.boss_kills, true)
    if bosses then
        report_chat('    ' .. rc('Bosses: ' .. bosses, report_colors.accent))
    end

    local roaming = roaming_nm_kills_summary_string(run.roaming_nm_kills)
    if roaming then
        report_chat('    ' .. rc('Roaming NMs: ' .. roaming, report_colors.accent))
    end

    for _, line in ipairs(boss_encounter_report_lines(run.boss_encounters)) do
        report_chat('    ' .. rc(line, report_colors.accent))
    end

    local timeline_lines = timeline_report_lines(run.timeline)
    if #timeline_lines > 0 then
        report_chat('    ' .. rc('Timeline:', report_colors.detail))
        for _, line in ipairs(timeline_lines) do
            report_chat('    ' .. rc(line, report_colors.accent))
        end
    end

    local top = coffer_group_string(run.coffers, {'A', 'B', 'C', 'D'})
    local bottom = coffer_group_string(run.coffers, {'E', 'F', 'G', 'H'})
    if top then
        report_chat('    ' .. rc(top, report_colors.accent))
    end
    if bottom then
        report_chat('    ' .. rc(bottom, report_colors.accent))
    end
end

local function print_run_line_compact(index, run)
    local msg = '#' .. rc(index, report_colors.heading)
        .. ' +' .. rc(comma_value(run.gain or 0), report_colors.gain)
    report_chat(msg)
end

local function show_current_run_report(detail_mode)
    if not state.in_sortie then
        return false
    end

    if detail_mode then
        local elapsed = state.current.start_time and math.max(os.time() - state.current.start_time, 0) or 0
        local duration = ('%dm %02ds'):format(math.floor(elapsed / 60), elapsed % 60)
        local current_total = state.current.end_total and comma_value(state.current.end_total) or '---'
        local msg = rc('Current Run', report_colors.heading)
            .. ' | +' .. rc(comma_value(state.current.gain or 0), report_colors.gain)
            .. ' | total ' .. rc(current_total, report_colors.total)
            .. ' | dur ' .. rc(duration, report_colors.detail)
        report_chat(msg)

        local party = party_summary_string(state.current.party)
        if party then
            report_chat('    ' .. rc('Party: ' .. party, report_colors.detail))
        end

        local drops = drop_summary_string(state.current.drops)
        if drops then
            report_chat('    ' .. rc(drops, report_colors.total))
        end

        local bosses = boss_kills_summary_string(state.current.boss_kills, true)
        if bosses then
            report_chat('    ' .. rc('Bosses: ' .. bosses, report_colors.accent))
        end

        local roaming = roaming_nm_kills_summary_string(state.current.roaming_nm_kills)
        if roaming then
            report_chat('    ' .. rc('Roaming NMs: ' .. roaming, report_colors.accent))
        end

        for _, line in ipairs(boss_encounter_report_lines(state.current.boss_encounters)) do
            report_chat('    ' .. rc(line, report_colors.accent))
        end

        local timeline_lines = timeline_report_lines(state.current.timeline)
        if #timeline_lines > 0 then
            report_chat('    ' .. rc('Timeline:', report_colors.detail))
            for _, line in ipairs(timeline_lines) do
                report_chat('    ' .. rc(line, report_colors.accent))
            end
        end

        local top = coffer_group_string(state.current.coffers, {'A', 'B', 'C', 'D'})
        local bottom = coffer_group_string(state.current.coffers, {'E', 'F', 'G', 'H'})
        if top then
            report_chat('    ' .. rc(top, report_colors.accent))
        end
        if bottom then
            report_chat('    ' .. rc(bottom, report_colors.accent))
        end
    else
        report_chat(rc('Current Run', report_colors.heading)
            .. ' +' .. rc(comma_value(state.current.gain or 0), report_colors.gain))
    end

    return true
end

-- //galli splits [n] (1.1): the kill times of a run in chat, one line each with the time since
-- the run started, and for bosses how long the fight took. No number: the run in progress (the
-- test run while //galli test is on), else your last saved run. n: saved run n, numbered as in
-- //galli report (1 = newest).
local function show_splits(arg)
    local run, title
    local n = tonumber(arg)
    if not n and test.active then
        run, title = test.run(), 'Splits for the test run'
    elseif not n and state.in_sortie then
        run, title = state.current, 'Splits for the run in progress'
    else
        local runs = get_active_runs()
        n = math.floor(n or 1)
        run = runs[n]
        if not run then
            report_chat(rc(#runs == 0 and 'No runs saved yet.'
                or ('There is no saved run %d (you have %d).'):format(n, #runs), report_colors.muted))
            return
        end
        title = ('Splits for saved run #%d (%s)'):format(n,
            run.timestamp and os.date('%Y-%m-%d %H:%M', run.timestamp) or 'unknown date')
    end

    local timeline = type(run.timeline) == 'table' and run.timeline or {}
    report_chat(rc(title, report_colors.heading))
    if #timeline == 0 then
        report_chat('    ' .. rc('No boss or roaming NM kills yet.', report_colors.muted))
        return
    end

    local encounters = type(run.boss_encounters) == 'table' and run.boss_encounters or {}
    for _, e in ipairs(timeline) do
        local is_boss = e.kind == 'boss'
        local line = format_duration(e.elapsed) .. '  ' .. (e.sector == 'AM' and 'Aminon'
            or ((e.sector or '?') .. ' ' .. (e.name or '?')))
        if is_boss then
            local enc = encounters[e.sector]
            if type(enc) == 'table' and enc.start_time and enc.end_time then
                line = line .. '  (fight ' .. format_duration(math.max(enc.end_time - enc.start_time, 0)) .. ')'
            end
            if e.manual then
                line = line .. '  (marked by hand)'
            end
        else
            line = line .. '  (roaming NM)'
        end
        report_chat('    ' .. rc(line, is_boss and report_colors.accent or report_colors.detail))
    end
end

local function show_report(count, detail_mode)
    if show_current_run_report(detail_mode) then
        return
    end

    local runs = get_active_runs()
    if #runs == 0 then
        report_chat(rc('No runs saved yet.', report_colors.muted))
        return
    end

    local n = math.max(1, math.min(tonumber(count) or 1, #runs))
    local who = state.player_name or 'active character'
    report_chat(rc(('Showing %d of %d saved runs for '):format(n, #runs), report_colors.detail)
        .. rc(who, report_colors.heading)
        .. rc('.', report_colors.detail))

    local total = 0
    for i = 1, n do
        local run = runs[i]
        total = total + (run.gain or 0)
        if detail_mode then
            print_run_line_detail(i, run)
        else
            print_run_line_compact(i, run)
        end
    end

    local avg = math.floor(total / n)
    report_chat(rc('Total +', report_colors.detail) .. rc(comma_value(total), report_colors.total)
        .. rc(', Avg +', report_colors.detail) .. rc(comma_value(avg), report_colors.total))
end

--------------------------------------------------------------------------------
-- MILESTONES, AVERAGES AND TIMELINE ETA
-- 7-day average shown on the HUD and the //galli timeline estimate.
--------------------------------------------------------------------------------
local function get_sorted_milestones()
    local list = {}
    if type(settings.milestones) == 'table' then
        for _, v in ipairs(settings.milestones) do
            local n = tonumber(v)
            if n and n > 0 then
                list[#list + 1] = math.floor(n)
            end
        end
    end
    table.sort(list)
    return list
end

local function get_current_total_value()
    if state.current.end_total and state.current.end_total > 0 then
        return state.current.end_total
    end
    local runs = get_active_runs()
    if runs[1] and runs[1].end_total then
        return tonumber(runs[1].end_total)
    end
    return nil
end

-- Estimates a daily gain rate using only recent run history (all-time averages skew
-- estimates when playtime or drop rates have changed over time). The window expands
-- automatically if there isn't yet enough recent data to produce a stable estimate.
local function compute_recent_average_gain(runs, window_days, min_days)
    window_days = tonumber(window_days) or 14
    min_days = tonumber(min_days) or 3

    if type(runs) ~= 'table' or #runs == 0 then
        return 0, 0
    end

    local now = os.time()
    local today = os.date('*t', now)
    local today_start = os.time({
        year = today.year,
        month = today.month,
        day = today.day,
        hour = 0,
        min = 0,
        sec = 0,
    })

    local function daily_totals_within(days)
        local cutoff = today_start - ((days - 1) * 86400)
        local totals = {}
        for _, run in ipairs(runs) do
            local ts = tonumber(run.timestamp) or tonumber(run.start_time) or 0
            if ts >= cutoff then
                local gain = tonumber(run.gain) or 0
                if gain > 0 then
                    local day_key = os.date('%Y-%m-%d', ts)
                    totals[day_key] = (totals[day_key] or 0) + gain
                end
            end
        end
        return totals
    end

    local function summarize(totals)
        local day_count = 0
        local total_gain = 0
        for _, gain in pairs(totals) do
            day_count = day_count + 1
            total_gain = total_gain + gain
        end
        return total_gain, day_count
    end

    local days = window_days
    local total_gain, day_count = summarize(daily_totals_within(days))

    -- Expand the window (up to ~90 days) until there's enough recent history to trust the average.
    while day_count < min_days and days < 90 do
        days = days + window_days
        total_gain, day_count = summarize(daily_totals_within(days))
    end

    if day_count == 0 then
        return 0, 0
    end

    return total_gain / day_count, day_count
end

compute_seven_day_average_gain = function(runs)
    if type(runs) ~= 'table' or #runs == 0 then
        return 0, 0
    end

    -- Use a rolling 7-day calendar window (today + previous 6 days).
    local now = os.time()
    local today = os.date('*t', now)
    local today_start = os.time({
        year = today.year,
        month = today.month,
        day = today.day,
        hour = 0,
        min = 0,
        sec = 0,
    })
    local cutoff = today_start - (6 * 86400)

    local daily_totals = {}

    for _, run in ipairs(runs) do
        local ts = tonumber(run.timestamp) or tonumber(run.start_time) or 0
        if ts >= cutoff then
            local gain = tonumber(run.gain) or 0
            if gain > 0 then
                local day_key = os.date('%Y-%m-%d', ts)
                daily_totals[day_key] = (daily_totals[day_key] or 0) + gain
            end
        end
    end

    local total_gain = 0
    local day_count = 0
    for _, day_gain in pairs(daily_totals) do
        total_gain = total_gain + day_gain
        day_count = day_count + 1
    end

    if day_count == 0 then
        return 0, 0
    end

    return total_gain / day_count, day_count
end

local function show_timeline(target_override)
    local runs = get_active_runs()
    local current_total = get_current_total_value()
    if not current_total then
        windower.add_to_chat(207, 'No current total available yet.')
        return
    end

    local avg_daily, day_count = compute_recent_average_gain(runs, settings.timeline_window_days)
    if avg_daily <= 0 then
        windower.add_to_chat(207, 'Not enough run history to estimate timeline yet.')
        return
    end

    local target = tonumber(target_override)
    if not target or target <= 0 then
        local milestones = get_sorted_milestones()
        for _, m in ipairs(milestones) do
            if m > current_total then
                target = m
                break
            end
        end
    end

    if not target then
        windower.add_to_chat(207, 'No higher milestone found. Use //galli timeline <target>.')
        return
    end

    local remaining = math.max(target - current_total, 0)
    if remaining == 0 then
        windower.add_to_chat(207, ('You are already at or above %s gallimaufry.'):format(comma_value(target)))
        return
    end

    local days_exact = remaining / avg_daily
    local eta_days = math.ceil(days_exact)
    local eta_ts = os.time() + (eta_days * 86400)

    windower.add_to_chat(207, ('Current: %s | Target: %s | Remaining: %s'):format(comma_value(current_total), comma_value(target), comma_value(remaining)))
    windower.add_to_chat(207, ('Avg daily gain: %s (recent %d day%s of activity)'):format(comma_value(math.floor(avg_daily + 0.5)), day_count, day_count == 1 and '' or 's'))
    windower.add_to_chat(207, ('ETA: ~%d day%s (%s)'):format(eta_days, eta_days == 1 and '' or 's', os.date('%Y-%m-%d', eta_ts)))
end

--------------------------------------------------------------------------------
-- GALLIMAUFRY GAIN ACCOUNTING
-- Adds each gain to the run, using the reported running total to recover any
-- gains that were missed and to ignore duplicate lines.
--------------------------------------------------------------------------------
local function apply_gain(gain, total)
    if not gain and not total then
        return
    end

    -- Guard against duplicate delivery of the same line (original/modified text callbacks)
    -- and against relayed stale lines that report an older total. (2.2) Compared with the last
    -- total a line really showed, not end_total: a gain-only line moves end_total by a guess,
    -- and a repeated one used to push it past the next real total, which was then skipped.
    local last_seen = state.current.last_line_total or state.current.end_total
    if total and last_seen and total <= last_seen then
        return
    end

    if total then
        local prev_line = state.current.last_line_total
        local untotaled = tonumber(state.current.untotaled) or 0
        state.current.last_line_total = total
        state.current.untotaled = 0
        if not state.current.start_total then
            state.current.start_total = math.max(total - (gain or 0) - (state.current.gain or 0), 0)
        end

        -- (2.2) Lines with no total since the last line with one: the total says how much really
        -- came in between, so anything they added past that was a line counted twice. Only those
        -- lines are checked, so a reward //galli kill added is left alone.
        if prev_line and untotaled > 0 then
            local covered = math.max(total - prev_line - (gain or 0), 0)
            local excess = untotaled - covered
            if excess > 0 then
                state.current.gain = math.max((state.current.gain or 0) - excess, 0)
                windower.add_to_chat(207, ('GalliMeter: %s gallimaufry was counted twice (a repeated line); taken back off.'):format(
                    comma_value(excess)))
            end
        end

        state.current.end_total = total

        local calculated_gain = math.max(state.current.end_total - state.current.start_total, 0)
        local expected_gain = (state.current.gain or 0) + (gain or 0)

        if calculated_gain > expected_gain then
            local missing = calculated_gain - expected_gain
            state.current.gain = calculated_gain
            windower.add_to_chat(207, ('Recovered missing gallimaufry from total: +%s (run gain: +%s).'):format(comma_value(missing), comma_value(state.current.gain)))
        else
            state.current.gain = math.max(calculated_gain, expected_gain)
        end
    else
        state.current.gain = (state.current.gain or 0) + (gain or 0)
        state.current.untotaled = (tonumber(state.current.untotaled) or 0) + (gain or 0)
        if state.current.end_total then
            state.current.end_total = state.current.end_total + (gain or 0)
        end
    end

    update_hud()
    show_if_needed()
end

--------------------------------------------------------------------------------
-- LOG IMPORT
-- Rebuilds history from Windower chat logs (//galli import). Each log file is one
-- day; days that already have live-recorded runs are not overwritten.
--------------------------------------------------------------------------------
local function parse_log_filename(name)
    if type(name) ~= 'string' then
        return nil, nil, nil, nil
    end

    local basename = name:match('([^\\/]+)$') or name
    local char_name, y, m, d = basename:match('^([%w_%-]+)_(%d%d%d%d)%.(%d%d)%.(%d%d)%.log$')
    if not char_name then
        return nil, nil, nil, nil
    end

    local year = tonumber(y)
    local month = tonumber(m)
    local day = tonumber(d)
    if not year or not month or not day then
        return nil, nil, nil, nil
    end

    local ts = os.time({
        year = year,
        month = month,
        day = day,
        hour = 12,
        min = 0,
        sec = 0,
    })

    if not ts then
        return nil, nil, nil, nil
    end

    return normalize_char_key(char_name), char_name, ts
end

local function list_log_files(logs_dir)
    if type(logs_dir) ~= 'string' or logs_dir == '' then
        return {}
    end

    local normalized = logs_dir
    if normalized:sub(-1) ~= '\\' and normalized:sub(-1) ~= '/' then
        normalized = normalized .. '\\'
    end

    local cmd = 'dir /b "' .. normalized .. '*.log" 2>nul'
    local p = io.popen(cmd)
    if not p then
        return {}
    end

    local out = {}
    for line in p:lines() do
        if type(line) == 'string' and line ~= '' then
            out[#out + 1] = line
        end
    end
    p:close()

    table.sort(out)
    return out
end

local function ensure_trailing_separator(path)
    if type(path) ~= 'string' or path == '' then
        return ''
    end
    if path:sub(-1) ~= '\\' and path:sub(-1) ~= '/' then
        return path .. '\\'
    end
    return path
end

local function resolve_logs_dir()
    local addon_path = tostring(windower.addon_path or '')
    local normalized = addon_path:gsub('/', '\\')
    local root = normalized:gsub('[\\/]addons[\\/].-$', '')

    local candidates = {
        ensure_trailing_separator(root) .. 'logs\\',
        ensure_trailing_separator(root:match('^(.*)[\\/]$') or root) .. '\\logs\\',
        ensure_trailing_separator(normalized) .. '..\\..\\logs\\',
        'logs\\',
    }

    for _, candidate in ipairs(candidates) do
        local files = list_log_files(candidate)
        if #files > 0 then
            return candidate, files
        end
    end

    return nil, {}
end

local function build_run_from_log_file(path, char_name, timestamp)
    local f = io.open(path, 'r')
    if not f then
        return nil
    end

    local run = {
        timestamp = timestamp,
        start_time = timestamp,
        duration = nil,
        gain = 0,
        start_total = nil,
        end_total = nil,
        zone = 'Unknown (log import)',
        drops = new_drop_counts(),
        coffers = new_coffers_state(),
        boss_kills = new_boss_kills_state(),
        reason = 'log import',
    }

    for line in f:lines() do
        local gain, total = parse_gallimaufry_line_for_player(line, char_name)
        if gain or total then
            if total then
                if not run.start_total then
                    run.start_total = math.max(total - (gain or 0) - run.gain, 0)
                end
                run.end_total = total
                local calculated_gain = math.max(run.end_total - run.start_total, 0)
                local expected_gain = run.gain + (gain or 0)
                run.gain = math.max(calculated_gain, expected_gain)
            else
                run.gain = run.gain + (gain or 0)
                if run.end_total then
                    run.end_total = run.end_total + (gain or 0)
                end
            end
        end

        local drop_key = parse_drop_line(line)
        if drop_key then
            run.drops[drop_key] = (tonumber(run.drops[drop_key]) or 0) + 1
        end

        local cs = parse_coffer_status_line(line)
        if cs then
            apply_status_to_coffers(run.coffers, cs)
        end

        local boss_sector = parse_major_boss_kill_line(line)
        if boss_sector and run.boss_kills[boss_sector] ~= nil then
            run.boss_kills[boss_sector] = true
        end
    end

    f:close()

    if run.start_total and run.end_total and run.end_total > run.start_total then
        local true_gain = run.end_total - run.start_total
        if true_gain > run.gain then
            run.gain = true_gain
        end
    end

    if run.gain <= 0 and not has_any_drops(run.drops) and not has_any_coffer_activity(run.coffers) and not has_any_boss_kills(run.boss_kills) then
        return nil
    end

    if not run.start_total and run.end_total and run.gain > 0 then
        run.start_total = math.max(run.end_total - run.gain, 0)
    end

    return run
end

local function merge_import_run(char_key, imported_run)
    ensure_history_shape()
    history.by_char[char_key] = type(history.by_char[char_key]) == 'table' and history.by_char[char_key] or {}
    local runs = history.by_char[char_key]

    local imported_day = os.date('%Y-%m-%d', imported_run.timestamp)
    local matched = nil
    local imported_has_bosses = has_any_boss_kills(imported_run and imported_run.boss_kills)

    for i, run in ipairs(runs) do
        if os.date('%Y-%m-%d', tonumber(run.timestamp) or 0) == imported_day then
            if not matched then
                matched = run
            end

            -- Prefer merging into a same-day run that is still missing boss data.
            if imported_has_bosses and not has_any_boss_kills(run.boss_kills) then
                matched = run
                break
            end
        end
    end

    if matched then
        local changed = false

        -- A log import covers a whole day, possibly several runs. If the matched run was recorded
        -- live, its own numbers are per-run and more accurate; copying day-level gain, totals,
        -- drops or coffers into it would double-count that day. Only backfill boss kills when the
        -- live run has no boss data at all (older runs from before boss tracking existed).
        if matched.reason ~= 'log import' then
            if imported_has_bosses and not has_any_boss_kills(matched.boss_kills) then
                matched.boss_kills = copy_boss_kills(imported_run.boss_kills)
                return 'updated'
            end
            return 'unchanged'
        end

        matched.drops = copy_drop_counts(matched.drops)
        for _, key in ipairs(tracked_drop_order) do
            local old = tonumber(matched.drops[key]) or 0
            local newv = tonumber(imported_run.drops[key]) or 0
            local merged = math.max(old, newv)
            if merged ~= old then
                matched.drops[key] = merged
                changed = true
            end
        end

        matched.coffers = copy_coffers(matched.coffers)
        if merge_coffers_in_place(matched.coffers, imported_run.coffers) then
            changed = true
        end

        matched.boss_kills = copy_boss_kills(matched.boss_kills)
        imported_run.boss_kills = copy_boss_kills(imported_run.boss_kills)
        for _, sector in ipairs(sector_order) do
            if imported_run.boss_kills[sector] and not matched.boss_kills[sector] then
                matched.boss_kills[sector] = true
                changed = true
            end
        end

        if (tonumber(imported_run.gain) or 0) > (tonumber(matched.gain) or 0) then
            matched.gain = imported_run.gain
            changed = true
        end

        if not matched.start_total and imported_run.start_total then
            matched.start_total = imported_run.start_total
            changed = true
        end

        if not matched.end_total and imported_run.end_total then
            matched.end_total = imported_run.end_total
            changed = true
        end

        if matched.start_total and matched.end_total and (matched.end_total - matched.start_total) > (tonumber(matched.gain) or 0) then
            matched.gain = matched.end_total - matched.start_total
            changed = true
        end

        if not matched.reason then
            matched.reason = imported_run.reason
            changed = true
        end

        return changed and 'updated' or 'unchanged'
    end

    runs[#runs + 1] = imported_run
    table.sort(runs, function(a, b)
        return (tonumber(a.timestamp) or 0) > (tonumber(b.timestamp) or 0)
    end)
    cap_runs(runs)
    return 'added'
end

import_history_from_logs = function(target_key, import_all)
    if not import_all and (type(target_key) ~= 'string' or target_key == '') then
        return nil, 'No character selected. Use //galli import <name> or //galli import all.'
    end

    local logs_dir, files = resolve_logs_dir()

    if not logs_dir or #files == 0 then
        return nil, 'No log files found in logs folder. Checked paths from addon_path: ' .. tostring(windower.addon_path or '')
    end

    local cutoff = os.time() - (IMPORT_MAX_DAYS * 86400)
    local selected_files = {}
    for _, file_name in ipairs(files) do
        local char_key, char_name, ts = parse_log_filename(file_name)
        if char_key and ts and ts >= cutoff and (import_all or char_key == target_key) then
            selected_files[#selected_files + 1] = {
                file_name = file_name,
                char_key = char_key,
                char_name = char_name,
                timestamp = ts,
            }
        end
    end

    if #selected_files == 0 then
        return nil, ('No matching log files found in the last %d days for the selected import scope.'):format(IMPORT_MAX_DAYS)
    end

    table.sort(selected_files, function(a, b)
        return (tonumber(a.timestamp) or 0) > (tonumber(b.timestamp) or 0)
    end)

    if #selected_files > IMPORT_MAX_FILES then
        for i = #selected_files, IMPORT_MAX_FILES + 1, -1 do
            table.remove(selected_files, i)
        end
    end

    local scanned = 0
    local added = 0
    local updated = 0

    for _, file_info in ipairs(selected_files) do
        scanned = scanned + 1
        local run = build_run_from_log_file(logs_dir .. file_info.file_name, file_info.char_name, file_info.timestamp)
        if run then
            local action = merge_import_run(file_info.char_key, run)
            if action == 'added' then
                added = added + 1
            elseif action == 'updated' then
                updated = updated + 1
            end
        end
    end

    if added > 0 or updated > 0 then
        save_history()
        update_hud()
    end

    local scope_label = import_all and 'all characters' or target_key
    local summary = ('Scanned %d recent log file%s for %s (limit: %d files, %d days). Added %d run%s, updated %d run%s.')
        :format(scanned, scanned == 1 and '' or 's', scope_label, IMPORT_MAX_FILES, IMPORT_MAX_DAYS, added, added == 1 and '' or 's', updated, updated == 1 and '' or 's')

    return true, summary
end

--------------------------------------------------------------------------------
-- RUN REPORT ARCHIVE (data/runs/<character>/*.txt)
--
-- Every finished run is written as its own plain-text report so old runs can be looked up
-- long after they drop out of history.lua. Open the files in any text editor, or read them
-- in-game with //galli runs (list) and //galli view <n> (show one).
-- File names sort oldest -> newest:  YYYY-MM-DD_HH-MM-SS_gain-<amount>.txt
--------------------------------------------------------------------------------

local RUN_FILE_PATTERN = '^(%d%d%d%d)%-(%d%d)%-(%d%d)_(%d%d)%-(%d%d)%-(%d%d)_gain%-(%d+)%.txt$'

-- Folder for one character's reports; unknown characters share an 'unknown' folder.
local function run_archive_dir(char_key)
    return runs_dir .. (char_key or 'unknown') .. '/'
end

-- Builds the report as plain-text lines (no chat color codes) from a saved run table.
local function run_archive_lines(run, char_name)
    local lines = {}
    local function add(s) lines[#lines + 1] = s or '' end
    local function fmt_time(ts) return ts and os.date('%Y-%m-%d %H:%M:%S', ts) or 'unknown' end

    add('GalliMeter run report')
    add('=====================')
    add('Character   : ' .. tostring(char_name or 'unknown'))
    add('Started     : ' .. fmt_time(run.start_time))
    add('Ended       : ' .. fmt_time(run.timestamp))
    add('Duration    : ' .. (run.duration and format_duration(run.duration) or 'n/a'))
    add('Zone        : ' .. tostring(run.zone or 'unknown'))
    add('Ended by    : ' .. tostring(run.reason or 'unknown'))
    add('')

    add('Gallimaufry')
    add('  Run gain    : +' .. comma_value(run.gain or 0))
    add('  Start total : ' .. (run.start_total and comma_value(run.start_total) or '---'))
    add('  End total   : ' .. (run.end_total and comma_value(run.end_total) or '---'))
    add('')

    local party = party_summary_string(run.party)
    add('Party       : ' .. (party or 'not recorded'))
    add('Bosses      : ' .. (boss_kills_summary_string(run.boss_kills, true) or 'none'))
    add('Roaming NMs : ' .. (roaming_nm_kills_summary_string(run.roaming_nm_kills) or 'none'))
    add('Drops       : ' .. (drop_summary_string(run.drops) or 'none'))
    add('')

    add('Coffers')
    add('  Top floor (A-D) : ' .. (coffer_group_string(run.coffers, {'A', 'B', 'C', 'D'}) or 'none recorded'))
    add('  Basement (E-H)  : ' .. (coffer_group_string(run.coffers, {'E', 'F', 'G', 'H'}) or 'none recorded'))
    local mystery = type(run.coffers) == 'table' and run.coffers.mystery or nil
    if type(mystery) == 'table' then
        local top = mystery.top or {}
        local base = mystery.basement or {}
        add(('  Mystery (#?)    : top %d/%d, basement %d/%d'):format(
            tonumber(top.opened) or 0, tonumber(top.total) or 0,
            tonumber(base.opened) or 0, tonumber(base.total) or 0))
    end
    add('')

    local timeline = timeline_report_lines(run.timeline)
    if #timeline > 0 then
        add('Timeline (time since run start)')
        for _, line in ipairs(timeline) do
            add('  ' .. line)
        end
        add('')
    end

    -- Each boss fight with when it started and ended, in the order fought.
    local encounter_lines = boss_encounter_report_lines(run.boss_encounters)
    if #encounter_lines > 0 then
        add('Boss fights')
        for _, line in ipairs(encounter_lines) do
            add('  ' .. line)
        end
        add('')
    end

    return lines
end

-- Writes one run's report file and returns its path relative to the addon folder.
-- Raises an error (caught by finalize_run's pcall) if the file can't be written.
write_run_archive = function(run, char_key, char_name)
    if type(run) ~= 'table' then
        error('no run data')
    end

    local dir = run_archive_dir(char_key)
    if not ensure_dir(runs_dir) or not ensure_dir(dir) then
        error('could not create folder ' .. dir)
    end

    local stamp = os.date('%Y-%m-%d_%H-%M-%S', run.start_time or run.timestamp or os.time())
    local base = ('%s_gain-%d'):format(stamp, math.max(math.floor(tonumber(run.gain) or 0), 0))
    local name = base .. '.txt'
    local n = 2
    while file_exists(dir .. name) do
        name = ('%s_%d.txt'):format(base, n)
        n = n + 1
    end

    local f, err = io.open(dir .. name, 'w')
    if not f then
        error(tostring(err))
    end
    f:write(table.concat(run_archive_lines(run, char_name), '\n'))
    f:write('\n')
    f:close()

    -- The path to show in chat, and (2.2) the full one, so the file can be replaced later.
    return 'data/runs/' .. (char_key or 'unknown') .. '/' .. name, dir .. name
end

-- Lists file names in a folder. Uses windower.get_dir when available (no console window),
-- otherwise falls back to the Windows "dir" command.
local function list_dir_files(dir)
    local names = {}
    if windower.get_dir then
        local ok, entries = pcall(windower.get_dir, (dir:gsub('[/\\]+$', '')))
        if ok and type(entries) == 'table' then
            for _, entry in ipairs(entries) do
                names[#names + 1] = entry
            end
            return names
        end
    end

    local p = io.popen('dir /b "' .. dir:gsub('/', '\\') .. '" 2>nul')
    if p then
        for line in p:lines() do
            if line ~= '' then
                names[#names + 1] = line
            end
        end
        p:close()
    end
    return names
end

-- Returns this character's saved reports, newest first, each with its parsed date and gain.
local function list_run_archives(char_key)
    local dir = run_archive_dir(char_key)
    local out = {}
    for _, name in ipairs(list_dir_files(dir)) do
        local y, mo, d, h, mi, s, gain = name:match(RUN_FILE_PATTERN)
        if not y then
            -- Collision-suffixed names: ..._gain-123_2.txt
            y, mo, d, h, mi, s, gain = name:gsub('_%d+%.txt$', '.txt'):match(RUN_FILE_PATTERN)
        end
        if y then
            out[#out + 1] = {
                name = name,
                path = dir .. name,
                when = ('%s-%s-%s %s:%s:%s'):format(y, mo, d, h, mi, s),
                gain = tonumber(gain) or 0,
            }
        end
    end
    table.sort(out, function(a, b) return a.name > b.name end)
    return out
end

-- //galli runs [count|all]: prints the newest saved reports for the active character.
local function show_run_archive_list(count_arg)
    local char_key = normalize_char_key(state.player_name)
    local files = list_run_archives(char_key)
    if #files == 0 then
        report_chat(rc('No saved run reports yet in data/runs/' .. (char_key or 'unknown') .. '/.', report_colors.muted))
        return
    end

    local n = (count_arg and count_arg:lower() == 'all') and #files or math.min(tonumber(count_arg) or 10, #files)
    report_chat(rc(('Saved run reports for %s: showing %d of %d (newest first)'):format(
        state.player_name or 'active character', n, #files), report_colors.detail))
    for i = 1, n do
        local f = files[i]
        report_chat('#' .. rc(i, report_colors.heading) .. ' ' .. rc(f.when, report_colors.heading)
            .. ' | +' .. rc(comma_value(f.gain), report_colors.gain))
    end
    report_chat(rc('Use //galli view <#> to show one. Files are in data/runs/' .. (char_key or 'unknown') .. '/', report_colors.muted))
end

-- //galli view [n | file name]: prints one saved report to chat (default: newest).
local function show_run_archive(arg)
    local char_key = normalize_char_key(state.player_name)
    local files = list_run_archives(char_key)
    if #files == 0 then
        report_chat(rc('No saved run reports yet.', report_colors.muted))
        return
    end

    local chosen
    local index = tonumber(arg or '1')
    if index then
        chosen = files[index]
    else
        for _, f in ipairs(files) do
            if f.name == arg or f.name == arg .. '.txt' then
                chosen = f
                break
            end
        end
    end

    if not chosen then
        report_chat(rc('No such run report. Use //galli runs to list them.', report_colors.muted))
        return
    end

    local fh = io.open(chosen.path, 'r')
    if not fh then
        report_chat(rc('Could not open ' .. chosen.name, report_colors.muted))
        return
    end
    report_chat(rc('--- ' .. chosen.name .. ' ---', report_colors.heading))
    for line in fh:lines() do
        if line ~= '' and not line:match('^=+$') then
            report_chat(rc(line, report_colors.detail))
        end
    end
    fh:close()
end

--------------------------------------------------------------------------------
-- WINDOWER EVENTS
-- Load/login/logout/unload, zone changes, incoming packets and chat, and the
-- per-frame prerender hook.
--------------------------------------------------------------------------------
-- (0.6) Nexus, the manager for the nui addons, decides which window is drawn on top where two
-- overlap; this tells it where the window is (nexus_client.lua finds Nexus by itself).
local nexus = require('nexus_client')
nexus.setup{
    command = 'galli',
    nui = function() return ui.running and ui.lib or nil end,
    rects = function()
        if not ui.running or not ui.shown then return {} end
        return {nexus.box(ui.x, ui.y, ui.w, ui.h, ui.f)}
    end,
    state = function()
        return {shown = ui.shown and true or false, locked = settings.window.locked and true or false}
    end,
    verbs = {show = 'show', hide = 'hide', lock = 'lock', unlock = 'unlock'},
}

windower.register_event('load', function()
    refresh_player_name()
    set_move_mode(settings.hud.flags.draggable, false)

    hud:register_event('drag', function()
        mark_hud_moved()
    end)

    -- Say once why the game-style window isn't used, if the DLL didn't load.
    if settings.window.mode ~= 'text' and not ui.lib then
        windower.add_to_chat(123, 'GalliMeter: libs/_gallimeter.dll is missing or didn\'t load, so the run window is a plain text box.')
        windower.add_to_chat(123, 'GalliMeter: build it with plugin/build.bat (see README.md), or //galli ui text to stop this message.')
    end

    update_hud()
    refresh_zone_state()
    -- (1.2) A run kept from before a reload that can't be continued here gets filed.
    carry.check()
end)

windower.register_event('login', function()
    refresh_player_name()
    refresh_zone_state()
    carry.check()
end)

windower.register_event('logout', function()
    -- (2.2) Logging out (or a disconnect) mid-run keeps the run, as a reload does: back in Sortie
    -- within 30 minutes, it carries on as the same run. Before 2.2 it was saved as finished.
    if state.in_sortie and carry.save('logout') then
        windower.add_to_chat(207, 'GalliMeter: logged out mid-run; the run is kept and carries on if you\'re back in Sortie within 30 minutes.')
        state.in_sortie = false
        if not state.inventory_full then
            hud:hide()
        end
    else
        leave_sortie()
    end
    state.player_name = nil
end)

-- Save the in-progress run when the addon is unloaded or reloaded mid-Sortie, instead of losing it.
windower.register_event('unload', function()
    nexus.unload()
    -- nui first, so the game isn't drawing the window while the addon winds down.
    if ui.running then
        pcall(ui.lib.stop)
        ui.running = false
    end
    -- (1.2) Mid-run, keep the run so the next load continues it (or files it if that can't be
    -- done); only fall back to filing it now if it couldn't be kept.
    if state.in_sortie then
        if carry.save('unload') then
            windower.add_to_chat(207, 'GalliMeter: run in progress kept; it carries on when GalliMeter loads again.')
        else
            finalize_run('unload')
        end
    end
end)

windower.register_event('zone change', function()
    -- The window stays hidden for 3 seconds after the new zone loads.
    ui.zoning_until = os.clock() + 3
    refresh_zone_state()
    if ui.refresh then ui.refresh() end
end)

windower.register_event('incoming chunk', function(id, org)
    if id == 0x0DD then
        update_party_job_registry(org)
    elseif id == 0x118 then
        -- (1.5) Currencies 2: your real gallimaufry total, for //galli recalc.
        recalc.on_currency(org)
    elseif id == 0x00B then
        -- Zone-out response from the server: hide the window until the next zone has loaded.
        ui.zoning_until = math.huge
        if ui.refresh then ui.refresh() end
    end
end)

-- Dragging the nui window and its minimize button (nui itself doesn't handle input).
windower.register_event('mouse', function(kind, x, y, delta, blocked)
    if blocked then return end
    return ui.mouse(kind, x, y)
end)

windower.register_event('incoming text', function(original, modified)
    if not state.in_sortie then
        return
    end

    local cs = parse_coffer_status_line(modified) or parse_coffer_status_line(original)
    if cs then
        apply_coffer_status(cs)
    end

    local mg, mt = parse_gallimaufry_line(modified)
    local og, ot = parse_gallimaufry_line(original)
    local drop_key = parse_drop_line(modified) or parse_drop_line(original)
    if drop_key then
        apply_drop(drop_key)
    end

    local boss_sector = parse_major_boss_kill_line(modified) or parse_major_boss_kill_line(original)
    if boss_sector then
        apply_major_boss_kill(boss_sector)
    end

    local roaming_sector = parse_roaming_nm_kill_line(modified) or parse_roaming_nm_kill_line(original)
    if roaming_sector then
        apply_roaming_nm_kill(roaming_sector, 'defeat message')
    end

    -- Fallback: roaming NMs award a fixed gallimaufry amount, so a gain matching one of those exact
    -- values counts as a kill even when the "defeats" line wasn't seen (e.g. player was elsewhere).
    local roaming_gain = mg or og
    if roaming_gain then
        local value_sector = roaming_nm_sector_by_gallimaufry[roaming_gain]
        if value_sector then
            apply_roaming_nm_kill(value_sector, 'gallimaufry amount')
        end
    end

    -- (1.5) A gain the size of a boss reward is noted, so a kill marked by hand later knows its
    -- reward was already counted. A repeated line (total not above the last one) is skipped.
    local reward_gain, reward_total = mg, mt
    if not (mg and mt) and og and ot then
        reward_gain, reward_total = og, ot
    end
    reward_gain = reward_gain or og
    if reward_gain and is_boss_reward(reward_gain)
        and not (reward_total and state.current.end_total and reward_total <= state.current.end_total) then
        note_boss_reward_gain(reward_gain)
    end

    -- Prefer whichever candidate includes a total value, then fallback to gain-only.
    if mg and mt then
        apply_gain(mg, mt)
    elseif og and ot then
        apply_gain(og, ot)
    elseif mg then
        apply_gain(mg, nil)
    elseif og then
        apply_gain(og, nil)
    end
end)

windower.register_event('prerender', function()
    maybe_save_hud_position()
    maybe_validate_live_gallimaufry_total()
    maybe_run_pending_import()
    maybe_check_inventory_full()
    ui.tick()
    test.tick()
    carry.tick()
    recalc.tick()
    nexus.tick()
end)

--------------------------------------------------------------------------------
-- COMMANDS
-- //galli (or //gallimeter) <command>. Run //galli help for the list.
--------------------------------------------------------------------------------
windower.register_event('addon command', function(cmd, ...)
    if nexus.command(cmd, ...) then return end
    cmd = (cmd or ''):lower()
    local args = {...}

    if cmd == '' or cmd == 'help' then
        windower.add_to_chat(207, 'Commands:')
        windower.add_to_chat(207, '//galli show | hide | autoshow | min | lock | unlock | move [on|off] | reset')
        windower.add_to_chat(207, '//galli ui [text|nui] | scale [ui|one|<n>] | width <pixels> - the run window')
        windower.add_to_chat(207, '//galli test [on|off] - shows a made-up run in the window, to place and check it without a run')
        windower.add_to_chat(207, '//galli report [count] | report detail [count] | hudexample [on|off] | endrun | clear_runs')
        windower.add_to_chat(207, '//galli splits [n] - kill times of this run (or saved run n) in chat')
        windower.add_to_chat(207, '//galli recalc - check this run\'s gain against the game\'s real total, and correct it')
        windower.add_to_chat(207, '//galli timeline [target] | import [name|all]')
        windower.add_to_chat(207, 'report detail also shows the party with their jobs and each boss fight\'s times.')
        windower.add_to_chat(207, '//galli kill <sector|boss> | unkill <sector|boss> - mark a boss dead by hand, or undo it')
        windower.add_to_chat(207, '//galli runs [count|all] - list saved run reports | view [n|file] - show one in chat')
        windower.add_to_chat(207, '//galli testfull [on|off] - simulates the inventory-full HUD warning')
        return
    end

    if cmd == 'show' then
        hud:show()
        return
    end

    if cmd == 'hide' then
        hud:hide()
        return
    end

    if cmd == 'lock' or cmd == 'unlock' then
        settings.window.locked = (cmd == 'lock')
        ui.drag = nil
        config.save(settings)
        windower.add_to_chat(207, 'Run window ' .. (settings.window.locked and 'locked (it can\'t be dragged).' or 'unlocked.'))
        return
    end

    if cmd == 'autoshow' then
        settings.auto_show = not settings.auto_show
        config.save(settings)
        windower.add_to_chat(207, 'auto_show = ' .. tostring(settings.auto_show))
        return
    end

    if cmd == 'move' then
        local mode = args[1] and args[1]:lower() or nil

        -- The nui window is always draggable; move mode is only for the plain text box.
        if ui.wants_nui() then
            windower.add_to_chat(207, 'Drag the run window anywhere with the left mouse button; the spot is saved.')
            return
        end

        if mode == 'on' or mode == 'off' then
            set_move_mode(mode == 'on', true)
        else
            set_move_mode(not settings.hud.flags.draggable, true)
        end

        windower.add_to_chat(207, 'move mode = ' .. tostring(settings.hud.flags.draggable))
        if settings.hud.flags.draggable then
            windower.add_to_chat(207, ('HUD position autosaves after %.1f seconds without movement.'):format(tonumber(settings.position_save_delay) or 2.0))
        end
        return
    end

    if cmd == 'reset' then
        start_run()
        windower.add_to_chat(207, 'Current run reset.')
        return
    end

    -- (0.7) A made-up run in the window, like Ailment's //ail test.
    if cmd == 'test' then
        local mode = args[1] and args[1]:lower() or nil
        if mode == 'on' then
            if not test.active then test.start() end
        elseif mode == 'off' then
            if test.active then
                test.stop()
            else
                windower.add_to_chat(207, 'GalliMeter test isn\'t running.')
            end
        elseif test.active then
            test.stop()
        else
            test.start()
        end
        return
    end

    if cmd == 'testfull' then
        local mode = args[1] and args[1]:lower() or nil
        if mode == 'on' then
            state.inventory_full_test = true
        elseif mode == 'off' then
            state.inventory_full_test = false
        else
            state.inventory_full_test = not state.inventory_full_test
        end

        state.inventory_check.last_check_time = 0
        refresh_inventory_full_state()
        windower.add_to_chat(207, ('Inventory-full test override = %s (HUD inventory_full = %s)')
            :format(tostring(state.inventory_full_test), tostring(state.inventory_full)))
        return
    end

    if cmd == 'endrun' then
        finalize_run('manual')
        start_run()
        windower.add_to_chat(207, 'Run ended and a new run started.')
        return
    end

    -- The run window: how it's drawn, and switching between nui and the plain text box.
    if cmd == 'ui' then
        local mode = args[1] and args[1]:lower() or nil
        if mode == 'text' or mode == 'nui' then
            settings.window.mode = mode
            config.save(settings)
            windower.add_to_chat(207, ('Run window set to %s; reloading GalliMeter...'):format(
                mode == 'nui' and 'the game-style window' or 'the plain text box'))
            windower.send_command('lua reload ' .. _addon.name)
            return
        end

        if settings.window.mode == 'text' then
            windower.add_to_chat(207, 'Run window: plain text box (set with //galli ui text; //galli ui nui for the game-style window).')
        elseif not ui.lib then
            windower.add_to_chat(207, 'Run window: plain text box, because libs/_gallimeter.dll didn\'t load: ' .. tostring(ui.load_error))
        elseif ui.failed then
            windower.add_to_chat(207, 'Run window: plain text box, because nui can\'t draw here: ' .. ui.failed)
        elseif ui.running then
            windower.add_to_chat(207, ('Run window: game-style window (nui), scale %s (x%.2f), width %d, at %d,%d.'):format(
                tostring(settings.window.scale), ui.f, math.floor(tonumber(settings.window.width) or 400),
                math.floor(ui.x + 0.5), math.floor(ui.y + 0.5)))
        else
            windower.add_to_chat(207, 'Run window: waiting for nui to hook the game...')
        end

        if ui.lib then
            local ok, st = pcall(ui.lib.status)
            if ok and type(st) == 'table' then
                windower.add_to_chat(207, 'nui: ' .. tostring(st.describe or st.message or st.hook_state or '?'))
            end
        end
        return
    end

    if cmd == 'scale' then
        local v = args[1] and args[1]:lower() or nil
        if v == 'ui' or v == 'one' or (tonumber(v) and tonumber(v) >= 0.5 and tonumber(v) <= 4) then
            settings.window.scale = v
            config.save(settings)
            if ui.running then
                ui.apply_screen()
                ui.sent = nil
                ui.refresh()
            end
        elseif v then
            windower.add_to_chat(123, 'Usage: //galli scale ui | one | <0.5-4>')
            return
        end
        windower.add_to_chat(207, ('Window scale = %s (ui = like the game\'s own windows, one = 1:1 screen pixels).'):format(
            tostring(settings.window.scale)))
        return
    end

    if cmd == 'width' then
        local n = tonumber(args[1])
        if n and n >= 280 and n <= 800 then
            settings.window.width = math.floor(n)
            config.save(settings)
            if ui.refresh then ui.refresh() end
        elseif args[1] then
            windower.add_to_chat(123, 'Usage: //galli width <280-800>')
            return
        end
        windower.add_to_chat(207, 'Window width = ' .. tostring(settings.window.width))
        return
    end

    if cmd == 'min' then
        ui.toggle_minimized()
        windower.add_to_chat(207, 'Run window ' .. (settings.window.minimized and 'minimized.' or 'restored.'))
        return
    end

    -- Saved run report files (data/runs/<character>/).
    if cmd == 'runs' then
        show_run_archive_list(args[1])
        return
    end

    if cmd == 'view' then
        show_run_archive(args[1])
        return
    end

    -- (1.3) Mark a boss dead by hand, or undo it: //galli kill A, //galli kill trib, //galli unkill A.
    if cmd == 'kill' or cmd == 'unkill' then
        if not args[1] then
            local dead = boss_kills_summary_string(state.current.boss_kills, true)
            windower.add_to_chat(207, ('Usage: //galli %s <sector A-H, boss name or aminon>. Killed this run: %s')
                :format(cmd, (state.in_sortie and dead) or 'none'))
            return
        end
        if not state.in_sortie then
            windower.add_to_chat(123, 'GalliMeter: bosses can only be marked during a Sortie run.')
            return
        end
        local sector, why = resolve_boss_sector(table.concat(args, ' '))
        if not sector then
            windower.add_to_chat(123, 'GalliMeter: ' .. why .. '.')
            return
        end
        local label = sector == 'AM' and 'Aminon' or (sector .. ' ' .. major_boss_by_sector[sector])
        local undo = sector == 'AM' and 'aminon' or sector
        if cmd == 'kill' then
            local marked, added = apply_major_boss_kill(sector, true)
            if not marked then
                windower.add_to_chat(207, ('GalliMeter: %s is already marked dead this run.'):format(label))
            elseif added > 0 then
                windower.add_to_chat(207, ('GalliMeter: %s marked dead; its %s gallimaufry added to this run (now +%s). //galli unkill %s to undo.')
                    :format(label, comma_value(added), comma_value(state.current.gain), sector))
            elseif not boss_gallimaufry_by_sector[sector] then
                -- (2.2) Aminon: no known fixed reward, so nothing is added.
                windower.add_to_chat(207, ('GalliMeter: %s marked dead. //galli unkill %s to undo.'):format(label, undo))
            else
                windower.add_to_chat(207, ('GalliMeter: %s marked dead; its %s gallimaufry was already counted from chat. //galli unkill %s to undo.')
                    :format(label, comma_value(boss_gallimaufry_by_sector[sector] or 0), sector))
            end
        else
            local unmarked, removed = unmark_major_boss_kill(sector)
            if unmarked and removed > 0 then
                windower.add_to_chat(207, ('GalliMeter: %s is no longer marked dead; its %s gallimaufry taken back off (now +%s).')
                    :format(label, comma_value(removed), comma_value(state.current.gain)))
            elseif unmarked then
                windower.add_to_chat(207, ('GalliMeter: %s is no longer marked dead.'):format(label))
            else
                windower.add_to_chat(207, ('GalliMeter: %s wasn\'t marked dead this run.'):format(label))
            end
        end
        return
    end

    if cmd == 'recalc' then
        recalc.command()
        return
    end

    if cmd == 'splits' then
        show_splits(args[1])
        return
    end

    if cmd == 'report' then
        local detail_mode = args[1] and args[1]:lower() == 'detail' or false
        local count = detail_mode and args[2] or args[1]
        show_report(count, detail_mode)
        return
    end

    if cmd == 'hudexample' then
        local mode = args[1] and args[1]:lower() or 'toggle'
        if mode == 'on' then
            set_hud_preview(true)
        elseif mode == 'off' then
            set_hud_preview(false)
        else
            set_hud_preview(not state.hud_preview)
        end
        windower.add_to_chat(207, 'hudexample = ' .. tostring(state.hud_preview))
        return
    end

    if cmd == 'timeline' then
        local target = args[1] and parse_num(args[1]) or nil
        show_timeline(target)
        return
    end

    if cmd == 'clear_runs' then
        local runs = get_active_runs()
        for i = #runs, 1, -1 do
            runs[i] = nil
        end
        save_history()
        windower.add_to_chat(207, 'Saved run history cleared for this character.')
        update_hud()
        return
    end

    if cmd == 'import' then
        local target = args[1] and normalize_char_key(args[1]) or normalize_char_key(state.player_name)
        local import_all = args[1] and args[1]:lower() == 'all' or false
        local scope = import_all and 'all characters' or (target or 'active character')
        windower.add_to_chat(123, 'Import may freeze the client for around 30 seconds while scanning logs...')
        windower.add_to_chat(207, ('Importing recent logs for %s (max %d files from last %d days)...')
            :format(scope, IMPORT_MAX_FILES, IMPORT_MAX_DAYS))

        state.pending_import = {
            target = target,
            import_all = import_all,
            execute_at = os.clock() + 2.0,
        }
        return
    end

    if cmd == 'import_status' then
        windower.add_to_chat(207, 'Import runs synchronously. Current limits: '
            .. tostring(IMPORT_MAX_FILES) .. ' files, last '
            .. tostring(IMPORT_MAX_DAYS) .. ' days.')
        return
    end

    windower.add_to_chat(207, 'Unknown command. Use //galli help')
end)
