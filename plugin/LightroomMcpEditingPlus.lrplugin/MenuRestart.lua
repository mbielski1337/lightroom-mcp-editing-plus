local LrDialogs = import "LrDialogs"
local LrTasks = import "LrTasks"

local Server = require "Server"

LrTasks.startAsyncTask(Server.restart)
LrDialogs.showBezel("Lightroom MCP Editing Plus: restarting server")
