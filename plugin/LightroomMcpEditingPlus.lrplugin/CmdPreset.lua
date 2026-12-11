local LrApplication = import "LrApplication"
local LrDate = import "LrDate"
local LrTasks = import "LrTasks"

local Capabilities = require "Capabilities"
local CmdRead = require "CmdRead"
local Constants = require "Constants"
local Errors = require "Errors"
local Json = require "Json"
local Log = require "Log"
local MaskGeometry = require "MaskGeometry"
local Photos = require "Photos"
local SafeCopy = require "SafeCopy"
local Safety = require "Safety"
local Settings = require "Settings"
local View = require "View"
local Whitelist = require "Whitelist"

local CmdPreset = {}

local function nn(v)
    if v == nil then
        return Json.null
    end
    return v
end

local DERIVED = {
    CorrectionID = true, MaskID = true, CorrectionSyncID = true, MaskSyncID = true,
    MaskDigest = true, InputDigest = true, LocalInputDigest = true,
}

local function stripDerived(v)
    if type(v) ~= "table" then
        return v
    end
    local out = {}
    for k, x in pairs(v) do
        if not DERIVED[k] then
            out[k] = stripDerived(x)
        end
    end
    return out
end

local function dryDisplay(key, v)
    if v == nil or v == Json.null then
        return Json.null
    end
    if key == "MaskGroupBasedCorrections" then
        return "<" .. Safety.maskCount(v) .. " masks>"
    end
    if type(v) == "table" then
        return "<table>"
    end
    return v
end

local function presetNeedsAi(settings)
    local list = settings and settings.MaskGroupBasedCorrections
    if type(list) ~= "table" then
        return false
    end
    for _, entry in ipairs(list) do
        if type(entry) == "table" and type(entry.CorrectionMasks) == "table" then
            for _, c in ipairs(entry.CorrectionMasks) do
                if type(c) == "table" and c.What == "Mask/Image" then
                    return true
                end
            end
        end
    end
    return false
end

