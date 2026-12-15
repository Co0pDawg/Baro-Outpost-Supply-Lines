# Changelog

## 0.1.0: Unreleased

First release, for Barotrauma 1.15.38.1 with the Home & Harbor Expansion DLC.

- In a player-owned outpost, crafting workstations and fabricators (Descendant fabricators included) are linked to
  the outpost's storage cabinets (including toxic cabinets, and supplies cabinets and medical compartments you
  build) and to the fisher's and diver-gatherer's workstations, so crafting can use what is stored there (needs Lua
  For Barotrauma). It rescans about every 30 seconds, never while paused, spread over many frames.
- At your outpost the console shows one `player outpost: N stations, M containers` line per round, plus a line
  when nothing can be linked. An item or station that fails to read is skipped and reported once per round.
- The links stay in the save after the mod is removed; they are ordinary vanilla links.
- The chef's workstation and the security ammo workstation run up to 5 recipes per work shift instead of 1.
  Load this mod above Home & Harbor Expansion for the chef change to apply. Existing stations should get the new
  cap once the outpost is loaded with the mod on (from the game code; see README "Known limits").
