-- Offline unit tests and benchmark for Outpost Supply Lines.
-- Run from the repo root with reference Lua (5.2 or later) or MoonSharp:
--   lua tests/run_tests.lua
--   pwsh -NoProfile -File tools/run_moonsharp.ps1
--
-- Loads the real Lua/Autorun/outpost_supply_lines.lua against stub game globals that model what
-- LuaCs/MoonSharp hand to Lua:
--   * C# collections (Submarine.GetItems(false), Item.ItemList, item.linkedTo) are iterated with a bare
--     for-in, so the stubs are function iterators, never tables, and have no GetEnumerator(). (In the
--     game MoonSharp converts an unregistered List<T> into a fresh Lua table, which a bare for-in also
--     walks there; reference Lua cannot walk a table that way, and the iterator keeps the mod from
--     indexing the collection directly.)
--   * Submarine.GetItems(false) returns the items whose Submarine is that sub, without docked or
--     connected subs (Submarine.cs GetItems -> GetEntities -> IsEntityFoundOnThisSub). Both it and
--     Item.ItemList count as a scan (world.scans).
--   * Engine objects are userdata: every read of item.Submarine returns a fresh object, so only IDs
--     compare equal. Methods are called with a dot (item.HasTag("x")).
--   * item.AddLinked(other) appends to linkedTo without deduplicating (LuaCs BarotraumaExtensions.cs,
--     MapEntityExtensions.AddLinked).
--   * Location.Type.Identifier keeps the prefab's case ("PlayerOutpost", DLC Map/locationTypes.xml).
--   * Level.StartLocation is the campaign's current location and Level.StartOutpost its outpost
--     (Level.cs GenerateOutposts; GameSession.StartLocation => Map.CurrentLocation).
--   * The think hook fires while the game is paused; Timer.GetTime keeps running then.
--   * opts.items_as_table makes Submarine.GetItems(false) return a fresh Lua table, as MoonSharp does
--     in game with an unregistered List<T> (measured on the LuaCs MoonSharp DLL).
--   * opts.throw_on on a stub item names a member whose read throws, to model a failing C# call.

local script_dir = (arg and arg[0] or ""):match("^(.*)[/\\][^/\\]*$") or "."
local mod_dir = script_dir .. "/../OutpostSupplyLines"
local script_path = mod_dir .. "/Lua/Autorun/outpost_supply_lines.lua"

local real_print = print
local passed, failed = 0, 0
local current = "?"

local function check(name, condition, detail)
    if condition then
        passed = passed + 1
    else
        failed = failed + 1
        real_print("FAIL [" .. current .. "] " .. name .. (detail and (": " .. detail) or ""))
    end
end

local function eq(name, got, want)
    check(name, got == want, "got " .. tostring(got) .. ", want " .. tostring(want))
end

-- Stub world --------------------------------------------------------------------------------------

local world
local next_entity_id = 20000

local function new_id()
    next_entity_id = next_entity_id + 1
    return next_entity_id
end

-- Function iterator over a snapshot of a list, matching MoonSharp iteration of a C# List<T>.
local function enumerate(list)
    local snapshot = {}
    for i = 1, #list do snapshot[i] = list[i] end
    local idx = 0
    return function()
        idx = idx + 1
        return snapshot[idx]
    end
end

local function new_identifier(value)
    return setmetatable({}, {
        __tostring = function() return value end,
    })
end

local function new_location(type_id)
    if type_id == nil then return nil end
    return setmetatable({}, {
        __index = function(_, key)
            if key == "Type" then
                return setmetatable({}, {
                    __index = function(_, tkey)
                        if tkey == "Identifier" then return new_identifier(type_id) end
                        return nil
                    end,
                })
            end
            return nil
        end,
    })
end

local function new_submarine(name)
    local sub = { raw = { ID = new_id(), Name = name, }, }
    local function get_items(also_connected)
        if also_connected ~= false then error("GetItems must be called with false") end
        world.scans = world.scans + 1
        -- The game filters in C#; the stub keeps a per-sub list so the filter costs no Lua time.
        local own = world.by_sub[sub] or {}
        if world.items_as_table then
            local copy = {}
            for i = 1, #own do copy[i] = own[i] end
            return copy
        end
        return enumerate(own)
    end
    function sub.proxy()
        return setmetatable({}, {
            __index = function(_, key)
                if key == "ID" then return sub.raw.ID end
                if key == "GetItems" then return get_items end
                return nil
            end,
        })
    end
    return sub
end

local function parse_tags(tag_string)
    local set = {}
    for tag in (tag_string or ""):gmatch("[^,]+") do
        set[tag:lower()] = true
    end
    return set
end

