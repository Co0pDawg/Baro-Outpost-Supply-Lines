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
    "descendantfabricator",
    "descendantmedicalfabricator",
}

-- Storage (targets): an ItemContainer and any one of these tags. fishcontainer and medfabcab are the
-- fisher's and diver-gatherer's workstations, whose containers hold the catch the player would
-- otherwise carry. Rancher (monsterfoodcontainer) and farmer (farmingsupplies) stations hold creature
-- feed and seeds, not crafting stock, and stay out.
local TARGET_TAGS = {
    "locker",
    "medcontainer",
    "outpoststoragecab",
    "outpostsupplycab",
    "fishcontainer",
    "medfabcab",
}

-- ...or every tag of any one of these sets. A supplies cabinet the player builds has
-- "suppliescontainer,container,detachable" and no outpostsupplycab; bare suppliescontainer would also
-- match the outpost's medical compartments, so it needs detachable too.
local TARGET_TAG_SETS = {
    { "suppliescontainer", "detachable", },
}

local EXCLUDED_TARGET_TAGS = {
    "outpostcrewcabinet",
}

local PLAYER_OUTPOST_TYPE = "playeroutpost"
local RESCAN_INTERVAL = 30 -- seconds between periodic rescans for newly placed stations or cabinets

OutpostSupplyLines = {
    VERSION = "0.1.0",
    SOURCE_TAGS = SOURCE_TAGS,
    SOURCE_IDENTIFIERS = SOURCE_IDENTIFIERS,
    TARGET_TAGS = TARGET_TAGS,
    TARGET_TAG_SETS = TARGET_TAG_SETS,
    EXCLUDED_TARGET_TAGS = EXCLUDED_TARGET_TAGS,
    RESCAN_INTERVAL = RESCAN_INTERVAL,
    errors = {},
    last_scan = nil,
    last_scan_added = 0,
    total_added = 0,
}

local OSL = OutpostSupplyLines

local function log(message)
    print("[OutpostSupplyLines] " .. tostring(message))
end

-- Logs each distinct error message once so a failing C# read never spams the console.
local function log_error(context, err)
    local message = context .. ": " .. (tostring(err):match("^[^\r\n]*") or "")
    if OSL.errors[message] then return end
    OSL.errors[message] = true
    log("error (logged once) in " .. message)
end

local function try(context, fn)
    local ok, value = pcall(fn)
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

-- Returns the player-owned outpost submarine to link in, or nil when the current
-- campaign location is not a player outpost. The game sets Level.StartLocation to the campaign's
-- current location and names/teams Level.StartOutpost after it (Level.cs, GenerateOutposts), so
-- StartOutpost is the current location's outpost; an NPC outpost at the far end is never used.
local function get_player_outpost()
    local session = Game.GameSession
    if session == nil then return nil end
    local campaign = session.Campaign
    if campaign == nil then return nil end
    if not is_player_outpost_location(campaign.CurrentLocation) then return nil end

    local level = Level.Loaded
    if level == nil then return nil end
    if not is_player_outpost_location(level.StartLocation) then return nil end
    return level.StartOutpost
end

local function has_any_tag(item, tags)
    for i = 1, #tags do
        if item.HasTag(tags[i]) then return true end
    end
    return false
end

local function has_all_tags(item, tags)
    for i = 1, #tags do
        if not item.HasTag(tags[i]) then return false end
    end
    return true
end

local function has_any_tag_set(item, tag_sets)
    for i = 1, #tag_sets do
        if has_all_tags(item, tag_sets[i]) then return true end
    end
    return false
end

local function has_source_identifier(item)
    local prefab = item.Prefab
    if prefab == nil then return false end
    local id = tostring(prefab.Identifier):lower()
    for i = 1, #SOURCE_IDENTIFIERS do
        if id == SOURCE_IDENTIFIERS[i] then return true end
    end
    return false
end

local function is_source_workstation(item)
    if not has_any_tag(item, SOURCE_TAGS) and not has_source_identifier(item) then return false end
    return item.GetComponentString("Fabricator") ~= nil
end

local function is_target_container(item)
    if not has_any_tag(item, TARGET_TAGS) and not has_any_tag_set(item, TARGET_TAG_SETS) then return false end
    if has_any_tag(item, EXCLUDED_TARGET_TAGS) then return false end
    return item.GetComponentString("ItemContainer") ~= nil
end

-- Links every crafting workstation in the current player-owned outpost submarine to every eligible
-- storage container in that same submarine. Returns the number of new links added.
function OSL.rescan()
    local outpost = try("get_player_outpost", get_player_outpost)
    if outpost == nil then
        OSL.last_scan_added = 0
        return 0
    end

    -- Submarine.GetItems(false) is Item.ItemList filtered in C# to items whose Submarine is this
    -- outpost, without docked or connected subs (Submarine.cs GetItems / IsEntityFoundOnThisSub).
    local sources, targets = {}, {}
    for item in outpost.GetItems(false) do
        if item ~= nil and item.Removed ~= true then
            if is_source_workstation(item) then
                sources[#sources + 1] = item
            end
            if is_target_container(item) then
                targets[#targets + 1] = item
            end
        end
    end

    local added = 0
    if #targets > 0 then
        for _, source in ipairs(sources) do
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
            for _, target in ipairs(targets) do
                local target_id = target.ID
                if target_id ~= source_id and not existing[target_id] then
                    source.AddLinked(target)
                    existing[target_id] = true
                    added = added + 1
                end
            end
        end
    end

    OSL.last_scan_added = added
    OSL.total_added = OSL.total_added + added
    if added > 0 then
        log("linked " .. tostring(added) .. " workstation-container pair(s).")
    end
    return added
end

local function current_time()
    return try("Timer.GetTime", function() return Timer.GetTime() end)
end

local function on_round_start()
    OSL.last_scan = current_time()
    local ok, err = pcall(OSL.rescan)
    if not ok then log_error("roundStart", err) end
end

local function on_think()
    if Game.Paused == true or Game.RoundStarted ~= true then return end
    local now = current_time()
    if now == nil then return end
    if OSL.last_scan ~= nil and now >= OSL.last_scan and (now - OSL.last_scan) < OSL.RESCAN_INTERVAL then
        return
    end
    OSL.last_scan = now
    local ok, err = pcall(OSL.rescan)
    if not ok then log_error("think", err) end
end

local function on_round_end()
    OSL.last_scan = nil
end

Hook.Add("roundStart", "OutpostSupplyLines.roundStart", on_round_start)
Hook.Add("think", "OutpostSupplyLines.think", on_think)
Hook.Add("roundEnd", "OutpostSupplyLines.roundEnd", on_round_end)

if Game.RoundStarted == true then
    on_round_start()
end

log("loaded (v" .. OSL.VERSION .. ").")
