# Outpost Supply Lines

Lets you craft from your own outpost's storage cabinets without carrying supplies to the crafting station, and speeds up the chef's workstation and the security ammo workstation of the **Home & Harbor Expansion** DLC.

<!-- screenshot: docs/images/outpost-supply-lines.png (in-game, added later) -->

## Get it

[Outpost Supply Lines on the Steam Workshop](https://steamcommunity.com/sharedfiles/filedetails/?id=3856852930). To install it from this repo instead, copy the `OutpostSupplyLines` folder into your Barotrauma `LocalMods` folder, then enable it in **Settings → Mods**.

Requirements:

- Barotrauma **1.15.38.1** with the **Home & Harbor Expansion** DLC.
- **Lua For Barotrauma** (Workshop id `2559634234`) for the storage linking. "Enable CSharp" can stay off. The workstation changes are plain XML and work without it.

## Load order

**Put Outpost Supply Lines above Home & Harbor Expansion** in Settings -> Mods. The DLC's own chef's
workstation is already an override of the vanilla one, so two overrides compete for it, and the game uses the
one from the package highest in the list (lowest index; `PrefabSelector.SortInternal`). Below the DLC, the chef
stays at 1 recipe per shift. The ammo workstation is new in the DLC, so this mod's override wins at any position.

## What it does

1. **Crafting from outpost storage (Lua).** In an outpost you own, every crafting workstation is linked to that
   outpost's storage cabinets, so you can craft from stored supplies without carrying them to the station.
   - It works only in a player outpost. In an NPC outpost it does nothing, so you can't craft with stock you would otherwise have to steal. It never links your submarine, a docked shuttle, or anything outside a campaign.
   - It covers the chef's and electrician's workstations, the fabricator, the medical fabricator and both Descendant fabricators, and the storage cabinets of the outpost, including steel, medium steel, medical, supplies, toxic and secure cabinets you build, and medical compartments you build. The fisher's and diver-gatherer's workstations count as storage too.
   - It rescans about every 30 seconds to pick up stations and cabinets you build. The links are saved with the outpost.
2. **Faster chef and ammo workstations (XML).** The chef's workstation and the security ammo workstation each run up to **5** recipes per work shift instead of 1. A faster chef has a natural ceiling: once the outpost holds 80 food, 10 food spoils per shift, so extra cooking past that point is lost.

The exact rules for which stations and cabinets are linked, what is not storage, and how the workstation change is built are in [docs/how-it-works.md](docs/how-it-works.md).

## Testing status

- The Lua logic has offline tests run under MoonSharp, the Lua engine LuaCs uses.
- Played in game in single player with Lua For Barotrauma. The in-game checks are in [TESTING.md](TESTING.md).
- Multiplayer is untested.

## Known limits

- **Existing stations get 5 once the outpost is loaded (from the code, not yet seen in game).** The save stores
  `MaximumRecipesPerTick="1"` on the chef's and ammo workstations that already exist. When the outpost is loaded,
  each station's recipe cap is built from the item prefab, so it should become 5 with the mod on. While you are
  away, the cap is read from the saved data, so the old 1 can apply to shifts that pass before the outpost has
  been loaded and saved once with the mod. TESTING.md checks both.
- **The biofuel processor is not linked on purpose.** It has a `Fabricator`, but its own generator already
  consumes raw plants automatically; linking it to the cabinets could feed it the outpost's plant stock.
- **Removing the mod:** the links stay in the save after you disable the mod or Lua For Barotrauma. They are
  ordinary vanilla item links, so they are harmless, and crafting at those stations keeps using the cabinets.
  Stations and cabinets built afterwards are no longer linked.

## Multiplayer

Built and tested for single player with Lua For Barotrauma. **Multiplayer is untested.**

## For developers

How the linking and the generated workstation overrides work, and the build and test commands, are in [docs/how-it-works.md](docs/how-it-works.md) and [docs/development.md](docs/development.md). Run the Lua tests with `lua tests/run_tests.lua` (or `pwsh -NoProfile -File tools/run_moonsharp.ps1` for MoonSharp) and the Python tests with `pytest`.

## License

MIT for the code, see [LICENSE](LICENSE). The generated override files are copies of Home & Harbor content and
reference the DLC's own art and sound, which stay with the DLC.

<sub>🤖 Generated with [Claude Code](https://claude.com/claude-code), built with [Orc-istration](https://github.com/Co0pDawg/Orc-istration) 🧌 in [Orca ADE](https://github.com/stablyai/orca) 🐋</sub>
