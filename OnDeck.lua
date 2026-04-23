-- NSRTEnhancer / OnDeck
-- "On Deck" queue display: a row of upcoming cooldown icons.
-- The center (rightmost visually) icon is the immediate next cooldown -- full
-- size, full opacity, with a countdown timer overlaid. Icons to its left are
-- subsequent upcoming cooldowns, each shrunk + faded per step.
--
-- Data source: parses NSUIPersonalReminderFrame.OriginalText every tick and
-- keeps only lines whose MM:SS is still in the future within the current
-- phase. Works in both live encounters and Timeline > Play Preview because
-- NSE:GetContext() handles both.

local ADDON_NAME, NSE = ...
local M = {}
NSE.OnDeck = M

local LCG = LibStub and LibStub:GetLibrary("LibCustomGlow-1.0", true)

local display
local ticker
local testState  -- non-nil while showing mock data; { startTime, duration }

-- ---------------------------------------------------------------------------
-- Parsing
-- ---------------------------------------------------------------------------

-- Pull upcoming cooldowns from the shared parser and split them into two
-- buckets:
--   counting: remaining > 0 (the active countdown + what's coming up)
--   ready:    -lingerSeconds < remaining <= 0 (just-fired, still in the
--             "use now" window). Ordered newest-first so freshly-ready
--             icons sit closest to the center.
--
-- Hot path: runs 5x/sec. Array iteration only; no regex/gsub work.
local function parseUpcoming(elapsed, currentPhase, maxCounting, maxReady, lingerSeconds)
    local counting, ready = {}, {}
    local entries = NSE.NoteParser and NSE.NoteParser:Get()
    if not entries then return counting, ready end
    lingerSeconds = lingerSeconds or 0

    -- Collect ready items oldest-first; we'll reverse at the end.
    local rawReady = {}

    for i = 1, #entries do
        local e = entries[i]
        if not e.isPhaseHeader and e.phase == currentPhase and e.time and e.icon then
            local remaining = e.time - elapsed
            if remaining > 0 then
                if #counting < maxCounting then
                    counting[#counting + 1] = { remaining = remaining, icon = e.icon }
                end
            elseif remaining > -lingerSeconds then
                rawReady[#rawReady + 1] = { remaining = remaining, icon = e.icon }
            end
        end
    end

    -- Reverse so the most-recently-ready ends up at ready[1] (nearest center).
    for i = #rawReady, 1, -1 do
        ready[#ready + 1] = rawReady[i]
        if #ready >= maxReady then break end
    end

    return counting, ready
end

-- Ceil so the center never displays a fractional/zero second during the
-- natural countdown; it transitions from "1" straight to leaving. The only
-- time "0" is shown is when lingerSeconds > 0 and we're actively lingering
-- (OnDeck:Update clamps remaining to 0 in that case before calling us).
local function formatTime(sec)
    local s = math.ceil(sec)
    if s >= 60 then
        local m = math.floor(s / 60)
        local r = s % 60
        return string.format("%d:%02d", m, r)
    else
        return string.format("%d", s)
    end
end

-- ---------------------------------------------------------------------------
-- Glow
-- ---------------------------------------------------------------------------

local GLOW_TAG = "NSEOnDeckGlow"

local function stopAllGlows(btn)
    if not LCG or not btn then return end
    LCG.PixelGlow_Stop(btn, GLOW_TAG)
    LCG.AutoCastGlow_Stop(btn, GLOW_TAG)
    LCG.ButtonGlow_Stop(btn)
    btn.glowing = false
    btn.glowType = nil
end

local function startGlow(btn, cfg)
    if not LCG or not btn or not cfg.enabled then return end
    if btn.glowing and btn.glowType == cfg.type then return end
    stopAllGlows(btn)
    local c = cfg.color
    if cfg.type == "Pixel" then
        LCG.PixelGlow_Start(btn, c, 8, 0.25, nil, 2, 0, 0, false, GLOW_TAG)
    elseif cfg.type == "AutoCast" then
        LCG.AutoCastGlow_Start(btn, c, 4, 0.125, 1, 0, 0, GLOW_TAG)
    elseif cfg.type == "Button" then
        LCG.ButtonGlow_Start(btn, c, 0.125)
    end
    btn.glowing = true
    btn.glowType = cfg.type
end

-- ---------------------------------------------------------------------------
-- Frame construction
-- ---------------------------------------------------------------------------

-- slotType: "center" | "left" | "right"
-- Only the center slot has a timer text (the active countdown). Left slots
-- are upcoming (no timer), right slots are "use now" (glow, no timer).
local function createSlot(parent, slotType)
    local slot = CreateFrame("Button", nil, parent)
    slot:EnableMouse(false)

    slot.icon = slot:CreateTexture(nil, "ARTWORK")
    slot.icon:SetAllPoints()
    slot.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    slot.edge = slot:CreateTexture(nil, "BORDER")
    slot.edge:SetPoint("TOPLEFT", -1, 1)
    slot.edge:SetPoint("BOTTOMRIGHT", 1, -1)
    slot.edge:SetColorTexture(0, 0, 0, 0.8)

    slot._slotType = slotType
    if slotType == "center" then
        slot.timer = slot:CreateFontString(nil, "OVERLAY")
        slot.timer:SetPoint("CENTER", slot, "CENTER", 0, 0)
    end

    -- Default hidden: Update() decides visibility based on actual data.
    -- Without this the user sees empty black squares for every slot until
    -- the first tick runs, which never happens when idle.
    slot:Hide()
    return slot
end

function M:Build()
    if display then return display end

    local f = CreateFrame("Frame", "NSEOnDeckFrame", UIParent, "BackdropTemplate")
    f:SetFrameStrata("MEDIUM")
    f:SetMovable(true)
    f:SetClampedToScreen(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self)
        if not NSE.db.onDeck.locked then self:StartMoving() end
    end)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local p, _, rp, x, y = self:GetPoint(1)
        NSE.db.onDeck.position.point    = p
        NSE.db.onDeck.position.relPoint = rp
        NSE.db.onDeck.position.x        = x
        NSE.db.onDeck.position.y        = y
    end)

    -- Normal background (user-controlled). Always present; visibility driven
    -- by settings.
    f.bg = f:CreateTexture(nil, "BACKGROUND")
    f.bg:SetAllPoints()

    -- "Move mode" overlay: only shown while unlocked. Bright semi-transparent
    -- box + label, so it's obvious and grabbable even when no cooldowns are
    -- upcoming / no encounter is active.
    f.moveBG = f:CreateTexture(nil, "BORDER")
    f.moveBG:SetAllPoints()
    f.moveBG:SetColorTexture(0.1, 0.6, 1.0, 0.35)
    f.moveBG:Hide()

    f.moveBorder = CreateFrame("Frame", nil, f, "BackdropTemplate")
    f.moveBorder:SetAllPoints()
    f.moveBorder:SetBackdrop({
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 12,
    })
    f.moveBorder:SetBackdropBorderColor(0.2, 0.8, 1, 1)
    f.moveBorder:Hide()

    f.hint = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    f.hint:SetPoint("CENTER", f, "CENTER", 0, 0)
    f.hint:SetText("On Deck\n|cffaaaaaadrag to move|r")
    f.hint:SetJustifyH("CENTER")
    f.hint:Hide()

    -- Slot structure:
    --   .center      single slot with the active countdown timer
    --   .left[]      upcoming cooldowns (progressively smaller/faded)
    --   .right[]     "use now" stack (all glow, full size, stack to the right)
    f.slots = { center = nil, left = {}, right = {} }

    -- Start hidden. Update() shows it when there's something to display
    -- (in fight / preview) or when the user is in move mode.
    f:Hide()

    display = f
    return f
end

-- Rebuild slot sizes, alphas, fonts, positions, and frame background from
-- current settings. Safe to call any time the user changes a value.
function M:ApplyLayout()
    if not display then return end
    local cfg = NSE.db.onDeck
    local f = display

    -- Background
    f.bg:SetColorTexture(cfg.backgroundColor[1], cfg.backgroundColor[2], cfg.backgroundColor[3], cfg.backgroundColor[4] or 0.35)
    f.bg:SetShown(cfg.showBackground)

    -- Move-mode: unlocked => raise above other UI and show obvious grab area.
    local unlocked = not cfg.locked
    f:EnableMouse(unlocked)
    f:SetFrameStrata(unlocked and "DIALOG" or "MEDIUM")
    f.moveBG:SetShown(unlocked)
    f.moveBorder:SetShown(unlocked)
    f.hint:SetShown(unlocked)

    -- Position
    f:ClearAllPoints()
    f:SetPoint(cfg.position.point, UIParent, cfg.position.relPoint, cfg.position.x, cfg.position.y)

    -- Ensure slot pool
    if not f.slots.center then
        f.slots.center = createSlot(f, "center")
    end
    local leftN = math.max(0, (cfg.queueDepth or 3) - 1)
    for i = #f.slots.left + 1, leftN do
        f.slots.left[i] = createSlot(f, "left")
    end
    for i = leftN + 1, #f.slots.left do
        stopAllGlows(f.slots.left[i])
        f.slots.left[i]:Hide()
    end
    local rightN = cfg.readyStackMax or 5
    for i = #f.slots.right + 1, rightN do
        f.slots.right[i] = createSlot(f, "right")
    end
    for i = rightN + 1, #f.slots.right do
        stopAllGlows(f.slots.right[i])
        f.slots.right[i]:Hide()
    end

    local orientation = cfg.orientation or "HORIZONTAL"
    local isVertical  = (orientation == "VERTICAL")
    -- "Above icon" only makes sense in horizontal layouts; in vertical the
    -- upcoming stack already occupies that space, so we force centered.
    local timerAbove  = (cfg.timerPosition == "ABOVE") and not isVertical

    -- Center slot: full size, full alpha, timer text.
    local center = f.slots.center
    center:SetSize(cfg.iconSize, cfg.iconSize)
    center:SetAlpha(1)
    if center.timer then
        center.timer:SetFont(cfg.font, cfg.fontSize, cfg.fontOutline)
        center.timer:SetTextColor(cfg.fontColor[1], cfg.fontColor[2], cfg.fontColor[3], cfg.fontColor[4] or 1)
        center.timer:ClearAllPoints()
        if timerAbove then
            center.timer:SetPoint("BOTTOM", center, "TOP", 0, 2)
        else
            center.timer:SetPoint("CENTER", center, "CENTER", 0, 0)
        end
    end

    -- Left slots: each step shrinks + fades.
    for i = 1, leftN do
        local slot = f.slots.left[i]
        local size = math.max(12, cfg.iconSize * (cfg.sizeStep ^ i))
        local alpha = math.max(cfg.minAlpha, cfg.alphaStep ^ i)
        slot:SetSize(size, size)
        slot:SetAlpha(alpha)
    end

    -- Right slots: all full size, full alpha (they're the "use now" stack
    -- and need to be visually prominent).
    for i = 1, rightN do
        local slot = f.slots.right[i]
        slot:SetSize(cfg.iconSize, cfg.iconSize)
        slot:SetAlpha(1)
    end

    -- ---- Positioning + frame size ----------------------------------------
    -- Frame is sized SYMMETRICALLY around the center slot along the active
    -- axis so the center slot (anchored at frame CENTER) is both the visual
    -- middle of the move-mode overlay and the user's saved-position anchor,
    -- regardless of whether the upcoming-side or ready-side is longer.
    local upcomingSpan = 0
    for i = 1, leftN do
        upcomingSpan = upcomingSpan + cfg.iconSize * (cfg.sizeStep ^ i) + cfg.iconSpacing
    end
    local readySpan = rightN * (cfg.iconSize + cfg.iconSpacing)
    local halfSpan  = math.max(upcomingSpan, readySpan)

    local minDim = unlocked and 160 or 16
    local minMinor = unlocked and 60 or 16  -- short-axis minimum

    center:ClearAllPoints()

    if isVertical then
        -- Upcoming stacks ABOVE center, ready stacks BELOW.
        center:SetPoint("CENTER", f, "CENTER", 0, 0)

        local prev = center
        for i = 1, leftN do
            local slot = f.slots.left[i]
            slot:ClearAllPoints()
            slot:SetPoint("BOTTOM", prev, "TOP", 0, cfg.iconSpacing)
            prev = slot
        end

        prev = center
        for i = 1, rightN do
            local slot = f.slots.right[i]
            slot:ClearAllPoints()
            slot:SetPoint("TOP", prev, "BOTTOM", 0, -cfg.iconSpacing)
            prev = slot
        end

        local totalHeight = 2 * halfSpan + cfg.iconSize
        local frameW = cfg.iconSize
        f:SetSize(math.max(minMinor, frameW), math.max(minDim, totalHeight))
    else
        -- Horizontal: upcoming LEFT of center, ready RIGHT of center.
        if timerAbove then
            center:SetPoint("BOTTOM", f, "BOTTOM", 0, 0)
        else
            center:SetPoint("CENTER", f, "CENTER", 0, 0)
        end

        local prev = center
        for i = 1, leftN do
            local slot = f.slots.left[i]
            slot:ClearAllPoints()
            if timerAbove then
                slot:SetPoint("BOTTOMRIGHT", prev, "BOTTOMLEFT", -cfg.iconSpacing, 0)
            else
                slot:SetPoint("RIGHT", prev, "LEFT", -cfg.iconSpacing, 0)
            end
            prev = slot
        end

        prev = center
        for i = 1, rightN do
            local slot = f.slots.right[i]
            slot:ClearAllPoints()
            if timerAbove then
                slot:SetPoint("BOTTOMLEFT", prev, "BOTTOMRIGHT", cfg.iconSpacing, 0)
            else
                slot:SetPoint("LEFT", prev, "RIGHT", cfg.iconSpacing, 0)
            end
            prev = slot
        end

        local totalWidth = 2 * halfSpan + cfg.iconSize
        local frameH = cfg.iconSize
        if timerAbove then frameH = frameH + cfg.fontSize + 6 end
        f:SetSize(math.max(minDim, totalWidth), math.max(minMinor, frameH))
    end
end

-- ---------------------------------------------------------------------------
-- Update loop
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- Test mode (mock data)
-- ---------------------------------------------------------------------------

-- Stable spell IDs whose icons we use to populate the test display. Picked
-- to be classic, long-lived spells so GetSpellTexture keeps returning valid
-- file IDs across patches.
local TEST_SPELL_IDS = {
    871,     -- Shield Wall
    498,     -- Divine Protection
    2825,    -- Bloodlust
    740,     -- Tranquility
    31884,   -- Avenging Wrath
    47788,   -- Guardian Spirit
    33206,   -- Pain Suppression
    106951,  -- Berserk
}

local function getTestTextures()
    local out = {}
    for _, sid in ipairs(TEST_SPELL_IDS) do
        local tex = C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(sid)
        if tex then out[#out + 1] = tex end
    end
    if #out == 0 then out[1] = "Interface\\ICONS\\INV_Misc_QuestionMark" end
    return out
end

-- Produce (counting, ready) lists mimicking a real encounter tick so the
-- user can preview how the panel looks. Returns nil when the test duration
-- has elapsed.
local function buildTestData()
    if not testState then return nil end
    local elapsed = GetTime() - testState.startTime
    -- duration = nil means "loop until the user stops it".
    if testState.duration and elapsed >= testState.duration then return nil end

    local cfg = NSE.db.onDeck
    local textures = getTestTextures()
    local n = #textures

    -- Center counts 5 -> 0 in a loop; every cycle the icon rotation advances
    -- so the user sees items transitioning through the slots.
    local cycleLen = 5
    local cycleIdx = math.floor(elapsed / cycleLen)
    local centerRemaining = cycleLen - (elapsed % cycleLen)

    local counting = {}
    for i = 1, (cfg.queueDepth or 3) do
        counting[i] = {
            remaining = centerRemaining + (i - 1) * cycleLen,
            icon      = textures[((cycleIdx + i - 1) % n) + 1],
        }
    end

    local ready = {}
    local readyN = math.min(2, cfg.readyStackMax or 3)
    for i = 1, readyN do
        local idx = ((cycleIdx - i) % n + n) % n + 1
        ready[i] = { remaining = -i * 0.5, icon = textures[idx] }
    end

    return counting, ready
end

-- Safely clear a slot (stops glow, hides, clears cached icon).
local function clearSlot(slot)
    if not slot then return end
    if slot.glowing then stopAllGlows(slot) end
    slot._iconTex = nil
    slot:Hide()
end

local function hideAllSlots(display)
    clearSlot(display.slots.center)
    if display.slots.center and display.slots.center.timer
       and display.slots.center.timer._lastText ~= "" then
        display.slots.center.timer:SetText("")
        display.slots.center.timer._lastText = ""
    end
    for i = 1, #display.slots.left do  clearSlot(display.slots.left[i])  end
    for i = 1, #display.slots.right do clearSlot(display.slots.right[i]) end
end

-- Render the given counting/ready lists into the slots. Used by both the
-- real-data update path and the test-mode path.
local function renderSlots(counting, ready)
    local cfg = NSE.db.onDeck

    -- Center: active countdown (counting[1]). No glow ever.
    local center = display.slots.center
    local active = counting[1]
    if active then
        if center._iconTex ~= active.icon then
            center.icon:SetTexture(active.icon)
            center._iconTex = active.icon
        end
        center:Show()
        local t = formatTime(active.remaining)
        if center.timer._lastText ~= t then
            center.timer:SetText(t)
            center.timer._lastText = t
        end
        if center.glowing then stopAllGlows(center) end
    else
        if center.timer._lastText ~= "" then
            center.timer:SetText("")
            center.timer._lastText = ""
        end
        clearSlot(center)
    end

    local leftN = math.max(0, (cfg.queueDepth or 3) - 1)
    for i = 1, leftN do
        local slot = display.slots.left[i]
        local item = counting[i + 1]
        if slot then
            if item then
                if slot._iconTex ~= item.icon then
                    slot.icon:SetTexture(item.icon)
                    slot._iconTex = item.icon
                end
                if slot.glowing then stopAllGlows(slot) end
                slot:Show()
            else
                clearSlot(slot)
            end
        end
    end

    local rightN = cfg.readyStackMax or 3
    for i = 1, rightN do
        local slot = display.slots.right[i]
        local item = ready[i]
        if slot then
            if item then
                if slot._iconTex ~= item.icon then
                    slot.icon:SetTexture(item.icon)
                    slot._iconTex = item.icon
                end
                slot:Show()
                if cfg.pandemicGlow.enabled then
                    startGlow(slot, cfg.pandemicGlow)
                elseif slot.glowing then
                    stopAllGlows(slot)
                end
            else
                clearSlot(slot)
            end
        end
    end
end

function M:Update()
    if not display then return end
    local cfg = NSE.db.onDeck
    local unlocked = not cfg.locked

    if not cfg.enabled then
        hideAllSlots(display)
        if unlocked then display:Show() else display:Hide() end
        return
    end

    -- Test mode trumps everything except a live encounter: if the user
    -- pulls while previewing, drop the test so the real data renders.
    if testState then
        if NSE:GetContext() then
            testState = nil
        else
            local counting, ready = buildTestData()
            if not counting then
                testState = nil
                hideAllSlots(display)
                if unlocked then display:Show() else display:Hide() end
                return
            end
            display:Show()
            renderSlots(counting, ready)
            return
        end
    end

    local passed, phase = NSE:GetContext()
    local counting, ready
    if passed then
        counting, ready = parseUpcoming(
            passed, phase,
            cfg.queueDepth or 3,
            cfg.readyStackMax or 3,
            cfg.lingerSeconds or 0)
    else
        counting, ready = {}, {}
    end

    local anyVisible = (#counting > 0) or (#ready > 0)
    if not anyVisible then
        hideAllSlots(display)
        if unlocked then display:Show() else display:Hide() end
        return
    end

    display:Show()
    renderSlots(counting, ready)
end

-- Only run the fast redraw ticker when there's a reason (encounter active,
-- preview running, or the user is in move-mode). Otherwise the cheap 0.5s
-- watcher below is the only cost -- zero per-frame overhead at rest.
--
-- Declared BEFORE syncTicker / M:Init because those reference these and
-- Lua captures local names at function-definition time.
local function startActiveTicker()
    if ticker then return end
    ticker = C_Timer.NewTicker(0.2, function() M:Update() end)
end

local function stopActiveTicker()
    if ticker then
        ticker:Cancel()
        ticker = nil
    end
    if display then
        display:Hide()
        hideAllSlots(display)
    end
end

-- Evaluate whether the fast ticker should be running right now and flip it.
local function syncTicker()
    local cfg = NSE.db and NSE.db.onDeck
    if not cfg then return end
    local unlocked = not cfg.locked
    local shouldRun = cfg.enabled and
        (NSE:GetContext() ~= nil or unlocked or testState ~= nil)
    if shouldRun then
        startActiveTicker()
    elseif ticker then
        stopActiveTicker()
    end
end

-- ---------------------------------------------------------------------------
-- Test mode API
-- ---------------------------------------------------------------------------

-- duration=nil means loop until explicitly stopped. Pass a number to
-- auto-stop after that many seconds.
function M:StartTest(duration)
    if testState then return end
    if NSE:GetContext() then
        print("|cff33ccffNSRT Enhancer|r: Test blocked while an encounter or preview is active.")
        return
    end
    testState = {
        startTime = GetTime(),
        duration  = duration,  -- nil = indefinite
    }
    if display then display:Show() end
    startActiveTicker()
end

function M:StopTest()
    if not testState then return end
    testState = nil
    if display then
        hideAllSlots(display)
        display:Hide()
    end
    syncTicker()
end

function M:ToggleTest()
    if testState then self:StopTest() else self:StartTest() end
end

-- Public entry point for the GUI to force a full refresh.
function M:Refresh()
    if not display then self:Build() end
    self:ApplyLayout()
    syncTicker()
    self:Update()
end

function M:SetEnabled(enabled)
    NSE.db.onDeck.enabled = enabled and true or false
    syncTicker()
    self:Update()
end

function M:SetLocked(locked)
    NSE.db.onDeck.locked = locked and true or false
    self:Refresh()
end

-- ---------------------------------------------------------------------------
-- NSRT reminder display suppression
-- ---------------------------------------------------------------------------
--
-- NSRT shows reminder icons / bars / texts as globally-named frames
-- (NSUIReminderIcon1..N, NSUIReminderBar1..N, NSUIReminderText1..N). We
-- post-hook their OnShow so, while suppression is on, they set their
-- alpha to 0 (invisible) the instant NSRT shows them.
--
-- IMPORTANT: we set alpha=0 instead of calling Hide(). NSRT's per-reminder
-- TTS fires from an OnUpdate attached to these same frames (see
-- NorthernSkyRaidTools/Reminders.lua:478 SetProperties + 805 UpdateReminderDisplay).
-- OnUpdate only runs on SHOWN frames, so hiding them would also silence
-- every NSRT TTS call. Alpha 0 keeps the frame "shown" (OnUpdate still
-- ticks, TTS still fires) but visually invisible to the user.

local NSRT_FRAME_PREFIXES = { "NSUIReminderIcon", "NSUIReminderBar", "NSUIReminderText" }
local suppressHooked = {}       -- [frame] = true, so we only HookScript once
local suppressionTicker         -- periodic discovery of new frames NSRT creates

local function applyAlpha(f)
    if NSE.db and NSE.db.onDeck and NSE.db.onDeck.suppressNSRT then
        f:SetAlpha(0)
    else
        f:SetAlpha(1)
    end
end

local function hookNSRTFrame(f)
    if suppressHooked[f] then return end
    suppressHooked[f] = true
    -- Re-apply our desired alpha every time NSRT shows the frame (NSRT
    -- may have internally reset it to 1 between uses).
    f:HookScript("OnShow", applyAlpha)
    if f:IsShown() then applyAlpha(f) end
end

local function discoverNSRTFrames()
    for i = 1, 50 do
        local found = false
        for _, prefix in ipairs(NSRT_FRAME_PREFIXES) do
            local f = _G[prefix .. i]
            if f then
                found = true
                hookNSRTFrame(f)
            end
        end
        if not found then break end
    end
end

function M:ApplyNSRTSuppression()
    local suppress = NSE.db and NSE.db.onDeck and NSE.db.onDeck.suppressNSRT
    discoverNSRTFrames()

    -- Sync alpha on every known frame, shown or not. OnShow-hooked frames
    -- not yet visible will pick up the correct alpha the next time NSRT
    -- shows them; this loop handles the currently-visible ones.
    for i = 1, 50 do
        local found = false
        for _, prefix in ipairs(NSRT_FRAME_PREFIXES) do
            local f = _G[prefix .. i]
            if f then
                found = true
                applyAlpha(f)
            end
        end
        if not found then break end
    end

    if suppress then
        -- Keep discovering frames NSRT may create later (icon pool grows
        -- as more concurrent reminders fire).
        if not suppressionTicker then
            suppressionTicker = C_Timer.NewTicker(1, discoverNSRTFrames)
        end
    else
        if suppressionTicker then
            suppressionTicker:Cancel()
            suppressionTicker = nil
        end
    end
end

function M:Init()
    self:Build()
    self:ApplyLayout()
    -- Slow watcher. When context appears / disappears or the user unlocks
    -- the frame, flip the fast ticker on/off.
    C_Timer.NewTicker(0.5, syncTicker)
    -- Apply NSRT display suppression based on saved setting.
    self:ApplyNSRTSuppression()
end
