-- Halo: Campaign Evolved -- GUObjectHashTables (FUObjectHashTables::Get)
--
-- Rewritten 2026-07-29 for game build Rel-i343-Meteorite-2607-CU3. The stock
-- zCustomGameConfigs signature stopped matching on that update, which is what broke the
-- mod: UE4SS found every other symbol, failed only on this one, and retried the phase-2
-- scan ~400 times until the timeout, so no Lua mod ever started.
--
-- Why this does not signature the getter directly:
--   FUObjectHashTables::Get is a stock MSVC function-local-static accessor, and this exe
--   contains 195 byte-identical copies of that instruction skeleton. The only thing that
--   made the stock signature unique was the two rip-relative displacements it baked in
--   (cmp [rip+..], lea [rip+..]) -- and those shift whenever the binary is relaid out.
--   That is why it survived exactly zero game updates, and why re-deriving it the same
--   way would just break again on CU4.
--
-- What this does instead:
--   Matches one of the getter's 25 callers. That caller IS unique with every displacement
--   and branch target wildcarded (verified: exactly 1 match in both CU2 and CU3), so the
--   pattern carries no layout-dependent bytes. The `call` to the getter sits at a fixed
--   offset inside it; read its rel32 and the real address falls out.
--
-- Verified to resolve correctly on both builds:
--   2606-CU2 -> 0x14396ba80   (the same address the old stock signature found)
--   2607-CU3 -> 0x14396b850
--
-- If this ever fails again, the caller itself has changed. Re-derive by listing the
-- callers of the known-good getter in the previous exe and re-anchoring on one of them.

-- Offset of the `call FUObjectHashTables::Get` within the matched caller function.
local CallOffset = 0x2F

function Register()
    return "48 89 5C 24 08 48 89 74 24 10 57 48 83 EC 20 48 8D 05 ?? ?? ?? ?? 33 F6 48 8B D9 48 89 01 48 8D 05 ?? ?? ?? ?? 48 89 41 08 48 39 71 10 74 4F E8 ?? ?? ?? ??"
end

function OnMatchFound(MatchAddress)
    local CallInstruction = MatchAddress + CallOffset
    local NextInstruction = CallInstruction + 5
    return NextInstruction + DerefToInt32(CallInstruction + 1)
end
