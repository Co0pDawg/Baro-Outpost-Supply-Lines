-- Outpost Supply Lines: automatically links crafting workstations in a player-owned Home & Harbor
-- outpost to that outpost's storage containers, so crafting pulls from stored supplies without
-- carrying them. Runs on both client and server (links are local state both sides need).
--
-- Lua/Autorun (STANDARDS.md): runs only while the mod is enabled. Re-running via cl_reloadlua or
-- reloadlua replaces hooks in place and does not duplicate hooks or links.

-- Crafting stations (sources): a Fabricator component and any one of these tags...
local SOURCE_TAGS = {
    "workstation",
    "fabricator",
    "medicalfabricator",
}

-- ...or one of these prefab identifiers (the Descendant fabricators carry no tags of their own).
local SOURCE_IDENTIFIERS = {
    descendantfabricator = true,
    descendantmedicalfabricator = true,
}

-- Storage (targets): an ItemContainer and any one of these tags. toxcontainer is the toxic cabinet.
-- fishcontainer and medfabcab are the fisher's and diver-gatherer's workstations: their containers
-- hold the station's tools (the saved fisher station held only its diving knife) and anything stored
-- there; whether a work shift's catch lands in them is not known. Rancher (monsterfoodcontainer) and
-- farmer (farmingsupplies) stations hold creature feed and seeds, not crafting stock, and stay out.
local TARGET_TAGS = {
    "locker",
    "medcontainer",
    "outpoststoragecab",
    "outpostsupplycab",
    "toxcontainer",
    "fishcontainer",
    "medfabcab",
}

local EXCLUDED_TARGET_TAGS = {
    "outpostcrewcabinet",
}

local PLAYER_OUTPOST_TYPE = "playeroutpost"
local RESCAN_INTERVAL = 30 -- seconds between periodic rescans for newly placed stations or cabinets
-- Items classified per think during a periodic rescan. Measured on MoonSharp with 3000 stub items
-- (tests/run_tests.lua, "benchmark: periodic pass"): under 1 ms of work per think, and a pass of
-- 3000 / CLASSIFY_BATCH thinks plus one per station, about 2 s at 60 thinks per second.
local CLASSIFY_BATCH = 25

OutpostSupplyLines = {
    VERSION = "0.1.0",
    RESCAN_INTERVAL = RESCAN_INTERVAL,
    CLASSIFY_BATCH = CLASSIFY_BATCH,
    errors = {},
    notices = {},
    pass = nil,
    last_scan = nil,
    last_scan_added = 0,
    total_added = 0,
}

local OSL = OutpostSupplyLines

local function log(message)
    print("[OutpostSupplyLines] " .. tostring(message))
end

-- Logs each distinct error message once per round (on_round_end clears OSL.errors), so a failing
-- C# read never spams the console and a lasting fault is reported again next round.
local function log_error(context, err)
    local message = context .. ": " .. (tostring(err):match("^[^\r\n]*") or "")
    if OSL.errors[message] then return end
    OSL.errors[message] = true
    log("error in " .. message .. " (logged once per round)")
end

-- Logs `message` at most once per round for each `key`.
local function notice(key, message)
    if OSL.notices[key] then return end
    OSL.notices[key] = true
    log(message)
end

local function try(context, fn, ...)
    local ok, value = pcall(fn, ...)
    if ok then return value end
    log_error(context, value)
    return nil
end

local function is_player_outpost_location(location)
    if location == nil then return false end
    local loc_type = location.Type
    if loc_type == nil then return false end
    local id = loc_type.Identifier
    if id == nil then return false end
    return tostring(id):lower() == PLAYER_OUTPOST_TYPE
end

-- Returns the player-owned outpost submarine to link in, or nil when the current campaign location
-- is not a player outpost. The second result is true when both the campaign's current location and
-- the level's start location are a player outpost, so a nil outpost there can be reported. The game
-- sets Level.StartLocation to the campaign's current location and names/teams Level.StartOutpost
-- after it (Level.cs, GenerateOutposts), so StartOutpost is the current location's outpost; an NPC
-- outpost at the far end is never used.
local function get_player_outpost()
    local session = Game.GameSession
    if session == nil then return nil, false end
    local campaign = session.Campaign
    if campaign == nil then return nil, false end
    if not is_player_outpost_location(campaign.CurrentLocation) then return nil, false end

    local level = Level.Loaded
    if level == nil then return nil, false end
    if not is_player_outpost_location(level.StartLocation) then return nil, false end
    return level.StartOutpost, true
