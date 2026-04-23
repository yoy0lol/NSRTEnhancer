-- NSRTEnhancer / PastReminders
-- Replaces NSRT's "delete past lines" behavior on the personal reminder note:
--   - Past phases and past-due lines within the current phase -> greyed out
--   - The first upcoming timestamped line in the current phase -> yellow time
--   - Future lines: normal NSRT look with a live countdown
-- Driven by a single 0.25s ticker while any context (preview / encounter) is
-- active, else idle.

local ADDON_NAME, NSE = ...
local M = {}
NSE.PastReminders = M

local GREY   = "|cff555555"  -- matches MRT's past-line grey
local YELLOW = "|cffffed88"  -- matches MRT's "active" timer tone
local RESET  = "|r"

local state = {
    ticker = nil,
    cached = false,  -- have we captured a pristine snapshot in frame.OriginalText?
}

local function stripColors(s)
    s = s:gsub("|c%x%x%x%x%x%x%x%x", "")
    s = s:gsub("|r", "")
    return s
end

-- Past-due lines always show as 0:00 so the user reads them as "this already
-- happened", not as its original scheduled time.
local function markPast(line, minStr, secStr)
    if minStr and secStr then
        line = line:gsub(minStr .. ":" .. secStr .. " ", "0:00 ", 1)
    end
    return GREY .. stripColors(line) .. RESET
end

-- If NSRT hasn't stashed OriginalText yet, grab what's drawn and cache it.
local function ensureOriginalText(frame)
    if frame.OriginalText and frame.OriginalText ~= "" then return frame.OriginalText end
    local drawn = frame.Text and frame.Text:GetText() or nil
    if drawn and drawn ~= "" then
        frame.OriginalText = drawn
        state.cached = true
    end
    return frame.OriginalText
end

local function rewriteFrame(passed, currentPhase)
    local frame = _G.NSUIPersonalReminderFrame
    if not frame or not frame:IsShown() or not frame.Text then return end
    -- Make sure OriginalText is populated (parser reads it).
    ensureOriginalText(frame)

    local entries = NSE.NoteParser and NSE.NoteParser:Get()
    if not entries then return end

    local nextHighlighted = false
    local out = {}

    for i = 1, #entries do
        local e = entries[i]
        local line = e.raw
        local past = false

        if e.phase < currentPhase then
            past = true
        elseif e.phase == currentPhase and not e.isPhaseHeader and e.time then
            local remaining = e.time - passed
            if remaining > 0 then
                local nm = math.floor(remaining / 60)
                local ns = math.floor(remaining % 60)
                local tf = string.format("%d:%02d", nm, ns)
                local replacement
                if not nextHighlighted then
                    replacement = YELLOW .. tf .. RESET .. " "
                    nextHighlighted = true
                else
                    replacement = tf .. " "
                end
                line = e.raw:gsub(e.minStr .. ":" .. e.secStr .. " ", replacement, 1)
            else
                past = true
            end
        end

        if past then
            line = markPast(e.raw, e.minStr, e.secStr)
        end
        out[i] = line
    end

    local newText = table.concat(out, "\n")
    -- Skip FontString work when nothing actually changed this tick.
    if newText ~= frame._nsePastLast then
        frame.Text:SetText(newText)
        frame._nsePastLast = newText
    end
end

-- Restore the pristine text (called when we stop driving the frame).
local function restore()
    local frame = _G.NSUIPersonalReminderFrame
    if frame and frame.Text and frame.OriginalText then
        frame.Text:SetText(frame.OriginalText)
        frame._nsePastLast = nil  -- invalidate skip-cache
    end
end

local function tick()
    if not NSE.db or not NSE.db.pastReminders.enabled then
        restore()
        if state.ticker then state.ticker:Cancel(); state.ticker = nil end
        return
    end
    local passed, phase = NSE:GetContext()
    if not passed then
        restore()
        if state.ticker then state.ticker:Cancel(); state.ticker = nil end
        return
    end
    rewriteFrame(passed, phase)
end

local function ensureTicker()
    if state.ticker then return end
    state.ticker = C_Timer.NewTicker(0.25, tick)
end

function M:Init()
    -- Slow watcher that arms the fast ticker when there's something to do.
    C_Timer.NewTicker(0.5, function()
        if state.ticker then return end
        if not NSE.db or not NSE.db.pastReminders.enabled then return end
        if NSE:GetContext() then ensureTicker() end
    end)
end

function M:SetEnabled(enabled)
    NSE.db.pastReminders.enabled = enabled and true or false
    if not enabled then
        tick()  -- will restore + cancel
    end
end
