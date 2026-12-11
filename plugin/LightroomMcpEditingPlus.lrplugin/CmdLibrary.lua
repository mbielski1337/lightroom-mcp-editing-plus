local LrApplication = import "LrApplication"
local LrDate = import "LrDate"
local LrTasks = import "LrTasks"

local Capabilities = require "Capabilities"
local Constants = require "Constants"
local Errors = require "Errors"
local Feedback = require "Feedback"
local Json = require "Json"
local Log = require "Log"
local Photos = require "Photos"
local Safety = require "Safety"
local View = require "View"
local Whitelist = require "Whitelist"

local CmdLibrary = {}

local ASPECTS = { "original", "as_shot", "1:1", "4:5", "5:4", "2:3", "3:2", "3:4", "4:3", "5:7", "7:5", "9:16",
    "16:9", "16:10", "10:16", "custom" }

local CROP_KEYS = { CropTop = true, CropLeft = true, CropBottom = true, CropRight = true, CropAngle = true,
    HasCrop = true }

local function aspectArg(aspect, width, height)
    if aspect == "original" then
        return "original"
    elseif aspect == "as_shot" then
        return "asshot"
    elseif aspect == "custom" then
        return { w = width, h = height }
    end
    local w, h = string.match(aspect, "^(%d+):(%d+)$")
    return { w = tonumber(w), h = tonumber(h) }
end

local CHANGED_DESPITE_ERROR = "Lightroom raised an error inside the write, but the change was made, so it was not repeated."

local REFUSAL_WORDS = { "pending", "rejected", "refus", "busy", "denied", "not allowed", "locked", "read only",
    "read-only", "in progress", "ai " }

local function looksLikeRefusal(text)
    local s = " " .. string.lower(tostring(text or "")) .. " "
    for _, w in ipairs(REFUSAL_WORDS) do
        if string.find(s, w, 1, true) then
            return true
        end
    end
    return false
end

local function gateOrDirect(name, fn, changedAlready)
    local callErr = nil
    local ok, code, msg = Safety.gate(name, function()
        local okCall, err = LrTasks.pcall(fn)
        if not okCall then
            callErr = err == nil and "unknown error" or err
        end
    end)
    if not ok then
        return false, "gate", code, msg
    end
    if callErr == nil then
        return true, "gate", nil, nil
    end
    local gateText = Safety.errText(callErr)
    Log.info("gate_call_failed name=" .. name .. " " .. gateText)
    if Safety.poll(3, 0.1, changedAlready) then
        return true, "gate", nil, nil, CHANGED_DESPITE_ERROR
    end
    if looksLikeRefusal(gateText) then
        return false, "gate", "write_rejected", "gate: " .. gateText
    end
    local okDirect, err = LrTasks.pcall(fn)
    if okDirect then
        return true, "no_gate", nil, nil
    end
    return false, "no_gate", "write_rejected",
        "gate: " .. gateText .. "; without gate: " .. Safety.errText(err)
end

local function classifyCropOrRotate(primary)
    return function(key)
        if primary[key] then
            return "changes"
        end
        if Whitelist.isWhitelistedStorage(key) then
            return "unexpected"
        end
        return "side_effects"
    end
end

local function cropInfo(dev)
    dev = dev or {}
    local function n(v)
        if v == nil then
            return Json.null
        end
        return v
    end
    return { top = n(dev.CropTop), left = n(dev.CropLeft), bottom = n(dev.CropBottom), right = n(dev.CropRight),
        angle = n(dev.CropAngle) }
end

