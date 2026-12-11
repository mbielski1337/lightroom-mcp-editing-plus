local LrApplication = import "LrApplication"
local LrDate = import "LrDate"
local LrPathUtils = import "LrPathUtils"
local LrStringUtils = import "LrStringUtils"
local LrTasks = import "LrTasks"

local Capabilities = require "Capabilities"
local Constants = require "Constants"
local Errors = require "Errors"
local Json = require "Json"
local Log = require "Log"
local Photos = require "Photos"
local SafeCopy = require "SafeCopy"
local Safety = require "Safety"
local Settings = require "Settings"
local View = require "View"
local Whitelist = require "Whitelist"

local CmdRead = {}

local function catalog()
    return LrApplication.activeCatalog()
end

local function nn(v)
    if v == nil then
        return Json.null
    end
    return v
end

local function lower(s)
    local ok, l = pcall(LrStringUtils.lower, s)
    if ok and type(l) == "string" then
        return l
    end
    return string.lower(s)
end

CmdRead.lower = lower

function CmdRead.ping(params, ctx)
    local Server = require "Server"
    return { pong = true, protocol = Constants.PROTOCOL, plugin_version = Constants.VERSION.display,
        instance = nn(Server.info().instance) }
end

function CmdRead.status(params, ctx)
    local Server = require "Server"
    local info = Server.info()
    local vt = Capabilities.versionTable()
    local okV, versionString = pcall(LrApplication.versionString)
    local cat = catalog()
    local okP, catPath = LrTasks.pcall(function() return cat:getPath() end)
    local caps = Capabilities.detect()
    local active = nil
    local okA, a = LrTasks.pcall(function() return cat:getTargetPhoto() end)
    if okA then
        active = a
    end
    local count = 0
    if active then
        local okT, list = LrTasks.pcall(function() return cat:getTargetPhotos() end)
        count = okT and type(list) == "table" and #list or 1
    end
    local limits = {}
    for _, k in ipairs({ "get_develop_settings", "get_ai_status", "set_develop_settings", "apply_preset",
        "apply_preset_ai_update", "copy_settings", "auto_tone", "auto_white_balance", "apply_denoise", "set_enhance",
        "set_reflection_removal", "set_lens_blur", "update_process_version", "set_crop_aspect", "rotate",
        "create_snapshot", "build_smart_previews", "get_photo_stats", "get_preview_series", "set_point_color",
        "create_mask", "add_gradient_mask" }) do
        limits[k] = Constants.LIMITS[k]
    end
    return {
        plugin = {
            name = Constants.PLUGIN_NAME,
            version = Constants.VERSION.display,
            protocol = Constants.PROTOCOL,
            instance = nn(info.instance),
            uptime_s = info.uptime_s,
            request_port = info.request_port,
            response_port = info.response_port,
            log_file = Log.path(),
        },
        lightroom = {
            version = okV and versionString or Json.null,
            major = nn(vt.major),
            minor = nn(vt.minor),
            revision = nn(vt.revision),
            build_version = nn(vt.build_version),
            catalog_name = (okP and type(catPath) == "string") and LrPathUtils.leafName(catPath) or Json.null,
            module = nn(View.currentModule()),
        },
        settings = {
            safe_copy_mode = Settings.safeCopyMode(),
            safe_copy_name = Constants.SAFE_COPY_NAME,
            develop_write_mode = Settings.developWriteMode(),
            reveal_edited_photo = Settings.revealEditedPhoto(),
            preview_method = Settings.previewMethod(),
            log_level = Settings.logLevel(),
            mask_geometry_writes = Settings.maskGeometryWrites(),
            show_bezel = Settings.showBezel(),
            snapshot_policy = "daily",
        },
        capabilities = caps,
        selection = { count = count, active_id = active and Photos.idOf(active) or Json.null },
        limits = limits,
        deletion_supported = false,
    }
end

