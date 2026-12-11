local LrDate = import "LrDate"
local LrDevelopController = import "LrDevelopController"
local LrTasks = import "LrTasks"

local Capabilities = require "Capabilities"
local Constants = require "Constants"
local Errors = require "Errors"
local Json = require "Json"
local Log = require "Log"
local MaskGeometry = require "MaskGeometry"
local Photos = require "Photos"
local Safety = require "Safety"
local View = require "View"
local Whitelist = require "Whitelist"

local CmdMasks = {}

local AI_SUBTYPES = { "subject", "sky", "background", "people", "landscape" }
local COMBINE_SUBTYPES = { "subject", "sky", "background" }
local COMBINE_CALLS = { add = "addToCurrentMask", subtract = "subtractFromCurrentMask",
    intersect = "intersectWithCurrentMask" }
local NOT_ISOLATED_GRADIENT = "The gradient was placed, but its sliders could not be set safely."
local PICKER_ONLY = "People and landscape masks may not be supported by this Lightroom build via the SDK: "
    .. "createNewMask may only open Lightroom's detection panel, and the SDK has no call to pick a person or "
    .. "a landscape part, so no mask was made here. Use subject, sky or background, or an adaptive preset "
    .. "with lr_apply_preset update_ai_settings for people parts."
local GRADIENT_WRITE_NEEDS = 10

local function nn(v)
    if v == nil then
        return Json.null
    end
    return v
end

