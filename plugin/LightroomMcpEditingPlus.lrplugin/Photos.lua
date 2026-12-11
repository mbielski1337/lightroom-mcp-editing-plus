local LrApplication = import "LrApplication"
local LrPathUtils = import "LrPathUtils"
local LrTasks = import "LrTasks"

local Constants = require "Constants"
local Errors = require "Errors"
local Json = require "Json"

local Photos = {}

local CACHE_CAP = 5000

local cache = {}
local cacheCount = 0
local commandMap = nil

local RAW_KEYS = { "path", "isVirtualCopy", "masterPhoto", "fileFormat", "virtualCopies", "isVideo" }
local FMT_KEYS = { "fileName", "copyName" }

local function catalog()
    return LrApplication.activeCatalog()
end

function Photos.beginCommand()
    commandMap = nil
end

function Photos.remember(photo)
    if not photo then
        return photo
    end
    local ok, id = pcall(function() return photo.localIdentifier end)
    if not ok or type(id) ~= "number" then
        return photo
    end
    if not cache[id] then
        if cacheCount >= CACHE_CAP then
            cache = {}
            cacheCount = 0
        end
        cacheCount = cacheCount + 1
    end
    cache[id] = photo
    return photo
end

function Photos.anyCached()
    for _, p in pairs(cache) do
        return p
    end
    return nil
end

function Photos.idOf(photo)
    if not photo then
        return nil
    end
    local ok, id = pcall(function() return photo.localIdentifier end)
    if ok then
        return id
    end
    return nil
end

function Photos.valid(photo)
    if not photo then
        return false
    end
    local ok, uuid = LrTasks.pcall(function() return photo:getRawMetadata("uuid") end)
    return ok and type(uuid) == "string"
end

function Photos.byId(id)
    if type(id) ~= "number" then
        return nil
    end
    local cached = cache[id]
    if cached and Photos.valid(cached) then
        return cached
    end
    local cat = catalog()
    if type(cat.getPhotoByLocalId) == "function" then
        local ok, p = LrTasks.pcall(function() return cat:getPhotoByLocalId(id) end)
        if ok and p and Photos.idOf(p) == id and Photos.valid(p) then
            return Photos.remember(p)
        end
    end
    if not commandMap then
        commandMap = {}
        local ok, all = LrTasks.pcall(function() return cat:getAllPhotos() end)
        if ok and type(all) == "table" then
            for _, p in ipairs(all) do
                local pid = Photos.idOf(p)
                if pid then
                    commandMap[pid] = p
                end
            end
        end
    end
    local p = commandMap[id]
    if p then
        return Photos.remember(p)
    end
    return nil
end

function Photos.raw(photo, key)
    local ok, v = LrTasks.pcall(function() return photo:getRawMetadata(key) end)
    if ok then
        return v
    end
    return nil
end

function Photos.fmt(photo, key)
    local ok, v = LrTasks.pcall(function() return photo:getFormattedMetadata(key) end)
    if ok then
        return v
    end
    return nil
end

function Photos.isVideo(photo)
    if Photos.raw(photo, "isVideo") == true then
        return true
    end
    return Photos.raw(photo, "fileFormat") == "VIDEO"
end

function Photos.fileFormat(photo)
    return Photos.raw(photo, "fileFormat")
end

function Photos.wbScale(photo)
    local ff = Photos.fileFormat(photo)
    if ff == "RAW" or ff == "DNG" then
        return "kelvin"
    end
    return "relative"
end

function Photos.fileName(photo)
    local name = Photos.fmt(photo, "fileName")
    if type(name) == "string" then
        return name
    end
    return "?"
end

local function batchRaw(photos, keys)
    local cat = catalog()
    local result = {}
    local ok, res = LrTasks.pcall(function() return cat:batchGetRawMetadata(photos, keys) end)
    if ok and type(res) == "table" then
        for _, p in ipairs(photos) do
            result[p] = res[p] or {}
        end
        return result
    end
    for _, p in ipairs(photos) do
        local row = {}
        for _, key in ipairs(keys) do
            row[key] = Photos.raw(p, key)
        end
        result[p] = row
    end
    return result
end

local function batchFmt(photos, keys)
    local cat = catalog()
    local result = {}
    if #photos == 0 then
        return result
    end
    local ok, res = LrTasks.pcall(function() return cat:batchGetFormattedMetadata(photos, keys) end)
    if ok and type(res) == "table" then
        for _, p in ipairs(photos) do
            result[p] = res[p] or {}
        end
        return result
    end
    for _, p in ipairs(photos) do
        local row = {}
        for _, key in ipairs(keys) do
            row[key] = Photos.fmt(p, key)
        end
        result[p] = row
    end
    return result
end

Photos.batchRaw = batchRaw
Photos.batchFmt = batchFmt

local function pickEditingCopy(copies, names)
    local best, bestId, count = nil, nil, 0
    for _, c in ipairs(copies) do
        local row = names[c] or {}
        if row.copyName == Constants.SAFE_COPY_NAME then
            count = count + 1
            local cid = Photos.idOf(c)
            if cid and (not bestId or cid < bestId) then
                best, bestId = c, cid
            end
        end
    end
    return best, count
end

function Photos.editingCopyOfMaster(master)
    local copies = Photos.raw(master, "virtualCopies")
    if type(copies) ~= "table" or #copies == 0 then
        return nil, 0
    end
    local names = batchFmt(copies, { "copyName" })
    local copy, count = pickEditingCopy(copies, names)
    if copy then
        Photos.remember(copy)
    end
    return copy, count
end

