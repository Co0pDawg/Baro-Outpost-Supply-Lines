# Outpost Supply Lines

A Barotrauma mod for the **Home & Harbor Expansion** DLC that does two things:

1. **Crafting from outpost storage (Lua).** In an outpost you own, every crafting workstation is linked to that
   outpost's storage cabinets, so you can craft from stored supplies without carrying them to the station.
2. **Faster chef and ammo workstations (XML).** The chef's workstation (`chefsworkstation`) and the security
   ammo workstation (`securityammoworkstation`) each run up to **5** recipes per work shift instead of 1
   (`MaximumRecipesPerTick` 1 -> 5).

## Requirements

- Barotrauma **1.15.38.1** with the **Home & Harbor Expansion** DLC.
- **Lua For Barotrauma** (Workshop id `2559634234`) for the storage linking. "Enable CSharp" can stay off.
  The workstation overrides are plain XML and work without it.

## Load order

**Put Outpost Supply Lines above Home & Harbor Expansion** in Settings -> Mods. The DLC's own chef's
workstation is already an override of the vanilla one, so two overrides compete for it, and the game uses the
one from the package highest in the list (lowest index; `PrefabSelector.SortInternal`). Below the DLC, the chef
stays at 1 recipe per shift. The ammo workstation is new in the DLC, so this mod's override wins at any position.

## Storage linking

Vanilla crafting already takes ingredients from every container linked to the fabricator
(`Fabricator.RefreshAvailableIngredients`, skipping containers the crafter has no access to). This mod only adds
those links, one way, from each crafting station to each storage cabinet in the same outpost.

- **Only in your own outpost.** It works only when the campaign's current location is a player outpost (location
  type `PlayerOutpost`), and only on that location's outpost. In an NPC outpost it does nothing: linking there
  would let you craft with stock you would otherwise have to steal. It never links your submarine, a docked
  shuttle, or anything outside a campaign.
- **Crafting stations (sources):** items with a `Fabricator` component and either at least one of the tags
  `workstation`, `fabricator`, `medicalfabricator`, or the identifier `descendantfabricator` or
  `descendantmedicalfabricator` (the Descendant fabricators set no tags of their own). That covers the chef's and
  electrician's workstations, the fabricator, the medical fabricator and both Descendant fabricators. Vending
  machines and research stations are not crafting stations and are skipped.
- **Storage (targets):** items with an `ItemContainer`, not tagged `outpostcrewcabinet`, and either at least one
  of the tags `locker`, `medcontainer`, `outpoststoragecab`, `outpostsupplycab`, `toxcontainer`, `fishcontainer`,
  `medfabcab`, or both tags `suppliescontainer` and `detachable`. That covers steel, medium steel, medical, supplies,
  toxic and secure cabinets, including the ones you build (a built supplies cabinet is tagged
  `suppliescontainer,container,detachable`). **Medical compartments you build count as storage too**: they get
  the same two tags. Secure cabinets stay eligible because the game already skips them when you lack access.
- **Gatherer stations:** the containers of the fisher's and diver-gatherer's workstations are storage too, so
  anything kept there can be crafted with. What lands in them is only partly known: in the saved game the
  fisher's station held just its diving knife. The fisher's shift catch is the outpost's raw fish resource, and
  the diver-gatherer gathers aquatic poppy, fiber plant, yeastshroom, elastin plant and slime bacteria; whether
  any of it is put in the station itself is not known. Crafting may also use a tool stored there, such as the
  fisher's diving knife, which one recipe takes as an ingredient. That is intended: it is the player's stock.
- **Not storage:** dwellers' personal cabinets, the outpost's own medical compartments (they are not tagged
  `detachable`), diving suit lockers, oxygen tank shelves, ammo shelves, crates, and the rancher's and farmer's
  workstations (creature feed and seeds, not crafting stock).
- A station never links to itself, even when it is both a crafting station and storage.
- The tag lists and the identifier list are tables at the top of
  `OutpostSupplyLines/Lua/Autorun/outpost_supply_lines.lua`; the built-container rule is
  `is_built_supplies_container` there.
