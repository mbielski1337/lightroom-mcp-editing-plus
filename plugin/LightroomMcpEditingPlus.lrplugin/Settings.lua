local LrPrefs = import "LrPrefs"

local Constants = require "Constants"

local Settings = {}

local DEFAULTS = {
    safeCopyMode = false,
    developWriteMode = "catalog",
    revealEditedPhoto = true,
    previewMethod = "export",
    maskGeometryWrites = true,
    showBezel = true,
    autoStart = true,
    logLevel = "info",
    requestPort = Constants.DEFAULT_REQUEST_PORT,
    responsePort = Constants.DEFAULT_RESPONSE_PORT,
}

Settings.DEFAULTS = DEFAULTS

local ORDER = {
    "safeCopyMode", "developWriteMode", "revealEditedPhoto", "previewMethod", "maskGeometryWrites",
    "showBezel", "autoStart", "logLevel", "requestPort", "responsePort",
}

local function prefs()
    return LrPrefs.prefsForPlugin()
end

Settings.prefs = prefs

local function readBool(key)
    local ok, v = pcall(function() return prefs()[key] end)
    if ok and type(v) == "boolean" then
        return v
    end
    return DEFAULTS[key]
end

local function readEnum(key, allowed)
    local ok, v = pcall(function() return prefs()[key] end)
    if ok and type(v) == "string" then
        for _, a in ipairs(allowed) do
            if a == v then
                return v
            end
        end
    end
    return DEFAULTS[key]
end

local function validPort(v)
    v = tonumber(v)
    if v and v == math.floor(v) and v >= 1024 and v <= 65535 then
        return v
    end
    return nil
end

function Settings.ensureDefaults()
    local ok, p = pcall(prefs)
    if not ok or not p then
        return
    end
    for _, key in ipairs(ORDER) do
        local okRead, current = pcall(function() return p[key] end)
        if okRead and current == nil then
            pcall(function() p[key] = DEFAULTS[key] end)
        end
    end
end

function Settings.safeCopyMode()
    return readBool("safeCopyMode")
end

function Settings.developWriteMode()
    return readEnum("developWriteMode", { "catalog", "live" })
end

function Settings.revealEditedPhoto()
    return readBool("revealEditedPhoto")
end

function Settings.previewMethod()
    return readEnum("previewMethod", { "export", "thumbnail" })
end

function Settings.maskGeometryWrites()
    return readBool("maskGeometryWrites")
end

function Settings.showBezel()
    return readBool("showBezel")
end

function Settings.autoStart()
    return readBool("autoStart")
end

function Settings.logLevel()
    return readEnum("logLevel", { "info", "debug" })
end

function Settings.responsePort()
    local ok, v = pcall(function() return prefs().responsePort end)
    return (ok and validPort(v)) or DEFAULTS.responsePort
end

function Settings.requestPort()
    local ok, v = pcall(function() return prefs().requestPort end)
    local port = ok and validPort(v) or nil
    local response = Settings.responsePort()
    if port and port ~= response then
        return port
    end
    if DEFAULTS.requestPort ~= response then
        return DEFAULTS.requestPort
    end
    return DEFAULTS.responsePort - 1
end

function Settings.summaryLine()
    return "settings safe_copy=" .. tostring(Settings.safeCopyMode())
        .. " write_mode=" .. Settings.developWriteMode()
        .. " reveal=" .. tostring(Settings.revealEditedPhoto())
        .. " preview=" .. Settings.previewMethod()
        .. " mask_geometry=" .. tostring(Settings.maskGeometryWrites())
end

return Settings
