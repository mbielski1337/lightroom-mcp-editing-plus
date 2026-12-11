local LrDate = import "LrDate"
local LrExportSession = import "LrExportSession"
local LrFileUtils = import "LrFileUtils"
local LrPathUtils = import "LrPathUtils"
local LrTasks = import "LrTasks"

local Constants = require "Constants"
local Errors = require "Errors"
local Json = require "Json"
local Log = require "Log"
local Photos = require "Photos"
local SafeCopy = require "SafeCopy"
local Safety = require "Safety"
local Settings = require "Settings"
local Token = require "Token"

local CmdPreview = {}

local counter = 0
local rendering = false

local EXPORT_SECONDS = 60
local THUMB_SECONDS = 15
local AI_REASON = "photo has outdated AI settings; an export could open Lightroom's AI update dialog"
local STALE_WARNING = "Develop settings changed while this preview was rendered; it may show a mix. Render again."

local function newName(id)
    counter = counter + 1
    return "lrmep_" .. tostring(id) .. "_" .. string.format("%.0f", LrDate.currentTime() * 1000)
        .. string.format("%03d", counter % 1000)
end

local function exportSettings(name, size, quality)
    return {
        LR_export_destinationType = "specificFolder",
        LR_export_destinationPathPrefix = Constants.PREVIEW_DIR,
        LR_export_useSubfolder = false,
        LR_export_postProcessing = "doNothing",
        LR_reimportExportedPhoto = false,
        LR_collisionHandling = "overwrite",
        LR_renamingTokensOn = true,
        LR_tokens = "{{custom_token}}",
        LR_tokenCustomString = name,
        LR_extensionCase = "lowercase",
        LR_format = "JPEG",
        LR_jpeg_quality = quality / 100,
        LR_jpeg_useLimitSize = false,
        LR_export_colorSpace = "sRGB",
        LR_size_doConstrain = true,
        LR_size_doNotEnlarge = true,
        LR_size_resizeType = "longEdge",
        LR_size_maxHeight = size,
        LR_size_maxWidth = size,
        LR_size_units = "pixels",
        LR_size_resolution = 72,
        LR_size_resolutionUnits = "inch",
        LR_outputSharpeningOn = false,
        LR_minimizeEmbeddedMetadata = true,
        LR_embeddedMetadataOption = "copyrightOnly",
        LR_removeLocationMetadata = true,
        LR_useWatermark = false,
    }
end

local function fileSize(path)
    local attrs = LrFileUtils.fileAttributes(path)
    if type(attrs) == "table" and type(attrs.fileSize) == "number" then
        return attrs.fileSize
    end
    return nil
end

