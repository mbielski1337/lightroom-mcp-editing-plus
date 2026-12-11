local LrApplication = import "LrApplication"
local LrDate = import "LrDate"
local LrTasks = import "LrTasks"

local Constants = require "Constants"
local Errors = require "Errors"
local Feedback = require "Feedback"
local Json = require "Json"
local Log = require "Log"
local Photos = require "Photos"
local SafeCopy = require "SafeCopy"
local Settings = require "Settings"
local View = require "View"
local Whitelist = require "Whitelist"

local Safety = {}

Safety.lastWriteAt = {}

local BOOKKEEPING = { HasSettings = true, AlreadyApplied = true, Version = true }
Safety.BOOKKEEPING = BOOKKEEPING

local function catalog()
    return LrApplication.activeCatalog()
end

local function now()
    return LrDate.currentTime()
end

function Safety.errText(err)
    local s = tostring(err)
    s = string.gsub(s, '^%[string "[^"]*"%]:%d+: ', "")
    local code, msg = string.match(s, "^LRMEP|([%w_]+)|(.*)$")
    if code then
        s = msg
    end
    return Errors.oneLine(s)
end

function Safety.read(photo)
    local ok, settings = LrTasks.pcall(function() return photo:getDevelopSettings() end)
    if ok and type(settings) == "table" then
        return settings, nil
    end
    if ok then
        return nil, "Lightroom returned no develop settings"
    end
    return nil, Safety.errText(settings)
end

function Safety.poll(seconds, interval, fn)
    local deadline = now() + seconds
    local value = fn()
    while not value and now() < deadline do
        LrTasks.sleep(interval)
        value = fn()
    end
    return value
end

function Safety.hardLeft(ctx)
    if ctx and ctx.hardLeft then
        return ctx.hardLeft()
    end
    return math.huge
end

function Safety.capSeconds(ctx, seconds)
    local left = Safety.hardLeft(ctx) - Constants.MASK_RESERVE
    if left < seconds then
        return math.max(0, left)
    end
    return seconds
end

function Safety.gate(name, fn)
    local cat = catalog()
    local okCall, status = LrTasks.pcall(function()
        return cat:withWriteAccessDo(name, fn, { timeout = Constants.GATE_TIMEOUT })
    end)
    if not okCall then
        return false, "write_rejected", Safety.errText(status)
    end
    if status == "executed" then
        return true, nil, nil
    end
    return false, "catalog_busy", "Lightroom's catalog was busy (" .. tostring(status) .. ")"
end

local function deepEqual(a, b)
    local seen = {}
    for k, v in pairs(a) do
        seen[k] = true
        if not Safety.equal(v, b[k], nil) then
            return false
        end
    end
    for k, v in pairs(b) do
        if not seen[k] and not Safety.equal(a[k], v, nil) then
            return false
        end
    end
    return true
end

function Safety.equal(a, b, tol)
    if a == Json.null then
        a = nil
    end
    if b == Json.null then
        b = nil
    end
    if a == nil or b == nil then
        local other = a
        if other == nil then
            other = b
        end
        if other == nil or other == false or other == 0 then
            return true
        end
        if type(other) == "number" and math.abs(other) <= (tol or 1e-5) then
            return true
        end
        if type(other) == "table" and next(other) == nil then
            return true
        end
        return false
    end
    local ta, tb = type(a), type(b)
    if ta == "boolean" and tb == "number" then
        return (a and 1 or 0) == b
    end
    if ta == "number" and tb == "boolean" then
        return (b and 1 or 0) == a
    end
    if ta ~= tb then
        if ta == "number" and tb == "string" and tonumber(b) then
            return Safety.equal(a, tonumber(b), tol)
        end
        if ta == "string" and tb == "number" and tonumber(a) then
            return Safety.equal(tonumber(a), b, tol)
        end
        return false
    end
    if ta == "number" then
        local t = tol or (1e-5 * math.max(1, math.abs(a)))
        return math.abs(a - b) <= t
    end
    if ta == "table" then
        return deepEqual(a, b)
    end
    return a == b
end

