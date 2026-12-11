local LrDevelopController = import "LrDevelopController"
local LrTasks = import "LrTasks"

local Capabilities = require "Capabilities"
local CmdPreset = require "CmdPreset"
local Constants = require "Constants"
local DevelopAction = require "DevelopAction"
local Errors = require "Errors"
local Json = require "Json"
local MaskGeometry = require "MaskGeometry"
local Safety = require "Safety"

local CmdEnhance = {}

local function nn(v)
    if v == nil then
        return Json.null
    end
    return v
end

local function enhanceState()
    local ok, s = LrTasks.pcall(LrDevelopController.getEnhancePanelState)
    if ok and type(s) == "table" then
        return s
    end
    return nil
end

local function masksChangedMessage(name, rollback)
    return "Denoise is on, but the AI update changed or removed a mask that was already on this photo ("
        .. tostring(name) .. "), so snapshot '" .. tostring(rollback.name)
        .. "' was restored. Denoise stays; the AI update was undone. Check the masks by eye."
end

local function aiUpdateAfterDenoise(ac)
    local res, photo, run = ac.res, ac.photo, ac.run
    if res.snapshot == Json.null then
        local snap, snapErr = Safety.dailySnapshot(photo)
        if not snap then
            Safety.setStatus(res, "partial", "snapshot_failed", snapErr)
            return
        end
        res.snapshot = snap
    end
    local base = Safety.read(photo)
    if not base then
        Safety.setStatus(res, "partial", "ai_update_failed", "The settings could not be read before the AI update")
        return
    end
    local rollback = nil
    if #MaskGeometry.entries(base) > 0 then
        local rbErr
        rollback, rbErr = Safety.rollbackSnapshot(photo)
        if not rollback then
            Safety.setStatus(res, "partial", "snapshot_failed", rbErr)
            return
        end
        res.rollback_snapshot = rollback
        base = Safety.read(photo) or base
    end
    local aiUpdate = CmdPreset.runAiUpdate(photo, run, "apply_denoise", Safety.capSeconds(run.ctx, 60))
    res.ai_update = aiUpdate
    local after = Safety.read(photo)
    if rollback then
        local kept, name = MaskGeometry.existingKept(base, after or {}, true)
        if not kept then
            local restored = MaskGeometry.rollback(photo, rollback, base, run.view)
            res.rolled_back = restored and true or false
            if restored then
                Safety.setStatus(res, "partial", "masks_changed", masksChangedMessage(name, rollback))
            else
                Safety.setStatus(res, "failed", "rollback_failed", "The AI update changed or removed a mask that was already on this photo ("
                    .. tostring(name) .. ") and the automatic restore did not confirm. Restore snapshot '"
                    .. tostring(rollback.name) .. "' by hand in the Snapshots panel.")
                run.stop = true
            end
            return
        end
    end
    if aiUpdate.status == "needs_internet" then
        Safety.setStatus(res, "partial", "ai_update_needs_internet", Safety.AI_INTERNET_MESSAGE)
    elseif aiUpdate.status == "failed" or aiUpdate.status == "modal_suspected" then
        Safety.setStatus(res, "partial", "ai_update_failed", aiUpdate.message)
    end
end

function CmdEnhance.applyDenoise(params, ctx)
    local amount = Errors.int(params, "amount", 1, 100, 50)
    local ai = Errors.bool(params, "update_ai_settings", false)
    ctx.logInfo = "amount_given=" .. tostring(Errors.getParam(params, "amount") ~= nil) .. " ai=" .. tostring(ai)
    return DevelopAction.run(params, ctx, {
        op = "apply_denoise",
        label = "AI Denoise",
        feature = "denoise",
        maxPhotos = Constants.LIMITS.apply_denoise,
        minSeconds = ai and Constants.MIN_SECONDS.apply_denoise_ai_update or Constants.MIN_SECONDS.apply_denoise,
        callCheck = ai and function(caps)
            Capabilities.require("ai_update", nil, caps)
        end or nil,
        afterWrite = ai and aiUpdateAfterDenoise or nil,
        needsOriginal = true,
        checkProcessVersion = true,
        aiTool = true,
        readState = function()
            local s = enhanceState()
            if s and s.denoiseEnabled ~= nil then
                return s
            end
            return nil
        end,
        unavailable = function(s)
            if s.denoiseEnabled == false then
                local info = s.denoiseInfoText
                if type(info) == "string" and info ~= "" then
                    return info
                end
                return "Denoise is not available for this photo (Lightroom does not offer it for this file type)"
            end
            return nil
        end,
        isUnchanged = function(s)
            return s.denoiseState == true and tonumber(s.denoiseAmount) == amount
        end,
        unchangedMessage = "Denoise is already on with this amount",
        apply = function(s, ac)
            if s.denoiseState == true then
                ac.data.status = "amount_changed"
                ac.data.previous = tonumber(s.denoiseAmount)
                LrDevelopController.changeDenoiseAmount(amount)
            else
                ac.data.status = "applied"
                LrDevelopController.setEnhance("denoise", true, amount)
            end
        end,
        confirmPanel = function(s)
            return s.denoiseState == true and tonumber(s.denoiseAmount) == amount
        end,
        panelSeconds = 3,
        filterName = "enhance",
        expectedKeys = {},
        extraName = "denoise",
        extra = function(ac)
            local s = ac.stateAfter or ac.stateBefore
            local status = ac.data.status
            if ac.res.status == "unchanged" then
                status = "unchanged"
            end
            local info = Json.null
            if ac.res.reason == "feature_unavailable" and ac.stateBefore then
                info = nn(ac.stateBefore.denoiseInfoText)
            end
            return {
                status = nn(status),
                amount = amount,
                previous_amount = nn(ac.data.previous),
                verification = nn(ac.verification),
                needs_update = s and nn(s.enhanceNeedsUpdate) or Json.null,
                info_text = info,
            }
        end,
    })
