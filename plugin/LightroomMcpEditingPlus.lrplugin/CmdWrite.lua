local LrDate = import "LrDate"
local LrDevelopController = import "LrDevelopController"
local LrTasks = import "LrTasks"

local Capabilities = require "Capabilities"
local Constants = require "Constants"
local Errors = require "Errors"
local Feedback = require "Feedback"
local Json = require "Json"
local Log = require "Log"
local Photos = require "Photos"
local SafeCopy = require "SafeCopy"
local Safety = require "Safety"
local Settings = require "Settings"
local View = require "View"
local Whitelist = require "Whitelist"

local CmdWrite = {}

local function getRange(param)
    local ok, lo, hi = LrTasks.pcall(LrDevelopController.getRange, param)
    if ok and type(lo) == "number" and type(hi) == "number" then
        return lo, hi
    end
    return nil, nil
end

local function getValue(param)
    local ok, v = LrTasks.pcall(LrDevelopController.getValue, param)
    if ok then
        return v
    end
    return nil
end

local function setAndConfirm(param, value, tol)
    for attempt = 1, 4 do
        LrTasks.pcall(LrDevelopController.setValue, param, value)
        local v = tonumber(getValue(param))
        if v and math.abs(v - value) <= tol then
            return true, v
        end
        if attempt < 4 then
            LrTasks.sleep(0.25)
        end
    end
    return false, tonumber(getValue(param))
end

