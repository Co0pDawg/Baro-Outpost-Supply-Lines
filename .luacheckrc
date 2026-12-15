-- luacheck config for Outpost Supply Lines. Run from the repo root:
--   luacheck OutpostSupplyLines tests
-- MoonSharp (the LuaCs interpreter) is close to Lua 5.2. Style: 4-space indents, double quotes.
std = "lua52"
-- 140, matching sibling mods (Proper Cleanup, Salvage Crew) for readable log lines and test assertions.
max_line_length = 140

-- Engine globals provided by LuaCs, read-only for the mod.
local luacs_globals = { "Hook", "Game", "Item", "Level", "Timer", "CLIENT", "SERVER" }

-- OutpostSupplyLines is the mod's one global table (STANDARDS.md: one global named after the mod).
files["OutpostSupplyLines/Lua"] = {
    globals = { "OutpostSupplyLines" },
    read_globals = luacs_globals,
}

-- The test runner defines stubs for the same engine globals and swaps print to capture log lines.
files["tests/run_tests.lua"] = {
    globals = { "OutpostSupplyLines", "Hook", "Game", "Item", "Level", "Timer", "CLIENT", "SERVER", "print" },
}
