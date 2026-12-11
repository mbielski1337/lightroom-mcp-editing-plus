local LrApplication = import "LrApplication"
local LrFunctionContext = import "LrFunctionContext"
local LrTasks = import "LrTasks"

local Constants = require "Constants"
local Errors = require "Errors"
local Log = require "Log"
local Server = require "Server"
local Settings = require "Settings"

Settings.ensureDefaults()

local okVersion, versionString = pcall(LrApplication.versionString)
if not okVersion or type(versionString) ~= "string" then
    versionString = "unknown"
end
Log.info("plugin init version=" .. Constants.VERSION.display .. " lightroom=" .. versionString)

if Settings.autoStart() then
    LrFunctionContext.postAsyncTaskWithContext("LrMepAutoStart", function()
        LrTasks.sleep(0.5)
        local ok, err = LrTasks.pcall(Server.start)
        if not ok then
            Log.error("auto start failed: " .. Errors.oneLine(err))
        end
    end)
end