function CmdLibrary.setCropAspect(params, ctx)
    local aspect = Errors.enum(params, "aspect", ASPECTS, nil, true)
    local width = Errors.int(params, "width", 1, 10000, nil)
    local height = Errors.int(params, "height", 1, 10000, nil)
    if aspect == "custom" then
        if not width or not height then
            Errors.raise("invalid_params", "width and height are required when aspect is custom")
        end
    elseif width or height then
        Errors.raise("invalid_params", "width and height are only allowed when aspect is custom")
    end
    local caps = Capabilities.detect()
    Capabilities.require("crop_aspect", nil, caps)
    Capabilities.require("snapshots", nil, caps)
    local arg = aspectArg(aspect, width, height)
    ctx.logInfo = "aspect=" .. aspect

    local function perTarget(item, res, run)
        local photo = item.target
        local before, readErr = Safety.read(photo)
        if not before then
            Safety.setStatus(res, "failed", "sdk_error", readErr)
            return
        end
        local pv = tonumber(before.ProcessVersion)
        if pv and pv < 6.7 then
            Safety.setStatus(res, "skipped", "old_process_version", "Update it with lr_update_process_version first")
            return
        end
        local snap, snapErr = Safety.dailySnapshot(photo)
        if not snap then
            Safety.setStatus(res, "failed", "snapshot_failed", snapErr)
            return
        end
        res.snapshot = snap
        Safety.flushIfActive(photo, false)
        if not View.selectOnly(photo, { allowSourceSwitch = true, view = run.view }) then
            Safety.setStatus(res, "failed", "selection_failed", "Could not make this photo the only selected photo")
            return
        end
        local changedNote = false
        local function cropChanged(a)
            for k in pairs(CROP_KEYS) do
                if not Safety.equal(before[k], a[k], 1e-6) then
                    return true
                end
            end
            return false
        end
        local ok, callMode, code, msg, gateNote = gateOrDirect("Editing Plus: crop aspect", function()
            local fresh = photo:getDevelopSettings()
            if type(fresh) == "table" and Safety.differs(before, fresh) then
                before = fresh
                changedNote = true
            end
            photo:quickDevelopCropAspect(arg)
        end, function()
            local now = Safety.read(photo)
            return now ~= nil and cropChanged(now)
        end)
        res.call_mode = callMode
        if gateNote then
            res.notes[#res.notes + 1] = gateNote
        end
        if not ok then
            Safety.setStatus(res, "failed", code, msg)
            return
        end
        local after = nil
        local changed = Safety.poll(3, 0.1, function()
            after = Safety.read(photo) or after
            return after ~= nil and cropChanged(after)
        end)
        after = after or before
        res.crop = cropInfo(after)
        res.changes, res.side_effects, res.unexpected_changes =
            Safety.diff(before, after, classifyCropOrRotate(CROP_KEYS), Photos.wbScale(photo))
        if changedNote then
            res.notes[#res.notes + 1] = "Settings changed in Lightroom since the first read; the diff uses the newer state."
        end
        if changed then
            Safety.setStatus(res, "ok", Json.null)
        else
            Safety.setStatus(res, "unchanged", Json.null,
                "The crop already had this aspect ratio, or Lightroom did not change it")
        end
    end

    local result = Safety.runWrite(params, ctx, {
        op = "set_crop_aspect",
        label = "crop aspect",
        maxPhotos = Constants.LIMITS.set_crop_aspect,
        minSeconds = Constants.MIN_SECONDS.set_crop_aspect,
        writeMode = "catalog",
        perTarget = perTarget,
    })
    result.aspect = aspect
    return result
end

local ROTATE_NOTE = "If the snapshot does not restore orientation, rotate the other way."

local function orientationOf(photo, dev)
    if dev and type(dev.orientation) == "string" and dev.orientation ~= "" then
        return dev.orientation
    end
    local ok, o = LrTasks.pcall(function() return photo:getRawMetadata("orientation") end)
    if ok and type(o) == "string" and o ~= "" then
        return o
    end
    return nil
end

function CmdLibrary.rotate(params, ctx)
    local direction = Errors.enum(params, "direction", { "left", "right" }, nil, true)
    local caps = Capabilities.detect()
    Capabilities.require("rotate", nil, caps)
    Capabilities.require("snapshots", nil, caps)
    ctx.logInfo = "direction=" .. direction

    local function perTarget(item, res, run)
        local photo = item.target
        res.notes[#res.notes + 1] = ROTATE_NOTE
        local before, readErr = Safety.read(photo)
        if not before then
            Safety.setStatus(res, "failed", "sdk_error", readErr)
            return
        end
        local orientBefore = orientationOf(photo, before)
        res.orientation_before = orientBefore or Json.null
        res.orientation_after = Json.null
        local snap, snapErr = Safety.dailySnapshot(photo)
        if not snap then
            Safety.setStatus(res, "failed", "snapshot_failed", snapErr)
            return
        end
        res.snapshot = snap
        Safety.flushIfActive(photo, false)
        if not View.selectOnly(photo, { allowSourceSwitch = true, view = run.view }) then
            Safety.setStatus(res, "failed", "selection_failed", "Could not make this photo the only selected photo")
            return
        end
        local changedNote = false
        local ok, callMode, code, msg, gateNote = gateOrDirect("Editing Plus: rotate", function()
            local fresh = photo:getDevelopSettings()
            if type(fresh) == "table" and Safety.differs(before, fresh) then
                before = fresh
                changedNote = true
            end
            if direction == "left" then
                photo:rotateLeft()
            else
                photo:rotateRight()
            end
        end, function()
            local o = orientationOf(photo, Safety.read(photo))
            return o ~= nil and o ~= orientBefore
        end)
        res.call_mode = callMode
        if gateNote then
            res.notes[#res.notes + 1] = gateNote
        end
        if not ok then
            Safety.setStatus(res, "failed", code, msg)
            return
        end
        local after = nil
        local orientAfter = nil
        local changed = Safety.poll(3, 0.25, function()
            after = Safety.read(photo) or after
            orientAfter = orientationOf(photo, after)
            return orientAfter ~= nil and orientAfter ~= orientBefore
        end)
        after = after or before
        res.orientation_after = orientAfter or Json.null
        res.changes, res.side_effects, res.unexpected_changes =
            Safety.diff(before, after, classifyCropOrRotate({ orientation = true }), Photos.wbScale(photo))
        if changedNote then
            res.notes[#res.notes + 1] = "Settings changed in Lightroom since the first read; the diff uses the newer state."
        end
        if changed then
            if #res.changes == 0 then
                res.changes[#res.changes + 1] = { key = "orientation", before = orientBefore or Json.null,
                    after = orientAfter }
            end
            Safety.setStatus(res, "ok", Json.null)
        else
            Safety.setStatus(res, "failed", "not_saved", "The orientation did not change")
        end
    end

    local result = Safety.runWrite(params, ctx, {
        op = "rotate",
        label = "rotate",
        maxPhotos = Constants.LIMITS.rotate,
        minSeconds = Constants.MIN_SECONDS.rotate,
        writeMode = "catalog",
        perTarget = perTarget,
    })
    result.direction = direction
    return result
end

local function masterOf(photo)
    local isVc = Photos.raw(photo, "isVirtualCopy")
    if isVc == true then
        local m = Photos.raw(photo, "masterPhoto")
        if m then
            return m
        end
    end
    return photo
end

function CmdLibrary.buildSmartPreviews(params, ctx)
    local caps = Capabilities.detect()
    Capabilities.require("smart_previews", nil, caps)
    local entries = Photos.resolveList(params, "photo_ids", Constants.LIMITS.build_smart_previews)
    local skipped = Json.array({})
    local masters = {}
    local seen = {}
    for _, e in ipairs(entries) do
        if not e.photo then
            skipped[#skipped + 1] = { requested_id = e.requested_id, reason = "not_found" }
        else
            local m = masterOf(e.photo)
            local mid = Photos.idOf(m)
            if Photos.isVideo(m) then
                skipped[#skipped + 1] = { requested_id = e.requested_id, reason = "video" }
            elseif seen[mid] then
                skipped[#skipped + 1] = { requested_id = e.requested_id, reason = "duplicate" }
            else
                seen[mid] = true
                masters[#masters + 1] = m
            end
        end
    end
    local created, existed, failed, notAttempted = {}, {}, {}, {}
    local cancelled = false
    local method
    local hasPerPhoto = caps.functions["LrPhoto.buildSmartPreview"] == true or caps.functions["LrCatalog.buildSmartPreviews"] ~= true
    if #masters > 0 and type(masters[1].buildSmartPreview) ~= "function" then
        hasPerPhoto = false
    end
    if #masters == 0 then
        method = hasPerPhoto and "per_photo" or "batch"
    elseif hasPerPhoto then
        method = "per_photo"
        local started = LrDate.currentTime()
        Feedback.withProgress("Editing Plus: smart previews", #masters, function(progress)
            for i, m in ipairs(masters) do
                local stopNow = ctx.shouldStop() or ctx.timeLeft() < 5
                    or (LrDate.currentTime() - started) > Constants.BUDGETS.build_smart_previews
                if not stopNow and progress.isCanceled() then
                    cancelled = true
                    stopNow = true
                end
                if stopNow then
                    for j = i, #masters do
                        notAttempted[#notAttempted + 1] = masters[j]
                    end
                    break
                end
                progress.step(i, #masters)
                local ok, r = LrTasks.pcall(function() return m:buildSmartPreview() end)
                if ok and r == "created" then
                    created[#created + 1] = m
                elseif ok and r == "existed" then
                    existed[#existed + 1] = m
                else
                    failed[#failed + 1] = m
                end
            end
            return true
        end)
    else
        method = "batch"
        local cat = LrApplication.activeCatalog()
        local ok, res = LrTasks.pcall(function() return cat:buildSmartPreviews(masters) end)
        local placed = {}
        if ok and type(res) == "table" then
            local function collect(list, out)
                if type(list) ~= "table" then
                    return
                end
                for _, p in ipairs(list) do
                    local id = Photos.idOf(p)
                    if id and seen[id] and not placed[id] then
                        placed[id] = true
                        out[#out + 1] = p
                    end
                end
            end
            collect(res.created, created)
            collect(res.existed, existed)
            collect(res.failed, failed)
        else
            Log.warn("buildSmartPreviews raised: " .. Safety.errText(res))
        end
        for _, m in ipairs(masters) do
            if not placed[Photos.idOf(m)] then
                notAttempted[#notAttempted + 1] = m
            end
        end
    end
    local function rows(list)
        if #list == 0 then
            return Json.array({})
        end
        return Json.array(Photos.rows(list))
    end
    local parts = {}
    parts[#parts + 1] = #created .. " created, " .. #existed .. " already existed, " .. #failed .. " failed."
    if #notAttempted > 0 then
        parts[#parts + 1] = #notAttempted .. " not attempted; call again with those photos."
    end
    if cancelled then
        parts[#parts + 1] = "The run was cancelled in Lightroom."
    end
    if #skipped > 0 then
        parts[#parts + 1] = #skipped .. " skipped."
    end
    ctx.logInfo = "method=" .. method .. " masters=" .. #masters .. " created=" .. #created .. " failed=" .. #failed
    return {
        operation = "build_smart_previews",
        method = method,
        created = rows(created),
        existed = rows(existed),
        failed = rows(failed),
        not_attempted = rows(notAttempted),
        skipped = skipped,
        cancelled = cancelled,
        message = table.concat(parts, " "),
    }
end

return CmdLibrary