end

-- get_player_outpost with its failures logged: a throw is an error, and a player outpost without an
-- outpost submarine gets one line per round. Anywhere else stays silent.
local function find_outpost()
    local ok, outpost, at_player_outpost = pcall(get_player_outpost)
    if not ok then
        log_error("get_player_outpost", outpost)
        return nil
    end
    if outpost == nil and at_player_outpost then
        notice("no_outpost", "player outpost: Level.StartOutpost is nil, nothing linked.")
    end
    return outpost
end

local function has_any_tag(item, tags)
    for i = 1, #tags do
        if item.HasTag(tags[i]) then return true end
    end
    return false
end

-- A supplies cabinet or medical compartment the player builds is tagged "suppliescontainer" and
-- "detachable". The outpost's own medical compartments are not detachable and stay out.
local function is_built_supplies_container(item)
    return item.HasTag("suppliescontainer") and item.HasTag("detachable")
end

local function has_source_identifier(item)
    local prefab = item.Prefab
    if prefab == nil then return false end
    return SOURCE_IDENTIFIERS[tostring(prefab.Identifier):lower()] == true
end

local function is_source_workstation(item)
    if not has_any_tag(item, SOURCE_TAGS) and not has_source_identifier(item) then return false end
    return item.GetComponentString("Fabricator") ~= nil
end

local function is_target_container(item)
    if not has_any_tag(item, TARGET_TAGS) and not is_built_supplies_container(item) then return false end
    if has_any_tag(item, EXCLUDED_TARGET_TAGS) then return false end
    return item.GetComponentString("ItemContainer") ~= nil
end

local function read_identifier(item)
    return tostring(item.Prefab.Identifier)
end

-- Names an item in an error message: its prefab identifier when readable.
local function describe(item)
    local ok, id = pcall(read_identifier, item)
    if ok then return id end
    return "unreadable item"
end

-- A scan of one outpost: the stations and containers found so far, and the resume points of a
-- periodic pass. Items are held by reference, never by ID, since the game reuses entity IDs.
local function new_scan(outpost)
    return {
        outpost_id = outpost.ID,
        items = {},
        item_count = 0,
        next_item = 1,
        sources = {},
        targets = {},
        next_source = 1,
        added = 0,
    }
end

