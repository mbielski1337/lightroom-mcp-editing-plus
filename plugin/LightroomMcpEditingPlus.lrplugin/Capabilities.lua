local LrApplication = import "LrApplication"
local LrApplicationView = import "LrApplicationView"
local LrDevelopController = import "LrDevelopController"
local LrDialogs = import "LrDialogs"
local LrSelection = import "LrSelection"
local LrTasks = import "LrTasks"

local Errors = require "Errors"
local Json = require "Json"
local Settings = require "Settings"

local Capabilities = {}

local DC_FUNCS = {
    "getValue", "setValue", "getRange", "stopTracking", "getProcessVersion", "setProcessVersion",
    "selectTool", "getSelectedTool", "revealPanelIfVisible", "revealAdjustedControls",
    "setAutoTone", "setAutoWhiteBalance", "showClipping",
    "goToMasking", "createNewMask", "addToCurrentMask", "subtractFromCurrentMask", "intersectWithCurrentMask",
    "getAllMasks", "getSelectedMask", "selectMask", "invertMask",
    "addPointColorSwatch", "updateSelectedPointColorSwatch", "selectPointColorSwatch",
    "getSelectedPointColorSwatchIndex",
    "getEnhancePanelState", "changeDenoiseAmount", "hasFilterWithName", "setEnhance",
    "getReflectionRemovalPanelState", "toggleReflectionRemoval", "changeReflectionRemovalAmount",
    "changeReflectionRemovalQuality", "getSelectedLensBlurBokeh", "setLensBlurBokeh",
}

local CATALOG_FUNCS = {
    "createVirtualCopies", "setSelectedPhotos", "getTargetPhoto", "getTargetPhotos", "getActiveSources",
    "setActiveSources", "getFolderByPath", "findPhotos", "batchGetRawMetadata", "batchGetFormattedMetadata",
    "buildSmartPreviews", "getPhotosAvailableForEditing", "copySettingsOfActiveSelection", "getPhotoByLocalId",
}

local PHOTO_FUNCS = {
    "getDevelopSettings", "applyDevelopSettings", "applyDevelopPreset", "createDevelopSnapshot",
    "getDevelopSnapshots", "applyDevelopSnapshot", "requestJpegThumbnail", "setRawMetadata",
    "checkPhotoAvailability", "rotateLeft", "rotateRight", "quickDevelopCropAspect", "copySettings",
    "pasteSettings", "isAvailableForEditing", "needsUpdateAISettings", "updateAISettings", "buildSmartPreview",
}

local photoCache = nil

local function isFn(x)
    return type(x) == "function"
end

local function safeField(obj, name)
    local ok, v = pcall(function() return obj[name] end)
    if ok then
        return v
    end
    return nil
end

local function samplePhoto(catalog)
    local ok, p = LrTasks.pcall(function() return catalog:getTargetPhoto() end)
    if ok and p then
        return p
    end
    local Photos = require "Photos"
    return Photos.anyCached()
end

function Capabilities.versionTable()
    local ok, vt = pcall(LrApplication.versionTable)
    if ok and type(vt) == "table" then
        return vt
    end
    return {}
end

