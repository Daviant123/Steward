--[[
Steward find: search every bag of every character you've loaded Steward on.

  //stw find <text>          e.g. //stw find nyame   //stw find *crest   //stw find 1126
  //stw find                 which characters are saved, and when
  //stw find forget <Name>   remove a character's saved list

Each character's bags (inventory, Mog House bags, Satchel/Sack/Case, all wardrobes and
what's stored on Porter slips) are saved to data/chars/<Name>.lua whenever they change
(at most every 30 s) and when you log out or unload. Read only: nothing is moved.

Ideas from findAll (Windower; Ashita port by Thorny) and Syndicator / BagSync for WoW.
]]

local res = require('resources')
local rules = require('st_rules')
local journal = require('st_journal')
local slips_ok, slips = pcall(require, 'slips')
-- (2026-11-13, for GearSwap Doctor: an augmented piece's augments are saved too, so its sets are judged with the gear as it really is)
local ext_ok, extdata = pcall(require, 'extdata')

-- Odyssey / Sortie gear (Nyame, Sakpata, Gleti, Mpaca, Agwu...): Windower's extdata library gives these no rank. Read from the item's raw
-- data: ranked gear has 2 or 3 in byte 1 and 131 in byte 2; the path is byte 5 (0-3 = A-D), the rank bits 2-6 of byte 7.
-- (2026-12-09: byte layout from xigear 1.1.0, github.com/RenewedKeys/xigear, BSD license, Copyright (c) 2026 xi-gear;
-- partly based on invdump, Copyright (c) 2026 Masin-M, BSD license.)
local PATHS = { [0] = 'A', [1] = 'B', [2] = 'C', [3] = 'D' }
local function ranked_gear(raw)
    if type(raw) ~= 'string' or #raw < 7 then return nil end
    local kind = raw:byte(1)
    if (kind ~= 2 and kind ~= 3) or raw:byte(2) ~= 131 then return nil end
    return math.floor((raw:byte(7) % 128) / 4), PATHS[raw:byte(5) % 4]
end

local function hex(raw)
    local t = {}
    for i = 1, math.min(#raw, 24) do t[i] = ('%02X'):format(raw:byte(i)) end
    return table.concat(t)
end

-- the augments of one item as a list of strings, or nil (not augmented, never upgraded, or it can't be read)
local function augments_of(it)
    if not it.extdata then return nil end
    local dec
    if ext_ok and type(extdata) == 'table' and type(extdata.decode) == 'function' then
        local ok, d = pcall(extdata.decode, it)
        if ok and type(d) == 'table' then dec = d end
    end
    local out, has_path = {}, false
    for _, a in ipairs(dec and type(dec.augments) == 'table' and dec.augments or {}) do
        if type(a) == 'string' and a ~= '' and a ~= 'none' then
            out[#out + 1] = a
            if a:lower():find('^path') then has_path = true end
        end
    end
    -- (2026-11-22: an Odyssey / Unity piece's rank too - the game's text shows only "Path: B", so the Doctor had to guess the rank)
    if dec and type(dec.rank) == 'number' and dec.path then
        out[#out + 1] = 'Rank: ' .. dec.rank
    else
        local rank, path = ranked_gear(it.extdata)
        if rank then
            if path and not has_path then out[#out + 1] = 'Path: ' .. path end
            out[#out + 1] = 'Rank: ' .. rank
        elseif #out == 0 and type(it.extdata) == 'string' and it.extdata:find('[^%z]') then
            -- weapon or armor with item data nothing here can read: its bytes, so GearSwap Doctor knows its rank is unknown (not 0)
            local r = res.items[it.id]
            if r and (r.category == 'Armor' or r.category == 'Weapon') then out[#out + 1] = 'Raw: ' .. hex(it.extdata) end
        end
    end
    return #out > 0 and out or nil
end

-- (2026-12-09, for GearSwap Doctor: the numbers its math needs and couldn't know - job levels, job points spent, master levels, merits,
-- race, Mastery Rank, and a Blue Mage's set spells. Reading only. Master levels and Mastery Rank come from the last job-info packet the game
-- sent (0x01B, at login and on zoning): read, never sent. Anything not readable right now keeps what was saved before.)
local pk_ok, packets = pcall(require, 'packets')
local JOBS = { 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG', 'SAM', 'NIN', 'DRG', 'SMN', 'BLU', 'COR', 'PUP',
               'DNC', 'SCH', 'GEO', 'RUN' }

local function read_profile(p, old)
    old = type(old) == 'table' and old or {}
    local out = { levels = {}, jp = {}, merits = {} }
    for _, job in ipairs(JOBS) do
        local lv = p.jobs and p.jobs[job]
        if type(lv) == 'number' and lv > 0 then out.levels[job] = lv end
        local j = p.job_points and p.job_points[job:lower()]
        if type(j) == 'table' and type(j.jp_spent) == 'number' then out.jp[job] = j.jp_spent end
    end
    for k, v in pairs(p.merits or {}) do
        if type(k) == 'string' and type(v) == 'number' then out.merits[k] = v end
    end
    if not next(out.merits) then out.merits = old.merits or {} end
    local me = windower.ffxi.get_mob_by_target and windower.ffxi.get_mob_by_target('me')
    local race = me and me.race and res.races and res.races[me.race]
    out.race = race and race.en and race.en:match('^(%a+)') or old.race
    out.ml, out.mastery = old.ml, old.mastery
    local raw = windower.packets and windower.packets.last_incoming and windower.packets.last_incoming(0x01B)
    if pk_ok and type(raw) == 'string' and #raw > 0x6D then
        local ok, pk = pcall(packets.parse, 'incoming', raw)
        if ok and type(pk) == 'table' then
            local ml = {}
            for id = 1, 22 do
                local j = res.jobs[id]
                local v = j and pk[j.english .. ' Master Level']
                if type(v) == 'number' then ml[j.ens or j.english_short] = v end
            end
            if next(ml) then out.ml = ml end
            if type(pk['Mastery Rank']) == 'number' then out.mastery = pk['Mastery Rank'] end
        end
    end
    out.blu = old.blu
    if p.main_job == 'BLU' and windower.ffxi.get_mjob_data then
        local d = windower.ffxi.get_mjob_data()
        if type(d) == 'table' and type(d.spells) == 'table' then
            local keys = {}
            for k in pairs(d.spells) do if type(k) == 'number' then keys[#keys + 1] = k end end
            table.sort(keys)
            if #keys > 0 then                    -- (no slots at all: not loaded yet, never read as an empty set)
                local set, seen = {}, {}
                for _, k in ipairs(keys) do
                    local id = d.spells[k]
                    if type(id) == 'number' and id ~= 0 and id ~= 512 and not seen[id] then seen[id] = true; set[#set + 1] = id end
                end
                out.blu = set
            end
        end
    end
    return out
end

local function profile_lua(pr)
    local function map(t, num_keys)
        local keys = {}
        for k in pairs(t or {}) do keys[#keys + 1] = k end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        local parts = {}
        for _, k in ipairs(keys) do parts[#parts + 1] = ('[%q]=%d'):format(tostring(k), t[k]) end
        return '{' .. table.concat(parts, ',') .. '}'
    end
    local out = { '  profile = {' }
    out[#out + 1] = '    levels = ' .. map(pr.levels) .. ','
    out[#out + 1] = '    jp = ' .. map(pr.jp) .. ','
    out[#out + 1] = '    merits = ' .. map(pr.merits) .. ','
    if pr.ml then out[#out + 1] = '    ml = ' .. map(pr.ml) .. ',' end
    if pr.race then out[#out + 1] = ('    race = %q,'):format(pr.race) end
    if pr.mastery then out[#out + 1] = ('    mastery = %d,'):format(pr.mastery) end
    if pr.blu then out[#out + 1] = '    blu = {' .. table.concat(pr.blu, ',') .. '},' end
    out[#out + 1] = '  },'
    return table.concat(out, '\n')
end

local find = { dirty = true, last_save = -1000, interval = 30, ranked_gear = ranked_gear }
local S, log, sorter

local BAG_ORDER = { 'inventory', 'satchel', 'sack', 'case', 'safe', 'safe2', 'storage', 'locker',
    'wardrobe', 'wardrobe2', 'wardrobe3', 'wardrobe4', 'wardrobe5', 'wardrobe6', 'wardrobe7', 'wardrobe8' }

local function dir()
    local base = windower.addon_path:gsub('[/\\]$', '') .. '/'
    if windower.dir_exists and not windower.dir_exists(base .. 'data') then windower.create_dir(base .. 'data') end
    if windower.dir_exists and not windower.dir_exists(base .. 'data/chars') then windower.create_dir(base .. 'data/chars') end
    return base .. 'data/chars/'
end

local function load_char(file)
    local fn = loadfile(file)
    if not fn then return nil end
    local ok, t = pcall(fn)
    if ok and type(t) == 'table' and type(t.bags) == 'table' then return t end
    return nil
end

local function serialize(t)
    local out = { 'return {', ('  name = %q,'):format(t.name), ('  time = %d,'):format(t.time) }
    if type(t.nation) == 'number' then              -- (GearSwap Doctor: "Citizen of Windurst: Refresh+1" counts only for that nation)
        out[#out + 1] = ('  nation = %d,'):format(t.nation)
    end
    out[#out + 1] = '  bags = {'
    for _, b in ipairs(BAG_ORDER) do
        local items = t.bags[b]
        if items then
            local ids = {}
            for id in pairs(items) do ids[#ids + 1] = id end
            table.sort(ids)
            local parts = {}
            for _, id in ipairs(ids) do parts[#parts + 1] = ('[%d]=%d'):format(id, items[id]) end
            out[#out + 1] = ('    %s = {%s},'):format(b, table.concat(parts, ','))
        end
    end
    if t.slips then
        local sids = {}
        for sid in pairs(t.slips) do sids[#sids + 1] = sid end
        table.sort(sids)
        local parts = {}
        for _, sid in ipairs(sids) do parts[#parts + 1] = ('[%d]={%s}'):format(sid, table.concat(t.slips[sid], ',')) end
        out[#out + 1] = ('  }, slips = {%s},'):format(table.concat(parts, ','))
    else
        out[#out + 1] = '  },'
    end
    if t.key_items and #t.key_items > 0 then
        out[#out + 1] = ('  key_items = {%s},'):format(table.concat(t.key_items, ','))
    end
    if t.profile then out[#out + 1] = profile_lua(t.profile) end
    if t.augs and next(t.augs) then
        out[#out + 1] = '  augs = {'
        for _, b in ipairs(BAG_ORDER) do
            local items = t.augs[b]
            if items and next(items) then
                local ids = {}
                for id in pairs(items) do ids[#ids + 1] = id end
                table.sort(ids)
                local parts = {}
                for _, id in ipairs(ids) do
                    local copies = {}
                    for _, list in ipairs(items[id]) do
                        local q = {}
                        for _, a in ipairs(list) do q[#q + 1] = ('%q'):format(a) end
                        copies[#copies + 1] = '{' .. table.concat(q, ',') .. '}'
                    end
                    parts[#parts + 1] = ('[%d]={%s}'):format(id, table.concat(copies, ','))
                end
                out[#out + 1] = ('    %s = {%s},'):format(b, table.concat(parts, ','))
            end
        end
        out[#out + 1] = '  },'
    end
    out[#out + 1] = '}'
    return table.concat(out, '\n') .. '\n'
end

-- Save the current character. Returns true when written.
function find.save(force)
    local p = windower.ffxi.get_player()
    if not p or not p.name then return false end
    local st = sorter.snapshot()
    local inv = st.bags[0]
    if not inv or not inv.enabled or inv.max == 0 then return false end   -- bags not loaded yet
    local file = dir() .. p.name .. '.lua'
    local old = load_char(file) or { bags = {} }
    local t = { name = p.name, time = os.time(), bags = {}, augs = {}, nation = p.nation or old.nation }
    local total = 0
    for _, b in ipairs(BAG_ORDER) do
        local bag = st.bags[rules.bag_ids[b]]
        if bag and bag.enabled then
            local items = {}
            for _, it in pairs(bag.items) do
                items[it.id] = (items[it.id] or 0) + (it.count or 1)
                total = total + 1
                local augs = augments_of(it)        -- (2026-12-09: every bag, not just the ones you wear from: put-away gear counts too)
                if augs then                 -- (each differently augmented copy once)
                    t.augs[b] = t.augs[b] or {}
                    local list = t.augs[b][it.id] or {}
                    local key, seen = table.concat(augs, '|'), false
                    for _, x in ipairs(list) do if table.concat(x, '|') == key then seen = true end end
                    if not seen then list[#list + 1] = augs end
                    t.augs[b][it.id] = list
                end
            end
            t.bags[b] = items
        elseif old.bags[b] then
            t.bags[b] = old.bags[b]          -- not readable right now: keep what we knew
            if type(old.augs) == 'table' then t.augs[b] = old.augs[b] end
        end
    end
    if total == 0 and not force then return false end   -- right after login the bags can read empty
    if slips_ok and type(slips.get_player_items) == 'function' then
        local ok, list = pcall(slips.get_player_items)
        if ok and type(list) == 'table' then
            t.slips = {}
            for sid, ids in pairs(list) do
                if type(ids) == 'table' and #ids > 0 then
                    local copy = {}
                    for _, id in ipairs(ids) do copy[#copy + 1] = id end
                    t.slips[sid] = copy
                end
            end
        end
    end
    t.slips = t.slips or old.slips
    local okp, pr = pcall(read_profile, p, old.profile)
    t.profile = okp and pr or old.profile
    -- Zeni NM seals and salts (key items), for the Zeni planner on your other characters
    t.key_items = {}
    for _, id in ipairs(windower.ffxi.get_key_items and windower.ffxi.get_key_items() or {}) do
        if id >= 998 and id <= 1018 then t.key_items[#t.key_items + 1] = id end
    end
    table.sort(t.key_items)
    local ok = pcall(function()
        local f = io.open(file, 'w')
        if not f then error('cannot write ' .. file) end
        f:write(serialize(t))
        f:close()
    end)
    if ok then find.dirty, find.last_save = false, os.clock() end
    return ok
end

-- This character's saved bag list (what //stw find knows), or nil.
-- Used by the Porter when Mog House bags can't be read (away from home).
function find.saved_me()
    local p = windower.ffxi.get_player()
    if not p or not p.name then return nil end
    return load_char(dir() .. p.name .. '.lua')
end

function find.mark() find.dirty = true end

-- Called every frame: saves when the bags changed, at most every find.interval seconds.
function find.tick()
    if find.dirty and os.clock() - find.last_save >= find.interval then
        find.last_save = os.clock()      -- also throttles retries when the bags aren't loaded yet
        find.save()
    end
end

local function all_chars()
    local d = dir()
    local list = {}
    local files = windower.get_dir and windower.get_dir(d) or {}
    for _, f in ipairs(files) do
        if f:match('%.lua$') then
            local t = load_char(d .. f)
            if t then list[#list + 1] = t end
        end
    end
    local me = windower.ffxi.get_player()
    me = me and me.name
    table.sort(list, function(a, b)
        if (a.name == me) ~= (b.name == me) then return a.name == me end
        return a.name < b.name
    end)
    return list, me
end

find.all_chars = all_chars

local function ago(t)
    local s = os.time() - (t or 0)
    if s < 120 then return 'just now' end
    if s < 7200 then return ('%d min ago'):format(math.floor(s / 60)) end
    if s < 172800 then return ('%d h ago'):format(math.floor(s / 3600)) end
    return ('%d days ago'):format(math.floor(s / 86400))
end

local function matcher(q)
    q = q:lower()
    local id = tonumber(q)
    if id then return function(item_id) return item_id == id end end
    local pat
    if q:find('*', 1, true) then
        pat = '^' .. q:gsub('[%^%$%(%)%%%.%[%]%+%-%?]', '%%%0'):gsub('%*', '.*') .. '$'
    end
    return function(item_id)
        local item = res.items[item_id]
        if not item then return false end
        for _, n in ipairs({ (item.english or item.en or ''):lower(), (item.english_log or item.enl or ''):lower() }) do
            if n ~= '' then
                if pat then if n:match(pat) then return true end
                elseif n:find(q, 1, true) then return true end
            end
        end
        return false
    end
end

function find.search(q)
    find.save()                                -- current character up to date first
    local chars, me = all_chars()
    if #chars == 0 then log('Nothing saved yet. Bags are saved a few seconds after they change.') return end
    local match = matcher(q)
    local hits, order = {}, {}
    local function add(id, who, where, n)
        if not hits[id] then hits[id] = {} order[#order + 1] = id end
        local h = hits[id]
        h[#h + 1] = ('%s %s x%d'):format(who, where, n)
        h.total = (h.total or 0) + n
    end
    for _, c in ipairs(chars) do
        local who = c.name == me and c.name or (c.name .. '(' .. ago(c.time) .. ')')
        for _, b in ipairs(BAG_ORDER) do
            for id, n in pairs(c.bags[b] or {}) do
                if match(id) then add(id, who, rules.pretty_bag[b] or b, n) end
            end
        end
        for sid, ids in pairs(c.slips or {}) do
            for _, id in ipairs(ids) do
                if match(id) then
                    local num = slips_ok and slips.get_slip_number_by_id and slips.get_slip_number_by_id(sid) or sid
                    add(id, who, ('Slip %02d'):format(tonumber(num) or 0), 1)
                end
            end
        end
    end
    if #order == 0 then log(('Find "%s": not found on %d character%s.'):format(q, #chars, #chars == 1 and '' or 's')) return end
    table.sort(order, function(a, b) return rules.item_name(a) < rules.item_name(b) end)
    log(('Find "%s": %d item%s on %d character%s:'):format(q, #order, #order == 1 and '' or 's', #chars, #chars == 1 and '' or 's'))
    for i = 1, math.min(#order, 15) do
        local id = order[i]
        log(('  %s (%d): %s'):format(rules.item_name(id), hits[id].total, table.concat(hits[id], ', ')))
    end
    if #order > 15 then log(('  ... and %d more; narrow the search.'):format(#order - 15)) end
    journal.write('FIND', '"%s": %d items', q, #order)
end

function find.command(args)
    local sub = (args[1] or ''):lower()
    if sub == '' then
        find.save()
        local chars = all_chars()
        if #chars == 0 then log('No characters saved yet.') return end
        local t = {}
        for _, c in ipairs(chars) do t[#t + 1] = ('%s (%s)'):format(c.name, ago(c.time)) end
        log('Saved characters: ' .. table.concat(t, ', '))
        log('  //stw find <text> searches all of them, e.g. //stw find nyame  or  //stw find *crest')
        return
    end
    if sub == 'forget' and args[2] then
        local name = args[2]:sub(1, 1):upper() .. args[2]:sub(2):lower()
        local file = dir() .. name .. '.lua'
        if load_char(file) and os.remove(file) then log('Forgot ' .. name .. '.') else log('No saved list for ' .. name .. '.') end
        return
    end
    find.search(table.concat(args, ' '))
end

function find.init(settings, logger, sorter_module)
    S, log, sorter = settings, logger, sorter_module
end

return find
