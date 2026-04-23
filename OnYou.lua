-- NSRTEnhancer / OnYou
-- Full-screen flash overlay when DBM announces a boss ability that's on the
-- local player.
--
-- Design:
--
--   1. Enumerate DBM's spell library LIVE from DBM.AddOns / DBM.ModLists /
--      DBM.Mods every time the GUI needs it. No caching. Raid addons
--      (DBM-Raids-*) are LoadOnDemand, so we force-load them with
--      C_AddOns.LoadAddOn -- same pattern DBM-GUI itself uses when its
--      panel opens. After loading, mod.specwarns and mod.announces are
--      immediately populated.
--
--   2. Per-spell opt-in. User toggles specific spellIds; each can have a
--      custom flash message. User choices live in NSE.db.onYou.spells
--      keyed by numeric spellId.
--
--   3. Flash dispatch. On DBM_Announce, fire the flash only when:
--        - the spell is in the user's enabled list, AND
--        - the warning is "on me" (type starts with "you", or the color-
--          stripped text contains UnitName("player")).
--      Raid-wide announces for an opted-in spell that's firing on someone
--      else do NOT trigger a flash.
--
--   4. Auto mode. When a spell is NOT explicitly opted-in, optionally fall
--      back to "flash on any on-me DBM warning" so the module is still
--      useful out of the box.
--
-- If DBM isn't installed, module is a no-op at runtime. GUI still works
-- with a status banner and the test button still fires a preview flash.

local ADDON_NAME, NSE = ...
local M = {}
NSE.OnYou = M

M._dbmMissing = false

local flashFrame

-- ---------------------------------------------------------------------------
-- Flash overlay
-- ---------------------------------------------------------------------------

function M:Build()
    if flashFrame then return flashFrame end

    local f = CreateFrame("Frame", "NSEOnYouFlash", UIParent)
    f:SetAllPoints(UIParent)
    f:SetFrameStrata("FULLSCREEN_DIALOG")
    f:EnableMouse(false)
    f:Hide()

    f.tex = f:CreateTexture(nil, "BACKGROUND")
    f.tex:SetAllPoints()
    f.tex:SetColorTexture(1, 1, 1, 1)

    f.text = f:CreateFontString(nil, "OVERLAY")
    f.text:SetPoint("CENTER")

    f._elapsed, f._total, f._peak, f._cycleDur = 0, 0, 0, 1
    flashFrame = f
    return f
end

local function onUpdate(self, dt)
    self._elapsed = self._elapsed + dt
    if self._elapsed >= self._total then
        self.tex:SetAlpha(0)
        self.text:SetAlpha(0)
        self:Hide()
        self:SetScript("OnUpdate", nil)
        return
    end
    local cycle = self._elapsed / self._cycleDur
    local t = cycle - math.floor(cycle)
    local a = ((t < 0.5) and (t * 2) or ((1 - t) * 2)) * self._peak
    self.tex:SetAlpha(a)
    self.text:SetAlpha(a)
end

function M:Flash(reasonText)
    local f = self:Build()
    local cfg = NSE.db and NSE.db.onYou
    if not cfg then return end

    local c = cfg.flashColor
    f.tex:SetColorTexture(c[1], c[2], c[3], 1)

    if cfg.textEnabled then
        local fontPath = (NSE.db.onDeck and NSE.db.onDeck.font) or STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF"
        f.text:SetFont(fontPath, cfg.textSize or 48, cfg.textOutline or "THICKOUTLINE")
        local tc = cfg.textColor
        f.text:SetTextColor(tc[1], tc[2], tc[3], tc[4] or 1)
        f.text:SetText(reasonText or cfg.text or "THIS IS ON YOU")
        f.text:Show()
    else
        f.text:Hide()
    end

    local count = math.max(1, math.floor(cfg.flashCount or 3))
    local dur   = math.max(0.1, cfg.flashDuration or 0.35)
    f._cycleDur = dur
    f._total    = count * dur
    f._peak     = math.max(0.05, math.min(1, cfg.flashOpacity or 0.6))
    f._elapsed  = 0

    f.tex:SetAlpha(0)
    f.text:SetAlpha(0)
    f:Show()
    f:SetScript("OnUpdate", onUpdate)
end

function M:Test()
    self:Flash("TEST -- " .. ((NSE.db and NSE.db.onYou and NSE.db.onYou.text) or "THIS IS ON YOU"))
end

-- ---------------------------------------------------------------------------
-- DBM enumeration (live, no cache)
-- ---------------------------------------------------------------------------

local function stripColors(s)
    if not s then return "" end
    s = s:gsub("|c%x%x%x%x%x%x%x%x", "")
    s = s:gsub("|r", "")
    return s
end

local function loadAddon(name)
    if not name then return end
    if C_AddOns and C_AddOns.LoadAddOn then
        pcall(C_AddOns.LoadAddOn, name)
    elseif _G.LoadAddOn then
        pcall(_G.LoadAddOn, name)
    end
end