local function resolvePreset(uuid, name)
    local all = CmdRead.allPresets()
    if uuid then
        local ok, preset = LrTasks.pcall(LrApplication.developPresetByUuid, uuid)
        if not ok or not preset then
            Errors.raise("not_found", "No develop preset with this uuid", { what = "preset" })
        end
        local okN, pname = LrTasks.pcall(function() return preset:getName() end)
        pname = okN and pname or nil
        if name and pname ~= name then
            Errors.raise("invalid_params", "preset_name does not match the preset of preset_uuid")
        end
        local folder = ""
        for _, p in ipairs(all) do
            if p.uuid == uuid then
                folder = p.folder
                break
            end
        end
        return preset, { uuid = uuid, name = nn(pname), folder = folder }
    end
    local matches = {}
    for _, p in ipairs(all) do
        if p.name == name then
            matches[#matches + 1] = p
        end
    end
    if #matches == 0 then
        local needle = CmdRead.lower(name)
        local suggestions = Json.array({})
        for _, p in ipairs(all) do
            if #suggestions >= 5 then
                break
            end
            if string.find(CmdRead.lower(p.name), needle, 1, true) then
                suggestions[#suggestions + 1] = { uuid = p.uuid, name = p.name, folder = p.folder }
            end
        end
        Errors.raise("not_found", "No develop preset with this exact name", { what = "preset", suggestions = suggestions })
    end
    if #matches > 1 then
        local cands = Json.array({})
        for _, p in ipairs(matches) do
            cands[#cands + 1] = { uuid = p.uuid, name = p.name, folder = p.folder }
        end
        Errors.raise("ambiguous", "Several presets have this name; use preset_uuid", { candidates = cands })
    end
    local p = matches[1]
    return p.preset, { uuid = p.uuid, name = p.name, folder = p.folder }
end

local function presetSettings(preset)
    local ok, s = LrTasks.pcall(function() return preset:getSetting() end)
    if ok and type(s) == "table" then
        return s
    end
    return nil
end

function CmdPreset.runAiUpdate(photo, run, place, seconds)
    local started = LrDate.currentTime()
    local aiUpdate
    local needs, internet = Safety.aiPreflight(photo)
    if internet then
        aiUpdate = { status = "needs_internet", message = Safety.AI_INTERNET_MESSAGE }
    elseif needs then
        local okAi, _, msgAi = Safety.gate("Editing Plus: AI update", function()
            photo:updateAISettings()
        end)
        if not okAi then
            aiUpdate = { status = "failed", message = msgAi }
        else
            local cleared = Safety.poll(seconds, 0.5, function()
                local n = Safety.aiPreflight(photo)
                return n == false
            end)
            if cleared then
                aiUpdate = { status = "done", message = Json.null }
            else
                aiUpdate = { status = "failed",
                    message = "Lightroom still lists AI items that need an update. Check the AI Edit Status panel." }
            end
        end
    else
        aiUpdate = { status = "not_needed", message = Json.null }
    end
    if Safety.dialogSuspected(photo) then
        aiUpdate = { status = "modal_suspected",
            message = "Lightroom may be showing a dialog. Click OK in Lightroom, then check this photo." }
        run.stop = true
        Log.info("modal suspected photo=" .. tostring(Photos.idOf(photo)) .. " cmd=" .. place)
    end
    Log.info("ai_update photo=" .. tostring(Photos.idOf(photo)) .. " place=" .. place .. " status="
        .. aiUpdate.status .. " ms=" .. math.floor((LrDate.currentTime() - started) * 1000))
    return aiUpdate
end

function CmdPreset.applyPreset(params, ctx)
    local uuid = Errors.str(params, "preset_uuid", 1, 100)
    local name = Errors.str(params, "preset_name", 1, 200)
    local amount = Errors.int(params, "amount", 0, 200, nil)
    local ai = Errors.bool(params, "update_ai_settings", false)
    local dry = Errors.bool(params, "dry_run", false)
    if not uuid and not name then
        Errors.raise("invalid_params", "Give preset_uuid or preset_name")
    end
    if dry and ai then
        Errors.raise("invalid_params", "dry_run and update_ai_settings cannot both be true")
    end
    local maxPhotos = ai and Constants.LIMITS.apply_preset_ai_update or Constants.LIMITS.apply_preset
    local minSeconds = ai and Constants.MIN_SECONDS.apply_preset_ai_update or Constants.MIN_SECONDS.apply_preset
    local preset, info = resolvePreset(uuid, name)
    local pSettings = presetSettings(preset)
    ctx.logInfo = "preset=" .. tostring(info.uuid) .. " ai=" .. tostring(ai) .. " dry=" .. tostring(dry)

    if dry then
        if not pSettings then
            Errors.raise("unsupported", "This preset's settings cannot be read, so a dry run is not possible.")
        end
        local entries = Photos.resolveList(params, "photo_ids", maxPhotos)
        local photosOut = Json.array({})
        local errorsOut = Json.array({})
        local hasMasks = Safety.maskCount(pSettings.MaskGroupBasedCorrections) > 0
        local needsAi = presetNeedsAi(pSettings)
        for _, e in ipairs(entries) do
            if not e.photo then
                errorsOut[#errorsOut + 1] = { requested_id = e.requested_id, code = "not_found",
                    message = "No photo with id " .. tostring(e.requested_id) }
            elseif Photos.isVideo(e.photo) then
                errorsOut[#errorsOut + 1] = { requested_id = e.requested_id, code = "unsupported",
                    message = "Videos are not supported" }
            else
                local target, readFrom = SafeCopy.readTarget(e.photo, true)
                local dev = Safety.read(target) or {}
                local scale = Photos.wbScale(target)
                local keys = {}
                for k in pairs(pSettings) do
                    if type(k) == "string" and not DERIVED[k] then
                        keys[#keys + 1] = k
                    end
                end
                table.sort(keys)
                local would = Json.array({})
                for _, k in ipairs(keys) do
                    local e2 = Whitelist.entryForStorage(k)
                    local tol = e2 and Whitelist.tolerance(e2, scale) or nil
                    if not Safety.equal(stripDerived(dev[k]), stripDerived(pSettings[k]), tol) then
                        would[#would + 1] = { key = e2 and Whitelist.publicName(k) or k,
                            current = dryDisplay(k, dev[k]), preset = dryDisplay(k, pSettings[k]) }
                    end
                end
                photosOut[#photosOut + 1] = { requested_id = e.requested_id, read_from = readFrom,
                    photo = Photos.row(target), would_change = would, would_change_count = #would,
                    preset_has_masks = hasMasks, preset_needs_ai = needsAi }
            end
        end
        return { operation = "apply_preset", dry_run = true, preset = info, amount = nn(amount), photos = photosOut,
            errors = errorsOut,
            note = "Nothing was written. Values that the amount scales are shown at full strength." }
    end

    local caps = Capabilities.detect()
    Capabilities.require("snapshots", nil, caps)
    if ai then
        Capabilities.require("ai_update", nil, caps)
    end
    local presetKeySet = nil
    local writtenPublic = {}
    if pSettings then
        presetKeySet = {}
        for k in pairs(pSettings) do
            presetKeySet[k] = true
            writtenPublic[Whitelist.publicName(k)] = true
        end
    end
    local presetTouchesMasks = ai or presetKeySet == nil or presetKeySet.MaskGroupBasedCorrections == true
        or presetKeySet.EnableMaskGroupBasedCorrections == true

    local function perTarget(item, res, run)
        local photo = item.target
        res.rollback_snapshot = Json.null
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
        local aiFlag = ai
        local internetBlocked = false
        if ai then
            local _, internet = Safety.aiPreflight(photo)
            if internet then
                aiFlag = false
                internetBlocked = true
            end
        end
        local snap, snapErr = Safety.dailySnapshot(photo)
        if not snap then
            Safety.setStatus(res, "failed", "snapshot_failed", snapErr)
            return
        end
        res.snapshot = snap
        Safety.flushIfActive(photo, false)
        local rollback = nil
        local snapState = before
        if presetTouchesMasks and #MaskGeometry.entries(before) > 0 then
            local rbErr
            rollback, rbErr = Safety.rollbackPoint(photo, snap)
            if not rollback then
                Safety.setStatus(res, "failed", "snapshot_failed", rbErr)
                return
            end
            res.rollback_snapshot = rollback
            snapState = Safety.read(photo) or before
        end
        local changedNote = false
        local okGate, code, msg = Safety.gate("Editing Plus: preset", function()
            local fresh = photo:getDevelopSettings()
            if type(fresh) == "table" and Safety.differs(before, fresh) then
                before = fresh
                changedNote = true
            end
            photo:applyDevelopPreset(preset, nil, amount, aiFlag)
        end)
        if not okGate then
            Safety.setStatus(res, "failed", code, msg)
            return
        end
        local after = nil
        Safety.poll(3, 0.1, function()
            after = Safety.read(photo) or after
            return after ~= nil and Safety.differs(before, after)
        end)
        local aiUpdate = nil
        if ai then
            if internetBlocked then
                aiUpdate = { status = "needs_internet", message = Safety.AI_INTERNET_MESSAGE }
                Log.info("ai_update photo=" .. tostring(Photos.idOf(photo)) .. " place=apply_preset status=needs_internet")
            else
                aiUpdate = CmdPreset.runAiUpdate(photo, run, "apply_preset", 60)
                internetBlocked = aiUpdate.status == "needs_internet"
            end
            res.ai_update = aiUpdate
            after = Safety.read(photo) or after
        end
        after = after or Safety.read(photo) or before
        local changedMask = nil
        if rollback then
            local kept, name = MaskGeometry.existingKept(before, after, ai)
            if not kept then
                changedMask = name
            end
        end
        local restored = nil
        if changedMask then
            restored = MaskGeometry.rollback(photo, rollback, snapState, run.view)
            res.rolled_back = restored and true or false
            after = Safety.read(photo) or after
        end
        local scale = Photos.wbScale(photo)
        local function classify(key)
            if key == "MaskGroupBasedCorrections" or key == "EnableMaskGroupBasedCorrections" then
                return "changes"
            end
            if not presetKeySet or presetKeySet[key] then
                return "changes"
            end
            if Safety.sideEffectAllowed(key, writtenPublic, {}) then
                return "side_effects"
            end
            return "unexpected"
        end
        res.changes, res.side_effects, res.unexpected_changes = Safety.diff(before, after, classify, scale)
        res.unexpected_check = presetKeySet ~= nil
        local needsAfter = Json.null
        if type(photo.needsUpdateAISettings) == "function" then
            local okN, n = LrTasks.pcall(function() return photo:needsUpdateAISettings() end)
            if okN and type(n) == "boolean" then
                needsAfter = n
            end
        end
        res.ai_needs_update = needsAfter
        if changedNote then
            res.notes[#res.notes + 1] = "Settings changed in Lightroom since the first read; the diff uses the newer state."
        end
        if needsAfter == true and not ai then
            res.message = "This preset includes AI-based settings that need an update. Lightroom shows this in the AI Edit Status panel. Run lr_apply_preset again with update_ai_settings true, or press Update in Lightroom."
        end
        if changedMask and restored then
            Safety.setStatus(res, "failed", "masks_changed", "Applying the preset changed or removed a mask that was already on this photo (" .. tostring(changedMask)
                .. "), so snapshot '" .. tostring(rollback.name)
                .. "' was restored. A restore also reverts anything changed on this photo in the same seconds. Check the masks by eye.")
        elseif changedMask then
            Safety.setStatus(res, "failed", "rollback_failed", "Applying the preset changed or removed a mask that was already on this photo ("
                .. tostring(changedMask) .. ") and the automatic restore did not confirm. Restore snapshot '"
                .. tostring(rollback.name) .. "' by hand in the Snapshots panel.")
            run.stop = true
        elseif internetBlocked then
            Safety.setStatus(res, "partial", "ai_update_needs_internet", Safety.AI_INTERNET_MESSAGE)
        elseif aiUpdate and (aiUpdate.status == "failed" or aiUpdate.status == "modal_suspected") then
            Safety.setStatus(res, "partial", "ai_update_failed", aiUpdate.message)
        elseif #res.changes == 0 then
            Safety.setStatus(res, "unchanged", Json.null, "The preset did not change any setting on this photo")
        else
            Safety.setStatus(res, "ok", Json.null)
        end
    end

    local result = Safety.runWrite(params, ctx, {
        op = "apply_preset",
        label = "preset",
        maxPhotos = maxPhotos,
        minSeconds = minSeconds,
        writeMode = "catalog",
        perTarget = perTarget,
    })
    result.preset = info
    result.amount = nn(amount)
    result.update_ai_settings = ai
    return result
end

local ALLOWED_GROUPS = {
    "whiteBalance", "exposure", "contrast", "highlights", "shadows", "whites", "blacks", "texture", "clarity",
    "dehaze", "vibrance", "saturation", "basic", "autoTone", "parametricCurve", "pointCurve", "curve",
    "colorAdjustments", "pointColor", "colorMixer", "grayMixer", "autoGrayMixer", "color", "colorGrading",
    "sharpness", "luminanceNR", "chrominanceNR", "lensProfile", "chromaticAberration", "lensDistort", "lensVignette",
    "lensCorrections", "manualTransform", "upright", "uprightTransform", "transform", "grain", "postCropVignette",
    "effects", "calibration", "look", "crop", "cropAngle", "cropAspectRatio", "cropTool", "hdrEdit", "sdrPreview", "hdr",
}

local REFUSED_GROUPS = {
    masking = "local edits are tied to the source image; make masks per photo with lr_create_mask or lr_add_gradient_mask",
    removeTool = "Remove spots are tied to the source image",
    manualRemove = "Remove spots are tied to the source image",
    distractionRemovalReflections = "AI removal results are tied to the source image",
    distractionRemovalPeople = "AI removal results are tied to the source image",
    distractionRemovalBlemish = "AI removal results are tied to the source image",
    distractionRemovalSensorDust = "AI removal results are tied to the source image",
    enhance = "Enhance results are per photo; use the Enhance tools",
    detail = "detail includes Enhance results; use sharpness, luminanceNR and chrominanceNR",
    lensBlur = "it copies the source's depth map",
    lensBlurSubjectFocus = "it copies the source's depth map",
    processVersion = "the process version is kept on the targets",
    splitToning = "only for process versions below 6.7",
    recovery = "only for process versions below 6.7",
    fillLight = "only for process versions below 6.7",
    brightness = "only for process versions below 6.7",
    anamorphicDesqueeze = "not available on every build",
}

local PARENTS = {
    basic = { "whiteBalance", "exposure", "contrast", "highlights", "shadows", "whites", "blacks", "texture",
        "clarity", "dehaze", "vibrance", "saturation" },
    curve = { "parametricCurve", "pointCurve" },
    color = { "colorMixer", "grayMixer" },
    colorMixer = { "colorAdjustments", "pointColor" },
    lensCorrections = { "lensProfile", "chromaticAberration", "lensDistort", "lensVignette" },
    transform = { "manualTransform", "upright", "uprightTransform", "crop", "cropAngle", "cropAspectRatio" },
    uprightTransform = { "crop", "cropAngle", "cropAspectRatio" },
    cropTool = { "crop", "cropAngle", "cropAspectRatio" },
    effects = { "grain", "postCropVignette" },
}

local function expandGroups(groups)
    local set = {}
    local function add(g)
        if set[g] then
            return
        end
        set[g] = true
        for _, child in ipairs(PARENTS[g] or {}) do
            add(child)
        end
    end
    for _, g in ipairs(groups) do
        add(g)
    end
    return set
end

local function parseGroups(value)
    if not Json.isArray(value) then
        Errors.raise("invalid_params", "groups must be an array of group names")
    end
    if #value < 1 or #value > 48 then
        Errors.raise("invalid_params", "groups must have 1 to 48 entries")
    end
    local allowed = {}
    for _, g in ipairs(ALLOWED_GROUPS) do
        allowed[g] = true
    end
    local seen = {}
    local out = {}
    for _, g in ipairs(value) do
        if type(g) ~= "string" then
            Errors.raise("invalid_params", "groups must contain strings")
        end
        if REFUSED_GROUPS[g] then
            Errors.raise("invalid_params", "Group '" .. g .. "' cannot be copied: " .. REFUSED_GROUPS[g])
        end
        if not allowed[g] then
            Errors.raise("invalid_params", "Unknown group: " .. g)
        end
        if seen[g] then
            Errors.raise("invalid_params", "Duplicate group: " .. g)
        end
        seen[g] = true
        out[#out + 1] = g
    end
    return out
end

local function coveredEntries(expanded)
    local list = {}
    for _, e in ipairs(Whitelist.KEYS) do
        if e.storage and e.type ~= "ctl" and expanded[e.group] then
            list[#list + 1] = e
        end
    end
    return list
end

function CmdPreset.copySettings(params, ctx)
    local sourceId = Errors.int(params, "source_photo_id", 1, nil, nil, true)
    local groupsValue = Errors.getParam(params, "groups")
    if groupsValue == nil then
        Errors.raise("invalid_params", "groups is required")
    end
    local groups = parseGroups(groupsValue)
    local useCopy = Errors.bool(params, "use_editing_copy", true)
    local dry = Errors.bool(params, "dry_run", false)
    local idsValue = Errors.getParam(params, "photo_ids")
    if Json.isArray(idsValue) then
        for _, id in ipairs(idsValue) do
            if id == sourceId then
                Errors.raise("invalid_params", "source_photo_id must not be in photo_ids")
            end
        end
    end
    local expanded = expandGroups(groups)
    local covered = coveredEntries(expanded)
    ctx.logInfo = "source=" .. tostring(sourceId) .. " groups=" .. table.concat(groups, ",")
    local source = Photos.byId(sourceId)
    if not source then
        Errors.raise("not_found", "No photo with id " .. tostring(sourceId), { what = "source" })
    end
    if Photos.isVideo(source) then
        Errors.raise("unsupported", "The source photo is a video")
    end
    local sourceTarget, sourceReadFrom = source, "photo"
    if Settings.safeCopyMode() and useCopy then
        sourceTarget, sourceReadFrom = SafeCopy.readTarget(source, true)
    end
    local sourceNow = Safety.read(sourceTarget)
    if not sourceNow then
        Errors.raise("internal", "Could not read the source photo's settings")
    end
    local spv = tonumber(sourceNow.ProcessVersion)
    if spv and spv < 6.7 then
        Errors.raise("unsupported", "The source photo uses an old process version; update it with lr_update_process_version first.")
    end
    local sourceScale = Photos.wbScale(sourceTarget)
    local sourceTargetId = Photos.idOf(sourceTarget)
    local sourceInfo = { requested_id = sourceId, read_from = sourceReadFrom, photo = Photos.row(sourceTarget) }
    local glowNote = "Glow may not be copied by any group."
    local autoWbHint = "The source uses Auto white balance, so Lightroom works out Temperature and Tint per photo; they are not compared. Run lr_auto_white_balance on a target if its colours look off."

    local function sourceAutoWb(sourceDev)
        return expanded.whiteBalance == true and sourceDev.WhiteBalance == "Auto"
    end

    local function compareKeys(targetDev, targetScale, sourceDev, out, mode)
        local autoWb = sourceAutoWb(sourceDev)
        for _, e in ipairs(covered) do
            local skip = (e.wb ~= nil and targetScale ~= sourceScale) or (autoWb and e.wb ~= nil and e.wb ~= "mode")
            if not skip then
                local sk = Whitelist.storageKeyFor(e, sourceScale)
                local tk = Whitelist.storageKeyFor(e, targetScale)
                local sv = sourceDev[sk]
                if sv ~= nil then
                    local tol = Whitelist.tolerance(e, targetScale)
                    if not Safety.equal(targetDev[tk], sv, tol) then
                        if mode == "dry" then
                            out[#out + 1] = { key = e.key, current = Safety.display(tk, targetDev[tk]),
                                source = Safety.display(sk, sv) }
                        else
                            out[#out + 1] = { key = e.key, requested = Safety.display(sk, sv),
                                after = Safety.display(tk, targetDev[tk]), reason = Json.null }
                        end
                    end
                end
            end
        end
    end

    if dry then
        local entries = Photos.resolveList(params, "photo_ids", Constants.LIMITS.copy_settings, sourceId)
        local photosOut = Json.array({})
        local errorsOut = Json.array({})
        for _, e in ipairs(entries) do
            if not e.photo then
                errorsOut[#errorsOut + 1] = { requested_id = e.requested_id, code = "not_found",
                    message = "No photo with id " .. tostring(e.requested_id) }
            elseif Photos.isVideo(e.photo) then
                errorsOut[#errorsOut + 1] = { requested_id = e.requested_id, code = "unsupported",
                    message = "Videos are not supported" }
            else
                local target, readFrom = SafeCopy.readTarget(e.photo, true)
                if Photos.idOf(target) == sourceTargetId then
                    errorsOut[#errorsOut + 1] = { requested_id = e.requested_id, code = "duplicate",
                        message = "this is the source photo" }
                else
                    local dev = Safety.read(target) or {}
                    local would = Json.array({})
                    compareKeys(dev, Photos.wbScale(target), sourceNow, would, "dry")
                    photosOut[#photosOut + 1] = { requested_id = e.requested_id, read_from = readFrom,
                        photo = Photos.row(target), would_change = would, would_change_count = #would }
                end
            end
        end
        local dryNote = "Nothing was written. Only whitelisted settings are predicted; groups such as lensProfile details, pointColor or hdr may change more."
        if sourceAutoWb(sourceNow) then
            dryNote = dryNote .. " " .. autoWbHint
        end
        return { operation = "copy_settings", dry_run = true, source = sourceInfo, groups = Json.array(groups),
            photos = photosOut, errors = errorsOut, note = dryNote }
    end

    local caps = Capabilities.detect()
    Capabilities.require("copy_settings", nil, caps)
    Capabilities.require("snapshots", nil, caps)
    local sourceAfter = sourceNow
    local coveredStorage = {}
    for _, e in ipairs(covered) do
        coveredStorage[Whitelist.storageKeyFor(e, "kelvin")] = true
        coveredStorage[Whitelist.storageKeyFor(e, "relative")] = true
    end

    local function beforeLoop(run)
        if not View.selectOnly(sourceTarget, { allowSourceSwitch = true, view = run.view }) then
            Errors.raise("selection_failed", "Could not make the source photo the only selected photo")
        end
        local groupsTable = {}
        for g in pairs(expanded) do
            groupsTable[g] = true
        end
        groupsTable.processVersion = false
        local ok, copied
        if type(sourceTarget.copySettings) == "function" then
            ok, copied = LrTasks.pcall(function() return sourceTarget:copySettings("custom", groupsTable) end)
        else
            local cat = LrApplication.activeCatalog()
            ok, copied = LrTasks.pcall(function() return cat:copySettingsOfActiveSelection("custom", groupsTable) end)
        end
        if not ok or copied ~= true then
            Errors.raise("copy_failed", "Lightroom did not copy the source settings"
                .. (ok and "" or (": " .. Safety.errText(copied))))
        end
        sourceAfter = Safety.read(sourceTarget) or sourceNow
    end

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
        local pasted = nil
        local changedNote = false
        local okGate, code, msg = Safety.gate("Editing Plus: copy settings", function()
            local fresh = photo:getDevelopSettings()
            if type(fresh) == "table" and Safety.differs(before, fresh) then
                before = fresh
                changedNote = true
            end
            pasted = photo:pasteSettings(false, false)
        end)
        if not okGate then
            Safety.setStatus(res, "failed", code, msg)
            return
        end
        if pasted ~= true then
            Safety.setStatus(res, "failed", "paste_failed", "Lightroom's pasteSettings returned false")
            return
        end
        local targetScale = Photos.wbScale(photo)
        local after = nil
        Safety.poll(3, 0.1, function()
            after = Safety.read(photo) or after
            if not after then
                return false
            end
            local pending = {}
            compareKeys(after, targetScale, sourceAfter, pending, "verify")
            return #pending == 0
        end)
        after = after or before
        compareKeys(after, targetScale, sourceAfter, res.not_applied, "verify")
        local function classify(key)
            if Safety.BOOKKEEPING[key] or key == "ProcessVersion" then
                return "side_effects"
            end
            if key == "MaskGroupBasedCorrections" or key == "EnableMaskGroupBasedCorrections" then
                return "unexpected"
            end
            if Whitelist.isWhitelistedStorage(key) then
                if coveredStorage[key] then
                    return "changes"
                end
                return "unexpected"
            end
            return "changes"
        end
        res.changes, res.side_effects, res.unexpected_changes = Safety.diff(before, after, classify, targetScale)
        if not Safety.equal(before.ProcessVersion, after.ProcessVersion, nil) then
            res.warnings[#res.warnings + 1] = "The process version of this photo changed although processVersion was not copied."
        end
        if changedNote then
            res.notes[#res.notes + 1] = "Settings changed in Lightroom since the first read; the diff uses the newer state."
        end
        res.notes[#res.notes + 1] = glowNote
        if sourceAutoWb(sourceAfter) then
            res.notes[#res.notes + 1] = autoWbHint
        end
        if #res.not_applied == 0 then
            if #res.changes == 0 then
                Safety.setStatus(res, "unchanged", Json.null, "The pasted settings matched this photo already")
            else
                Safety.setStatus(res, "ok", Json.null)
            end
        elseif #res.changes > 0 then
            Safety.setStatus(res, "partial", Json.null, "Some copied settings did not land")
        else
            Safety.setStatus(res, "failed", "sdk_error", "no requested value was applied")
        end
    end

    local result = Safety.runWrite(params, ctx, {
        op = "copy_settings",
        label = "copy settings",
        maxPhotos = Constants.LIMITS.copy_settings,
        minSeconds = Constants.MIN_SECONDS.copy_settings,
        writeMode = "catalog",
        excludeId = sourceTargetId,
        defaultExcludeId = sourceId,
        beforeLoop = beforeLoop,
        perTarget = perTarget,
        messageExtra = "This replaced Lightroom's Copy Settings clipboard. " .. glowNote,
    })
    result.source = sourceInfo
    result.groups = Json.array(groups)
    result.clipboard_replaced = true
    return result
end

return CmdPreset
