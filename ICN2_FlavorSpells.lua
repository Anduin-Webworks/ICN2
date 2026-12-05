-- ============================================================================
-- ICN2_FlavorSpells.lua
-- Data-driven flavor spell effects.
--
-- This module observes spells the player has actually cast. It does not
-- automatically cast spells, and flavor effects are suppressed in combat by
-- default. The registry is intentionally selective: most spells should not
-- affect character needs.
-- ============================================================================

ICN2 = ICN2 or {}

local NEEDS = { "hunger", "thirst", "fatigue" }

local function isInCombat()
    return (InCombatLockdown and InCombatLockdown())
        or (ICN2.State and ICN2.State.inCombat)
end

local function clamp(value, maximum)
    if value < 0 then return 0 end
    if value > maximum then return maximum end
    return value
end

-- Keep this roster intentionally small and flavor-driven. Positive values
-- restore needs; negative values will be used by future drain entries.
ICN2.FLAVOR_SPELLS = {
    [20577] = {
        name = "Cannibalize",
        source = "racial",
        races = { "Scourge" },
        duration = 10,
        effects = { hunger = 75 },
        combat = false,
        stacking = "refresh",
    },
    [108968] = {
        name = "Symbiosis",
        source = "class",
        duration = 10,
        effects = { thirst = 40 },
        combat = false,
        stacking = "refresh",
    },
    [204065] = {
        name = "Spirit Mend",
        source = "class",
        duration = 10,
        effects = { hunger = 10, fatigue = 10 },
        combat = false,
        stacking = "refresh",
    },
    [58984] = {
        name = "Shadowmeld",
        source = "racial",
        races = { "NightElf" },
        duration = 10,
        effects = { fatigue = 15 },
        combat = false,
        stacking = "refresh",
    },
    [1231411] = {
        name = "Recuperate",
        source = "class",
        duration = 10,
        effects = { hunger = 15, thirst = 15, fatigue = 15 },
        combat = false,
        stacking = "refresh",
    },
    [185311] = {
        name = "Crimson Vial",
        source = "class",
        classes = { "ROGUE" },
        target = "self",
        duration = 4,
        effects = { thirst = 8 },
        combat = false,
        stacking = "refresh",
    },
    [428439] = {
        name = "Healing Elixir",
        source = "class",
        classes = { "MONK" },
        target = "self",
        duration = 0,
        effects = { thirst = 8 },
        combat = false,
        stacking = "refresh",
    },
    [441741] = {
        name = "Dark Pact",
        source = "class",
        classes = { "WARLOCK" },
        target = "self",
        duration = 0,
        effects = { fatigue = -6 },
        combat = true,
        stacking = "refresh",
    },
}

-- The legacy field name is retained for debug output and compatibility with
-- the existing Core integration. Entries are instances, keyed by cast ID.
ICN2._activeSpellRecoveries = {}
local activeRecoveries = ICN2._activeSpellRecoveries
local nextRecoveryID = 0

local function isEnabled()
    return not ICN2DB or not ICN2DB.settings
        or ICN2DB.settings.flavorSpellsEnabled ~= false
end

local function combatEffectsAllowed()
    return ICN2DB and ICN2DB.settings
        and ICN2DB.settings.flavorSpellsInCombat == true
end

local function cancelExisting(spellID)
    for recoveryID, recovery in pairs(activeRecoveries) do
        if recovery.spellID == spellID then
            activeRecoveries[recoveryID] = nil
        end
    end
end

local function hasEligibility(list, value)
    if not list then return true end
    for _, candidate in ipairs(list) do
        if candidate == value then return true end
    end
    return false
end

local function isEligible(spellData)
    if spellData.races then
        local race = select(2, UnitRace("player"))
        if not hasEligibility(spellData.races, race) then return false end
    end
    if spellData.classes then
        local _, class = UnitClass("player")
        if not hasEligibility(spellData.classes, class) then return false end
    end
    return true
end

