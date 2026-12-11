local LrTasks = import "LrTasks"
local LrView = import "LrView"

local Constants = require "Constants"
local Server = require "Server"
local Settings = require "Settings"

local function sectionsForTopOfDialog(f, propertyTable)
    local prefs = Settings.prefs()
    local bind = LrView.bind
    local portField = function(label, key)
        return f:row {
            f:static_text { title = label, width_in_chars = 14 },
            f:edit_field {
                value = bind(key),
                min = 1024,
                max = 65535,
                precision = 0,
                width_in_digits = 6,
            },
        }
    end
    return {
        {
            title = Constants.PLUGIN_NAME,
            synopsis = Server.statusText(),
            bind_to_object = prefs,
            f:static_text { title = "Status: " .. Server.statusText(), fill_horizontal = 1 },
            f:static_text { title = "Log file: " .. Constants.LOG_PATH, fill_horizontal = 1 },
            f:checkbox {
                title = "Safe copy mode: edit a virtual copy named \"editing-plus\" instead of the original",
                value = bind("safeCopyMode"),
            },
            f:checkbox {
                title = "Show the edited photo in Develop after a single-photo edit",
                value = bind("revealEditedPhoto"),
            },
            f:row {
                f:static_text { title = "Develop write mode:" },
                f:popup_menu {
                    value = bind("developWriteMode"),
                    items = {
                        { title = "Catalog (default)", value = "catalog" },
                        { title = "Live sliders in Develop", value = "live" },
                    },
                },
            },
            f:row {
                f:static_text { title = "Preview method:" },
                f:popup_menu {
                    value = bind("previewMethod"),
                    items = {
                        { title = "Export render (default)", value = "export" },
                        { title = "Cached thumbnail", value = "thumbnail" },
                    },
                },
            },
            f:checkbox {
                title = "Allow placing linear and radial gradient masks (experimental, uses an undocumented settings format)",
                value = bind("maskGeometryWrites"),
            },
            f:checkbox {
                title = "Show a short message in Lightroom after each edit",
                value = bind("showBezel"),
            },
            f:row {
                f:static_text { title = "Log level:" },
                f:popup_menu {
                    value = bind("logLevel"),
                    items = {
                        { title = "Info", value = "info" },
                        { title = "Debug", value = "debug" },
                    },
                },
            },
            f:checkbox {
                title = "Start the server when Lightroom starts",
                value = bind("autoStart"),
            },
            portField("Request port:", "requestPort"),
            portField("Response port:", "responsePort"),
            f:push_button {
                title = "Restart server",
                action = function()
                    LrTasks.startAsyncTask(Server.restart)
                end,
            },
            f:static_text {
                title = "Changes apply to the next command. Port changes need Restart server and the same ports in the MCP server settings.",
                fill_horizontal = 1,
            },
        },
    }
end

return {
    sectionsForTopOfDialog = sectionsForTopOfDialog,
}