local function classify(scan, item)
    if item == nil or item.Removed == true then return end
    if is_source_workstation(item) then
        scan.sources[#scan.sources + 1] = item
    end
    if is_target_container(item) then
        scan.targets[#scan.targets + 1] = item
    end
end

-- One item that throws is skipped and reported; the scan goes on with the next.
local function classify_safely(scan, item)
    local ok, err = pcall(classify, scan, item)
    if not ok then log_error("classify " .. describe(item), err) end
end

-- Links `source` to every container in the scan it is not linked to yet. Removed is checked again
-- here because a periodic pass links some thinks after it classified.
local function link_source(scan, source)
    if #scan.targets == 0 or source.Removed == true then return end
    local existing = {}
    local linked_list = source.linkedTo
    if linked_list ~= nil then
        for linked in linked_list do
            if linked ~= nil then
                existing[linked.ID] = true
            end
        end
    end
    local source_id = source.ID
    for _, target in ipairs(scan.targets) do
        if target.Removed ~= true then
            local target_id = target.ID
            if target_id ~= source_id and not existing[target_id] then
                source.AddLinked(target)
                existing[target_id] = true
                scan.added = scan.added + 1
            end
        end
    end
end

-- One station that throws is skipped and reported; the links it already got are kept and counted.
local function link_safely(scan, source)
    local before = scan.added
    local ok, err = pcall(link_source, scan, source)
    OSL.total_added = OSL.total_added + (scan.added - before)
    if not ok then log_error("link " .. describe(source), err) end
end

local function finish_scan(scan)
    OSL.last_scan_added = scan.added
    if scan.added > 0 then
        log("linked " .. tostring(scan.added) .. " workstation-container pair(s).")
    end
    notice("summary", "player outpost: " .. tostring(#scan.sources) .. " stations, "
        .. tostring(#scan.targets) .. " containers")
    if #scan.sources == 0 then
        notice("no_sources", "player outpost: no crafting station found, nothing linked.")
    end
    if #scan.targets == 0 then
        notice("no_targets", "player outpost: no storage container found, nothing linked.")
    end
end

-- Returns the outpost's items as a Lua sequence and its length. Submarine.GetItems(false) is
-- Item.ItemList filtered in C# to items whose Submarine is this outpost, without docked or connected
-- subs (Submarine.cs GetItems / IsEntityFoundOnThisSub). MoonSharp hands that List<Item> to Lua as a
-- fresh table, which is used as is. Any other collection is copied with a bare for-in, counting with
-- a local: # on a table that is still growing is slow in MoonSharp (measured).
local function get_outpost_items(outpost)
    local list = outpost.GetItems(false)
    if type(list) == "table" then return list, #list end
    local items, count = {}, 0
    for item in list do
        count = count + 1
        items[count] = item
    end
    return items, count
end

-- Links every crafting workstation in the current player-owned outpost submarine to every eligible
-- storage container in that same submarine, all at once. Returns the number of new links added.
function OSL.rescan()
    local outpost = find_outpost()
    if outpost == nil then
        OSL.last_scan_added = 0
        return 0
    end

    local scan = new_scan(outpost)
    local items, count = get_outpost_items(outpost)
    for i = 1, count do
        classify_safely(scan, items[i])
    end
    for _, source in ipairs(scan.sources) do
        link_safely(scan, source)
    end
    finish_scan(scan)
    return scan.added
end

-- Starts a periodic rescan spread over the next thinks, resuming by index into the item list.
local function start_pass()
    local outpost = find_outpost()
    if outpost == nil then
        OSL.last_scan_added = 0
        return
    end
    local scan = new_scan(outpost)
    scan.items, scan.item_count = get_outpost_items(outpost)
    OSL.pass = scan
end

-- Does one think's share of a periodic rescan: classifies up to CLASSIFY_BATCH items, or else links
-- one station. Abandons the pass when the player outpost is no longer the submarine it started in.
local function step_pass(scan)
    OSL.pass = nil -- set again below while work remains, so a throw here ends the pass
    local outpost = find_outpost()
    if outpost == nil or outpost.ID ~= scan.outpost_id then return end

    if scan.next_item <= scan.item_count then
        local items = scan.items
        local last = math.min(scan.next_item + CLASSIFY_BATCH - 1, scan.item_count)
        for i = scan.next_item, last do
            classify_safely(scan, items[i])
        end
        scan.next_item = last + 1
    elseif scan.next_source <= #scan.sources then
        link_safely(scan, scan.sources[scan.next_source])
        scan.next_source = scan.next_source + 1
    end

    if scan.next_item <= scan.item_count or scan.next_source <= #scan.sources then
        OSL.pass = scan
    else
        finish_scan(scan)
    end
end

local function current_time()
    return try("Timer.GetTime", function() return Timer.GetTime() end)
end

local function on_round_start()
    OSL.pass = nil
    OSL.last_scan = current_time()
    try("roundStart", OSL.rescan)
end

local function on_think()
    if Game.Paused == true or Game.RoundStarted ~= true then return end
    if OSL.pass ~= nil then
        try("think", step_pass, OSL.pass)
        return
    end
    local now = current_time()
    if now == nil then return end
    if OSL.last_scan ~= nil and now >= OSL.last_scan and (now - OSL.last_scan) < OSL.RESCAN_INTERVAL then
        return
    end
    OSL.last_scan = now
    try("think", start_pass)
end

local function on_round_end()
    OSL.pass = nil
    OSL.last_scan = nil
    OSL.errors = {}
    OSL.notices = {}
end

Hook.Add("roundStart", "OutpostSupplyLines.roundStart", on_round_start)
Hook.Add("think", "OutpostSupplyLines.think", on_think)
Hook.Add("roundEnd", "OutpostSupplyLines.roundEnd", on_round_end)

if Game.RoundStarted == true then
    on_round_start()
end

log("loaded (v" .. OSL.VERSION .. ").")
