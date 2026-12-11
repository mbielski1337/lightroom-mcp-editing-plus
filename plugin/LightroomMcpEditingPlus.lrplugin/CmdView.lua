local LrApplicationView = import "LrApplicationView"
local LrDevelopController = import "LrDevelopController"
local LrTasks = import "LrTasks"

local Capabilities = require "Capabilities"
local Errors = require "Errors"
local Json = require "Json"
local Log = require "Log"
local Photos = require "Photos"
local SafeCopy = require "SafeCopy"
local View = require "View"

local CmdView = {}

local VIEW_NAMES = {
    loupe = "develop_loupe",
    before_after_side_by_side = "develop_before_after_horiz",
    before_after_top_bottom = "develop_before_after_vert",
    before_only = "develop_before",
}

function CmdView.showInDevelop(params, ctx)
    local useCopy = Errors.bool(params, "use_editing_copy", true)
    local viewName = Errors.enum(params, "view",
        { "loupe", "before_after_side_by_side", "before_after_top_bottom", "before_only" },
        "before_after_side_by_side")
    local clipping = Errors.bool(params, "show_clipping", false)
    local caps = Capabilities.detect()
    Capabilities.require("show_view", nil, caps)
    if clipping then
        Capabilities.require("clipping_view", nil, caps)
    end
    local photo, requestedId = Photos.resolveOne(params, "photo_id")
    local target, readFrom = SafeCopy.readTarget(photo, useCopy)
    if Photos.isVideo(target) then
        Errors.raise("unsupported", "Videos cannot be shown in Develop")
    end
    Photos.remember(target)
    ctx.logInfo = "photo=" .. tostring(Photos.idOf(target)) .. " view=" .. viewName
    local view = View.capture()
    local ok, reason = View.openInDevelop(target, view)
    if not ok then
        Errors.raise(reason or "develop_unavailable", "Could not open the photo in Develop")
    end
    local okShow, showErr = LrTasks.pcall(LrApplicationView.showView, VIEW_NAMES[viewName])
    if not okShow then
        Log.warn("showView failed: " .. tostring(showErr))
    end
    local clippingToggled = Json.null
    if clipping then
        local okClip = LrTasks.pcall(LrDevelopController.showClipping)
        clippingToggled = okClip and true or false
    end
    local result = {
        requested_id = requestedId,
        read_from = readFrom,
        photo = Photos.row(target),
        view = viewName,
        clipping_toggled = clippingToggled,
        clipping_shown = Json.null,
        selection_changed = true,
        message = "Lightroom now shows this photo in Develop. Your previous selection was not restored.",
    }
    local warnings = {}
    if not okShow then
        warnings[#warnings + 1] = "Lightroom did not switch to the requested view"
    end
    if clippingToggled == true then
        warnings[#warnings + 1] = "The clipping overlay was toggled. Lightroom gives no way to read its state, so if it was already on it is now off. Ask the user what they see, and call again with show_clipping true to flip it back."
    elseif clippingToggled == false then
        warnings[#warnings + 1] = "Lightroom refused to toggle the clipping overlay"
    end
    if #warnings > 0 then
        result.warnings = Json.array(warnings)
    end
    return result
end

return CmdView