local function asList(t)
    if type(t) ~= "table" or t == Json.null then
        return nil
    end
    if #t > 0 or next(t) == nil then
        return t
    end
    local keys = {}
    for k in pairs(t) do
        keys[#keys + 1] = tostring(k)
    end
    table.sort(keys)
    local out = {}
    for _, k in ipairs(keys) do
        out[#out + 1] = t[k] or t[tonumber(k)]
    end
    return out
end

local function getAllMasks()
    local ok, masks = LrTasks.pcall(LrDevelopController.getAllMasks)
    if not ok then
        return nil
    end
    return asList(masks)
end

local function maskId(m)
    if type(m) ~= "table" then
        return nil
    end
    local id = m.id
    if id == nil then
        id = m.ID
    end
    if id == nil or id == Json.null then
        return nil
    end
    return id
end

local function canonical(m)
    local ok, s = pcall(Json.encode, MaskGeometry.strip(m))
    if ok and type(s) == "string" then
        return s
    end
    return tostring(m)
end

local function maskKey(m)
    local id = maskId(m)
    if id ~= nil then
        return "id:" .. tostring(id)
    end
    return "c:" .. canonical(m)
end

local function toolCount(m)
    if type(m) ~= "table" then
        return nil
    end
    for _, field in ipairs({ "tools", "maskTools", "components", "CorrectionMasks" }) do
        local t = m[field]
        if type(t) == "table" and t ~= Json.null then
            local n = #t
            if n == 0 then
                for _ in pairs(t) do
                    n = n + 1
                end
            end
            return n
        end
    end
    return nil
end

local function sameId(a, b)
    return a ~= nil and b ~= nil and tostring(a) == tostring(b)
end

local function selectedMask()
    local ok, id = LrTasks.pcall(LrDevelopController.getSelectedMask)
    if ok then
        return id
    end
    return nil
end

local function selectedTool()
    local ok, t = LrTasks.pcall(LrDevelopController.getSelectedTool)
    if ok then
        return t
    end
    return nil
end

local function openMasking()
    local prevTool = selectedTool()
    LrTasks.pcall(LrDevelopController.goToMasking)
    LrTasks.sleep(0.2)
    if selectedTool() ~= "masking" then
        LrTasks.pcall(LrDevelopController.selectTool, "masking")
        LrTasks.sleep(0.2)
    end
    if selectedTool() ~= "masking" then
        return false, prevTool
    end
    return true, prevTool
end

local function restoreTool(prevTool)
    if type(prevTool) == "string" and prevTool ~= "" and prevTool ~= "masking" then
        LrTasks.pcall(LrDevelopController.selectTool, prevTool)
        LrTasks.sleep(0.2)
    end
end

local function listMasksWithRetry(before)
    local storedCount = #MaskGeometry.entries(before)
    local masks = getAllMasks()
    if storedCount == 0 then
        return masks or {}
    end
    if masks and #masks > 0 then
        return masks
    end
    Safety.poll(5, 0.25, function()
        masks = getAllMasks()
        return masks ~= nil and #masks > 0
    end)
    if masks and #masks > 0 then
        return masks
    end
    return nil
end

local function dialogCheck(photo)
    local dev = Safety.read(photo)
    if dev and #MaskGeometry.entries(dev) > 0 then
        local ok, masks = LrTasks.pcall(LrDevelopController.getAllMasks)
        if ok and masks == nil then
            return true
        end
    end
    return false
end

local function findById(masks, id)
    local found, n = nil, 0
    for _, m in ipairs(masks or {}) do
        if sameId(maskId(m), id) then
            found = m
            n = n + 1
        end
    end
    return found, n
end

local function beforeIndex(masks)
    local set = {}
    for _, m in ipairs(masks) do
        set[maskKey(m)] = true
    end
    return { set = set, count = #masks }
end

local function stateOf(masks, idx, storedKept)
    local st = { newList = {}, missing = 0, changed = storedKept == false, count = masks and #masks or -1 }
    if not masks then
        return st
    end
    local present = {}
    for _, m in ipairs(masks) do
        local key = maskKey(m)
        present[key] = true
        if not idx.set[key] then
            st.newList[#st.newList + 1] = m
        end
    end
    for key in pairs(idx.set) do
        if not present[key] then
            st.missing = st.missing + 1
        end
    end
    if #st.newList == 1 then
        st.newMask = st.newList[1]
        st.newId = maskId(st.newMask)
        st.tools = toolCount(st.newMask)
    end
    st.sig = tostring(#st.newList) .. "|" .. st.missing .. "|" .. tostring(st.changed) .. "|" .. tostring(st.newId)
        .. "|" .. tostring(st.tools) .. "|" .. st.count
    return st
end

local function othersUnchanged(masks, idx, newId)
    local present = {}
    for _, m in ipairs(masks) do
        local id = maskId(m)
        if not sameId(id, newId) then
            local key = maskKey(m)
            if not idx.set[key] then
                return false
            end
            present[key] = true
        end
    end
    for key in pairs(idx.set) do
        if not present[key] then
            return false
        end
    end
    return true
end

local function selectAndVerify(newId, seconds)
    LrTasks.pcall(LrDevelopController.selectMask, newId)
    local deadline = LrDate.currentTime() + (seconds or 8)
    local sinceSelect = 0
    while LrDate.currentTime() < deadline do
        if sameId(selectedMask(), newId) then
            LrTasks.sleep(0.3)
            return true
        end
        LrTasks.sleep(0.25)
        sinceSelect = sinceSelect + 0.25
        if sinceSelect >= 1 then
            sinceSelect = 0
            LrTasks.pcall(LrDevelopController.selectMask, newId)
        end
    end
    if sameId(selectedMask(), newId) then
        LrTasks.sleep(0.3)
        return true
    end
    return false
end

local function storedNewEntry(dev, correctionId, countBefore)
    local list = MaskGeometry.entries(dev)
    if correctionId ~= nil then
        local hit = nil
        for _, e in ipairs(list) do
            if type(e) == "table" and sameId(e.CorrectionID, correctionId) then
                hit = e
            end
        end
        if hit then
            return hit
        end
    end
    if #list == countBefore + 1 then
        return list[#list]
    end
    return nil
end

local function aiComponentsState(entry)
    local pending, failed, seen = false, false, false
    if type(entry) == "table" and type(entry.CorrectionMasks) == "table" then
        for _, c in ipairs(entry.CorrectionMasks) do
            if type(c) == "table" and c.What == "Mask/Image" then
                seen = true
                if type(c.ErrorReason) == "number" and c.ErrorReason ~= 0 then
                    failed = true
                elseif c.MaskDigest == nil or c.MaskDigest == Json.null then
                    pending = true
                end
            end
        end
    end
    return seen, pending, failed
end

local function localSubset(entry)
    local out = {}
    if type(entry) == "table" then
        for k, v in pairs(entry) do
            if type(k) == "string" and string.sub(k, 1, 5) == "Local" and not MaskGeometry.DERIVED[k] then
                out[k] = v
            end
        end
    end
    return out
end

local function localsChanged(entry, reference)
    local now = localSubset(entry)
    if reference then
        return not Safety.equal(now, localSubset(reference), nil)
    end
    for _, v in pairs(now) do
        if type(v) == "number" and v ~= 0 then
            return true
        end
    end
    return false
end

local function keyTolerance(key, lo, hi)
    if type(lo) == "number" and type(hi) == "number" then
        return math.max(0.01, (hi - lo) / 1000)
    end
    return 0.01
end

local function readValue(key)
    local ok, v = LrTasks.pcall(LrDevelopController.getValue, key)
    if ok then
        return tonumber(v)
    end
    return nil
end

local function writeKey(ctl, key, value, tol)
    for _ = 1, 3 do
        ctl.anySet = true
        LrTasks.pcall(LrDevelopController.setValue, key, value)
        local got = nil
        local ok = Safety.poll(2, 0.1, function()
            got = readValue(key)
            return got ~= nil and math.abs(got - value) <= tol
        end)
        if ok then
            return true, got
        end
    end
    return false, readValue(key)
end

local function planKeys(adjustments, neutralize)
    local keys = {}
    for _, e in ipairs(Whitelist.LOCAL) do
        if adjustments[e.key] ~= nil then
            keys[#keys + 1] = { key = e.key, value = adjustments[e.key], requested = true }
        end
    end
    if neutralize then
        for _, e in ipairs(Whitelist.LOCAL) do
            if adjustments[e.key] == nil and e.neutral ~= nil then
                keys[#keys + 1] = { key = e.key, value = e.neutral, requested = false }
            end
        end
    end
    return keys
end

local OUT_OF_TIME = "The command ran out of time before this step, so it was not started."

local function requestedCount(adjustments)
    local n = 0
    for _, e in ipairs(Whitelist.LOCAL) do
        if adjustments[e.key] ~= nil then
            n = n + 1
        end
    end
    return n
end

local function timeForValues(ctx, adjustments)
    local need = requestedCount(adjustments) * Constants.MASK_KEY_SECONDS + Constants.MASK_SAVE_SECONDS
    return Safety.capSeconds(ctx, need) >= need
end

local function setLocalValues(ctl, photo, newId, adjustments, neutralize, res, ctx)
    local values, neutralized = {}, Json.array({})
    local outOfTime = false
    local neutralNeed = Constants.MASK_KEY_SECONDS + Constants.MASK_SAVE_SECONDS
    for _, k in ipairs(planKeys(adjustments, neutralize)) do
        if not k.requested and not outOfTime and Safety.capSeconds(ctx, neutralNeed) < neutralNeed then
            outOfTime = true
        end
        local hasRange, lo, hi = false, nil, nil
        if outOfTime then
            res.not_applied[#res.not_applied + 1] = { key = k.key, reason = "no_time" }
        else
            if not sameId(selectedMask(), newId) or not View.isActive(photo) then
                return false, "mask_not_isolated", "The new mask stopped being the selected mask while its values were set."
            end
            local okR
            okR, lo, hi = LrTasks.pcall(LrDevelopController.getRange, k.key)
            hasRange = okR and type(lo) == "number" and type(hi) == "number"
            if not hasRange and not k.requested then
                res.not_applied[#res.not_applied + 1] = { key = k.key, reason = "no_range" }
            else
                local v = k.value
                if hasRange then
                    local c = math.max(lo, math.min(hi, v))
                    if c ~= v then
                        res.adjusted[#res.adjusted + 1] = { key = k.key, requested = v, used = c, reason = "controller_range" }
                        v = c
                    end
                end
                local tol = keyTolerance(k.key, hasRange and lo or nil, hasRange and hi or nil)
                local landed, got
                if hasRange then
                    landed, got = writeKey(ctl, k.key, v, tol)
                else
                    ctl.anySet = true
                    LrTasks.pcall(LrDevelopController.setValue, k.key, v)
                    landed = Safety.poll(2, 0.1, function()
                        got = readValue(k.key)
                        return got ~= nil and math.abs(got - v) <= tol
                    end)
                end
                if k.requested then
                    if not landed then
                        return false, "mask_adjust_failed", "Lightroom did not take the value of " .. k.key .. "."
                    end
                    values[k.key] = got
                    ctl.requested[#ctl.requested + 1] = { key = k.key, value = v, tol = tol }
                elseif landed then
                    neutralized[#neutralized + 1] = k.key
                else
                    res.not_applied[#res.not_applied + 1] = { key = k.key, reason = "not_confirmed" }
                end
            end
        end
    end
    ctl.values = values
    ctl.neutralized = neutralized
    ctl.outOfTime = outOfTime
    return true
end

local function saveValues(ctl, photo, newId, countBefore, storedReference, ctx)
    LrTasks.pcall(LrDevelopController.stopTracking, true)
    LrTasks.sleep(0.5)
    if not sameId(selectedMask(), newId) then
        return false, "mask_adjust_failed", "The new mask was no longer selected when its values were saved."
    end
    for _, r in ipairs(ctl.requested) do
        local got = readValue(r.key)
        if got == nil or math.abs(got - r.value) > r.tol then
            return false, "mask_adjust_failed", "The value of " .. r.key .. " changed back after saving."
        end
        ctl.values[r.key] = got
    end
    if #ctl.requested == 0 and #ctl.neutralized == 0 then
        return true
    end
    local stored = Safety.poll(Safety.capSeconds(ctx, 8), 0.25, function()
        local dev = Safety.read(photo)
        local entry = dev and storedNewEntry(dev, newId, countBefore)
        return entry ~= nil and localsChanged(entry, storedReference)
    end)
    if not stored then
        return true, "not_saved",
            "Lightroom shows the mask values but has not saved them yet; check the photo before editing it elsewhere."
    end
    return true
end

local function maskDiff(res, before, after, requestedValues, scale)
    local function classify(key)
        if key == "MaskGroupBasedCorrections" then
            return "ignore"
        end
        if Whitelist.isWhitelistedStorage(key) then
            return "unexpected"
        end
        return "side_effects"
    end
    local changes, side, unexpected = Safety.diff(before, after, classify, scale)
    local oldList = MaskGeometry.entries(before)
    local newList = MaskGeometry.entries(after)
    local result = Json.array({})
    if #oldList ~= #newList then
        result[#result + 1] = { key = "MaskGroupBasedCorrections", before = "<" .. #oldList .. " masks>",
            after = "<" .. #newList .. " masks>" }
    end
    local keys = {}
    for k in pairs(requestedValues or {}) do
        keys[#keys + 1] = k
    end
    table.sort(keys)
    for _, k in ipairs(keys) do
        result[#result + 1] = { key = k, before = Json.null, after = requestedValues[k] }
    end
    for _, c in ipairs(changes) do
        result[#result + 1] = c
    end
    local afterById = {}
    for _, e in ipairs(newList) do
        if type(e) == "table" and e.CorrectionID ~= nil then
            afterById[tostring(e.CorrectionID)] = e
        end
    end
    for i, e in ipairs(oldList) do
        local other
        if type(e) == "table" and e.CorrectionID ~= nil then
            other = afterById[tostring(e.CorrectionID)]
        else
            other = newList[i]
        end
        if not other or not MaskGeometry.entryEqual(e, other) then
            unexpected[#unexpected + 1] = { key = "mask " .. MaskGeometry.entryName(e, i), before = "unchanged",
                after = "changed" }
        end
    end
    res.changes, res.side_effects, res.unexpected_changes = result, side, unexpected
end

local function existingKeptNow(photo, baseline)
    local dev = Safety.read(photo)
    if not dev then
        return true
    end
    return MaskGeometry.existingKept(baseline, dev)
end

local function existingKeptFinal(photo, baseline)
    local dev = Safety.poll(1, 0.2, function() return Safety.read(photo) end)
    if not dev then
        return false, "Lightroom did not return the settings to check the existing masks."
    end
    local kept, name = MaskGeometry.existingKept(baseline, dev)
    if kept then
        return true, nil
    end
    return false, "An existing mask changed (" .. tostring(name) .. ")."
end

local function rollbackInto(res, run, photo, rollback, baseline, reason, message)
    local restored = MaskGeometry.rollback(photo, rollback, baseline, run.view)
    if restored then
        res.rolled_back = true
        Safety.setStatus(res, "failed", reason, message .. " Snapshot '" .. tostring(rollback.name)
            .. "' was restored; it also reverts anything changed on this photo in the same seconds. Check the masks by eye.")
    else
        res.rolled_back = false
        Safety.setStatus(res, "failed", "rollback_failed", message .. " The automatic restore did not confirm. Restore snapshot '"
            .. tostring(rollback and rollback.name) .. "' by hand in the Snapshots panel.")
        run.stop = true
    end
end

local function validateCombine(value)
    if value == nil then
        return {}
    end
    if not Json.isArray(value) then
        Errors.raise("invalid_params", "combine must be an array")
    end
    if #value > 3 then
        Errors.raise("invalid_params", "combine allows at most 3 steps")
    end
    local out = {}
    for i, step in ipairs(value) do
        if type(step) ~= "table" or Json.isArray(step) or step == Json.null then
            Errors.raise("invalid_params", "combine step " .. i .. " must be an object")
        end
        for k in pairs(step) do
            if k ~= "mode" and k ~= "subtype" then
                Errors.raise("invalid_params", "combine step " .. i .. " has an unknown field: " .. tostring(k))
            end
        end
        local mode = Errors.enum(step, "mode", { "add", "subtract", "intersect" }, nil, true)
        local subtype = Errors.enum(step, "subtype", COMBINE_SUBTYPES, nil, true)
        out[#out + 1] = { mode = mode, subtype = subtype }
    end
    return out
end

local function processVersionTooOld(before)
    local pv = tonumber(before.ProcessVersion)
    return pv ~= nil and pv < 6.7
end

function CmdMasks.createMask(params, ctx)
    local subtype = Errors.enum(params, "subtype", AI_SUBTYPES, nil, true)
    local combine = validateCombine(Errors.getParam(params, "combine"))
    local invert = Errors.bool(params, "invert", false)
    local adjustments = Errors.getParam(params, "adjustments")
    if adjustments == nil then
        Errors.raise("invalid_params", "adjustments is required")
    end
    Whitelist.validateAdjustments(adjustments)
    local neutralize = Errors.bool(params, "neutralize_others", true)
    local caps = Capabilities.detect()
    Capabilities.require("masks", nil, caps)
    if #combine > 0 then
        Capabilities.require("mask_combine", nil, caps)
    end
    if invert then
        Capabilities.require("mask_invert", nil, caps)
    end
    local needsAiUpdate = subtype == "people" or subtype == "landscape"
    if needsAiUpdate then
        Capabilities.require("ai_update", nil, caps)
    end
    ctx.logInfo = "subtype=" .. subtype .. " combine=" .. #combine .. " invert=" .. tostring(invert)

    local function perTarget(item, res, run)
        local photo = item.target
        local mask = { id = Json.null, subtype = subtype, combine = Json.array({}), inverted = false, tools = Json.null,
            ai_update = Json.null, modal_suspected = false, values = {}, neutralized = Json.array({}),
            count_before = Json.null, count_after = Json.null }
        res.rollback_snapshot = Json.null
        local before, readErr = Safety.read(photo)
        if not before then
            Safety.setStatus(res, "failed", "sdk_error", readErr)
            return
        end
        if processVersionTooOld(before) then
            Safety.setStatus(res, "skipped", "old_process_version",
                "Masks need a newer process version; use lr_update_process_version first.")
            return
        end
        if MaskGeometry.aiPending(before) then
            Safety.setStatus(res, "skipped", "busy", "AI masks on this photo are still computing; try again in a minute")
            return
        end
        if Safety.capSeconds(ctx, Constants.MASK_CREATE_NEEDS) < Constants.MASK_CREATE_NEEDS then
            res.deferred = true
            return
        end
        local okOpen, openReason = View.openInDevelop(photo, run.view)
        if not okOpen then
            Safety.setStatus(res, "failed", openReason, "Could not open the photo in Develop")
            return
        end
        local prevTool = nil
        local baseline = before
        local rollback = nil
        local requestedValues = nil
        local maskChanged = false
        local function body()
            local okTool
            okTool, prevTool = openMasking()
            if not okTool then
                Safety.setStatus(res, "failed", "mask_unavailable", "the Masking panel did not open")
                return
            end
            local masksBefore = listMasksWithRetry(before)
            if not masksBefore then
                Safety.setStatus(res, "failed", "mask_unavailable",
                    "Lightroom did not list the existing masks; a dialog may be open")
                return
            end
            local idx = beforeIndex(masksBefore)
            local countBefore = idx.count
            mask.count_before = countBefore
            local snap, snapErr = Safety.dailySnapshot(photo)
            if not snap then
                Safety.setStatus(res, "failed", "snapshot_failed", snapErr)
                return
            end
            res.snapshot = snap
            rollback, snapErr = Safety.rollbackPoint(photo, snap)
            if not rollback then
                Safety.setStatus(res, "failed", "snapshot_failed", snapErr)
                return
            end
            res.rollback_snapshot = rollback
            if not View.isActive(photo) then
                Safety.setStatus(res, "failed", "active_photo_changed", "The active photo changed in Lightroom")
                return
            end
            if Safety.capSeconds(ctx, Constants.MASK_CREATE_NEEDS) < Constants.MASK_CREATE_NEEDS then
                res.deferred = true
                return
            end
            baseline = Safety.read(photo) or before
            local storedCountBefore = #MaskGeometry.entries(baseline)
            maskChanged = true
            local okCreate, createErr = LrTasks.pcall(LrDevelopController.createNewMask, "aiSelection", subtype)
            if not okCreate then
                Log.warn("createNewMask raised: " .. Safety.errText(createErr))
            end
            local st = stateOf(nil, idx, nil)
            local lastSig, stable = nil, 0
            local found = Safety.poll(Safety.capSeconds(ctx, 30), 0.25, function()
                local masks = getAllMasks()
                if not masks then
                    stable = 0
                    return false
                end
                st = stateOf(masks, idx, existingKeptNow(photo, baseline))
                if st.sig == lastSig then
                    stable = stable + 1
                else
                    lastSig = st.sig
                    stable = 1
                end
                local good = #st.newList == 1 and st.missing == 0 and not st.changed and st.newId ~= nil
                    and (st.tools == nil or st.tools >= 1)
                return good and stable >= 4
            end)
            if not found then
                if #st.newList == 0 and st.missing == 0 and not st.changed then
                    local now = Safety.read(photo)
                    local notCreatedReason = okCreate and "mask_not_created" or "sdk_error"
                    local msg = needsAiUpdate and PICKER_ONLY:gsub("%.$", "")
                        or ("Lightroom did not create a " .. subtype .. " mask on this photo")
                    if now and not MaskGeometry.storedSame(baseline, now) then
                        rollbackInto(res, run, photo, rollback, baseline, notCreatedReason, msg .. ".")
                    else
                        Safety.setStatus(res, "failed", notCreatedReason, msg)
                    end
                    if not okCreate then
                        res.notes[#res.notes + 1] = "createNewMask raised an error: " .. Safety.errText(createErr)
                    end
                    if Safety.dialogSuspected(photo, dialogCheck) then
                        mask.modal_suspected = true
                        run.stop = true
                        res.message = tostring(res.message) .. " Lightroom may be showing a dialog. Click OK in Lightroom."
                        Log.info("modal suspected photo=" .. tostring(Photos.idOf(photo)) .. " cmd=create_mask")
                    end
                    return
                end
                if #st.newList == 1 and st.newId == nil and st.missing == 0 and not st.changed then
                    rollbackInto(res, run, photo, rollback, baseline, "mask_not_isolated",
                        "Lightroom made a new mask but did not give it an id, so it could not be selected safely.")
                    return
                end
                rollbackInto(res, run, photo, rollback, baseline, "mask_not_isolated",
                    "Lightroom did not create exactly one new mask, or an existing mask changed.")
                return
            end
            local newId = st.newId
            mask.id = newId
            mask.tools = nn(st.tools)
            if not selectAndVerify(newId, Safety.capSeconds(ctx, 8)) then
                rollbackInto(res, run, photo, rollback, baseline, "mask_not_isolated",
                    "The new mask could not be selected.")
                return
            end
            if needsAiUpdate then
                local dev = Safety.read(photo)
                local entry = dev and storedNewEntry(dev, newId, storedCountBefore)
                local _, pendingStored = aiComponentsState(entry)
                local needsNow = Safety.aiPreflight(photo)
                if needsNow == true or pendingStored then
                    local _, internet = Safety.aiPreflight(photo)
                    local started = LrDate.currentTime()
                    if internet then
                        mask.ai_update = { status = "needs_internet" }
                        res.partialReason = "ai_update_needs_internet"
                        res.partialMessage = Safety.AI_INTERNET_MESSAGE
                    else
                        local okAi, codeAi, msgAi = Safety.gate("Editing Plus: AI mask", function()
                            photo:updateAISettings()
                        end)
                        local outcome = "timeout"
                        if okAi then
                            Safety.poll(Safety.capSeconds(ctx, 120), 0.5, function()
                                local d = Safety.read(photo)
                                local e = d and storedNewEntry(d, newId, storedCountBefore)
                                local seen, pending, failed = aiComponentsState(e)
                                if failed then
                                    outcome = "failed"
                                    return true
                                end
                                if e and not pending then
                                    outcome = "done"
                                    return true
                                end
                                return false
                            end)
                        else
                            outcome = "failed"
                        end
                        Log.info("ai_update photo=" .. tostring(Photos.idOf(photo)) .. " place=create_mask status="
                            .. outcome .. " ms=" .. math.floor((LrDate.currentTime() - started) * 1000))
                        mask.ai_update = { status = outcome }
                        if Safety.dialogSuspected(photo, dialogCheck) then
                            mask.modal_suspected = true
                            run.stop = true
                            Log.info("modal suspected photo=" .. tostring(Photos.idOf(photo)) .. " cmd=create_mask")
                        end
                        if outcome == "failed" then
                            rollbackInto(res, run, photo, rollback, baseline, "ai_update_failed",
                                "Lightroom could not compute the " .. subtype .. " mask" .. (msgAi and (": " .. msgAi) or "") .. ".")
                            return
                        elseif outcome == "timeout" then
                            Safety.setStatus(res, "partial", "ai_update_failed",
                                "Lightroom is still computing this mask; check it later with lr_get_develop_settings include_masks.")
                            res.stopWrites = true
                            return
                        end
                    end
                else
                    mask.ai_update = { status = "not_needed" }
                end
            end
            for _, step in ipairs(combine) do
                if Safety.capSeconds(ctx, 30) < 30 then
                    rollbackInto(res, run, photo, rollback, baseline, "out_of_time", OUT_OF_TIME
                        .. " Step: " .. step.mode .. " " .. step.subtype .. ".")
                    return
                end
                if not sameId(selectedMask(), newId) then
                    rollbackInto(res, run, photo, rollback, baseline, "mask_not_isolated",
                        "The new mask stopped being the selected mask.")
                    return
                end
                local masksNow = getAllMasks() or {}
                local current = findById(masksNow, newId)
                local toolsBefore = toolCount(current)
                local fingerprint = current and canonical(current) or nil
                LrTasks.pcall(LrDevelopController[COMBINE_CALLS[step.mode]], "aiSelection", step.subtype)
                local lastS, stableN = nil, 0
                local okStep = Safety.poll(30, 0.25, function()
                    local ms = getAllMasks()
                    if not ms then
                        stableN = 0
                        return false
                    end
                    local m, n = findById(ms, newId)
                    if not m or n ~= 1 or #ms ~= countBefore + 1 or not othersUnchanged(ms, idx, newId) then
                        stableN = 0
                        return false
                    end
                    local tc = toolCount(m)
                    local good
                    if toolsBefore ~= nil and tc ~= nil then
                        good = tc == toolsBefore + 1
                    else
                        good = canonical(m) ~= fingerprint
                    end
                    if not good or not existingKeptNow(photo, baseline) then
                        stableN = 0
                        return false
                    end
                    local sig = canonical(m)
                    if sig == lastS then
                        stableN = stableN + 1
                    else
                        lastS = sig
                        stableN = 1
                    end
                    return stableN >= 4
                end)
                if not okStep then
                    rollbackInto(res, run, photo, rollback, baseline, "mask_not_isolated",
                        "The " .. step.mode .. " " .. step.subtype .. " step did not change only the new mask.")
                    return
                end
                mask.combine[#mask.combine + 1] = { mode = step.mode, subtype = step.subtype }
                local cm = findById(getAllMasks() or {}, newId)
                mask.tools = nn(toolCount(cm))
            end
            if invert then
                if Safety.capSeconds(ctx, 5) < 5 then
                    rollbackInto(res, run, photo, rollback, baseline, "out_of_time", OUT_OF_TIME .. " Step: invert.")
                    return
                end
                local function storedPrint()
                    local d = Safety.read(photo)
                    local e = d and storedNewEntry(d, newId, storedCountBefore)
                    return e and canonical(e) or nil
                end
                local function controllerPrint()
                    local m = findById(getAllMasks() or {}, newId)
                    return m and canonical(m) or nil
                end
                local storedBefore = storedPrint()
                local controllerBefore = controllerPrint()
                local okInv, r = LrTasks.pcall(LrDevelopController.invertMask, newId)
                if not okInv or r == false then
                    rollbackInto(res, run, photo, rollback, baseline, "mask_not_isolated", "Lightroom did not invert the new mask.")
                    return
                end
                local changed = Safety.poll(5, 0.25, function()
                    local c = controllerPrint()
                    if c ~= nil and c ~= controllerBefore then
                        return true
                    end
                    local s = storedBefore and storedPrint() or nil
                    return s ~= nil and s ~= storedBefore
                end)
                if not changed then
                    rollbackInto(res, run, photo, rollback, baseline, "mask_not_isolated", "The inverted mask did not show the change.")
                    return
                end
                mask.inverted = true
            end
            if not sameId(selectedMask(), newId) then
                rollbackInto(res, run, photo, rollback, baseline, "mask_not_isolated",
                    "The new mask stopped being the selected mask.")
                return
            end
            if not timeForValues(ctx, adjustments) then
                rollbackInto(res, run, photo, rollback, baseline, "out_of_time", OUT_OF_TIME .. " Step: local values.")
                return
            end
            local devRef = Safety.read(photo)
            local storedRef = devRef and storedNewEntry(devRef, newId, storedCountBefore)
            local ctl = { requested = {} }
            local okSet, setReason, setMsg = setLocalValues(ctl, photo, newId, adjustments, neutralize, res, ctx)
            if not okSet then
                rollbackInto(res, run, photo, rollback, baseline, setReason, setMsg)
                return
            end
            mask.values = ctl.values
            mask.neutralized = ctl.neutralized
            requestedValues = ctl.values
            local okSave, saveReason, saveMsg = saveValues(ctl, photo, newId, storedCountBefore, storedRef, ctx)
            if not okSave then
                rollbackInto(res, run, photo, rollback, baseline, saveReason, saveMsg)
                return
            end
            local keptFinal, keptMsg = existingKeptFinal(photo, baseline)
            if not keptFinal then
                rollbackInto(res, run, photo, rollback, baseline, "mask_not_isolated", keptMsg)
                return
            end
            mask.values = ctl.values
            requestedValues = ctl.values
            local masksAfter = getAllMasks()
            mask.count_after = masksAfter and #masksAfter or (countBefore + 1)
            if saveReason then
                Safety.setStatus(res, "partial", saveReason, saveMsg)
            elseif res.partialReason then
                Safety.setStatus(res, "partial", res.partialReason, res.partialMessage)
            elseif #res.not_applied > 0 then
                Safety.setStatus(res, "partial", "not_saved", ctl.outOfTime
                    and "Some neutral values were skipped because the command ran out of time."
                    or "Some neutral values could not be confirmed.")
            else
                Safety.setStatus(res, "ok", Json.null)
            end
        end
        local okBody, bodyErr = LrTasks.pcall(body)
        if not okBody then
            local code, message = Errors.parse(bodyErr)
            if code == "internal" then
                code = "sdk_error"
            end
            if rollback and maskChanged and res.status ~= "ok" then
                rollbackInto(res, run, photo, rollback, baseline, code, message)
            else
                Safety.setStatus(res, "failed", code, message)
            end
        end
        if not res.stopWrites then
            restoreTool(prevTool)
        end
        res.stopWrites = nil
        res.partialReason = nil
        res.partialMessage = nil
        local after = Safety.read(photo)
        if after and rollback and not res.rolled_back then
            maskDiff(res, baseline, after, requestedValues, Photos.wbScale(photo))
        end
        res.mask = mask
        Log.info("cmd=create_mask photo=" .. tostring(Photos.idOf(photo)) .. " status=" .. tostring(res.status)
            .. " reason=" .. tostring(res.reason))
    end

    return Safety.runWrite(params, ctx, {
        op = "create_mask",
        label = "mask",
        maxPhotos = Constants.LIMITS.create_mask,
        minSeconds = Constants.MIN_SECONDS.create_mask,
        writeMode = "develop",
        perTarget = perTarget,
    })
end

local function checkFields(t, allowed, label)
    for k in pairs(t) do
        if not allowed[k] then
            Errors.raise("invalid_params", label .. " has an unknown field: " .. tostring(k))
        end
    end
end

local function point(geometry, key)
    local p = geometry[key]
    if type(p) ~= "table" or Json.isArray(p) or p == Json.null then
        Errors.raise("invalid_params", "geometry." .. key .. " must be an object with x and y")
    end
    checkFields(p, { x = true, y = true }, "geometry." .. key)
    local x = Errors.num(p, "x", -0.5, 1.5, nil, true)
    local y = Errors.num(p, "y", -0.5, 1.5, nil, true)
    return { x = x, y = y }
end

local function validateGeometry(kind, geometry)
    if type(geometry) ~= "table" or Json.isArray(geometry) or geometry == Json.null then
        Errors.raise("invalid_params", "geometry must be an object")
    end
    if kind == "linear" then
        checkFields(geometry, { start = true, ["end"] = true }, "geometry")
        return { start = point(geometry, "start"), ["end"] = point(geometry, "end") }
    end
    checkFields(geometry, { center = true, width = true, height = true, feather = true, area = true }, "geometry")
    return {
        center = point(geometry, "center"),
        width = Errors.num(geometry, "width", 0.01, 2, nil, true),
        height = Errors.num(geometry, "height", 0.01, 2, nil, true),
        feather = Errors.num(geometry, "feather", 0, 100, 50),
        area = Errors.enum(geometry, "area", { "inside", "outside" }, "inside"),
    }
end

function CmdMasks.addGradientMask(params, ctx)
    local kind = Errors.enum(params, "kind", { "linear", "radial" }, nil, true)
    local geometryParam = Errors.getParam(params, "geometry")
    if geometryParam == nil then
        Errors.raise("invalid_params", "geometry is required")
    end
    local geometry = validateGeometry(kind, geometryParam)
    local space = Errors.enum(params, "coordinate_space", { "preview", "full_frame" }, "preview")
    local adjustments = Errors.getParam(params, "adjustments")
    if adjustments == nil then
        Errors.raise("invalid_params", "adjustments is required")
    end
    Whitelist.validateAdjustments(adjustments)
    local neutralize = Errors.bool(params, "neutralize_others", true)
    local caps = Capabilities.detect()
    Capabilities.requireMaskGeometry(caps)
    ctx.logInfo = "kind=" .. kind .. " space=" .. space

    local function refusalFor(photo)
        local before, readErr = Safety.read(photo)
        if not before then
            return "failed", "sdk_error", readErr
        end
        if processVersionTooOld(before) then
            return "skipped", "old_process_version",
                "Masks need a newer process version; use lr_update_process_version first."
        end
        local refusal = MaskGeometry.guards(photo, before)
        if refusal then
            return "skipped", "mask_geometry_refused", refusal
        end
        local conv, convErr = MaskGeometry.convert(photo, before, kind, geometry, space)
        if not conv then
            return "skipped", "mask_geometry_refused", convErr
        end
        return nil, before, conv
    end

    local function perTarget(item, res, run)
        local photo = item.target
        local mask = { id = Json.null, kind = kind, coordinate_space = space, geometry_full_frame = Json.null,
            existing_verified = Json.null, values = {}, neutralized = Json.array({}), count_before = Json.null,
            count_after = Json.null }
        res.rollback_snapshot = Json.null
        res.mask = mask
        local status, before, conv = refusalFor(photo)
        if status then
            Safety.setStatus(res, status, before, conv)
            return
        end
        mask.geometry_full_frame = MaskGeometry.report(conv)
        local entry = MaskGeometry.buildEntry(conv)
        local oldCount = #MaskGeometry.entries(before)
        mask.count_before = oldCount
        if Safety.capSeconds(ctx, GRADIENT_WRITE_NEEDS) < GRADIENT_WRITE_NEEDS then
            res.deferred = true
            return
        end
        Safety.flushIfActive(photo, false)
        local snap, snapErr = Safety.dailySnapshot(photo)
        if not snap then
            Safety.setStatus(res, "failed", "snapshot_failed", snapErr)
            return
        end
        res.snapshot = snap
        local rollback
        rollback, snapErr = Safety.rollbackPoint(photo, snap)
        if not rollback then
            Safety.setStatus(res, "failed", "snapshot_failed", snapErr)
            return
        end
        res.rollback_snapshot = rollback
        local baseline = Safety.read(photo) or before
        if not MaskGeometry.exactSame(MaskGeometry.entries(before), MaskGeometry.entries(baseline)) then
            Safety.setStatus(res, "skipped", "mask_geometry_refused", "The masks changed while we prepared the gradient; try again.")
            return
        end
        if Safety.capSeconds(ctx, GRADIENT_WRITE_NEEDS) < GRADIENT_WRITE_NEEDS then
            res.deferred = true
            return
        end
        local out = MaskGeometry.appendWrite(photo, baseline, entry, rollback, run.view)
        if not out.ok then
            Safety.setStatus(res, out.status or "failed", out.reason, out.message)
            if out.rolledBack then
                res.rolled_back = true
            end
            if out.stop then
                run.stop = true
            end
            return
        end
        mask.existing_verified = oldCount
        mask.count_after = out.count
        local correctionId = out.correctionId
        local requestedValues = nil
        local prevTool = nil
        local ctl = { requested = {} }
        local function finishPartial(reason, message)
            Safety.setStatus(res, "partial", reason, message)
        end
        local function body()
            local okOpen, openReason = View.openInDevelop(photo, run.view)
            if not okOpen then
                finishPartial(openReason, "The gradient was placed but Develop did not open, so its sliders were not set.")
                return
            end
            local okTool
            okTool, prevTool = openMasking()
            if not okTool then
                finishPartial("mask_unavailable", "The gradient was placed but the Masking panel did not open, so its sliders were not set.")
                return
            end
            local masks = listMasksWithRetry(out.after)
            local newMask, n = findById(masks or {}, correctionId)
            if not masks or correctionId == nil or n ~= 1 or not newMask then
                finishPartial("mask_not_isolated", NOT_ISOLATED_GRADIENT)
                return
            end
            local newId = maskId(newMask)
            mask.id = newId
            if not selectAndVerify(newId, Safety.capSeconds(ctx, 8)) then
                finishPartial("mask_not_isolated", NOT_ISOLATED_GRADIENT)
                return
            end
            if not timeForValues(ctx, adjustments) then
                finishPartial("out_of_time", "The gradient was placed, but the command ran out of time, so its sliders were not set.")
                return
            end
            local okSet, setReason, setMsg = setLocalValues(ctl, photo, newId, adjustments, neutralize, res, ctx)
            if not okSet then
                rollbackInto(res, run, photo, rollback, baseline, setReason, setMsg)
                return
            end
            mask.values = ctl.values
            mask.neutralized = ctl.neutralized
            requestedValues = ctl.values
            local okSave, saveReason, saveMsg = saveValues(ctl, photo, newId, oldCount, entry, ctx)
            if not okSave then
                rollbackInto(res, run, photo, rollback, baseline, saveReason, saveMsg)
                return
            end
            local keptFinal, keptMsg = existingKeptFinal(photo, baseline)
            if not keptFinal then
                rollbackInto(res, run, photo, rollback, baseline, "mask_not_isolated", keptMsg)
                return
            end
            mask.values = ctl.values
            requestedValues = ctl.values
            if saveReason then
                Safety.setStatus(res, "partial", saveReason, saveMsg)
            elseif #res.not_applied > 0 then
                Safety.setStatus(res, "partial", "not_saved", ctl.outOfTime
                    and "Some neutral values were skipped because the command ran out of time."
                    or "Some neutral values could not be confirmed.")
            else
                Safety.setStatus(res, "ok", Json.null)
            end
        end
        local okBody, bodyErr = LrTasks.pcall(body)
        if not okBody then
            local code, message = Errors.parse(bodyErr)
            if code == "internal" then
                code = "sdk_error"
            end
            if ctl.anySet then
                rollbackInto(res, run, photo, rollback, baseline, code,
                    "Setting the gradient's sliders failed after some were set: " .. tostring(message) .. ".")
            else
                Safety.setStatus(res, "partial", code, "The gradient was placed, but setting its sliders failed: " .. tostring(message))
            end
        end
        restoreTool(prevTool)
        local after = Safety.read(photo)
        if after and not res.rolled_back then
            maskDiff(res, baseline, after, requestedValues, Photos.wbScale(photo))
        end
        Log.info("cmd=add_gradient_mask photo=" .. tostring(Photos.idOf(photo)) .. " status=" .. tostring(res.status)
            .. " reason=" .. tostring(res.reason))
    end

    return Safety.runWrite(params, ctx, {
        op = "add_gradient_mask",
        label = "gradient",
        maxPhotos = Constants.LIMITS.add_gradient_mask,
        minSeconds = Constants.MIN_SECONDS.add_gradient_mask,
        writeMode = "mask_geometry",
        preCheck = function(master)
            local status, reason, message = refusalFor(master)
            if status then
                return status, reason, message
            end
            return nil
        end,
        perTarget = perTarget,
    })
end

return CmdMasks