function Photos.rows(photos)
    local rows = {}
    if #photos == 0 then
        return rows
    end
    local raw = batchRaw(photos, RAW_KEYS)
    local fmt = batchFmt(photos, FMT_KEYS)
    local masterCopies = {}
    local masterOrder = {}
    for _, p in ipairs(photos) do
        local r = raw[p] or {}
        local master = p
        if r.isVirtualCopy == true and r.masterPhoto then
            master = r.masterPhoto
        end
        local mid = Photos.idOf(master)
        if mid and masterCopies[mid] == nil then
            local copies
            if master == p then
                copies = r.virtualCopies
            else
                copies = Photos.raw(master, "virtualCopies")
            end
            if type(copies) ~= "table" then
                copies = {}
            end
            masterCopies[mid] = copies
            masterOrder[#masterOrder + 1] = mid
        end
    end
    local allCopies = {}
    for _, mid in ipairs(masterOrder) do
        for _, c in ipairs(masterCopies[mid]) do
            allCopies[#allCopies + 1] = c
        end
    end
    local copyNames = batchFmt(allCopies, { "copyName" })
    local editingByMaster = {}
    for _, mid in ipairs(masterOrder) do
        local copy = pickEditingCopy(masterCopies[mid], copyNames)
        editingByMaster[mid] = copy and Photos.idOf(copy) or false
    end
    for i, p in ipairs(photos) do
        Photos.remember(p)
        local r = raw[p] or {}
        local f = fmt[p] or {}
        local isCopy = r.isVirtualCopy == true
        local masterId = Json.null
        local mid = Photos.idOf(p)
        if isCopy and r.masterPhoto then
            masterId = Photos.idOf(r.masterPhoto) or Json.null
            mid = Photos.idOf(r.masterPhoto)
        end
        local copyName = f.copyName
        if type(copyName) ~= "string" or copyName == "" then
            copyName = Json.null
        end
        local folder = Json.null
        if type(r.path) == "string" and r.path ~= "" then
            folder = LrPathUtils.parent(r.path) or Json.null
        end
        local editing = mid and editingByMaster[mid] or false
        if isCopy and copyName == Constants.SAFE_COPY_NAME then
            editing = Photos.idOf(p)
        end
        rows[i] = {
            id = Photos.idOf(p),
            file_name = type(f.fileName) == "string" and f.fileName or Json.null,
            folder = folder,
            file_format = r.fileFormat or Json.null,
            is_virtual_copy = isCopy,
            copy_name = copyName,
            master_id = masterId,
            editing_copy_id = editing or Json.null,
        }
    end
    return rows
end

function Photos.row(photo)
    if not photo then
        return Json.null
    end
    local rows = Photos.rows({ photo })
    return rows[1] or Json.null
end

local function parseIdList(value, key, max)
    if type(value) ~= "table" or value == Json.null then
        Errors.raise("invalid_params", key .. " must be an array of photo ids")
    end
    local n = #value
    if n == 0 then
        Errors.raise("invalid_params", key .. " must not be empty")
    end
    local seen = {}
    local ids = {}
    for i = 1, n do
        local v = value[i]
        if type(v) ~= "number" or v ~= math.floor(v) or v < 1 then
            Errors.raise("invalid_params", key .. " must contain integers of at least 1")
        end
        if not seen[v] then
            seen[v] = true
            ids[#ids + 1] = v
        end
    end
    if #ids > max then
        Errors.raise("too_many_photos", "Too many photos: " .. #ids .. " (maximum " .. max .. ")",
            { max = max, count = #ids })
    end
    return ids
end

function Photos.defaultTargets(max, excludeId)
    local cat = catalog()
    local okA, active = LrTasks.pcall(function() return cat:getTargetPhoto() end)
    if not okA or not active then
        Errors.raise("no_selection", "Nothing is selected in Lightroom.")
    end
    local okT, targets = LrTasks.pcall(function() return cat:getTargetPhotos() end)
    if not okT or type(targets) ~= "table" then
        targets = { active }
    end
    local list = {}
    local activeId = Photos.idOf(active)
    if activeId ~= excludeId then
        list[1] = active
    end
    for _, p in ipairs(targets) do
        local pid = Photos.idOf(p)
        if pid ~= activeId and pid ~= excludeId then
            list[#list + 1] = p
        end
    end
    if #list == 0 then
        Errors.raise("no_selection", "Nothing is selected in Lightroom.")
    end
    if max and #list > max then
        Errors.raise("too_many_photos", "Too many selected photos: " .. #list .. " (maximum " .. max .. ")",
            { max = max, count = #list })
    end
    for _, p in ipairs(list) do
        Photos.remember(p)
    end
    return list
end

function Photos.resolveList(params, key, max, excludeId)
    local value = Json.opt(params, key)
    local entries = {}
    if value == nil then
        for _, p in ipairs(Photos.defaultTargets(max, excludeId)) do
            entries[#entries + 1] = { requested_id = Photos.idOf(p), photo = p }
        end
        return entries
    end
    local ids = parseIdList(value, key, max)
    for _, id in ipairs(ids) do
        entries[#entries + 1] = { requested_id = id, photo = Photos.byId(id) }
    end
    return entries
end

function Photos.resolveOne(params, key)
    local value = Json.opt(params, key)
    if value == nil then
        local cat = catalog()
        local ok, active = LrTasks.pcall(function() return cat:getTargetPhoto() end)
        if not ok or not active then
            Errors.raise("no_selection", "Nothing is selected in Lightroom.")
        end
        return Photos.remember(active), Photos.idOf(active)
    end
    if type(value) ~= "number" or value ~= math.floor(value) or value < 1 then
        Errors.raise("invalid_params", key .. " must be an integer of at least 1")
    end
    local photo = Photos.byId(value)
    if not photo then
        Errors.raise("not_found", "No photo with id " .. string.format("%.0f", value), { requested_id = value })
    end
    return photo, value
end

return Photos
