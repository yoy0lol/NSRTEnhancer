-- NSRTEnhancer / Voice
-- Per-source TTS voice overrides. NSRT merges the personal note and raid-
-- assigned reminders into a single stream before TTS fires, losing the
-- source distinction. We recover it by re-parsing NSI.PersonalReminder (via
-- the public NSAPI:GetReminderString accessor) to build a set of strings
-- that came from the personal note, then wrap NSAPI.TTS to pick a voice
-- based on whether the sound is in that set.

local ADDON_NAME, NSE = ...
local M = {}
NSE.Voice = M

local hooked = false

-- ---------------------------------------------------------------------------
-- Personal note scanner
-- ---------------------------------------------------------------------------

local function trim(s) return s and s:gsub("^%s+", ""):gsub("%s+$", "") end

-- Walk the personal note string and return a set of strings NSRT might feed
-- into SpeakText for that source: raw TTS fields, raw text fields, and
-- spell names resolved from spellid. We don't attempt to match processed
-- / decorated strings; we match the plain ones and strip common decorations
-- at call-time instead.
local function buildPersonalSet()
    local set = {}
    if not _G.NSAPI or type(_G.NSAPI.GetReminderString) ~= "function" then
        return set
    end

    local personalText = _G.NSAPI:GetReminderString()
    if not personalText or personalText == "" then return set end

    for line in (personalText .. "\n"):gmatch("([^\n]*)\n") do
        -- Custom TTS override fields
        local tts = line:match("TTS:([^;]+)")
        if tts then
            local t = trim(tts)
            if t ~= "" then set[t] = true end
        end

        -- Raw text fields
        local text = line:match("text:([^;]+)")
        if text then
            local t = trim(text)
            if t ~= "" then set[t] = true end
        end

        -- Spell IDs resolve to spell names (NSRT speaks the spell name when
        -- SpellName/SpellNameTTS is on and no custom TTS was provided).
        local spellID = line:match("spellid:(%d+)")
        if spellID then
            local info = C_Spell and C_Spell.GetSpellInfo and C_Spell.GetSpellInfo(tonumber(spellID))
            if info and info.name and info.name ~= "" then
                set[info.name] = true
            end
        end
    end
    return set
end

-- Match the sound NSRT is about to speak against the personal set. NSRT
-- sometimes appends " in <seconds>" to the TTS string when the duration
-- announce option is on -- strip that before comparing.
local function isPersonal(sound, personalSet)
    if not sound or type(sound) ~= "string" or sound == "" then return false end
    if personalSet[sound] then return true end
    local base = sound:match("^(.*) in %d+$")
    if base and personalSet[base] then return true end
    return false
end

-- Cache the personal TTS set briefly. TTS calls are infrequent (seconds
-- apart) but clustered (several per mechanic); rebuilding on every call
-- wastes work since the personal note rarely changes mid-fight. A 2s TTL
-- captures bursts cheaply and still picks up mid-session note edits
-- within two seconds.
local _pSetCache
local _pSetUntil = 0

local function getPersonalSet()
    local now = GetTime()
    if _pSetCache and now < _pSetUntil then return _pSetCache end
    _pSetCache = buildPersonalSet()
    _pSetUntil = now + 2
    return _pSetCache
end

-- ---------------------------------------------------------------------------
-- Hook
-- ---------------------------------------------------------------------------

-- Lightweight wrapper around NSRT's own NSAPI.TTS. We DON'T reimplement the
-- SpeakText call because WoW's signature varies by expansion:
--   - Midnight (12.0.x):   (voiceID, text, rate, volume, allowOverlappedSpeech)
--   - Pre-Midnight retail: (voiceID, text, destination, rate, volume, ...)
-- NSRT already matches the current expansion's signature, so we just apply
-- our per-source voice override and delegate to NSRT's TTS for everything
-- else.
function M:Hook()
    if hooked then return end
    if not _G.NSAPI or type(_G.NSAPI.TTS) ~= "function" then return end

    local origTTS = _G.NSAPI.TTS

    _G.NSAPI.TTS = function(self, sound, voice, overlap)
        local cfg = NSE.db and NSE.db.voice
        local enabled = cfg and cfg.enabled

        -- Only override voice when the caller didn't specify one AND the
        -- Voice module is enabled. Otherwise pass through untouched.
        if voice == nil and enabled then
            local pv = cfg.personalVoiceID
            local av = cfg.assignedVoiceID
            if pv or av then
                if isPersonal(sound, getPersonalSet()) then
                    if pv then voice = pv end
                else
                    if av then voice = av end
                end
            end
        end

        -- Volume boost via overlapped layering. SpeakText caps volume at
        -- 100, so to get louder we fire the call multiple times and force
        -- allowOverlappedSpeech=true so each layer mixes with the previous
        -- instead of queueing.
        local boost = (enabled and tonumber(cfg.volumeBoost)) or 1
        boost = math.max(1, math.min(4, math.floor(boost)))
        if boost <= 1 then
            return origTTS(self, sound, voice, overlap)
        end
        for _ = 1, boost do
            origTTS(self, sound, voice, true)
        end
    end

    hooked = true
end

function M:Init()
    -- NSAPI.TTS is defined in NSRT's Functions.lua; by PLAYER_LOGIN it
    -- should exist, but defensively delay so we're not racing NSRT's own
    -- startup ordering.
    C_Timer.After(0.5, function() M:Hook() end)
end
