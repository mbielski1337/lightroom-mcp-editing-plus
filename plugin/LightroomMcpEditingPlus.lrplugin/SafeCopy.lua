local LrApplication = import "LrApplication"
local LrTasks = import "LrTasks"

local Constants = require "Constants"
local Log = require "Log"
local Photos = require "Photos"
local Settings = require "Settings"
local View = require "View"

local SafeCopy = {}

local function catalog()
    return LrApplication.activeCatalog()
end

function SafeCopy.find(photo)
    local isCopy = Photos.raw(photo, "isVirtualCopy") == true
    local masterPhoto = isCopy and Photos.raw(photo, "masterPhoto") or nil
    if isCopy and Photos.fmt(photo, "copyName") == Constants.SAFE_COPY_NAME then
        return photo, masterPhoto, nil
    end
    local master = photo
    if isCopy then
        master = masterPhoto
    end
    if not master then
        return nil, nil, nil
    end
    local copy, count = Photos.editingCopyOfMaster(master)
    local note = nil
    if copy and count > 1 then
        note = "several editing-plus copies exist; using the oldest"
    end
    return copy, master, note
end

function SafeCopy.readTarget(photo, useEditingCopy)
    if Settings.safeCopyMode() and useEditingCopy ~= false then
        local copy = SafeCopy.find(photo)
        if copy then
            return copy, "editing_copy"
        end
    end
    return photo, "photo"
end

local function nameOf(copy)
    local ok, name = LrTasks.pcall(function() return copy:getFormattedMetadata("copyName") end)
    if ok then
        return name
    end
    return nil
end

local function createFor(master, view, ctx)
    local Safety = require "Safety"
    if not View.selectOnly(master, { allowSourceSwitch = true, view = view }) then
        return nil, "selection_failed", "Could not select the master photo to create its editing copy"
    end
    local cat = catalog()
    if view then
        view.selectionChanged = true
    end
    local ok, created = LrTasks.pcall(function() return cat:createVirtualCopies(Constants.SAFE_COPY_NAME) end)
    if not ok then
        return nil, "safe_copy_failed", "Lightroom could not create the editing copy: " .. tostring(created)
    end
    created = created or {}
    local ids = {}
    for _, c in ipairs(created) do
        Photos.remember(c)
        ids[#ids + 1] = tostring(Photos.idOf(c))
    end
    local idText = "created copies: " .. (#ids > 0 and table.concat(ids, ", ") or "none")
    if #created ~= 1 then
        Log.warn("safe copy count=" .. #created .. " master=" .. tostring(Photos.idOf(master)) .. " " .. idText)
        return nil, "safe_copy_failed", "Lightroom did not create exactly one editing copy (" .. idText
            .. "). The selection probably changed during the call. Nothing was removed: check these copies in the catalog and remove the extra ones by hand if you do not want them."
    end
    local copy = created[1]
    local isCopy = Photos.raw(copy, "isVirtualCopy") == true
    local masterOfCopy = Photos.raw(copy, "masterPhoto")
    if not isCopy or not masterOfCopy or Photos.idOf(masterOfCopy) ~= Photos.idOf(master) then
        return nil, "safe_copy_failed", "The new copy does not belong to the master photo (" .. idText .. ")"
    end
    if nameOf(copy) ~= Constants.SAFE_COPY_NAME then
        local gateOk = Safety.gate("Editing Plus: copy name", function()
            copy:setRawMetadata("copyName", Constants.SAFE_COPY_NAME)
        end)
        if not gateOk or nameOf(copy) ~= Constants.SAFE_COPY_NAME then
            return nil, "safe_copy_failed", "The new copy did not get the name editing-plus (" .. idText .. ")"
        end
    end
    Log.info("safe copy created master=" .. tostring(Photos.idOf(master)) .. " copy=" .. tostring(Photos.idOf(copy)))
    return copy, nil, nil
end

local function refuseBeforeCreate(preCheck, master)
    if not preCheck then
        return nil
    end
    local okPre, status, reason, message = LrTasks.pcall(preCheck, master)
    if not okPre then
        return "failed", "sdk_error", "The check before creating the editing copy failed: " .. tostring(status)
    end
    if status then
        return status, reason, message
    end
    return nil
end

function SafeCopy.targets(photos, view, ctx, preCheck)
    local out = {}
    if not Settings.safeCopyMode() then
        for i, p in ipairs(photos) do
            local isCopy = Photos.raw(p, "isVirtualCopy") == true
            out[i] = { requested = p, target = p, kind = isCopy and "virtual_copy" or "master", copyCreated = false }
        end
        return out
    end
    local pendingByMaster = {}
    local masterOrder = {}
    for i, p in ipairs(photos) do
        local copy, master, note = SafeCopy.find(p)
        local entry = { requested = p, target = nil, kind = nil, copyCreated = false, note = note }
        out[i] = entry
        if copy then
            entry.target = copy
            entry.kind = "editing_copy"
        elseif master then
            local mid = Photos.idOf(master)
            if not pendingByMaster[mid] then
                pendingByMaster[mid] = { master = master, entries = {} }
                masterOrder[#masterOrder + 1] = mid
            end
            local list = pendingByMaster[mid].entries
            list[#list + 1] = entry
        else
            entry.reason = "safe_copy_failed"
            entry.message = "The master photo of this virtual copy could not be read"
        end
    end
    for _, mid in ipairs(masterOrder) do
        local group = pendingByMaster[mid]
        local preStatus, preReason, preMessage
        if not (ctx and ctx.timeLeft and ctx.timeLeft() < 5) then
            preStatus, preReason, preMessage = refuseBeforeCreate(preCheck, group.master)
        end
        if ctx and ctx.timeLeft and ctx.timeLeft() < 5 then
            for _, entry in ipairs(group.entries) do
                entry.remaining = true
            end
        elseif preStatus then
            for _, entry in ipairs(group.entries) do
                entry.status = preStatus
                entry.reason = preReason
                entry.message = preMessage
            end
        else
            local okCreate, copy, reason, message = LrTasks.pcall(createFor, group.master, view, ctx)
            if not okCreate then
                reason = "safe_copy_failed"
                message = "Lightroom raised an error while creating the editing copy: " .. tostring(copy)
                copy = nil
            end
            for idx, entry in ipairs(group.entries) do
                if copy then
                    entry.target = copy
                    entry.kind = "editing_copy"
                    entry.copyCreated = idx == 1
                else
                    entry.reason = reason
                    entry.message = message
                end
            end
        end
    end
    return out
end

return SafeCopy