function ICN2:HandleAbilityRecovery(spellID)
    spellID = tonumber(spellID)
    local spellData = spellID and self.FLAVOR_SPELLS[spellID]
    if not isEnabled() or not spellData or not ICN2DB or not isEligible(spellData) then return false end

    -- This is an observed-spell system, not an automatic casting system.
    -- Flavor effects are opt-in for combat on a per-entry basis.
    if isInCombat() and (not combatEffectsAllowed() or spellData.combat ~= true) then
        return false
    end

    local duration = math.max(0, tonumber(spellData.duration) or 0)
    local effects = spellData.effects or {}

    if spellData.stacking ~= "stack" then
        cancelExisting(spellID)
    end

    if duration == 0 then
        for _, need in ipairs(NEEDS) do
            local amount = tonumber(effects[need]) or 0
            if amount ~= 0 then
                local maximum = self:GetMaxValue(need)
                ICN2DB[need] = clamp((tonumber(ICN2DB[need]) or 0) + amount, maximum)
            end
        end
        return true
    end

    nextRecoveryID = nextRecoveryID + 1
    local now = GetTime()
    local recovery = {
        id = nextRecoveryID,
        spellID = spellID,
        spellName = spellData.name,
        startedAt = now,
        expiresAt = now + duration,
        duration = duration,
        stacking = spellData.stacking or "refresh",
    }

    for _, need in ipairs(NEEDS) do
        local total = tonumber(effects[need]) or 0
        recovery[need .. "Tick"] = total / duration
    end

    activeRecoveries[nextRecoveryID] = recovery
    return true
end

-- Kept as a compatibility helper. Phase 1 deliberately does not call this
-- from the flavor-spell engine; future UI may expose explicit spell actions.
function ICN2:CastRecoverySpell(spellID, spellName)
    if not spellID and not spellName then return false end

    if C_Spell and C_Spell.CastSpell and spellID then
        local ok, result = pcall(C_Spell.CastSpell, spellID)
        if ok and result ~= false then return true end
    end

    if CastSpellByID and spellID then
        local ok, result = pcall(CastSpellByID, spellID)
        if ok and result ~= false then return true end
    end

    if spellName and CastSpellByName then
        local ok, result = pcall(CastSpellByName, spellName)
        if ok and result ~= false then return true end
    end

    return false
end

function ICN2:_ApplySpellRecovery(rates)
    if not isEnabled() then
        self:ClearFlavorSpellRecoveries()
        return
    end

    local now = GetTime()
    for _, recovery in pairs(activeRecoveries) do
        -- Include the boundary tick; SpellRecoveryTick() removes expired
        -- instances after the normal rate pipeline has applied this tick.
        local spellData = self.FLAVOR_SPELLS[recovery.spellID]
        local combatAllowed = not isInCombat()
            or (combatEffectsAllowed() and spellData and spellData.combat == true)
        if now <= recovery.expiresAt and combatAllowed then
            rates.hunger  = rates.hunger + (recovery.hungerTick or 0)
            rates.thirst  = rates.thirst + (recovery.thirstTick or 0)
            rates.fatigue = rates.fatigue + (recovery.fatigueTick or 0)
        end
    end
end

function ICN2:SpellRecoveryTick(now)
    if not isEnabled() then
        self:ClearFlavorSpellRecoveries()
        return
    end

    now = now or GetTime()
    for recoveryID, recovery in pairs(activeRecoveries) do
        if now >= recovery.expiresAt then
            activeRecoveries[recoveryID] = nil
        end
    end
end

function ICN2:ClearFlavorSpellRecoveries()
    for recoveryID in pairs(activeRecoveries) do
        activeRecoveries[recoveryID] = nil
    end
end

function ICN2:GetActiveFlavorSpellRecoveries()
    local active = {}
    if not isEnabled() then return active end

    local now = GetTime()
    for _, recovery in pairs(activeRecoveries) do
        local spellData = self.FLAVOR_SPELLS[recovery.spellID]
        local suppressed = isInCombat()
            and (not combatEffectsAllowed() or not spellData or spellData.combat ~= true)
        local effects = {}
        for _, need in ipairs(NEEDS) do
            local perSecond = recovery[need .. "Tick"] or 0
            if perSecond ~= 0 then
                effects[need] = perSecond
            end
        end
        table.insert(active, {
            spellID = recovery.spellID,
            name = recovery.spellName or (self.FLAVOR_SPELLS[recovery.spellID] or {}).name or tostring(recovery.spellID),
            remaining = math.max(0, recovery.expiresAt - now),
            effects = effects,
            suppressed = suppressed,
        })
    end

    table.sort(active, function(a, b) return a.name < b.name end)
    return active
end