local function historyNameFor(keys)
    local first = {}
    for i = 1, math.min(3, #keys) do
        first[i] = keys[i]
    end
    local name = "Editing Plus: " .. table.concat(first, ", ")
    if #keys > 3 then
        name = name .. " +" .. (#keys - 3)
    end
    return name
end

function CmdWrite.setDevelopSettings(params, ctx)
    local settings = params.settings
    if settings == nil or settings == Json.null then
        Errors.raise("invalid_params", "settings is required")
    end
    Whitelist.validateSettings(settings)
    local mode = Settings.developWriteMode()
    local orderedKeys = {}
    local needsController = false
    for _, e in ipairs(Whitelist.KEYS) do
        if settings[e.key] ~= nil then
            orderedKeys[#orderedKeys + 1] = e.key
            if e.path == "controller" or (mode == "live" and e.path == "both") then
                needsController = true
            end
        end
    end
    local caps = Capabilities.detect()
    if needsController then
        Capabilities.require("develop_control", "These settings need the Develop module, which this Lightroom build does not offer to plug-ins", caps)
    end
    Capabilities.require("snapshots", nil, caps)
    ctx.logInfo = "keys=" .. table.concat(orderedKeys, ",")
    local historyName = historyNameFor(orderedKeys)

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
        local scale = Photos.wbScale(photo)
        local plan = Whitelist.normalize(settings, before, scale, mode)
        if plan.error then
            Safety.setStatus(res, "skipped", plan.error.reason, plan.error.message)
            return
        end
        res.adjusted = plan.adjusted
        local catItems, ctlItems = {}, {}
        for _, it in ipairs(plan.items) do
            it.tol = Whitelist.tolerance(it.entry, scale)
            if it.via == "catalog" then
                catItems[#catItems + 1] = it
            else
                ctlItems[#ctlItems + 1] = it
            end
        end
        if mode == "live" then
            res.write_path = "live"
        elseif #ctlItems > 0 then
            res.write_path = "catalog+controller"
        else
            res.write_path = "catalog"
        end
        local openedHere = false
        local ctlBefore = {}
        if #ctlItems > 0 then
            local okOpen, reason = View.openInDevelop(photo, run.view)
            if not okOpen then
                Safety.setStatus(res, "failed", reason, "Could not open the photo in Develop")
                return
            end
            openedHere = true
            for _, it in ipairs(ctlItems) do
                ctlBefore[it.ctl] = getValue(it.ctl)
                local lo, hi = getRange(it.ctl)
                if lo then
                    local c = Whitelist.clamp(it.value, lo, hi)
                    if c ~= it.value then
                        res.adjusted[#res.adjusted + 1] = { key = it.key, requested = it.requested, used = c,
                            reason = "controller_range" }
                        it.value = c
                    end
                    if it.entry.type == "ctl" then
                        it.tol = Whitelist.tolerance(it.entry, scale, lo, hi)
                    end
                elseif it.entry.type == "ctl" then
                    it.noRange = true
                end
                it.tol = it.tol or (1e-5 * math.max(1, math.abs(it.value)))
            end
        end
        local writable = 0
        local same = true
        for _, it in ipairs(catItems) do
            writable = writable + 1
            if not Safety.equal(before[it.storage], it.value, it.tol) then
                same = false
            end
        end
        for _, it in ipairs(ctlItems) do
            if it.noRange then
                res.not_applied[#res.not_applied + 1] = { key = it.key, requested = it.value, after = Json.null,
                    reason = "no_range" }
            else
                writable = writable + 1
                local cur = tonumber(ctlBefore[it.ctl])
                if it.storage and cur == nil then
                    cur = before[it.storage]
                end
                if not Safety.equal(cur, it.value, it.tol) then
                    same = false
                end
            end
        end
        if writable == 0 then
            Safety.setStatus(res, "failed", "sdk_error", "no requested value was applied")
            return
        end
        if same then
            Safety.setStatus(res, "unchanged", Json.null, "every requested value already matched")
            return
        end
        local snap, snapErr = Safety.dailySnapshot(photo)
        if not snap then
            Safety.setStatus(res, "failed", "snapshot_failed", snapErr)
            return
        end
        res.snapshot = snap
        Safety.flushIfActive(photo, openedHere)
        local changedNote = false
        local function catalogWrite(items)
            local writes = {}
            for _, it in ipairs(items) do
                writes[it.storage] = it.value
            end
            return Safety.gate("Editing Plus: develop settings", function()
                local fresh = photo:getDevelopSettings()
                if type(fresh) == "table" and Safety.differs(before, fresh) then
                    before = fresh
                    changedNote = true
                end
                photo:applyDevelopSettings(Whitelist.stripMaskKeys(writes), historyName, false, false)
            end)
        end
        local function landed(after, it)
            return after ~= nil and Safety.equal(after[it.storage], it.value, it.tol)
        end
        local after = nil
        local function pollCatalog(items)
            Safety.poll(3, 0.1, function()
                after = Safety.read(photo) or after
                if not after then
                    return false
                end
                for _, it in ipairs(items) do
                    if not landed(after, it) then
                        return false
                    end
                end
                return true
            end)
        end
        if #catItems > 0 then
            local okGate, code, msg = catalogWrite(catItems)
            if not okGate then
                Safety.setStatus(res, "failed", code, msg)
                return
            end
            pollCatalog(catItems)
        end
        local ctlAfter = {}
        local activeLost = false
        local ctlWritten = {}
        local function controllerPass(items)
            for _, it in ipairs(items) do
                if not it.noRange then
                    if not View.isActive(photo) then
                        activeLost = true
                        return
                    end
                    local okSet, v = setAndConfirm(it.ctl, it.value, it.tol)
                    ctlAfter[it.ctl] = v
                    ctlWritten[#ctlWritten + 1] = it
                end
            end
        end
        local function settleController(items)
            LrTasks.pcall(LrDevelopController.stopTracking, false)
            LrTasks.sleep(1.0)
            Safety.poll(10, 0.25, function()
                after = Safety.read(photo) or after
                local allOk = true
                for _, it in ipairs(items) do
                    if not it.noRange then
                        local v = tonumber(getValue(it.ctl))
                        if v ~= nil then
                            ctlAfter[it.ctl] = v
                        end
                        if it.storage and not landed(after, it) then
                            allOk = false
                        end
                    end
                end
                return allOk
            end)
        end
        if #ctlItems > 0 then
            if mode == "live" then
                LrTasks.pcall(LrDevelopController.revealAdjustedControls, true)
                for _, it in ipairs(ctlItems) do
                    if not it.noRange then
                        LrTasks.pcall(LrDevelopController.revealPanelIfVisible, it.ctl)
                        break
                    end
                end
            end
            controllerPass(ctlItems)
            settleController(ctlItems)
        end
        if not after then
            after = Safety.read(photo) or before
        end
        local function isApplied(it)
            if it.noRange then
                return false
            end
            if it.storage and landed(after, it) then
                return true
            end
            if it.via ~= "controller" then
                return false
            end
            local v = tonumber(ctlAfter[it.ctl])
            return v ~= nil and math.abs(v - it.value) <= it.tol
        end
        if not activeLost then
            local retryCat, retryCtl = {}, {}
            for _, it in ipairs(catItems) do
                if not isApplied(it) then
                    retryCat[#retryCat + 1] = it
                end
            end
            for _, it in ipairs(ctlItems) do
                if not it.noRange and not isApplied(it) then
                    retryCtl[#retryCtl + 1] = it
                end
            end
            if #retryCat > 0 then
                local okGate = catalogWrite(retryCat)
                if okGate then
                    pollCatalog(retryCat)
                end
            end
            if #retryCtl > 0 and View.isActive(photo) then
                controllerPass(retryCtl)
                settleController(retryCtl)
            end
        end
        local applied = 0
        local written = {}
        local writtenStorage = {}
        for _, it in ipairs(plan.items) do
            if not it.noRange then
                written[it.key] = true
                if it.storage then
                    writtenStorage[it.storage] = true
                end
                if isApplied(it) then
                    applied = applied + 1
                else
                    local afterValue = Json.null
                    if it.storage and after[it.storage] ~= nil then
                        afterValue = Safety.display(it.storage, after[it.storage])
                    elseif ctlAfter[it.ctl] ~= nil then
                        afterValue = ctlAfter[it.ctl]
                    end
                    res.not_applied[#res.not_applied + 1] = { key = it.key, requested = it.value, after = afterValue,
                        reason = Json.null }
                end
            end
        end
        local rotated = type(before.orientation) == "string" and before.orientation ~= "AB"
        local liveTexture = mode == "live" and settings.Texture ~= nil
        local function classify(key)
            if writtenStorage[key] then
                return "changes"
            end
            if key == "MaskGroupBasedCorrections" or key == "EnableMaskGroupBasedCorrections" then
                return "unexpected"
            end
            if Safety.sideEffectAllowed(key, written, { rotated = rotated, liveTexture = liveTexture }) then
                return "side_effects"
            end
            return "unexpected"
        end
        res.changes, res.side_effects, res.unexpected_changes = Safety.diff(before, after, classify, scale)
        for _, it in ipairs(ctlItems) do
            if not it.storage and not it.noRange then
                local b, a = ctlBefore[it.ctl], ctlAfter[it.ctl]
                if not Safety.equal(tonumber(b), tonumber(a), it.tol) then
                    res.changes[#res.changes + 1] = { key = it.key, before = b ~= nil and b or Json.null,
                        after = a ~= nil and a or Json.null }
                end
            end
        end
        if rotated then
            for key in pairs(written) do
                if Safety.startsWith(key, "Perspective") or key == "CropAngle" then
                    res.warnings[#res.warnings + 1] = "This photo is rotated (orientation " .. tostring(before.orientation)
                        .. "); Lightroom may apply Perspective and straighten values along the rotated axes. Check a preview."
                    break
                end
            end
        end
        if settings.WhiteBalance == "Auto" then
            local recomputed = false
            for _, k in ipairs({ "Temperature", "Tint", "IncrementalTemperature", "IncrementalTint" }) do
                if not Safety.equal(before[k], after[k], 0.5) then
                    recomputed = true
                end
            end
            if not recomputed then
                res.warnings[#res.warnings + 1] = "Lightroom stored Auto white balance but did not recompute Temperature and Tint here; use lr_auto_white_balance for a computed result."
            end
        end
        if liveTexture and not Safety.equal(before.ProcessVersion, after.ProcessVersion, nil) then
            res.warnings[#res.warnings + 1] = "Lightroom updated the process version of this photo because Texture was changed in Develop."
        end
        if changedNote then
            res.notes[#res.notes + 1] = "Settings changed in Lightroom since the first read; the diff uses the newer state."
        end
        if activeLost then
            Safety.setStatus(res, "failed", "active_photo_changed",
                "The active photo changed in Lightroom during the write; keys already set stay")
        elseif #res.not_applied == 0 then
            Safety.setStatus(res, "ok", Json.null)
        elseif applied > 0 then
            Safety.setStatus(res, "partial", Json.null, "Some requested values did not land")
        else
            Safety.setStatus(res, "failed", "sdk_error", "no requested value was applied")
        end
    end

    local result = Safety.runWrite(params, ctx, {
        op = "set_develop_settings",
        label = "set develop settings",
        maxPhotos = Constants.LIMITS.set_develop_settings,
        minSeconds = Constants.MIN_SECONDS.set_develop_settings,
        writeMode = mode,
        perTarget = perTarget,
    })
    return result
end

local function trim(s)
    s = string.gsub(s, "^%s+", "")
    s = string.gsub(s, "%s+$", "")
    return s
end

function CmdWrite.createSnapshot(params, ctx)
    local name = Json.opt(params, "name")
    if type(name) ~= "string" then
        Errors.raise("invalid_params", "name is required")
    end
    name = trim(name)
    if #name < 1 or #name > 64 then
        Errors.raise("invalid_params", "name must be 1 to 64 characters")
    end
    if string.lower(string.sub(name, 1, #Constants.RESERVED_PREFIX)) == Constants.RESERVED_PREFIX then
        Errors.raise("invalid_params", "Names starting with 'editing-plus ' are reserved for automatic snapshots")
    end
    Capabilities.require("snapshots")
    local function perTarget(item, res, run)
        local photo = item.target
        local created = nil
        local okGate, code, msg = Safety.gate("Editing Plus: snapshot", function()
            created = photo:createDevelopSnapshot(name, false)
        end)
        if not okGate then
            Safety.setStatus(res, "failed", code, msg)
            return
        end
        if created == false then
            Safety.setStatus(res, "failed", "name_exists", "A snapshot with this name already exists on this photo")
            return
        end
        local found = Safety.findSnapshotByName(photo, name)
        if not found then
            LrTasks.sleep(0.3)
            found = Safety.findSnapshotByName(photo, name)
        end
        if not found then
            Safety.setStatus(res, "failed", "snapshot_failed", "The new snapshot did not appear in the snapshot list")
            return
        end
        res.snapshot = { id = tostring(found.snapshotID), name = name, created = true }
        Safety.setStatus(res, "ok", Json.null)
    end
    return Safety.runWrite(params, ctx, {
        op = "create_snapshot",
        label = "snapshot",
        maxPhotos = Constants.LIMITS.create_snapshot,
        minSeconds = Constants.MIN_SECONDS.create_snapshot,
        writeMode = "catalog",
        noReveal = true,
        skipBusyCheck = false,
        perTarget = perTarget,
    })
end

function CmdWrite.restoreSnapshot(params, ctx)
    Capabilities.require("snapshots")
    local sid = Json.opt(params, "snapshot_id")
    local sname = Json.opt(params, "snapshot_name")
    if (sid == nil) == (sname == nil) then
        Errors.raise("invalid_params", "Give exactly one of snapshot_id or snapshot_name")
    end
    if sid ~= nil then
        local uuid = type(sid) == "string" and #sid == 36
            and sid:match("^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$") ~= nil
        local short = type(sid) == "string" and #sid >= 1 and #sid <= 32 and sid:match("^[%w_%.:%-]+$") ~= nil
        if not uuid and not short then
            Errors.raise("invalid_params", "snapshot_id must be a Lightroom snapshot id from lr_list_snapshots, "
                .. "for example 716771CD-C9E8-4656-95D1-9F9516F1C180")
        end
    end
    if sname ~= nil and (type(sname) ~= "string" or #sname < 1 or #sname > 200) then
        Errors.raise("invalid_params", "snapshot_name must be a string of 1 to 200 characters")
    end
    local photo, requestedId = Photos.resolveOne(params, "photo_id")
    if Photos.isVideo(photo) then
        Errors.raise("unsupported", "Videos have no develop snapshots here")
    end
    local safeCopy = Settings.safeCopyMode()
    local target, kind, note
    if safeCopy then
        local copy, master, findNote = SafeCopy.find(photo)
        if not copy then
            Errors.raise("no_editing_copy", "This photo has no editing-plus copy yet, so there is nothing to restore there.")
        end
        target, kind, note = copy, "editing_copy", findNote
    else
        target = photo
        kind = Photos.raw(photo, "isVirtualCopy") == true and "virtual_copy" or "master"
    end
    Photos.remember(target)
    local snapshots = Safety.listSnapshots(target)
    local chosen = nil
    if sid ~= nil then
        for _, s in ipairs(snapshots) do
            if tostring(s.snapshotID) == sid then
                chosen = s
                break
            end
        end
    else
        local matches = {}
        for _, s in ipairs(snapshots) do
            if s.name == sname then
                matches[#matches + 1] = s
            end
        end
        if #matches > 1 then
            local cands = Json.array({})
            for _, s in ipairs(matches) do
                cands[#cands + 1] = { id = tostring(s.snapshotID), name = s.name }
            end
            Errors.raise("ambiguous", "Several snapshots have this name; use snapshot_id", { candidates = cands })
        end
        chosen = matches[1]
    end
    if not chosen then
        local available = Json.array({})
        for i, s in ipairs(snapshots) do
            if i > 20 then
                break
            end
            available[#available + 1] = tostring(s.name)
        end
        Errors.raise("not_found", "No such snapshot on this photo", { available = available, what = "snapshot" })
    end
    local view = View.capture()
    local res = Safety.newResult(requestedId)
    res.kind = kind
    res.note = note or Json.null
    res.photo = Photos.row(target)
    local item = { requested_id = requestedId, requested = photo, target = target, kind = kind, copyCreated = false }
    local locked = Safety.lockedSet({ target })
    local edited = false
    if locked[Photos.idOf(target)] then
        Safety.setStatus(res, "skipped", "busy", Safety.BUSY_MESSAGE)
    else
        local before, readErr = Safety.read(target)
        if not before then
            Safety.setStatus(res, "failed", "sdk_error", readErr)
        else
            local snap, snapErr = Safety.dailySnapshot(target)
            if not snap then
                Safety.setStatus(res, "failed", "snapshot_failed", snapErr)
            else
                res.snapshot = snap
                Safety.flushIfActive(target, false)
                local done, callMode, after, gateOk, code, msg = Safety.restoreSnapshot(target, chosen.snapshotID, view,
                    function(a) return Safety.differs(before, a) end, 3, 0.1)
                res.call_mode = callMode
                if done then
                    local scale = Photos.wbScale(target)
                    res.changes, res.side_effects, res.unexpected_changes = Safety.diff(before, after,
                        function() return "changes" end, scale)
                    if #res.changes == 0 then
                        Safety.setStatus(res, "unchanged", Json.null,
                            "Lightroom did not change any setting; the photo may already match this snapshot.")
                    else
                        Safety.setStatus(res, "ok", Json.null)
                        edited = true
                    end
                elseif not gateOk then
                    Safety.setStatus(res, "failed", code or "write_rejected", msg)
                else
                    Safety.setStatus(res, "unchanged", Json.null,
                        "Lightroom did not change any setting; the photo may already match this snapshot.")
                end
            end
        end
    end
    if edited then
        Safety.lastWriteAt[Photos.idOf(target)] = LrDate.currentTime()
        res.photo = Photos.row(target)
    end
    res.summary = Safety.buildSummary(res, item)
    local warnings = Json.array({})
    local revealed = Json.null
    local viewRestored = false
    local didReveal = false
    if edited and Settings.revealEditedPhoto() and View.currentModule() == "develop" then
        if View.selectOnly(target, { allowSourceSwitch = false, quick = 3, view = view }) then
            revealed = Photos.idOf(target)
            didReveal = true
        end
    end
    if not didReveal and View.changed(view) then
        for _, w in ipairs(View.restore(view)) do
            warnings[#warnings + 1] = w
        end
        viewRestored = true
    end
    if edited then
        Feedback.bezel("restore snapshot", { target })
    end
    LrTasks.sleep(3.0)
    local counts = { ok = 0, partial = 0, unchanged = 0, skipped = 0, failed = 0 }
    counts[res.status] = 1
    Log.info("restore photo=" .. tostring(Photos.idOf(target)) .. " status=" .. res.status .. " call_mode="
        .. tostring(res.call_mode))
    ctx.logInfo = "photo=" .. tostring(Photos.idOf(target))
    local message
    if edited then
        message = "Snapshot restored."
        if safeCopy then
            message = message .. " The editing-plus copy was restored (safe copy mode is on)."
        end
    else
        message = "Nothing was restored: " .. tostring(res.message ~= Json.null and res.message or res.reason)
    end
    return {
        operation = "restore_snapshot",
        safe_copy_mode = safeCopy,
        write_mode = "catalog",
        results = Json.array({ res }),
        counts = counts,
        unexpected_change_count = #res.unexpected_changes,
        remaining_ids = Json.array({}),
        cancelled = false,
        revealed_photo_id = revealed,
        view_restored = viewRestored,
        warnings = warnings,
        message = message,
        restored = { id = tostring(chosen.snapshotID), name = tostring(chosen.name) },
        settle_s = 3,
    }
end

return CmdWrite
