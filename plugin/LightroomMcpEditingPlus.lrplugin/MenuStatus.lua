local LrApplication = import "LrApplication"
local LrDialogs = import "LrDialogs"

local Constants = require "Constants"
local Server = require "Server"
local Settings = require "Settings"

local function onOff(v)
    return v and "on" or "off"
end

local okVersion, versionString = pcall(LrApplication.versionString)
if not okVersion or type(versionString) ~= "string" then
    versionString = "unknown"
end

local info = Server.info()
local lines = {
    "Server: " .. Server.statusText(),
    "Ports: request " .. tostring(info.request_port) .. ", response " .. tostring(info.response_port),
    "Client connected: " .. (info.client_connected and "yes" or "no"),
    "Safe copy mode: " .. onOff(Settings.safeCopyMode()),
    "Develop write mode: " .. Settings.developWriteMode(),
    "Preview method: " .. Settings.previewMethod(),
    "Gradient mask placement: " .. onOff(Settings.maskGeometryWrites()),
    "Log file: " .. Constants.LOG_PATH,
    "Lightroom version: " .. versionString,
}

LrDialogs.message(Constants.PLUGIN_NAME, table.concat(lines, "\n"), "info")