function Safety.differs(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then
        return a ~= b
    end
    local seen = {}
    for k, v in pairs(a) do
        seen[k] = true
        if not BOOKKEEPING[k] and not Safety.equal(v, b[k], nil) then
            return true
        end
    end
    for k, v in pairs(b) do
        if not seen[k] and not BOOKKEEPING[k] and not Safety.equal(a[k], v, nil) then
            return true
        end
    end
    return false
end

function Safety.maskCount(v)
    if type(v) ~= "table" or v == Json.null then
        return 0
    end
    local n = 0
    for _, entry in ipairs(v) do
        if type(entry) == "table" and (entry.What == nil or entry.What == "Correction") then
            n = n + 1
        end
    end
    return n
end

function Safety.display(storageKey, v)
    if v == nil or v == Json.null then
        return Json.null
    end
    if storageKey == "MaskGroupBasedCorrections" then
        return "<" .. Safety.maskCount(v) .. " masks>"
    end
    if type(v) ~= "table" then
        return v
    end
    local e = Whitelist.entryForStorage(storageKey)
    if e and e.type == "curve" then
        return Whitelist.curvePairs(v)
    end
    local n = #v
    if n > 0 and n <= 64 then
        local count = 0
        for _ in pairs(v) do
            count = count + 1
        end
        if count == n then
            local allNumbers = true
            for i = 1, n do
                if type(v[i]) ~= "number" then
                    allNumbers = false
                    break
                end
            end
            if allNumbers then
                local out = Json.array({})
                for i = 1, n do
                    out[i] = v[i]
                end
                return out
            end
        end
    end
    return "<table>"
end

function Safety.diff(before, after, classify, scale)
    local changes, sideEffects, unexpected = Json.array({}), Json.array({}), Json.array({})
    before = before or {}
    after = after or {}
    local keys = {}
    local seen = {}
    for k in pairs(before) do
        if type(k) == "string" and not seen[k] then
            seen[k] = true
            keys[#keys + 1] = k
        end
    end
    for k in pairs(after) do
        if type(k) == "string" and not seen[k] then
            seen[k] = true
            keys[#keys + 1] = k
        end
    end
    table.sort(keys)
    for _, key in ipairs(keys) do
        local e = Whitelist.entryForStorage(key)
        local tol = e and Whitelist.tolerance(e, scale) or nil
        if not Safety.equal(before[key], after[key], tol) then
            local bucket = classify(key)
            local entry = {
                key = e and Whitelist.publicName(key) or key,
                before = Safety.display(key, before[key]),
                after = Safety.display(key, after[key]),
            }
            if bucket == "changes" then
                changes[#changes + 1] = entry
            elseif bucket == "side_effects" then
                sideEffects[#sideEffects + 1] = entry
            elseif bucket ~= "ignore" then
                unexpected[#unexpected + 1] = entry
            end
        end
    end
    return changes, sideEffects, unexpected
end

local function startsWith(s, prefix)
    return string.sub(s, 1, #prefix) == prefix
end

Safety.startsWith = startsWith

local WB_KEYS = { WhiteBalance = true, Temperature = true, Tint = true, IncrementalTemperature = true,
    IncrementalTint = true }

function Safety.sideEffectAllowed(key, written, opts)
    opts = opts or {}
    if BOOKKEEPING[key] then
        return true
    end
    if written.WhiteBalance and WB_KEYS[key] and key ~= "WhiteBalance" then
        return true
    end
    if (written.Temperature or written.Tint) and WB_KEYS[key] then
        return true
    end
    if written.ConvertToGrayscale and (key == "EnableGrayscaleMix" or startsWith(key, "GrayMixer")) then
        return true
    end
    local curveWritten, perspectiveWritten, colorGradingWritten = false, false, false
    for pk in pairs(written) do
        local e = Whitelist.BY_KEY[pk]
        if startsWith(pk, "Parametric") or (e and e.type == "curve") then
            curveWritten = true
        end
        if startsWith(pk, "Perspective") then
            perspectiveWritten = true
        end
        if e and e.group == "colorGrading" then
            colorGradingWritten = true
        end
    end
    if (curveWritten or written.CurveRefineSaturation) and (key == "ToneCurveName2012" or key == "ToneCurveName") then
        return true
    end
    if written.LensProfileEnable and startsWith(key, "LensProfile") then
        return true
    end
    if perspectiveWritten then
        if startsWith(key, "Upright") or startsWith(key, "Crop") or key == "HasCrop" then
            return true
        end
        if opts.rotated and startsWith(key, "Perspective") then
            return true
        end
    end
    if written.CropAngle and (startsWith(key, "Crop") or key == "HasCrop") then
        return true
    end
    if opts.liveTexture and key == "ProcessVersion" then
        return true
    end
    if colorGradingWritten then
        local e = Whitelist.entryForStorage(key)
        if e and e.group == "colorGrading" then
            return true
        end
    end
    return false
end

function Safety.todayName()
    return Constants.SNAPSHOT_PREFIX .. LrDate.timeToUserFormat(now(), "%Y-%m-%d")
end

function Safety.listSnapshots(photo)
    local ok, list = LrTasks.pcall(function() return photo:getDevelopSnapshots() end)
    if ok and type(list) == "table" then
        return list
    end
    return {}
end

function Safety.findSnapshotByName(photo, name)
    for _, s in ipairs(Safety.listSnapshots(photo)) do
        if s.name == name then
            return s
        end
    end
    return nil
end

local function snapRecord(s, name, created)
    return { id = tostring(s.snapshotID), name = name, created = created }
end

function Safety.dailySnapshot(photo)
    local name = Safety.todayName()
    local found = Safety.findSnapshotByName(photo, name)
    if found then
        return snapRecord(found, name, false), nil
    end
    local result = nil
    local ok, code, msg = Safety.gate("Editing Plus: snapshot", function()
        result = photo:createDevelopSnapshot(name, false)
    end)
    if not ok then
        return nil, "Lightroom did not create the safety snapshot: " .. tostring(msg)
    end
    found = Safety.findSnapshotByName(photo, name)
    if not found then
        LrTasks.sleep(0.3)
        found = Safety.findSnapshotByName(photo, name)
    end
    if not found then
        return nil, "The safety snapshot did not appear in the snapshot list"
    end
    local created = result ~= false
    Log.info("snapshot photo=" .. tostring(Photos.idOf(photo)) .. " daily created=" .. tostring(created))
    return snapRecord(found, name, created), nil
end

function Safety.rollbackSnapshot(photo)
    local base = Constants.ROLLBACK_PREFIX .. LrDate.timeToUserFormat(now(), "%Y-%m-%d %H:%M:%S")
    local existing = {}
    for _, s in ipairs(Safety.listSnapshots(photo)) do
        if type(s.name) == "string" then
            existing[s.name] = true
        end
    end
    local candidates = {}
    if not existing[base] then
        candidates[#candidates + 1] = base
    end
    for i = 2, 9 do
        local n = base .. " (" .. i .. ")"
        if not existing[n] then
            candidates[#candidates + 1] = n
        end
    end
    if #candidates == 0 then
        return nil, "No free name for the rollback snapshot"
    end
    local used = nil
    local ok, code, msg = Safety.gate("Editing Plus: snapshot", function()
        for _, n in ipairs(candidates) do
            local r = photo:createDevelopSnapshot(n, false)
            if r ~= false then
                used = n
                return
            end
        end
    end)
    if not ok then
        return nil, "Lightroom did not create the rollback snapshot: " .. tostring(msg)
    end
    if not used then
        return nil, "Every rollback snapshot name was taken"
    end
    local found = Safety.findSnapshotByName(photo, used)
    if not found then
        LrTasks.sleep(0.3)
        found = Safety.findSnapshotByName(photo, used)
    end
    if not found then
        return nil, "The rollback snapshot did not appear in the snapshot list"
    end
    Log.info("snapshot photo=" .. tostring(Photos.idOf(photo)) .. " rollback created=true")
    return snapRecord(found, used, true), nil
end

function Safety.rollbackPoint(photo, daily)
    if type(daily) == "table" and daily.created == true and daily.id then
        Log.info("snapshot photo=" .. tostring(Photos.idOf(photo)) .. " rollback reuses daily")
        return { id = daily.id, name = daily.name, created = true }, nil
    end
    return Safety.rollbackSnapshot(photo)
end

function Safety.flushIfActive(photo, openedHere)
    if openedHere then
        return
    end
    if View.currentModule() == "develop" and View.isActive(photo) then
        local LrDevelopController = import "LrDevelopController"
        LrTasks.pcall(LrDevelopController.stopTracking, true)
        LrTasks.sleep(0.5)
    end
end

function Safety.dialogSuspected(photo, extraCheck)
    if View.currentModule() ~= "develop" then
        return false
    end
    local LrDevelopController = import "LrDevelopController"
    local responsive = Safety.poll(2, 0.25, function()
        local ok, v = LrTasks.pcall(LrDevelopController.getValue, "Exposure")
        return ok and type(tonumber(v)) == "number"
    end)
    if not responsive then
        return true
    end
    if extraCheck then
        return extraCheck(photo) == true
    end
    return false
end

function Safety.aiPreflight(photo)
    if type(photo.needsUpdateAISettings) ~= "function" then
        return nil, false
    end
    local ok, needs, list = LrTasks.pcall(function() return photo:needsUpdateAISettings() end)
    if not ok then
        return nil, false
    end
    local internet = false
    if type(list) == "table" then
        for _, a in ipairs(list) do
            if type(a) == "table" and a.needsInternetForUpdate == true then
                internet = true
            end
        end
    end
    return needs == true, internet
end

Safety.AI_INTERNET_MESSAGE = "Lightroom says this AI update needs the internet, so we did not start it. Press Update in Lightroom's AI Edit Status panel if you want it."

function Safety.restoreSnapshot(photo, snapshotId, view, isDone, seconds, interval)
    local callMode = "library"
    local rawId = snapshotId
    for _, s in ipairs(Safety.listSnapshots(photo)) do
        if tostring(s.snapshotID) == tostring(snapshotId) then
            rawId = s.snapshotID
            break
        end
    end
    local function attempt()
        return Safety.gate("Editing Plus: restore snapshot", function()
            photo:applyDevelopSnapshot(rawId)
        end)
    end
    local ok, code, msg = attempt()
    local after = nil
    local done = false
    if ok then
        done = Safety.poll(seconds, interval, function()
            after = Safety.read(photo)
            return after and isDone(after)
        end) and true or false
    end
    if not done then
        callMode = "develop"
        local opened = false
        if view then
            opened = View.openInDevelop(photo, view)
        end
        LrTasks.sleep(1.0)
        local ok2, code2, msg2 = attempt()
        if ok2 then
            ok, code, msg = true, nil, nil
            done = Safety.poll(seconds, interval, function()
                after = Safety.read(photo)
                return after and isDone(after)
            end) and true or false
        elseif not ok then
            code, msg = code2, msg2
        end
        if not opened and not done and view then
            msg = msg or "Develop did not open for the retry"
        end
    end
    if not after then
        after = Safety.read(photo)
    end
    return done, callMode, after, ok, code, msg
end

function Safety.newResult(requestedId)
    return {
        requested_id = requestedId,
        photo = Json.null,
        kind = Json.null,
        copy_created = false,
        status = "failed",
        reason = Json.null,
        message = Json.null,
        note = Json.null,
        snapshot = Json.null,
        changes = Json.array({}),
        not_applied = Json.array({}),
        side_effects = Json.array({}),
        unexpected_changes = Json.array({}),
        adjusted = Json.array({}),
        warnings = Json.array({}),
        notes = Json.array({}),
        summary = "",
    }
end

function Safety.setStatus(res, status, reason, message)
    res.status = status
    res.reason = reason or Json.null
    if message then
        res.message = message
    end
end

local function describe(item)
    local target = item.target
    local tid = tostring(Photos.idOf(target))
    if item.kind == "editing_copy" or item.kind == "virtual_copy" then
        local master = Photos.raw(target, "masterPhoto")
        local mid = master and tostring(Photos.idOf(master)) or "?"
        local name = master and Photos.fileName(master) or Photos.fileName(target)
        local ids = "copy id " .. tid .. ", master id " .. mid
        if item.kind == "editing_copy" then
            if item.copyCreated then
                ids = ids .. ", copy created now"
            end
            return name .. " (" .. Constants.SAFE_COPY_NAME .. " copy)", ids
        end
        return name .. " (virtual copy, safe copy mode is off)", ids
    end
    return Photos.fileName(target) .. " (master, safe copy mode is off)", "id " .. tid
end

local function plural(n, word)
    if n == 1 then
        return n .. " " .. word
    end
    return n .. " " .. word .. "s"
end

function Safety.buildSummary(res, item)
    local status = res.status
    local reason = res.reason ~= Json.null and res.reason or nil
    local message = res.message ~= Json.null and res.message or nil
    local label, ids
    if item and item.target then
        label, ids = describe(item)
    else
        local p = item and (item.requested or item.target)
        label = p and Photos.fileName(p) or "photo"
        ids = "id " .. tostring(res.requested_id)
    end
    local tail = " (" .. ids .. ")"
    if (status == "ok" or status == "partial") and item and item.target then
        local s = label .. ": edited, " .. plural(#res.changes, "key") .. " changed, "
            .. #res.not_applied .. " not applied, " .. plural(#res.unexpected_changes, "unexpected change") .. "."
        if type(res.snapshot) == "table" and res.snapshot ~= Json.null then
            s = s .. " Snapshot: " .. tostring(res.snapshot.name)
            if res.snapshot.created then
                s = s .. ", created now."
            else
                s = s .. ", from the first edit today."
            end
        end
        if status == "partial" and reason then
            s = s .. " Partial: " .. reason .. "."
        end
        return s .. tail
    end
    if status == "unchanged" then
        local text = message and tostring(message):gsub("%.$", "") or "every value already matched"
        return label .. ": unchanged, " .. text .. "." .. tail
    end
    local word = status == "skipped" and ": skipped, " or ": failed, "
    local s = label .. word .. tostring(reason or status)
    if message then
        s = s .. ": " .. (tostring(message):gsub("%.$", ""))
    end
    return s .. "." .. tail
end

function Safety.lockedSet(photos)
    local set = {}
    if #photos == 0 then
        return set
    end
    local cat = catalog()
    if type(cat.getPhotosAvailableForEditing) == "function" then
        local ok, available, locked = LrTasks.pcall(function() return cat:getPhotosAvailableForEditing(photos) end)
        if ok and type(locked) == "table" then
            for _, p in ipairs(locked) do
                local id = Photos.idOf(p)
                if id then
                    set[id] = true
                end
            end
            return set
        end
    end
    for _, p in ipairs(photos) do
        if type(p.isAvailableForEditing) == "function" then
            local ok, avail = LrTasks.pcall(function() return p:isAvailableForEditing() end)
            if ok and avail == false then
                set[Photos.idOf(p)] = true
            end
        end
    end
    return set
end

local BUSY_MESSAGE = "Lightroom is running a background AI job on this photo; try again when the Activity Center is idle"
Safety.BUSY_MESSAGE = BUSY_MESSAGE

local function writeMessage(counts, remaining, cancelled, safeCopy, extra)
    local parts = {}
    local edited = counts.ok + counts.partial
    parts[#parts + 1] = plural(edited, "photo") .. " edited."
    if counts.partial > 0 then
        parts[#parts + 1] = counts.partial .. " of them partially."
    end
    if counts.unchanged > 0 then
        parts[#parts + 1] = counts.unchanged .. " unchanged."
    end
    if counts.skipped > 0 then
        parts[#parts + 1] = counts.skipped .. " skipped."
    end
    if counts.failed > 0 then
        parts[#parts + 1] = counts.failed .. " failed."
    end
    if edited > 0 then
        if safeCopy then
            parts[#parts + 1] = "Edits went to editing copies (safe copy mode is on)."
        else
            parts[#parts + 1] = "Edits went to the photos themselves (safe copy mode is off). To undo, restore the snapshot named in the result ('editing-plus before <date>')."
        end
    end
    if #remaining > 0 then
        parts[#parts + 1] = plural(#remaining, "photo") .. " not started in time; call again with remaining_ids."
    end
    if cancelled then
        parts[#parts + 1] = "The batch was cancelled in Lightroom."
    end
    if extra then
        parts[#parts + 1] = extra
    end
    return table.concat(parts, " ")
end

function Safety.runWrite(params, ctx, opts)
    local safeCopy = Settings.safeCopyMode()
    local entries = Photos.resolveList(params, opts.idsKey or "photo_ids", opts.maxPhotos,
        opts.defaultExcludeId or opts.excludeId)
    local view = View.capture()
    local run = { view = view, ctx = ctx, stop = false, opened = {}, warnings = Json.array({}), opts = opts }
    local found = {}
    for _, e in ipairs(entries) do
        if e.photo then
            found[#found + 1] = e.photo
        end
    end
    local targets
    if opts.readOnlyTargets then
        targets = {}
        for i, p in ipairs(found) do
            local t, readFrom = SafeCopy.readTarget(p, true)
            targets[i] = { requested = p, target = t, kind = readFrom, copyCreated = false }
        end
    else
        targets = SafeCopy.targets(found, view, ctx, opts.preCheck)
    end
    local results = Json.array({})
    local remaining = Json.array({})
    local queue = {}
    local seenTargets = {}
    local k = 0
    for _, e in ipairs(entries) do
        local res = Safety.newResult(e.requested_id)
        if not e.photo then
            Safety.setStatus(res, "failed", "not_found", "No photo with id " .. tostring(e.requested_id))
            res.summary = Safety.buildSummary(res, nil)
            results[#results + 1] = res
        else
            k = k + 1
            local t = targets[k]
            local item = { requested_id = e.requested_id, requested = e.photo, target = t.target, kind = t.kind,
                copyCreated = t.copyCreated, res = res }
            if t.remaining then
                remaining[#remaining + 1] = e.requested_id
            else
                results[#results + 1] = res
                res.kind = t.kind or Json.null
                res.copy_created = t.copyCreated and true or false
                if t.note then
                    res.note = t.note
                end
                if not t.target then
                    Safety.setStatus(res, t.status or "failed", t.reason or "safe_copy_failed", t.message)
                    res.summary = Safety.buildSummary(res, item)
                else
                    Photos.remember(t.target)
                    local tid = Photos.idOf(t.target)
                    res.photo = Photos.row(t.target)
                    if Photos.isVideo(t.target) then
                        Safety.setStatus(res, "skipped", "video", "Videos cannot be edited with this tool")
                        res.summary = Safety.buildSummary(res, item)
                    elseif seenTargets[tid] then
                        Safety.setStatus(res, "skipped", "duplicate", "Already handled in this call")
                        res.summary = Safety.buildSummary(res, item)
                    elseif opts.excludeId and tid == opts.excludeId then
                        Safety.setStatus(res, "skipped", "duplicate", "this is the source photo")
                        res.summary = Safety.buildSummary(res, item)
                    else
                        seenTargets[tid] = true
                        queue[#queue + 1] = item
                    end
                end
            end
        end
    end
    if not opts.skipBusyCheck then
        local photosToCheck = {}
        for _, item in ipairs(queue) do
            photosToCheck[#photosToCheck + 1] = item.target
        end
        local locked = Safety.lockedSet(photosToCheck)
        local kept = {}
        for _, item in ipairs(queue) do
            if locked[Photos.idOf(item.target)] then
                Safety.setStatus(item.res, "skipped", "busy", BUSY_MESSAGE)
                item.res.summary = Safety.buildSummary(item.res, item)
            else
                kept[#kept + 1] = item
            end
        end
        queue = kept
    end
    if opts.beforeLoop and #queue > 0 then
        local okHook, hookErr = LrTasks.pcall(opts.beforeLoop, run)
        if not okHook then
            local code, message, details = Errors.parse(hookErr)
            if View.changed(view) then
                View.restore(view)
            end
            Errors.raise(code, message, details)
        end
    end
    local cancelled = false
    local minSeconds = opts.minSeconds or 5
    Feedback.withProgress("Editing Plus: " .. (opts.label or opts.op), #queue, function(progress)
        for i, item in ipairs(queue) do
            local stopNow = run.stop or ctx.shouldStop()
            if not stopNow and ctx.timeLeft() < minSeconds then
                stopNow = true
            end
            if stopNow then
                for j = i, #queue do
                    remaining[#remaining + 1] = queue[j].requested_id
                    queue[j].res.pending = true
                end
                break
            end
            if progress.isCanceled() then
                cancelled = true
                for j = i, #queue do
                    local r = queue[j].res
                    Safety.setStatus(r, "skipped", "cancelled", "Cancelled in Lightroom")
                    r.summary = Safety.buildSummary(r, queue[j])
                    remaining[#remaining + 1] = queue[j].requested_id
                end
                Log.info("cancelled cmd=" .. tostring(opts.op) .. " done=" .. (i - 1) .. " remaining=" .. (#queue - i + 1))
                break
            end
            progress.step(i, #queue)
            local res = item.res
            local ok, err = LrTasks.pcall(opts.perTarget, item, res, run)
            if not ok then
                local code, message = Errors.parse(err)
                if code == "internal" then
                    code = "sdk_error"
                end
                Safety.setStatus(res, "failed", code, message)
            end
            if ok and res.deferred then
                res.deferred = nil
                for j = i, #queue do
                    remaining[#remaining + 1] = queue[j].requested_id
                    queue[j].res.pending = true
                end
                Log.info("deferred cmd=" .. tostring(opts.op) .. " done=" .. (i - 1) .. " remaining=" .. (#queue - i + 1))
                break
            end
            if res.status == "ok" or res.status == "partial" then
                Safety.lastWriteAt[Photos.idOf(item.target)] = now()
                res.photo = Photos.row(item.target)
            end
            res.summary = Safety.buildSummary(res, item)
        end
        return true
    end)
    local kept = Json.array({})
    for _, r in ipairs(results) do
        if not r.pending then
            kept[#kept + 1] = r
        else
            r.pending = nil
        end
    end
    results = kept
    local counts = { ok = 0, partial = 0, unchanged = 0, skipped = 0, failed = 0 }
    local unexpectedCount = 0
    local editedPhotos = {}
    local editedTargets = {}
    for _, r in ipairs(results) do
        counts[r.status] = (counts[r.status] or 0) + 1
        unexpectedCount = unexpectedCount + #r.unexpected_changes
    end
    for _, item in ipairs(queue) do
        if item.res.status == "ok" or item.res.status == "partial" then
            editedTargets[#editedTargets + 1] = item.target
            editedPhotos[#editedPhotos + 1] = item.target
        end
    end
    local revealed = Json.null
    local viewRestored = false
    local warnings = run.warnings
    if not opts.noViewChange then
        local didReveal = false
        if not opts.noReveal and Settings.revealEditedPhoto() and #editedTargets == 1
            and View.currentModule() == "develop" then
            if View.selectOnly(editedTargets[1], { allowSourceSwitch = false, quick = 3, view = view }) then
                revealed = Photos.idOf(editedTargets[1])
                didReveal = true
            end
        end
        if not didReveal and View.changed(view) then
            for _, w in ipairs(View.restore(view)) do
                warnings[#warnings + 1] = w
            end
            viewRestored = true
        end
    end
    if not opts.noBezel then
        Feedback.bezel(opts.label or opts.op, editedPhotos)
    end
    local result = {
        operation = opts.op,
        safe_copy_mode = safeCopy,
        write_mode = opts.writeMode or "catalog",
        results = results,
        counts = counts,
        unexpected_change_count = unexpectedCount,
        remaining_ids = remaining,
        cancelled = cancelled,
        revealed_photo_id = revealed,
        view_restored = viewRestored,
        warnings = warnings,
        message = writeMessage(counts, remaining, cancelled, safeCopy, opts.messageExtra),
    }
    ctx.logInfo = (ctx.logInfo and (ctx.logInfo .. " ") or "") .. "photos=" .. #entries .. " counts="
        .. counts.ok .. "/" .. counts.partial .. "/" .. counts.unchanged .. "/" .. counts.skipped .. "/" .. counts.failed
    return result, run
end

return Safety