function CmdRead.getSelection(params, ctx)
    local limit = Errors.int(params, "limit", 1, 500, 200)
    local cat = catalog()
    local okA, active = LrTasks.pcall(function() return cat:getTargetPhoto() end)
    if not okA or not active then
        return { count = 0, active_id = Json.null, photos = Json.array({}), truncated = false }
    end
    local okT, list = LrTasks.pcall(function() return cat:getTargetPhotos() end)
    if not okT or type(list) ~= "table" then
        list = { active }
    end
    local ordered = { active }
    local activeId = Photos.idOf(active)
    for _, p in ipairs(list) do
        if Photos.idOf(p) ~= activeId then
            ordered[#ordered + 1] = p
        end
    end
    local page = {}
    for i = 1, math.min(limit, #ordered) do
        page[i] = ordered[i]
    end
    ctx.logInfo = "photos=" .. #ordered
    return {
        count = #ordered,
        active_id = activeId,
        photos = Json.array(Photos.rows(page)),
        truncated = #ordered > limit,
    }
end

local function walkCollections(fn)
    local cat = catalog()
    local function visit(container, prefix, isCatalog)
        local okC, children = LrTasks.pcall(function() return container:getChildCollections() end)
        if okC and type(children) == "table" then
            for _, c in ipairs(children) do
                local okN, name = LrTasks.pcall(function() return c:getName() end)
                if okN and type(name) == "string" then
                    fn(c, name, prefix and (prefix .. " / " .. name) or name)
                end
            end
        end
        local okS, sets = LrTasks.pcall(function() return container:getChildCollectionSets() end)
        if okS and type(sets) == "table" then
            for _, s in ipairs(sets) do
                local okN, name = LrTasks.pcall(function() return s:getName() end)
                if okN and type(name) == "string" then
                    visit(s, prefix and (prefix .. " / " .. name) or name, false)
                end
            end
        end
    end
    visit(cat, nil, true)
end

local function findCollection(query)
    local byPath, byName = {}, {}
    walkCollections(function(c, name, path)
        if path == query then
            byPath[#byPath + 1] = { c = c, path = path }
        end
        if name == query then
            byName[#byName + 1] = { c = c, path = path }
        end
    end)
    local list = #byPath > 0 and byPath or byName
    if #list == 0 then
        Errors.raise("not_found", "No collection with this name or path", { what = "collection" })
    end
    if #list > 1 then
        local cands = Json.array({})
        for _, m in ipairs(list) do
            cands[#cands + 1] = m.path
        end
        Errors.raise("ambiguous", "Several collections match; use the full path", { candidates = cands })
    end
    return list[1].c, list[1].path
end

local function idSet(photos)
    local set = {}
    for _, p in ipairs(photos) do
        local id = Photos.idOf(p)
        if id then
            set[id] = true
        end
    end
    return set
end

local function intersect(base, other)
    if base == nil then
        return other
    end
    local set = idSet(other)
    local out = {}
    for _, p in ipairs(base) do
        if set[Photos.idOf(p)] then
            out[#out + 1] = p
        end
    end
    return out
end

local DATE_PATTERN = "^%d%d%d%d%-%d%d%-%d%d$"

function CmdRead.findPhotos(params, ctx)
    local filename = Errors.str(params, "filename", 1, 200)
    local collection = Errors.str(params, "collection", 1, 500)
    local folder = Errors.str(params, "folder", 1, 1024)
    local includeSub = Errors.bool(params, "include_subfolders", false)
    local isoMin = Errors.int(params, "iso_min", 1, 10000000)
    local isoMax = Errors.int(params, "iso_max", 1, 10000000)
    local camera = Errors.str(params, "camera", 1, 200)
    local lens = Errors.str(params, "lens", 1, 200)
    local from = Errors.str(params, "captured_from", 10, 10)
    local to = Errors.str(params, "captured_to", 10, 10)
    local hasAdj = Errors.bool(params, "has_adjustments", nil)
    local fileFormat = Errors.enum(params, "file_format",
        { "RAW", "DNG", "JPG", "TIFF", "PNG", "PSD", "PSB", "AVIF", "JXL" }, nil)
    local treatment = Errors.enum(params, "treatment", { "color", "grayscale" }, nil)
    local cropped = Errors.bool(params, "cropped", nil)
    local aspect = Errors.enum(params, "aspect_ratio", { "portrait", "landscape", "square" }, nil)
    local limit = Errors.int(params, "limit", 1, 500, 50)
    local offset = Errors.int(params, "offset", 0, nil, 0)
    if from and not string.find(from, DATE_PATTERN) then
        Errors.raise("invalid_params", "captured_from must be YYYY-MM-DD")
    end
    if to and not string.find(to, DATE_PATTERN) then
        Errors.raise("invalid_params", "captured_to must be YYYY-MM-DD")
    end
    if isoMin and isoMax and isoMin > isoMax then
        Errors.raise("invalid_params", "iso_min must not be above iso_max")
    end
    if from and to and from > to then
        Errors.raise("invalid_params", "captured_from must not be after captured_to")
    end
    local criteria = {}
    local used = {}
    local echo = {}
    if isoMin and isoMax then
        criteria[#criteria + 1] = { criteria = "isoSpeedRating", operation = "in", value = isoMin, value2 = isoMax }
    elseif isoMin then
        criteria[#criteria + 1] = { criteria = "isoSpeedRating", operation = ">=", value = isoMin }
    elseif isoMax then
        criteria[#criteria + 1] = { criteria = "isoSpeedRating", operation = "<=", value = isoMax }
    end
    if isoMin or isoMax then
        used[#used + 1] = "iso"
        echo.iso_min = nn(isoMin)
        echo.iso_max = nn(isoMax)
    end
    if camera then
        criteria[#criteria + 1] = { criteria = "camera", operation = "==", value = camera }
        used[#used + 1] = "camera"
        echo.camera = camera
    end
    if lens then
        criteria[#criteria + 1] = { criteria = "lens", operation = "==", value = lens }
        used[#used + 1] = "lens"
        echo.lens = lens
    end
    if from or to then
        criteria[#criteria + 1] = { criteria = "captureTime", operation = "in", value = from or "1900-01-01",
            value2 = to or "2999-12-31" }
        used[#used + 1] = "captured"
        echo.captured_from = nn(from)
        echo.captured_to = nn(to)
    end
    if hasAdj ~= nil then
        criteria[#criteria + 1] = { criteria = "hasAdjustments", operation = hasAdj and "isTrue" or "isFalse" }
        used[#used + 1] = "has_adjustments"
        echo.has_adjustments = hasAdj
    end
    if fileFormat then
        criteria[#criteria + 1] = { criteria = "fileFormat", operation = "==", value = fileFormat }
        used[#used + 1] = "file_format"
        echo.file_format = fileFormat
    end
    if treatment then
        criteria[#criteria + 1] = { criteria = "treatment", operation = "==", value = treatment }
        used[#used + 1] = "treatment"
        echo.treatment = treatment
    end
    if cropped ~= nil then
        criteria[#criteria + 1] = { criteria = "cropped", operation = cropped and "isTrue" or "isFalse" }
        used[#used + 1] = "cropped"
        echo.cropped = cropped
    end
    if aspect then
        criteria[#criteria + 1] = { criteria = "aspectRatio", operation = "==", value = aspect }
        used[#used + 1] = "aspect_ratio"
        echo.aspect_ratio = aspect
    end
    local filterCount = #criteria
    if filename then
        criteria[#criteria + 1] = { criteria = "filename", operation = "any", value = filename }
        used[#used + 1] = "filename"
    end
    if not filename and not collection and not folder and filterCount == 0 then
        Errors.raise("invalid_params", "Give at least one search criterion; accepted: filename, collection, folder "
            .. "(with include_subfolders), and the filters iso_min, iso_max, camera, lens, captured_from, captured_to, "
            .. "has_adjustments, file_format, treatment, cropped, aspect_ratio; paging with limit and offset")
    end
    if collection then
        used[#used + 1] = "collection"
    end
    if folder then
        used[#used + 1] = "folder"
    end
    ctx.logInfo = "filters=" .. table.concat(used, ",")
    local cat = catalog()
    local result = nil
    if #criteria > 0 then
        local searchDesc
        if #criteria == 1 then
            searchDesc = criteria[1]
        else
            searchDesc = {}
            for i, c in ipairs(criteria) do
                searchDesc[i] = c
            end
            searchDesc.combine = "intersect"
        end
        local ok, found = LrTasks.pcall(function()
            return cat:findPhotos { searchDesc = searchDesc, sort = "fileName", ascending = true }
        end)
        if not ok then
            Errors.raise("internal", "Lightroom could not run the search: " .. Safety.errText(found))
        end
        result = found or {}
        if filename then
            local needle = lower(filename)
            local names = Photos.batchFmt(result, { "fileName" })
            local kept = {}
            for _, p in ipairs(result) do
                local n = (names[p] or {}).fileName
                if type(n) == "string" and string.find(lower(n), needle, 1, true) then
                    kept[#kept + 1] = p
                end
            end
            result = kept
        end
    end
    local matchedCollection = Json.null
    if collection then
        local c, path = findCollection(collection)
        local ok, photos = LrTasks.pcall(function() return c:getPhotos() end)
        result = intersect(result, (ok and photos) or {})
        matchedCollection = path
    end
    local matchedFolder = Json.null
    if folder then
        local okF, f = LrTasks.pcall(function() return cat:getFolderByPath(folder) end)
        if not okF or not f then
            Errors.raise("not_found", "No folder at this path in the catalog", { what = "folder" })
        end
        local ok, photos = LrTasks.pcall(function() return f:getPhotos(includeSub) end)
        result = intersect(result, (ok and photos) or {})
        local okPath, fpath = LrTasks.pcall(function() return f:getPath() end)
        matchedFolder = (okPath and type(fpath) == "string") and fpath or folder
    end
    result = result or {}
    local names = Photos.batchFmt(result, { "fileName" })
    local keyed = {}
    for i, p in ipairs(result) do
        local n = (names[p] or {}).fileName
        keyed[i] = { p = p, name = type(n) == "string" and lower(n) or "", id = Photos.idOf(p) or 0 }
    end
    table.sort(keyed, function(a, b)
        if a.name ~= b.name then
            return a.name < b.name
        end
        return a.id < b.id
    end)
    local page = {}
    for i = offset + 1, math.min(offset + limit, #keyed) do
        page[#page + 1] = keyed[i].p
    end
    return {
        total = #keyed,
        offset = offset,
        photos = Json.array(Photos.rows(page)),
        has_more = offset + limit < #keyed,
        matched_collection = matchedCollection,
        matched_folder = matchedFolder,
        filters = filterCount > 0 and echo or Json.null,
    }
end

function CmdRead.listCollections(params, ctx)
    local query = Errors.str(params, "query", 1, 200)
    local limit = Errors.int(params, "limit", 1, 2000, 500)
    local needle = query and lower(query) or nil
    local all = {}
    walkCollections(function(c, name, path)
        if not needle or string.find(lower(path), needle, 1, true) then
            all[#all + 1] = { c = c, name = name, path = path }
        end
    end)
    local out = Json.array({})
    for i = 1, math.min(limit, #all) do
        local m = all[i]
        local okS, smart = LrTasks.pcall(function() return m.c:isSmartCollection() end)
        local okI, id = pcall(function() return m.c.localIdentifier end)
        out[#out + 1] = { id = okI and nn(id) or Json.null, name = m.name, path = m.path,
            smart = okS and smart == true or false }
    end
    return { total = #all, collections = out, truncated = #all > limit }
end

local ENHANCE_AMBIGUOUS = "An Enhance result is on (Denoise, Raw Details or Super Resolution) and the saved settings do "
    .. "not say which, so has_denoise is null. Open the photo in Develop and read again, or check the Enhance panel."

local function denoiseField(v, depth)
    if type(v) ~= "table" or depth > 6 then
        return nil
    end
    for k, x in pairs(v) do
        local lk = type(k) == "string" and string.lower(k) or ""
        if string.find(lk, "denoise", 1, true) and not string.find(lk, "version", 1, true)
            and not string.find(lk, "model", 1, true) then
            if type(x) == "boolean" then
                return x
            end
            if type(x) == "number" then
                return x > 0
            end
        end
        local inner = denoiseField(x, depth + 1)
        if inner ~= nil then
            return inner
        end
    end
    return nil
end

local function activePanelDenoise(photo)
    if not photo or View.currentModule() ~= "develop" or not View.isActive(photo) then
        return nil
    end
    local LrDevelopController = import "LrDevelopController"
    local ok, s = LrTasks.pcall(LrDevelopController.getEnhancePanelState)
    if ok and type(s) == "table" and type(s.denoiseState) == "boolean" then
        return s.denoiseState
    end
    return nil
end

local function hasDenoise(dev, photo)
    local fl = dev and dev.FilterList
    if type(fl) ~= "table" then
        return Json.null, nil
    end
    local filters = fl.Filters
    if type(filters) == "table" then
        for _, f in pairs(filters) do
            if type(f) == "table" and f.Name == "Enhance" then
                local known = denoiseField(f, 0)
                if known == nil then
                    known = activePanelDenoise(photo)
                end
                if known == nil then
                    return Json.null, ENHANCE_AMBIGUOUS
                end
                return known, nil
            end
        end
    end
    return false, nil
end

CmdRead.hasDenoise = hasDenoise

local function lensBlurInfo(dev)
    local lb = dev and dev.LensBlur
    if type(lb) ~= "table" then
        return Json.null
    end
    return { active = nn(lb.Active), amount = nn(lb.BlurAmount), cat_eye = nn(lb.CatEyeAmount),
        highlights_boost = nn(lb.HighlightsBoost), bokeh_shape = nn(lb.BokehShape) }
end

local function geometryInfo(dev)
    local crop = Json.null
    if dev.CropTop ~= nil or dev.CropLeft ~= nil or dev.CropBottom ~= nil or dev.CropRight ~= nil then
        crop = { top = nn(dev.CropTop), left = nn(dev.CropLeft), bottom = nn(dev.CropBottom), right = nn(dev.CropRight) }
    end
    return {
        orientation = type(dev.orientation) == "string" and dev.orientation or Json.null,
        crop_angle = tonumber(dev.CropAngle) or 0,
        has_crop = nn(dev.HasCrop),
        crop = crop,
    }
end

local function dims(v)
    if type(v) ~= "table" then
        return Json.null
    end
    local w = tonumber(v.width) or tonumber(v[1])
    local h = tonumber(v.height) or tonumber(v[2])
    if not w or not h then
        return Json.null
    end
    return { width = w, height = h }
end

local function captureInfo(photo)
    local function num(key)
        local v = Photos.raw(photo, key)
        return tonumber(v) or Json.null
    end
    local flash = Photos.raw(photo, "flash")
    local captured = Photos.raw(photo, "dateTimeOriginalISO8601")
    local cameraModel = Photos.fmt(photo, "cameraModel")
    local lensName = Photos.fmt(photo, "lens")
    return {
        camera = type(cameraModel) == "string" and cameraModel or Json.null,
        lens = type(lensName) == "string" and lensName or Json.null,
        iso = num("isoSpeedRating"),
        shutter_s = num("shutterSpeed"),
        aperture = num("aperture"),
        focal_length_mm = num("focalLength"),
        exposure_bias = num("exposureBias"),
        flash = type(flash) == "boolean" and flash or Json.null,
        captured_at = type(captured) == "string" and captured or Json.null,
        dimensions = dims(Photos.raw(photo, "dimensions")),
        cropped_dimensions = dims(Photos.raw(photo, "croppedDimensions")),
    }
end

local function maskSummary(dev)
    local list = dev.MaskGroupBasedCorrections
    local enabled = dev.EnableMaskGroupBasedCorrections
    if enabled == nil then
        enabled = Json.null
    end
    if list == nil then
        return { count = 0, enabled = enabled, items = Json.array({}) }
    end
    if type(list) ~= "table" then
        error("mask data not readable", 0)
    end
    local items = Json.array({})
    local count = 0
    for _, entry in ipairs(list) do
        if type(entry) == "table" and entry.What == "Correction" then
            count = count + 1
            if #items < 50 then
                local comps = Json.array({})
                local aiSeen, pending, failed = false, false, false
                if type(entry.CorrectionMasks) == "table" then
                    for _, c in ipairs(entry.CorrectionMasks) do
                        if type(c) == "table" then
                            if #comps < 10 then
                                comps[#comps + 1] = { what = nn(c.What), subtype = nn(c.MaskSubType),
                                    inverted = c.MaskInverted == true }
                            end
                            if c.What == "Mask/Image" then
                                aiSeen = true
                                if type(c.ErrorReason) == "number" and c.ErrorReason ~= 0 then
                                    failed = true
                                elseif c.MaskDigest == nil then
                                    pending = true
                                end
                            end
                        end
                    end
                end
                local aiState = Json.null
                if aiSeen then
                    aiState = failed and "failed" or (pending and "pending" or "computed")
                end
                items[#items + 1] = {
                    id = nn(entry.CorrectionID),
                    name = nn(entry.CorrectionName),
                    active = type(entry.CorrectionActive) == "boolean" and entry.CorrectionActive or Json.null,
                    components = comps,
                    ai_state = aiState,
                }
            end
        end
    end
    local out = { count = count, enabled = enabled, items = items }
    if count > 50 then
        out.truncated = true
    end
    return out
end

CmdRead.maskSummary = maskSummary

function CmdRead.getDevelopSettings(params, ctx)
    local useCopy = Errors.bool(params, "use_editing_copy", true)
    local includeAll = Errors.bool(params, "include_all", false)
    local includeCapture = Errors.bool(params, "include_capture", true)
    local includeMasks = Errors.bool(params, "include_masks", true)
    local entries = Photos.resolveList(params, "photo_ids", Constants.LIMITS.get_develop_settings)
    local storageSet = Whitelist.storageKeySet()
    local photosOut = Json.array({})
    local errorsOut = Json.array({})
    for _, e in ipairs(entries) do
        if not e.photo then
            errorsOut[#errorsOut + 1] = { requested_id = e.requested_id, code = "not_found",
                message = "No photo with id " .. tostring(e.requested_id) }
        elseif Photos.isVideo(e.photo) then
            errorsOut[#errorsOut + 1] = { requested_id = e.requested_id, code = "unsupported",
                message = "Videos have no develop settings here" }
        else
            local target, readFrom = SafeCopy.readTarget(e.photo, useCopy)
            local dev, err = Safety.read(target)
            if not dev then
                errorsOut[#errorsOut + 1] = { requested_id = e.requested_id, code = "internal",
                    message = tostring(err) }
            else
                local scale = Photos.wbScale(target)
                local denoise, denoiseNote = hasDenoise(dev, target)
                local entry = {
                    requested_id = e.requested_id,
                    read_from = readFrom,
                    photo = Photos.row(target),
                    wb_scale = scale,
                    process_version = type(dev.ProcessVersion) == "string" and dev.ProcessVersion
                        or (dev.ProcessVersion ~= nil and tostring(dev.ProcessVersion) or Json.null),
                    has_denoise = denoise,
                    has_denoise_note = nn(denoiseNote),
                    snapshot_count = #Safety.listSnapshots(target),
                    settings = Whitelist.publicSettings(dev, scale),
                    geometry = geometryInfo(dev),
                    lens_blur = lensBlurInfo(dev),
                }
                if includeCapture then
                    entry.capture = captureInfo(target)
                end
                if includeMasks then
                    local ok, summary = pcall(maskSummary, dev)
                    if ok then
                        entry.masks = summary
                    else
                        entry.masks = { count = Json.null, error = "mask data not readable" }
                    end
                end
                if includeAll then
                    local other = {}
                    for k, v in pairs(dev) do
                        local tv = type(v)
                        if type(k) == "string" and not storageSet[k]
                            and (tv == "string" or tv == "number" or tv == "boolean") then
                            other[k] = v
                        end
                    end
                    entry.other_settings = other
                end
                photosOut[#photosOut + 1] = entry
            end
        end
    end
    ctx.logInfo = "photos=" .. #entries
    return {
        safe_copy_mode = Settings.safeCopyMode(),
        photos = photosOut,
        errors = errorsOut,
        note = "Glow, GlowStyle, GlowRange, GlowSpread, GlowWarmth, GlowDirection, GlowDirectionalSoftness and ProfileAmount are only readable inside Develop; their values appear in write results.",
    }
end

local function allPresets()
    local list = {}
    local seen = {}
    local okF, folders = LrTasks.pcall(LrApplication.developPresetFolders)
    if not okF or type(folders) ~= "table" then
        return list
    end
    for _, folder in ipairs(folders) do
        local okN, fname = LrTasks.pcall(function() return folder:getName() end)
        local okP, presets = LrTasks.pcall(function() return folder:getDevelopPresets() end)
        if okP and type(presets) == "table" then
            for _, preset in ipairs(presets) do
                local okU, uuid = LrTasks.pcall(function() return preset:getUuid() end)
                local okPN, pname = LrTasks.pcall(function() return preset:getName() end)
                if okU and type(uuid) == "string" and okPN and type(pname) == "string" and not seen[uuid] then
                    seen[uuid] = true
                    list[#list + 1] = { uuid = uuid, name = pname, folder = (okN and type(fname) == "string") and fname or "",
                        preset = preset }
                end
            end
        end
    end
    return list
end

CmdRead.allPresets = allPresets

function CmdRead.listPresets(params, ctx)
    local query = Errors.str(params, "query", 1, 200)
    local folder = Errors.str(params, "folder", 1, 200)
    local limit = Errors.int(params, "limit", 1, 1000, 200)
    local offset = Errors.int(params, "offset", 0, nil, 0)
    local needle = query and lower(query) or nil
    local matched = {}
    for _, p in ipairs(allPresets()) do
        if (not needle or string.find(lower(p.name), needle, 1, true)) and (not folder or p.folder == folder) then
            matched[#matched + 1] = p
        end
    end
    local out = Json.array({})
    for i = offset + 1, math.min(offset + limit, #matched) do
        local p = matched[i]
        out[#out + 1] = { uuid = p.uuid, name = p.name, folder = p.folder }
    end
    return { total = #matched, offset = offset, presets = out, has_more = offset + limit < #matched }
end

function CmdRead.listSnapshots(params, ctx)
    local useCopy = Errors.bool(params, "use_editing_copy", true)
    local photo, requestedId = Photos.resolveOne(params, "photo_id")
    local target, readFrom = SafeCopy.readTarget(photo, useCopy)
    local snaps = Json.array({})
    for _, s in ipairs(Safety.listSnapshots(target)) do
        local name = tostring(s.name)
        snaps[#snaps + 1] = { id = tostring(s.snapshotID), name = name,
            automatic = string.sub(name, 1, #Constants.RESERVED_PREFIX) == Constants.RESERVED_PREFIX }
    end
    return { requested_id = requestedId, read_from = readFrom, photo = Photos.row(target), snapshots = snaps,
        count = #snaps }
end

local function lockedIds(photos)
    local cat = catalog()
    if type(cat.getPhotosAvailableForEditing) ~= "function" then
        return nil
    end
    local ok, available, locked = LrTasks.pcall(function() return cat:getPhotosAvailableForEditing(photos) end)
    if not ok or type(locked) ~= "table" then
        return nil
    end
    return locked
end

function CmdRead.getAiStatus(params, ctx)
    local useCopy = Errors.bool(params, "use_editing_copy", true)
    local waitSeconds = Errors.int(params, "wait_seconds", 0, 60, 0)
    local entries = Photos.resolveList(params, "photo_ids", Constants.LIMITS.get_ai_status)
    local items = {}
    local errorsOut = Json.array({})
    local targets = {}
    for _, e in ipairs(entries) do
        if not e.photo then
            errorsOut[#errorsOut + 1] = { requested_id = e.requested_id, code = "not_found",
                message = "No photo with id " .. tostring(e.requested_id) }
        else
            local target, readFrom = SafeCopy.readTarget(e.photo, useCopy)
            items[#items + 1] = { e = e, target = target, readFrom = readFrom }
            targets[#targets + 1] = target
        end
    end
    local started = LrDate.currentTime()
    local waited = 0
    if waitSeconds > 0 and #targets > 0 then
        while true do
            local locked = lockedIds(targets)
            if locked == nil or #locked == 0 then
                break
            end
            waited = LrDate.currentTime() - started
            if waited >= waitSeconds or ctx.shouldStop() then
                break
            end
            LrTasks.sleep(1.0)
        end
        waited = math.floor(LrDate.currentTime() - started + 0.5)
    end
    local photosOut = Json.array({})
    local allAvailable = true
    for _, it in ipairs(items) do
        local p = it.target
        local available = Json.null
        if type(p.isAvailableForEditing) == "function" then
            local ok, v = LrTasks.pcall(function() return p:isAvailableForEditing() end)
            if ok and type(v) == "boolean" then
                available = v
            end
        end
        if available == false then
            allAvailable = false
        end
        local online = Json.null
        local okO, o = LrTasks.pcall(function() return p:checkPhotoAvailability() end)
        if okO and type(o) == "boolean" then
            online = o
        end
        local needs = Json.null
        local edits = Json.array({})
        if type(p.needsUpdateAISettings) == "function" then
            local okN, n, list = LrTasks.pcall(function() return p:needsUpdateAISettings() end)
            if okN then
                if type(n) == "boolean" then
                    needs = n
                end
                if type(list) == "table" then
                    for _, a in ipairs(list) do
                        if type(a) == "table" then
                            edits[#edits + 1] = { name = nn(a.name), ok = nn(a.ok), has_update_button = nn(a.hasUpdateButton),
                                is_supported = nn(a.isSupported), needs_internet_for_update = nn(a.needsInternetForUpdate) }
                        end
                    end
                end
            end
        end
        local dev = Safety.read(p)
        local denoise, denoiseNote = Json.null, nil
        if dev then
            denoise, denoiseNote = hasDenoise(dev, p)
        end
        photosOut[#photosOut + 1] = {
            requested_id = it.e.requested_id,
            read_from = it.readFrom,
            photo = Photos.row(p),
            available_for_editing = available,
            file_online = online,
            ai_needs_update = needs,
            ai_edits = edits,
            has_denoise = denoise,
            has_denoise_note = nn(denoiseNote),
        }
    end
    ctx.logInfo = "photos=" .. #entries .. " wait=" .. waitSeconds
    return { photos = photosOut, waited_seconds = waited, all_available = allAvailable, errors = errorsOut }
end

return CmdRead