end

local FEATURES = {
    { name = "rawDetails", param = "raw_details", stateField = "rawDetailsState", enabledField = "rawDetailsEnabled",
        infoField = "rawDetailsInfoText", label = "Raw Details" },
    { name = "superRes", param = "super_resolution", stateField = "superResState", enabledField = "superResEnabled",
        infoField = "superResInfoText", label = "Super Resolution" },
}

function CmdEnhance.setEnhance(params, ctx)
    local requested = {}
    local any = false
    for _, f in ipairs(FEATURES) do
        local v = Errors.bool(params, f.param, nil)
        if v ~= nil then
            requested[#requested + 1] = { f = f, value = v }
            any = true
        end
    end
    if not any then
        Errors.raise("invalid_params", "Give raw_details or super_resolution")
    end
    local function active(ac)
        local list = {}
        for _, r in ipairs(requested) do
            if not (ac.data.excluded and ac.data.excluded[r.f.name]) then
                list[#list + 1] = r
            end
        end
        return list
    end
    return DevelopAction.run(params, ctx, {
        op = "set_enhance",
        label = "Enhance",
        feature = "enhance_options",
        maxPhotos = Constants.LIMITS.set_enhance,
        minSeconds = Constants.MIN_SECONDS.set_enhance,
        needsOriginal = true,
        checkProcessVersion = true,
        aiTool = true,
        readState = function()
            local s = enhanceState()
            if s and (s.rawDetailsEnabled ~= nil or s.superResEnabled ~= nil) then
                return s
            end
            return nil
        end,
        unavailable = function(s, ac)
            ac.data.excluded = {}
            local messages = {}
            local blocked = 0
            for _, r in ipairs(requested) do
                if r.value == true and s[r.f.enabledField] == false then
                    local info = s[r.f.infoField]
                    local msg = (type(info) == "string" and info ~= "") and info
                        or ("Lightroom does not offer " .. r.f.label .. " for this photo")
                    ac.data.excluded[r.f.name] = msg
                    messages[#messages + 1] = msg
                    blocked = blocked + 1
                end
            end
            if blocked == #requested then
                return table.concat(messages, "; ")
            end
            for _, r in ipairs(requested) do
                local msg = ac.data.excluded[r.f.name]
                if msg then
                    ac.res.not_applied[#ac.res.not_applied + 1] = { key = r.f.param, requested = r.value,
                        after = Json.null, reason = "feature_unavailable", message = msg }
                end
            end
            return nil
        end,
        isUnchanged = function(s, ac)
            for _, r in ipairs(active(ac)) do
                if (s[r.f.stateField] == true) ~= r.value then
                    return false
                end
            end
            return true
        end,
        unchangedMessage = "Lightroom already shows the requested Enhance options",
        apply = function(s, ac)
            for _, r in ipairs(active(ac)) do
                if (s[r.f.stateField] == true) ~= r.value then
                    LrDevelopController.setEnhance(r.f.name, r.value)
                end
            end
        end,
        confirmPanel = function(s, ac)
            for _, r in ipairs(active(ac)) do
                if (s[r.f.stateField] == true) ~= r.value then
                    return false
                end
            end
            return true
        end,
        panelSeconds = 3,
        filterName = function(ac)
            for _, r in ipairs(active(ac)) do
                if r.value == true then
                    return "enhance"
                end
            end
            return nil
        end,
        partialReason = "feature_unavailable",
        expectedKeys = {},
        extraName = "enhance",
        extra = function(ac)
            local b = ac.stateBefore or {}
            local a = ac.stateAfter or b
            local out = { raw_details = Json.null, super_resolution = Json.null,
                needs_update = nn(a.enhanceNeedsUpdate), verification = nn(ac.verification) }
            for _, r in ipairs(requested) do
                out[r.f.param] = { requested = r.value, before = nn(b[r.f.stateField]), after = nn(a[r.f.stateField]) }
                if r.f.name == "superRes" and r.value == true and a[r.f.stateField] == true
                    and (ac.res.status == "ok" or ac.res.status == "partial") then
                    ac.res.notes[#ac.res.notes + 1] = "Super Resolution doubles the width and height of this photo in Lightroom."
                end
            end
            return out
        end,
    })
end

return CmdEnhance
