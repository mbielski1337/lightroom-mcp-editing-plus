return {
    LrSdkVersion = 16.0,
    LrSdkMinimumVersion = 16.0,
    LrToolkitIdentifier = "local.lightroom-mcp-editing-plus",
    LrPluginName = "Lightroom MCP Editing Plus",
    LrPluginInfoProvider = "InfoProvider.lua",
    LrInitPlugin = "Init.lua",
    LrForceInitPlugin = true,
    LrShutdownApp = "Shutdown.lua",
    LrShutdownPlugin = "ShutdownPlugin.lua",
    LrDisablePlugin = "Disable.lua",
    LrExportMenuItems = {
        { title = "Lightroom MCP Editing Plus: Status", file = "MenuStatus.lua" },
        { title = "Lightroom MCP Editing Plus: Restart Server", file = "MenuRestart.lua" },
    },
    VERSION = { major = 1, minor = 0, revision = 0, build = "0", display = "1.0.0" },
}
