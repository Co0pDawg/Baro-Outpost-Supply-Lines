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
the verifier. Coding standards: [STANDARDS.md](../STANDARDS.md). In-game checks: [TESTING.md](../TESTING.md).