function Capabilities.detect()
    local functions = {}
    for _, name in ipairs(DC_FUNCS) do
        functions["LrDevelopController." .. name] = isFn(safeField(LrDevelopController, name))
    end
    functions["LrApplicationView.showView"] = isFn(safeField(LrApplicationView, "showView"))
    functions["LrApplicationView.switchToModule"] = isFn(safeField(LrApplicationView, "switchToModule"))
    functions["LrApplicationView.getCurrentModuleName"] = isFn(safeField(LrApplicationView, "getCurrentModuleName"))
    functions["LrDialogs.showBezel"] = isFn(safeField(LrDialogs, "showBezel"))
    functions["LrProgressScope"] = (function()
        local ok, v = pcall(function() return import "LrProgressScope" end)
        return ok and v ~= nil
    end)()
    functions["LrExportSession"] = (function()
        local ok, v = pcall(function() return import "LrExportSession" end)
        return ok and v ~= nil
    end)()
    functions["LrSelection.selectNone"] = isFn(safeField(LrSelection, "selectNone"))
    functions["LrApplication.versionTable"] = isFn(safeField(LrApplication, "versionTable"))
    functions["LrApplication.versionString"] = isFn(safeField(LrApplication, "versionString"))
    functions["LrApplication.developPresetFolders"] = isFn(safeField(LrApplication, "developPresetFolders"))
    functions["LrApplication.developPresetByUuid"] = isFn(safeField(LrApplication, "developPresetByUuid"))

    local catalog = LrApplication.activeCatalog()
    for _, name in ipairs(CATALOG_FUNCS) do
        functions["LrCatalog." .. name] = isFn(safeField(catalog, name))
    end

    if not photoCache then
        local photo = samplePhoto(catalog)
        if photo then
            photoCache = {}
            for _, name in ipairs(PHOTO_FUNCS) do
                photoCache[name] = isFn(safeField(photo, name))
            end
        end
    end
    for _, name in ipairs(PHOTO_FUNCS) do
        if photoCache then
            functions["LrPhoto." .. name] = photoCache[name]
        else
            functions["LrPhoto." .. name] = "unknown"
        end
    end

    local f = functions
    local function all(list)
        local unknown = false
        for _, key in ipairs(list) do
            local v = f[key]
            if v == "unknown" then
                unknown = true
            elseif v ~= true then
                return false
            end
        end
        if unknown then
            return "unknown"
        end
        return true
    end
    local function both(a, b)
        if a == false or b == false then
            return false
        end
        if a == "unknown" or b == "unknown" then
            return "unknown"
        end
        return true
    end
    local function either(a, b)
        if a == true or b == true then
            return true
        end
        if a == "unknown" or b == "unknown" then
            return "unknown"
        end
        return false
    end

    local vt = Capabilities.versionTable()
    local major = tonumber(vt.major) or 0
    local minor = tonumber(vt.minor) or 0

    local features = {}
    features.develop_control = all({ "LrDevelopController.getValue", "LrDevelopController.setValue",
        "LrDevelopController.getRange", "LrDevelopController.stopTracking",
        "LrApplicationView.switchToModule", "LrApplicationView.getCurrentModuleName", "LrCatalog.setSelectedPhotos" })
    local dc = features.develop_control
    features.live_write = dc
    features.auto_tone = both(dc, all({ "LrDevelopController.setAutoTone" }))
    features.denoise = both(dc, all({ "LrDevelopController.getEnhancePanelState", "LrDevelopController.setEnhance",
        "LrDevelopController.changeDenoiseAmount" }))
    features.enhance_options = both(dc, all({ "LrDevelopController.getEnhancePanelState",
        "LrDevelopController.setEnhance" }))
    features.reflection_removal = both(dc, all({ "LrDevelopController.getReflectionRemovalPanelState",
        "LrDevelopController.toggleReflectionRemoval", "LrDevelopController.changeReflectionRemovalAmount",
        "LrDevelopController.changeReflectionRemovalQuality", "LrDevelopController.selectTool",
        "LrDevelopController.getSelectedTool" }))
    features.lens_blur = both(dc, all({ "LrDevelopController.getSelectedLensBlurBokeh",
        "LrDevelopController.setLensBlurBokeh" }))
    features.process_version = both(dc, all({ "LrDevelopController.getProcessVersion",
        "LrDevelopController.setProcessVersion" }))
    features.safe_copy = all({ "LrCatalog.createVirtualCopies", "LrCatalog.setSelectedPhotos",
        "LrCatalog.getTargetPhoto", "LrPhoto.setRawMetadata" })
    features.snapshots = all({ "LrPhoto.createDevelopSnapshot", "LrPhoto.getDevelopSnapshots",
        "LrPhoto.applyDevelopSnapshot" })
    features.copy_settings = both(all({ "LrPhoto.pasteSettings", "LrCatalog.setSelectedPhotos" }),
        either(f["LrPhoto.copySettings"], f["LrCatalog.copySettingsOfActiveSelection"]))
    features.crop_aspect = all({ "LrPhoto.quickDevelopCropAspect", "LrCatalog.setSelectedPhotos" })
    features.rotate = all({ "LrPhoto.rotateLeft", "LrPhoto.rotateRight", "LrCatalog.setSelectedPhotos" })
    features.smart_previews = either(f["LrCatalog.buildSmartPreviews"], f["LrPhoto.buildSmartPreview"])
    features.auto_white_balance = both(dc, all({ "LrDevelopController.setAutoWhiteBalance" }))
    features.point_color = both(dc, all({ "LrDevelopController.addPointColorSwatch",
        "LrDevelopController.updateSelectedPointColorSwatch", "LrDevelopController.selectPointColorSwatch",
        "LrDevelopController.getSelectedPointColorSwatchIndex" }))
    features.show_view = all({ "LrApplicationView.showView", "LrApplicationView.switchToModule",
        "LrCatalog.setSelectedPhotos" })
    features.clipping_view = both(dc, all({ "LrDevelopController.showClipping" }))
    features.masks = both(both(dc, all({ "LrDevelopController.selectTool", "LrDevelopController.getSelectedTool",
        "LrDevelopController.createNewMask", "LrDevelopController.getAllMasks", "LrDevelopController.getSelectedMask",
        "LrDevelopController.selectMask" })), features.snapshots)
    features.mask_combine = both(features.masks, all({ "LrDevelopController.addToCurrentMask",
        "LrDevelopController.subtractFromCurrentMask", "LrDevelopController.intersectWithCurrentMask" }))
    features.mask_invert = both(features.masks, all({ "LrDevelopController.invertMask" }))
    local geometryAllowed = Settings.maskGeometryWrites() and major == 16 and minor == 0
    features.mask_geometry = both(features.masks, geometryAllowed)
    features.ai_update = all({ "LrPhoto.updateAISettings" })
    features.bezel = all({ "LrDialogs.showBezel" })
    features.progress = all({ "LrProgressScope" })
    features.preview_export = all({ "LrExportSession" })
    features.preview_thumbnail = all({ "LrPhoto.requestJpegThumbnail" })
    features.ai_status = either(f["LrPhoto.isAvailableForEditing"], f["LrPhoto.needsUpdateAISettings"])
    features.busy_check = either(f["LrCatalog.getPhotosAvailableForEditing"], f["LrPhoto.isAvailableForEditing"])
    features.photo_lookup_fast = all({ "LrCatalog.getPhotoByLocalId" })
    features.preset_amount = both(all({ "LrPhoto.applyDevelopPreset" }), (major > 15 or (major == 15 and minor >= 3)))

    return { functions = functions, features = features }
