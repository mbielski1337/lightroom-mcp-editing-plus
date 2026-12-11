local LrDialogs = import "LrDialogs"
local LrFunctionContext = import "LrFunctionContext"
local LrProgressScope = import "LrProgressScope"

local Photos = require "Photos"
local Settings = require "Settings"

local Feedback = {}

local NO_PROGRESS = {
    isCanceled = function() return false end,
    step = function() end,
    done = function() end,
}

function Feedback.bezel(opName, editedPhotos)
    if not Settings.showBezel() then
        return
    end
    if type(LrDialogs.showBezel) ~= "function" then
        return
    end
    if not editedPhotos or #editedPhotos == 0 then
        return
    end
    local text
    if #editedPhotos == 1 then
        text = "Editing Plus: " .. opName .. " on " .. Photos.fileName(editedPhotos[1])
    else
        text = "Editing Plus: " .. opName .. " on " .. #editedPhotos .. " photos"
    end
    pcall(LrDialogs.showBezel, text, 2)
end

local function makeProgress(title, context)
    local ok, scope = pcall(function()
        return LrProgressScope { title = title, functionContext = context }
    end)
    if not ok or not scope then
        return NO_PROGRESS
    end
    pcall(function() scope:setCancelable(true) end)
    local closed = false
    local p = {}
    function p.isCanceled()
        local okC, c = pcall(function() return scope:isCanceled() end)
        return okC and c == true
    end
    function p.step(i, n)
        pcall(function()
            scope:setCaption("Photo " .. i .. " of " .. n)
            scope:setPortionComplete(i - 1, n)
        end)
    end
    function p.done()
        if closed then
            return
        end
        closed = true
        pcall(function() scope:done() end)
    end
    pcall(function()
        context:addCleanupHandler(function() p.done() end)
    end)
    return p
end

function Feedback.withProgress(title, total, fn)
    if total <= 1 then
        return fn(NO_PROGRESS)
    end
    return LrFunctionContext.callWithContext("LrMepProgress", function(context)
        local progress = makeProgress(title, context)
        local result = fn(progress)
        progress.done()
        return result
    end)
end

Feedback.NO_PROGRESS = NO_PROGRESS

return Feedback