- **When:** once at round start, then about every 30 seconds, never while paused, to pick up stations and
  cabinets you build. That periodic rescan is spread over many frames (25 items a frame, then one station a
  frame; about 2 seconds for 3000 items), so no single frame does the whole scan. Links are saved with the outpost,
  so later rounds find them already there; a link is never added twice.
- **Console:** at your outpost it logs one line per round, `[OutpostSupplyLines] player outpost: N stations, M
  containers`, and a separate line when the outpost has no crafting station, no storage container, or no outpost
  submarine is loaded. Anywhere else it stays silent. An item or station that fails to read is skipped and logged
  as `[OutpostSupplyLines] error in ...` once per round; every other one still links.
- It runs on client and server alike, since links are local state both sides need.
- Each scan reads only the outpost's own items (`Submarine.GetItems(false)`), not every item in the level.
- **Links are only for crafting at the station.** Dwellers' work shifts already count matching items anywhere in
  the outpost, linked or not (`ItemResource.GetOutpostItems` in the game code), so the links do not change what
  dwellers can draw on. What speeds up the chef and ammo dwellers is the raised recipe cap below.
- **Removing the mod:** the links stay in the save after you disable the mod or Lua For Barotrauma. They are
  ordinary vanilla item links, so they are harmless, and crafting at those stations keeps using the cabinets.
  Stations and cabinets built afterwards are no longer linked.

## Faster chef and ammo workstations

`OutpostSupplyLines/Items/chefsworkstation_override.xml` and `securityammoworkstation_override.xml` are generated
by `tools/build_override.py` from the installed DLC's `Content/Items/Workstations.xml`; never edit them by hand.
Each is the current DLC item with one change, `MaximumRecipesPerTick` 1 -> 5, inside `<Override>`. DLC paths
written `%ModDir%/...` are rewritten to `%ModDir:Home & Harbor Expansion%/...`, because in this package
`%ModDir%` would mean this mod's folder.

A faster chef has a natural ceiling: once the outpost holds 80 food, 10 food spoils per shift
(`Economy/Resources.xml`), so extra cooking past that point is lost.

## Known limits

- **Existing stations get 5 once the outpost is loaded (from the code, not yet seen in game).** The save stores
  `MaximumRecipesPerTick="1"` on the chef's and ammo workstations that already exist. When the outpost is loaded,
  each station's recipe cap is built from the item prefab, so it should become 5 with the mod on. While you are
  away, the cap is read from the saved data, so the old 1 can apply to shifts that pass before the outpost has
  been loaded and saved once with the mod. TESTING.md checks both.
- **The biofuel processor is not linked on purpose.** It has a `Fabricator`, but its own generator already
  consumes raw plants automatically; linking it to the cabinets could feed it the outpost's plant stock.

## Multiplayer

Built and tested for single player with Lua For Barotrauma. **Multiplayer is untested.**

## Development

From the repo root:

```powershell
python tools/build_override.py --game "D:/Steam Library/steamapps/common/Barotrauma"   # regenerate both overrides
python tests/verify_override.py --game "D:/Steam Library/steamapps/common/Barotrauma"  # compare with the DLC
pytest                                           # generator and verifier tests ([dependency-groups] dev)
pwsh -NoProfile -File tools/run_moonsharp.ps1   # Lua tests on the game's MoonSharp (needs Lua For Barotrauma)
lua tests/run_tests.lua                          # the same tests on reference Lua
luacheck OutpostSupplyLines tests
ruff check tools tests; ruff format --check tools tests
mypy --strict tools tests
```

The planned changes are one table, `PLANNED_DELTAS` in `tools/build_override.py`, read by both the generator and
the verifier. Coding standards: [STANDARDS.md](STANDARDS.md). In-game checks: [TESTING.md](TESTING.md).

## License

MIT for the code, see [LICENSE](LICENSE). The generated override files are copies of Home & Harbor content and
reference the DLC's own art and sound, which stay with the DLC.