end

local FEATURE_FUNCS = {
    develop_control = { "LrDevelopController.getValue", "LrDevelopController.setValue", "LrDevelopController.getRange",
        "LrDevelopController.stopTracking", "LrApplicationView.switchToModule",
        "LrApplicationView.getCurrentModuleName", "LrCatalog.setSelectedPhotos" },
    auto_tone = { "LrDevelopController.setAutoTone" },
    denoise = { "LrDevelopController.getEnhancePanelState", "LrDevelopController.setEnhance",
        "LrDevelopController.changeDenoiseAmount" },
    enhance_options = { "LrDevelopController.getEnhancePanelState", "LrDevelopController.setEnhance" },
    reflection_removal = { "LrDevelopController.getReflectionRemovalPanelState",
        "LrDevelopController.toggleReflectionRemoval", "LrDevelopController.changeReflectionRemovalAmount",
        "LrDevelopController.changeReflectionRemovalQuality", "LrDevelopController.selectTool",
        "LrDevelopController.getSelectedTool" },
    lens_blur = { "LrDevelopController.getSelectedLensBlurBokeh", "LrDevelopController.setLensBlurBokeh" },
    process_version = { "LrDevelopController.getProcessVersion", "LrDevelopController.setProcessVersion" },
    safe_copy = { "LrCatalog.createVirtualCopies", "LrCatalog.setSelectedPhotos", "LrCatalog.getTargetPhoto",
        "LrPhoto.setRawMetadata" },
    snapshots = { "LrPhoto.createDevelopSnapshot", "LrPhoto.getDevelopSnapshots", "LrPhoto.applyDevelopSnapshot" },
    copy_settings = { "LrPhoto.pasteSettings", "LrCatalog.setSelectedPhotos", "LrPhoto.copySettings",
        "LrCatalog.copySettingsOfActiveSelection" },
    crop_aspect = { "LrPhoto.quickDevelopCropAspect", "LrCatalog.setSelectedPhotos" },
    rotate = { "LrPhoto.rotateLeft", "LrPhoto.rotateRight", "LrCatalog.setSelectedPhotos" },
    smart_previews = { "LrCatalog.buildSmartPreviews", "LrPhoto.buildSmartPreview" },
    auto_white_balance = { "LrDevelopController.setAutoWhiteBalance" },
    point_color = { "LrDevelopController.addPointColorSwatch", "LrDevelopController.updateSelectedPointColorSwatch",
        "LrDevelopController.selectPointColorSwatch", "LrDevelopController.getSelectedPointColorSwatchIndex" },
    show_view = { "LrApplicationView.showView", "LrApplicationView.switchToModule", "LrCatalog.setSelectedPhotos" },
    clipping_view = { "LrDevelopController.showClipping" },
    masks = { "LrDevelopController.selectTool", "LrDevelopController.getSelectedTool",
        "LrDevelopController.createNewMask", "LrDevelopController.getAllMasks", "LrDevelopController.getSelectedMask",
        "LrDevelopController.selectMask", "LrPhoto.createDevelopSnapshot", "LrPhoto.getDevelopSnapshots",
        "LrPhoto.applyDevelopSnapshot" },
    mask_combine = { "LrDevelopController.addToCurrentMask", "LrDevelopController.subtractFromCurrentMask",
        "LrDevelopController.intersectWithCurrentMask" },
    mask_invert = { "LrDevelopController.invertMask" },
    mask_geometry = {},
    ai_update = { "LrPhoto.updateAISettings" },
    preview_export = { "LrExportSession" },
    preview_thumbnail = { "LrPhoto.requestJpegThumbnail" },
    ai_status = { "LrPhoto.isAvailableForEditing", "LrPhoto.needsUpdateAISettings" },
}

