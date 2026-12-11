local LrDevelopController = import "LrDevelopController"
local LrTasks = import "LrTasks"

local Capabilities = require "Capabilities"
local Constants = require "Constants"
local Errors = require "Errors"
local Json = require "Json"
local Log = require "Log"
local Photos = require "Photos"
local Safety = require "Safety"
local View = require "View"
local Whitelist = require "Whitelist"

local DevelopAction = {}

local function readState(spec)
    local ok, s = LrTasks.pcall(spec.readState)
    if ok then
        return s
    end
    return nil
end

local function expectedStorage(spec, scale)
    local set = {}
    for _, key in ipairs(spec.expectedKeys or {}) do
        local e = Whitelist.BY_KEY[key]
        if e then
            local sk = Whitelist.storageKeyFor(e, scale)
            if sk then
                set[sk] = true
            end
            if e.storage then
                set[e.storage] = true
            end
        else
            set[key] = true
        end
    end
    return set
end

local function applyError(res, err)
    local code, message = Errors.parse(err)
    if code == "internal" then
        code = "sdk_error"
    end
    Safety.setStatus(res, "failed", code, message)
end

local function perPhoto(item, res, run, spec)
    local photo = item.target
    local ac = { res = res, photo = photo, run = run, data = {}, verification = nil, item = item }
    if spec.needsOriginal then
        local okA, online = LrTasks.pcall(function() return photo:checkPhotoAvailability() end)
        if okA and online == false then
            Safety.setStatus(res, "skipped", "file_offline", "the original file is offline; this tool needs it")
            return
        end
    end
    local before, readErr = Safety.read(photo)
    if not before then
        Safety.setStatus(res, "failed", "sdk_error", readErr)
        return
    end
    ac.before = before
    if spec.checkProcessVersion then
        local pv = tonumber(before.ProcessVersion)
        if pv and pv < 6.7 then
            Safety.setStatus(res, "skipped", "old_process_version", "Update it with lr_update_process_version first")
            return
        end
    end
    local okOpen, openReason = View.openInDevelop(photo, run.view)
    if not okOpen then
        Safety.setStatus(res, "failed", openReason, "Could not open the photo in Develop")
        return
    end
    local function body()
        if spec.prepare then
            local reason, message = spec.prepare(photo, ac)
            if reason then
                Safety.setStatus(res, "failed", reason, message)
                return
            end
        end
        LrTasks.sleep(0.5)
        local state = nil
        Safety.poll(8, 0.1, function()
            state = readState(spec)
            return state ~= nil and View.isActive(photo)
        end)
        if state == nil or not View.isActive(photo) then
            Safety.setStatus(res, "failed", "panel_unavailable", "The Develop panel state could not be read in time")
            return
        end
        ac.stateBefore = state
        if spec.unavailable then
            local msg = spec.unavailable(state, ac)
            if msg then
                Safety.setStatus(res, "skipped", "feature_unavailable", msg)
                return
            end
        end
        if spec.isUnchanged and spec.isUnchanged(state, ac) then
            Safety.setStatus(res, "unchanged", Json.null, spec.unchangedMessage or "Lightroom already shows the requested state")
            ac.stateAfter = state
            return
        end
        local snap, snapErr = Safety.dailySnapshot(photo)
        if not snap then
            Safety.setStatus(res, "failed", "snapshot_failed", snapErr)
            return
        end
        res.snapshot = snap
        if not View.isActive(photo) then
            Safety.setStatus(res, "failed", "active_photo_changed", "The active photo changed in Lightroom")
            return
        end
        local fresh = Safety.read(photo)
        if fresh and Safety.differs(before, fresh) then
            before = fresh
            ac.before = fresh
            res.notes[#res.notes + 1] = "Settings changed in Lightroom since the first read; the diff uses the newer state."
        end
        local okApply, applyErr = LrTasks.pcall(spec.apply, state, ac)
        if not okApply then
            applyError(res, applyErr)
            ac.stateAfter = readState(spec)
            ac.after = Safety.read(photo)
            return
        end
        local confirmed = false
        local panelSeconds = spec.panelSeconds or 0
        local elapsed = 0
        while true do
            if not View.isActive(photo) then
                break
            end
            local s = readState(spec)
            if s ~= nil then
                ac.stateAfter = s
            end
            if s ~= nil and spec.confirmPanel(s, ac) then
                confirmed = true
                break
            end
            if elapsed >= panelSeconds then
                break
            end
            LrTasks.sleep(0.1)
            elapsed = elapsed + 0.1
        end
        if not confirmed then
            Safety.setStatus(res, "failed", "not_saved", "the Develop panel did not show the new state; check this photo")
            ac.after = Safety.read(photo)
            return
        end
        LrTasks.pcall(LrDevelopController.stopTracking, false)
        local after = nil
        local verified = Safety.poll(10, 0.25, function()
            after = Safety.read(photo) or after
            return after ~= nil and Safety.differs(before, after)
        end)
        after = after or before
        ac.after = after
        if verified then
            ac.verification = "settings_changed"
        else
            local filterName = spec.filterName
            if type(filterName) == "function" then
                filterName = filterName(ac)
            end
            if filterName then
                local okF, has = LrTasks.pcall(LrDevelopController.hasFilterWithName, filterName)
                if okF and has == true then
                    ac.verification = "filter_present"
                end
            end
        end
        if not ac.verification then
            if spec.noChangeIsUnchanged then
                Safety.setStatus(res, "unchanged", Json.null, spec.noChangeMessage)
                return
            end
            ac.verification = "panel_only"
            Safety.setStatus(res, "partial", "not_saved",
                "Lightroom shows the change in the panel but the saved settings did not change yet. It can drop a change made while it is still computing. Check with lr_get_ai_status and a preview before relying on it.")
        else
            if #res.not_applied > 0 then
                Safety.setStatus(res, "partial", ac.partialReason or Json.null, ac.partialMessage)
            else
                Safety.setStatus(res, "ok", Json.null)
            end
        end
        local scale = Photos.wbScale(photo)
        local expected = expectedStorage(spec, scale)
        local function classify(key)
            if spec.allChanges then
                return "changes"
            end
            if expected[key] then
                return "changes"
            end
            if Whitelist.isWhitelistedStorage(key) then
                return "unexpected"
            end
            return "side_effects"
        end
        res.changes, res.side_effects, res.unexpected_changes = Safety.diff(before, after, classify, scale)
    end
    local okBody, bodyErr = LrTasks.pcall(body)
    if okBody and spec.afterWrite and (res.status == "ok" or res.status == "partial" or res.status == "unchanged") then
        local okAfter, afterErr = LrTasks.pcall(spec.afterWrite, ac)
        if not okAfter then
            local _, message = Errors.parse(afterErr)
            Safety.setStatus(res, "partial", "ai_update_failed", tostring(message))
        end
    end
    if spec.cleanup then
        LrTasks.pcall(spec.cleanup, ac)
    end
    if not okBody then
        applyError(res, bodyErr)
    end
    if spec.extraName and spec.extra then
        local okX, extra = LrTasks.pcall(spec.extra, ac)
        if okX and extra ~= nil then
            res[spec.extraName] = extra
        end
    end
    Log.info("cmd=" .. spec.op .. " photo=" .. tostring(Photos.idOf(photo)) .. " status=" .. tostring(res.status)
        .. " verification=" .. tostring(ac.verification))
end

function DevelopAction.run(params, ctx, spec)
    local caps = Capabilities.detect()
    Capabilities.require(spec.feature, nil, caps)
    Capabilities.require("snapshots", nil, caps)
    if spec.callCheck then
        spec.callCheck(caps)
    end
    local result = Safety.runWrite(params, ctx, {
        op = spec.op,
        label = spec.label,
        maxPhotos = spec.maxPhotos,
        minSeconds = spec.minSeconds,
        writeMode = "develop",
        messageExtra = spec.aiTool and Constants.AI_TOOL_MESSAGE or spec.messageExtra,
        perTarget = function(item, res, run)
            perPhoto(item, res, run, spec)
        end,
    })
    return result
end

function DevelopAction.getValue(param)
    local ok, v = LrTasks.pcall(LrDevelopController.getValue, param)
    if ok then
        return v
    end
    return nil
end

function DevelopAction.getRange(param)
    local ok, lo, hi = LrTasks.pcall(LrDevelopController.getRange, param)
    if ok and type(lo) == "number" and type(hi) == "number" then
        return lo, hi
    end
    return nil, nil
end

function DevelopAction.changedKeys(res)
    local keys = Json.array({})
    for _, c in ipairs(res.changes) do
        keys[#keys + 1] = c.key
    end
    return keys
end

return DevelopAction