-- Return the list of DBM raid/worldboss tiers (addons), newest expansion
-- first, WITHOUT loading any of them. Each entry: { name, addonId, type,
-- loaded, minExpansion, addon (raw ref) }. Returns nil if DBM isn't loaded.
function M:ListAvailableTiers()
    if not _G.DBM or not _G.DBM.AddOns then return nil end

    local tiers = {}
    for _, addon in ipairs(_G.DBM.AddOns) do
        if addon.type == "RAID" or addon.type == "WORLDBOSS" then
            local name = (addon.name and tostring(addon.name)) or (addon.title and tostring(addon.title)) or tostring(addon.modId)
            name = stripColors(name):gsub("^%s+", ""):gsub("%s+$", "")
            tiers[#tiers + 1] = {
                name         = name,
                addonId      = addon.modId,
                type         = addon.type,
                loaded       = C_AddOns and C_AddOns.IsAddOnLoaded and C_AddOns.IsAddOnLoaded(addon.modId) or false,
                minExpansion = tonumber(addon.minExpansion) or 0,
                addon        = addon,
            }
        end
    end

    -- Newest expansion first, then alphabetical.
    table.sort(tiers, function(a, b)
        if a.minExpansion ~= b.minExpansion then return a.minExpansion > b.minExpansion end
        return a.name < b.name
    end)
    return tiers
end

-- Force-load (if needed) the specified addon via DBM:LoadMod, then return
-- an array of boss descriptors for it:
--   { { name, modId, warnings = { { spellId, option, text, kind } } } }
-- Returns nil if DBM isn't loaded.
function M:EnumerateTier(addonId)
    if not _G.DBM or not _G.DBM.Mods or not _G.DBM.ModLists then return nil end
    if not addonId then return {} end

    -- Locate the addon descriptor.
    local addonDesc
    for _, a in ipairs(_G.DBM.AddOns or {}) do
        if a.modId == addonId then addonDesc = a; break end
    end
    if not addonDesc then return {} end

    -- Ensure it's loaded. DBM:LoadMod with force=true bypasses the expansion
    -- check so old tiers can still be opened.
    if C_AddOns and C_AddOns.IsAddOnLoaded and not C_AddOns.IsAddOnLoaded(addonId) then
        if _G.DBM.LoadMod then
            pcall(_G.DBM.LoadMod, _G.DBM, addonDesc, true)
        else
            loadAddon(addonId)
        end
    end

    -- Index DBM.Mods for fast lookup.
    local modsById = {}
    for _, m in ipairs(_G.DBM.Mods) do
        if m.id then modsById[tostring(m.id)] = m end
    end

    local bosses = {}
    for _, bossModId in ipairs(_G.DBM.ModLists[addonId] or {}) do
        local mod = modsById[tostring(bossModId)]
        if mod then
            local warnings = {}
            local seen = {}
            local function collect(arr, kind)
                for _, w in ipairs(arr or {}) do
                    local id = w.spellId and tonumber(w.spellId)
                    if id then
                        local dedupe = id .. "|" .. (w.option or "") .. "|" .. kind
                        if not seen[dedupe] then
                            seen[dedupe] = true
                            warnings[#warnings + 1] = {
                                spellId = id,
                                option  = w.option or "",
                                text    = (w.text and tostring(w.text)) or "",
                                kind    = kind,
                            }
                        end
                    end
                end
            end
            collect(mod.specwarns, "specwarn")
            collect(mod.announces, "announce")

            if #warnings > 0 then
                bosses[#bosses + 1] = {
                    name = (mod.localization and mod.localization.general and mod.localization.general.name)
                        or tostring(mod.id),
                    modId    = mod.id,
                    warnings = warnings,
                }
            end
        end
    end

    table.sort(bosses, function(a, b) return a.name < b.name end)
    return bosses
end

-- Option-name heuristic: DBM encodes targetability in the option key
-- suffix. Options containing "you", "target", or "targets" (case-insensitive)
-- are ones that can land on a specific player.
function M:IsWarningTargetable(warning)
    if not warning or not warning.option then return false end
    local opt = warning.option:lower()
    if opt:find("you",    1, true) then return true end
    if opt:find("target", 1, true) then return true end
    return false
end

-- ---------------------------------------------------------------------------
-- DBM announce dispatch
-- ---------------------------------------------------------------------------

-- Is this DBM_Announce firing on the local player?
local function isOnMe(warnType, plainText)
    local t = tostring(warnType or "")
    if t:sub(1, 3) == "you" then return true end
    local me = UnitName("player")
    if me and plainText and plainText:find(me, 1, true) then return true end
    return false
end

local function dbmAnnounce(event, text, icon, warnType, spellId, modId, isSpecialWarning, announceCount)
    if not NSE.db or not NSE.db.onYou or not NSE.db.onYou.enabled then return end
    local cfg = NSE.db.onYou

    local id = spellId and tonumber(spellId)
    local plain = stripColors(text or "")

    -- Case A: explicit per-spell opt-in. Only flash if the warning is on me.
    if id and cfg.spells then
        local entry = cfg.spells[id]
        if entry and entry.enabled then
            if isOnMe(warnType, plain) then
                local msg = (entry.customText and entry.customText ~= "") and entry.customText or cfg.text
                M:Flash(msg)
            end
            return
        end
    end

    -- Case B: auto-mode fallback. Also only fires when on me.
    if cfg.autoMode and isOnMe(warnType, plain) then
        M:Flash(plain)
    end
end

function M:Init()
    self:Build()
    if not _G.DBM or type(_G.DBM.RegisterCallback) ~= "function" then
        self._dbmMissing = true
        return
    end
    _G.DBM:RegisterCallback("DBM_Announce", dbmAnnounce)
end