local function new_item(opts)
    local raw = {
        ID = opts.id or new_id(),
        identifier = opts.identifier or "item",
        tags = parse_tags(opts.tags),
        components = {},
        sub = opts.sub,
        removed = opts.removed == true,
        linked = {},
        throw_on = opts.throw_on,
    }
    for _, comp in ipairs(opts.components or {}) do
        raw.components[comp] = { __component = comp, }
    end
    local function has_tag(tag)
        if tag == nil then error("HasTag received nil") end
        return raw.tags[tostring(tag):lower()] == true
    end
    local function get_component_string(comp_name)
        if comp_name == nil then error("GetComponentString received nil") end
        return raw.components[comp_name]
    end
    local function add_linked(other)
        if other == nil then error("AddLinked received nil") end
        raw.linked[#raw.linked + 1] = other
    end
    local proxy = setmetatable({}, {
        __index = function(_, key)
            if key == raw.throw_on then error("stub " .. key .. " failed\nstack") end
            if key == "ID" then return raw.ID end
            if key == "Removed" then return raw.removed end
            if key == "Submarine" then
                if raw.sub == nil then return nil end
                return raw.sub.proxy()
            end
            if key == "Prefab" then return { Identifier = new_identifier(raw.identifier), } end
            if key == "HasTag" then return has_tag end
            if key == "GetComponentString" then return get_component_string end
            if key == "linkedTo" then return enumerate(raw.linked) end
            if key == "AddLinked" then return add_linked end
            return nil
        end,
        __newindex = function(_, key)
            error("mod must not write Item." .. tostring(key))
        end,
    })
    world.raw[proxy] = raw
    world.by_id[raw.ID] = proxy
    world.items[#world.items + 1] = proxy
    if raw.sub ~= nil then
        local own = world.by_sub[raw.sub] or {}
        own[#own + 1] = proxy
        world.by_sub[raw.sub] = own
    end
    return proxy, raw
end

-- Returns { [target ID] = times linked } and the total number of links on an item.
local function linked_ids(item_proxy)
    local raw = world.raw[item_proxy]
    local set, count = {}, 0
    for _, target in ipairs(raw.linked) do
        local tid = target.ID
        set[tid] = (set[tid] or 0) + 1
        count = count + 1
    end
    return set, count
end

local function install_stubs(opts)
    world = {
        time = opts.time or 100,
        hooks = {},
        printed = {},
        items = {},
        raw = {},
        by_id = {},
        by_sub = {},
        scans = 0,
        items_as_table = opts.items_as_table == true,
        paused = opts.paused == true,
        round_started = opts.round_started == true,
        is_campaign = opts.campaign ~= false,
        current_location = opts.current_location,
        start_location = opts.start_location or opts.current_location,
        end_location = opts.end_location,
        start_outpost = opts.start_outpost,
        end_outpost = opts.end_outpost,
    }

    CLIENT = opts.client ~= false
    SERVER = opts.server == true

    Game = setmetatable({
        IsMultiplayer = opts.multiplayer == true,
        IsSingleplayer = opts.multiplayer ~= true,
    }, {
        __index = function(_, key)
            if key == "Paused" then return world.paused end
            if key == "RoundStarted" then return world.round_started end
            if key == "GameSession" then
                return setmetatable({}, {
                    __index = function(_, skey)
                        if skey == "Campaign" then
                            if not world.is_campaign then return nil end
                            return setmetatable({}, {
                                __index = function(_, ckey)
                                    if ckey == "CurrentLocation" then
                                        return new_location(world.current_location)
                                    end
                                    return nil
                                end,
                            })
                        end
                        return nil
                    end,
                })
            end
            return nil
        end,
    })

    Level = setmetatable({}, {
        __index = function(_, key)
            if key == "Loaded" then
                if opts.no_level then return nil end
                return setmetatable({}, {
                    __index = function(_, lkey)
                        if lkey == "StartLocation" then return new_location(world.start_location) end
                        if lkey == "EndLocation" then return new_location(world.end_location) end
                        if lkey == "StartOutpost" then
                            return world.start_outpost and world.start_outpost.proxy() or nil
                        end
                        if lkey == "EndOutpost" then
                            return world.end_outpost and world.end_outpost.proxy() or nil
                        end
                        return nil
                    end,
                })
            end
            return nil
        end,
    })

    Item = setmetatable({}, {
        __index = function(_, key)
            if key == "ItemList" then
                world.scans = world.scans + 1
                return enumerate(world.items)
            end
            return nil
        end,
    })

    Timer = {
        GetTime = function() return world.time end,
    }

    Hook = {
        Add = function(event, name, fn)
            world.hooks[event] = world.hooks[event] or {}
            world.hooks[event][name] = fn
        end,
    }

    print = function(...)
        local parts = {}
        for i = 1, select("#", ...) do parts[#parts + 1] = tostring(select(i, ...)) end
        world.printed[#world.printed + 1] = table.concat(parts, " ")
    end
end

local function run_script()
    local chunk = assert(loadfile(script_path))
    chunk()
end

local function load_mod(opts)
    install_stubs(opts or {})
    OutpostSupplyLines = nil
    run_script()
end

local function fire_hook(event)
    local group = world.hooks[event]
    if group == nil then return end
    local names = {}
    for name in pairs(group) do names[#names + 1] = name end
    table.sort(names)
    for _, name in ipairs(names) do group[name]() end
end

local function count_hooks(event)
    local group = world.hooks[event]
    if group == nil then return 0 end
    local n = 0
    for _ in pairs(group) do n = n + 1 end
    return n
end

-- Fires think until the periodic pass in progress ends; returns the number of thinks, or nil when
-- the pass is still running after `limit` thinks.
local function drive_pass(limit)
    local thinks = 0
    while OutpostSupplyLines.pass ~= nil do
        if thinks >= (limit or 1000) then return nil end
        fire_hook("think")
        thinks = thinks + 1
    end
    return thinks
end

-- Number of captured log lines that contain `text`.
local function count_printed(text)
    local n = 0
    for _, line in ipairs(world.printed) do
        if line:find(text, 1, true) then n = n + 1 end
    end
    return n
end

-- Real Randkluft fixture -------------------------------------------------------------------------
-- Every workstation, fabricator, vending machine, research device and container in the Randkluft
-- (PlayerOutpost) block of the user's save (gamesession.xml, <location name="Randkluft">): saved ID,
-- prefab identifier and saved tags, unchanged. Components come from each prefab in the installed
-- game (the DLC copy where H&H overrides it; op_vendingmachine2 inherits op_vendingmachine1).

local RANDKLUFT_ITEMS = {
    { 3167, "op_vendingmachine1", "vendingmachine,light", },
    { 3168, "op_vendingmachine2", "vendingmachine,light", },
    { 3273, "coilgunammoshelf", "container,ammoboxcontainer", },
    { 3362, "divingsuitlocker", "oxygentankrefiller,divingsuitcontainer,container,divingsuitcontainerwindow", },
    { 3363, "divingsuitlocker", "oxygentankrefiller,divingsuitcontainer,container,divingsuitcontainerwindow", },
    { 3364, "oxygentankshelf2", "oxygentankrefiller,container,oxygentankcontainer", },
    { 3365, "oxygentankshelf2", "oxygentankrefiller,container,oxygentankcontainer", },
    { 3478, "mediumsteelcabinet", "container,locker,outpostengcab", },
    { 3496, "fabricator", "dontsellitems,donttakeitems,light,fabricator,largeswappabledevice", },
    { 3504, "divingsuitlocker", "oxygentankrefiller,divingsuitcontainer,container,divingsuitcontainerwindow", },
    { 3505, "oxygentankshelf2", "oxygentankrefiller,container,oxygentankcontainer", },
    { 3654, "mechanicsworkstation", "mechanicfabricator,workstation", },
    { 3655, "electriciansworkstation", "electricianfabricator,workstation", },
    { 3711, "submarineupgraderworkstation", "workstation", },
    { 3857, "submarinemerchantworkstation", "workstation", },
    { 3950, "outpostmanagerworkstation", "outpostmanagement,workstation", },
    { 3953, "securesteelcabinet", "container,securecontainer,locker,outpostarmcab,outpostsecarmcab,admincabinet", },
    { 3977, "hrworkstation", "newdwellergathering,workstation", },
    { 4251, "doctorsworkstation", "workstation", },
    { 4252, "medicalfabricator", "dontsellitems,donttakeitems,light,medicalfabricator,largeswappabledevice", },
    { 4255, "op_vendingmachine2", "vendingmachine,light", },
    { 4257, "medcabinet", "container,medcontainer", },
    { 4437, "opdeco_cabinetsdorm", "container,outpostcrewcabinet", },
    { 4471, "opdeco_cabinetsdorm", "container,outpostcrewcabinet", },
    { 4516, "op_vendingmachine2", "vendingmachine,light", },
    { 4517, "op_vendingmachine1", "vendingmachine,light", },
    { 4536, "oxygentankshelf2", "oxygentankrefiller,container,oxygentankcontainer", },
    { 4537, "divingsuitlocker", "oxygentankrefiller,divingsuitcontainer,container,divingsuitcontainerwindow", },
    { 4651, "storefrontworkstation", "workstation", },
    { 4696, "opdeco_medcompartment1", "suppliescontainer,container,outpostmedcompartment,researchcontainer", },
    { 4698, "opdeco_medcompartment1", "suppliescontainer,container,outpostmedcompartment", },
    { 4699, "opdeco_medcompartment1", "suppliescontainer,container,outpostmedcompartment", },
    { 4700, "opdeco_medcompartment1", "suppliescontainer,container,outpostmedcompartment,researchcontainer", },
    { 4701, "opdeco_medcompartment1", "suppliescontainer,container,outpostmedcompartment", },
    { 4702, "opdeco_medcompartment1", "suppliescontainer,container,outpostmedcompartment", },
    { 4703, "opdeco_medcompartment1", "suppliescontainer,container,outpostmedcompartment,researchcontainer", },
    { 4704, "opdeco_medcompartment1", "suppliescontainer,container,outpostmedcompartment", },
    { 4864, "op_researchtable", "light", },
    { 4928, "op_researchterminal", "light,geneticresearchstation", },
    { 4946, "op_researchcontainmenttank3", "light,portaldevice", },
    { 4963, "op_researchcontainmenttank3", "light", },
    { 5076, "steelcabinet", "container,locker,plantcontainer,foodcontainer", },
    { 5353, "farmerworkstation", "farmingsupplies,workstation", },
    { 5382, "steelcabinet", "container,locker,fishcontainer,foodcontainer,outpoststoragecab", },
    { 5383, "securesteelcabinet", "container,securecontainer,locker,outpostsecarmcab,outpostarmcab", },
    { 5384, "crateshelf", "container,cargocontainer", },
    { 5587, "opdeco_cabinetsdorm", "container,outpostcrewcabinet", },
    { 5588, "opdeco_cabinetsdorm", "container,outpostcrewcabinet", },
    { 5616, "oxygentankshelf2", "oxygentankrefiller,container,oxygentankcontainer", },
    { 5617, "divingsuitlocker", "oxygentankrefiller,divingsuitcontainer,container,divingsuitcontainerwindow", },
    { 5618, "oxygentankshelf2", "oxygentankrefiller,container,oxygentankcontainer", },
    { 5619, "divingsuitlocker", "oxygentankrefiller,divingsuitcontainer,container,divingsuitcontainerwindow", },
    { 5690, "suppliescabinet", "suppliescontainer,container,outpostsupplycab", },
    { 5757, "coilgunammoshelf", "container,ammoboxcontainer", },
    { 5903, "divergathererworkstation", "medfabcab,workstation,detachable", },
    { 5955, "securityworkstation", "workstation,detachable", },
    { 6070, "securityammoworkstation", "securityfabricator,workstation,detachable", },
    { 6071, "farmerworkstation", "farmingsupplies,workstation,detachable", },
    { 6185, "fisherworkstation", "harpoongunholder,fishcontainer,workstation,detachable", },
    { 6187, "farmerworkstation", "farmingsupplies,workstation,detachable", },
    { 6448, "coilgunammoshelf", "container,ammoboxcontainer", },
    { 6493, "suppliescabinet", "suppliescontainer,container,outpostsupplycab", },
    { 6861, "metalcrate", "allowcleanup,crate", },
    { 6862, "metalcrate", "allowcleanup,crate", },
    { 6863, "oxygentankshelf2", "oxygentankrefiller,container,oxygentankcontainer,detachable", },
    { 6864, "oxygentankshelf2", "oxygentankrefiller,container,oxygentankcontainer,detachable", },
    { 6865, "divingsuitlocker", "oxygentankrefiller,divingsuitcontainer,container,divingsuitcontainerwindow,detachable", },
    { 6866, "divingsuitlocker", "oxygentankrefiller,divingsuitcontainer,container,divingsuitcontainerwindow,detachable", },
    { 6867, "chefsworkstation", "workstation,detachable", },
    { 6917, "opdeco_cabinetsdorm", "container,detachable", },
    { 6918, "suppliescabinet", "suppliescontainer,container,detachable", },
    { 6919, "opdeco_cabinetsdorm", "container,detachable", },
    { 6920, "minerworkstation", "mine,workstation,detachable", },
    { 6975, "metalcrate", "allowcleanup,crate", },
    { 6976, "metalcrate", "allowcleanup,crate", },
    { 7016, "metalcrate", "allowcleanup,crate", },
    { 7038, "steelcabinet", "container,locker,detachable", },
    { 7039, "mediumsteelcabinet", "container,locker,detachable", },
    { 7561, "opdeco_medcompartment3", "suppliescontainer,container", },
    { 7562, "opdeco_medcompartment3", "suppliescontainer,container", },
}

local FAB = { "Fabricator", "ItemContainer", }
local WORK = { "WorkstationComponent", }
local WORK_CONTAINER = { "ItemContainer", "WorkstationComponent", }
local CONTAINER = { "ItemContainer", }
local PREFAB_COMPONENTS = {
    chefsworkstation = { "Fabricator", "ItemContainer", "WorkstationComponent", },
    electriciansworkstation = { "Fabricator", "ItemContainer", "WorkstationComponent", },
    fabricator = FAB,
    medicalfabricator = FAB,
    op_vendingmachine1 = FAB,
    op_vendingmachine2 = FAB,
    op_researchterminal = { "Deconstructor", "ItemContainer", },
    op_researchtable = {},
    op_researchcontainmenttank3 = {},
    mechanicsworkstation = WORK,
    doctorsworkstation = WORK,
    hrworkstation = WORK,
    minerworkstation = WORK,
    outpostmanagerworkstation = WORK,
    storefrontworkstation = WORK,
    submarinemerchantworkstation = WORK,
    submarineupgraderworkstation = WORK,
    securityammoworkstation = WORK,
    farmerworkstation = WORK_CONTAINER,
    fisherworkstation = WORK_CONTAINER,
    divergathererworkstation = WORK_CONTAINER,
    securityworkstation = WORK_CONTAINER,
    steelcabinet = CONTAINER,
    mediumsteelcabinet = CONTAINER,
    medcabinet = CONTAINER,
    suppliescabinet = CONTAINER,
    securesteelcabinet = CONTAINER,
    opdeco_cabinetsdorm = CONTAINER,
    opdeco_medcompartment1 = CONTAINER,
    opdeco_medcompartment3 = CONTAINER,
    divingsuitlocker = CONTAINER,
    oxygentankshelf2 = CONTAINER,
    coilgunammoshelf = CONTAINER,
    crateshelf = CONTAINER,
    metalcrate = CONTAINER,
}

-- Expected classification, written out by ID rather than recomputed from the rule.
-- Sources: both workstations (chef, electrician) and both fabricators.
local EXPECTED_SOURCES = { 6867, 3655, 3496, 4252, }
-- Targets: the storage cabinet kinds (steel, medium steel, medical, supplies) plus secure cabinets,
-- including the player-built supplies cabinet 6918 (suppliescontainer,container,detachable), and the
-- gatherer stations' containers: fisher 6185 (fishcontainer) and diver-gatherer 5903 (medfabcab).
local EXPECTED_TARGETS = { 5076, 5382, 7038, 3478, 7039, 4257, 5690, 6493, 6918, 3953, 5383, 6185, 5903, }
-- The detachable or suppliescontainer containers in the save that are not storage. The detachable
-- workstations that are not storage (security 5955, ammo 6070, miner 6920; the farmers 6071 and 6187
-- are listed in their own scenario) are not; the first scenario's "links only expected targets" check
-- covers every item.
local DETACHABLE_OR_SUPPLIES_NON_TARGETS = { 6917, 6919, 6863, 6864, 6865, 6866, 4696, 4698, 4699, 4700, 4701,
    4702, 4703, 4704, 7561, 7562, }

local function id_set(list)
    local set = {}
    for _, id in ipairs(list) do set[id] = true end
    return set
end

-- Builds the Randkluft items in `sub`, with the one link the save already has (fabricator 3496 ->
-- steelcabinet 7038, `linked="7038"` in the save; the cabinet links back with `linked="3496"`).
local function build_randkluft(sub)
    for _, row in ipairs(RANDKLUFT_ITEMS) do
        local components = PREFAB_COMPONENTS[row[2]]
        assert(components ~= nil, "no components listed for " .. row[2])
        new_item({ id = row[1], identifier = row[2], tags = row[3], components = components, sub = sub, })
    end
    local fab_raw = world.raw[world.by_id[3496]]
    fab_raw.linked[#fab_raw.linked + 1] = world.by_id[7038]
    local cab_raw = world.raw[world.by_id[7038]]
    cab_raw.linked[#cab_raw.linked + 1] = world.by_id[3496]
end

local function player_outpost_opts(outpost, extra)
    local opts = {
        current_location = "PlayerOutpost",
        start_outpost = outpost,
    }
    for k, v in pairs(extra or {}) do opts[k] = v end
    return opts
end

local function label(id)
    return world.raw[world.by_id[id]].identifier .. "#" .. tostring(id)
end

-- Scenarios ---------------------------------------------------------------------------------------

local scenarios = {}
local function scenario(name, fn)
    scenarios[#scenarios + 1] = { name = name, fn = fn, }
end

-- Asserts the links on every Randkluft item after one scan of the fixture: each expected source links
-- each expected target exactly once, and nothing else is linked.
local function assert_randkluft_links()
    local sources, targets = id_set(EXPECTED_SOURCES), id_set(EXPECTED_TARGETS)
    -- 4 sources x 13 targets, minus the fabricator -> 7038 link the save already has.
    eq("new links added", OutpostSupplyLines.last_scan_added, 4 * 13 - 1)

    for _, row in ipairs(RANDKLUFT_ITEMS) do
        local id = row[1]
        local ids, total = linked_ids(world.by_id[id])
        if sources[id] then
            eq(label(id) .. " link count", total, #EXPECTED_TARGETS)
            for _, tid in ipairs(EXPECTED_TARGETS) do
                eq(label(id) .. " -> " .. label(tid), ids[tid], 1)
            end
        elseif id == 7038 then
            eq("steelcabinet#7038 keeps only its saved back-link", total, 1)
        else
            eq(label(id) .. " gets no links", total, 0)
        end
    end

    -- No item outside the expected targets is linked by any source.
    for _, sid in ipairs(EXPECTED_SOURCES) do
        local ids = linked_ids(world.by_id[sid])
        for tid in pairs(ids) do
            check(label(sid) .. " links only expected targets", targets[tid] == true, "linked " .. label(tid))
        end
    end
end

scenario("Randkluft: sources link to every storage cabinet and nothing else", function()
    for _, as_table in ipairs({ false, true, }) do
        local randkluft = new_submarine("Randkluft")
        load_mod(player_outpost_opts(randkluft, { items_as_table = as_table, }))
        build_randkluft(randkluft)
        fire_hook("roundStart")
        assert_randkluft_links()
    end
end)

scenario("Randkluft: vending machines, research devices and non-crafting workstations get no links", function()
    local randkluft = new_submarine("Randkluft")
    load_mod(player_outpost_opts(randkluft))
    build_randkluft(randkluft)
    -- Worst case from the brief: a Descendant research station carrying a Fabricator component.
    local research = new_item({
        identifier = "descendantresearchstation",
        tags = "light,geneticresearchstation",
        components = { "Fabricator", "ItemContainer", "WorkstationComponent", },
        sub = randkluft,
    })
    fire_hook("roundStart")
    for _, id in ipairs({ 3167, 3168, 4255, 4516, 4517, 4928, 3654, 6070, 5353, 6185, 5903, 4251, }) do
        local _, total = linked_ids(world.by_id[id])
        eq(label(id) .. " gets no links", total, 0)
    end
    local _, research_total = linked_ids(research)
    eq("descendantresearchstation with a Fabricator gets no links", research_total, 0)
end)

scenario("Randkluft: crew cabinets, lockers, shelves, crates, med compartments, farmer/rancher stations never targets", function()
    local randkluft = new_submarine("Randkluft")
    load_mod(player_outpost_opts(randkluft))
    build_randkluft(randkluft)
    -- Not in the save: crew cabinets that also carry a target tag or tag set must still be excluded.
    local crew_locker = new_item({ identifier = "opdeco_cabinetsdorm", tags = "container,locker,outpostcrewcabinet",
        components = { "ItemContainer", }, sub = randkluft, })
    local crew_supplies = new_item({ identifier = "opdeco_cabinetsdorm",
        tags = "suppliescontainer,container,detachable,outpostcrewcabinet", components = { "ItemContainer", },
        sub = randkluft, })
    -- Rancher station: in the DLC, not in the save (tags from DLC Workstations.xml:3). Created before
    -- the scan runs, or the "never a target" assertion below could not fail.
    local rancher = new_item({ identifier = "ranchersworkstation", tags = "workstation,monsterfoodcontainer",
        components = { "ItemContainer", "WorkstationComponent", }, sub = randkluft, })
    fire_hook("roundStart")
    local never = { 4437, 4471, 5587, 5588, 3362, 3364, 6861, 7016, 5384, 3273, crew_locker.ID, crew_supplies.ID,
        5353, 6071, 6187, rancher.ID, }
    for _, id in ipairs(DETACHABLE_OR_SUPPLIES_NON_TARGETS) do never[#never + 1] = id end
    for _, sid in ipairs(EXPECTED_SOURCES) do
        local ids = linked_ids(world.by_id[sid])
        for _, tid in ipairs(never) do
            eq(label(sid) .. " not linked to " .. label(tid), ids[tid], nil)
        end
    end
end)

scenario("Randkluft: a second run adds nothing and leaves no duplicate", function()
    local randkluft = new_submarine("Randkluft")
    load_mod(player_outpost_opts(randkluft))
    build_randkluft(randkluft)
    fire_hook("roundStart")
    eq("second rescan adds 0", OutpostSupplyLines.rescan(), 0)
    -- A new round in the same outpost finds the saved links already present.
    fire_hook("roundEnd")
    fire_hook("roundStart")
    eq("next round adds 0", OutpostSupplyLines.last_scan_added, 0)
    for _, sid in ipairs(EXPECTED_SOURCES) do
        local ids, total = linked_ids(world.by_id[sid])
        eq(label(sid) .. " still has one link per target", total, #EXPECTED_TARGETS)
        for _, tid in ipairs(EXPECTED_TARGETS) do
            eq(label(sid) .. " -> " .. label(tid) .. " once", ids[tid], 1)
        end
    end
end)

scenario("Descendant fabricators link by identifier; research station and vending machines do not", function()
    local randkluft = new_submarine("Randkluft")
    load_mod(player_outpost_opts(randkluft))
    build_randkluft(randkluft)
    -- Not in the save. Modelled with no tags of their own (DLC DescendantDevices.xml:80-110 and :112-130 set
    -- none); components inherited from fabricator / medicalfabricator plus their own Fabricator element.
    local desc_fab = new_item({ identifier = "descendantfabricator", tags = "",
        components = { "Fabricator", "ItemContainer", }, sub = randkluft, })
    local desc_medfab = new_item({ identifier = "descendantmedicalfabricator", tags = "",
        components = { "Fabricator", "ItemContainer", }, sub = randkluft, })
    local research = new_item({ identifier = "descendantresearchstation", tags = "light,geneticresearchstation",
        components = { "Fabricator", "ItemContainer", "WorkstationComponent", }, sub = randkluft, })
    local untagged_other = new_item({ identifier = "deconstructor", tags = "",
        components = { "Fabricator", "ItemContainer", }, sub = randkluft, })
    -- Biofuel processor: tag and components from DLC PowerItems.xml:64-90 (a Fabricator and two
    -- ItemContainers). Its own generator consumes raw plants, so it is deliberately not linked.
    local biofuel = new_item({ identifier = "biofuelprocessor", tags = "biofuelfabricator",
        components = { "Fabricator", "ItemContainer", }, sub = randkluft, })
    fire_hook("roundStart")
    for _, sid in ipairs(EXPECTED_SOURCES) do
        eq(label(sid) .. " not linked to the biofuel processor", linked_ids(world.by_id[sid])[biofuel.ID], nil)
    end
    for _, fab in ipairs({ desc_fab, desc_medfab, }) do
        local ids, total = linked_ids(fab)
        eq(world.raw[fab].identifier .. " link count", total, #EXPECTED_TARGETS)
        for _, tid in ipairs(EXPECTED_TARGETS) do
            eq(world.raw[fab].identifier .. " -> " .. label(tid), ids[tid], 1)
        end
    end
    for _, item in ipairs({ research, untagged_other, biofuel, world.by_id[3167], world.by_id[3168], world.by_id[4255],
        world.by_id[4516], world.by_id[4517], world.by_id[4928], }) do
        local _, total = linked_ids(item)
        eq(world.raw[item].identifier .. "#" .. tostring(item.ID) .. " gets no links", total, 0)
    end
end)

scenario("location type is not playeroutpost: nothing happens and no item is scanned", function()
    for _, loc_type in ipairs({ "City", "Outpost", "Research", "Military", "Mine", "BuddingOutpost",
        "DescendantOutpost", "Abandoned", }) do
        local outpost = new_submarine(loc_type)
        load_mod({ current_location = loc_type, start_outpost = outpost, round_started = true, })
        build_randkluft(outpost)
        fire_hook("roundStart")
        world.time = world.time + 60
        fire_hook("think")
        eq(loc_type .. " adds 0 links", OutpostSupplyLines.total_added, 0)
        eq(loc_type .. " never scans items", world.scans, 0)
        local _, chef_links = linked_ids(world.by_id[6867])
        eq(loc_type .. " chef has 0 links", chef_links, 0)
        eq(loc_type .. " logs only the loaded line", #world.printed, 1)
    end
end)

scenario("current location is a player outpost but the level's start location is not: nothing, silently", function()
    local npc = new_submarine("NPC Outpost")
    load_mod({ current_location = "PlayerOutpost", start_location = "Outpost", start_outpost = npc,
        round_started = true, })
    build_randkluft(npc)
    fire_hook("roundStart")
    world.time = world.time + 60
    fire_hook("think")
    eq("adds 0 links", OutpostSupplyLines.total_added, 0)
    eq("never scans items", world.scans, 0)
    local _, chef_links = linked_ids(world.by_id[6867])
    eq("NPC chef has 0 links", chef_links, 0)
    eq("logs only the loaded line", #world.printed, 1)
end)

scenario("player outpost with no outpost submarine: one line per round, no scan", function()
    load_mod({ current_location = "PlayerOutpost", start_outpost = nil, round_started = true, })
    fire_hook("roundStart")
    for _ = 1, 3 do
        world.time = world.time + 31
        fire_hook("think")
    end
    eq("never scans items", world.scans, 0)
    eq("StartOutpost nil logged once this round", count_printed("Level.StartOutpost is nil"), 1)
    eq("no summary line", count_printed("stations,"), 0)
    fire_hook("roundEnd")
    fire_hook("roundStart")
    eq("logged again next round", count_printed("Level.StartOutpost is nil"), 2)
end)

scenario("travelling from an NPC location to the player outpost does not link either outpost", function()
    local npc = new_submarine("NPC Outpost")
    local randkluft = new_submarine("Randkluft")
    load_mod({
        current_location = "Outpost",
        end_location = "PlayerOutpost",
        start_outpost = npc,
        end_outpost = randkluft,
    })
    build_randkluft(randkluft)
    fire_hook("roundStart")
    eq("adds 0 links", OutpostSupplyLines.total_added, 0)
    eq("never scans items", world.scans, 0)
end)

scenario("not a campaign, or no level loaded: nothing happens", function()
    local outpost = new_submarine("Editor Outpost")
    load_mod(player_outpost_opts(outpost, { campaign = false, }))
    build_randkluft(outpost)
    fire_hook("roundStart")
    eq("non-campaign adds 0", OutpostSupplyLines.total_added, 0)
    eq("non-campaign never scans items", world.scans, 0)

    load_mod(player_outpost_opts(outpost, { no_level = true, }))
    build_randkluft(outpost)
    fire_hook("roundStart")
    eq("no level adds 0", OutpostSupplyLines.total_added, 0)
    eq("no level never scans items", world.scans, 0)
end)

scenario("only the player outpost submarine: docked player sub and NPC end outpost stay unlinked", function()
    local randkluft = new_submarine("Randkluft")
    local npc_city = new_submarine("NPC City")
    local player_sub = new_submarine("Orca 2")
    load_mod(player_outpost_opts(randkluft, { end_location = "City", end_outpost = npc_city, }))
    local chef = new_item({ identifier = "chefsworkstation", tags = "workstation",
        components = { "Fabricator", "ItemContainer", }, sub = randkluft, })
    local outpost_cab = new_item({ identifier = "steelcabinet", tags = "container,locker",
        components = { "ItemContainer", }, sub = randkluft, })
    local npc_fab = new_item({ identifier = "fabricator", tags = "fabricator",
        components = { "Fabricator", "ItemContainer", }, sub = npc_city, })
    local npc_cab = new_item({ identifier = "steelcabinet", tags = "container,locker",
        components = { "ItemContainer", }, sub = npc_city, })
    local sub_fab = new_item({ identifier = "fabricator", tags = "fabricator",
        components = { "Fabricator", "ItemContainer", }, sub = player_sub, })
    local sub_cab = new_item({ identifier = "steelcabinet", tags = "container,locker",
        components = { "ItemContainer", }, sub = player_sub, })
    local loose_cab = new_item({ identifier = "steelcabinet", tags = "container,locker",
        components = { "ItemContainer", }, sub = nil, })

    fire_hook("roundStart")

    local ids, total = linked_ids(chef)
    eq("outpost chef links 1 cabinet", total, 1)
    eq("outpost chef -> outpost cab", ids[outpost_cab.ID], 1)
    eq("outpost chef not -> NPC cab", ids[npc_cab.ID], nil)
    eq("outpost chef not -> player sub cab", ids[sub_cab.ID], nil)
    eq("outpost chef not -> item outside any sub", ids[loose_cab.ID], nil)
    local _, npc_total = linked_ids(npc_fab)
    eq("NPC fabricator gets 0 links", npc_total, 0)
    local _, sub_total = linked_ids(sub_fab)
    eq("player sub fabricator gets 0 links", sub_total, 0)
end)

scenario("think: rescans at most every 30 s, never while paused, and links a newly built cabinet", function()
    local randkluft = new_submarine("Randkluft")
    load_mod(player_outpost_opts(randkluft, { time = 100, round_started = true, }))
    local chef = new_item({ identifier = "chefsworkstation", tags = "workstation",
        components = { "Fabricator", "ItemContainer", }, sub = randkluft, })
    local cab1 = new_item({ identifier = "steelcabinet", tags = "container,locker",
        components = { "ItemContainer", }, sub = randkluft, })
    fire_hook("roundStart")
    eq("round start links 1", OutpostSupplyLines.last_scan_added, 1)
    local reads = world.scans

    world.time = 110
    local cab2 = new_item({ identifier = "medcabinet", tags = "container,medcontainer",
        components = { "ItemContainer", }, sub = randkluft, })
    for _ = 1, 100 do fire_hook("think") end
    eq("100 frames at +10 s do not scan", world.scans, reads)

    world.time = 135
    world.paused = true
    fire_hook("think")
    eq("paused at +35 s does not scan", world.scans, reads)

    world.paused = false
    fire_hook("think")
    eq("unpaused at +35 s scans once", world.scans, reads + 1)
    check("the rescan is a pass spread over thinks", OutpostSupplyLines.pass ~= nil)
    check("the pass ends", drive_pass() ~= nil)
    eq("the pass reads the item list once", world.scans, reads + 1)
    eq("only the new cabinet is linked", OutpostSupplyLines.last_scan_added, 1)
    local ids, total = linked_ids(chef)
    eq("chef has 2 links", total, 2)
    eq("cab1 once", ids[cab1.ID], 1)
    eq("cab2 once", ids[cab2.ID], 1)

    world.time = 164
    fire_hook("think")
    eq("+29 s after the rescan does not scan", world.scans, reads + 1)
    world.time = 165
    fire_hook("think")
    eq("+30 s after the rescan scans", world.scans, reads + 2)
    check("the second pass ends", drive_pass() ~= nil)

    world.round_started = false
    world.time = 500
    fire_hook("think")
    eq("no scan between rounds", world.scans, reads + 2)
end)

scenario("client and server both link; cl_reloadlua mid-round adds no hook and no link", function()
    for _, side in ipairs({ { client = true, server = false, }, { client = false, server = true, }, }) do
        local randkluft = new_submarine("Randkluft")
        load_mod(player_outpost_opts(randkluft, { client = side.client, server = side.server, multiplayer = true, }))
        build_randkluft(randkluft)
        fire_hook("roundStart")
        local side_name = side.client and "client" or "server"
        eq(side_name .. " links", OutpostSupplyLines.last_scan_added, 51)

        -- A cabinet built before the reload: the reload's own scan must link it, once per station.
        local new_cab = new_item({ identifier = "steelcabinet", tags = "container,locker,detachable",
            components = { "ItemContainer", }, sub = randkluft, })
        local scans_before = world.scans
        world.round_started = true
        run_script()
        eq(side_name .. " roundStart hook not duplicated", count_hooks("roundStart"), 1)
        eq(side_name .. " think hook not duplicated", count_hooks("think"), 1)
        eq(side_name .. " roundEnd hook not duplicated", count_hooks("roundEnd"), 1)
        eq(side_name .. " reload rescans", world.scans, scans_before + 1)
        check(side_name .. " reload starts the rescan clock", OutpostSupplyLines.last_scan ~= nil)
        eq(side_name .. " reload links only the new cabinet, once per station", OutpostSupplyLines.last_scan_added,
            #EXPECTED_SOURCES)
        local chef_ids, chef_total = linked_ids(world.by_id[6867])
        eq(side_name .. " chef has 13 + 1 links", chef_total, 14)
        eq(side_name .. " chef -> new cabinet once", chef_ids[new_cab.ID], 1)
    end
end)

scenario("removed items, a station without a Fabricator, and an item that is both are handled", function()
    local randkluft = new_submarine("Randkluft")
    load_mod(player_outpost_opts(randkluft))
    local hybrid = new_item({ identifier = "hybrid_station", tags = "workstation,fishcontainer",
        components = { "Fabricator", "ItemContainer", }, sub = randkluft, })
    local no_fab = new_item({ identifier = "ranchersworkstation", tags = "workstation",
        components = { "ItemContainer", }, sub = randkluft, })
    local removed_cab = new_item({ identifier = "steelcabinet", tags = "container,locker",
        components = { "ItemContainer", }, sub = randkluft, removed = true, })
    local removed_fab = new_item({ identifier = "fabricator", tags = "fabricator",
        components = { "Fabricator", "ItemContainer", }, sub = randkluft, removed = true, })
    local no_container = new_item({ identifier = "lockerdecal", tags = "locker", components = {}, sub = randkluft, })
    local live_cab = new_item({ identifier = "steelcabinet", tags = "container,locker",
        components = { "ItemContainer", }, sub = randkluft, })

    fire_hook("roundStart")
    local ids, total = linked_ids(hybrid)
    eq("hybrid links live_cab only", total, 1)
    eq("hybrid -> live_cab", ids[live_cab.ID], 1)
    eq("hybrid not -> itself", ids[hybrid.ID], nil)
    eq("hybrid not -> removed cab", ids[removed_cab.ID], nil)
    eq("hybrid not -> locker-tagged item without ItemContainer", ids[no_container.ID], nil)
    local _, no_fab_total = linked_ids(no_fab)
    eq("workstation without a Fabricator gets 0 links", no_fab_total, 0)
    local _, removed_total = linked_ids(removed_fab)
    eq("removed fabricator gets 0 links", removed_total, 0)
end)

scenario("a C# read that throws is logged once per round and does not stop the hooks", function()
    local randkluft = new_submarine("Randkluft")
    load_mod(player_outpost_opts(randkluft, { round_started = true, }))
    build_randkluft(randkluft)
    Level = setmetatable({}, { __index = function() error("Level boom\nstack") end, })
    fire_hook("roundStart")
    world.time = world.time + 31
    fire_hook("think")
    eq("adds 0 links", OutpostSupplyLines.total_added, 0)
    eq("error logged once", count_printed("[OutpostSupplyLines] error in get_player_outpost: "), 1)
    eq("first line only", count_printed("stack"), 0)
    fire_hook("roundEnd")
    fire_hook("roundStart")
    eq("the same fault is logged again next round", count_printed("[OutpostSupplyLines] error in get_player_outpost"), 2)
end)

scenario("one item or station that throws is skipped and reported; the others still link", function()
    for _, periodic in ipairs({ false, true, }) do
        local mode = periodic and "periodic pass" or "round start"
        local randkluft = new_submarine("Randkluft")
        load_mod(player_outpost_opts(randkluft, { round_started = true, }))
        -- Created before the scan they are asserted on: a target whose HasTag throws, a station whose
        -- linkedTo throws, and an item whose Prefab and HasTag both throw (identifier unreadable).
        local bad_cab = new_item({ identifier = "brokencabinet", tags = "container,locker",
            components = { "ItemContainer", }, sub = randkluft, throw_on = "HasTag", })
        local bad_fab = new_item({ identifier = "brokenfabricator", tags = "fabricator",
            components = { "Fabricator", "ItemContainer", }, sub = randkluft, throw_on = "linkedTo", })
        new_item({ identifier = "anonymous", tags = "locker", components = { "ItemContainer", }, sub = randkluft,
            throw_on = "Prefab", })
        build_randkluft(randkluft)
        if periodic then
            world.time = world.time + 31
            fire_hook("think")
            check(mode .. " pass ends", drive_pass() ~= nil)
        else
            fire_hook("roundStart")
        end
        -- The 4 good sources x 13 targets, minus the saved link; the throwing station links nothing.
        eq(mode .. " links every other pair", OutpostSupplyLines.last_scan_added, 4 * 13 - 1)
        for _, sid in ipairs(EXPECTED_SOURCES) do
            local ids = linked_ids(world.by_id[sid])
            for _, tid in ipairs(EXPECTED_TARGETS) do
                eq(mode .. " " .. label(sid) .. " -> " .. label(tid), ids[tid], 1)
            end
            eq(mode .. " " .. label(sid) .. " not -> the throwing cabinet", ids[bad_cab.ID], nil)
        end
        local _, bad_fab_total = linked_ids(bad_fab)
        eq(mode .. " the throwing station gets no links", bad_fab_total, 0)
        eq(mode .. " classify error names the item", count_printed("error in classify brokencabinet: "), 1)
        eq(mode .. " link error names the station", count_printed("error in link brokenfabricator: "), 1)
        eq(mode .. " unreadable identifier is reported too", count_printed("error in classify unreadable item: "), 1)
    end
end)

scenario("toxic cabinets and player-built medical compartments are storage; the outpost's own compartments are not", function()
    local randkluft = new_submarine("Randkluft")
    load_mod(player_outpost_opts(randkluft))
    build_randkluft(randkluft)
    -- Tags from vanilla containers.xml:133 (toxcabinet), DLC DescendantContainers.xml:38
    -- (descendanttoxcabinet) and OutpostItems.xml:834 (opdeco_medcompartment1); a built item also
    -- carries "detachable", as every catalog-built item in the save does.
    local tox = new_item({ identifier = "toxcabinet", tags = "container,toxcontainer",
        components = { "ItemContainer", }, sub = randkluft, })
    local built_tox = new_item({ identifier = "toxcabinet", tags = "container,toxcontainer,detachable",
        components = { "ItemContainer", }, sub = randkluft, })
    local desc_tox = new_item({ identifier = "descendanttoxcabinet",
        tags = "container,toxcontainer,descendantcontainer,toxcabinet", components = { "ItemContainer", },
        sub = randkluft, })
    local built_medcomp = new_item({ identifier = "opdeco_medcompartment1",
        tags = "container,suppliescontainer,detachable", components = { "ItemContainer", }, sub = randkluft, })
    local outpost_medcomp = new_item({ identifier = "opdeco_medcompartment1", tags = "container,suppliescontainer",
        components = { "ItemContainer", }, sub = randkluft, })
    fire_hook("roundStart")
    for _, sid in ipairs(EXPECTED_SOURCES) do
        local ids = linked_ids(world.by_id[sid])
        eq(label(sid) .. " -> toxcabinet", ids[tox.ID], 1)
        eq(label(sid) .. " -> built toxcabinet", ids[built_tox.ID], 1)
        eq(label(sid) .. " -> descendanttoxcabinet", ids[desc_tox.ID], 1)
        eq(label(sid) .. " -> built medical compartment", ids[built_medcomp.ID], 1)
        eq(label(sid) .. " not -> the outpost's medical compartment", ids[outpost_medcomp.ID], nil)
    end
end)

scenario("think clock: a backwards clock rescans, a nil clock skips quietly, a nil round-start clock still rescans", function()
    local randkluft = new_submarine("Randkluft")
    load_mod(player_outpost_opts(randkluft, { time = 200, round_started = true, }))
    new_item({ identifier = "chefsworkstation", tags = "workstation", components = { "Fabricator", "ItemContainer", },
        sub = randkluft, })
    new_item({ identifier = "steelcabinet", tags = "container,locker", components = { "ItemContainer", },
        sub = randkluft, })
    fire_hook("roundStart")
    local reads = world.scans

    world.time = 150
    fire_hook("think")
    eq("a clock 50 s behind the last scan rescans", world.scans, reads + 1)
    drive_pass()

    world.time = nil
    for _ = 1, 5 do fire_hook("think") end
    eq("a nil clock never scans", world.scans, reads + 1)
    eq("a nil clock logs no error", count_printed("error in"), 0)

    -- Round start without a clock leaves last_scan nil; the first think with a clock rescans.
    fire_hook("roundEnd")
    fire_hook("roundStart")
    eq("round start without a clock still scans", world.scans, reads + 2)
    eq("round start without a clock leaves last_scan nil", OutpostSupplyLines.last_scan, nil)
    world.time = 300
    fire_hook("think")
    eq("the first think with a clock rescans", world.scans, reads + 3)
    eq("its time is the new last_scan", OutpostSupplyLines.last_scan, 300)
    eq("still no error", count_printed("error in"), 0)
end)

scenario("periodic pass: spread over several thinks, links the same set as the round-start scan", function()
    for _, as_table in ipairs({ false, true, }) do
        local randkluft = new_submarine("Randkluft")
        load_mod(player_outpost_opts(randkluft, { round_started = true, items_as_table = as_table, }))
        -- The outpost is empty at round start, so only the periodic pass can link the fixture.
        eq("round start links nothing", OutpostSupplyLines.last_scan_added, 0)
        local batch = OutpostSupplyLines.CLASSIFY_BATCH
        -- The timings are measured at 25; a much larger batch brings back the one-frame hitch.
        check("the classify batch stays small", batch <= 50)
        -- Enough decor ahead of the fixture that classification needs at least three batches.
        for i = 1, 2 * batch do
            new_item({ identifier = "decor_" .. i, tags = "smallitem,decorative", components = {}, sub = randkluft, })
        end
        build_randkluft(randkluft)
        local item_count = #world.by_sub[randkluft]

        world.time = world.time + 31
        local reads = world.scans
        fire_hook("think")
        eq("the first think reads the list once", world.scans, reads + 1)
        local _, chef_after_start = linked_ids(world.by_id[6867])
        eq("the first think links nothing", chef_after_start, 0)
        fire_hook("think")
        local _, chef_after_batch = linked_ids(world.by_id[6867])
        eq("one classify batch links nothing", chef_after_batch, 0)
        local thinks = drive_pass()
        check("the pass ends", thinks ~= nil)
        -- 1 fetch, ceil(items / batch) classify batches, then one think per station.
        local classify_thinks = math.ceil(item_count / batch)
        eq("thinks spent on the pass", 2 + (thinks or 0), 1 + classify_thinks + #EXPECTED_SOURCES)
        check("at least three classify thinks", classify_thinks >= 3)
        eq("the list is read once per pass", world.scans, reads + 1)
        assert_randkluft_links()
    end
end)

scenario("periodic pass: an item removed mid-pass is not linked, and a removed station links nothing", function()
    local randkluft = new_submarine("Randkluft")
    load_mod(player_outpost_opts(randkluft, { round_started = true, }))
    local chef = new_item({ identifier = "chefsworkstation", tags = "workstation",
        components = { "Fabricator", "ItemContainer", }, sub = randkluft, })
    local fab = new_item({ identifier = "fabricator", tags = "fabricator",
        components = { "Fabricator", "ItemContainer", }, sub = randkluft, })
    local keep = new_item({ identifier = "steelcabinet", tags = "container,locker",
        components = { "ItemContainer", }, sub = randkluft, })
    local gone_after_classify = new_item({ identifier = "medcabinet", tags = "container,medcontainer",
        components = { "ItemContainer", }, sub = randkluft, })
    world.time = world.time + 31
    fire_hook("think") -- fetch
    fire_hook("think") -- classify (fewer items than one batch)
    check("pass still running before linking", OutpostSupplyLines.pass ~= nil)
    world.raw[gone_after_classify].removed = true
    world.raw[fab].removed = true
    check("the pass ends", drive_pass() ~= nil)
    local ids, total = linked_ids(chef)
    eq("chef links only the kept cabinet", total, 1)
    eq("chef -> kept cabinet", ids[keep.ID], 1)
    eq("chef not -> cabinet removed mid-pass", ids[gone_after_classify.ID], nil)
    local _, fab_total = linked_ids(fab)
    eq("station removed mid-pass gets no links", fab_total, 0)
    eq("last_scan_added counts the one link", OutpostSupplyLines.last_scan_added, 1)
end)

-- Starts a periodic pass at Randkluft and classifies it fully, so the next think would link.
local function start_randkluft_pass(outpost)
    load_mod(player_outpost_opts(outpost, { round_started = true, }))
    build_randkluft(outpost)
    world.time = world.time + 31
    fire_hook("think") -- fetch
    local pass = OutpostSupplyLines.pass
    for _ = 1, 100 do -- classify
        if pass == nil or pass.next_item > pass.item_count then break end
        fire_hook("think")
    end
    check("pass reached linking", OutpostSupplyLines.pass ~= nil and OutpostSupplyLines.total_added == 0)
end

scenario("periodic pass: round end mid-pass abandons it and adds nothing afterwards", function()
    local randkluft = new_submarine("Randkluft")
    start_randkluft_pass(randkluft)
    fire_hook("roundEnd")
    eq("no pass after round end", OutpostSupplyLines.pass, nil)
    world.round_started = false
    for _ = 1, 20 do fire_hook("think") end
    eq("nothing linked after round end", OutpostSupplyLines.total_added, 0)
    local _, chef_total = linked_ids(world.by_id[6867])
    eq("chef has no links", chef_total, 0)
end)

scenario("periodic pass: a new round start replaces the pass in progress", function()
    local randkluft = new_submarine("Randkluft")
    start_randkluft_pass(randkluft)
    fire_hook("roundStart")
    eq("no pass after round start", OutpostSupplyLines.pass, nil)
    eq("the round-start scan linked the fixture", OutpostSupplyLines.last_scan_added, 51)
end)

scenario("periodic pass: abandoned when the player outpost is no longer the same submarine", function()
    local randkluft = new_submarine("Randkluft")
    start_randkluft_pass(randkluft)
    world.start_outpost = new_submarine("Other outpost")
    for _ = 1, 20 do fire_hook("think") end
    eq("no pass left", OutpostSupplyLines.pass, nil)
    eq("nothing linked in the old outpost", OutpostSupplyLines.total_added, 0)
    local _, chef_total = linked_ids(world.by_id[6867])
    eq("chef has no links", chef_total, 0)
end)

scenario("player outpost: one summary line per round, and distinct lines for 0 stations or 0 containers", function()
    local randkluft = new_submarine("Randkluft")
    load_mod(player_outpost_opts(randkluft, { round_started = true, }))
    -- Empty outpost at load: both zero lines.
    eq("summary line", count_printed("player outpost: 0 stations, 0 containers"), 1)
    eq("no station line", count_printed("player outpost: no crafting station found"), 1)
    eq("no container line", count_printed("player outpost: no storage container found"), 1)
    build_randkluft(randkluft)
    world.time = world.time + 31
    fire_hook("think")
    drive_pass()
    eq("a later scan in the same round adds no summary", count_printed("stations,"), 1)
    fire_hook("roundEnd")
    fire_hook("roundStart")
    eq("next round logs its summary", count_printed("player outpost: 4 stations, 13 containers"), 1)
    eq("and no zero line", count_printed("no crafting station found"), 1)
end)

scenario("benchmark: one full rescan of a 3000-item list", function()
    local randkluft = new_submarine("Randkluft")
    local player_sub = new_submarine("Orca 2")
    load_mod(player_outpost_opts(randkluft))
    build_randkluft(randkluft)
    local filler = 3000 - #world.items
    for i = 1, filler do
        if i % 3 == 0 then
            new_item({ identifier = "sub_cabinet_" .. i, tags = "container,locker",
                components = { "ItemContainer", }, sub = player_sub, })
        else
            new_item({ identifier = "decor_" .. i, tags = "smallitem,decorative", components = {}, sub = randkluft, })
        end
    end
    eq("benchmark item count", #world.items, 3000)

    local t0 = os.clock()
    local added = OutpostSupplyLines.rescan()
    local first_ms = (os.clock() - t0) * 1000
    eq("first rescan adds 51", added, 51)

    local runs = 20
    t0 = os.clock()
    for _ = 1, runs do OutpostSupplyLines.rescan() end
    local steady_ms = (os.clock() - t0) * 1000 / runs
    eq("steady rescans add 0", OutpostSupplyLines.last_scan_added, 0)
    real_print(string.format(
        "BENCHMARK: 3000-item rescan: first (51 links) %.2f ms, steady state %.2f ms (mean of %d)",
        first_ms, steady_ms, runs))
end)

scenario("benchmark: periodic pass over 3000 outpost items, per think", function()
    local randkluft = new_submarine("Randkluft")
    -- GetItems(false) returns a table, as in game; the iterator copy is timed separately below.
    load_mod(player_outpost_opts(randkluft, { round_started = true, items_as_table = true, }))
    build_randkluft(randkluft)
    for i = 1, 3000 - #world.items do
        new_item({ identifier = "decor_" .. i, tags = "smallitem,decorative", components = {}, sub = randkluft, })
    end
    eq("benchmark outpost item count", #world.by_sub[randkluft], 3000)

    -- Times one pass: the fetch think (GetItems plus the copy) apart from every other think, whose
    -- times are appended to `samples`.
    local function timed_pass(samples)
        world.time = world.time + 31
        local t0 = os.clock()
        fire_hook("think")
        local fetch_ms = (os.clock() - t0) * 1000
        local thinks = 1
        while OutpostSupplyLines.pass ~= nil and thinks < 1000 do
            t0 = os.clock()
            fire_hook("think")
            samples[#samples + 1] = (os.clock() - t0) * 1000
            thinks = thinks + 1
        end
        return fetch_ms, thinks
    end

    local cold = {}
    local cold_fetch, cold_thinks = timed_pass(cold)
    eq("first pass adds 51", OutpostSupplyLines.last_scan_added, 51)
    -- by_position[i] keeps the fastest of the 10 warm runs of think i: the work that think does,
    -- without the GC and host pauses that land on random thinks.
    local warm, warm_fetch, by_position = {}, 0, {}
    for _ = 1, 10 do
        local samples = {}
        local f = timed_pass(samples)
        if f > warm_fetch then warm_fetch = f end
        for i, ms in ipairs(samples) do
            warm[#warm + 1] = ms
            by_position[i] = math.min(by_position[i] or ms, ms)
        end
    end
    local worst_work = 0
    for _, ms in ipairs(by_position) do worst_work = math.max(worst_work, ms) end
    eq("later passes add 0", OutpostSupplyLines.last_scan_added, 0)
    -- About 3 s at 60 thinks per second.
    check("a pass ends within 180 thinks", cold_thinks <= 180, "took " .. tostring(cold_thinks))
    table.sort(cold)
    table.sort(warm)
    local function pct(sorted, p) return sorted[math.max(1, math.ceil(#sorted * p))] end

    -- The copy the mod makes of a collection that is not a table: GetItems(false) fetched first, then
    -- its references copied (the stub builds its snapshot on the call, so this times iteration only).
    world.items_as_table = false
    local list = randkluft.proxy().GetItems(false)
    local t0 = os.clock()
    local copy = {}
    local n = 0
    for item in list do
        n = n + 1
        copy[n] = item
    end
    local copy_ms = (os.clock() - t0) * 1000
    -- In game the list arrives as a fresh table, which the mod keeps and measures with # once.
    local as_table = {}
    for i = 1, n do as_table[i] = copy[i] end
    t0 = os.clock()
    eq("length of the table", #as_table, 3000)
    local length_ms = (os.clock() - t0) * 1000
    real_print(string.format(
        "BENCHMARK: periodic pass, 3000 items, batch %d, %d thinks. Thinks excl. fetch, cold pass: median %.2f, "
            .. "max %.2f ms; 10 warm passes: median %.2f, p95 %.2f, p99 %.2f, max %.2f ms, slowest think by its "
            .. "fastest run %.2f ms. Fetch think (table) cold %.2f, warm max %.2f ms. Copy of 3000 refs from an "
            .. "iterator %.2f ms; # of a 3000-entry table %.2f ms",
        OutpostSupplyLines.CLASSIFY_BATCH, cold_thinks, pct(cold, 0.5), cold[#cold], pct(warm, 0.5), pct(warm, 0.95),
        pct(warm, 0.99), warm[#warm], worst_work, cold_fetch, warm_fetch, copy_ms, length_ms))
end)

-- Run all scenarios -------------------------------------------------------------------------------

for _, entry in ipairs(scenarios) do
    current = entry.name
    local ok, err = pcall(entry.fn)
    if not ok then
        failed = failed + 1
        real_print("ERROR [" .. current .. "] " .. tostring(err))
    end
end

print = real_print
real_print(string.format("RESULTS: %d passed, %d failed across %d scenarios", passed, failed, #scenarios))
if failed > 0 then os.exit(1) end