local function ownedRender(path, name)
    if type(path) ~= "string" or path == "" then
        return false, "no path"
    end
    local leaf = LrPathUtils.leafName(path)
    if type(leaf) ~= "string" or string.sub(leaf, 1, #name) ~= name then
        return false, "unexpected file name"
    end
    local rest = string.lower(string.sub(leaf, #name + 1))
    if not (rest == ".jpg" or rest == ".jpeg" or string.find(rest, "^%-%d+%.jpe?g$")) then
        return false, "unexpected file name"
    end
    if not string.find(leaf, "^lrmep_%d+_%d+") then
        return false, "unexpected file name"
    end
    local dir = LrPathUtils.standardizePath(Constants.PREVIEW_DIR)
    local parent = LrPathUtils.parent(path)
    if type(dir) ~= "string" or type(parent) ~= "string" or LrPathUtils.standardizePath(parent) ~= dir then
        return false, "outside the previews folder"
    end
    local resolved = LrPathUtils.standardizePath(path)
    if resolved ~= LrPathUtils.child(dir, leaf) then
        return false, "the file is a link"
    end
    if LrFileUtils.exists(path) ~= "file" then
        return false, "not a regular file"
    end
    return true, nil
end

local function renderExport(photo, name, size, quality)
    local expected = LrPathUtils.child(Constants.PREVIEW_DIR, name .. ".jpg")
    local okSession, session = LrTasks.pcall(function()
        return LrExportSession { photosToExport = { photo }, exportSettings = exportSettings(name, size, quality) }
    end)
    if not okSession or not session then
        return nil, "the export session could not be created: " .. Safety.errText(session)
    end
    local done = false
    local outPath = nil
    local failMsg = nil
    LrTasks.startAsyncTaskWithoutErrorHandler(function()
        local ok, err = LrTasks.pcall(function()
            session:doExportOnCurrentTask()
            for _, rendition in session:renditions() do
                local rok, msg = rendition:waitForRender()
                if rok then
                    outPath = msg
                else
                    failMsg = msg
                end
            end
        end)
        if not ok then
            failMsg = Safety.errText(err)
        end
        done = true
    end, "LrMepExport")
    local waited = 0
    while not done and waited < EXPORT_SECONDS do
        LrTasks.sleep(0.1)
        waited = waited + 0.1
    end
    if not done then
        return nil, "export did not finish in " .. EXPORT_SECONDS .. " s"
    end
    if failMsg and not outPath then
        return nil, "Lightroom refused the render: " .. tostring(failMsg)
    end
    if not outPath then
        return nil, "the render left no file"
    end
    if LrPathUtils.leafName(outPath) ~= name .. ".jpg" then
        local owned, why = ownedRender(outPath, name)
        if not owned then
            return nil, "the render was not left in the previews folder under our name (" .. why .. "); it was not touched"
        end
        local okMove, moved = LrTasks.pcall(LrFileUtils.move, outPath, expected)
        if not okMove or moved == false then
            return nil, "the rendered file could not be renamed"
        end
    end
    if LrFileUtils.exists(expected) ~= "file" then
        return nil, "the render left no file"
    end
    local bytes = fileSize(expected)
    if not bytes then
        return nil, "the render left no file"
    end
    return { path = expected, bytes = bytes }, nil
end

local function renderThumbnail(photo, name, size)
    local expected = LrPathUtils.child(Constants.PREVIEW_DIR, name .. ".jpg")
    local done = false
    local jpeg = nil
    local failMsg = nil
    local okReq, request = LrTasks.pcall(function()
        return photo:requestJpegThumbnail(size, size, function(data, err)
            if done then
                return
            end
            done = true
            jpeg = data
            failMsg = err
        end)
    end)
    if not okReq then
        return nil, "the thumbnail request failed: " .. Safety.errText(request)
    end
    local waited = 0
    while not done and waited < THUMB_SECONDS do
        LrTasks.sleep(0.05)
        waited = waited + 0.05
    end
    request = nil
    if not done then
        return nil, "no thumbnail arrived in " .. THUMB_SECONDS .. " s"
    end
    if type(jpeg) ~= "string" or #jpeg == 0 then
        return nil, "Lightroom returned no thumbnail" .. (failMsg and (": " .. tostring(failMsg)) or "")
    end
    local f = io.open(expected, "wb")
    if not f then
        return nil, "the thumbnail file could not be written"
    end
    local okW = pcall(function() f:write(jpeg) end)
    f:close()
    if not okW or LrFileUtils.exists(expected) ~= "file" then
        return nil, "the thumbnail file could not be written"
    end
    return { path = expected, bytes = fileSize(expected) or #jpeg }, nil
end

local function render(method, photo, id, size, quality)
    local name = newName(id)
    if method == "export" then
        return renderExport(photo, name, size, quality)
    end
    return renderThumbnail(photo, name, size)
end

local function needsAi(photo)
    if type(photo.needsUpdateAISettings) ~= "function" then
        return false
    end
    local ok, needs = LrTasks.pcall(function() return photo:needsUpdateAISettings() end)
    return ok and needs == true
end

local function ensureDir()
    if LrFileUtils.exists(Constants.PREVIEW_DIR) ~= "directory" then
        LrTasks.pcall(LrFileUtils.createAllDirectories, Constants.PREVIEW_DIR)
        if LrFileUtils.exists(Constants.PREVIEW_DIR) == "directory" and not Token.securePreviewDir() then
            Log.warn("previews folder recreated but chmod 700 failed")
        end
    end
    return LrFileUtils.exists(Constants.PREVIEW_DIR) == "directory"
end

local function nn(v)
    if v == nil then
        return Json.null
    end
    return v
end

local function renderBody(params, ctx)
    local useCopy = Errors.bool(params, "use_editing_copy", true)
    local size = Errors.int(params, "size", 128, 4096, nil, true)
    local quality = Errors.int(params, "quality", 50, 95, 82)
    local photo, requestedId = Photos.resolveOne(params, "photo_id")
    local target, readFrom = SafeCopy.readTarget(photo, useCopy)
    if Photos.isVideo(target) then
        Errors.raise("unsupported", "Videos have no preview here")
    end
    Photos.remember(target)
    local id = Photos.idOf(target)
    if not ensureDir() then
        Errors.raise("render_failed", "The preview folder is missing",
            { reasons = { export = "no preview folder", thumbnail = "no preview folder" } })
    end
    local waited = 0
    local last = Safety.lastWriteAt[id]
    if last then
        local since = LrDate.currentTime() - last
        if since < 3 then
            waited = 3 - since
            LrTasks.sleep(waited)
        end
    end
    local order
    local firstReason = nil
    if Settings.previewMethod() == "export" then
        order = { "export", "thumbnail" }
    else
        order = { "thumbnail", "export" }
    end
    if needsAi(target) then
        order = { "thumbnail", "export" }
        firstReason = AI_REASON
    end
    local reasons = {}
    local s1 = Safety.read(target)
    local out, used = nil, nil
    for i, method in ipairs(order) do
        local r, err = render(method, target, id, size, quality)
        if r then
            out, used = r, method
            break
        end
        reasons[method] = err or "failed"
        if i == 1 and not firstReason then
            firstReason = err
        end
    end
    if not out then
        Errors.raise("render_failed", "Lightroom could not render a preview for this photo",
            { reasons = { export = nn(reasons.export), thumbnail = nn(reasons.thumbnail) } })
    end
    local s2 = Safety.read(target)
    local changedDuring = false
    if s1 and s2 and Safety.differs(s1, s2) then
        changedDuring = true
        if ctx.timeLeft() >= 30 then
            local s1b = s2
            local r2 = render(used, target, id, size, quality)
            if r2 then
                out = r2
                s2 = Safety.read(target) or s2
                changedDuring = Safety.differs(s1b, s2)
            end
        end
    end
    local dev = s2 or s1 or {}
    local result = {
        requested_id = requestedId,
        read_from = readFrom,
        photo = Photos.row(target),
        path = out.path,
        bytes = out.bytes,
        method = used,
        fallback_reason = nn(firstReason),
        settings_changed_during_render = changedDuring,
        waited_after_write_s = math.floor(waited * 10 + 0.5) / 10,
        crop = { has_crop = nn(dev.HasCrop), angle = nn(dev.CropAngle), orientation = nn(dev.orientation) },
    }
    if changedDuring then
        result.warnings = Json.array({ STALE_WARNING })
    end
    ctx.logInfo = "photo=" .. tostring(id) .. " method=" .. used .. " bytes=" .. tostring(out.bytes)
    return result
end

function CmdPreview.renderPreview(params, ctx)
    if rendering then
        Errors.raise("render_failed", "Another preview render is still running", { reasons = { export = "busy", thumbnail = "busy" } })
    end
    rendering = true
    local ok, result = LrTasks.pcall(renderBody, params, ctx)
    rendering = false
    if not ok then
        local code, message, details = Errors.parse(result)
        if code == "internal" then
            Log.warn("render_preview failed: " .. tostring(message))
        end
        Errors.raise(code, message, details)
    end
    return result
end

return CmdPreview
