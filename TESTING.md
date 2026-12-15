# In-game boot test checklist

The offline checks (`tests/verify_override.py`, `tests/run_tests.lua`) cannot start the game. Every item below is
verified in game by a person before release. Unknown XML attributes are ignored silently, so a quiet console
does not prove a change works: check the behaviour itself.

## First: load order

- [ ] In Settings -> Mods, **Outpost Supply Lines sits above Home & Harbor Expansion**. Below it, the DLC's own
  chef's workstation override wins and the chef stays at 1 recipe per shift (see "Load order" in README.md).

## Setup

1. Copy `OutpostSupplyLines/` to `<Barotrauma install>/LocalMods/OutpostSupplyLines`.
2. In Settings -> Mods enable Home & Harbor Expansion, Lua For Barotrauma and Outpost Supply Lines, in the order
   checked above.
3. Back up the campaign save, load it at a player outpost (Randkluft), and open the console with F3.

## Boot

- [ ] The console shows `[OutpostSupplyLines] loaded (v0.1.0).` and no `[LUA ERROR]` line, and no red line about
  `chefsworkstation`, `securityammoworkstation`, a missing texture, a missing sound or a missing content package.
- [ ] The chef's workstation sprite draws normally (vanilla `Content/Items/Workstations/workstations.png`).
- [ ] The chef's workstation plays its loop sound while cooking (DLC `MACHINERY_chefStationLoop.ogg`).
- [ ] The security ammo workstation sprite draws normally (DLC `DlcWorkstations.png`).

## Workstation recipes per shift (`MaximumRecipesPerTick` 1 -> 5)

- [ ] **Saved value or prefab, chef (open question):** the save stores `MaximumRecipesPerTick="1"` on the existing
  chef's `ResourceGenerator`. With raw food for at least 5 recipes in storage and a chef assigned, advance one
  work shift and read the economy log: up to 5 cooking conversions means the prefab wins on load; 1 means the
  saved value wins (then note it, and test a newly placed chef's workstation).
- [ ] **Saved value or prefab, ammo workstation:** the same check for `securityammoworkstation` with materials
  for at least 5 enabled ammo recipes and a security officer assigned.
- [ ] **Load order, reversed:** move Outpost Supply Lines below Home & Harbor Expansion and repeat the chef check:
  expect 1 recipe per shift (the DLC's override wins), while the ammo workstation still runs up to 5. Move it back
  above.
- [ ] With Lua For Barotrauma disabled, both workstations still load with their sprites and run up to 5 recipes.

## Storage linking

- [ ] With empty hands and pockets, open the chef's workstation, the electrician's workstation, the fabricator and
  the medical fabricator: ingredients stored in steel, medium steel, medical and supplies cabinets show as
  available and can be used.
- [ ] Build a Descendant fabricator and a Descendant medical fabricator in the outpost (or swap one in), play 30 s:
  both offer cabinet contents.
- [ ] Build a supplies cabinet with an ingredient in it, play 30 s: the fabricator offers it. The outpost's
  medical compartments are still not offered.
- [ ] The chef's workstation offers fish held in the fisher's workstation (for example illusoroid mantle), and the
  medical fabricator offers opium held in the diver-gatherer's workstation, without carrying them.
- [ ] The rancher's and farmer's workstations' contents are not offered.
- [ ] **Dwellers and linked cabinets (unknown):** note the uranium and thorium in the engineering cabinet
  (`mediumsteelcabinet`, tag `outpostengcab`), advance a few work shifts with an electrician assigned, and check
  whether those stacks shrink. If they do, dwellers draw from linked cabinets: report it.
- [ ] Secure cabinet ingredients are available with the right ID card and not without it.
- [ ] Vending machines and the research terminal do not offer cabinet contents.
- [ ] Dwellers' dorm cabinets, diving suit lockers, oxygen tank shelves, ammo shelves and crates are not used as
  ingredient sources.
- [ ] Build a new steel cabinet mid-round with an ingredient in it, play 30 s unpaused: the fabricator now offers
  it. While paused it does not change.
- [ ] Save, quit and reload at the outpost: crafting still works, and the console stays quiet (no new
  `linked ... pair(s)` line, since the links were saved).
- [ ] `cl_reloadlua` mid-round: no `[LUA ERROR]`, and crafting from cabinets still works.

## Safety

- [ ] At an NPC-owned outpost, its workstations do not offer the contents of its cabinets.
- [ ] At your outpost, a fabricator on your docked submarine does not offer outpost cabinet contents, and outpost
  stations do not offer your submarine's cabinets.
- [ ] Leave your outpost for an NPC outpost: on arrival its stations are not linked.