local DEPENDS = {
    live_write = { "develop_control" },
    auto_tone = { "develop_control" },
    denoise = { "develop_control" },
    enhance_options = { "develop_control" },
    reflection_removal = { "develop_control" },
    lens_blur = { "develop_control" },
    process_version = { "develop_control" },
    auto_white_balance = { "develop_control" },
    point_color = { "develop_control" },
    clipping_view = { "develop_control" },
    masks = { "develop_control" },
    mask_combine = { "masks" },
    mask_invert = { "masks" },
    mask_geometry = { "masks" },
}

local function collectMissing(caps, feature, out, seen)
    if seen[feature] then
        return
    end
    seen[feature] = true
    for _, dep in ipairs(DEPENDS[feature] or {}) do
        collectMissing(caps, dep, out, seen)
    end
    for _, fn in ipairs(FEATURE_FUNCS[feature] or {}) do
        if caps.functions[fn] == false then
            out[#out + 1] = fn
        end
    end
end

function Capabilities.has(feature, caps)
    caps = caps or Capabilities.detect()
    return caps.features[feature] ~= false
end

function Capabilities.require(feature, message, caps)
    caps = caps or Capabilities.detect()
    if caps.features[feature] ~= false then
        return caps
    end
    local missing = Json.array({})
    collectMissing(caps, feature, missing, {})
    Errors.raise("capability_missing", message or ("This Lightroom build does not offer the " .. feature .. " feature"),
        { functions = missing, feature = feature })
end

function Capabilities.requireMaskGeometry(caps)
    caps = caps or Capabilities.detect()
    if not Settings.maskGeometryWrites() then
        Errors.raise("capability_missing", "Gradient placement is switched off in the plug-in settings",
            { functions = Json.array({}), feature = "mask_geometry", reason = "pref_off" })
    end
    local vt = Capabilities.versionTable()
    if tonumber(vt.major) ~= 16 or tonumber(vt.minor) ~= 0 then
        Errors.raise("capability_missing", "Gradient placement is only enabled for Lightroom Classic 16.0",
            { functions = Json.array({}), feature = "mask_geometry", reason = "version" })
    end
    return Capabilities.require("mask_geometry", nil, caps)
end

function Capabilities.logLine(caps)
    local feats = caps.features
    return "features live_write=" .. tostring(feats.live_write) .. " denoise=" .. tostring(feats.denoise)
        .. " safe_copy=" .. tostring(feats.safe_copy) .. " snapshots=" .. tostring(feats.snapshots)
        .. " preview_export=" .. tostring(feats.preview_export) .. " ai_status=" .. tostring(feats.ai_status)
        .. " masks=" .. tostring(feats.masks)
end

return Capabilities
